import AppKit
import PendaEngine
import PendaStudio

/// Sends key presses with Command to the menu bar before any view sees them.
///
/// SwiftUI's hosting view can take a Command shortcut without running it once the canvas (an
/// AppKit view inside it) has been clicked, so Command-Shift-D and Command-Shift-E did nothing.
/// Asking the main menu first makes every menu shortcut work whether or not the canvas has focus.
@MainActor
enum MenuKeyRouter {
    private static var monitor: Any?
    /// Step KB1: the studio the spec's items act on (set when the window appears).
    static weak var studio: StudioModel?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard KeyRouting.routesToMenu(modifiers: KeyModifiers(event.modifierFlags)) else { return event }
            // Local monitors run on the main thread, during event dispatch.
            nonisolated(unsafe) let pressed = event
            let handled = MainActor.assumeIsolated {
                NSApp.mainMenu?.performKeyEquivalent(with: pressed) ?? false || editText(pressed) || fromSpec(pressed)
            }
            return handled ? nil : event
        }
    }
}

/// Step KB1: a Command press the menu bar did not take (SwiftUI can drop or rebuild a menu
/// group) runs its MenuBarSpec item directly, when the item is enabled. Every spec shortcut
/// works however the menu bar is built: ⌘0 fit, ⌘1 100%, ⌘+ zoom in.
@MainActor
private func fromSpec(_ event: NSEvent) -> Bool {
    guard let studio = MenuKeyRouter.studio else { return false }
    let flags = event.modifierFlags
    let press = MenuBarSpec.KeyPress(characters: event.charactersIgnoringModifiers ?? "", keyCode: event.keyCode,
                                     command: flags.contains(.command), shift: flags.contains(.shift),
                                     option: flags.contains(.option), control: flags.contains(.control))
    guard let item = MenuBarSpec.item(for: press), MenuActions.isEnabled(item, studio: studio) else { return false }
    MenuActions.perform(item.command, studio: studio)
    return true
}

/// The menus are the boards' (step 4.7), with no Cut, Paste or Select All: in a name field
/// Command-X, V and A still do them.
@MainActor
private func editText(_ event: NSEvent) -> Bool {
    guard NSApp.keyWindow?.firstResponder is NSText,
          KeyModifiers(event.modifierFlags) == [.command] else { return false }
    let action: Selector? = switch event.charactersIgnoringModifiers {
    case "x": #selector(NSText.cut(_:))
    case "v": #selector(NSText.paste(_:))
    case "a": #selector(NSText.selectAll(_:))
    default: nil
    }
    guard let action else { return false }
    return NSApp.sendAction(action, to: nil, from: nil)
}

extension KeyModifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.control) { insert(.control) }
    }
}
