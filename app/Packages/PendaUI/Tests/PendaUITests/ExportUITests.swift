import CoreGraphics
import Foundation
import PendaEngine
@testable import PendaStudio
@testable import PendaUI
import Testing

/// Step 4.8: the Export sheet's choices, Export again and the remembered folders.
@Suite("Export sheet")
@MainActor
struct ExportUITests {
    static func store() -> (ExportStore, UserDefaults) {
        let name = "penda-export-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return (ExportStore(defaults: defaults), defaults)
    }

    static let canvas = GridSize(width: 3840, height: 2160)

    /// Export again repeats the last export with the same settings: the request survives a relaunch.
    @Test func exportAgainReusesTheSettings() {
        let (store, defaults) = Self.store()
        #expect(store.last == nil)
        var choices = ExportChoices()
        choices.tab = .machine
        choices.machine = .vectors
        choices.vectors.mode = .hatch
        choices.vectors.hatchAngle = 30
        choices.vectors.levels = 4
        store.choices = choices
        store.last = choices.request
        let again = ExportStore(defaults: defaults)
        #expect(again.choices == choices)
        #expect(again.last == .vectors(choices.vectors))
        #expect(again.last?.fileExtension == "svg")

        var print = ExportChoices()
        print.tab = .print
        print.print.size = .paper(.custom(width: 210, height: 150))
        print.print.bleed = true
        again.last = print.request
        #expect(ExportStore(defaults: defaults).last == print.request)
    }

    /// Exports go to ~/Pictures/Penda until a folder is chosen; each format keeps its own.
    @Test func foldersAreRememberedPerFormat() throws {
        let (store, _) = Self.store()
        #expect(store.folder(for: "png").path.hasSuffix("/Pictures/Penda"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("penda-folder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        store.setFolder(folder, for: "stl")
        #expect(store.folder(for: "stl").standardizedFileURL.resolvingSymlinksInPath().path
            == folder.standardizedFileURL.resolvingSymlinksInPath().path)
        #expect(store.folder(for: "png").path.hasSuffix("/Pictures/Penda"))
        #expect(ExportStore.displayName(URL(fileURLWithPath: "/Users/someone/Pictures/Penda")) == "Pictures › Penda")
    }

    /// Each section's controls, as built (Video, Separations, 3MF and Height map are not).
    @Test func sectionsHaveTheirControls() {
        var choices = ExportChoices()
        func ids(_ liquid: Bool = true) -> [String] { ExportSpecs.groups(choices, isLiquid: liquid) { _ in }.map(\.id) }
        #expect(ExportTab.allCases.map(\.title) == ["Image", "Print", "Machine"])
        #expect(ids() == ["size", "format", "colour", "transparent"])
        #expect(ids(false) == ["size", "format", "colour"])
        choices.tab = .print
        #expect(ids() == ["paper", "dpi", "format", "colour", "bleed"])
        choices.print.size = .paper(.custom(width: 300, height: 200))
        #expect(ids() == ["paper", "custom", "dpi", "format", "colour", "bleed"])
        choices.tab = .machine
        #expect(ids() == ["output", "relief", "invert"])
        choices.machine = .vectors
        #expect(ids() == ["output", "mode", "vectors"])
        guard case let .sliders(outline) = ExportSpecs.groups(choices, isLiquid: true, change: { _ in }).last?.control else {
            Issue.record("No sliders")
            return
        }
        choices.vectors.mode = .hatch
        guard case let .sliders(hatch) = ExportSpecs.groups(choices, isLiquid: true, change: { _ in }).last?.control else {
            Issue.record("No sliders")
            return
        }
        #expect(outline.map(\.label) == ["Width", "Tone levels", "Smallest area", "Smoothing", "Line width"])
        #expect(hatch.map(\.label) == outline.map(\.label) + ["Hatch spacing", "Hatch angle"])
        #expect(ExportSpecs.exportTitle(choices) == "Export vectors")
    }

    /// The line beside the file name says what the file will be.
    @Test func detailLines() {
        var picture = PictureSettings()
        #expect(ExportSpecs.detail(.picture(picture), canvas: Self.canvas) == "3840 × 2160 px, about 25 MB")
        picture.size = .paper(.a3)
        picture.dpi = 300
        #expect(ExportSpecs.detail(.picture(picture), canvas: Self.canvas) == "A3, 420 × 297 mm, 300 dpi")
        var relief = ReliefSettings()
        relief.width = 300
        relief.depth = 6
        relief.base = 3
        #expect(ExportSpecs.detail(.relief(relief), canvas: Self.canvas).hasPrefix("300 × 169 × 9 mm, about "))
    }

    /// The sliders' scales go both ways and keep to their ranges.
    @Test func scalesRoundTrip() {
        for scale in [ExportSpecs.widthScale, ExportSpecs.depthScale, ExportSpecs.triangleScale, ExportSpecs.areaScale,
                      ExportSpecs.angleScale, ExportSpecs.levelScale] {
            #expect(scale.value(0) == scale.range.lowerBound)
            #expect(scale.value(1) == scale.range.upperBound)
            for fraction in stride(from: 0.0, through: 1, by: 0.125) {
                let value = scale.value(fraction)
                #expect(scale.range.contains(value))
                #expect(abs(scale.value(scale.fraction(value)) - value) <= scale.step)
            }
        }
    }

    /// Choosing in the sheet changes the choices it shows.
    @Test func choosingChangesTheChoices() {
        final class Box { var choices = ExportChoices() }
        let box = Box()
        let change: ExportSpecs.Change = { edit in edit(&box.choices) }
        guard case let .choice(format) = ExportSpecs.groups(box.choices, isLiquid: true, change: change)[1].control else {
            Issue.record("No format choice")
            return
        }
        format.select?("tiff")
        #expect(box.choices.image.format == .tiff)
        format.select?("png16")
        #expect(box.choices.image.format == .png && box.choices.image.sixteenBit)
        #expect(box.choices.request == .picture(box.choices.image))
    }
}
