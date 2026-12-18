import AppKit
import PendaUI
import SwiftUI

@main
struct PendaApp: App {
    @State private var studio = StudioModel()
    /// Step RL1: Sparkle, checking daily.
    @StateObject private var updates = Updates()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        // Deliver every mouse and trackpad sample, so fast strokes keep their full path.
        NSEvent.isMouseCoalescingEnabled = false
        // Menu shortcuts work whether or not the canvas has focus.
        MenuKeyRouter.install()
        // Step HR2: whether hand sessions are recorded is decided now, at launch.
        _ = StudioModel.handSessionsFolder
        // Geist (step 4.1); without it every style falls back to the system font.
        PendaFont.register()
        // The menus are the boards' (step 4.7): no items AppKit adds on its own (Enter Full
        // Screen, tabs, dictation, emoji).
        UserDefaults.standard.register(defaults: [
            "NSFullScreenMenuItemEverywhere": false,
            "NSDisabledDictationMenuItem": true,
            "NSDisabledCharacterPaletteMenuItem": true,
        ])
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    /// The smallest window the studio layout fits (step 4.1): derived from the boards' bars and panels.
    private var minimumSize: CGSize { StudioMetrics.minimumWindowSize() }

    var body: some Scene {
        Window("Penda", id: "studio") {
            RootView(studio: studio)
                .frame(minWidth: minimumSize.width, minHeight: minimumSize.height)
                .onAppear {
                    delegate.studio = studio
                    MenuKeyRouter.studio = studio
                }
        }
        .defaultSize(PendaTokens.Window.defaultSize)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            PendaCommands(studio: studio)
            UpdateCommands(updates: updates)
        }
    }
}

/// Opening .penda files from Finder, and saving when the app goes to the background or quits
/// (step 4.7).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var studio: StudioModel? {
        didSet {
            let waiting = filesWaiting
            filesWaiting = []
            for url in waiting { studio?.openFile(url) }
        }
    }
    private var filesWaiting: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.pathExtension == ArtworkStore.fileExtension {
            if let studio { studio.openFile(url) } else { filesWaiting.append(url) }
        }
    }

    /// Step HR2: a hand session in progress is finished before Penda goes.
    func applicationWillTerminate(_ notification: Notification) {
        studio?.endHandSession(wait: true)
    }

    func applicationDidResignActive(_ notification: Notification) {
        studio?.saveArtwork()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let studio, studio.isExporting {
            // QuitExporting (step 4.8): keep Penda open, or stop the export and quit (the artwork
            // saved first).
            studio.confirmQuit { quit in
                guard quit else {
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
                if studio.artwork != nil, studio.flow.screen == .studio {
                    studio.saveArtwork { sender.reply(toApplicationShouldTerminate: true) }
                } else {
                    sender.reply(toApplicationShouldTerminate: true)
                }
            }
            return .terminateLater
        }
        guard let studio, studio.artwork != nil, studio.flow.screen == .studio else { return .terminateNow }
        studio.saveArtwork { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
