import CoreGraphics
import Foundation
import ImageIO
@testable import PendaEngine
import simd
import Testing

/// Step 4.8: print pictures, SVG for plotters and STL reliefs.
@Suite("Export", .serialized, .gpuHeavy)
struct ExportTests {
    static let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("penda-export-tests-\(getpid())")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static let inks = (1...8).map { ExportInk(name: "Ink \($0)", colorHex: 0x204080 &* UInt32($0)) }

    /// A session with three gestures of `item`'s tools played.
    static func painted(_ item: UndoTests.Case, canvas: GridSize = OffscreenSession.canvas) throws -> OffscreenSession {
        let session = try OffscreenSession(definition: item.definition, canvas: canvas)
        try session.run(until: 0.25)
        try CanvasSizeTests.play(session, item.tools, size: canvas)
        try session.run(until: session.time + 1)
        return session
    }

    static func item(_ name: String) -> UndoTests.Case { UndoTests.cases.first { $0.name == name }! }

    // MARK: Layout

    /// Every paper's pixels at 150 and 300 dpi, turned to the canvas; the picture fits inside the
    /// margin, or covers the bleed.
    @Test func printSizes() {
        let landscape = GridSize(width: 3840, height: 2160)
        let expected: [(PaperSize, Int, Int)] = [(.a4, 3508, 2480), (.a3, 4961, 3508), (.a2, 7016, 4961), (.letter, 3300, 2550)]
        for (paper, long, short) in expected {
            let layout = PrintLayout.print(landscape, paper: paper, dpi: 300, bleed: false)
            #expect(layout.pixelWidth == long && layout.pixelHeight == short, "\(paper.name)")
            let portrait = PrintLayout.print(GridSize(width: 2160, height: 3840), paper: paper, dpi: 300, bleed: false)
            #expect(portrait.pixelWidth == short && portrait.pixelHeight == long)
            let half = PrintLayout.print(landscape, paper: paper, dpi: 150, bleed: false)
            #expect(abs(half.pixelWidth - long / 2) <= 1)
            let margin = Double(Int((PrintLayout.margin / 25.4 * 300).rounded()))
            #expect(layout.canvasRect.x >= margin - 1 && layout.canvasRect.y >= margin - 1)
            #expect(layout.canvasRect.x + layout.canvasRect.width <= Double(layout.pixelWidth) - margin + 1)
            #expect(abs(layout.canvasRect.width / layout.canvasRect.height - 16.0 / 9) < 0.01)
            let bled = PrintLayout.print(landscape, paper: paper, dpi: 300, bleed: true)
            let bleed = Int((2 * PrintLayout.bleed / 25.4 * 300).rounded())
            #expect(abs(bled.pixelWidth - (long + bleed)) <= 1)
            #expect(bled.canvasRect.x <= 0 && bled.canvasRect.y <= 0)
            #expect(bled.canvasRect.x + bled.canvasRect.width >= Double(bled.pixelWidth))
            #expect(bled.canvasRect.y + bled.canvasRect.height >= Double(bled.pixelHeight))
        }
        #expect(PrintLayout.print(landscape, paper: .a3, dpi: 600, bleed: false).dpi == 300, "at most 300 dpi")
        #expect(PrintLayout.canvas(landscape, longSide: 7680).pixelWidth == 7680)
    }

    static func properties(_ url: URL) -> (width: Int, height: Int, dpi: Double, depth: Int, profile: String?, alpha: Bool)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let values = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let alpha = values[kCGImagePropertyHasAlpha] as? Bool ?? false
        return (values[kCGImagePropertyPixelWidth] as? Int ?? 0, values[kCGImagePropertyPixelHeight] as? Int ?? 0,
                values[kCGImagePropertyDPIWidth] as? Double ?? 0, values[kCGImagePropertyDepth] as? Int ?? 0,
                image.colorSpace?.name as String?, alpha)
    }

    /// Real files: every paper and format, with their pixels, dpi, depth and embedded profile.
    @Test func printFiles() throws {
        let session = try Self.painted(Self.item("water"))
        for paper in PaperSize.standard {
            for (format, sixteen) in [(PictureFormat.png, false), (.png, true), (.tiff, true)] {
                var settings = PictureSettings()
                settings.size = .paper(paper)
                settings.dpi = 150
                settings.format = format
                settings.sixteenBit = sixteen
                let url = ExportFiles.uniqueURL(in: Self.folder, name: "print \(paper.name)", fileExtension: format.fileExtension)
                try session.exportPicture(settings, title: "Test", to: url, control: ExportControl())
                let layout = settings.layout(canvas: session.canvasSize)
                let read = try #require(Self.properties(url))
                #expect(read.width == layout.pixelWidth && read.height == layout.pixelHeight, "\(paper.name) \(format)")
                #expect(abs(read.dpi - 150) < 0.01)
                #expect(read.depth == settings.bits)
                #expect(read.profile == CGColorSpace.displayP3 as String, "the Display P3 profile is embedded")
                try FileManager.default.removeItem(at: url)
            }
        }
        // sRGB for the web.
        var web = PictureSettings()
        web.colour = .sRGB
        let url = ExportFiles.uniqueURL(in: Self.folder, name: "web", fileExtension: "png")
        try session.exportPicture(web, title: "Web", to: url, control: ExportControl())
        #expect(Self.properties(url)?.profile == CGColorSpace.sRGB as String)
        #expect(Self.properties(url)?.dpi == 72)
        // Transparent: liquids only, with alpha.
        web.transparent = true
        let clear = ExportFiles.uniqueURL(in: Self.folder, name: "clear", fileExtension: "png")
        try session.exportPicture(web, title: "Clear", to: clear, control: ExportControl())
        #expect(Self.properties(clear)?.alpha == true)
    }

    /// The PDF: one page the paper's size (bleed and crop marks when on), the picture at full
    /// resolution in Display P3.
    @Test func pdf() throws {
        let session = try Self.painted(Self.item("watercolour paper"))
        for bleed in [false, true] {
            var settings = PictureSettings()
            settings.size = .paper(.a4)
            settings.dpi = 150
            settings.format = .pdf
            settings.bleed = bleed
            let url = ExportFiles.uniqueURL(in: Self.folder, name: "page", fileExtension: "pdf")
            try session.exportPicture(settings, title: "Quiet valley", to: url, control: ExportControl())
            let document = try #require(CGPDFDocument(url as CFURL))
            #expect(document.numberOfPages == 1)
            let page = try #require(document.page(at: 1))
            let trim = page.getBoxRect(.trimBox), media = page.getBoxRect(.mediaBox)
            #expect(abs(trim.width - 297 / 25.4 * 72) < 0.01 && abs(trim.height - 210 / 25.4 * 72) < 0.01, "A4 landscape")
            if bleed {
                let box = page.getBoxRect(.bleedBox)
                #expect(abs(box.width - (297 + 6) / 25.4 * 72) < 0.01)
                #expect(media.width > box.width)
            } else {
                #expect(media == trim)
            }
            let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
            #expect(text.contains("/ICCBased"))
            let layout = settings.layout(canvas: session.canvasSize)
            #expect(text.contains("/Width \(layout.pictureRect.width) /Height \(layout.pictureRect.height)"))
            try FileManager.default.removeItem(at: url)
        }
    }

    /// A print-size render at the canvas's size is the normal render, within 1/255 a channel.
    @Test(arguments: ["water", "watercolour paper", "canvas", "marbling"])
    func printRenderMatchesTheCanvas(_ name: String) throws {
        let session = try Self.painted(Self.item(name))
        let size = session.canvasSize
        let normal = try session.render(width: size.width, height: size.height)
        var settings = PictureSettings()
        settings.sixteenBit = true
        let url = ExportFiles.uniqueURL(in: Self.folder, name: "match \(name)", fileExtension: "png")
        try session.exportPicture(settings, title: name, to: url, control: ExportControl())
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == size.width && image.height == size.height)
        let data = try #require(image.dataProvider?.data as Data?)
        let encoder = PixelEncoder(colour: .displayP3, bits: 16, channels: 4, transparent: false)
        var expected = Data(count: size.width * size.height * 8)
        expected.withUnsafeMutableBytes { out in
            normal.withUnsafeBufferPointer { encoder.encode($0, blank: nil, count: size.width * size.height, into: out.baseAddress!) }
        }
        let bytesPerRow = image.bytesPerRow
        let channels = image.bitsPerPixel / 16
        var worst = 0
        data.withUnsafeBytes { raw in
            expected.withUnsafeBytes { want in
                let w = want.bindMemory(to: UInt16.self)
                for y in 0..<size.height {
                    let row = raw.baseAddress!.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt16.self)
                    for x in 0..<size.width {
                        for c in 0..<3 {
                            let got = Int(UInt16(bigEndian: row[x * channels + c]))
                            let alt = Int(UInt16(littleEndian: row[x * channels + c]))
                            let want = Int(UInt16(littleEndian: w[(y * size.width + x) * 4 + c]))
                            worst = max(worst, min(abs(got - want), abs(alt - want)))
                        }
                    }
                }
            }
        }
        print("PRINT-MATCH \(name): worst \(worst) of 65535 (1/255 = 257)")
        #expect(worst <= 257)
    }

    // MARK: SVG

    final class SVGCheck: NSObject, XMLParserDelegate {
        var layers = 0
        var paths: [String] = []
        var depth = 0
        var size = SIMD2<Double>(0, 0)
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String]) {
            if name == "svg", let box = attributes["viewBox"]?.split(separator: " ").compactMap({ Double($0) }), box.count == 4 {
                size = SIMD2(box[2], box[3])
            }
            if name == "g", attributes["inkscape:groupmode"] == "layer" { layers += 1 }
            if name == "path", let d = attributes["d"] { paths.append(d) }
        }
    }

    static func nodes(_ d: String) -> [[SIMD2<Double>]] {
        var subpaths: [[SIMD2<Double>]] = []
        let scanner = Scanner(string: d)
        scanner.charactersToBeSkipped = CharacterSet.whitespaces
        while !scanner.isAtEnd {
            guard let command = scanner.scanCharacter() else { break }
            if command == "Z" { continue }
            guard let x = scanner.scanDouble(), let y = scanner.scanDouble() else { break }
            if command == "M" { subpaths.append([]) }
            subpaths[subpaths.count - 1].append(SIMD2(x, y))
        }
        return subpaths
    }

    /// Outline: valid SVG, one layer per ink used, closed paths in mm on the page, no repeated
    /// node or zero-length segment. Hatch: segments on the page.
    @Test(arguments: ["rice paper", "ink in water", "marbling", "canvas"])
    func svg(_ name: String) throws {
        let session = try Self.painted(Self.item(name))
        let fields = try session.inkFields(longSide: OffscreenSession.vectorFieldLongSide, inks: Self.inks, control: ExportControl())
        let used = fields.filter { !$0.isEmpty }.count
        #expect(used >= 1)
        for mode in VectorMode.allCases {
            var settings = VectorSettings()
            settings.mode = mode
            settings.width = 200
            let url = ExportFiles.uniqueURL(in: Self.folder, name: "\(name) \(mode)", fileExtension: "svg")
            let layers = try session.exportVectors(settings, inks: Self.inks, title: name, to: url, control: ExportControl())
            defer { try? FileManager.default.removeItem(at: url) }
            let parser = try #require(XMLParser(contentsOf: url))
            let check = SVGCheck()
            parser.delegate = check
            parser.shouldProcessNamespaces = false
            #expect(parser.parse(), "\(name) \(mode) parses")
            #expect(check.layers == layers.count && layers.count <= used && layers.count >= 1)
            let height = 200 * Double(session.canvasSize.height) / Double(session.canvasSize.width)
            #expect(abs(check.size.x - 200) < 0.01 && abs(check.size.y - height) < 0.02)
            var nodes = 0
            for d in check.paths {
                if mode == .outline { #expect(d.hasSuffix("Z")) }
                for subpath in Self.nodes(d) {
                    #expect(subpath.count >= (mode == .outline ? 3 : 2))
                    for point in subpath { #expect(point.x >= 0 && point.y >= 0 && point.x <= 200 && point.y <= height + 0.01) }
                    let edges = mode == .outline ? zip(subpath, subpath.dropFirst() + [subpath[0]]).map { ($0, $1) }
                        : zip(subpath, subpath.dropFirst()).map { ($0, $1) }
                    for (a, b) in edges { #expect(a != b, "no zero-length segment or repeated node") }
                    nodes += subpath.count
                }
            }
            print("SVG \(name) \(mode): \(layers.count) layers, \(check.paths.count) paths, \(nodes) nodes")
        }
    }

    /// A disc traces to one closed loop of its area.
    @Test func traceADisc() {
        let size = 200
        var field = [Float](repeating: 0, count: size * size)
        for y in 0..<size { for x in 0..<size where hypot(Double(x) - 100, Double(y) - 100) < 50 { field[y * size + x] = 1 } }
        let paths = Vectoriser.outlines(field, width: size, height: size, threshold: 0.5, mmPerPixel: 1, minimumArea: 1)
        #expect(paths.count == 1)
        #expect(abs(abs(Vectoriser.area(paths[0].points)) - .pi * 2500) < 120)
        // A ring: an outer loop and a hole, turning opposite ways.
        for y in 0..<size { for x in 0..<size where hypot(Double(x) - 100, Double(y) - 100) < 20 { field[y * size + x] = 0 } }
        let ring = Vectoriser.outlines(field, width: size, height: size, threshold: 0.5, mmPerPixel: 1, minimumArea: 1)
        #expect(ring.count == 2)
        #expect(Vectoriser.area(ring[0].points).sign != Vectoriser.area(ring[1].points).sign)
        // Under the minimum area: left out.
        #expect(Vectoriser.outlines(field, width: size, height: size, threshold: 0.5, mmPerPixel: 1, minimumArea: 10_000).isEmpty)
    }

    // MARK: STL

    static func readSTL(_ url: URL) throws -> [(SIMD3<Float>, [SIMD3<Float>])] {
        let data = try Data(contentsOf: url)
        let count = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self) })
        #expect(data.count == 84 + count * 50)
        return data.withUnsafeBytes { raw in
            (0..<count).map { index in
                let base = 84 + index * 50
                func vector(_ at: Int) -> SIMD3<Float> {
                    SIMD3(raw.loadUnaligned(fromByteOffset: at, as: Float.self), raw.loadUnaligned(fromByteOffset: at + 4, as: Float.self),
                          raw.loadUnaligned(fromByteOffset: at + 8, as: Float.self))
                }
                return (vector(base), [vector(base + 12), vector(base + 24), vector(base + 36)])
            }
        }
    }

    /// Watertight (every edge in exactly two triangles, once each way: consistent faces), facing
    /// out (positive volume, normals agree), the chosen size, within 5 % of the triangles asked.
    @Test(arguments: ["canvas", "watercolour paper"])
    func stl(_ name: String) throws {
        let session = try Self.painted(Self.item(name))
        var settings = ReliefSettings()
        settings.width = 150
        settings.base = 2
        settings.depth = 5
        settings.triangles = 60_000
        for invert in [false, true] {
            settings.invert = invert
            let url = ExportFiles.uniqueURL(in: Self.folder, name: "\(name) relief", fileExtension: "stl")
            let mesh = try session.exportRelief(settings, inks: Self.inks, title: name, to: url, control: ExportControl())
            defer { try? FileManager.default.removeItem(at: url) }
            let triangles = try Self.readSTL(url)
            #expect(abs(Double(triangles.count - settings.triangles)) <= 0.05 * Double(settings.triangles))
            #expect(triangles.count == mesh.triangleCount)
            struct Key: Hashable { let a: SIMD3<Float>; let b: SIMD3<Float> }
            var directed = Set<Key>()
            var duplicates = 0
            var volume = 0.0
            var normalsAgree = true
            var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
            for (normal, corners) in triangles {
                for (a, b) in [(corners[0], corners[1]), (corners[1], corners[2]), (corners[2], corners[0])] {
                    if !directed.insert(Key(a: a, b: b)).inserted { duplicates += 1 }
                }
                let cross = simd_cross(corners[1] - corners[0], corners[2] - corners[0])
                #expect(simd_length(cross) > 0, "no degenerate triangle")
                if simd_dot(simd_normalize(cross), normal) < 0.99 { normalsAgree = false }
                volume += Double(simd_dot(corners[0], simd_cross(corners[1], corners[2]))) / 6
                for corner in corners { low = simd_min(low, corner); high = simd_max(high, corner) }
            }
            #expect(duplicates == 0, "each directed edge once: faces consistent")
            #expect(directed.allSatisfy { directed.contains(Key(a: $0.b, b: $0.a)) }, "every edge has its twin: watertight")
            #expect(normalsAgree)
            #expect(volume > 0, "facing out")
            let length = 150 * Float(session.canvasSize.height) / Float(session.canvasSize.width)
            #expect(abs(low.x) < 1e-3 && abs(low.y) < 1e-3 && abs(low.z) < 1e-3)
            #expect(abs(high.x - 150) < 1e-3 && abs(high.y - length) < 1e-3 && abs(high.z - 7) < 1e-3)
            print("STL \(name) invert \(invert): \(triangles.count) triangles, volume \(Int(volume)) mm³")
        }
    }

    /// The grid hits any target within 5 %.
    @Test func triangleTargets() {
        for target in [10_000, 100_000, 1_000_000, 4_000_000] {
            for aspect in [9.0 / 16, 1, 16.0 / 9] {
                let grid = ReliefMesh.grid(target: target, aspect: aspect)
                let count = ReliefMesh.triangleCount(columns: grid.columns, rows: grid.rows)
                #expect(abs(Double(count - target)) <= 0.05 * Double(target))
            }
        }
    }

    // MARK: Files

    /// Cancelling stops the export and leaves no file, finished or partial.
    @Test func cancelLeavesNothing() throws {
        let session = try Self.painted(Self.item("water"))
        let folder = Self.folder.appendingPathComponent("cancel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for format in PictureFormat.allCases {
            var settings = PictureSettings()
            settings.size = .paper(.a3)
            settings.dpi = 300
            settings.format = format
            let holder = ControlHolder()
            let control = ExportControl { fraction in if fraction > 0.1 { holder.control?.cancel() } }
            holder.control = control
            let url = folder.appendingPathComponent("cancelled.\(format.fileExtension)")
            #expect(throws: CancellationError.self) {
                try session.exportPicture(settings, title: "Cancelled", to: url, control: control)
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty, "\(format): nothing left")
        }
        let control = ExportControl()
        control.cancel()
        #expect(throws: CancellationError.self) {
            try session.exportRelief(ReliefSettings(), inks: Self.inks, title: "x", to: folder.appendingPathComponent("r.stl"), control: control)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    final class ControlHolder: @unchecked Sendable { var control: ExportControl? }

    /// Names are never taken twice: " 2", " 3"…
    @Test func uniqueNames() throws {
        let folder = Self.folder.appendingPathComponent("names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = ExportFiles.uniqueURL(in: folder, name: "Morning harbour", fileExtension: "png")
        #expect(first.lastPathComponent == "Morning harbour.png")
        try Data([1]).write(to: first)
        #expect(ExportFiles.uniqueURL(in: folder, name: "Morning harbour", fileExtension: "png").lastPathComponent == "Morning harbour 2.png")
        try Data([1]).write(to: folder.appendingPathComponent("Morning harbour 2.png"))
        #expect(ExportFiles.uniqueURL(in: folder, name: "Morning harbour", fileExtension: "png").lastPathComponent == "Morning harbour 3.png")
        #expect(ExportFiles.uniqueURL(in: folder, name: "a/b:c", fileExtension: "svg").lastPathComponent == "a-b-c.svg")
        // Writing over a file throws and keeps it.
        #expect(throws: (any Error).self) { try ExportFiles.write(to: first) { try Data([2]).write(to: $0) } }
        #expect(try Data(contentsOf: first) == Data([1]))
    }
}
