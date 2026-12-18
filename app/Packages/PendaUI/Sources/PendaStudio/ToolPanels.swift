import Foundation
import PendaEngine
import PendaUI

private typealias T = PendaTokens

/// The tool panels (tool panel boards, step 4.2), one content per tool, each control bound to the
/// engine setting it represents (step 4.3: every one; a control that would do nothing on a
/// material is not shown there).
public enum ToolPanels {
    /// The board controls with no engine setting, per panel: none since step 4.3.
    public static let unwired: [String: [String]] = [:]

    /// One-off actions a panel starts (step 4.3): the Comb panel's patterns.
    public struct Actions {
        public var applyPattern: @MainActor (MarblingPattern) -> Void
        public init(applyPattern: @escaping @MainActor (MarblingPattern) -> Void = { _ in }) {
            self.applyPattern = applyPattern
        }
    }

    /// Settings round a default of 1 (a multiplier): a quarter to four times.
    static let multiplier = ParamRange.around(1)
    /// "Bleed when wet" off: the pen carries a quarter of its water, so the line stays crisp on wet
    /// paper (the slider rule's lower end).
    public static let dryPenBleed: Float = 0.25

    /// The engine's canvas short side, px: drop and finger sizes are fractions of it.
    public static let standardShortSide = Float(PendaRenderer.canvasHeight)

    /// Brush and blade sizes, canvas px.
    static let brushSize = ParamRange.log(2, 400)
    /// The rake's tine spacing, canvas px (the library allows 1...500).
    static let tineSpacing = ParamRange.log(8, 240)

    /// The panel for `settings`. `defaults` are the material's bundled params: the ranges sit
    /// round them. `update` applies a change.
    @MainActor
    public static func panel(for settings: ToolSettings, defaults: MaterialParams, actions: Actions = Actions(),
                             update: @escaping ToolSettingsUpdate) -> PanelSpec {
        let material = settings.material
        switch settings.tool {
        case .dropper: return dropper(settings, defaults: defaults, update: update)
        case .finger: return finger(settings, defaults: defaults, update: update)
        case .brush(.knife): return knife(settings, update: update)
        case .brush: return material.isLiquid ? waterBrush(settings, update: update) : paperBrush(settings, update: update)
        case .pen, .pencil: return pen(settings, update: update)
        case .resist: return resist(settings, update: update)
        case .comb: return comb(settings, defaults: defaults, actions: actions, update: update)
        case .blot: return PanelSpec(id: "blot", title: "Blotting paper", icon: .blot, controls: [])
        }
    }

    // MARK: Values as the boards show them

    static func px(_ value: Float) -> String { "\(Int(value.rounded())) px" }
    static func percent(_ fraction: Double) -> String { "\(Int((fraction * 100).rounded())) %" }

    // MARK: Dropper (Studio board)

    @MainActor
    static func dropper(_ s: ToolSettings, defaults: MaterialParams, update: @escaping ToolSettingsUpdate) -> PanelSpec {
        // On paper the dropper lays a dab (paper.dabSize); elsewhere a drop (dropSize).
        let onPaper = s.material.paper != nil
        let size = onPaper ? s.material.paper!.dabSize : s.material.dropSize
        let range = ParamRange.around(onPaper ? defaults.paper?.dabSize ?? size : defaults.dropSize)
        let dropSize = SliderSpec(label: "Drop size", fraction: range.fraction(size), valueText: px(size * s.canvasShortSide)) { f in
            update { settings in
                if onPaper { settings.material.paper?.dabSize = range.value(f) } else { settings.material.dropSize = range.value(f) }
            }
        }
        // Flow: how fast a held drop grows.
        let flow = multiplier.fraction(s.options.pourRate)
        var sliders = [
            dropSize,
            SliderSpec(label: "Flow", fraction: flow, valueText: percent(flow)) { f in
                update { $0.options.pourRate = multiplier.value(f) }
            },
        ]
        var controls: [PanelControl] = []
        // Ink weight and Sinks/Floats: the current ink's density against the liquid's, where ink
        // sinks or floats (a liquid seen from the side); its size is the weight, its sign the way.
        if let weight = s.inkWeight {
            let bundled = abs(s.bundledInkWeight ?? 1)
            let range = ParamRange.around(bundled > 0 ? bundled : 1)
            let floats = weight < 0
            let heaviness = range.fraction(max(abs(weight), range.value(0)))
            sliders.append(SliderSpec(label: "Ink weight", fraction: heaviness, valueText: weightWord(heaviness)) { f in
                update { $0.inkWeight = (floats ? -1 : 1) * range.value(f) }
            })
            controls.append(.sliders(sliders))
            controls.append(.choice(ChoiceSpec(label: "Ink", style: .segmented,
                                               options: [.init(id: "sinks", title: "Sinks"), .init(id: "floats", title: "Floats")],
                                               selected: floats ? "floats" : "sinks") { id in
                update { settings in
                    let size = max(abs(settings.inkWeight ?? 0), range.value(0))
                    settings.inkWeight = id == "floats" ? -size : size
                }
            }))
        } else {
            controls.append(.sliders(sliders))
        }
        return PanelSpec(id: "dropper", title: "Dropper", icon: .dropper, controls: controls)
    }

    /// The Ink weight slider's words, as the board shows them.
    static func weightWord(_ fraction: Double) -> String {
        fraction < 1.0 / 3 ? "Light" : fraction < 2.0 / 3 ? "Medium" : "Heavy"
    }

    // MARK: Finger (StudioFinger board); the stylus on marbling

    @MainActor
    static func finger(_ s: ToolSettings, defaults: MaterialParams, update: @escaping ToolSettingsUpdate) -> PanelSpec {
        if let marbling = s.material.marbling, let bath = defaults.marbling {
            // The stylus: its path's falloff (how wide it pulls) and its shift (how far).
            let width = ParamRange.around(bath.falloffLength), shift = ParamRange.around(bath.stylusShift)
            return PanelSpec(id: "finger", title: "Stylus", icon: .stylus, controls: [
                .sliders([
                    SliderSpec(label: "Size", fraction: width.fraction(marbling.falloffLength), valueText: px(marbling.falloffLength)) { f in
                        update { $0.material.topView?.marbling?.falloffLength = width.value(f) }
                    },
                    SliderSpec(label: "Strength", fraction: shift.fraction(marbling.stylusShift),
                               valueText: percent(shift.fraction(marbling.stylusShift))) { f in
                        update { $0.material.topView?.marbling?.stylusShift = shift.value(f) }
                    },
                ]),
            ])
        }
        let radius = ParamRange.around(defaults.stirRadius)
        // Strength: the finger's push; a thick liquid with none (honey) is moved by its drag instead.
        let strength: SliderSpec
        if defaults.stirStrength > 0 {
            let range = ParamRange.around(defaults.stirStrength)
            strength = SliderSpec(label: "Strength", fraction: range.fraction(s.material.stirStrength),
                                  valueText: percent(range.fraction(s.material.stirStrength))) { f in
                update { $0.material.stirStrength = range.value(f) }
            }
        } else {
            strength = SliderSpec(label: "Strength", fraction: Double(s.material.stirDrag),
                                  valueText: percent(Double(s.material.stirDrag))) { f in
                update { $0.material.stirDrag = Float(f) }
            }
        }
        var controls: [PanelControl] = [
            .sliders([
                SliderSpec(label: "Size", fraction: radius.fraction(s.material.stirRadius), valueText: px(s.material.stirRadius * s.canvasShortSide)) { f in
                    update { $0.material.stirRadius = radius.value(f) }
                },
                strength,
            ]),
        ]
        // Ripples: a liquid's surface ripples, on at the material's own height or off.
        if s.material.isLiquid, defaults.rippleStrength > 0 {
            controls.append(.toggle(ToggleSpec(label: "Ripples", isOn: s.material.rippleStrength > 0) { on in
                update { $0.material.rippleStrength = on ? defaults.rippleStrength : 0 }
            }))
        }
        return PanelSpec(id: "finger", title: "Finger", icon: .finger, controls: controls)
    }

    // MARK: Brush on water (StudioBrush board)

    static let waterTypes: [(BrushType, String)] = [(.round, "Round"), (.flat, "Flat"), (.fan, "Fan")]

    @MainActor
    static func waterBrush(_ s: ToolSettings, update: @escaping ToolSettingsUpdate) -> PanelSpec {
        PanelSpec(id: "brush.water", title: "Brush", icon: .brush, controls: [
            .sliders([
                SliderSpec(label: "Size", fraction: brushSize.fraction(s.brush.size), valueText: px(s.brush.size)) { f in
                    update { $0.brush.size = brushSize.value(f).rounded() }
                },
                // On a liquid the trail's density follows the pigment.
                SliderSpec(label: "Flow", fraction: Double(s.brush.pigment), valueText: percent(Double(s.brush.pigment))) { f in
                    update { $0.brush.pigment = Float(f) }
                },
                // Softness: the width of the trail's soft edge.
                SliderSpec(label: "Softness", fraction: multiplier.fraction(s.options.brushSoftness),
                           valueText: percent(multiplier.fraction(s.options.brushSoftness))) { f in
                    update { $0.options.brushSoftness = multiplier.value(f) }
                },
            ]),
            .choice(ChoiceSpec(label: "Brush type", style: .segmented,
                               options: waterTypes.map { .init(id: $0.0.rawValue, title: $0.1) },
                               selected: s.brush.type.rawValue) { id in
                guard let type = BrushType(rawValue: id) else { return }
                update { $0.select(.brush(type)) }
            }),
        ])
    }

    // MARK: Brush on paper and paint (StudioPaper board)

    static let paperTypes: [(ToolCatalog.Entry, String, PendaIcon)] = [
        (.round, "Round", .brushRound), (.flat, "Flat", .brushFlat), (.fan, "Fan", .brushFan),
        (.dry, "Dry", .brushDry), (.mop, "Mop", .brushMop),
    ]

    @MainActor
    static func paperBrush(_ s: ToolSettings, update: @escaping ToolSettingsUpdate) -> PanelSpec {
        let size = s.effectiveBrushSize
        return PanelSpec(id: "brush.paper", title: "Brush", icon: .brush, controls: [
            .choice(ChoiceSpec(label: "Brush type", style: .tiles(columns: 3, showsLabel: false),
                               options: paperTypes.map { .init(id: $0.0.rawValue, title: $0.1, mark: .glyph($0.2)) },
                               selected: ToolCatalog.activeEntry(s).rawValue) { id in
                guard let entry = ToolCatalog.Entry(rawValue: id) else { return }
                update { ToolCatalog.choose(entry, in: &$0) }
            }),
            .sliders([
                SliderSpec(label: "Size", fraction: brushSize.fraction(size), valueText: px(size)) { f in
                    update { $0.brush.size = brushSize.value(f).rounded() }
                },
                SliderSpec(label: "Water", fraction: Double(s.brush.water), valueText: percent(Double(s.brush.water))) { f in
                    update { $0.brush.water = Float(f) }
                },
                SliderSpec(label: "Pigment", fraction: Double(s.brush.pigment), valueText: percent(Double(s.brush.pigment))) { f in
                    update { $0.brush.pigment = Float(f) }
                },
            ]),
            .toggle(ToggleSpec(label: "Wet on wet", isOn: s.brush.wetOnWet) { on in
                update { $0.brush.wetOnWet = on }
            }),
        ])
    }

    // MARK: Palette knife (StudioKnife board)

    @MainActor
    static func knife(_ s: ToolSettings, update: @escaping ToolSettingsUpdate) -> PanelSpec {
        let loaded = s.brush.water > 0
        return PanelSpec(id: "knife", title: "Palette knife", icon: .knife, controls: [
            .sliders([
                SliderSpec(label: "Blade width", fraction: brushSize.fraction(s.brush.size), valueText: px(s.brush.size)) { f in
                    update { $0.brush.size = brushSize.value(f).rounded() }
                },
                // Pressure: how hard the blade presses (a mouse can press harder than its fixed touch).
                SliderSpec(label: "Pressure", fraction: multiplier.fraction(s.options.knifePressure),
                           valueText: percent(multiplier.fraction(s.options.knifePressure))) { f in
                    update { $0.options.knifePressure = multiplier.value(f) }
                },
                // The knife's load is the brush's water: 0 is a clean blade.
                SliderSpec(label: "Paint load", fraction: Double(s.brush.water), valueText: percent(Double(s.brush.water))) { f in
                    update { $0.brush.water = Float(f) }
                },
            ]),
            .choice(ChoiceSpec(label: "Stroke", style: .segmented,
                               options: [.init(id: "spread", title: "Spread"), .init(id: "scrape", title: "Scrape")],
                               selected: loaded ? "spread" : "scrape") { id in
                update { $0.brush.water = id == "scrape" ? 0 : BrushSettings.defaults(for: .knife).water }
            }),
            .toggle(ToggleSpec(label: "Pick up wet paint", isOn: s.options.knifePickup) { on in
                update { $0.options.knifePickup = on }
            }),
        ])
    }

    // MARK: Pen and pencil (StudioPen board; Fineliner is not a v1 tool)

    @MainActor
    static func pen(_ s: ToolSettings, update: @escaping ToolSettingsUpdate) -> PanelSpec {
        let entries: [(ToolCatalog.Entry, String, PendaIcon)] = [(.pen, "Pen", .pen), (.pencil, "Pencil", .pencil)]
        let shown = entries.filter { $0.0.works(on: s.material) }
        let isPencil = s.tool == .pencil
        var controls: [PanelControl] = [
            .choice(ChoiceSpec(label: "Pen type", style: .tiles(columns: 3, showsLabel: false),
                               options: shown.map { .init(id: $0.0.rawValue, title: $0.1, mark: .icon($0.2)) },
                               selected: ToolCatalog.activeEntry(s).rawValue) { id in
                guard let entry = ToolCatalog.Entry(rawValue: id) else { return }
                update { ToolCatalog.choose(entry, in: &$0) }
            }),
        ]
        // The pen's nib and ink; the pencil has neither, so its panel is the type only.
        if !isPencil {
            let o = s.options
            // Pressure: right is a lighter touch (a lower response curve) for the same line.
            let response = 1 - penPressure.fraction(o.penPressureGamma)
            controls += [
                .sliders([
                    SliderSpec(label: "Width", fraction: multiplier.fraction(o.penWidth),
                               valueText: px(PenModel.width(pressure: 1, speed: 0, options: o))) { f in
                        update { $0.options.penWidth = multiplier.value(f) }
                    },
                    SliderSpec(label: "Ink flow", fraction: multiplier.fraction(o.penInkFlow),
                               valueText: percent(multiplier.fraction(o.penInkFlow))) { f in
                        update { $0.options.penInkFlow = multiplier.value(f) }
                    },
                    SliderSpec(label: "Pressure", fraction: response, valueText: percent(response)) { f in
                        update { $0.options.penPressureGamma = penPressure.value(1 - f) }
                    },
                ]),
                .toggle(ToggleSpec(label: "Bleed when wet", isOn: o.penBleed > dryPenBleed) { on in
                    update { $0.options.penBleed = on ? ToolOptions.defaults.penBleed : dryPenBleed }
                }),
            ]
        }
        return PanelSpec(id: "pen", title: isPencil ? "Pencil" : "Pen", icon: isPencil ? .pencil : .pen, controls: controls)
    }

    /// The pen's pressure response curve (gamma) round the engine's.
    static let penPressure = ParamRange.around(PenModel.flexPower)

    // MARK: Resist line (StudioSilk board)

    /// The resist line's width, canvas px, round the engine's.
    static let resistWidth = ParamRange.around(ToolOptions.defaults.resistWidth)
    /// Smoothing, 0 (the raw input) to the engine's most.
    static let resistSmoothing = ParamRange.linear(0, ToolOptions.maxSmoothing)

    @MainActor
    static func resist(_ s: ToolSettings, update: @escaping ToolSettingsUpdate) -> PanelSpec {
        let o = s.options
        return PanelSpec(id: "resist", title: "Resist line", icon: .resist, controls: [
            .sliders([
                SliderSpec(label: "Width", fraction: resistWidth.fraction(o.resistWidth), valueText: px(o.resistWidth)) { f in
                    update { $0.options.resistWidth = resistWidth.value(f) }
                },
                SliderSpec(label: "Smoothing", fraction: resistSmoothing.fraction(o.resistSmoothing),
                           valueText: percent(resistSmoothing.fraction(o.resistSmoothing))) { f in
                    update { $0.options.resistSmoothing = resistSmoothing.value(f) }
                },
            ]),
            .choice(ChoiceSpec(label: "Line", style: .tiles(columns: 3, showsLabel: true), options: [
                .init(id: ResistColour.clear.rawValue, title: "Clear", mark: .swatch(T.Material.resistClear)),
                .init(id: ResistColour.gold.rawValue, title: "Gold", mark: .swatch(T.Material.resistGold)),
                .init(id: ResistColour.black.rawValue, title: "Black", mark: .swatch(T.Material.resistBlack)),
            ], selected: o.resistColour.rawValue) { id in
                guard let colour = ResistColour(rawValue: id) else { return }
                update { $0.options.resistColour = colour }
            }),
            // Closed shapes: a line ending near its start closes exactly (12 pt at the board's zoom).
            .toggle(ToggleSpec(label: "Closed shapes", isOn: o.closesResistShapes) { on in
                update { $0.options.closesResistShapes = on }
            }),
        ])
    }

    // MARK: Comb (StudioMarbling board)

    @MainActor
    static func comb(_ s: ToolSettings, defaults: MaterialParams, actions: Actions,
                     update: @escaping ToolSettingsUpdate) -> PanelSpec {
        let bath = s.material.marbling
        let spacing = bath?.combSpacing ?? 0
        // Depth is the rake's shift; it stays above 0, or the bath would have no rake.
        let depth = ParamRange.around(defaults.marbling?.combShift ?? 1)
        let shift = bath?.combShift ?? 0
        return PanelSpec(id: "comb", title: "Comb", icon: .comb, controls: [
            .choice(ChoiceSpec(label: "Pattern", style: .tiles(columns: 2, showsLabel: false), options: [
                .init(id: "free", title: "Free", mark: .glyph(.patternFree)),
                .init(id: "chevron", title: "Chevron", mark: .glyph(.patternChevron)),
                .init(id: "nonpareil", title: "Nonpareil", mark: .glyph(.patternNonpareil)),
                .init(id: "bouquet", title: "Bouquet", mark: .glyph(.patternBouquet)),
            ], selected: s.pattern.rawValue) { id in
                // A pattern is a few scripted pulls, added as one undoable step; Free adds none.
                guard let pattern = MarblingPattern(rawValue: id) else { return }
                update { $0.pattern = pattern }
                if pattern != .free { actions.applyPattern(pattern) }
            }),
            .sliders([
                // Each pull keeps the spacing it began with, so a change shapes the next pull only.
                SliderSpec(label: "Tine spacing", fraction: tineSpacing.fraction(spacing), valueText: px(spacing)) { f in
                    update { $0.material.topView?.marbling?.combSpacing = tineSpacing.value(f).rounded() }
                },
                // Tines across the tray's short side: the spacing follows (and the spacing slider
                // with it: both are log scales, so one's fraction is the other's mirror).
                SliderSpec(label: "Tines", fraction: tineCount(s.canvasShortSide).fraction(tines(spacing, s.canvasShortSide)),
                           valueText: "\(Int(tines(spacing, s.canvasShortSide).rounded()))") { f in
                    update { $0.material.topView?.marbling?.combSpacing = s.canvasShortSide / tineCount(s.canvasShortSide).value(f).rounded() }
                },
                SliderSpec(label: "Depth", fraction: depth.fraction(shift), valueText: percent(depth.fraction(shift))) { f in
                    update { $0.material.topView?.marbling?.combShift = depth.value(f) }
                },
            ]),
            // Alternate: neighbouring tines shift the paint opposite ways.
            .toggle(ToggleSpec(label: "Alternate", isOn: s.options.combAlternate) { on in
                update { $0.options.combAlternate = on }
            }),
        ])
    }

    /// Tines across the tray's short side at `spacing`, and their range (the spacing slider's, turned over).
    static func tines(_ spacing: Float, _ shortSide: Float = standardShortSide) -> Float { spacing > 0 ? shortSide / spacing : 0 }
    static func tineCount(_ shortSide: Float = standardShortSide) -> ParamRange {
        .log(shortSide / tineSpacing.value(1), shortSide / tineSpacing.value(0))
    }
}
