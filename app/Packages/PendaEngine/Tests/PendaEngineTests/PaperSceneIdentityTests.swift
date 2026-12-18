import Foundation
import Testing
import CryptoKit
@testable import PendaEngine
import PendaScenes

/// Step 3.58: the tile region and the skipped channels change no result. Every paper scene
/// (watercolour paper, rice paper, silk) played as the app runs it, and over the whole grid with
/// every channel (as 3.27 to 3.57 matched bit for bit), ends in the same state, every texture bit
/// for bit, and draws the same picture.
@Suite("Paper scene identity", .serialized, .gpuHeavy)
struct PaperSceneIdentityTests {
    static let paperScenes: [String] = Scenes.allNames.filter {
        ["watercolour-paper", "rice-paper", "silk"].contains(Scenes.materialID(ofScene: $0) ?? "")
    }

    /// The scene's GPU state at its last frame (at most `limit` seconds): a hash per texture and
    /// buffer (the CPU flags differ by design; the brush's laid-pigment sums are float atomics).
    static func play(_ name: String, wholeGrid: Bool, limit: Double = 8) throws -> [String: String] {
        let scene = try #require(Scenes.scene(named: name))
        let definition = MaterialLibrary().material(id: scene.materialID)
        let session = try OffscreenSession(definition: definition)
        session.surface?.wholeGridRegion = wholeGrid
        session.useAllChannels(wholeGrid)
        let end = min(scene.frameTimes.max() ?? limit, limit)
        try SceneMeasures.play(scene, on: session, times: [end]) { _, _ in }
        var parts = try session.stateParts().resources
        // The picture too, at a third of the canvas (each pixel samples every channel).
        let pixels = try session.render(width: 1280, height: 720)
        parts["picture"] = pixels.withUnsafeBytes { SHA256.hash(data: Data($0)).map { String(format: "%02x", $0) }.joined() }
        parts["SurfaceSimulation.brushLaidBuffer"] = nil
        return parts
    }

    @Test(arguments: paperScenes)
    func sceneMatchesTheWholeGrid(_ name: String) throws {
        let tiles = try Self.play(name, wholeGrid: false)
        let whole = try Self.play(name, wholeGrid: true)
        let differing = whole.keys.filter { tiles[$0] != whole[$0] }.sorted()
        print("SCENE-IDENTITY \(name): \(whole.count) fields, differing \(differing)")
        #expect(differing.isEmpty)
    }
}
