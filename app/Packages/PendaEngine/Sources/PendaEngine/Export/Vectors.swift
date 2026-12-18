import Foundation
import simd

/// How an ink layer becomes lines for a plotter or a CNC (step 4.8).
public enum VectorMode: String, Sendable, Codable, CaseIterable {
    /// Closed contours round each ink's regions at each tone level.
    case outline
    /// Parallel hatch lines filling each tone level, each level at its own angle (cross-hatching).
    case hatch

    public var name: String { self == .outline ? "Outline" : "Hatch" }
}

/// The SVG export's settings (ExportMachine, Vectors).
public struct VectorSettings: Sendable, Equatable, Codable {
    public var mode: VectorMode = .outline
    /// Width of the drawing in mm; its height follows the canvas.
    public var width: Double = 300
    /// Tone levels per ink, 1...6.
    public var levels: Int = 3
    /// Regions smaller than this (mm²) are left out.
    public var minimumArea: Double = 2
    /// Smoothing of the ink before tracing, mm (a Gaussian's sigma).
    public var smoothing: Double = 0.4
    /// Pen width, mm (the stroke width in the file).
    public var lineWidth: Double = 0.3
    /// Hatch: distance between lines, mm, and the first level's angle in degrees.
    public var hatchSpacing: Double = 1
    public var hatchAngle: Double = 45

    public init() {}

    public static let levelRange = 1...6
    public static let widthRange = 50.0...1000.0

    /// The density each level starts at: the first catches faint washes, the last the darkest.
    public var thresholds: [Float] {
        let count = min(max(levels, Self.levelRange.lowerBound), Self.levelRange.upperBound)
        return (0..<count).map { 0.1 + 0.8 * Float($0) / Float(count) }
    }
}

/// One ink's separation: its name, colour and density 0...1 per field pixel.
public struct InkField: Sendable {
    public var name: String
    /// sRGB 0xRRGGBB, the stroke colour.
    public var colorHex: UInt32
    public var width: Int
    public var height: Int
    public var density: [Float]

    public init(name: String, colorHex: UInt32, width: Int, height: Int, density: [Float]) {
        self.name = name
        self.colorHex = colorHex
        self.width = width
        self.height = height
        self.density = density
    }

    public var isEmpty: Bool { !density.contains { $0 >= 0.1 } }
}

/// Tracing and hatching of density fields into paths in mm (step 4.8).
public enum Vectoriser {
    /// A traced path: its points in mm and whether it closes.
    public struct Path: Sendable, Equatable {
        public var points: [SIMD2<Double>]
        public var closed: Bool
    }

    /// One ink's paths, per level.
    public struct Layer: Sendable {
        public var name: String
        public var colorHex: UInt32
        public var levels: [[Path]]
        public var pathCount: Int { levels.reduce(0) { $0 + $1.count } }
    }

    /// The paths of every ink with something to draw, in mm on a `settings.width` wide page.
    public static func layers(_ fields: [InkField], settings: VectorSettings, cancelled: () -> Bool = { false }) throws -> [Layer] {
        var layers: [Layer] = []
        for field in fields where !field.isEmpty {
            if cancelled() { throw CancellationError() }
            let mmPerPixel = settings.width / Double(field.width)
            let sigma = settings.smoothing / mmPerPixel
            let smooth = sigma > 0.3 ? blur(field.density, width: field.width, height: field.height, sigma: sigma) : field.density
            var levels: [[Path]] = []
            for (number, threshold) in settings.thresholds.enumerated() {
                if cancelled() { throw CancellationError() }
                switch settings.mode {
                case .outline:
                    levels.append(outlines(smooth, width: field.width, height: field.height, threshold: threshold,
                                           mmPerPixel: mmPerPixel, minimumArea: settings.minimumArea))
                case .hatch:
                    let angle = settings.hatchAngle + Double(number) * 180 / Double(settings.thresholds.count)
                    levels.append(hatch(smooth, width: field.width, height: field.height, threshold: threshold,
                                        mmPerPixel: mmPerPixel, minimumArea: settings.minimumArea,
                                        spacing: settings.hatchSpacing, angle: angle, lineWidth: settings.lineWidth))
                }
            }
            let layer = Layer(name: field.name, colorHex: field.colorHex, levels: levels)
            if layer.pathCount > 0 { layers.append(layer) }
        }
        return layers
    }

    // MARK: Smoothing

    /// A separable Gaussian blur with clamped edges.
    static func blur(_ values: [Float], width: Int, height: Int, sigma: Double) -> [Float] {
        let radius = max(Int((sigma * 3).rounded(.up)), 1)
        var kernelValues = (-radius...radius).map { Float(exp(-Double($0 * $0) / (2 * sigma * sigma))) }
        let total = kernelValues.reduce(0, +)
        kernelValues = kernelValues.map { $0 / total }
        let kernel = kernelValues
        var rows = [Float](repeating: 0, count: values.count)
        rows.withUnsafeMutableBufferPointer { buffer in
            let destination = SendablePointer(base: buffer.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: height) { y in
                let row = y * width
                for x in 0..<width {
                    var sum: Float = 0
                    for k in -radius...radius {
                        sum += values[row + min(max(x + k, 0), width - 1)] * kernel[k + radius]
                    }
                    destination.base[row + x] = sum
                }
            }
        }
        let horizontal = rows
        var out = [Float](repeating: 0, count: values.count)
        out.withUnsafeMutableBufferPointer { buffer in
            let destination = SendablePointer(base: buffer.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: height) { y in
                for x in 0..<width {
                    var sum: Float = 0
                    for k in -radius...radius {
                        sum += horizontal[min(max(y + k, 0), height - 1) * width + x] * kernel[k + radius]
                    }
                    destination.base[y * width + x] = sum
                }
            }
        }
        return out
    }

    /// The pixels at or over `threshold`, without regions under `minimumPixels` (4-connected).
    static func mask(_ values: [Float], width: Int, height: Int, threshold: Float, minimumPixels: Double) -> [Bool] {
        var inside = values.map { $0 >= threshold }
        guard minimumPixels > 1 else { return inside }
        var label = [Int32](repeating: -1, count: inside.count)
        var stack: [Int] = []
        var region: [Int] = []
        for start in inside.indices where inside[start] && label[start] < 0 {
            region.removeAll(keepingCapacity: true)
            stack.append(start)
            label[start] = 1
            while let index = stack.popLast() {
                region.append(index)
                let x = index % width, y = index / width
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
                where nx >= 0 && ny >= 0 && nx < width && ny < height {
                    let next = ny * width + nx
                    if inside[next] && label[next] < 0 {
                        label[next] = 1
                        stack.append(next)
                    }
                }
            }
            if Double(region.count) < minimumPixels {
                for index in region { inside[index] = false }
            }
        }
        return inside
    }

    // MARK: Outline

    /// Closed contours of `values` at `threshold` (marching squares, the field padded with zero so
    /// every contour closes), each with the inside on the same side; smoothed by the field, then
    /// thinned (Douglas-Peucker, 0.05 mm), rounded to 0.01 mm without repeated points, and
    /// without regions under `minimumArea` mm² (holes included).
    static func outlines(_ values: [Float], width: Int, height: Int, threshold: Float, mmPerPixel: Double,
                         minimumArea: Double) -> [Path] {
        let pw = width + 2, ph = height + 2
        func sample(_ i: Int, _ j: Int) -> Float {
            let x = i - 1, y = j - 1
            return x < 0 || y < 0 || x >= width || y >= height ? 0 : values[y * width + x]
        }
        // Edge ids: horizontal edge (i,j)-(i+1,j) is 2(j·pw+i), vertical (i,j)-(i,j+1) is 2(j·pw+i)+1.
        var next = [Int32](repeating: -1, count: 2 * pw * ph)
        var starts: [Int32] = []
        func crossing(_ edge: Int) -> SIMD2<Double> {
            let cell = edge / 2, i = cell % pw, j = cell / pw
            let a = sample(i, j)
            let b = edge % 2 == 0 ? sample(i + 1, j) : sample(i, j + 1)
            let t = Double((threshold - a) / (b - a))
            let point = edge % 2 == 0 ? SIMD2(Double(i) + t, Double(j)) : SIMD2(Double(i), Double(j) + t)
            // Padded sample (i, j) is the field's pixel centre (i - 1 + 0.5, j - 1 + 0.5).
            return point - SIMD2(0.5, 0.5)
        }
        for j in 0..<(ph - 1) {
            for i in 0..<(pw - 1) {
                let v0 = sample(i, j), v1 = sample(i + 1, j), v2 = sample(i + 1, j + 1), v3 = sample(i, j + 1)
                let count = (v0 >= threshold ? 1 : 0) + (v1 >= threshold ? 1 : 0) + (v2 >= threshold ? 1 : 0) + (v3 >= threshold ? 1 : 0)
                if count == 0 || count == 4 { continue }
                let corners = [v0, v1, v2, v3]
                let inside = corners.map { $0 >= threshold }
                // The boundary clockwise (y down): top, right, bottom, left.
                let edges = [2 * (j * pw + i), 2 * (j * pw + i + 1) + 1, 2 * ((j + 1) * pw + i), 2 * (j * pw + i) + 1]
                var crossings: [(edge: Int, entering: Bool)] = []
                for side in 0..<4 where inside[side] != inside[(side + 1) % 4] {
                    crossings.append((edges[side], inside[(side + 1) % 4]))
                }
                func link(_ from: Int, _ to: Int) {
                    next[from] = Int32(to)
                    starts.append(Int32(from))
                }
                if crossings.count == 2 {
                    let leaving = crossings.first { !$0.entering }!.edge, entering = crossings.first { $0.entering }!.edge
                    link(leaving, entering)
                } else {
                    // A saddle: the centre decides whether the inside corners join.
                    let centreInside = corners.reduce(0, +) / 4 >= threshold
                    for index in 0..<4 where !crossings[index].entering {
                        let pair = centreInside ? crossings[(index + 1) % 4] : crossings[(index + 3) % 4]
                        link(crossings[index].edge, pair.edge)
                    }
                }
            }
        }
        var paths: [Path] = []
        let pageWidth = Double(width) * mmPerPixel, pageHeight = Double(height) * mmPerPixel
        for start in starts where next[Int(start)] >= 0 {
            var loop: [SIMD2<Double>] = []
            var edge = Int(start)
            while next[edge] >= 0 {
                let point = crossing(edge)
                loop.append(SIMD2(min(max(point.x, 0), Double(width)) * mmPerPixel,
                                  min(max(point.y, 0), Double(height)) * mmPerPixel))
                let following = Int(next[edge])
                next[edge] = -1
                edge = following
            }
            guard loop.count >= 3, abs(area(loop)) >= minimumArea else { continue }
            let thinned = tidy(simplify(loop, tolerance: 0.05), pageWidth: pageWidth, pageHeight: pageHeight)
            if thinned.count >= 3 && abs(area(thinned)) >= minimumArea { paths.append(Path(points: thinned, closed: true)) }
        }
        return paths
    }

    /// Signed area (shoelace), mm².
    static func area(_ points: [SIMD2<Double>]) -> Double {
        var sum = 0.0
        for index in points.indices {
            let a = points[index], b = points[(index + 1) % points.count]
            sum += a.x * b.y - b.x * a.y
        }
        return sum / 2
    }

    /// Douglas-Peucker on a closed loop: split at the point farthest from the first.
    static func simplify(_ loop: [SIMD2<Double>], tolerance: Double) -> [SIMD2<Double>] {
        guard loop.count > 4 else { return loop }
        var far = 0, farthest = 0.0
        for index in loop.indices {
            let d = simd_distance_squared(loop[index], loop[0])
            if d > farthest { farthest = d; far = index }
        }
        let first = simplifyOpen(Array(loop[0...far]), tolerance: tolerance)
        let second = simplifyOpen(Array(loop[far...]) + [loop[0]], tolerance: tolerance)
        return Array(first.dropLast()) + Array(second.dropLast())
    }

    static func simplifyOpen(_ points: [SIMD2<Double>], tolerance: Double) -> [SIMD2<Double>] {
        guard points.count > 2 else { return points }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var stack = [(0, points.count - 1)]
        while let (from, to) = stack.popLast() {
            guard to > from + 1 else { continue }
            let a = points[from], b = points[to]
            let ab = b - a
            let length = simd_length(ab)
            var worst = from, worstDistance = 0.0
            for index in (from + 1)..<to {
                let ap = points[index] - a
                let distance = length > 1e-12 ? abs(ab.x * ap.y - ab.y * ap.x) / length : simd_length(ap)
                if distance > worstDistance { worstDistance = distance; worst = index }
            }
            if worstDistance > tolerance {
                keep[worst] = true
                stack.append((from, worst))
                stack.append((worst, to))
            }
        }
        return points.indices.filter { keep[$0] }.map { points[$0] }
    }

    /// Rounded to 0.01 mm and kept on the page, without a point repeating the one before it
    /// (nor the last repeating the first: the path closes by itself).
    static func tidy(_ points: [SIMD2<Double>], pageWidth: Double, pageHeight: Double) -> [SIMD2<Double>] {
        var out: [SIMD2<Double>] = []
        for point in points {
            let rounded = SIMD2((min(max(point.x, 0), pageWidth) * 100).rounded() / 100,
                                (min(max(point.y, 0), pageHeight) * 100).rounded() / 100)
            if out.last != rounded { out.append(rounded) }
        }
        while out.count > 1 && out.first == out.last { out.removeLast() }
        return out
    }

    // MARK: Hatch

    /// Parallel lines `spacing` mm apart at `angle` degrees, kept where the level's mask is on.
    /// Every other line runs back, so a plotter's pen travels little between them.
    static func hatch(_ values: [Float], width: Int, height: Int, threshold: Float, mmPerPixel: Double,
                      minimumArea: Double, spacing: Double, angle: Double, lineWidth: Double) -> [Path] {
        let inside = mask(values, width: width, height: height, threshold: threshold,
                          minimumPixels: minimumArea / (mmPerPixel * mmPerPixel))
        let pageWidth = Double(width) * mmPerPixel, pageHeight = Double(height) * mmPerPixel
        let radians = angle * .pi / 180
        let direction = SIMD2(cos(radians), sin(radians))
        let normal = SIMD2(-direction.y, direction.x)
        let corners = [SIMD2(0, 0), SIMD2(pageWidth, 0), SIMD2(0, pageHeight), SIMD2(pageWidth, pageHeight)]
        let offsets = corners.map { simd_dot($0, normal) }
        let along = corners.map { simd_dot($0, direction) }
        let low = offsets.min()!, high = offsets.max()!
        let start = along.min()!, end = along.max()!
        let step = mmPerPixel / 2
        let shortest = max(lineWidth, 0.2)
        func on(_ point: SIMD2<Double>) -> Bool {
            guard point.x >= 0, point.y >= 0, point.x < pageWidth, point.y < pageHeight else { return false }
            let x = min(Int(point.x / mmPerPixel), width - 1), y = min(Int(point.y / mmPerPixel), height - 1)
            return inside[y * width + x]
        }
        var paths: [Path] = []
        var line = 0
        var offset = low + spacing / 2
        while offset < high {
            var segments: [Path] = []
            var runStart: SIMD2<Double>?
            var last = SIMD2<Double>(0, 0)
            var t = start
            while t <= end + step {
                let point = normal * offset + direction * t
                if on(point) {
                    if runStart == nil { runStart = point }
                    last = point
                } else if let begin = runStart {
                    if simd_distance(begin, last) >= shortest {
                        let a = tidy([begin], pageWidth: pageWidth, pageHeight: pageHeight)[0]
                        let b = tidy([last], pageWidth: pageWidth, pageHeight: pageHeight)[0]
                        if a != b { segments.append(Path(points: [a, b], closed: false)) }
                    }
                    runStart = nil
                }
                t += step
            }
            if line % 2 == 1 {
                segments = segments.reversed().map { Path(points: $0.points.reversed(), closed: false) }
            }
            paths += segments
            line += 1
            offset += spacing
        }
        return paths
    }

    // MARK: SVG

    /// The SVG document: mm units (viewBox in mm), one Inkscape layer per ink named after its
    /// pigment and stroked in its colour, a group per level inside.
    public static func svg(_ layers: [Layer], title: String, width: Double, height: Double, lineWidth: Double) -> String {
        func number(_ value: Double) -> String {
            let text = String(format: "%.2f", value)
            return text.replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
        }
        var out = """
        <?xml version="1.0" encoding="UTF-8" standalone="no"?>
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:inkscape="http://www.inkscape.org/namespaces/inkscape" \
        version="1.1" width="\(number(width))mm" height="\(number(height))mm" viewBox="0 0 \(number(width)) \(number(height))">
        <title>\(escape(title))</title>

        """
        for (index, layer) in layers.enumerated() {
            let colour = String(format: "#%06X", layer.colorHex & 0xFFFFFF)
            out += "<g id=\"ink-\(index + 1)\" inkscape:groupmode=\"layer\" inkscape:label=\"\(escape(layer.name))\" "
                + "fill=\"none\" stroke=\"\(colour)\" stroke-width=\"\(number(lineWidth))\" stroke-linecap=\"round\" stroke-linejoin=\"round\">\n"
            for (level, paths) in layer.levels.enumerated() where !paths.isEmpty {
                out += "<g id=\"ink-\(index + 1)-level-\(level + 1)\" inkscape:label=\"\(escape(layer.name)) \(level + 1) of \(layer.levels.count)\">\n"
                for path in paths {
                    var d = "M\(number(path.points[0].x)) \(number(path.points[0].y))"
                    for point in path.points.dropFirst() { d += "L\(number(point.x)) \(number(point.y))" }
                    if path.closed { d += "Z" }
                    out += "<path d=\"\(d)\"/>\n"
                }
                out += "</g>\n"
            }
            out += "</g>\n"
        }
        return out + "</svg>\n"
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
