import AppKit
import CoreGraphics
import Foundation
import PendaEngine
@testable import PendaStudio
import PendaUI
import SwiftUI
import Testing

/// Step 4.2: the canvas fit, the panels' bindings and All tools.
@MainActor
struct StudioTests {
    static let materialIDs = ["water", "milk-in-tea", "honey", "oil-on-water", "marbling", "suminagashi",
                              "watercolour-paper", "rice-paper", "silk", "canvas", "linen"]
    static let tools: [Tool] = [.dropper, .finger, .comb, .pen, .pencil, .resist, .blot]
        + BrushType.allCases.map { .brush($0) }
    static let library = MaterialLibrary()

    /// Every panel the studio can open, at its size: each tool panel on every material it works
    /// on, the material picker, the Colour sheet, physics, and All tools on every material.
    static func openPanels() -> [(name: String, placement: StudioGeometry.Placement, size: CGSize, isSheet: Bool)] {
        var panels: [(String, StudioGeometry.Placement, CGSize, Bool)] = [
            ("material", .topLeft, CGSize(width: PendaTokens.Panel.materialWidth, height: PendaTokens.Panel.materialHeight), false),
            ("colour", .bottom, CGSize(width: PendaTokens.Colour.width, height: PendaTokens.Colour.height), StudioPanel.colour.isSheet),
            ("physics", .topRight, CGSize(width: PendaTokens.Panel.physicsWidth, height: PendaTokens.Panel.physicsHeight), false),
        ]
        for id in materialIDs {
            let params = library.material(id: id).params
            panels.append(("all tools \(id)", .bottom,
                           CGSize(width: PendaTokens.AllTools.width, height: ToolCatalog.allTools(for: params, materialName: id).height),
                           StudioPanel.allTools.isSheet))
            for tool in tools where tool.works(on: params) {
                let settings = Self.settings(tool, on: id)
                let spec = ToolPanels.panel(for: settings, defaults: params) { _ in }
                panels.append(("\(spec.id) \(id)", .right, CGSize(width: PendaTokens.Panel.toolWidth, height: spec.height), false))
            }
        }
        return panels
    }

    /// `tool`'s settings on material `id`, with the current ink's weight where ink sinks or floats
    /// (as the app gives them).
    static func settings(_ tool: Tool, on id: String) -> ToolSettings {
        let definition = library.material(id: id)
        var settings = ToolSettings(material: definition.params)
        settings.select(tool)
        if ToolSettings.hasInkWeight(definition.params) {
            settings.bundledInkWeight = definition.inks[definition.dropSlot(0)].weight
            settings.inkWeight = settings.bundledInkWeight
        }
        return settings
    }

    /// From the minimum window to 2560 × 1440, with every panel open and none: the canvas keeps its
    /// shape, stays inside the window between the bars and never meets an open persistent panel
    /// (nor the gap beside it); a sheet (All tools) floats over the canvas, which neither moves nor
    /// shrinks (step 4.3); the panel itself fits in the window clear of the bars.
    /// FT2: every panel fits the window, clear of the bars' bands where it hangs from one, and
    /// floats over the canvas, which keeps its full fit.
    @Test func panelsFloatOverTheFit() {
        PendaFont.register()
        let minimum = StudioMetrics.minimumWindowSize()
        let pixels = CGSize(width: PendaRenderer.canvasWidth, height: PendaRenderer.canvasHeight)
        let panels = Self.openPanels()
        let band = StudioGeometry.band, margin = PendaTokens.Layout.windowMargin
        let tolerance: CGFloat = 0.001
        var widths = Array(stride(from: minimum.width, through: 2560, by: 61)), heights = Array(stride(from: minimum.height, through: 1440, by: 47))
        widths.append(2560)
        heights.append(1440)
        var checked = 0
        for width in widths {
            for height in heights {
                let window = CGSize(width: width, height: height)
                let bounds = CGRect(origin: .zero, size: window)
                let free = StudioGeometry.freeArea(window: window)
                let plain = StudioGeometry.canvasRect(window: window, canvasPixels: pixels)
                #expect(free.insetBy(dx: -tolerance, dy: -tolerance).contains(plain))
                for panel in panels {
                    let frame = StudioGeometry.panelFrame(panel.placement, size: panel.size, window: window)
                    let rect = StudioGeometry.canvasRect(window: window, canvasPixels: pixels)
                    // The panel fits the window, clear of the bars' bands where it hangs from one.
                    #expect(bounds.insetBy(dx: margin - tolerance, dy: margin - tolerance).contains(frame), "\(panel.name) at \(window)")
                    #expect(frame.minY >= band - tolerance && frame.maxY <= height - band + tolerance, "\(panel.name) at \(window)")
                    // The canvas: its shape, inside the window margin (FT1: the bars float over it),
                    // the same with the panel open (FT2).
                    #expect(rect.width > 0 && rect.height > 0, "\(panel.name) at \(window)")
                    #expect(abs(rect.width / rect.height - pixels.width / pixels.height) < 0.0001)
                    #expect(rect.minX >= margin - tolerance && rect.maxX <= width - margin + tolerance)
                    #expect(rect.minY >= margin - tolerance && rect.maxY <= height - margin + tolerance)
                    #expect(rect == plain, "\(panel.name) at \(window)")
                    checked += 1
                }
            }
        }
        #expect(checked > 10_000)
    }

    /// All tools and the Colour sheet are sheets (steps 4.3, C6); since FT2 the persistent panels
    /// float over the canvas too, and only a canvas click's closing tells them apart (KB1).
    @Test func sheetsFloat() {
        #expect(StudioPanel.allTools.isSheet)
        #expect(StudioPanel.colour.isSheet)
        #expect(![StudioPanel.none, .tool, .material, .physics].contains { $0.isSheet })
    }

    /// FT1: the fit is the canvas aspect-fitted into the window inset by its margin, centred:
    /// the bars and dock float over it.
    @Test func fitUsesTheWholeWindow() {
        let margin = PendaTokens.Layout.windowMargin
        for window in [CGSize(width: 1148, height: 906), CGSize(width: 1440, height: 900), CGSize(width: 2056, height: 1214),
                       CGSize(width: 1028, height: 1214)] {
            let inset = CGRect(origin: .zero, size: window).insetBy(dx: margin, dy: margin)
            for pixels in [CGSize(width: 3840, height: 2160), CGSize(width: 2160, height: 3840), CGSize(width: 2000, height: 2000)] {
                let scale = min(inset.width / pixels.width, inset.height / pixels.height)
                let size = CGSize(width: pixels.width * scale, height: pixels.height * scale)
                let expected = CGRect(x: (window.width - size.width) / 2, y: (window.height - size.height) / 2,
                                      width: size.width, height: size.height)
                let rect = StudioGeometry.canvasRect(window: window, canvasPixels: pixels)
                #expect(abs(rect.minX - expected.minX) < 0.001 && abs(rect.minY - expected.minY) < 0.001
                        && abs(rect.width - expected.width) < 0.001 && abs(rect.height - expected.height) < 0.001,
                        "\(pixels) in \(window): \(rect) vs \(expected)")
                // It touches the margin on one axis at least.
                #expect(abs(rect.width - inset.width) < 0.001 || abs(rect.height - inset.height) < 0.001)
            }
        }
        // 1920 × 1080, 16:9: the height fills the margin; centred across.
        let rect = StudioGeometry.canvasRect(window: CGSize(width: 1920, height: 1080), canvasPixels: CGSize(width: 3840, height: 2160))
        #expect(rect.minY == margin && rect.height == 1080 - 2 * margin && abs(rect.midX - 960) < 0.001)
    }

    /// FT2: the studio reports the same fit with the tool panel, the material picker, the physics
    /// panel or the Colour sheet open as with none: they all float over the canvas.
    @MainActor @Test func fitIgnoresPanels() {
        PendaFont.register()
        let id = Self.materialIDs[0]
        let params = Self.library.material(id: id).params
        let tool = try! #require(Self.tools.first { $0.works(on: params) })
        let spec = ToolPanels.panel(for: Self.settings(tool, on: id), defaults: params) { _ in }
        for window in [CGSize(width: 1148, height: 906), CGSize(width: 1440, height: 900), CGSize(width: 2056, height: 1214)] {
            func fit(_ panel: StudioPanel) -> CGRect? {
                var state = StudioState(title: "Morning harbour", materialName: "Watercolour paper", panel: panel, toolPanel: spec)
                state.dockPosition = .top
                var reported: CGRect?
                var actions = StudioActions()
                actions.canvasGeometry = { reported = $0.fit }
                let host = NSHostingView(rootView: StudioLayout(state: state, actions: actions) { Color.clear }
                    .environment(\.colorScheme, .dark))
                host.frame = CGRect(origin: .zero, size: window)
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
                return reported
            }
            let none = fit(.none)
            #expect(none == StudioGeometry.canvasRect(window: window, canvasPixels: CGSize(width: 3840, height: 2160)))
            for panel in [StudioPanel.tool, .material, .physics, .colour] {
                #expect(fit(panel) == none, "\(panel) at \(window)")
            }
        }
    }

    /// FT1: a 2000 × 2000 canvas in half a 2056 × 1214 screen (1028 × 1214) at 2× fits at 98 %
    /// (69 % before: two thirds of the window, between the bars).
    @Test func halfScreenFitPercent() {
        let window = CGSize(width: 1028, height: 1214)
        let pixels = CGSize(width: 2000, height: 2000)
        let rect = StudioGeometry.canvasRect(window: window, canvasPixels: pixels)
        print("FT1 fit at 1028×1214: \(rect), \(StudioGeometry.zoomPercent(canvas: rect, canvasPixels: pixels, displayScale: 2)) %")
        #expect(StudioGeometry.zoomPercent(canvas: rect, canvasPixels: pixels, displayScale: 2) == 98)
    }

    /// Every control of every tool panel on every material is bound to the setting it represents
    /// (step 4.3: none is left unwired).
    @Test func panelControlsAreBound() {
        for id in Self.materialIDs {
            let params = Self.library.material(id: id).params
            for tool in Self.tools where tool.works(on: params) {
                var settings = Self.settings(tool, on: id)
                let spec = ToolPanels.panel(for: settings, defaults: params) { change in change(&settings) }
                let unwired = spec.controls.flatMap(\.bindings).filter { !$0.isWired }.map(\.label)
                #expect(unwired.isEmpty, "\(spec.id) on \(id): \(unwired)")
                #expect(ToolPanels.unwired.isEmpty)
                for control in spec.controls {
                    switch control {
                    case let .sliders(sliders):
                        for slider in sliders {
                            guard let set = slider.set else { continue }
                            set(0.1)
                            let low = settings
                            set(0.9)
                            #expect(settings != low, "\(slider.label) of \(spec.id) on \(id) changes nothing")
                            // The panel rebuilt from the new settings shows the new value.
                            let again = ToolPanels.panel(for: settings, defaults: params) { _ in }
                            let shown = again.controls.compactMap { control -> SliderSpec? in
                                if case let .sliders(list) = control { return list.first { $0.label == slider.label } }
                                return nil
                            }.first
                            #expect(abs((shown?.fraction ?? 0) - 0.9) < 0.02, "\(slider.label) of \(spec.id) on \(id)")
                        }
                    case let .choice(choice):
                        guard let select = choice.select else { continue }
                        for option in choice.options {
                            select(option.id)
                            let again = ToolPanels.panel(for: settings, defaults: params) { _ in }
                            let lit = again.controls.compactMap { control -> String? in
                                if case let .choice(c) = control, c.label == choice.label { return c.selected }
                                return nil
                            }.first
                            #expect(lit == option.id, "\(option.title) in \(spec.id) on \(id)")
                            // Choosing again puts the panel's tool back where the test began.
                            settings.select(tool)
                        }
                    case let .toggle(toggle):
                        guard let set = toggle.set else { continue }
                        let before = settings
                        set(!toggle.isOn)
                        #expect(settings != before, "\(toggle.label) of \(spec.id) on \(id) changes nothing")
                        set(toggle.isOn)
                        #expect(settings == before)
                    }
                }
            }
        }
    }

    /// The sliders write the engine values the panels name.
    @Test func slidersWriteTheirSetting() {
        let paper = Self.library.material(id: "watercolour-paper").params
        var settings = ToolSettings(material: paper)
        settings.select(.brush(.round))
        let spec = ToolPanels.panel(for: settings, defaults: paper) { $0(&settings) }
        func slider(_ label: String) -> SliderSpec? {
            spec.controls.compactMap { if case let .sliders(l) = $0 { l.first { $0.label == label } } else { nil } }.first
        }
        slider("Water")?.set?(0.25)
        slider("Pigment")?.set?(0.75)
        #expect(settings.brush.water == 0.25 && settings.brush.pigment == 0.75)
        slider("Size")?.set?(1)
        #expect(settings.brush.size == ToolPanels.brushSize.high)

        let bath = Self.library.material(id: "marbling").params
        var marbling = ToolSettings(material: bath)
        marbling.select(.comb)
        let comb = ToolPanels.panel(for: marbling, defaults: bath) { $0(&marbling) }
        let spacing = comb.controls.compactMap { if case let .sliders(l) = $0 { l.first { $0.label == "Tine spacing" } } else { nil } }.first
        spacing?.set?(0)
        #expect(marbling.material.marbling?.combSpacing == ToolPanels.tineSpacing.low)
        #expect(marbling.material.marbling?.hasRake == true)
    }

    /// All tools shows exactly the tools that work on the material, in the board's groups; the
    /// dock its five most relevant.
    @Test func allToolsHidesToolsThatDoNotApply() {
        for id in Self.materialIDs {
            let params = Self.library.material(id: id).params
            let shown = Set(ToolCatalog.allTools(for: params, materialName: id).groups.flatMap(\.items).map(\.id))
            let expected = Set(ToolCatalog.groups.flatMap(\.entries).filter { $0.works(on: params) }.map(\.rawValue))
            #expect(shown == expected, "\(id)")
            for entry in ToolCatalog.Entry.allCases where entry != .brush && entry != .press {
                #expect(shown.contains(entry.rawValue) == entry.tool(current: .dropper)!.works(on: params), "\(entry) on \(id)")
            }
            let dock = ToolCatalog.dock(for: params)
            #expect(dock.count <= StudioMetrics.dockToolsMax && !dock.isEmpty, "\(id)")
            #expect(dock.allSatisfy { ToolCatalog.Entry(rawValue: $0.id)!.works(on: params) }, "\(id)")
        }
        let canvas = Self.library.material(id: "canvas").params
        let paint = Set(ToolCatalog.allTools(for: canvas, materialName: "").groups.flatMap(\.items).map(\.id))
        #expect(!paint.contains("dropper") && !paint.contains("finger") && !paint.contains("pen") && paint.contains("knife"))
        let bath = Self.library.material(id: "marbling").params
        let marbling = Set(ToolCatalog.allTools(for: bath, materialName: "").groups.flatMap(\.items).map(\.id))
        // The paper press is hidden until a real print lift exists (step MK1).
        #expect(marbling == ["dropper", "finger", "comb"])
        let suminagashi = Self.library.material(id: "suminagashi").params
        #expect(!ToolCatalog.allTools(for: suminagashi, materialName: "").groups.flatMap(\.items).contains { $0.id == "comb" })
        #expect(ToolCatalog.dock(for: Self.library.material(id: "watercolour-paper").params).map(\.id)
                == ["dropper", "finger", "brush", "pen", "blot"])
        // Silk has no flow step for the Finger to push, so it is not offered there (step Z1).
        #expect(ToolCatalog.dock(for: Self.library.material(id: "silk").params).map(\.id)
                == ["dropper", "brush", "pen", "resist", "blot"])
        #expect(ToolCatalog.dock(for: bath).map(\.id) == ["dropper", "finger", "comb"])
    }

    /// Step MK1: the paper press (its print a stub) is in neither the dock nor All tools, on any
    /// material; turned on, it is back on marbling.
    @Test func paperPressIsHidden() {
        for id in Self.materialIDs {
            let params = Self.library.material(id: id).params
            #expect(!ToolCatalog.dock(for: params).contains { $0.id == "press" }, "\(id)")
            #expect(!ToolCatalog.allTools(for: params, materialName: id).groups.flatMap(\.items).contains { $0.id == "press" }, "\(id)")
        }
        let bath = Self.library.material(id: "marbling").params
        ToolCatalog.$paperPressAvailable.withValue(true) {
            #expect(ToolCatalog.dock(for: bath).map(\.id) == ["dropper", "finger", "comb", "press"])
            #expect(ToolCatalog.allTools(for: bath, materialName: "").groups.flatMap(\.items).contains { $0.id == "press" })
        }
    }

    /// The engine's rule matches what the tools do: e.g. the knife only on paint, the pencil only
    /// where graphite takes, the resist line only on silk.
    @Test func toolRules() {
        let ids = { (tool: Tool) in Set(Self.materialIDs.filter { tool.works(on: Self.library.material(id: $0).params) }) }
        #expect(ids(.brush(.knife)) == ["canvas", "linen"])
        #expect(ids(.resist) == ["silk"])
        #expect(ids(.pencil) == ["watercolour-paper", "rice-paper"])
        #expect(ids(.comb) == ["marbling"])
        #expect(ids(.dropper) == Set(Self.materialIDs).subtracting(["canvas", "linen"]))
        #expect(ids(.finger) == Set(Self.materialIDs).subtracting(["canvas", "linen", "silk"]))
    }

    // MARK: Step 4.3

    static func sliders(_ spec: PanelSpec) -> [String: SliderSpec] {
        Dictionary(uniqueKeysWithValues: spec.controls.flatMap { control -> [SliderSpec] in
            if case let .sliders(list) = control { return list }
            return []
        }.map { ($0.label, $0) })
    }

    /// The Comb's Tines and Tine spacing are one setting: moving either moves the other.
    @Test func tinesFollowSpacing() throws {
        var settings = Self.settings(.comb, on: "marbling")
        let params = Self.library.material(id: "marbling").params
        func panel() -> PanelSpec { ToolPanels.panel(for: settings, defaults: params) { change in change(&settings) } }
        let set1 = try #require(Self.sliders(panel())["Tines"]?.set)
        set1(0.7)
        var shown = Self.sliders(panel())
        let tines = try #require(shown["Tines"]), spacing = try #require(shown["Tine spacing"])
        #expect(abs(tines.fraction - 0.7) < 0.02)
        #expect(abs(spacing.fraction - (1 - tines.fraction)) < 1e-6)
        let count = try #require(Float(tines.valueText))
        let bathSpacing = try #require(settings.material.marbling?.combSpacing)
        #expect(abs(bathSpacing * count - Float(min(PendaRenderer.canvasWidth, PendaRenderer.canvasHeight))) < 0.01)
        let set2 = try #require(shown["Tine spacing"]?.set)
        set2(0.2)
        shown = Self.sliders(panel())
        #expect(abs((shown["Tines"]?.fraction ?? 0) - 0.8) < 0.02)
    }

    /// A pattern tile lifts that pattern (one call, which the app turns into undoable pulls) and
    /// lights it; Free lifts none.
    @Test func patternTilesApplyPatterns() throws {
        var settings = Self.settings(.comb, on: "marbling")
        let params = Self.library.material(id: "marbling").params
        var applied: [MarblingPattern] = []
        let actions = ToolPanels.Actions { applied.append($0) }
        func pattern() -> ChoiceSpec? {
            ToolPanels.panel(for: settings, defaults: params, actions: actions) { change in change(&settings) }.controls
                .compactMap { control -> ChoiceSpec? in
                    if case let .choice(choice) = control, choice.label == "Pattern" { return choice }
                    return nil
                }.first
        }
        let set3 = try #require(pattern()?.select)
        set3("bouquet")
        let set4 = try #require(pattern()?.select)
        set4("free")
        let set5 = try #require(pattern()?.select)
        set5("chevron")
        #expect(applied == [.bouquet, .chevron])
        #expect(pattern()?.selected == "chevron")
    }

    /// The ink weight shows only where ink sinks or floats, and Floats turns the weight over.
    @Test func inkWeightOnlyWhereItActs() throws {
        for id in Self.materialIDs {
            let params = Self.library.material(id: id).params
            guard Tool.dropper.works(on: params) else { continue }
            var settings = Self.settings(.dropper, on: id)
            let spec = ToolPanels.panel(for: settings, defaults: params) { change in change(&settings) }
            let shown = Self.sliders(spec)["Ink weight"] != nil
            #expect(shown == ToolSettings.hasInkWeight(params), "\(id)")
        }
        var settings = Self.settings(.dropper, on: "water")
        let params = Self.library.material(id: "water").params
        let spec = ToolPanels.panel(for: settings, defaults: params) { change in change(&settings) }
        let choice = try #require(spec.controls.compactMap { control -> ChoiceSpec? in
            if case let .choice(c) = control, c.label == "Ink" { return c }
            return nil
        }.first)
        let before = try #require(settings.inkWeight)
        let set6 = try #require(choice.select)
        set6("floats")
        #expect(settings.inkWeight == -before)
    }

    /// The pen tile and panel say Pen (step 4.3: not Quill pen).
    @Test func penIsCalledPen() {
        let paper = Self.library.material(id: "watercolour-paper").params
        #expect(ToolCatalog.Entry.pen.item(on: paper).name == "Pen")
        let spec = ToolPanels.panel(for: Self.settings(.pen, on: "watercolour-paper"), defaults: paper) { _ in }
        #expect(spec.title == "Pen")
    }
}
