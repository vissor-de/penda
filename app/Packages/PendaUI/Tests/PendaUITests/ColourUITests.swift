import Foundation
import AppKit
import SwiftUI
import PendaEngine
@testable import PendaStudio
@testable import PendaUI
import Testing

/// Step C6: the colour store (recents, saved colours, collections), the sheet's status line, and
/// every control of the Colour sheet wired. The slot rules and the ink slots kept from step 4.5
/// for the Physics panel.
@MainActor
@Suite struct ColourUITests {
    private func temporaryStore() -> (ColourStore, URL) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("penda-colours-\(UUID().uuidString)/Colours.json")
        return (ColourStore(url: url), url)
    }

    private func paper(_ hex: UInt32) -> PaintColour { PaintColour(hex: hex, materialID: "watercolour-paper") }

    // MARK: Store

    @Test func storeLivesInApplicationSupport() {
        #expect(ColourStore.defaultURL.lastPathComponent == "Colours.json")
        #expect(ColourStore.defaultURL.deletingLastPathComponent().lastPathComponent == "Penda")
        #expect(ColourStore.defaultURL.path.contains("Application Support"))
    }

    @Test func recentsAreElevenNewestFirstWithoutRepeats() {
        let (store, url) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        for hex in UInt32(1)...14 { store.recordUse(paper(hex)) }
        #expect(store.shelf(for: "watercolour-paper").recents == Array((UInt32(4)...14).reversed()))
        // Used again: it moves to the front, once.
        store.recordUse(paper(9))
        let recents = store.shelf(for: "watercolour-paper").recents
        #expect(recents.count == 11)
        #expect(recents.first == 9)
        #expect(recents.filter { $0 == 9 }.count == 1)
        // Per material.
        #expect(store.shelf(for: "water").recents.isEmpty)
    }

    @Test func savedColoursStopAtTen() {
        let (store, url) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        for hex in UInt32(1)...10 { #expect(store.save(paper(hex))) }
        #expect(!store.canSave(paper(11)))
        #expect(!store.save(paper(11)))
        #expect(store.shelf(for: "watercolour-paper").saved == Array(UInt32(1)...10))
        // No repeats; removing one makes room.
        store.removeSaved(3, materialID: "watercolour-paper")
        #expect(!store.save(paper(4)))
        #expect(store.save(paper(11)))
        #expect(store.shelf(for: "watercolour-paper").saved.count == 10)
    }

    @Test func collectionsCreateRenameDeleteAndAdd() throws {
        let (store, url) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let first = store.createCollection(with: paper(0x3050AA))
        let second = store.createCollection(with: paper(0x7A2E4A))
        #expect(first.name == "Collection 1")
        #expect(second.name == "Collection 2")
        #expect(first.colours == [0x3050AA])

        #expect(store.rename(first.id, to: "  Harbour ", materialID: "watercolour-paper"))
        #expect(!store.rename(first.id, to: "   ", materialID: "watercolour-paper"))
        #expect(store.add(paper(0xD9A441), to: first.id))
        #expect(!store.add(paper(0xD9A441), to: first.id))
        var shelf = store.shelf(for: "watercolour-paper")
        let harbour = try #require(shelf.collections.first { $0.id == first.id })
        #expect(harbour.name == "Harbour")
        #expect(harbour.colours == [0x3050AA, 0xD9A441])

        // A free number is reused.
        store.delete(first.id, materialID: "watercolour-paper")
        shelf = store.shelf(for: "watercolour-paper")
        #expect(!shelf.collections.contains { $0.id == first.id })
        #expect(store.createCollection(with: paper(1)).name == "Collection 1")

        // A collection holds at most twelve.
        for hex in UInt32(2)...20 { store.add(paper(hex), to: second.id) }
        #expect(store.shelf(for: "watercolour-paper").collections.first { $0.id == second.id }?.colours.count == ColourStore.collectionLimit)
    }

    @Test func jsonRoundTrip() {
        let (store, url) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        store.recordUse(paper(0x3050AA))
        store.save(paper(0x7A2E4A))
        let made = store.createCollection(with: PaintColour(hex: 0xD9A441, materialID: "water"))
        store.rename(made.id, to: "Amber", materialID: "water")
        let reread = ColourStore(url: url)
        #expect(reread.shelf(for: "watercolour-paper") == store.shelf(for: "watercolour-paper"))
        #expect(reread.shelf(for: "water") == store.shelf(for: "water"))
        #expect(reread.shelf(for: "water").collections.last?.name == "Amber")
        // The file is JSON.
        let data = try? Data(contentsOf: url)
        #expect(data.flatMap { try? JSONSerialization.jsonObject(with: $0) } != nil)
    }

    @Test func freshInstallHasSeededCollections() {
        let (store, url) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        for id in StudioTests.materialIDs {
            let shelf = store.shelf(for: id)
            #expect(shelf.recents.isEmpty && shelf.saved.isEmpty)
            #expect(shelf.collections.count == 1, "\(id)")
            let seed = shelf.collections.first
            #expect(seed?.name == MaterialCatalog.name(id))
            let pigments = PigmentLibrary.resolved(PigmentLibrary.defaultPalette(for: id)).filter { !$0.isClear }
            #expect(seed?.colours.first == pigments.first?.ink.colorHex, "\(id)")
            #expect(Set(seed?.colours ?? []) == Set(pigments.map(\.ink.colorHex)), "\(id)")
        }
        // Reading writes nothing.
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: Status line

    @Test func statusLines() {
        #expect(ColourSpecs.statusLine(.exact, materialID: "watercolour-paper") == nil)
        #expect(ColourSpecs.statusLine(.exact, materialID: "water") == nil)
        #expect(ColourSpecs.statusLine(.exact, materialID: "oil-on-water") == nil)

        let wet = paper(0x3050AA)
        #expect(ColourSpecs.statusLine(.nearestWhileWet(wet), materialID: "watercolour-paper")
            == "4 colours wet. Painting with #3050AA until one dries.")
        #expect(ColourSpecs.statusLine(.nearestWhileWet(PaintColour(hex: 0x3050AA, materialID: "silk")), materialID: "silk")
            == "4 colours wet. Painting with #3050AA until one dries.")
        #expect(ColourSpecs.statusLine(.nearestWhileWet(PaintColour(hex: 0x2B7DB8, materialID: "water")), materialID: "water")
            == "4 light colours in use. Painting with #2B7DB8 until one fades.")
        #expect(ColourSpecs.statusLine(.nearestWhileWet(PaintColour(hex: 0x2B7DB8, materialID: "honey")), materialID: "honey")
            == "4 light colours in use. Painting with #2B7DB8 until one fades.")

        // Oil carries any colour (step C5d): no line of its own; were the engine to report one,
        // the general line.
        #expect(ColourSpecs.statusLine(.nearestWhileWet(PaintColour(hex: 0x2B7DB8, materialID: "oil-on-water")),
                                       materialID: "oil-on-water") == "Painting with #2B7DB8.")
    }

    // MARK: Oil on water (step C5d)

    @MainActor final class PickRecorder: PaintColourTarget {
        var colours: [PaintColour] = []
        func setPaintColour(_ colour: PaintColour) { colours.append(colour) }
    }

    /// A free colour picked on oil goes to the engine as it is: no nearest-slot mapping (none of
    /// oil's own inks is that colour).
    @MainActor @Test func oilPickSetsTheColourItself() {
        let recorder = PickRecorder()
        let hex: UInt32 = 0x3050AA
        let own = PigmentLibrary.pigments(for: "oil-on-water").map { $0.ink.colorHex & 0xFF_FFFF }
        #expect(!own.contains(hex))
        let picked = ColourPick.apply(hex, materialID: "oil-on-water", to: recorder)
        #expect(recorder.colours.map(\.hex) == [hex])
        #expect(recorder.colours.map(\.materialID) == ["oil-on-water"])
        #expect(picked.hex == hex)
        // Every other material likewise.
        ColourPick.apply(0x8A3B2E, materialID: "water", to: recorder)
        #expect(recorder.colours.last?.hex == 0x8A3B2E && recorder.colours.last?.materialID == "water")
    }

    // MARK: Popovers (step C5d)

    /// RGBA bytes of `view` drawn offscreen at 2 px a point, rows from the top.
    @MainActor private func pixels<V: View>(_ view: V) throws -> (width: Int, height: Int, bytes: [UInt8]) {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        try #require(drawn)
        return (width, height, bytes)
    }

    /// The collection popover and the Physics preset popover are fully opaque: over a magenta and
    /// a green backdrop their background pixels (the padding round the rows, inside the stroke)
    /// are the same bytes, opaque, and the panel fill drawn alone (within the one 8-bit level the
    /// renderer dithers that gradient by).
    @MainActor @Test func popoversAreOpaque() throws {
        let (store, url) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var view = ColourSpecs.View()
        view.tab = .saved
        view.collectionMenu = "seed.water"
        let collection = try #require(ColourSavedTab.menu(sheet("water", store: store, view: view)))
        let preset = try #require(AllPresetsSpec(columns: [], yours: [], menuFor: "user.1").menu)
        for (name, menu) in [("collection", collection), ("preset", preset)] {
            // Its exact size (a fraction of a point tall, maybe), so the fill alone is the same shape.
            let points = NSHostingView(rootView: menu.fixedSize().environment(\.colorScheme, .dark)).fittingSize
            let size = try pixels(menu.fixedSize())
            func over(_ backdrop: Color) throws -> [UInt8] {
                try pixels(ZStack { backdrop; menu.fixedSize() }.frame(width: points.width, height: points.height)).bytes
            }
            let magenta = try over(Color(red: 1, green: 0, blue: 1)), green = try over(Color(red: 0, green: 1, blue: 0))
            let fill = try pixels(ZStack {
                Color(red: 1, green: 0, blue: 1)
                Color.clear.frame(width: points.width, height: points.height)
                    .background { PopoverMenu.fill(RoundedRectangle(cornerRadius: PendaTokens.Menu.radius, style: .continuous)) }
                    .fixedSize()
            }.frame(width: points.width, height: points.height)).bytes
            // The background: the padding band inside the stroke, clear of the rounded corners.
            let inset = Int(PendaTokens.Menu.strokeWidth * 2) + 2, band = Int(PendaTokens.Menu.padding * 2) - 2
            let corner = Int(PendaTokens.Menu.radius * 2)
            var samples: [Int] = []
            for y in inset..<band { for x in corner..<(size.width - corner) { samples.append(y * size.width + x) } }
            for y in (size.height - band)..<(size.height - inset) { for x in corner..<(size.width - corner) { samples.append(y * size.width + x) } }
            for y in corner..<(size.height - corner) {
                for x in inset..<band { samples.append(y * size.width + x) }
                for x in (size.width - band)..<(size.width - inset) { samples.append(y * size.width + x) }
            }
            #expect(samples.count > 1000, "\(name)")
            var shows = 0, differences = 0, translucent = 0
            for index in samples {
                let i = index * 4
                if magenta[i + 3] != 255 { translucent += 1 }
                // Nothing behind shows: the two backdrops give the same bytes.
                if magenta[i..<(i + 4)] != green[i..<(i + 4)] { shows += 1 }
                // The fill: the panel's gradient, which the renderer dithers by one 8-bit level.
                if (0..<3).contains(where: { abs(Int(magenta[i + $0]) - Int(fill[i + $0])) > 1 }) { differences += 1 }
            }
            print("C5D-POPOVER \(name): \(samples.count) background pixels, \(translucent) translucent, \(shows) show the backdrop, \(differences) differ from the fill")
            #expect(translucent == 0, "\(name): \(translucent) translucent pixels")
            #expect(shows == 0, "\(name): \(shows) pixels show the backdrop")
            #expect(differences == 0, "\(name): \(differences) of \(samples.count) background pixels differ from the fill")
        }
    }

    // MARK: Maths

    @Test func hsvRoundTripsAndPicturesSample() {
        for hex: UInt32 in [0x3050AA, 0xFFFFFF, 0x000000, 0x7A2E4A, 0xD9A441, 0x808080] {
            let hsv = ColourMaths.hsv(hex)
            #expect(ColourMaths.hex(hue: hsv.hue, saturation: hsv.saturation, value: hsv.value) == hex, "\(hex)")
        }
        // A 2 × 1 picture: linear P3 white on the left, black on the right.
        let one = Float16(1).bitPattern, zero = Float16(0).bitPattern
        let picture = ArtworkPicture(width: 2, height: 1, halfFloats: [one, one, one, one, zero, zero, zero, one])
        // The mean of the pixels round the point: half white.
        #expect(ColourMaths.colour(of: picture, at: CGPoint(x: 0, y: 0)) == ColourMaths.srgbHex(linearDisplayP3: SIMD3(0.5, 0.5, 0.5)))
        #expect(ColourMaths.srgbHex(linearDisplayP3: SIMD3(1, 1, 1)) == 0xFFFFFF)
        #expect(ColourMaths.srgbHex(linearDisplayP3: SIMD3(0, 0, 0)) == 0x000000)
        #expect(ColourMaths.colour(of: picture, at: CGPoint(x: 2, y: 0)) == nil)
    }

    // MARK: Sheet

    private final class Recorder {
        var calls: [String] = []
    }

    private func recordingActions(_ recorder: Recorder) -> ColourSheetSpec.Actions {
        var actions = ColourSheetSpec.Actions()
        actions.selectTab = { recorder.calls.append("tab \($0.rawValue)") }
        actions.pickFromCanvas = { recorder.calls.append("pick") }
        actions.setColour = { recorder.calls.append("colour \($0)") }
        actions.setTone = { _, _ in recorder.calls.append("tone") }
        actions.setHue = { _ in recorder.calls.append("hue") }
        actions.beginHexEdit = { recorder.calls.append("hex") }
        actions.editHex = { _ in recorder.calls.append("edit hex") }
        actions.commitHex = { recorder.calls.append("commit hex") }
        actions.saveColour = { recorder.calls.append("save") }
        actions.removeSaved = { recorder.calls.append("remove \($0)") }
        actions.newCollection = { recorder.calls.append("new") }
        actions.beginRename = { recorder.calls.append("rename \($0)") }
        actions.editName = { _ in recorder.calls.append("edit name") }
        actions.commitRename = { recorder.calls.append("commit name") }
        actions.deleteCollection = { recorder.calls.append("delete \($0)") }
        actions.addToCollection = { recorder.calls.append("add \($0)") }
        actions.showAllCollections = { recorder.calls.append("show all") }
        actions.showCollectionMenu = { recorder.calls.append("menu \($0 ?? "closed")") }
        // Step BC1's Base row.
        actions.setBase = { recorder.calls.append("base \($0)") }
        actions.customBase = { recorder.calls.append("custom base") }
        return actions
    }

    /// Every control in the Field, Pigments and Saved tabs (and the header) does something real.
    @Test func noDeadControls() {
        let (store, url) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        for material in StudioTests.materialIDs {
            let colour = PaintColour.defaultColour(for: material)
            for hex: UInt32 in [0x3050AA, 0x7A2E4A] { store.recordUse(PaintColour(hex: hex, materialID: material)) }
            store.save(PaintColour(hex: 0xD9A441, materialID: material))
            store.createCollection(with: colour)
            let recorder = Recorder()
            let spec = ColourSpecs.spec(colour: colour, status: .exact,
                                        material: MaterialLibrary().material(id: material).params,
                                        materialName: MaterialCatalog.name(material), view: ColourSpecs.View(), store: store,
                                        actions: recordingActions(recorder))
            let controls = spec.controls
            // Each tab has its controls, every one runs exactly one action, no two share a name.
            for tab in ColourSheetSpec.Tab.allCases {
                #expect(controls.contains { $0.tab == tab }, "\(material) \(tab)")
            }
            #expect(Set(controls.map(\.name)).count == controls.count, "\(material)")
            for control in controls {
                let before = recorder.calls.count
                control.run()
                #expect(recorder.calls.count == before + 1, "\(material): \(control.name) does nothing")
            }
            // The Field tab: eleven tones, the recents; Pigments: every real pigment; Saved: the
            // saved colours and both collections.
            #expect(spec.tones.count == 11)
            #expect(spec.currentTone.map { spec.tones.indices.contains($0) } == true)
            #expect(spec.recents == [0x7A2E4A, 0x3050AA])
            let real = PigmentLibrary.pigments(for: material).filter { !$0.isClear }
            #expect(spec.pigments.map(\.id) == real.map(\.id))
            #expect(spec.pigments.allSatisfy { $0.tags.count <= 2 })
            #expect(spec.collections.count == 2)
            #expect(spec.collections.first?.name == MaterialCatalog.name(material))
            #expect(controls.filter { $0.tab == .pigments }.count == real.count)
            #expect(controls.contains { $0.name == "Rename \(MaterialCatalog.name(material))" })
            // A pigment card sets the pigment's own colour.
            recorder.calls = []
            controls.first { $0.tab == .pigments }?.run()
            #expect(recorder.calls == ["colour \(real[0].ink.colorHex)"])
            // Status only while the engine paints another colour.
            #expect(spec.status == nil)
            #expect(!spec.paintsLike.isEmpty)
        }
    }

    private func sheet(_ material: String, store: ColourStore, view: ColourSpecs.View = ColourSpecs.View(),
                       actions: ColourSheetSpec.Actions = ColourSheetSpec.Actions()) -> ColourSheetSpec {
        ColourSpecs.spec(colour: PaintColour.defaultColour(for: material), status: .exact,
                         material: MaterialLibrary().material(id: material).params, materialName: MaterialCatalog.name(material),
                         view: view, store: store, actions: actions)
    }

    /// A fresh store's Saved tab lists the material's own collection, of its default pigments.
    @Test func savedTabListsTheSeededCollection() throws {
        let (store, url) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        for (material, name) in [("water", "Water"), ("watercolour-paper", "Watercolour paper")] {
            let spec = sheet(material, store: store)
            let seeded = try #require(spec.listedCollections.first, "\(material)")
            #expect(spec.listedCollections.count == 1)
            #expect(seeded.name == name)
            #expect(seeded.name == MaterialCatalog.name(material))
            let pigments = PigmentLibrary.resolved(PigmentLibrary.defaultPalette(for: material)).filter { !$0.isClear }
            #expect(seeded.colours == pigments.map(\.ink.colorHex), "\(material)")
            #expect(spec.showAllTitle == nil)
            #expect(spec.controls.contains { $0.name == "Rename \(name)" })
        }
    }

    /// Four collections, the most recent first, then "Show all N", which lists every one.
    @Test func showAllCollections() {
        let (store, url) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        for hex: UInt32 in 1...5 { store.createCollection(with: PaintColour(hex: hex, materialID: "water")) }
        let recorder = Recorder()
        var spec = sheet("water", store: store, actions: recordingActions(recorder))
        #expect(spec.collections.count == 6)
        #expect(spec.listedCollections.map(\.name) == ["Collection 5", "Collection 4", "Collection 3", "Collection 2"])
        #expect(spec.showAllTitle == "Show all 6")
        spec.controls.first { $0.name == "Show all 6" }?.run()
        #expect(recorder.calls == ["show all"])
        var view = ColourSpecs.View()
        view.showsAllCollections = true
        spec = sheet("water", store: store, view: view)
        #expect(spec.listedCollections.count == 6)
        #expect(spec.listedCollections.last?.name == "Water")
        #expect(spec.showAllTitle == nil)
    }

    /// The hue strip: 36 OKLCH stops at one lightness, each at the edge of sRGB, red at both ends;
    /// the ring is the strip's colour at the hue.
    @Test func perceptualHueStrip() {
        let stops = ColourMaths.hueStops
        #expect(stops.count == 36)
        #expect(stops.first == stops.last)
        for (index, stop) in stops.enumerated() {
            let lab = OKLab.lab(fromSRGBHex: stop)
            // 8-bit rounding moves lightness by well under 0.01.
            #expect(abs(lab.x - 0.70) < 0.01, "stop \(index)")
            #expect((lab.y * lab.y + lab.z * lab.z).squareRoot() > 0.08, "stop \(index) has colour")
        }
        // Gamut-mapped maximum: each stop has a channel at the edge of sRGB in linear light (the
        // mapping lowers chroma in 0.002 steps, so within a hundredth).
        func linear(_ byte: UInt32) -> Double {
            let v = Double(byte) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        for stop in stops {
            let channels = [stop >> 16 & 0xFF, stop >> 8 & 0xFF, stop & 0xFF].map(linear)
            #expect(channels.contains { $0 <= 0.01 || $0 >= 0.99 }, "\(ColourSheetSpec.hexString(stop))")
        }
        // Softer than the raw rainbow: one lightness, where pure HSV hues span about 0.45 to 0.97.
        let raw = (0..<36).map { OKLab.lab(fromSRGBHex: ColourMaths.hex(hue: Double($0) * 10, saturation: 1, value: 1)).x }
        let ours = stops.map { OKLab.lab(fromSRGBHex: $0).x }
        #expect((raw.max()! - raw.min()!) > 0.3)
        #expect((ours.max()! - ours.min()!) < 0.02)
        let spec = sheet("watercolour-paper", store: temporaryStore().0)
        #expect(spec.hueStops == stops)
        #expect(spec.hueFill == ColourMaths.hueStripColour(hue: spec.hue))
    }

    /// The sheet grows only between the gap under the top bar and the gap above the dock.
    @Test func sheetStaysBetweenTheBars() {
        for window in [StudioMetrics.minimumWindowSize(), PendaTokens.Layout.boardWindow] {
            let area = StudioGeometry.sheetArea(width: PendaTokens.Colour.width, window: window)
            #expect(area.minY == StudioGeometry.band)
            #expect(window.height - area.maxY == StudioGeometry.band)
            #expect(area.height >= PendaTokens.Colour.height)
            #expect(abs(area.midX - window.width / 2) < 0.001)
        }
    }

    /// The panel wraps its content: the content's height plus the padding (and stroke) on top and
    /// bottom, drawn through the studio's own placement in the room between the bars, which it does
    /// not fill (step C6-fix2).
    @Test func panelHugsItsContent() throws {
        let (store, url) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let area = StudioGeometry.sheetArea(width: PendaTokens.Colour.width, window: PendaTokens.Layout.boardWindow).size
        let inset = PendaTokens.Colour.padding + PendaTokens.Layout.panelStroke
        var lines: [String] = []
        for tab in ColourSheetSpec.Tab.allCases {
            var view = ColourSpecs.View()
            view.tab = tab
            let spec = sheet("watercolour-paper", store: store, view: view)
            let content = try #require(ColourSheetMetrics.contentHeight(spec))
            let panel = try #require(ColourSheetMetrics.panelHeight(spec, area: area))
            lines.append("\(tab.rawValue): panel \(panel) pt, content \(content) pt, room \(area.height) pt")
            #expect(abs(panel - (content + 2 * inset)) <= 1, "\(tab): panel \(panel), content \(content)")
            #expect(panel < area.height, "\(tab)")
        }
        print("COLOUR SHEET HEIGHTS\n" + lines.joined(separator: "\n"))
    }

    /// The collection's "…" is a plain button; its popover holds Rename, Add current colour and
    /// Delete, each doing what it says.
    @Test func collectionPopover() throws {
        let (store, url) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let recorder = Recorder()
        var view = ColourSpecs.View()
        view.tab = .saved
        view.collectionMenu = "seed.water"
        let spec = sheet("water", store: store, view: view, actions: recordingActions(recorder))
        #expect(spec.collectionMenu == "seed.water")
        let controls = spec.controls
        try #require(controls.first { $0.name == "More for Water" }).run()
        #expect(recorder.calls == ["menu seed.water"])
        // The popover's rows are the same three actions.
        for name in ["Rename Water", "Add current colour to Water", "Delete Water"] {
            #expect(controls.contains { $0.name == name })
        }
        // It draws offscreen (no system Menu): the sheet renders with it open.
        let area = StudioGeometry.sheetArea(width: PendaTokens.Colour.width, window: PendaTokens.Layout.boardWindow).size
        #expect(ColourSheetMetrics.panelHeight(spec, area: area) != nil)
    }

    @Test func sheetFitsTheSmallestWindow() {
        let minimum = StudioMetrics.minimumWindowSize()
        #expect(PendaTokens.Colour.width <= minimum.width)
        #expect(PendaTokens.Colour.height < minimum.height)
        #expect(StudioPanel.colour.isSheet)
    }

    // MARK: Ink slots (kept from step 4.5 for the Physics panel and presets)

    @Test func slotsInUseKeepTheirInk() {
        let current = PaletteRules.pigments(of: PigmentLibrary.defaultPalette(for: "watercolour-paper"))
        let other = PigmentLibrary.pigments(for: "watercolour-paper").first { !current.contains($0.id) && !$0.scatters }!.id
        // A free slot changes, a slot in use does not.
        #expect(PaletteRules.canChange(slot: 1, inUse: [0]))
        #expect(!PaletteRules.canChange(slot: 0, inUse: [0]))
        #expect(PaletteRules.choose(other, slot: 1, in: current, materialID: "watercolour-paper", inUse: [0])?[1] == other)
        #expect(PaletteRules.choose(other, slot: 0, in: current, materialID: "watercolour-paper", inUse: [0]) == nil)

        // A palette chosen over slots in use changes only the free ones.
        let earth = PigmentLibrary.palettes(for: "watercolour-paper")[1]
        let wanted = PaletteRules.pigments(of: earth)
        let applied = PaletteRules.apply(earth, over: current, inUse: [0, 2])
        #expect(applied[0] == current[0])
        #expect(applied[2] == current[2])
        #expect(applied[1] == wanted[1])
        #expect(applied[3] == wanted[3])
        #expect(PaletteRules.apply(earth, over: current, inUse: []) == wanted)
    }

    @Test func inkSlotsShowThePalettesColours() {
        for material in ["water", "honey", "milk-in-tea", "oil-on-water", "watercolour-paper", "rice-paper", "silk", "canvas",
                         "linen", "marbling", "suminagashi"] {
            for palette in PigmentLibrary.palettes(for: material) {
                let ids = PaletteRules.pigments(of: palette)
                let dock = InkSpecs.slots(materialID: material, current: ids, inUse: [])
                #expect(dock.count == PigmentLibrary.slotCount(for: material))
                #expect(dock.map(\.swatch.hex) == PigmentLibrary.resolved(palette).map(\.swatchHex), "\(palette.id)")
            }
        }
        // Water's default: the bundled inks' colours.
        let water = InkSpecs.slots(materialID: "water",
                                  current: PaletteRules.pigments(of: PigmentLibrary.defaultPalette(for: "water")), inUse: [])
        #expect(water.map(\.swatch.hex) == MaterialDefinition.water.inks.map(\.colorHex))
    }
}
