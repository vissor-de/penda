import PendaEngine
import PendaUI

/// The studio's tools (Tools board, step 4.2): what each is called, its icon and key, which apply
/// on a material (`Tool.works(on:)`), the dock's five and the All tools groups.
public enum ToolCatalog {
    /// A tool the studio offers: an engine tool, the Dry brush (Round with the Dry water), or the
    /// paper press (lifts a marbling print; no engine tool).
    public enum Entry: String, CaseIterable, Sendable {
        case dropper, finger, comb, press
        case round = "brush.round", flat = "brush.flat", fan = "brush.fan", dry = "brush.dry", mop = "brush.mop"
        case pen, resist, pencil, knife, blot
        /// The dock's brush: the brush type chosen last.
        case brush

        /// The engine tool it selects given the current tool; nil for the press.
        public func tool(current: Tool) -> Tool? {
            switch self {
            case .dropper: .dropper
            case .finger: .finger
            case .comb: .comb
            case .press: nil
            case .round, .dry: .brush(.round)
            case .flat: .brush(.flat)
            case .fan: .brush(.fan)
            case .mop: .brush(.mop)
            case .pen: .pen
            case .resist: .resist
            case .pencil: .pencil
            case .knife: .brush(.knife)
            case .blot: .blot
            case .brush:
                current.brushType.flatMap { $0 == .knife ? nil : .brush($0) } ?? .brush(.round)
            }
        }

        /// Whether it does anything on `material`. The paper press is hidden until it lifts a real
        /// print (step MK1: its print was the bath's picture and its ghost print a stub).
        public func works(on material: MaterialParams) -> Bool {
            switch self {
            case .press: ToolCatalog.paperPressAvailable && material.marbling != nil
            case .brush: Tool.brush(.round).works(on: material)
            default: tool(current: .dropper).map { $0.works(on: material) } ?? false
            }
        }

        /// Its tile in All tools or button in the dock, named for the material (the finger is the
        /// stylus on marbling).
        public func item(on material: MaterialParams) -> ToolItem {
            let marbling = material.marbling != nil
            return switch self {
            case .dropper: ToolItem(id: rawValue, name: "Dropper", icon: .dropper, key: "A")
            case .finger: marbling ? ToolItem(id: rawValue, name: "Stylus", icon: .stylus, key: "S")
                : ToolItem(id: rawValue, name: "Finger", icon: .finger, key: "S")
            case .comb: ToolItem(id: rawValue, name: "Comb", icon: .comb, key: "C")
            case .press: ToolItem(id: rawValue, name: "Paper press", icon: .press)
            case .round: ToolItem(id: rawValue, name: "Round brush", icon: .brush, key: "B")
            case .flat: ToolItem(id: rawValue, name: "Flat brush", icon: .brush, key: "⇧2")
            case .fan: ToolItem(id: rawValue, name: "Fan brush", icon: .brush, key: "⇧5")
            case .dry: ToolItem(id: rawValue, name: "Dry brush", icon: .brush)
            case .mop: ToolItem(id: rawValue, name: "Mop brush", icon: .brush, key: "⇧3")
            case .pen: ToolItem(id: rawValue, name: "Pen", icon: .pen, key: "P")
            case .resist: ToolItem(id: rawValue, name: "Resist line", icon: .resist, key: "R")
            case .pencil: ToolItem(id: rawValue, name: "Pencil", icon: .pencil, key: "G")
            case .knife: ToolItem(id: rawValue, name: "Palette knife", icon: .knife, key: "K")
            case .blot: ToolItem(id: rawValue, name: "Blotting paper", icon: .blot, key: "L")
            case .brush: ToolItem(id: rawValue, name: "Brush", icon: .brush, key: "B")
            }
        }
    }

    /// Step MK1: the paper press shows in the dock and All tools only once a real print lift
    /// exists. Task-local, so a test can turn it on for itself.
    @TaskLocal public static var paperPressAvailable = false

    /// The All tools groups as on the Tools board. Straw, Fineliner and Sponge are not v1 tools.
    static let groups: [(title: String, entries: [Entry])] = [
        ("Liquid", [.dropper, .finger, .comb, .press]),
        ("Paint", [.round, .flat, .fan, .dry, .mop]),
        ("Draw", [.pen, .resist, .pencil, .knife]),
        ("Lift", [.blot]),
    ]

    /// The dock's tools in the boards' order of relevance; it shows the first five that apply.
    static let dockOrder: [Entry] = [.dropper, .finger, .brush, .knife, .comb, .press, .pen, .resist, .blot]

    /// The dock for `material`: the five most relevant tools that apply, in the boards' order.
    public static func dock(for material: MaterialParams) -> [ToolItem] {
        Array(dockOrder.filter { $0.works(on: material) }.prefix(StudioMetrics.dockToolsMax)).map { $0.item(on: material) }
    }

    /// All tools for `material`, named `materialName`: the board's groups, with every tool that does
    /// nothing on the material left out.
    public static func allTools(for material: MaterialParams, materialName: String) -> AllToolsSpec {
        AllToolsSpec(material: materialName, groups: groups.map { group in
            AllToolsSpec.Group(title: group.title, items: group.entries.filter { $0.works(on: material) }.map { $0.item(on: material) })
        })
    }

    /// The entry lit for `settings` in All tools: the Dry brush is Round with the Dry water.
    public static func activeEntry(_ settings: ToolSettings) -> Entry {
        switch settings.tool {
        case .dropper: .dropper
        case .finger: .finger
        case .comb: .comb
        case .pen: .pen
        case .pencil: .pencil
        case .resist: .resist
        case .blot: .blot
        case let .brush(type):
            switch type {
            case .round: settings.brush.water == BrushSettings.dryWater ? .dry : .round
            case .flat: .flat
            case .fan: .fan
            case .mop: .mop
            case .knife: .knife
            // The rigger has no tile on the boards (Shift-4 still selects it): it lights the brush.
            case .rigger: .brush
            }
        }
    }

    /// Chooses `entry`: the tool, and for the Dry brush the Dry water. The press is not chosen
    /// here (it opens the print sheet).
    public static func choose(_ entry: Entry, in settings: inout ToolSettings) {
        guard let tool = entry.tool(current: settings.tool) else { return }
        let wasDry = activeEntry(settings) == .dry
        settings.select(tool)
        if entry == .dry {
            settings.brush.water = BrushSettings.dryWater
        } else if wasDry, tool.brushType != nil {
            settings.brush.water = BrushSettings.defaults(for: settings.brush.type).water
        }
    }
}
