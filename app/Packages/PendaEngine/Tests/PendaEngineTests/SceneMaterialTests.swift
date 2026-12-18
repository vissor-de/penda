import Foundation
import Testing
import PendaEngine
import PendaScenes

/// Step 3.56: every scene declares the material it is played on, and penda-preview uses it unless
/// --material is given (3.55's previews were rendered on water by accident).
@Suite("Scene materials", .gpuHeavy)
struct SceneMaterialTests {
    /// The package's built penda-preview (swift test builds it with the tests).
    static var preview: URL {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return package.appendingPathComponent(".build/debug/penda-preview")
    }

    @Test func everySceneDeclaresALoadedMaterial() {
        let library = MaterialLibrary()
        for name in Scenes.allNames {
            let declared = Scenes.materialID(ofScene: name)
            #expect(declared != nil, "\(name) declares no material")
            #expect(library.materials.contains { $0.id == declared }, "\(name): \(declared ?? "none") is not a material")
            #expect(Scenes.scene(named: name)?.materialID == declared)
        }
        #expect(Scenes.materialID(ofScene: "linen-drybrush") == "linen")
        #expect(Scenes.materialID(ofScene: "suminagashi") == "suminagashi")
    }

    /// Each scene rendered at 0 s without --material records its declared material in its JSON;
    /// an explicit --material that differs is used, with a warning naming both.
    @Test func previewsRecordTheScenesOwnMaterial() throws {
        try #require(FileManager.default.isExecutableFile(atPath: Self.preview.path), "penda-preview is not built")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("penda-scene-materials-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func render(_ name: String, extra: [String] = []) throws -> (ids: [String], output: String) {
            let folder = root.appendingPathComponent(name + extra.joined())
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let process = Process()
            process.executableURL = Self.preview
            // "light" renders its light variants at 10 s whatever --seconds says.
            process.arguments = [name, "--out", folder.path, "--seconds", "0", "--size", "64x36"] + extra
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let output = String(decoding: data, as: UTF8.self)
            #expect(process.terminationStatus == 0, "\(name): \(output)")
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }
            let ids = try files.map { url -> String in
                let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
                return object?["materialID"] as? String ?? "none"
            }
            return (ids, output)
        }
        for name in Scenes.allNames {
            let declared = try #require(Scenes.materialID(ofScene: name))
            let (ids, output) = try render(name)
            #expect(!ids.isEmpty, "\(name) wrote no JSON")
            #expect(ids.allSatisfy { $0 == declared }, "\(name): \(ids), declared \(declared)")
            #expect(!output.contains("Warning:"), "\(name): \(output)")
        }
        let (ids, output) = try render("linen-drybrush", extra: ["--material", "canvas"])
        #expect(ids == ["canvas"])
        #expect(output.contains("Warning: --material canvas overrides linen-drybrush's own material linen."))
    }
}
