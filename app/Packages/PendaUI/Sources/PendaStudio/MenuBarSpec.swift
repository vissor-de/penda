import Foundation

/// The menu bar (MenuBar, MenuPenda, MenuFile, MenuEdit, MenuView boards, step 4.7): Penda, File,
/// Edit, View, Create, then the system's Window and Help. Items for features of later steps are
/// listed with `isLater` and left out of the bar until their step (none since 4.10).
/// The Create board's Sponge is not a v1 tool: its key, L, is Blotting paper's, which takes its
/// place. Help holds Show guide (step 4.9) under the system's search.
public enum MenuBarSpec {
    /// What an item does; the app performs it.
    public enum Command: String, Sendable, CaseIterable {
        case about, settings, hide, quit, showGuide
        case newCanvas, gallery, duplicate, rename, export, exportAgain, exportArtworkFile, close
        case undo, redo, clearCanvas, copyImage
        case fullScreen, hideInterface, zoomIn, zoomOut, fitToWindow, actualSize, hands, performance
        case dropper, finger, brush, pen, blot, allTools, ink1, ink2, ink3, ink4, editInks, slowMotion, pause
    }

    /// A key equivalent: the key and its modifiers, as the menu shows it ("⇧⌘G", "Space", "A").
    public struct Shortcut: Sendable, Equatable {
        public enum Key: Sendable, Equatable {
            case character(Character)
            case space, tab, delete
        }

        public var key: Key
        public var command = false
        public var shift = false

        public static func command(_ character: Character, shift: Bool = false) -> Shortcut {
            Shortcut(key: .character(character), command: true, shift: shift)
        }

        public static func bare(_ character: Character) -> Shortcut { Shortcut(key: .character(character)) }

        /// As the boards write it.
        public var display: String {
            let modifiers = (shift ? "⇧" : "") + (command ? "⌘" : "")
            let key = switch key {
            case let .character(character):
                switch character {
                case "=": "+"
                case "-": "−"
                default: String(character).uppercased()
                }
            case .space: "Space"
            case .tab: "Tab"
            case .delete: "⌫"
            }
            return modifiers + key
        }
    }

    public struct Item: Sendable, Equatable {
        public let title: String
        public let shortcut: Shortcut?
        public let command: Command
        /// A feature of a later step: hidden until then.
        public let isLater: Bool

        init(_ title: String, _ shortcut: Shortcut? = nil, _ command: Command, later: Bool = false) {
            self.title = title
            self.shortcut = shortcut
            self.command = command
            isLater = later
        }
    }

    /// An item, or a line between groups.
    public enum Entry: Sendable, Equatable {
        case item(Item)
        case separator
    }

    public struct Menu: Sendable, Equatable {
        public let title: String
        public let entries: [Entry]

        /// The items shown now (later steps' left out), with the lines between groups that still
        /// have items.
        public var shown: [Entry] {
            var result: [Entry] = []
            for entry in entries {
                switch entry {
                case let .item(item) where !item.isLater:
                    result.append(entry)
                case .separator where result.last.map({ $0 != .separator }) ?? false:
                    result.append(entry)
                default:
                    break
                }
            }
            if result.last == .separator { result.removeLast() }
            return result
        }

        public var shownItems: [Item] {
            shown.compactMap { if case let .item(item) = $0 { item } else { nil } }
        }
    }

    /// The bar's titles in order (the system adds Window and Help's search).
    public static let titles = ["Penda", "File", "Edit", "View", "Create", "Window", "Help"]

    public static let penda = Menu(title: "Penda", entries: [
        .item(Item("About Penda", nil, .about)),
        .separator,
        .item(Item("Settings…", .command(","), .settings)),
        .separator,
        .item(Item("Hide Penda", .command("h"), .hide)),
        .separator,
        .item(Item("Quit Penda", .command("q"), .quit)),
    ])

    /// File: the board's items; Export Artwork File… (a copy of the .penda file) joins them now.
    public static let file = Menu(title: "File", entries: [
        .item(Item("New canvas", .command("n"), .newCanvas)),
        .item(Item("Gallery", .command("g", shift: true), .gallery)),
        .separator,
        .item(Item("Duplicate", .command("d"), .duplicate)),
        .item(Item("Rename", nil, .rename)),
        .separator,
        .item(Item("Export…", .command("e"), .export)),
        .item(Item("Export again", .command("e", shift: true), .exportAgain)),
        .item(Item("Export Artwork File…", nil, .exportArtworkFile)),
        .separator,
        .item(Item("Close", .command("w"), .close)),
    ])

    public static let edit = Menu(title: "Edit", entries: [
        .item(Item("Undo", .command("z"), .undo)),
        .item(Item("Redo", .command("z", shift: true), .redo)),
        .separator,
        .item(Item("Clear canvas", Shortcut(key: .delete, command: true, shift: true), .clearCanvas)),
        .item(Item("Copy image", .command("c"), .copyImage)),
    ])

    public static let view = Menu(title: "View", entries: [
        .item(Item("Full screen", .bare("f"), .fullScreen)),
        .item(Item("Hide interface", Shortcut(key: .tab), .hideInterface)),
        .separator,
        .item(Item("Zoom in", .command("="), .zoomIn)),
        .item(Item("Zoom out", .command("-"), .zoomOut)),
        .item(Item("Fit to window", .command("0"), .fitToWindow)),
        .item(Item("Actual size", .command("1"), .actualSize)),
        .separator,
        .item(Item("Hands", .bare("h"), .hands)),
        .item(Item("Performance", .command("d", shift: true), .performance)),
    ])

    public static let create = Menu(title: "Create", entries: [
        .item(Item("Dropper", .bare("a"), .dropper)),
        .item(Item("Finger", .bare("s"), .finger)),
        .item(Item("Brush", .bare("b"), .brush)),
        .item(Item("Pen", .bare("p"), .pen)),
        .item(Item("Blotting paper", .bare("l"), .blot)),
        .item(Item("All tools", .bare("t"), .allTools)),
        .separator,
        .item(Item("Ink 1", .bare("1"), .ink1)),
        .item(Item("Ink 2", .bare("2"), .ink2)),
        .item(Item("Ink 3", .bare("3"), .ink3)),
        .item(Item("Ink 4", .bare("4"), .ink4)),
        .item(Item("Colours", .bare("i"), .editInks)),
        .separator,
        .item(Item("Slow motion", Shortcut(key: .space), .slowMotion)),
        .item(Item("Pause", .bare("."), .pause)),
        .item(Item("Full screen", .bare("f"), .fullScreen)),
    ])

    /// Help: the first-run guide again (step 4.9).
    public static let help = Menu(title: "Help", entries: [
        .item(Item("Show guide", nil, .showGuide)),
    ])

    public static let menus = [penda, file, edit, view, create, help]
}

// MARK: - Step KB1: shortcuts without the menu bar

extension MenuBarSpec {
    /// A key press with Command, as the menu router sees it.
    public struct KeyPress: Sendable, Equatable {
        /// `charactersIgnoringModifiers` (Shift still applies).
        public var characters: String
        /// The hardware key code, when known: digits and minus match by it on every layout.
        public var keyCode: UInt16?
        public var command: Bool
        public var shift: Bool
        public var option: Bool
        public var control: Bool

        public init(characters: String, keyCode: UInt16? = nil, command: Bool = true, shift: Bool = false,
                    option: Bool = false, control: Bool = false) {
            self.characters = characters
            self.keyCode = keyCode
            self.command = command
            self.shift = shift
            self.option = option
            self.control = control
        }
    }

    /// ANSI key codes of the digit keys and minus: the same physical keys on German, French and
    /// other layouts, whatever character they type (⌘0 on AZERTY types "à").
    public static let layoutFreeKeys: [UInt16: Character] = [
        29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9", 27: "-",
    ]

    /// The shown item whose Command shortcut is `press`, nil for none. ⌘+ (and ⌘⇧=) also zoom in,
    /// as in other creative apps.
    public static func item(for press: KeyPress) -> Item? {
        guard press.command, !press.option, !press.control else { return nil }
        let typed: Character? = press.keyCode.flatMap { layoutFreeKeys[$0] } ?? press.characters.lowercased().first
        guard let typed else { return nil }
        let items = menus.flatMap(\.shownItems)
        if typed == "+" || (typed == "=" && press.shift) {
            return items.first { $0.command == .zoomIn }
        }
        return items.first { item in
            guard let shortcut = item.shortcut, shortcut.command, shortcut.shift == press.shift else { return false }
            switch shortcut.key {
            case let .character(character): return Character(character.lowercased()) == typed
            case .delete: return typed == "\u{7F}" || typed == "\u{8}" || press.keyCode == 51
            case .space: return typed == " "
            case .tab: return typed == "\t"
            }
        }
    }
}
