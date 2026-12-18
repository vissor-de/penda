import Foundation
@testable import PendaEngine
import Testing

/// Step 4.7: an artwork's state saved and opened again resumes exactly.
@Suite("Artworks", .serialized, .gpuHeavy)
struct ArtworkTests {
    /// Every material: the reopened state hashes as the saved one, and two more seconds on it
    /// equal two more seconds without saving.
    @Test(arguments: UndoTests.cases)
    func saveAndReopen(_ item: UndoTests.Case) throws {
        let size = OffscreenSession.canvas
        let original = try OffscreenSession(definition: item.definition, canvas: size)
        try original.run(until: 0.25)
        try CanvasSizeTests.play(original, item.tools, size: size)
        try original.run(until: original.time + 0.3)
        let started = Date()
        let saved = try original.captureArtwork()
        let file = try saved.data()
        let captureSeconds = Date().timeIntervalSince(started)
        let hash = try original.stateHash()

        let reopened = try OffscreenSession(definition: item.definition, canvas: size)
        try reopened.restoreArtwork(try ArtworkSnapshot(data: file))
        #expect(try reopened.stateHash() == hash, "\(item.name) reopened")
        #expect(abs(reopened.time - original.time) < 1e-9)

        try original.run(until: original.time + 2)
        try reopened.run(until: reopened.time + 2)
        #expect(try reopened.stateHash() == original.stateHash(), "\(item.name) two seconds on")
        print(String(format: "ARTWORK-BYTES %@ raw %d state %d (%.1f%%) capture %.2f s", item.name, saved.rawLength, file.count,
                     100 * Double(file.count) / Double(max(saved.rawLength, 1)), captureSeconds))
    }

    /// A state does not open into another canvas size or material.
    @Test func layoutMustMatch() throws {
        let water = try OffscreenSession(definition: .water, canvas: OffscreenSession.canvas)
        try water.run(until: 0.1)
        let saved = try water.captureArtwork()
        let paper = try OffscreenSession(definition: .watercolourPaper, canvas: OffscreenSession.canvas)
        #expect(throws: ArtworkStateError.self) { try paper.restoreArtwork(saved) }
        #expect(throws: ArtworkStateError.self) { try ArtworkSnapshot(data: Data("not a state".utf8)) }
    }

    /// The thumbnail is a PNG 512 px on its long side.
    @Test func thumbnail() throws {
        let session = try OffscreenSession(definition: .water, canvas: OffscreenSession.canvas)
        try session.run(until: 0.1)
        let png = try session.thumbnailPNG()
        #expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        #expect(ArtworkImage.thumbnailSize(canvas: GridSize(width: 3840, height: 2160)) == GridSize(width: 512, height: 288))
        #expect(ArtworkImage.thumbnailSize(canvas: GridSize(width: 2160, height: 3840)) == GridSize(width: 288, height: 512))
    }
}
