import Foundation
import Testing
@testable import PendaEngine

/// The bundled material files: they load, round-trip, validate and match their Swift copies.
@Suite("Material files", .mainRun)
struct MaterialTests {
    /// The engine's bundled files: the test bundle does not hold them, so they are read from the source tree.
    static var sourceURLs: [URL] {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/PendaEngine/Materials")
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .sorted { $0.path < $1.path }
    }

    @Test func everyBundledMaterialLoadsRoundTripsAndValidates() throws {
        let library = MaterialLibrary()
        let files = Self.sourceURLs
        print("Materials: \(library.materials.map(\.id)) loaded; files \(files.map(\.lastPathComponent))")
        #expect(files.count >= 2)
        #expect(library.materials.map(\.id) == files.map { $0.deletingPathExtension().lastPathComponent })
        for url in files {
            let decoded = try MaterialLibrary.load(url)
            let encoded = try MaterialLibrary.encode(decoded)
            let again = try JSONDecoder().decode(MaterialDefinition.self, from: encoded)
            #expect(again == decoded, "\(url.lastPathComponent) does not round-trip")
            #expect(decoded.validationErrors().isEmpty)
            #expect(library.material(id: decoded.id) == decoded, "\(url.lastPathComponent) differs from the library's copy")
        }
    }

    @Test func filesMatchTheirSwiftCopies() throws {
        let library = MaterialLibrary()
        #expect(library.material(id: "water") == MaterialDefinition.water)
        #expect(library.material(id: "honey") == MaterialDefinition.honey)
        #expect(library.material(id: "watercolour-paper") == MaterialDefinition.watercolourPaper)
        #expect(library.material(id: "water").params.rippleStrength == 0)
        #expect(library.material(id: "honey").params.rippleStrength == 0)
    }

    @Test func everyFieldIsInTheFile() throws {
        // Remove each top-level key in turn: decoding must fail, so no field is optional.
        for url in Self.sourceURLs {
            let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            // A preset's `parent` (step 3.54) is the one optional key: without it the file is a
            // material of its own.
            for key in object.keys where key != "parent" {
                var missing = object
                missing[key] = nil
                let data = try JSONSerialization.data(withJSONObject: missing)
                #expect(throws: (any Error).self, "\(url.lastPathComponent) decodes without \(key)") {
                    try JSONDecoder().decode(MaterialDefinition.self, from: data)
                }
            }
            // Encoding writes every key the file has, and no others.
            let encoded = try MaterialLibrary.encode(try MaterialLibrary.load(url))
            let written = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            #expect(Set(written.keys) == Set(object.keys))
        }
    }

    @Test func validationCatchesOutOfRangeValues() {
        var definition = MaterialDefinition.honey
        definition.params.viscosity = -1
        definition.params.light.grain = 2
        definition.inks[3].mode = .absorb
        let errors = definition.validationErrors()
        print("Validation of a broken Honey: \(errors)")
        #expect(errors.contains { $0.hasPrefix("viscosity") })
        #expect(errors.contains { $0.hasPrefix("light.grain") })
        #expect(errors.contains { $0.hasPrefix("inks[3]") })
        #expect(MaterialDefinition.water.validationErrors().isEmpty)
        #expect(MaterialDefinition.honey.validationErrors().isEmpty)
        #expect(MaterialDefinition.watercolourPaper.validationErrors().isEmpty)
        var paper = MaterialDefinition.watercolourPaper
        paper.params.paper?.dryingRate = 0
        paper.params.paper?.toothStrength = 3
        let paperErrors = paper.validationErrors()
        #expect(paperErrors.contains { $0.hasPrefix("paper.dryingRate") })
        #expect(paperErrors.contains { $0.hasPrefix("paper.toothStrength") })
        // A top view needs paper; a side view has none.
        paper = MaterialDefinition.watercolourPaper
        paper.view = .side
        #expect(paper.validationErrors().contains { $0.contains("top-view") })
    }
}
