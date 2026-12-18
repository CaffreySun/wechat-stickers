import AppKit
import WeChatStickersCore

/// Renders the panel offscreen to PNG files for layout verification:
///   WeChatStickers --ui-snapshot /tmp/panel
/// Writes `/tmp/panel-light.png` and `/tmp/panel-dark.png`.
enum UISnapshot {
    static func run(arguments: [String]) -> Int32 {
        guard let index = arguments.firstIndex(of: "--ui-snapshot"), index + 1 < arguments.count else {
            print("usage: WeChatStickers --ui-snapshot <output-prefix>")
            return 2
        }
        let prefix = arguments[index + 1]
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        app.appearance = NSAppearance(named: .aqua)

        let store = StickerStore()
        let viewController = StickerPanelViewController(store: store)
        let size = StickerPanelController.panelSize
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        window.appearance = NSAppearance(named: .aqua)
        window.contentViewController = viewController
        window.setFrameOrigin(NSPoint(x: 200, y: 200))
        window.orderFrontRegardless()
        viewController.panelWillShow()

        let deadline = Date().addingTimeInterval(15)
        var lastStats = viewController.debugSnapshotStats()
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            lastStats = viewController.debugSnapshotStats()
            if lastStats.contentVisible && lastStats.loadingTiles == 0 && lastStats.readyTiles >= 4 {
                break
            }
            if !lastStats.contentVisible && !lastStats.statusTitle.isEmpty && !lastStats.statusTitle.contains("读取") {
                // Failure or empty state: allow layout to settle, then capture.
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                break
            }
        }
        print("snapshot stats: visible=\(lastStats.contentVisible) ready=\(lastStats.readyTiles) loading=\(lastStats.loadingTiles) failed=\(lastStats.failedTiles) total=\(lastStats.totalStickers) subtitle=\(lastStats.subtitle) status=\(lastStats.statusTitle)")

        let lightURL = URL(fileURLWithPath: prefix + "-light.png")
        let darkURL = URL(fileURLWithPath: prefix + "-dark.png")
        save(view: viewController.view, to: lightURL)

        window.appearance = NSAppearance(named: .darkAqua)
        app.appearance = NSAppearance(named: .darkAqua)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        save(view: viewController.view, to: darkURL)

        print("saved: \(lightURL.path)")
        print("saved: \(darkURL.path)")
        return 0
    }

    private static func save(view: NSView, to url: URL) {
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            print("failed to create bitmap rep")
            return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            print("failed to encode png")
            return
        }
        do {
            try data.write(to: url)
        } catch {
            print("failed to write \(url.path): \(error)")
        }
    }
}
