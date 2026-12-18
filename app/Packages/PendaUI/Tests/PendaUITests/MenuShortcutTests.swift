import PendaStudio
import Testing

/// Step KB1: every MenuBarSpec item with a Command shortcut resolves to its command from the
/// press alone, so MenuKeyRouter can run it when the menu bar misses it.
struct MenuShortcutTests {
    typealias Press = MenuBarSpec.KeyPress

    static func press(for shortcut: MenuBarSpec.Shortcut) -> Press {
        let characters: String = switch shortcut.key {
        case let .character(character): shortcut.shift ? String(character).uppercased() : String(character)
        case .delete: "\u{7F}"
        case .space: " "
        case .tab: "\t"
        }
        return Press(characters: characters, shift: shortcut.shift)
    }

    @Test func everyCommandShortcutResolvesToItsCommand() {
        let items = MenuBarSpec.menus.flatMap(\.shownItems).filter { $0.shortcut?.command == true }
        #expect(items.count >= 15)
        for item in items {
            let found = MenuBarSpec.item(for: Self.press(for: item.shortcut!))
            #expect(found?.command == item.command, "\(item.title) \(item.shortcut!.display) found \(String(describing: found?.title))")
        }
    }

    @Test func zoomKeys() {
        #expect(MenuBarSpec.item(for: Press(characters: "0"))?.command == .fitToWindow)
        #expect(MenuBarSpec.item(for: Press(characters: "1"))?.command == .actualSize)
        #expect(MenuBarSpec.item(for: Press(characters: "="))?.command == .zoomIn)
        #expect(MenuBarSpec.item(for: Press(characters: "+", shift: true))?.command == .zoomIn)
        #expect(MenuBarSpec.item(for: Press(characters: "+"))?.command == .zoomIn)
        #expect(MenuBarSpec.item(for: Press(characters: "-"))?.command == .zoomOut)
        #expect(MenuBarSpec.item(for: Press(characters: "z", shift: true))?.command == .redo)
        #expect(MenuBarSpec.item(for: Press(characters: "Z", shift: true))?.command == .redo)
        #expect(MenuBarSpec.item(for: Press(characters: "z"))?.command == .undo)
    }

    /// The digit and minus keys match by key code on any layout (AZERTY ⌘0 types "à", German
    /// ⌘- is the "ß" key's place).
    @Test func digitsAndMinusByKeyCode() {
        #expect(MenuBarSpec.item(for: Press(characters: "à", keyCode: 29))?.command == .fitToWindow)
        #expect(MenuBarSpec.item(for: Press(characters: "&", keyCode: 18))?.command == .actualSize)
        #expect(MenuBarSpec.item(for: Press(characters: "ß", keyCode: 27))?.command == .zoomOut)
        // German: the "+" key types "+": zoom in.
        #expect(MenuBarSpec.item(for: Press(characters: "+", keyCode: 30))?.command == .zoomIn)
    }

    @Test func unmatchedPressesAreNotTaken() {
        #expect(MenuBarSpec.item(for: Press(characters: "k")) == nil)
        #expect(MenuBarSpec.item(for: Press(characters: "0", option: true)) == nil)
        #expect(MenuBarSpec.item(for: Press(characters: "0", control: true)) == nil)
        #expect(MenuBarSpec.item(for: Press(characters: "0", command: false)) == nil)
        #expect(MenuBarSpec.item(for: Press(characters: "1", shift: true)) == nil)
        #expect(MenuBarSpec.item(for: Press(characters: "")) == nil)
    }
}
