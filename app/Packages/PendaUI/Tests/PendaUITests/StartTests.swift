import CoreGraphics
import Foundation
import ImageIO
import PendaEngine
@testable import PendaStudio
@testable import PendaUI
import Testing

/// Step 4.4: the start flow, New canvas's sizes and their validation, the material catalog and
/// the Studio's material picker.
@MainActor
@Suite struct StartTests {
    // MARK: Flow

    @Test func flowRunsLoadingWelcomeNewCanvasStudio() {
        var flow = StartFlow()
        #expect(flow.screen == .loading)
        flow.startCreating()
        #expect(flow.screen == .loading, "nothing leaves Loading but the engine being ready")
        flow.finishLoading()
        #expect(flow.screen == .welcome)
        flow.create()
        #expect(flow.screen == .welcome, "Create is New canvas's")
        flow.startCreating()
        #expect(flow.screen == .newCanvas)
        flow.back()
        #expect(flow.screen == .welcome, "Back from New canvas is Welcome")
        flow.startCreating()
        flow.create()
        #expect(flow.screen == .studio)
        flow.finishLoading()
        flow.startCreating()
        #expect(flow.screen == .studio)
        flow.back()
        #expect(flow.screen == .welcome, "Back with no artwork is Welcome")
        flow.back()
        #expect(flow.screen == .welcome)
    }

    /// Step 4.7: with artworks the Gallery is home; Back goes there.
    @Test func galleryIsHomeOnceThereAreArtworks() {
        var flow = StartFlow()
        flow.finishLoading(hasArtworks: true)
        #expect(flow.screen == .gallery)
        flow.startCreating()
        #expect(flow.screen == .newCanvas)
        flow.back(hasArtworks: true)
        #expect(flow.screen == .gallery)
        flow.open()
        #expect(flow.screen == .studio)
        flow.back(hasArtworks: true)
        #expect(flow.screen == .gallery)
        flow.back(hasArtworks: false)
        #expect(flow.screen == .welcome, "the last artwork deleted")
    }

    // MARK: Sizes

    @Test func formStartsOnLandscapeAndWater() {
        let form = NewCanvasForm()
        #expect(form.preset == "landscape")
        #expect(form.size == CanvasSize.landscape)
        #expect(form.resolution == 72)
        #expect(form.materialID == "water" && form.group == .liquids)
        #expect(form.canCreate)
        #expect(form.sizeText == "3840 × 2160 px")
        #expect(!form.isPortrait)
    }

    @Test func everyPresetIsAllowed() throws {
        for preset in NewCanvasForm.presets {
            #expect(CanvasSize.isValid(width: preset.size.width, height: preset.size.height), "\(preset.title)")
            var form = NewCanvasForm()
            form.choose(preset: preset.id)
            #expect(form.preset == preset.id && form.size == preset.size && form.canCreate)
        }
        let byID = Dictionary(uniqueKeysWithValues: NewCanvasForm.presets.map { ($0.id, $0) })
        #expect(byID["square"]?.size == CanvasSize.square)
        #expect(byID["portrait"]?.size == CanvasSize.portrait)
        // A4 and A3: the largest A-shaped size allowed, and the resolution it gives on the paper.
        let a4 = try #require(byID["a4"]), a3 = try #require(byID["a3"])
        #expect(a4.size == CanvasSize.largest(aspect: 210, 297))
        #expect(a4.detail == "210 × 297 mm, \(a4.dpi) dpi")
        #expect(a4.dpi > a3.dpi)
    }

    @Test func orientationSwapsTheSides() {
        var form = NewCanvasForm()
        form.setPortrait(true)
        #expect(form.size == CanvasSize.portrait && form.isPortrait && form.preset == "portrait")
        form.setPortrait(false)
        #expect(form.size == CanvasSize.landscape && form.preset == "landscape")
        form.choose(preset: "square")
        form.setPortrait(true)
        #expect(form.size == CanvasSize.square, "a square has no orientation")
        form.choose(preset: "a4")
        #expect(form.isPortrait)
        form.setPortrait(false)
        #expect(form.size == GridSize(width: CanvasSize.largest(aspect: 210, 297).height,
                                      height: CanvasSize.largest(aspect: 210, 297).width))
        #expect(form.preset == nil, "a landscape A4 is no tile")
    }

    @Test func typingASizeLeavesTheTiles() {
        var form = NewCanvasForm()
        form.set(.width, "3200")
        form.set(.height, "2400")
        #expect(form.preset == nil)
        #expect(form.size == GridSize(width: 3200, height: 2400) && form.canCreate)
        #expect(form.sizeText == "3200 × 2400 px")
        form.set(.width, "3840")
        form.set(.height, "2160")
        #expect(form.size == CanvasSize.landscape)
        form.set(.width, "38a4,0")
        #expect(form.widthText == "3840", "digits only")
    }

    @Test func validationRules() {
        var form = NewCanvasForm()
        // The board's example: 6000 × 24000 at 300 dpi.
        form.set(.width, "6000")
        form.set(.height, "24000")
        form.set(.resolution, "300")
        #expect(form.message(.width) == "Up to 4 096 px")
        #expect(form.message(.height) == "Up to 4 096 px")
        #expect(form.message(.resolution) == nil)
        #expect(form.size == nil && !form.canCreate)
        #expect(form.sizeText == "Custom size")
        #expect(form.preset == nil)

        form.set(.width, "800")
        form.set(.height, "1024")
        #expect(form.message(.width) == "At least 1 024 px")
        #expect(form.message(.height) == nil)
        #expect(!form.canCreate)

        // Both sides allowed, the area not: the message goes under Height.
        form.set(.width, "4096")
        form.set(.height, "4096")
        #expect(form.message(.width) == nil)
        #expect(form.message(.height) == "Up to 8.3 megapixels")
        #expect(!form.canCreate)
        form.set(.height, "2025")
        #expect(form.message(.height) == nil && form.canCreate)

        // The edges are allowed.
        form.set(.width, "1024")
        form.set(.height, "1024")
        #expect(form.canCreate)
        form.set(.width, "")
        #expect(form.message(.width) == "Enter a size in px" && !form.canCreate)

        form.set(.width, "2000")
        form.set(.resolution, "0")
        #expect(form.message(.resolution) == "1 to 1 200 dpi" && !form.canCreate)
        form.set(.resolution, "1200")
        #expect(form.canCreate)
    }

    @Test func choosingAMaterial() {
        var form = NewCanvasForm()
        form.show(.surfaces)
        #expect(form.materialID == "water", "showing a group chooses nothing")
        form.choose(material: "linen")
        #expect(form.materialID == "linen" && form.group == .surfaces)
        #expect(NewCanvasForm(materialID: "suminagashi").group == .marbling)
    }

    // MARK: Materials

    /// Every v1 material, once, each in the library; presets right under their parents; nothing cut.
    @Test func catalogMatchesTheBoards() {
        let library = MaterialLibrary()
        let ids = MaterialCatalog.entries.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(Set(ids) == Set(library.materials.map(\.id)))
        #expect(MaterialCatalog.entries(in: .liquids).map(\.name) == ["Water", "Milk in tea", "Honey", "Oil on water"])
        // Silk is hidden for v1 (step M0); with the switch on, the board's list.
        #expect(MaterialCatalog.entries(in: .surfaces).map(\.name) == ["Watercolour paper", "Rice paper", "Canvas", "Linen"])
        MaterialAvailability.$silk.withValue(true) {
            #expect(MaterialCatalog.entries(in: .surfaces).map(\.name)
                == ["Watercolour paper", "Rice paper", "Canvas", "Linen", "Silk"])
        }
        #expect(MaterialCatalog.entries(in: .marbling).map(\.name) == ["Marbling bath", "Suminagashi"])
        for (index, entry) in MaterialCatalog.entries.enumerated() {
            if let parent = entry.parent {
                #expect(index > 0 && MaterialCatalog.entries[index - 1].id == parent, "\(entry.name) sits under \(parent)")
                #expect(MaterialCatalog.entry(parent)?.group == entry.group)
            }
        }
        let cut = ["smoke", "soap", "metal", "wood", "sponge", "video"]
        #expect(!MaterialCatalog.entries.contains { entry in cut.contains { entry.id.contains($0) || entry.name.lowercased().contains($0) } })
        #expect(!WelcomeView.line.lowercased().contains("smoke"))
    }

    /// Each card and row has its engine still, and Welcome its backdrop.
    @Test func previewsAreBundled() {
        for id in MaterialCatalog.entries.map(\.id) + ["welcome"] {
            #expect(MaterialPreview.image(id) != nil, "\(id) has no still")
        }
    }

    @Test func pickerColumnsFollowTheBoard() {
        let columns = StartSpecs.pickerColumns
        #expect(columns.map { $0.map(\.title) } == [["Liquids"], ["Surfaces", "Marbling"]])
        #expect(columns.flatMap { $0.flatMap { $0.rows.map(\.id) } } == MaterialCatalog.entries.map(\.id).filter { $0 != "silk" })
        MaterialAvailability.$silk.withValue(true) {
            #expect(StartSpecs.pickerColumns.flatMap { $0.flatMap { $0.rows.map(\.id) } } == MaterialCatalog.entries.map(\.id))
        }
    }

    // MARK: Picker

    @Test func pickerOnAnEmptyCanvasSwitchesInPlace() {
        #expect(MaterialChoice.choose("honey", current: "water", isPainted: false) == .switchInPlace)
        #expect(MaterialChoice.choose("water", current: "water", isPainted: false) == .none)
    }

    @Test func pickerOnAPaintedCanvasAsksFirst() {
        let choice = MaterialChoice.choose("silk", current: "watercolour-paper", isPainted: true)
        #expect(choice == .confirm(title: "Start a new canvas with Silk?", message: "This painting will be cleared.",
                                   action: "New canvas"))
        #expect(MaterialChoice.choose("watercolour-paper", current: "watercolour-paper", isPainted: true) == .none)
        var cancelled = false, confirmed = false
        let spec = StartSpecs.confirm(for: "silk", current: "watercolour-paper", isPainted: true,
                                      cancel: { cancelled = true }, confirm: { confirmed = true })
        #expect(spec?.action == "New canvas")
        spec?.cancel()
        #expect(cancelled && !confirmed)
        spec?.confirm()
        #expect(confirmed)
        #expect(StartSpecs.confirm(for: "silk", current: "watercolour-paper", isPainted: false, cancel: {}, confirm: {}) == nil)
    }

    // MARK: Canvas fit

    /// Portrait and square canvases keep their shape in the Studio and fit the free area.
    @Test(arguments: [CanvasSize.portrait, CanvasSize.square, GridSize(width: 3200, height: 2400)])
    func canvasKeepsItsShape(_ size: GridSize) {
        let window = CGSize(width: 1920, height: 1080)
        let pixels = CGSize(width: size.width, height: size.height)
        let rect = StudioGeometry.canvasRect(window: window, canvasPixels: pixels)
        #expect(abs(rect.width / rect.height - pixels.width / pixels.height) < 0.01)
        #expect(rect.minY >= 0 && rect.maxY <= window.height && rect.minX >= 0 && rect.maxX <= window.width)
        #expect(abs(rect.midX - window.width / 2) < 1)
    }

    /// The tool panels read sizes in px of the canvas in use.
    @Test func panelsReadThePixelsOfTheCanvas() {
        let water = MaterialLibrary().material(id: "water").params
        let standard = ToolSettings(material: water)
        let square = ToolSettings(material: water, canvasShortSide: 2880)
        #expect(standard.canvasShortSide == 2160)
        let text = { (s: ToolSettings) -> String? in
            guard case let .sliders(sliders) = ToolPanels.panel(for: s, defaults: water, update: { _ in }).controls.first else { return nil }
            return sliders.first?.valueText
        }
        let base = water.dropSize
        #expect(text(standard) == "\(Int((base * 2160).rounded())) px")
        #expect(text(square) == "\(Int((base * 2880).rounded())) px")
    }
}

// MARK: - Step 4.5

@MainActor
@Suite("Welcome backdrop")
struct WelcomeContrastTests {
    @Test func lineReadsOverTheBackdrop() throws {
        let url = try #require(MaterialPreview.url("welcome"))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let still = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        // Redrawn as 8-bit RGBA, so the measure reads known bytes.
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: still.width, height: still.height, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(still, in: CGRect(x: 0, y: 0, width: still.width, height: still.height))
        let pixels = try #require(context.makeImage())
        let contrast = WelcomeView.lineContrast(still: pixels)
        print("Welcome line contrast: \(String(format: "%.2f", contrast)):1")
        #expect(contrast >= 4.5)
    }
}
