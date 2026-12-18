import Foundation
import simd

/// The STL relief's settings (ExportMachine, Relief).
public struct ReliefSettings: Sendable, Equatable, Codable {
    /// Width in mm; the depth of the model across follows the canvas.
    public var width: Double = 300
    /// Solid base under the relief, mm.
    public var base: Double = 3
    /// Height of the highest relief above the base, mm.
    public var depth: Double = 6
    /// Triangles in the model (the height map is resampled to the grid that gives it).
    public var triangles: Int = 1_000_000
    /// Lighter is higher instead of darker (paint: hollows instead of ridges).
    public var invert = false

    public init() {}

    public static let widthRange = 20.0...1000.0
    public static let baseRange = 0.5...20.0
    public static let depthRange = 0.2...30.0
    public static let triangleRange = 10_000...4_000_000
}

/// A pointer handed to concurrent loops that each write their own elements.
struct SendablePointer<T>: @unchecked Sendable {
    let base: UnsafeMutablePointer<T>
}

/// A closed relief model from a height map (step 4.8): the top a grid of the heights, four walls
/// down to z = 0 and a flat base, every edge shared by exactly two triangles, all facing out.
public struct ReliefMesh: Sendable {
    /// Grid cells across and down (vertices one more).
    public let columns: Int
    public let rows: Int
    /// Heights 0...1 per vertex, row by row from the top of the picture.
    public let heights: [Float]
    public let width: Double
    public let length: Double
    public let base: Double
    public let depth: Double

    /// Triangles for `columns` × `rows` cells: top 2mn, walls 4(m + n), base 2(m + n) - 2.
    public static func triangleCount(columns m: Int, rows n: Int) -> Int { 2 * m * n + 6 * m + 6 * n - 2 }

    /// The grid nearest `target` triangles for a picture `aspect` (height / width) tall.
    public static func grid(target: Int, aspect: Double) -> (columns: Int, rows: Int) {
        var best = (columns: 2, rows: 2), bestError = Int.max
        let guess = Int((Double(target) / (2 * aspect)).squareRoot())
        for m in max(guess - 8, 2)...max(guess + 8, 3) {
            let n = max(Int((Double(m) * aspect).rounded()), 2)
            let error = abs(triangleCount(columns: m, rows: n) - target)
            if error < bestError { best = (m, n); bestError = error }
        }
        return best
    }

    /// `values` (`width` × `height`, row by row from the top) averaged onto the grid for
    /// `settings`, scaled so the highest point is 1 (inverted when asked).
    public init(values: [Float], width: Int, height: Int, settings: ReliefSettings, physicalAspect: Double) {
        let grid = Self.grid(target: settings.triangles, aspect: physicalAspect)
        columns = grid.columns
        rows = grid.rows
        self.width = settings.width
        length = settings.width * physicalAspect
        base = settings.base
        depth = settings.depth
        let columns = grid.columns, rows = grid.rows
        var resampled = [Float](repeating: 0, count: (columns + 1) * (rows + 1))
        // Each vertex takes the mean of the source pixels nearest it (a box the grid's spacing wide).
        let sx = Double(width) / Double(columns), sy = Double(height) / Double(rows)
        resampled.withUnsafeMutableBufferPointer { buffer in
            let out = SendablePointer(base: buffer.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: rows + 1) { j in
                for i in 0...columns {
                    let x0 = max(Int((Double(i) - 0.5) * sx), 0), x1 = min(max(Int(((Double(i) + 0.5) * sx).rounded(.up)), x0 + 1), width)
                    let y0 = max(Int((Double(j) - 0.5) * sy), 0), y1 = min(max(Int(((Double(j) + 0.5) * sy).rounded(.up)), y0 + 1), height)
                    var sum: Float = 0
                    for y in y0..<y1 { for x in x0..<x1 { sum += values[y * width + x] } }
                    out.base[j * (columns + 1) + i] = sum / Float((x1 - x0) * (y1 - y0))
                }
            }
        }
        let highest = resampled.max() ?? 0
        if highest > 0 { resampled = resampled.map { $0 / highest } }
        if settings.invert { resampled = resampled.map { 1 - $0 } }
        heights = resampled
    }

    public var triangleCount: Int { Self.triangleCount(columns: columns, rows: rows) }

    /// Calls `emit` with every triangle's corners, counter-clockwise seen from outside.
    public func triangles(_ emit: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) throws -> Void) rethrows {
        let m = columns, n = rows
        func x(_ i: Int) -> Float { Float(Double(i) / Double(m) * width) }
        func y(_ j: Int) -> Float { Float(Double(n - j) / Double(n) * length) }
        func top(_ i: Int, _ j: Int) -> SIMD3<Float> {
            SIMD3(x(i), y(j), Float(base + depth * Double(heights[j * (m + 1) + i])))
        }
        func bottom(_ i: Int, _ j: Int) -> SIMD3<Float> { SIMD3(x(i), y(j), 0) }
        // Top: y falls as j rises, so (i, j), (i, j+1), (i+1, j) turns counter-clockwise from above.
        for j in 0..<n {
            for i in 0..<m {
                let a = top(i, j), b = top(i + 1, j), c = top(i + 1, j + 1), d = top(i, j + 1)
                try emit(a, d, b)
                try emit(b, d, c)
            }
        }
        // Walls: each perimeter step of the top and the base below it, facing out.
        func wall(_ p: (Int, Int), _ q: (Int, Int)) throws {
            // p to q runs clockwise seen from above, so the outside is on its left from outside.
            let tp = top(p.0, p.1), tq = top(q.0, q.1), bp = bottom(p.0, p.1), bq = bottom(q.0, q.1)
            try emit(tp, tq, bq)
            try emit(tp, bq, bp)
        }
        for i in 0..<m { try wall((i, 0), (i + 1, 0)) }                 // the far edge (picture top), going right
        for j in 0..<n { try wall((m, j), (m, j + 1)) }                 // right edge, going down the picture
        for i in stride(from: m, to: 0, by: -1) { try wall((i, n), (i - 1, n)) }  // near edge, going left
        for j in stride(from: n, to: 0, by: -1) { try wall((0, j), (0, j - 1)) }  // left edge, going up
        // Base, facing down: fans at the first and last rows (they hold the perimeter's points
        // along the top and bottom edges), plain strips between.
        // The polygons run clockwise seen from above, so their fans face down as they come.
        func down(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) throws { try emit(a, b, c) }
        let l1 = bottom(0, 1)
        var previous = bottom(0, 0)
        for i in 1...m {
            let point = bottom(i, 0)
            try down(l1, previous, point)
            previous = point
        }
        try down(l1, bottom(m, 0), bottom(m, 1))
        if n > 2 {
            for j in 1..<(n - 1) {
                try down(bottom(0, j), bottom(m, j), bottom(m, j + 1))
                try down(bottom(0, j), bottom(m, j + 1), bottom(0, j + 1))
            }
        }
        let r = bottom(m, n - 1)
        try down(r, bottom(m, n), bottom(m - 1, n))
        previous = bottom(m - 1, n)
        for i in stride(from: m - 2, through: 0, by: -1) {
            let point = bottom(i, n)
            try down(r, previous, point)
            previous = point
        }
        try down(r, bottom(0, n), bottom(0, n - 1))
    }

    /// Writes binary STL (mm) to `url`, streaming; `progress` gets the share done now and then
    /// and may throw to stop.
    public func writeSTL(to url: URL, name: String, progress: (Double) throws -> Void = { _ in }) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var header = Data("Penda relief: \(name)".utf8.prefix(80))
        header.append(Data(repeating: 0x20, count: 80 - header.count))
        var count = UInt32(triangleCount).littleEndian
        header.append(Data(bytes: &count, count: 4))
        try handle.write(contentsOf: header)
        let chunkTriangles = 65536
        var buffer = Data(capacity: chunkTriangles * 50)
        var written = 0
        let total = triangleCount
        func append(_ v: SIMD3<Float>) {
            var values = (v.x.bitPattern.littleEndian, v.y.bitPattern.littleEndian, v.z.bitPattern.littleEndian)
            withUnsafeBytes(of: &values) { buffer.append(contentsOf: $0) }
        }
        try triangles { a, b, c in
            let n = simd_normalize(simd_cross(b - a, c - a))
            append(n.x.isFinite ? n : SIMD3(0, 0, 1))
            append(a)
            append(b)
            append(c)
            buffer.append(contentsOf: [0, 0])
            written += 1
            if written % chunkTriangles == 0 {
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
                try progress(Double(written) / Double(total))
            }
        }
        try handle.write(contentsOf: buffer)
    }
}
