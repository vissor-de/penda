import AppKit
import SwiftUI

private typealias T = PendaTokens

public extension EnvironmentValues {
    /// Draw the window's buttons as a picture (snapshots: AppKit's buttons do not render offscreen).
    @Entry var windowButtonsAsPicture = false
    /// The window is in full screen: macOS hides its buttons, so the bar leaves out their place.
    @Entry var isWindowFullScreen = false
}

/// The window's close, minimise and zoom buttons as the top-left bar's first element (fix-1): a
/// slot of their size that moves the window's own standard buttons onto itself. In full screen
/// macOS hides them and the slot takes no room.
struct WindowButtons: View {
    /// A divider follows (bars that use dividers: Studio, New canvas).
    var divider = true
    @Environment(\.windowButtonsAsPicture) private var asPicture
    @Environment(\.isWindowFullScreen) private var isFullScreen

    var body: some View {
        if !isFullScreen {
            Group {
                if asPicture {
                    WindowButtonsPicture()
                } else {
                    WindowButtonsSlot()
                }
            }
            .frame(width: T.Layout.windowButtons.width, height: T.Layout.windowButtons.height)
            .frame(height: T.Layout.iconButton)
            .accessibilityHidden(true)
            if divider { BarDivider() }
        }
    }
}

/// The buttons as macOS draws them in an active window, for snapshots.
struct WindowButtonsPicture: View {
    var body: some View {
        HStack(spacing: T.Layout.windowButtonSpacing - T.Layout.windowButton) {
            ForEach(T.Window.all, id: \.self) { token in
                Circle()
                    .fill(token.color)
                    .frame(width: T.Layout.windowButton - T.Window.dotInset, height: T.Layout.windowButton - T.Window.dotInset)
                    .frame(width: T.Layout.windowButton, height: T.Layout.windowButton)
            }
        }
    }
}

struct WindowButtonsSlot: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowButtonsSlotView { WindowButtonsSlotView() }
    func updateNSView(_ nsView: WindowButtonsSlotView, context: Context) { nsView.place() }
}

/// Moves the window's standard buttons onto this view, and keeps them there through resizes,
/// full screen and focus changes. Gone from the window, it gives them back to macOS.
final class WindowButtonsSlotView: NSView {
    private var observers: [NSObjectProtocol] = []
    private var isPlacing = false
    private weak var placedWindow: NSWindow?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow !== window { release() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        let center = NotificationCenter.default
        let names: [Notification.Name] = [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
                                          NSWindow.didExitFullScreenNotification, NSWindow.didBecomeKeyNotification,
                                          NSWindow.didResignKeyNotification, NSWindow.didBecomeMainNotification,
                                          NSWindow.didResignMainNotification, NSWindow.didChangeBackingPropertiesNotification]
        observers = names.map { name in
            center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.placeSoon() }
            }
        }
        // AppKit lays the title bar out again on its own (resizes, focus): put them back each time.
        if let close = window.standardWindowButton(.closeButton) {
            close.postsFrameChangedNotifications = true
            observers.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: close, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.placeSoon() }
            })
        }
        placedWindow = window
        placeSoon()
    }

    override func layout() {
        super.layout()
        place()
    }

    private func placeSoon() {
        place()
        DispatchQueue.main.async { [weak self] in self?.place() }
    }

    /// Where macOS put the title bar and the buttons, kept per window while any slot holds them.
    private struct Original {
        var slots: Int
        var titlebarHeight: CGFloat
        var origins: [NSPoint]
    }

    private static var originals: [ObjectIdentifier: Original] = [:]

    private static let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

    /// The buttons centred on this view, 20 pt apart, inside a title bar tall enough to hold them.
    func place() {
        guard !isPlacing, let window, !window.styleMask.contains(.fullScreen),
              let close = window.standardWindowButton(.closeButton),
              let titlebar = close.superview, let container = titlebar.superview else { return }
        isPlacing = true
        defer { isPlacing = false }
        let buttons = Self.types.compactMap { window.standardWindowButton($0) }
        let key = ObjectIdentifier(window)
        if !holds {
            holds = true
            if var original = Self.originals[key] {
                original.slots += 1
                Self.originals[key] = original
            } else {
                Self.originals[key] = Original(slots: 1, titlebarHeight: container.frame.height,
                                               origins: buttons.map(\.frame.origin))
            }
        }
        let slot = convert(bounds, to: nil) // window coordinates, origin bottom left
        let frameHeight = window.frame.height
        // The title bar container reaches from the window's top to just under the slot, and no
        // further right than the slot, so it covers nothing else of the bar.
        let bottom = floor(slot.minY) - 2
        let wanted = NSRect(x: 0, y: bottom, width: ceil(slot.maxX) + 2, height: frameHeight - bottom)
        if container.frame != wanted { container.frame = wanted }
        if titlebar.frame != container.bounds { titlebar.frame = container.bounds }
        let inBar = titlebar.convert(slot, from: nil)
        let spacing = PendaTokens.Layout.windowButtonSpacing
        for (index, button) in buttons.enumerated() {
            let origin = NSPoint(x: inBar.minX + CGFloat(index) * spacing,
                                 y: round(inBar.midY - button.frame.height / 2))
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
        }
    }

    private var holds = false

    /// Off this window: when no other slot holds them, the buttons go back where macOS put them.
    private func release() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        guard let window = placedWindow else { return }
        placedWindow = nil
        guard holds else { return }
        holds = false
        let key = ObjectIdentifier(window)
        guard var original = Self.originals[key] else { return }
        original.slots -= 1
        guard original.slots == 0 else {
            Self.originals[key] = original
            return
        }
        Self.originals[key] = nil
        let buttons = Self.types.compactMap { window.standardWindowButton($0) }
        // A slot on the next screen may take them at once; give them back after this layout pass.
        DispatchQueue.main.async {
            guard Self.originals[key] == nil, !window.styleMask.contains(.fullScreen),
                  let titlebar = buttons.first?.superview, let container = titlebar.superview else { return }
            container.frame = NSRect(x: 0, y: window.frame.height - original.titlebarHeight, width: window.frame.width,
                                     height: original.titlebarHeight)
            titlebar.frame = container.bounds
            for (button, origin) in zip(buttons, original.origins) { button.setFrameOrigin(origin) }
        }
    }
}
