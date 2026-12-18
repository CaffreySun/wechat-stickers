import AppKit
import WeChatStickersCore

enum StatusBarIcon {
    static func make() -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        if let symbol = NSImage(systemSymbolName: "face.smiling", accessibilityDescription: "微信表情")?
            .withSymbolConfiguration(configuration) {
            let image = (symbol.copy() as? NSImage) ?? symbol
            image.isTemplate = true
            return image
        }
        // Fallback: draw a simple template sticker/bubble glyph.
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let bubble = NSBezierPath(roundedRect: rect.insetBy(dx: 1.5, dy: 2), xRadius: 4.5, yRadius: 4.5)
            bubble.lineWidth = 1.4
            NSColor.black.setStroke()
            bubble.stroke()
            let eyeLeft = NSBezierPath(ovalIn: NSRect(x: rect.minX + 5.2, y: rect.midY + 1.2, width: 1.6, height: 1.6))
            let eyeRight = NSBezierPath(ovalIn: NSRect(x: rect.maxX - 6.8, y: rect.midY + 1.2, width: 1.6, height: 1.6))
            NSColor.black.setFill()
            eyeLeft.fill()
            eyeRight.fill()
            let smile = NSBezierPath()
            smile.appendArc(withCenter: NSPoint(x: rect.midX, y: rect.midY + 1), radius: 3.8, startAngle: 200, endAngle: 340)
            smile.lineWidth = 1.3
            NSColor.black.setStroke()
            smile.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }
}

final class StatusBarController: NSObject, NSMenuDelegate {
    private let store: StickerStore
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let panelController: StickerPanelController
    private var contextMenu: NSMenu?

    init(store: StickerStore) {
        self.store = store
        panelController = StickerPanelController(store: store)
        super.init()
        configureStatusItem()
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        button.image = StatusBarIcon.make()
        button.imagePosition = .imageOnly
        button.toolTip = "微信表情（点击查看最近表情）"
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isSecondaryClick = event?.type == .rightMouseUp
            || (event?.modifierFlags.contains(.control) == true)
        if isSecondaryClick {
            showContextMenu()
        } else {
            panelController.toggle(relativeTo: sender)
        }
    }

    private func showContextMenu() {
        if panelController.isShown {
            panelController.hide()
        }
        let menu = NSMenu()
        menu.delegate = self
        let openItem = NSMenuItem(title: "打开表情面板", action: #selector(menuOpen), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)
        let refreshItem = NSMenuItem(title: "刷新表情", action: #selector(menuRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        contextMenu = menu
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
        contextMenu = nil
    }

    @objc private func menuOpen() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let button = self.statusItem.button else { return }
            if self.panelController.isShown {
                self.panelController.hide()
            } else {
                self.panelController.show(relativeTo: button)
            }
        }
    }

    @objc private func menuRefresh() {
        if panelController.isShown {
            panelController.viewController.reload()
        } else {
            menuOpen()
        }
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    /// Opens the panel programmatically (used by --open-panel integration test).
    func showPanelForTesting() {
        guard let button = statusItem.button else { return }
        panelController.show(relativeTo: button)
    }

    func menuDidClose(_ menu: NSMenu) {
        statusItem.menu = nil
        contextMenu = nil
    }
}
