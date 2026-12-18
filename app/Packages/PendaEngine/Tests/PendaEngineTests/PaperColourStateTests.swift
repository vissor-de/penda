import CoreGraphics
import Foundation
import ImageIO
import simd
import Testing
@testable import PendaEngine

/// Step C4c: free colour on paper and silk in undo, files and export. A lock is an undo step of
/// its own; files carry the slots, the pick and the locked layers; separations and SVG layers
/// take each live, locked and folded colour.
@Suite("PaperColourStateTests", .serialized, .gpuHeavy)
struct PaperColourStateTests {
    typealias Base = PaperColourTests
    static let materials = PaperColourTests.materials
    static let colours = PaperColourTests.colours

    /// The picture as the half floats the presenter writes (byte comparisons).
    static func picture(_ session: OffscreenSession) throws -> [UInt16] {
        try session.render(width: session.canvasSize.width / 2, height: session.canvasSize.height / 2)
    }

    /// Colours 0..<count, each painted with a broad stroke and dried before the next. Returns the
    /// picture just before each undo step the script records (a lock's, then a stroke's), and the
    /// picture at the end.
    static func paint(_ session: OffscreenSession, count: Int, definition: MaterialDefinition,
                      record: Bool = true) throws -> (before: [[UInt16]], names: [String], end: [UInt16]) {
        var before: [[UInt16]] = [], names: [String] = []
        for n in 0..<count {
            let steps = session.undoCount
            let ahead = record ? try picture(session) : []
            Base.pick(session, colours[n], definition)
            if session.undoCount > steps {
                before.append(ahead)
                names.append(session.undoName ?? "")
            }
            if record { before.append(try picture(session)) }
            try Base.stroke(session, id: UInt64(n + 1), at: Base.place(n))
            names.append(session.undoName ?? "")
            try Base.dry(session)
        }
        return (before, names, record ? try picture(session) : [])
    }

    // MARK: Undo

    /// Five colours with a lock between: undo to the start and redo to the end, every picture as
    /// it was; past the lock nothing is locked (the colour is not shown twice).
    @Test(arguments: materials)
    func undoAcrossALock(_ definition: MaterialDefinition) throws {
        let session = try Base.session(definition)
        let slots = try #require(session.paperSlots)
        let script = try Self.paint(session, count: 5, definition: definition)
        #expect(slots.lockCount == 1)
        #expect(script.names.filter { $0 == OffscreenSession.lockStepName }.count == 1)
        #expect(session.undoCount == script.before.count)
        let lockStep = try #require(script.names.firstIndex(of: OffscreenSession.lockStepName))
        var mismatches: [String] = []
        for k in stride(from: script.before.count - 1, through: 0, by: -1) {
            try session.undo()
            if try Self.picture(session) != script.before[k] { mismatches.append("undo to \(k)") }
            if k == lockStep {
                // Before the lock: nothing locked, slot 0 holds its first colour's paint again.
                #expect(slots.lockedInks.allSatisfy { $0 == nil })
                #expect(slots.locked == nil)
                #expect(slots.slotInks[0].colorHex == Self.colours[0])
            }
        }
        let pictures = script.before + [script.end]
        for k in 1..<pictures.count {
            try session.redo()
            if try Self.picture(session) != pictures[k] { mismatches.append("redo to \(k)") }
        }
        #expect(slots.lockCount == 1 && slots.lockedInks[0]?.colorHex == Self.colours[0])
        print("C4C-UNDO \(definition.id): \(script.before.count) steps (\(script.names.joined(separator: ", "))), mismatches \(mismatches)")
        #expect(mismatches.isEmpty)
    }

    /// Nine colours on watercolour paper (five locks, the last folding the first colour): undo
    /// past the fold to the start and redo, every picture as it was.
    @Test func undoAcrossAFold() throws {
        let definition = MaterialDefinition.watercolourPaper
        let session = try Base.session(definition)
        let slots = try #require(session.paperSlots)
        let script = try Self.paint(session, count: 9, definition: definition)
        #expect(slots.lockCount == 5 && slots.foldCount == 1)
        var mismatches: [String] = []
        for k in stride(from: script.before.count - 1, through: 0, by: -1) {
            try session.undo()
            if try Self.picture(session) != script.before[k] { mismatches.append("undo to \(k)") }
        }
        #expect(slots.folded == nil && slots.locked == nil)
        let pictures = script.before + [script.end]
        for k in 1..<pictures.count {
            try session.redo()
            if try Self.picture(session) != pictures[k] { mismatches.append("redo to \(k)") }
        }
        #expect(slots.foldCount == 1 && slots.folded != nil)
        print("C4C-FOLD-UNDO: \(script.before.count) steps, mismatches \(mismatches)")
        #expect(mismatches.isEmpty)
    }

    // MARK: Files

    /// Nine colours (five locks, one fold) saved and opened: the same picture and state, and the
    /// next pick takes the same slot, locking the same colour.
    @Test(arguments: materials)
    func saveAndOpen(_ definition: MaterialDefinition) throws {
        let original = try Base.session(definition)
        _ = try Self.paint(original, count: 9, definition: definition, record: false)
        let slots = try #require(original.paperSlots)
        #expect(slots.lockCount == 5 && slots.foldCount == 1)
        let file = try original.captureArtwork().data()
        let reopened = try OffscreenSession(definition: definition)
        try reopened.restoreArtwork(try ArtworkSnapshot(data: file))
        let opened = try #require(reopened.paperSlots)
        #expect(try reopened.stateHash() == original.stateHash())
        let same = try Self.picture(reopened) == Self.picture(original)
        #expect(same)
        #expect(reopened.paintColour == original.paintColour)
        #expect(opened.lockedInks == slots.lockedInks && opened.foldedInks == slots.foldedInks)

        // The next pick, and a stroke with it, in both.
        for session in [original, reopened] {
            try session.run(until: session.time + 0.1)
            Base.pick(session, 0x7A4E2D, definition)
            try Base.stroke(session, id: 40, at: Base.place(9))
        }
        print("C4C-FILE \(definition.id): \(file.count) bytes; picture same \(same); next pick slot "
            + "\(String(describing: slots.strokeSlot)) / \(String(describing: opened.strokeSlot)), locks \(slots.lockCount) / \(opened.lockCount)")
        #expect(opened.strokeSlot == slots.strokeSlot)
        #expect(opened.lockCount == slots.lockCount && opened.foldCount == slots.foldCount)
        #expect(try reopened.stateHash() == original.stateHash())
    }

    /// A file without slot state (as every file saved before step C4c): it opens with the
    /// material's own inks and nothing locked, its state hashing as when it was saved, even into a
    /// session holding locked paint.
    @Test(arguments: materials)
    func oldFileOpensAsBefore(_ definition: MaterialDefinition) throws {
        let old = try Base.session(definition)
        for n in 0..<3 {
            old.inkSlot = n
            try Base.stroke(old, id: UInt64(n + 1), at: Base.place(n))
        }
        try Base.dry(old)
        let hash = try old.stateHash()
        let saved = try old.captureArtwork()
        let carrier = try #require(try JSONSerialization.jsonObject(with: saved.header.carrier) as? [String: Any])
        #expect(carrier["slots"] == nil, "no slot state with no colour picked")

        let session = try Base.session(definition)
        _ = try Self.paint(session, count: 5, definition: definition, record: false)
        #expect(session.paperSlots?.locked != nil)
        try session.restoreArtwork(try ArtworkSnapshot(data: saved.data()))
        let slots = try #require(session.paperSlots)
        #expect(slots.slotInks == slots.baseInks)
        #expect(slots.locked == nil && slots.folded == nil && slots.picked == nil)
        let reopened = try session.stateHash()
        print("C4C-OLD \(definition.id): saved \(hash.prefix(16)) opened \(reopened.prefix(16))")
        #expect(reopened == hash)
        #expect(try Self.picture(session) == Self.picture(old))
    }

    // MARK: Export

    /// The nine-colour paper scene exported as a 16-bit TIFF at the canvas's size (in bands of
    /// 2^20 pixels) is the normal render within 1/255 a channel, as ExportTests holds pictures.
    @Test func bandedExportReadsTheLockedLayers() throws {
        let definition = MaterialDefinition.watercolourPaper
        let session = try Base.session(definition)
        _ = try Self.paint(session, count: 9, definition: definition, record: false)
        #expect(session.paperSlots?.folded != nil)
        let size = session.canvasSize
        let normal = try session.render(width: size.width, height: size.height)
        var settings = PictureSettings()
        settings.sixteenBit = true
        settings.format = .tiff
        let url = ExportFiles.uniqueURL(in: ExportTests.folder, name: "nine colours", fileExtension: "tiff")
        try session.exportPicture(settings, title: "Nine colours", to: url, control: ExportControl())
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
        let bytesPerRow = image.bytesPerRow, channels = image.bitsPerPixel / 16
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
        let bands = (size.height + (1 << 20) / size.width - 1) / ((1 << 20) / size.width)
        print("C4C-BANDS: \(bands) bands, worst \(worst) of 65535 (1/255 = 257)")
        #expect(worst <= 257)
    }

    /// The nine-colour paper scene's SVG outlines: a layer per colour, each of the nine hexes.
    @Test func svgHasEveryColour() throws {
        let definition = MaterialDefinition.watercolourPaper
        let session = try Base.session(definition)
        _ = try Self.paint(session, count: 9, definition: definition, record: false)
        var settings = VectorSettings()
        settings.mode = .outline
        settings.width = 200
        let url = ExportFiles.uniqueURL(in: ExportTests.folder, name: "nine colours", fileExtension: "svg")
        let layers = try session.exportVectors(settings, inks: ExportTests.inks, title: "Nine colours", to: url, control: ExportControl())
        defer { try? FileManager.default.removeItem(at: url) }
        let text = try String(contentsOf: url, encoding: .utf8)
        let missing = Self.colours.filter { !text.contains(String(format: "#%06X", $0)) }
        print("C4C-SVG: \(layers.count) layers (\(layers.map(\.name).joined(separator: " "))), missing \(missing.map { String(format: "%06X", $0) })")
        #expect(missing.isEmpty)
        #expect(layers.count == 9)
    }
}
