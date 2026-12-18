import AppKit
import PendaEngine
import PendaStudio
import PendaUI
import SwiftUI

/// The menu bar from MenuBarSpec (MenuBar, MenuPenda, MenuFile, MenuEdit, MenuView boards, step
/// 4.7): every item and shortcut as the boards show them; later steps' items left out. Edit's
/// Undo and Redo carry the gesture's name ("Undo Brush Stroke"). Items with a bare key (A, Space,
/// 1…) are off while a name field has the keyboard, so typing reaches the field.
struct PendaCommands: Commands {
    let studio: StudioModel

    var body: some Commands {
        CommandGroup(replacing: .appInfo) { items(MenuBarSpec.penda, from: 0, to: 1) }
        CommandGroup(replacing: .appSettings) {
            ForEach(Array(MenuBarSpec.penda.shownItems.filter { $0.command == .settings }.enumerated()), id: \.offset) { _, item in
                button(item)
            }
        }
        CommandGroup(replacing: .appVisibility) {
            ForEach(Array(MenuBarSpec.penda.shownItems.filter { $0.command == .hide }.enumerated()), id: \.offset) { _, item in
                button(item)
            }
        }
        CommandGroup(replacing: .newItem) { entries(MenuBarSpec.file.shown) }
        CommandGroup(replacing: .saveItem) {}
        CommandGroup(replacing: .importExport) {}
        CommandGroup(replacing: .printItem) {}
        CommandGroup(replacing: .undoRedo) { entries(MenuBarSpec.edit.shown) }
        CommandGroup(replacing: .pasteboard) {}
        CommandGroup(replacing: .textEditing) {}
        CommandGroup(replacing: .textFormatting) {}
        CommandGroup(replacing: .sidebar) {}
        // Step KB1: View's items are a group of their own after the sidebar's, not the toolbar
        // group: SwiftUI ties that one to a window toolbar, and Penda's window (hidden title
        // bar) has none, so it could drop the items. MenuKeyRouter runs every shortcut anyway.
        CommandGroup(after: .sidebar) { entries(MenuBarSpec.view.shown) }
        CommandGroup(replacing: .toolbar) {}
        CommandMenu("Create") { entries(MenuBarSpec.create.shown) }
        CommandGroup(replacing: .help) { entries(MenuBarSpec.help.shown) }
    }

    /// The Penda menu's About (Quit stays the system's own, which is the board's).
    @ViewBuilder private func items(_ menu: MenuBarSpec.Menu, from: Int, to: Int) -> some View {
        ForEach(Array(menu.shownItems.filter { $0.command == .about }.enumerated()), id: \.offset) { _, item in
            button(item)
        }
    }

    @ViewBuilder private func entries(_ entries: [MenuBarSpec.Entry]) -> some View {
        ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
            switch entry {
            case let .item(item): button(item)
            case .separator: Divider()
            }
        }
    }

    @ViewBuilder private func button(_ item: MenuBarSpec.Item) -> some View {
        let button = Button(title(item)) { MenuActions.perform(item.command, studio: studio) }
            .disabled(!MenuActions.isEnabled(item, studio: studio))
        if let shortcut = shortcut(item) {
            button.keyboardShortcut(MenuActions.keyboardShortcut(shortcut))
        } else {
            button
        }
    }

    /// The item's key: Hide interface's is Settings' choice (step 4.9).
    private func shortcut(_ item: MenuBarSpec.Item) -> MenuBarSpec.Shortcut? {
        item.command == .hideInterface ? studio.appSettings.hideInterfaceKey.shortcut : item.shortcut
    }

    private func title(_ item: MenuBarSpec.Item) -> String {
        switch item.command {
        case .undo: studio.undoName.map { "Undo \($0)" } ?? item.title
        case .redo: studio.redoName.map { "Redo \($0)" } ?? item.title
        case .pause: studio.isPaused ? "Resume" : item.title
        case .hideInterface: studio.isInterfaceHidden ? "Show interface" : item.title
        case .hands: studio.camera.isOn ? "Turn off hands" : item.title
        default: item.title
        }
    }
}

@MainActor
enum MenuActions {
    static func keyboardShortcut(_ shortcut: MenuBarSpec.Shortcut) -> KeyboardShortcut {
        var modifiers: EventModifiers = []
        if shortcut.command { modifiers.insert(.command) }
        if shortcut.shift { modifiers.insert(.shift) }
        let key: KeyEquivalent = switch shortcut.key {
        case let .character(character): KeyEquivalent(character)
        case .space: .space
        case .tab: .tab
        case .delete: .delete
        }
        return KeyboardShortcut(key, modifiers: modifiers)
    }

    /// Whether a text field (colour hex, collection name, preset, artwork) has the keyboard.
    static func isTyping(_ studio: StudioModel) -> Bool {
        studio.gallery.renaming != nil || studio.colourView.hexText != nil || studio.colourView.renaming != nil || studio.physicsView.saving != nil
            || NSApp.keyWindow?.firstResponder is NSText
    }

    static func isEnabled(_ item: MenuBarSpec.Item, studio: StudioModel) -> Bool {
        let inStudio = studio.flow.screen == .studio
        let key = item.command == .hideInterface ? studio.appSettings.hideInterfaceKey.shortcut : item.shortcut
        if let key, !key.command, isTyping(studio) { return false }
        switch item.command {
        case .about, .settings, .hide, .quit, .showGuide: return true
        case .newCanvas: return studio.flow.screen == .gallery || studio.flow.screen == .welcome || inStudio
        case .gallery: return inStudio || studio.flow.screen == .newCanvas
        case .duplicate, .rename, .exportArtworkFile: return studio.commandArtwork != nil
        case .close: return true
        case .export: return inStudio && !studio.isExporting
        case .exportAgain: return inStudio && !studio.isExporting && studio.exportStore.last != nil
        case .hands: return inStudio
        case .undo: return inStudio && studio.undoName != nil
        case .redo: return inStudio && studio.redoName != nil
        case .clearCanvas, .copyImage: return inStudio
        case .fullScreen, .performance: return true
        case .hideInterface, .zoomIn, .zoomOut, .fitToWindow, .actualSize, .allTools, .editInks, .slowMotion, .pause:
            return inStudio
        case .ink1, .ink2, .ink3, .ink4: return inStudio
        case .dropper, .finger, .brush, .pen, .blot:
            guard inStudio, let tool = tool(item.command, studio: studio) else { return false }
            return tool.works(on: studio.material)
        }
    }

    /// The tool a Create item selects, as its key does on the canvas (S is the stylus on marbling).
    private static func tool(_ command: MenuBarSpec.Command, studio: StudioModel) -> Tool? {
        let key: String = switch command {
        case .dropper: "a"
        case .finger: "s"
        case .brush: "b"
        case .pen: "p"
        case .blot: "l"
        default: ""
        }
        guard case let .selectTool(tool)? = KeyRouting.action(for: key, modifiers: [], digit: nil,
                                                              brushActive: studio.tool.brushType != nil) else { return nil }
        return tool
    }

    static func perform(_ command: MenuBarSpec.Command, studio: StudioModel) {
        switch command {
        case .about: studio.isAboutOpen = true
        case .settings: studio.openSettings()
        case .showGuide: studio.replayGuide()
        case .hands: studio.toggleHands()
        case .export: studio.openExport()
        case .exportAgain: studio.exportAgain()
        case .hide: NSApp.hide(nil)
        case .quit: NSApp.terminate(nil)
        case .newCanvas:
            if studio.flow.screen == .studio {
                studio.back()
                studio.startCreating()
            } else {
                studio.startCreating()
            }
        case .gallery: studio.back()
        case .duplicate: studio.commandArtwork.map { studio.duplicate($0) }
        case .rename: studio.commandArtwork.map { studio.beginRename($0) }
        case .exportArtworkFile: studio.commandArtwork.map { studio.exportArtworkFile($0) }
        case .close:
            if studio.flow.screen == .studio || studio.flow.screen == .newCanvas {
                studio.back()
            } else {
                NSApp.keyWindow?.performClose(nil)
            }
        case .undo: studio.undo()
        case .redo: studio.redo()
        case .clearCanvas: studio.clearCanvas()
        case .copyImage:
            if NSApp.keyWindow?.firstResponder is NSText {
                NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
            } else {
                studio.copyImage()
            }
        case .fullScreen: NSApp.keyWindow?.toggleFullScreen(nil)
        case .hideInterface: studio.isInterfaceHidden.toggle()
        case .zoomIn: studio.zoomStep(1)
        case .zoomOut: studio.zoomStep(-1)
        case .fitToWindow: studio.fitToWindow()
        case .actualSize: studio.actualSize()
        case .performance: studio.isDebugOverlayVisible.toggle()
        case .dropper, .finger, .brush, .pen, .blot:
            if let tool = tool(command, studio: studio) { studio.select(tool) }
        case .allTools: studio.togglePanel(.allTools)
        case .ink1: studio.chooseInk(0)
        case .ink2: studio.chooseInk(1)
        case .ink3: studio.chooseInk(2)
        case .ink4: studio.chooseInk(3)
        case .editInks: studio.togglePanel(.colour)
        case .slowMotion: studio.toggleSlowMotion()
        case .pause: studio.togglePause()
        }
    }
}
