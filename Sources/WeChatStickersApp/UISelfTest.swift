import AppKit
import WeChatStickersCore

/// In-process UI self-test exercising the panel with real data plus a
/// synthetic old-sticker fixture:
///   WeChatStickers --ui-selftest
/// Verifies loading, default 3-day recency gating, "show more"/"load older"
/// pagination, hover footer, friendly drag URL + pasteboard payload, lazy
/// rendering on scroll, settings menu, About window and the recent-empty flow.
enum UISelfTest {
    static func run(arguments: [String]) -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()

        var checks = 0
        var failures = 0
        func check(_ condition: Bool, _ name: String, detail: String = "") {
            checks += 1
            if condition {
                print("  [PASS] \(name)\(detail.isEmpty ? "" : " — \(detail)")")
            } else {
                failures += 1
                print("  [FAIL] \(name)\(detail.isEmpty ? "" : " — \(detail)")")
            }
        }

        func pump(_ interval: TimeInterval) {
            RunLoop.main.run(until: Date().addingTimeInterval(interval))
        }

        func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                pump(0.05)
            }
            return condition()
        }

        print("== WeChatStickers UI self-test ==")
        let store = StickerStore()
        let viewController = StickerPanelViewController(store: store)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: StickerPanelController.panelSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.backgroundColor = .windowBackgroundColor
        window.contentViewController = viewController
        window.orderFrontRegardless()
        viewController.panelWillShow()

        let loadedOrEmpty = waitUntil(20) {
            let stats = viewController.debugSnapshotStats()
            return (stats.contentVisible && stats.loadingTiles == 0 && stats.readyTiles >= 4) || stats.isRecentEmptyOverlay
        }
        var loaded = loadedOrEmpty
        if viewController.debugSnapshotStats().isRecentEmptyOverlay {
            // No stickers within the recent window on this machine: use the
            // overlay action to reveal older stickers and continue testing.
            viewController.debugTriggerStatusPrimary()
            loaded = waitUntil(20) {
                let stats = viewController.debugSnapshotStats()
                return stats.contentVisible && stats.loadingTiles == 0 && stats.readyTiles >= 4
            }
        }
        let initialStats = viewController.debugSnapshotStats()
        check(loaded, "panel loaded with rendered tiles", detail: "ready=\(initialStats.readyTiles) loading=\(initialStats.loadingTiles) failed=\(initialStats.failedTiles) total=\(initialStats.totalStickers) recent=\(initialStats.recentCount)")
        guard loaded else {
            print("== Result: \(checks - failures)/\(checks) checks passed ==")
            return 1
        }

        check(initialStats.totalStickers > 0, "sticker library populated", detail: "\(initialStats.totalStickers) stickers")
        check(initialStats.recentCount > 0, "recent window contains stickers", detail: "recent=\(initialStats.recentCount)")
        check(initialStats.displayedLimit <= initialStats.recentCount, "default view loads only recent stickers", detail: "displayed=\(initialStats.displayedLimit) recent=\(initialStats.recentCount)")
        let expectedInitialTiles = min(60, initialStats.displayedLimit)
        check(viewController.debugTileCount == expectedInitialTiles, "initial grid shows \(expectedInitialTiles) tiles", detail: "actual=\(viewController.debugTileCount)")
        check(initialStats.subtitle.contains("近 3 天"), "header subtitle shows 3-day window", detail: initialStats.subtitle)
        if initialStats.recentCount < initialStats.totalStickers {
            check(initialStats.subtitle.contains("共 \(initialStats.totalStickers) 个"), "header subtitle shows total count", detail: initialStats.subtitle)
        }
        check(initialStats.failedTiles == 0, "no failed tiles initially")
        check(viewController.debugFooterText == "拖动表情到其他应用", "default footer hint", detail: viewController.debugFooterText)

        // Hover footer info
        viewController.debugSimulateHover(0, hovered: true)
        let hoverText = viewController.debugFooterText
        check(hoverText.contains("·") && !hoverText.contains("加载失败"), "hover footer shows sticker info", detail: hoverText)
        viewController.debugSimulateHover(0, hovered: false)
        check(viewController.debugFooterText == "拖动表情到其他应用", "footer hint restored after hover ends")

        // Drag payload for first ready tile
        if let dragInfo = viewController.debugDragInfoForFirstReadyTile() {
            let fm = FileManager.default
            check(fm.fileExists(atPath: dragInfo.rendered.fileURL.path), "rendered cache file exists")
            check(fm.fileExists(atPath: dragInfo.dragURL.path), "drag URL file exists")
            check(dragInfo.dragURL != dragInfo.rendered.fileURL, "drag URL uses friendly file name")
            check(dragInfo.dragURL.lastPathComponent.hasPrefix("微信表情_"), "friendly drag file name prefix", detail: dragInfo.dragURL.lastPathComponent)
            check(dragInfo.dragURL.pathExtension == dragInfo.rendered.fileURL.pathExtension, "drag file keeps extension", detail: dragInfo.dragURL.pathExtension)
            let originalData = try? Data(contentsOf: dragInfo.rendered.fileURL)
            let dragData = try? Data(contentsOf: dragInfo.dragURL)
            check(originalData != nil && originalData == dragData, "drag file contents equal rendered cache")

            let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.caffrey.WeChatStickers.uitest.\(UUID().uuidString)"))
            pasteboard.clearContents()
            let item = StickerPasteboard.fileURLItem(for: dragInfo.dragURL)
            check(pasteboard.writeObjects([item]), "drag pasteboard write")
            check(pasteboard.string(forType: .fileURL) == dragInfo.dragURL.absoluteString, "drag pasteboard public.file-url")
            check(pasteboard.types?.contains(StickerPasteboard.filenamesType) == true, "system synthesized NSFilenamesPboardType flavor")
            let paths = pasteboard.propertyList(forType: StickerPasteboard.filenamesType) as? [String]
            check(paths == [dragInfo.dragURL.path], "legacy filenames flavor contains drag path")
            let readURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            check(readURLs == [dragInfo.dragURL], "pasteboard reads back drag file URL")
            pasteboard.releaseGlobally()
        } else {
            check(false, "first visible tile is ready for drag info")
        }

        // Show more within the recent window, then load older stickers.
        var expandedWithinRecent = false
        if initialStats.recentCount > 60 {
            check(!viewController.debugLoadMoreHidden && viewController.debugLoadMoreTitle.contains("显示更多"), "load-more button visible", detail: viewController.debugLoadMoreTitle)
            viewController.debugLoadMore()
            let expectedAfterMore = min(120, initialStats.recentCount)
            check(viewController.debugTileCount == expectedAfterMore, "load more adds recent tiles", detail: "tiles=\(viewController.debugTileCount) expected=\(expectedAfterMore)")
            let moreLoaded = waitUntil(15) {
                let s = viewController.debugSnapshotStats()
                return s.loadingTiles == 0 && s.readyTiles >= 4
            }
            let moreStats = viewController.debugSnapshotStats()
            check(moreLoaded, "visible tiles ready after load more", detail: "ready=\(moreStats.readyTiles) loading=\(moreStats.loadingTiles)")
            check(moreStats.failedTiles == 0, "no failed tiles after load more")
            check(moreStats.displayedLimit <= moreStats.recentCount, "pagination stays within recent window first", detail: "displayed=\(moreStats.displayedLimit) recent=\(moreStats.recentCount)")
            expandedWithinRecent = true
        } else {
            print("  [SKIP] recent-window load-more test (recent count <= 60)")
        }

        // Exhaust the recent window and verify the "load older" mechanism.
        var recentLoops = 0
        while viewController.debugSnapshotStats().displayedLimit < viewController.debugSnapshotStats().recentCount, recentLoops < 6 {
            viewController.debugLoadMore()
            recentLoops += 1
        }
        let beforeOlder = viewController.debugSnapshotStats()
        if beforeOlder.displayedLimit < beforeOlder.totalStickers {
            check(!viewController.debugLoadMoreHidden && viewController.debugLoadMoreTitle.contains("加载更早"), "load-older button visible after recent exhausted", detail: viewController.debugLoadMoreTitle)
            viewController.debugLoadMore()
            let afterOlder = viewController.debugSnapshotStats()
            let expected = min(beforeOlder.totalStickers, beforeOlder.displayedLimit + 60)
            check(afterOlder.displayedLimit == expected, "load older reveals beyond recent window", detail: "displayed=\(afterOlder.displayedLimit) expected=\(expected)")
            check(afterOlder.olderUnlocked, "older browsing unlocked")
            check(afterOlder.subtitle.contains("共 \(afterOlder.totalStickers) 个"), "subtitle switches to total count", detail: afterOlder.subtitle)
            let olderLoaded = waitUntil(15) {
                let s = viewController.debugSnapshotStats()
                return s.loadingTiles == 0 && s.failedTiles == 0
            }
            check(olderLoaded, "newly loaded tiles settle without failures")
        } else {
            print("  [SKIP] load-older test (no older stickers beyond recent window)")
        }
        _ = expandedWithinRecent

        // Scroll to far index -> lazy render of newly visible rows
        let renderedBeforeScroll = viewController.debugRenderedCount
        let targetIndex = min(viewController.debugTileCount - 1, 100)
        if targetIndex > 20 && viewController.debugTileCount > 20 {
            viewController.debugScrollToItem(targetIndex)
            let scrolledLoaded = waitUntil(15) {
                let s = viewController.debugSnapshotStats()
                return s.loadingTiles == 0 && s.readyTiles >= 4
            }
            let scrolledStats = viewController.debugSnapshotStats()
            let targetState = viewController.debugTileState(at: targetIndex)
            check(scrolledLoaded, "tiles rendered after scrolling", detail: "ready=\(scrolledStats.readyTiles) loading=\(scrolledStats.loadingTiles) failed=\(scrolledStats.failedTiles)")
            check(targetState == "ready" || targetState == "loading", "target tile state valid after scroll", detail: targetState)
            check(viewController.debugRenderedCount >= renderedBeforeScroll, "rendered cache grew or stayed", detail: "\(renderedBeforeScroll) -> \(viewController.debugRenderedCount)")
            check(targetState == "ready", "target tile #\(targetIndex) rendered lazily", detail: targetState)
        } else {
            print("  [SKIP] scroll-lazy-render test (not enough tiles)")
        }

        // Tabs: header segmented control, 已保存 (persisted) list and switching.
        check(viewController.debugTabLabels == ["最近", "已保存"], "header shows 最近/已保存 tabs", detail: viewController.debugTabLabels.joined(separator: "/"))
        check(viewController.debugTabIndex == 0, "recent tab selected initially")
        let recentStatsBeforeSwitch = viewController.debugSnapshotStats()
        let switchStart = Date()
        viewController.debugClickTabSegment(1)
        let switchElapsed = Date().timeIntervalSince(switchStart)
        let favAfterSwitch = viewController.debugSnapshotStats()
        print("  [INFO] favorites tab switch took \(String(format: "%.1f", switchElapsed * 1000)) ms, favorites=\(favAfterSwitch.favoritesCount)")
        check(favAfterSwitch.isFavoritesTab, "favorites tab selected")
        let favoritesCount = favAfterSwitch.favoritesCount
        if favoritesCount > 0 {
            check(favAfterSwitch.contentVisible, "favorites tab shows grid content")
            check(favAfterSwitch.totalStickers == favoritesCount, "favorites tab lists every persisted sticker", detail: "total=\(favAfterSwitch.totalStickers) favorites=\(favoritesCount)")
            check(viewController.debugTileCount == favoritesCount, "favorites tab materializes all persisted tiles", detail: "tiles=\(viewController.debugTileCount)")
            check(favAfterSwitch.subtitle.contains("共 \(favoritesCount) 个"), "favorites subtitle shows persisted count", detail: favAfterSwitch.subtitle)
            check(viewController.debugLoadMoreHidden, "favorites tab has no load-more button")
            let favLoaded = waitUntil(25) {
                let s = viewController.debugSnapshotStats()
                return s.loadingTiles == 0 && s.readyTiles >= 4
            }
            let favStats = viewController.debugSnapshotStats()
            check(favLoaded, "favorites visible tiles rendered", detail: "ready=\(favStats.readyTiles) loading=\(favStats.loadingTiles) failed=\(favStats.failedTiles)")
            check(favStats.failedTiles == 0, "no failed tiles in favorites tab")
            viewController.debugSimulateHover(0, hovered: true)
            let favHover = viewController.debugFooterText
            check(favHover.contains("·") && !favHover.contains("加载失败"), "favorites hover footer shows sticker info", detail: favHover)
            viewController.debugSimulateHover(0, hovered: false)
            if let dragInfo = viewController.debugDragInfoForFirstReadyTile() {
                check(dragInfo.dragURL.lastPathComponent.hasPrefix("微信表情_"), "favorites tile provides friendly drag file", detail: dragInfo.dragURL.lastPathComponent)
            } else {
                check(false, "favorites first visible tile is ready for drag info")
            }
        } else {
            check(!favAfterSwitch.contentVisible, "favorites empty overlay hides grid")
            check(favAfterSwitch.statusTitle == "还没有已保存的表情", "favorites empty overlay title", detail: favAfterSwitch.statusTitle)
        }
        viewController.debugSelectTab(favorites: false)
        let recentBackStats = viewController.debugSnapshotStats()
        check(!recentBackStats.isFavoritesTab, "recent tab selected after switching back")
        check(recentBackStats.displayedLimit == recentStatsBeforeSwitch.displayedLimit, "recent pagination preserved across tab switch", detail: "\(recentBackStats.displayedLimit) vs \(recentStatsBeforeSwitch.displayedLimit)")
        check(recentBackStats.olderUnlocked == recentStatsBeforeSwitch.olderUnlocked, "recent older-unlocked state preserved across tab switch")
        let backLoaded = waitUntil(15) {
            let s = viewController.debugSnapshotStats()
            return s.contentVisible && s.loadingTiles == 0 && s.readyTiles >= 4
        }
        check(backLoaded, "recent tiles settle after switching back")
        check(viewController.debugTileCount == recentStatsBeforeSwitch.displayedLimit, "recent tile count restored after switching back", detail: "tiles=\(viewController.debugTileCount)")

        // Settings menu structure + launch-at-login state binding.
        let settingsMenu = viewController.debugMakeSettingsMenu()
        check(settingsMenu.items.count == 2, "settings menu has two items", detail: "count=\(settingsMenu.items.count)")
        if settingsMenu.items.count == 2 {
            check(settingsMenu.items[0].title == "开机启动", "settings menu item 1 is 开机启动", detail: settingsMenu.items[0].title)
            check(settingsMenu.items[0].state == (LaunchAtLogin.isEnabled ? .on : .off), "launch-at-login checkmark matches system state", detail: "enabled=\(LaunchAtLogin.isEnabled)")
            check(settingsMenu.items[0].target != nil && settingsMenu.items[0].action != nil, "launch-at-login item has action")
            check(settingsMenu.items[1].title == "关于", "settings menu item 2 is 关于", detail: settingsMenu.items[1].title)
            check(settingsMenu.items[1].target != nil && settingsMenu.items[1].action != nil, "about item has action")
        }

        // About window.
        AboutWindowController.shared.show()
        pump(0.3)
        let aboutWindow = AboutWindowController.shared.window
        check(aboutWindow?.isVisible == true, "about window visible")
        check(aboutWindow?.title.contains("关于") == true, "about window title", detail: aboutWindow?.title ?? "")
        if let content = aboutWindow?.contentView {
            let labels = content.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
            check(labels.contains(AppIdentity.appName), "about window shows app name", detail: labels.joined(separator: " | "))
            check(labels.contains { $0.contains("版本 \(AppIdentity.version)") }, "about window shows version", detail: "version=\(AppIdentity.version)")
            check(labels.contains { $0.contains("原生 Swift") }, "about window shows native tech note")
        } else {
            check(false, "about window content exists")
        }
        AboutWindowController.shared.close()
        pump(0.15)
        check(AboutWindowController.shared.window?.isVisible != true, "about window closes")

        window.orderOut(nil)
        viewController.panelDidHide()

        // Recent-empty flow with a synthetic 10-day-old sticker fixture.
        testRecentEmptyFlow(check: check, pump: pump, waitUntil: waitUntil)
        // Favorites tab with a synthetic persisted sticker fixture.
        testFavoritesTabFlow(check: check, pump: pump, waitUntil: waitUntil)

        print("\n== Result: \(checks - failures)/\(checks) checks passed ==")
        return failures == 0 ? 0 : 1
    }

    /// Builds a synthetic WeChat account containing a single encrypted PNG
    /// sticker dated 10 days ago, then verifies the panel's default empty-recent
    /// overlay and the "查看更早的表情" action.
    private static func testRecentEmptyFlow(
        check checkRaw: (Bool, String, String) -> Void,
        pump: (TimeInterval) -> Void,
        waitUntil: (TimeInterval, () -> Bool) -> Bool
    ) {
        func check(_ condition: Bool, _ name: String, detail: String = "") {
            checkRaw(condition, name, detail)
        }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("wechat-stickers-uialt-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        do {
            let docs = root.appendingPathComponent("Documents", isDirectory: true)
            let wxid = "wxid_uiold"
            let accountDir = docs.appendingPathComponent("xwechat_files/\(wxid)_1234", isDirectory: true)

            // Create a real PNG payload.
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            )
            guard let bitmap = rep else {
                check(false, "recent-empty fixture bitmap")
                return
            }
            NSGraphicsContext.saveGraphicsState()
            if let ctx = NSGraphicsContext(bitmapImageRep: bitmap) {
                NSGraphicsContext.current = ctx
                NSColor.systemTeal.setFill()
                NSRect(x: 0, y: 0, width: 48, height: 48).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                check(false, "recent-empty fixture png")
                return
            }

            let key = WeChatCrypto.emoticonKey(seed: "123456789", wxid: wxid)
            guard let encrypted = WeChatCrypto.aes128CBCEncrypt(png, key: key) else {
                check(false, "recent-empty fixture encrypt")
                return
            }
            let id = WeChatCrypto.md5Hex(png)
            let stickerURL = accountDir.appendingPathComponent("cache/2025-01/Emoticon/ab/\(id)")
            try fm.createDirectory(at: stickerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encrypted.write(to: stickerURL)
            let oldDate = Date().addingTimeInterval(-10 * 24 * 60 * 60)
            try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: stickerURL.path)

            let configURL = docs.appendingPathComponent("app_data/ilink/kvcomm/config.ini")
            try fm.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encodedUIN = Data("123456789".utf8).base64EncodedString()
            try Data("[default]\nlast_uin=\(encodedUIN)\n".utf8).write(to: configURL)

            let config = StickerStoreConfig(
                xwechatRoot: docs.appendingPathComponent("xwechat_files", isDirectory: true),
                supportDirectory: root.appendingPathComponent("support", isDirectory: true),
                cacheDirectory: root.appendingPathComponent("cache", isDirectory: true),
                allowSlowScan: false
            )
            let vc = StickerPanelViewController(store: StickerStore(config: config))
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: StickerPanelController.panelSize),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.backgroundColor = .windowBackgroundColor
            window.contentViewController = vc
            window.orderFrontRegardless()
            vc.panelWillShow()

            let overlayShown = waitUntil(15) {
                vc.debugSnapshotStats().isRecentEmptyOverlay
            }
            let overlayStats = vc.debugSnapshotStats()
            check(overlayShown, "recent-empty overlay shown for old-only library", detail: overlayStats.statusTitle)
            check(overlayStats.recentCount == 0 && overlayStats.totalStickers == 1, "old sticker excluded from recent window", detail: "recent=\(overlayStats.recentCount) total=\(overlayStats.totalStickers)")
            check(overlayStats.statusTitle.contains("没有新表情"), "recent-empty overlay title", detail: overlayStats.statusTitle)
            check(overlayStats.statusDetail.contains("1 个更早"), "recent-empty overlay detail", detail: overlayStats.statusDetail)
            check(overlayStats.subtitle.contains("近 3 天没有新表情"), "header subtitle reports empty recent window", detail: overlayStats.subtitle)
            check(vc.debugLoadMoreHidden, "footer load-more hidden while recent-empty overlay shown")
            check(vc.debugTileCount == 0, "no tiles materialized before revealing older", detail: "tiles=\(vc.debugTileCount)")

            vc.debugTriggerStatusPrimary()
            let revealed = waitUntil(15) {
                let s = vc.debugSnapshotStats()
                return s.contentVisible && s.readyTiles >= 1
            }
            let revealedStats = vc.debugSnapshotStats()
            check(revealed, "reveal older renders the old sticker", detail: "ready=\(revealedStats.readyTiles) loading=\(revealedStats.loadingTiles) failed=\(revealedStats.failedTiles)")
            check(revealedStats.olderUnlocked, "reveal older unlocks older browsing")
            check(revealedStats.displayedLimit == 1 && vc.debugTileCount == 1, "revealed older tile count", detail: "displayed=\(revealedStats.displayedLimit) tiles=\(vc.debugTileCount)")
            check(revealedStats.subtitle.contains("共 1 个"), "subtitle switches to total after reveal", detail: revealedStats.subtitle)

            // Favorites tab is empty for this cache-only fixture.
            vc.debugSelectTab(favorites: true)
            pump(0.2)
            let favEmptyStats = vc.debugSnapshotStats()
            check(favEmptyStats.isFavoritesTab, "favorites tab can be selected")
            check(!favEmptyStats.contentVisible, "favorites empty overlay hides grid")
            check(favEmptyStats.statusTitle == "还没有已保存的表情", "favorites empty overlay title", detail: favEmptyStats.statusTitle)
            check(favEmptyStats.totalStickers == 0 && vc.debugTileCount == 0, "favorites tab has no tiles when Persist is empty", detail: "tiles=\(vc.debugTileCount)")
            vc.debugSelectTab(favorites: false)
            let backVisible = waitUntil(10) {
                let s = vc.debugSnapshotStats()
                return s.contentVisible && s.loadingTiles == 0 && s.readyTiles >= 1
            }
            let backStats = vc.debugSnapshotStats()
            check(backVisible && !backStats.isFavoritesTab, "recent tab restored after leaving empty favorites")
            check(vc.debugTileCount == 1, "recent tile restored after tab switch", detail: "tiles=\(vc.debugTileCount)")

            window.orderOut(nil)
            vc.panelDidHide()
        } catch {
            check(false, "recent-empty fixture setup", detail: error.localizedDescription)
        }
    }

    /// Builds a synthetic account with one old cache sticker plus one newer
    /// persisted (Persist) sticker, then verifies the 已保存 tab lists only the
    /// persisted sticker while 最近 keeps both.
    private static func testFavoritesTabFlow(
        check checkRaw: (Bool, String, String) -> Void,
        pump: (TimeInterval) -> Void,
        waitUntil: (TimeInterval, () -> Bool) -> Bool
    ) {
        func check(_ condition: Bool, _ name: String, detail: String = "") {
            checkRaw(condition, name, detail)
        }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("wechat-stickers-uifav-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        do {
            let docs = root.appendingPathComponent("Documents", isDirectory: true)
            let wxid = "wxid_uifav"
            let accountDir = docs.appendingPathComponent("xwechat_files/\(wxid)_1234", isDirectory: true)
            let key = WeChatCrypto.emoticonKey(seed: "123456789", wxid: wxid)

            func makePNG(color: NSColor) -> Data? {
                let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 40,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                )
                guard let bitmap = rep else { return nil }
                NSGraphicsContext.saveGraphicsState()
                if let ctx = NSGraphicsContext(bitmapImageRep: bitmap) {
                    NSGraphicsContext.current = ctx
                    color.setFill()
                    NSRect(x: 0, y: 0, width: 40, height: 40).fill()
                }
                NSGraphicsContext.restoreGraphicsState()
                return bitmap.representation(using: .png, properties: [:]) 
            }

            guard let cachePNG = makePNG(color: .systemOrange), let persistPNG = makePNG(color: .systemBlue) else {
                check(false, "favorites fixture png")
                return
            }
            guard let cacheEncrypted = WeChatCrypto.aes128CBCEncrypt(cachePNG, key: key),
                  let persistEncrypted = WeChatCrypto.aes128CBCEncrypt(persistPNG, key: key) else {
                check(false, "favorites fixture encrypt")
                return
            }

            let cacheID = WeChatCrypto.md5Hex(cachePNG)
            let persistID = WeChatCrypto.md5Hex(persistPNG)
            let cacheURL = accountDir.appendingPathComponent("cache/2025-01/Emoticon/ab/\(cacheID)")
            let persistURL = accountDir.appendingPathComponent("business/emoticon/Persist/cd/\(persistID)")
            try fm.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: persistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try cacheEncrypted.write(to: cacheURL)
            try persistEncrypted.write(to: persistURL)
            // Old cache sticker (10 days ago) and a persisted sticker modified now.
            let oldDate = Date().addingTimeInterval(-10 * 24 * 60 * 60)
            try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: cacheURL.path)

            let configURL = docs.appendingPathComponent("app_data/ilink/kvcomm/config.ini")
            try fm.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encodedUIN = Data("123456789".utf8).base64EncodedString()
            try Data("[default]\nlast_uin=\(encodedUIN)\n".utf8).write(to: configURL)

            let config = StickerStoreConfig(
                xwechatRoot: docs.appendingPathComponent("xwechat_files", isDirectory: true),
                supportDirectory: root.appendingPathComponent("support", isDirectory: true),
                cacheDirectory: root.appendingPathComponent("cache", isDirectory: true),
                allowSlowScan: false
            )
            let vc = StickerPanelViewController(store: StickerStore(config: config))
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: StickerPanelController.panelSize),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.backgroundColor = .windowBackgroundColor
            window.contentViewController = vc
            window.orderFrontRegardless()
            vc.panelWillShow()

            let loaded = waitUntil(15) {
                let s = vc.debugSnapshotStats()
                return s.contentVisible && s.loadingTiles == 0 && s.readyTiles >= 1
            }
            let recentStats = vc.debugSnapshotStats()
            check(loaded, "favorites fixture loaded", detail: "ready=\(recentStats.readyTiles) total=\(recentStats.totalStickers) recent=\(recentStats.recentCount)")
            check(recentStats.totalStickers == 2 && recentStats.recentCount == 1, "recent tab merges cache and persisted stickers", detail: "total=\(recentStats.totalStickers) recent=\(recentStats.recentCount)")
            check(recentStats.favoritesCount == 1, "favorites count reflects persisted stickers only", detail: "favorites=\(recentStats.favoritesCount)")

            vc.debugSelectTab(favorites: true)
            let favLoaded = waitUntil(15) {
                let s = vc.debugSnapshotStats()
                return s.contentVisible && s.loadingTiles == 0 && s.readyTiles >= 1
            }
            let favStats = vc.debugSnapshotStats()
            check(favLoaded, "favorites tab renders persisted sticker", detail: "ready=\(favStats.readyTiles) loading=\(favStats.loadingTiles) failed=\(favStats.failedTiles)")
            check(favStats.totalStickers == 1 && vc.debugTileCount == 1, "favorites tab shows only the persisted sticker", detail: "total=\(favStats.totalStickers) tiles=\(vc.debugTileCount)")
            check(favStats.subtitle == "共 1 个 · 最近使用在前", "favorites subtitle format", detail: favStats.subtitle)
            check(vc.debugLoadMoreHidden, "favorites tab hides load-more when all tiles shown")
            if let dragInfo = vc.debugDragInfoForFirstReadyTile() {
                check(dragInfo.sticker.id == persistID, "favorites tile shows persisted sticker id", detail: dragInfo.sticker.shortID)
                check(dragInfo.dragURL.lastPathComponent.hasPrefix("微信表情_"), "favorites drag file has friendly name", detail: dragInfo.dragURL.lastPathComponent)
            } else {
                check(false, "favorites tile ready for drag info")
            }

            vc.debugSelectTab(favorites: false)
            let backLoaded = waitUntil(15) {
                let s = vc.debugSnapshotStats()
                return s.contentVisible && s.loadingTiles == 0 && s.readyTiles >= 1
            }
            let backStats = vc.debugSnapshotStats()
            check(backLoaded && !backStats.isFavoritesTab && backStats.totalStickers == 2, "recent tab restored after favorites", detail: "total=\(backStats.totalStickers)")

            window.orderOut(nil)
            vc.panelDidHide()
        } catch {
            check(false, "favorites fixture setup", detail: error.localizedDescription)
        }
    }
}
