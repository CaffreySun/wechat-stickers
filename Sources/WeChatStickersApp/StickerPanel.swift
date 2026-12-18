import AppKit
import QuartzCore

final class StickerPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onCancel?()
        } else {
            super.keyDown(with: event)
        }
    }
}

/// Owns the floating panel, positioning it below the status item and handling
/// outside-click / Esc dismissal.
final class StickerPanelController: NSObject {
    static let panelSize = NSSize(width: 412, height: 486)

    private let panel: StickerPanel
    let viewController: StickerPanelViewController
    private(set) var isShown = false

    private var statusButtonWindow: NSWindow?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    /// Timestamp of a hide triggered by the local mouse-down monitor. If a
    /// status-bar click event arrives right after (e.g. the status button window
    /// identity differs on newer macOS), the following mouse-up action must not
    /// immediately reopen the panel.
    private var lastLocalMonitorHide: Date?

    var onVisibilityChanged: ((Bool) -> Void)?

    init(store: StickerStore) {
        viewController = StickerPanelViewController(store: store)
        panel = StickerPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()

        panel.contentViewController = viewController
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.animationBehavior = .utilityWindow
        panel.setContentSize(Self.panelSize)
        panel.onCancel = { [weak self] in self?.hide() }
        viewController.onRequestClose = { [weak self] in self?.hide() }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidResignActive(_:)),
            name: NSApplication.didResignActiveNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        removeMonitors()
    }

    func toggle(relativeTo statusButton: NSStatusBarButton) {
        if isShown {
            hide()
            return
        }
        if let hiddenAt = lastLocalMonitorHide {
            lastLocalMonitorHide = nil
            if Date().timeIntervalSince(hiddenAt) < 0.5 {
                // This click's mouseDown already closed the panel; keep it closed.
                return
            }
        }
        show(relativeTo: statusButton)
    }

    func show(relativeTo statusButton: NSStatusBarButton) {
        guard !isShown else { return }
        lastLocalMonitorHide = nil
        statusButtonWindow = statusButton.window
        positionPanel(relativeTo: statusButton)
        isShown = true
        panel.alphaValue = 0
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
        installMonitors()
        viewController.panelWillShow()
        onVisibilityChanged?(true)
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        removeMonitors()
        panel.orderOut(nil)
        viewController.panelDidHide()
        if NSApp.isActive {
            NSApp.deactivate()
        }
        onVisibilityChanged?(false)
    }

    private func positionPanel(relativeTo statusButton: NSStatusBarButton) {
        // On recent macOS versions the status item button's window is hosted
        // offscreen (its frame is not the real menu bar position), so anchor
        // horizontally to the click/cursor location instead. The click that
        // opened the panel is on the status icon, so mouse.x is the icon's x.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.minX <= mouse.x && mouse.x <= $0.frame.maxX && $0.frame.minY <= mouse.y && mouse.y <= $0.frame.maxY })
            ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = Self.panelSize

        var anchorX = mouse.x

        // Prefer the status button rect when it reports a plausible on-screen
        // location (older macOS versions), otherwise keep the mouse anchor.
        if let buttonWindow = statusButton.window {
            let rectInWindow = statusButton.convert(statusButton.bounds, to: nil)
            let rectOnScreen = buttonWindow.convertToScreen(rectInWindow)
            if !rectOnScreen.isEmpty,
               frame.minX <= rectOnScreen.midX, rectOnScreen.midX <= frame.maxX,
               frame.minY <= rectOnScreen.midY, rectOnScreen.midY <= frame.maxY {
                anchorX = rectOnScreen.midX
            }
        }

        var x = anchorX - size.width / 2
        x = max(visibleFrame.minX + 8, min(x, visibleFrame.maxX - size.width - 8))
        // visibleFrame.maxY is the bottom edge of the menu bar on this screen.
        var y = visibleFrame.maxY - size.height - 6
        if y < visibleFrame.minY + 8 {
            y = visibleFrame.minY + 8
        }
        panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }

    // MARK: - Outside click dismissal

    private func installMonitors() {
        removeMonitors()
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self else { return event }
            if event.window === self.panel { return event }
            if event.window === self.statusButtonWindow { return event }
            if let statusWindow = self.statusButtonWindow, event.windowNumber == statusWindow.windowNumber {
                return event
            }
            self.lastLocalMonitorHide = Date()
            self.hide()
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            DispatchQueue.main.async {
                self?.hide()
            }
        }
    }

    private func removeMonitors() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
    }

    @objc private func applicationDidResignActive(_ notification: Notification) {
        if isShown {
            hide()
        }
    }
}
