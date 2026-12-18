import CoreGraphics
import Foundation
import ImageIO
import simd
import UniformTypeIdentifiers

/// A picture's file format (step 4.8).
public enum PictureFormat: String, Sendable, Codable, CaseIterable {
    case png
    case tiff
    case pdf

    public var fileExtension: String { rawValue == "tiff" ? "tiff" : rawValue }
    public var name: String { rawValue.uppercased() }
}

/// The picture export's settings (Export Image and Print).
public struct PictureSettings: Sendable, Equatable, Codable {
    public enum Size: Sendable, Equatable, Hashable, Codable {
        /// The canvas's own pixels.
        case canvas
        /// The canvas at this many pixels on its long side (4K 3840, 8K 7680), re-rendered.
        case longSide(Int)
        /// A print on paper at `dpi`.
        case paper(PaperSize)
    }

    public var size: Size = .canvas
    public var dpi: Double = 300
    public var format: PictureFormat = .png
    /// PNG at 16 bits a channel (TIFF is always 16, PDF 8).
    public var sixteenBit = false
    public var colour: ExportColour = .displayP3
    /// Liquids: the ink alone, the water transparent (PNG and TIFF).
    public var transparent = false
    /// Print: 3 mm bleed (and crop marks in a PDF).
    public var bleed = false

    public init() {}

    public static let dpiChoices: [Double] = [150, 300]

    public var bits: Int {
        switch format {
        case .tiff: 16
        case .pdf: 8
        case .png: sixteenBit ? 16 : 8
        }
    }

    public func layout(canvas: GridSize) -> PrintLayout {
        switch size {
        case .canvas: .canvas(canvas)
        case let .longSide(pixels): .canvas(canvas, longSide: pixels)
        case let .paper(paper): .print(canvas, paper: paper, dpi: dpi, bleed: bleed)
        }
    }
}

/// An ink as the exports name and draw it: the pigment's name and swatch colour (sRGB).
public struct ExportInk: Sendable, Equatable {
    public var name: String
    public var colorHex: UInt32

    public init(name: String, colorHex: UInt32) {
        self.name = name
        self.colorHex = colorHex
    }
}

/// Cancels an export and hears its progress, from any thread.
public final class ExportControl: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private let onProgress: @Sendable (Double) -> Void
    private var lastReported = -1.0

    public init(progress: @escaping @Sendable (Double) -> Void = { _ in }) {
        onProgress = progress
    }

    public func cancel() {
        lock.withLock { cancelled = true }
    }

    public var isCancelled: Bool { lock.withLock { cancelled } }

    /// Throws once cancelled.
    public func check() throws {
        if isCancelled { throw CancellationError() }
    }

    /// Reports the share done (0...1), at most every half percent; throws once cancelled.
    public func progress(_ fraction: Double) throws {
        try check()
        let value = min(max(fraction, 0), 1)
        let report = lock.withLock { () -> Bool in
            guard value - lastReported >= 0.005 || value == 1 else { return false }
            lastReported = value
            return true
        }
        if report { onProgress(value) }
    }
}

/// Files an export writes (step 4.8).
public enum ExportFiles {
    /// `<name>.<ext>` in `folder`, or `<name> 2.<ext>`, `<name> 3.<ext>`… if taken: never
    /// over another file. Slashes and colons in the name become hyphens.
    public static func uniqueURL(in folder: URL, name: String, fileExtension: String) -> URL {
        var base = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty || base.hasPrefix(".") { base = "Untitled" + base }
        var number = 1
        while true {
            let candidate = folder.appendingPathComponent(number == 1 ? base : "\(base) \(number)")
                .appendingPathExtension(fileExtension)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            number += 1
        }
    }

    /// Writes through a hidden working folder beside `url`, the file moved into place only once
    /// whole: a failed or cancelled export leaves nothing (nor any temporary file ImageIO made
    /// there). Never replaces an existing file (that throws).
    public static func write(to url: URL, _ body: (URL) throws -> Void) throws {
        let work = url.deletingLastPathComponent().appendingPathComponent(".penda-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        let partial = work.appendingPathComponent(url.lastPathComponent)
        try body(partial)
        try FileManager.default.moveItem(at: partial, to: url)
    }
}

// MARK: - Picture

/// Draws an output's rows band by band (a band holds at most about a million pixels, so one GPU
/// pass stays a few milliseconds and memory stays small) and hands out its encoded bytes in order.
final class PictureBands {
    let session: OffscreenSession
    let layout: PrintLayout
    let region: (x: Int, y: Int, width: Int, height: Int)
    let encoder: PixelEncoder
    let background: SIMD4<Float>
    let control: ExportControl
    let bandRows: Int
    private(set) var rowsDone = 0
    private var buffer = Data()
    private var position = 0
    var error: (any Error)?

    static let bandPixels = 1 << 20

    init(session: OffscreenSession, layout: PrintLayout, region: (x: Int, y: Int, width: Int, height: Int),
         encoder: PixelEncoder, control: ExportControl) {
        self.session = session
        self.layout = layout
        self.region = region
        self.encoder = encoder
        self.control = control
        // Step BC1: round the picture, the canvas's base when it has one (white as before when not).
        background = encoder.transparent ? .zero
            : session.baseColour.map { SIMD4(LinearColor.linearDisplayP3(hex: $0), 1) } ?? SIMD4(1, 1, 1, 1)
        bandRows = max(min(Self.bandPixels / max(region.width, 1), region.height), 1)
    }

    var rowBytes: Int { region.width * encoder.bytesPerPixel }

    /// The next band's encoded rows, nil once all are out.
    func nextBand() throws -> Data? {
        guard rowsDone < region.height else { return nil }
        try control.check()
        let rows = min(bandRows, region.height - rowsDone)
        var part = PictureRegion(outputWidth: layout.pixelWidth, outputHeight: layout.pixelHeight, originX: region.x,
                                 originY: region.y + rowsDone, canvasRect: layout.canvasRect, background: background)
        let pixels = try session.renderRegion(width: region.width, height: rows, region: part)
        var blank: [UInt16]?
        if encoder.transparent {
            part.inks = .none
            blank = try session.renderRegion(width: region.width, height: rows, region: part)
        }
        var data = Data(count: rows * rowBytes)
        let count = region.width * rows
        data.withUnsafeMutableBytes { out in
            pixels.withUnsafeBufferPointer { source in
                if let blank {
                    blank.withUnsafeBufferPointer { encoder.encode(source, blank: $0, count: count, into: out.baseAddress!) }
                } else {
                    encoder.encode(source, blank: nil, count: count, into: out.baseAddress!)
                }
            }
        }
        rowsDone += rows
        try control.progress(Double(rowsDone) / Double(region.height))
        return data
    }

    /// Fills `count` bytes from the bands in order; 0 when done, failed or cancelled.
    func read(into destination: UnsafeMutableRawPointer, count: Int) -> Int {
        var copied = 0
        while copied < count {
            if position == buffer.count {
                do {
                    guard let band = try nextBand() else { return copied }
                    buffer = band
                    position = 0
                } catch {
                    self.error = error
                    return 0
                }
            }
            let take = min(count - copied, buffer.count - position)
            buffer.withUnsafeBytes { source in
                destination.advanced(by: copied).copyMemory(from: source.baseAddress!.advanced(by: position), byteCount: take)
            }
            position += take
            copied += take
        }
        return copied
    }
}

extension OffscreenSession {
    /// Writes the picture as `settings` say to `url` (through a hidden file: nothing is left if it
    /// fails or is cancelled). Any size is drawn by the final pass at that size from the fields,
    /// band by band, never scaled up from a smaller picture.
    public func exportPicture(_ settings: PictureSettings, title: String, to url: URL, control: ExportControl) throws {
        var settings = settings
        if settings.format == .pdf || !isLiquid { settings.transparent = false }
        let layout = settings.layout(canvas: canvasSize)
        try prepareStill()
        let channels = settings.format == .pdf ? 3 : 4
        let encoder = PixelEncoder(colour: settings.colour, bits: settings.bits, channels: channels, transparent: settings.transparent)
        try ExportFiles.write(to: url) { partial in
            if settings.format == .pdf {
                let rect = layout.pictureRect
                let bands = PictureBands(session: self, layout: layout, region: rect, encoder: encoder, control: control)
                try PDFPictureWriter.write(to: partial, page: PDFPictureWriter.page(for: layout), width: rect.width,
                                           height: rect.height, colour: settings.colour, title: title) {
                    try bands.nextBand()
                }
            } else {
                let region = (x: 0, y: 0, width: layout.pixelWidth, height: layout.pixelHeight)
                let bands = PictureBands(session: self, layout: layout, region: region, encoder: encoder, control: control)
                try Self.writeImage(bands: bands, layout: layout, settings: settings, to: partial)
            }
        }
    }

    private static func writeImage(bands: PictureBands, layout: PrintLayout, settings: PictureSettings, to url: URL) throws {
        var callbacks = CGDataProviderSequentialCallbacks(
            version: 0,
            getBytes: { info, buffer, count in
                Unmanaged<PictureBands>.fromOpaque(info!).takeUnretainedValue().read(into: buffer, count: count)
            },
            skipForward: { _, _ in 0 },
            rewind: { _ in },
            releaseInfo: nil)
        let info = Unmanaged.passUnretained(bands).toOpaque()
        guard let provider = CGDataProvider(sequentialInfo: info, callbacks: &callbacks) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let bits = bands.encoder.bits
        let alpha: CGImageAlphaInfo = settings.transparent ? .last : .noneSkipLast
        var bitmap = CGBitmapInfo(rawValue: alpha.rawValue)
        if bits == 16 { bitmap.insert(.byteOrder16Little) }
        guard let image = CGImage(width: layout.pixelWidth, height: layout.pixelHeight, bitsPerComponent: bits,
                                  bitsPerPixel: bits * 4, bytesPerRow: bands.rowBytes, space: settings.colour.colourSpace,
                                  bitmapInfo: bitmap, provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, (settings.format == .tiff ? UTType.tiff : UTType.png)
                .identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var properties: [CFString: Any] = [kCGImagePropertyDPIWidth: layout.dpi, kCGImagePropertyDPIHeight: layout.dpi]
        if settings.format == .tiff {
            properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: 5,
                                                         kCGImagePropertyTIFFXResolution: layout.dpi,
                                                         kCGImagePropertyTIFFYResolution: layout.dpi,
                                                         kCGImagePropertyTIFFResolutionUnit: 2,
                                                         kCGImagePropertyTIFFSoftware: "Penda"]
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        let finished = CGImageDestinationFinalize(destination)
        if let error = bands.error { throw error }
        try bands.control.check()
        guard finished, bands.rowsDone == layout.pixelHeight else { throw CocoaError(.fileWriteUnknown) }
    }
}

// MARK: - Separations

extension OffscreenSession {
    /// Each ink's density 0...1 on a field `longSide` px on its long side (step 4.8), named and
    /// coloured by `inks` (one per ink slot, or per bath colour in marbling). An ink is measured
    /// by drawing it alone and comparing with the bare material, so overlapping glazes each
    /// keep their own; paint, mixed on the canvas, is sorted by colour and measured by thickness.
    public func inkFields(longSide: Int, inks: [ExportInk], control: ExportControl,
                          progress: ClosedRange<Double> = 0...1) throws -> [InkField] {
        let scale = Double(min(longSide, canvasSize.longSide)) / Double(canvasSize.longSide)
        let width = max(Int((Double(canvasSize.width) * scale).rounded()), 1)
        let height = max(Int((Double(canvasSize.height) * scale).rounded()), 1)
        let rect = CanvasMapping.Rect(x: 0, y: 0, width: Double(width), height: Double(height))
        try prepareStill()
        let half = (0..<65536).map { Float(halfBits: UInt16($0)) }
        func render(_ view: InkView) throws -> [Float] {
            let bits = try renderRegion(width: width, height: height,
                                        region: PictureRegion(outputWidth: width, outputHeight: height, canvasRect: rect,
                                                              background: SIMD4(1, 1, 1, 1), inks: view))
            return bits.map { half[Int($0)] }
        }
        func step(_ done: Int, of total: Int) throws {
            try control.progress(progress.lowerBound + (progress.upperBound - progress.lowerBound) * Double(done) / Double(total))
        }
        if isPaint { return try paintFields(width: width, height: height, inks: inks, picture: render(.all)) }
        // Carried water, honey (step D3) and oil (step C5e): each cell in its dominant colour of the artwork's table,
        // one layer per colour shown and one for the scatter field, each named by its hex.
        let carried = try beginCarriedSeparation()
        defer { endCarriedSeparation() }
        let slots: [(index: Int, colour: SIMD3<Float>, scatter: Bool)]
        if let carried {
            slots = carried.layers.map { ($0.index, LinearColor.linearDisplayP3(hex: $0.hex), $0.scatter) }
        } else if isMarbling {
            // The palette's colours as before, then every other colour of the table the bath shows
            // (step C3), in index order.
            let used = try marblingIndicesInUse()
            let paletteCount = material.marbling?.palette.count ?? 0
            slots = marblingPalette.enumerated().compactMap { index, hex in
                hex == MarblingParams.clear || (index >= paletteCount && !used.contains(index + 1))
                    ? nil : (index, LinearColor.linearDisplayP3(hex: hex), false)
            }
        } else if let surface {
            // Paper and silk (step C4c): the live slots as before, then each locked channel that
            // holds a colour, then each folded colour some cell shows (`InkView.only` numbering).
            func entry(_ index: Int, _ ink: InkSlot) -> (index: Int, colour: SIMD3<Float>, scatter: Bool) {
                if case .scatter = ink.mode { return (index, LinearColor.linearDisplayP3(hex: ink.colorHex), true) }
                return (index, LinearColor.linearDisplayP3(hex: ink.colorHex), false)
            }
            let allocator = surface.slots
            let foldedUsed = try foldedIndicesInUse()
            slots = allocator.slotInks.enumerated().map { entry($0, $1) }
                + allocator.lockedInks.enumerated().compactMap { channel, ink in ink.map { entry(4 + channel, $0) } }
                + foldedUsed.sorted().compactMap { number in
                    allocator.foldedInks.indices.contains(number - 1) ? entry(7 + number, allocator.foldedInks[number - 1]) : nil
                }
        } else {
            slots = self.inks.enumerated().map { index, slot in
                if case .scatter = slot.mode { return (index, LinearColor.linearDisplayP3(hex: slot.colorHex), true) }
                return (index, LinearColor.linearDisplayP3(hex: slot.colorHex), false)
            }
        }
        let blank = try render(.none)
        try step(1, of: slots.count + 1)
        var fields: [InkField] = []
        for (done, slot) in slots.enumerated() {
            let alone = try render(.only(slot.index))
            var density = [Float](repeating: 0, count: width * height)
            density.withUnsafeMutableBufferPointer { buffer in
                let out = SendablePointer(base: buffer.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: height) { y in
                    for x in 0..<width {
                        let p = y * width + x, k = p * 4
                        let b = SIMD3(blank[k], blank[k + 1], blank[k + 2])
                        let r = SIMD3(alone[k], alone[k + 1], alone[k + 2])
                        // What the ink looks like at full strength here: over this light, or its own colour.
                        let full = slot.scatter ? slot.colour : b * slot.colour
                        let axis = full - b
                        let length = simd_length_squared(axis)
                        out.base[p] = length > 1e-6 ? min(max(simd_dot(r - b, axis) / length, 0), 1) : 0
                    }
                }
            }
            var ink = inks.indices.contains(slot.index) ? inks[slot.index] : ExportInk(name: "Ink \(slot.index + 1)", colorHex: 0)
            if let layer = carried?.layers.first(where: { $0.index == slot.index }) {
                ink = ExportInk(name: String(format: "#%06X", layer.hex), colorHex: layer.hex)
            }
            if isMarbling, slot.index >= (material.marbling?.palette.count ?? 0) {
                // A colour beyond the palette (step C3): named and coloured by the table.
                let hex = marblingPalette[slot.index] & 0xFF_FFFF
                ink = ExportInk(name: String(format: "#%06X", hex), colorHex: hex)
            }
            if let allocator = surface?.slots, slot.index >= 4 || allocator.allocated[slot.index] {
                // A free colour on paper or silk (step C4c), live, locked or folded: named by its hex.
                let hex = (slot.index < 4 ? allocator.slotInks[slot.index]
                    : slot.index < 8 ? allocator.lockedInks[slot.index - 4]! : allocator.foldedInks[slot.index - 8]).colorHex & 0xFF_FFFF
                ink = ExportInk(name: String(format: "#%06X", hex), colorHex: hex)
            }
            fields.append(InkField(name: ink.name, colorHex: ink.colorHex, width: width, height: height, density: density))
            try step(done + 2, of: slots.count + 1)
        }
        return fields
    }

    /// The folded colours' indices (1...) some cell of the locked absorbance shows as dominant
    /// (step C4c); none before the first fold.
    func foldedIndicesInUse() throws -> Set<Int> {
        guard let values = try lockedAbsorbance() else { return [] }
        var used = Set<Int>()
        for cell in 0..<(values.count / 4) {
            let index = Int(values[cell * 4 + 3].rounded())
            if index > 0 { used.insert(index) }
        }
        return used
    }

    /// The colour indices the marbling picture shows (step C3), from its live picture.
    func marblingIndicesInUse() throws -> Set<Int> {
        guard let picture = try marblingPicture() else { return [] }
        var used = Set<Int>()
        for (index, first) in picture.first.enumerated() {
            used.insert(Int(first))
            if picture.coverage[index] > 0 { used.insert(Int(picture.second[index])) }
        }
        used.remove(0)
        return used
    }

    /// Paint: each painted cell goes to the palette colour nearest its own, its density the paint's
    /// thickness against the thickest 5 %.
    private func paintFields(width: Int, height: Int, inks: [ExportInk], picture: [Float]) throws -> [InkField] {
        let thickness = try paintThickness(width: width, height: height)
        let painted = thickness.filter { $0 > 0.01 }.sorted()
        let reference = painted.isEmpty ? 1 : max(painted[min(Int(Double(painted.count) * 0.95), painted.count - 1)], 0.01)
        let colours = self.inks.map { LinearColor.linearDisplayP3(hex: $0.colorHex) }
        func direction(_ c: SIMD3<Float>) -> SIMD3<Float> {
            let encoded = SIMD3(pow(max(c.x, 0), 1 / 2.2), pow(max(c.y, 0), 1 / 2.2), pow(max(c.z, 0), 1 / 2.2))
            return encoded
        }
        let targets = colours.map(direction)
        var densities = [[Float]](repeating: [Float](repeating: 0, count: width * height), count: colours.count)
        for p in 0..<(width * height) where thickness[p] > 0.01 {
            let c = direction(SIMD3(picture[p * 4], picture[p * 4 + 1], picture[p * 4 + 2]))
            var best = 0, bestDistance = Float.infinity
            for (index, target) in targets.enumerated() {
                // Light and shade on the relief change brightness, not hue: compare with both
                // scaled to the same brightness, plus a little of the brightness itself.
                let scale = (simd_reduce_add(target) + 1e-3) / (simd_reduce_add(c) + 1e-3)
                let distance = simd_distance_squared(c * scale, target) + 0.1 * pow(simd_reduce_add(c - target) / 3, 2)
                if distance < bestDistance { bestDistance = distance; best = index }
            }
            densities[best][p] = min(thickness[p] / reference, 1)
        }
        return colours.indices.map { index in
            let ink = inks.indices.contains(index) ? inks[index] : ExportInk(name: "Ink \(index + 1)", colorHex: 0)
            return InkField(name: ink.name, colorHex: ink.colorHex, width: width, height: height, density: densities[index])
        }
    }

    /// Paint thickness (canvas px) resampled to `width` × `height` (bilinear); zeros without paint.
    func paintThickness(width: Int, height: Int) throws -> [Float] {
        guard let (values, size) = try paintHeight() else { return [Float](repeating: 0, count: width * height) }
        var out = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let fy = min(max((Double(y) + 0.5) / Double(height) * Double(size.height) - 0.5, 0), Double(size.height - 1))
            let y0 = Int(fy), y1 = min(y0 + 1, size.height - 1), ty = Float(fy - Double(y0))
            for x in 0..<width {
                let fx = min(max((Double(x) + 0.5) / Double(width) * Double(size.width) - 0.5, 0), Double(size.width - 1))
                let x0 = Int(fx), x1 = min(x0 + 1, size.width - 1), tx = Float(fx - Double(x0))
                let top = values[y0 * size.width + x0] * (1 - tx) + values[y0 * size.width + x1] * tx
                let bottom = values[y1 * size.width + x0] * (1 - tx) + values[y1 * size.width + x1] * tx
                out[y * width + x] = max(top * (1 - ty) + bottom * ty, 0)
            }
        }
        return out
    }

    /// The field size the machine exports work at.
    public static let vectorFieldLongSide = 2048

    /// Writes the inks as an SVG for a plotter or CNC; returns its layers.
    @discardableResult
    public func exportVectors(_ settings: VectorSettings, inks: [ExportInk], title: String, to url: URL,
                              control: ExportControl) throws -> [Vectoriser.Layer] {
        let fields = try inkFields(longSide: Self.vectorFieldLongSide, inks: inks, control: control, progress: 0...0.6)
        let layers = try Vectoriser.layers(fields, settings: settings, cancelled: { control.isCancelled })
        try control.progress(0.9)
        let height = settings.width * Double(canvasSize.height) / Double(canvasSize.width)
        let text = Vectoriser.svg(layers, title: title, width: settings.width, height: height, lineWidth: settings.lineWidth)
        try ExportFiles.write(to: url) { partial in
            try control.check()
            try Data(text.utf8).write(to: partial)
        }
        try control.progress(1)
        return layers
    }

    /// The relief's heights 0...1 on a field `longSide` px long: paint's thickness on canvas and
    /// linen, all the inks' density elsewhere (darker, higher).
    public func reliefHeights(longSide: Int, inks: [ExportInk], control: ExportControl,
                              progress: ClosedRange<Double> = 0...1) throws -> (values: [Float], width: Int, height: Int) {
        if isPaint {
            let scale = Double(min(longSide, canvasSize.longSide)) / Double(canvasSize.longSide)
            let width = max(Int((Double(canvasSize.width) * scale).rounded()), 1)
            let height = max(Int((Double(canvasSize.height) * scale).rounded()), 1)
            let thickness = try paintThickness(width: width, height: height)
            try control.progress(progress.upperBound)
            return (thickness, width, height)
        }
        let fields = try inkFields(longSide: longSide, inks: inks, control: control, progress: progress)
        guard let first = fields.first else { return ([], 0, 0) }
        var total = [Float](repeating: 0, count: first.density.count)
        for field in fields {
            for index in total.indices { total[index] = min(total[index] + field.density[index], 1) }
        }
        return (total, first.width, first.height)
    }

    /// Writes the relief as binary STL; returns its mesh.
    @discardableResult
    public func exportRelief(_ settings: ReliefSettings, inks: [ExportInk], title: String, to url: URL,
                             control: ExportControl) throws -> ReliefMesh {
        let heights = try reliefHeights(longSide: Self.vectorFieldLongSide, inks: inks, control: control, progress: 0...0.4)
        guard heights.width > 0 else { throw CocoaError(.fileWriteUnknown) }
        let aspect = Double(canvasSize.height) / Double(canvasSize.width)
        let mesh = ReliefMesh(values: heights.values, width: heights.width, height: heights.height, settings: settings,
                              physicalAspect: aspect)
        try control.progress(0.5)
        try ExportFiles.write(to: url) { partial in
            try mesh.writeSTL(to: partial, name: title) { try control.progress(0.5 + 0.5 * $0) }
        }
        try control.progress(1)
        return mesh
    }
}
