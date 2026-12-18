import CoreGraphics
import Foundation
import ImageIO
@testable import PendaEngine
import PendaScenes
import simd
import Testing

/// Step BC1: a base colour for every canvas (the water, the bath, the size or the paper under the
/// paint). No base keeps every pin; the base is saved, undone, exported, and light paint shows on
/// a dark base.
@Suite("BaseColourTests", .serialized, .gpuHeavy)
@MainActor
struct BaseColourTests {
    static let library = MaterialLibrary()
    static let night: UInt32 = 0x0B0D12

    // MARK: Pins

    /// Every pinned scene, played with no base set, keeps its pinned state hash.
    @Test(arguments: PinnedHashes.scenes.map(\.scene))
    func noBaseKeepsThePins(_ name: String) throws {
        let scene = try #require(Scenes.scene(named: name))
        let end = min(scene.frameTimes.max() ?? 8, 8)
        let session = try OffscreenSession(definition: Self.library.material(id: scene.materialID))
        session.options = ToolOptions()
        try SceneMeasures.play(scene, on: session, times: [end]) { _, _ in }
        #expect(session.baseColour == nil)
        #expect(try session.settleForPin())
        let expected = try #require(PinnedHashes.scenes.first { $0.scene == name }?.hash)
        #expect(try session.stateHash() == expected, "\(name)")
    }

    /// No base draws exactly the material's own picture; a base changes only the picture, never the state.
    @Test(arguments: ["water", "oil-on-water", "watercolour-paper", "canvas", "marbling"])
    func baseIsOnlyThePicture(_ id: String) throws {
        let session = try OffscreenSession(definition: Self.library.material(id: id))
        try session.run(until: 0.25)
        let plain = try session.render(width: 640, height: 360)
        let state = try session.stateHash()
        session.setBaseColour(Self.night)
        let based = try session.render(width: 640, height: 360)
        #expect(based != plain, "\(id): the base shows")
        #expect(try session.stateHash() == state, "\(id): the base is not state")
        session.setBaseColour(nil)
        #expect(try session.render(width: 640, height: 360) == plain, "\(id): no base is the material's own, exactly")
    }

    // MARK: File

    @Test func fileRoundTripKeepsTheBase() throws {
        let definition = Self.library.material(id: "water")
        let session = try OffscreenSession(definition: definition)
        try session.run(until: 0.25)
        session.setBaseColour(Self.night)
        let snapshot = try session.captureArtwork()
        #expect(snapshot.baseColour == Self.night)
        let data = try snapshot.data()
        let read = try ArtworkSnapshot(data: data)
        #expect(read.baseColour == Self.night)
        let opened = try OffscreenSession(definition: definition)
        try opened.restoreArtwork(read)
        #expect(opened.baseColour == Self.night)
        #expect(try opened.render(width: 640, height: 360) == session.render(width: 640, height: 360))

        // A file without a base opens with the material's own.
        let plain = try OffscreenSession(definition: definition)
        try plain.run(until: 0.25)
        let old = try ArtworkSnapshot(data: plain.captureArtwork().data())
        #expect(old.baseColour == nil)
        let reopened = try OffscreenSession(definition: definition)
        reopened.setBaseColour(0xC9A27A)
        try reopened.restoreArtwork(old)
        #expect(reopened.baseColour == nil)
        #expect(reopened.shownBaseColour == BaseColour.materialDefault(reopened.material))
    }

    // MARK: Undo

    @Test func baseChangeIsOneUndoStep() throws {
        let session = try OffscreenSession(definition: Self.library.material(id: "oil-on-water"))
        try session.run(until: 0.25)
        let state = try session.stateHash()
        let plain = try session.render(width: 640, height: 360)
        session.changeBaseColour(0x3A3F47)
        #expect(session.undoName == BaseColourStep.name)
        session.changeBaseColour(Self.night)
        let night = try session.render(width: 640, height: 360)
        #expect(try session.undo() == BaseColourStep.name)
        #expect(session.baseColour == 0x3A3F47)
        #expect(try session.undo() == BaseColourStep.name)
        #expect(session.baseColour == nil)
        #expect(try session.render(width: 640, height: 360) == plain)
        #expect(try session.redo() == BaseColourStep.name)
        #expect(try session.redo() == BaseColourStep.name)
        #expect(session.baseColour == Self.night)
        #expect(try session.render(width: 640, height: 360) == night)
        #expect(try session.stateHash() == state, "the canvas is not rewritten")
        // The same base again is no step.
        session.changeBaseColour(Self.night)
        #expect(try session.undo() == BaseColourStep.name)
        #expect(session.baseColour == 0x3A3F47)
    }

    // MARK: Export

    /// The first pixel's 8-bit RGB of a picture file.
    static func corner(_ url: URL) throws -> (UInt8, UInt8, UInt8) {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        // The image's top-left pixel only, drawn 1:1 into the one-pixel context.
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: -CGFloat(image.height - 1), width: CGFloat(image.width), height: CGFloat(image.height)))
        return (pixel[0], pixel[1], pixel[2])
    }

    @Test(arguments: ["water", "watercolour-paper", "oil-on-water"])
    func printCornerIsTheBase(_ id: String) throws {
        let session = try OffscreenSession(definition: Self.library.material(id: id))
        try session.run(until: 0.25)
        session.setBaseColour(0x3A3F47)
        var settings = PictureSettings()
        settings.size = .paper(PaperSize.standard[0])
        settings.dpi = 72
        settings.format = .png
        settings.colour = .sRGB
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("penda-bc1-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("print.png")
        try session.exportPicture(settings, title: "Base", to: url, control: ExportControl())
        let (r, g, b) = try Self.corner(url)
        #expect(abs(Int(r) - 0x3A) <= 1 && abs(Int(g) - 0x3F) <= 1 && abs(Int(b) - 0x47) <= 1,
                "\(id): corner \(r) \(g) \(b), base 3A 3F 47")
    }

    // MARK: Light paint on a dark base

    /// sRGB-encoded luminance (Rec. 709 weights on the encoded values, as the PNG holds them).
    static func luminance(_ pixels: [UInt16], _ index: Int) -> Double {
        func encoded(_ bits: UInt16) -> Double {
            let value = Double(Float(Float16(bitPattern: bits)))
            let linear = value.isNaN ? 0 : min(max(value, 0), 1)
            return linear <= 0.003_130_8 ? linear * 12.92 : 1.055 * Foundation.pow(linear, 1 / 2.4) - 0.055
        }
        return 0.2126 * encoded(pixels[index * 4]) + 0.7152 * encoded(pixels[index * 4 + 1]) + 0.0722 * encoded(pixels[index * 4 + 2])
    }

    /// Plays a BC1 scene to its frame; the picture at the canvas's own size and the ink amount field.
    static func play(_ name: String) throws -> (session: OffscreenSession, pixels: [UInt16],
                                                field: (width: Int, height: Int, density: [Float])) {
        let scene = try #require(Scenes.scene(named: name))
        let session = try OffscreenSession(definition: library.material(id: scene.materialID),
                                           canvas: scene.canvas ?? OffscreenSession.canvas)
        try SceneMeasures.play(scene, on: session, times: [scene.defaultSeconds]) { _, _ in }
        #expect(session.baseColour == night)
        let canvas = session.canvasSize
        return (session, try session.render(width: canvas.width, height: canvas.height), try session.inkTotal())
    }

    /// The mean luminance of the canvas pixels where the ink field is above `threshold`, within
    /// `radius` of one of `centres` (all of the canvas when none).
    static func meanLuminance(_ played: (session: OffscreenSession, pixels: [UInt16], field: (width: Int, height: Int, density: [Float])),
                              threshold: Float, centres: [SIMD2<Float>] = [], radius: Float = 0) -> (mean: Double, count: Int) {
        let canvas = played.session.canvasSize
        var total = 0.0, count = 0
        for y in 0..<canvas.height {
            for x in 0..<canvas.width {
                let point = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                if !centres.isEmpty, !centres.contains(where: { simd_distance($0, point) <= radius }) { continue }
                let fx = min(Int(point.x / Float(canvas.width) * Float(played.field.width)), played.field.width - 1)
                let fy = min(Int(point.y / Float(canvas.height) * Float(played.field.height)), played.field.height - 1)
                guard played.field.density[fy * played.field.width + fx] > threshold else { continue }
                total += luminance(played.pixels, y * canvas.width + x)
                count += 1
            }
        }
        return (count > 0 ? total / Double(count) : 0, count)
    }

    @Test func pearlOilIsBrightOnNight() throws {
        let played = try Self.play("bc1-oil-dark")
        let pearl = Self.meanLuminance(played, threshold: 0.5, centres: Scenes.bc1PearlDrops.map(\.centre), radius: 120)
        let base = Self.meanLuminance(played, threshold: -1, centres: [SIMD2(60, 60)], radius: 40)
        print("BC1 pearl oil on #0B0D12: mean luminance \(pearl.mean) over \(pearl.count) px; bare base \(base.mean)")
        #expect(pearl.count > 5000)
        // Step OL2: oil is a clear lens, 0.30 cover in its middle, so the pearl is a pale veil over
        // the night water with a bright rim and highlight (it was flat at about 0.75).
        #expect(pearl.mean > 0.5)
        #expect(pearl.mean > base.mean + 0.45, "the pearl is far lighter than the bare night water")
    }

    /// sRGB-encoded luminance of an sRGB colour (as `luminance`).
    static func luminance(hex: UInt32) -> Double {
        0.2126 * Double(hex >> 16 & 0xFF) / 255 + 0.7152 * Double(hex >> 8 & 0xFF) / 255 + 0.0722 * Double(hex & 0xFF) / 255
    }

    /// The mean luminance of the canvas pixels with no oil (the field at most `threshold`).
    static func bareLuminance(_ played: (session: OffscreenSession, pixels: [UInt16], field: (width: Int, height: Int, density: [Float])),
                              threshold: Float = 1e-3) -> (mean: Double, count: Int) {
        let canvas = played.session.canvasSize
        var total = 0.0, count = 0
        for y in 0..<canvas.height {
            for x in 0..<canvas.width {
                let fx = min(x * played.field.width / canvas.width, played.field.width - 1)
                let fy = min(y * played.field.height / canvas.height, played.field.height - 1)
                guard played.field.density[fy * played.field.width + fx] <= threshold else { continue }
                total += luminance(played.pixels, y * canvas.width + x)
                count += 1
            }
        }
        return (count > 0 ? total / Double(count) : 0, count)
    }

    /// Step BC2: on #0B0D12 the bare water is the base, its tray light within 0.04 in luminance;
    /// the pearl body stays bright.
    @Test func bc2BareWaterIsTheNightBase() throws {
        let played = try Self.play("bc2-oil-night")
        let bare = Self.bareLuminance(played)
        let base = Self.luminance(hex: Self.night)
        let pearl = Self.meanLuminance(played, threshold: 0.5, centres: [Scenes.bc2Pearl.centre], radius: 300)
        print("BC2 oil on #0B0D12: bare water \(bare.mean) over \(bare.count) px, base \(base); pearl body \(pearl.mean) over \(pearl.count) px")
        #expect(bare.count > 1_000_000)
        #expect(abs(bare.mean - base) <= 0.04)
        #expect(pearl.count > 100_000)
        // Step OL2: a clear lens over the night water (see pearlOilIsBrightOnNight).
        #expect(pearl.mean > 0.5)
        #expect(pearl.mean > bare.mean + 0.45)
    }

    /// Step BC2: on Cream the bare water stays the light base it was (the reflection's share of
    /// the material's own water, as before), and the pearl shows.
    @Test func bc2BareWaterOnCream() throws {
        let scene = try #require(Scenes.scene(named: "bc2-oil-cream"))
        let session = try OffscreenSession(definition: Self.library.material(id: scene.materialID),
                                           canvas: scene.canvas ?? OffscreenSession.canvas)
        try SceneMeasures.play(scene, on: session, times: [scene.defaultSeconds]) { _, _ in }
        let canvas = session.canvasSize
        let played = (session, try session.render(width: canvas.width, height: canvas.height), try session.inkTotal())
        let bare = Self.bareLuminance(played)
        let base = Self.luminance(hex: 0xEFE6D2)
        print("BC2 oil on #EFE6D2: bare water \(bare.mean) over \(bare.count) px, base \(base)")
        #expect(abs(bare.mean - base) <= 0.06)
    }

    @Test func whiteInkLightensNightWater() throws {
        var played = try Self.play("bc1-water-dark")
        // White and pale inks scatter: their amount is the scatter field, summed over its slots.
        let fields = try played.session.liquidFields()
        let scatter = try #require(fields.scatter)
        let channels = scatter.count / (fields.width * fields.height)
        played.field = (fields.width, fields.height, (0..<(fields.width * fields.height)).map { cell in
            (0..<channels).reduce(Float(0)) { $0 + Float(Float16(bitPattern: scatter[cell * channels + $1])) }
        })
        let white = Self.meanLuminance(played, threshold: 0.3)
        let base = Self.meanLuminance(played, threshold: -1, centres: [SIMD2(60, 60)], radius: 40)
        print("BC1 white ink in water on #0B0D12: mean luminance \(white.mean) over \(white.count) px; bare base \(base.mean)")
        #expect(white.count > 5000)
        #expect(white.mean > 0.5)
        #expect(white.mean > base.mean + 0.3, "the white lightens the bare night water")
    }
}
