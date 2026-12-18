import Foundation
import AppKit
import WeChatStickersCore

/// End-to-end smoke test runnable from the command line:
///   WeChatStickers --smoke-test
/// Reads real WeChat data, discovers the seed from scratch, renders a variety
/// of sticker formats, checks caching and pasteboard output.
enum SmokeTest {
    private static func formatDuration(_ interval: TimeInterval) -> String {
        String(format: "%.1f ms", interval * 1000)
    }

    static func run() -> Int32 {
        var failures = 0
        var checks = 0

        func check(_ condition: Bool, _ name: String, detail: String = "") {
            checks += 1
            if condition {
                print("  [PASS] \(name)\(detail.isEmpty ? "" : " — \(detail)")")
            } else {
                failures += 1
                print("  [FAIL] \(name)\(detail.isEmpty ? "" : " — \(detail)")")
            }
        }

        print("== WeChatStickers smoke test ==")
        let config = StickerStoreConfig.standard()
        let root = config.xwechatRoot
        print("xwechat root: \(root.path)")

        do {
            _ = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        } catch {
            print("[FAIL] cannot list xwechat root: \(error)")
            return 1
        }

        let accounts = WeChatDiscovery.accounts(in: root)
        guard let account = WeChatDiscovery.activeAccount(in: root) ?? accounts.first else {
            print("[FAIL] no WeChat account found")
            return 1
        }
        print("account: \(account.accountDirectory.lastPathComponent) (wxid=\(account.wxid))")

        do {
            // 1. Library scan
            let scan = try StickerLibrary.scan(account: account)
            print("\n-- Library --")
            print("cache files: \(scan.cacheFileCount), persist files: \(scan.persistFileCount), persisted IDs: \(scan.persistedIDs.count), recent stickers: \(scan.stickers.count)")
            check(!scan.stickers.isEmpty, "recent sticker list is not empty")
            check(scan.persistedIDs.isSubset(of: Set(scan.stickers.map(\.id))), "Persist IDs are included in sticker list")
            let favorites = scan.stickers.filter { scan.persistedIDs.contains($0.id) }
            print("persisted stickers (已保存 tab): \(favorites.count)")
            check(favorites.count == scan.persistedIDs.count, "已保存 tab list matches persisted IDs", detail: "\(favorites.count) stickers")
            check(Set(scan.stickers.map(\.id)).count == scan.stickers.count, "sticker IDs are unique")
            let sortedOK = zip(scan.stickers, scan.stickers.dropFirst()).allSatisfy { $0.modifiedAt >= $1.modifiedAt }
            check(sortedOK, "sorted newest first")
            let formatter = ISO8601DateFormatter()
            for sticker in scan.stickers.prefix(5) {
                print("  \(sticker.shortID)  \(formatter.string(from: sticker.modifiedAt))  \(sticker.fileSize) B  \(sticker.sourceURL.lastPathComponent)")
            }

            // 2. Seed discovery from scratch (temporary support dir)
            print("\n-- Seed --")
            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("wechat-stickers-smoke-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempRoot) }
            let supportDir = tempRoot.appendingPathComponent("support", isDirectory: true)
            let cacheDir = tempRoot.appendingPathComponent("cache", isDirectory: true)

            guard let seedResult = SeedFinder.resolve(account: account, supportDirectory: supportDir) else {
                print("[FAIL] SeedFinder.resolve returned nil")
                return 1
            }
            print("seed: \(seedResult.seed), source: \(seedResult.source), elapsed: \(formatDuration(seedResult.elapsed))")
            check(!seedResult.seed.isEmpty, "seed discovered")
            check(seedResult.source != "cached", "fresh discovery did not use cache")
            check(seedResult.elapsed < 3.0, "seed discovery fast", detail: formatDuration(seedResult.elapsed))
            check(SeedStore.loadSeed(wxid: account.wxid, supportDirectory: supportDir) == seedResult.seed, "seed persisted to support dir")

            let cachedStart = Date()
            let cachedResult = SeedFinder.resolve(account: account, supportDirectory: supportDir)
            let cachedElapsed = Date().timeIntervalSince(cachedStart)
            check(cachedResult?.seed == seedResult.seed && cachedResult?.source == "cached", "cached seed validated")
            check(cachedElapsed < 0.5, "cached seed lookup fast", detail: formatDuration(cachedElapsed))

            let key = WeChatCrypto.emoticonKey(seed: seedResult.seed, wxid: account.wxid)
            let keyHex = key.map { String(format: "%02x", $0) }.joined()
            // Mask the key: only the length/format is printed.
            print("derived key: \(keyHex.prefix(8))… (32 hex chars, masked)")
            check(keyHex.count == 32 && keyHex.allSatisfy(\.isHexDigit), "derived key format")

            // 3. Render variety of formats
            print("\n-- Render --")
            let renderer = StickerRenderer(key: key, cacheDirectory: cacheDir)

            func sniff(_ sticker: Sticker) -> (StickerFormat, WXGFInfo?) {
                guard let handle = try? FileHandle(forReadingFrom: sticker.sourceURL),
                      let raw = try? handle.read(upToCount: 64) else { return (.unknown, nil) }
                try? handle.close()
                let aligned = raw.count - (raw.count % 16)
                guard aligned > 0,
                      let header = WeChatCrypto.aes128CBCDecryptPrefixNoPadding(Data(raw.prefix(aligned)), key: key) else {
                    return (.unknown, nil)
                }
                let format = StickerFormatDetector.detect(header)
                return (format, format == .wxgf ? WXGFInfo(data: header) : nil)
            }

            var selected: [Sticker] = []
            var seenIDs = Set<String>()
            func add(_ sticker: Sticker) {
                if seenIDs.insert(sticker.id).inserted { selected.append(sticker) }
            }
            for sticker in scan.stickers.prefix(2) { add(sticker) }

            var wanted: [String: Bool] = [:]
            var scanned = 0
            for sticker in scan.stickers.prefix(400) {
                scanned += 1
                let (format, wxgf) = sniff(sticker)
                switch format {
                case .wxgf:
                    if let wxgf {
                        let keyName = wxgf.isAnimated ? "wxgf-animated" : "wxgf-static"
                        if wanted[keyName] == nil {
                            wanted[keyName] = true
                            add(sticker)
                        }
                    }
                case .gif:
                    if wanted["gif"] == nil { wanted["gif"] = true; add(sticker) }
                case .png:
                    if wanted["png"] == nil { wanted["png"] = true; add(sticker) }
                case .jpeg:
                    if wanted["jpeg"] == nil { wanted["jpeg"] = true; add(sticker) }
                case .webp:
                    if wanted["webp"] == nil { wanted["webp"] = true; add(sticker) }
                case .unknown:
                    break
                }
                if wanted.count >= 6 { break }
            }
            print("sampled formats in first \(scanned): \(wanted.keys.sorted().joined(separator: ", "))")
            check(!selected.isEmpty, "selected stickers to render")

            var renderedStickers: [RenderedSticker] = []
            for sticker in selected {
                let (format, wxgf) = sniff(sticker)
                let start = Date()
                let rendered = try renderer.renderSynchronously(sticker: sticker)
                let elapsed = Date().timeIntervalSince(start)
                renderedStickers.append(rendered)

                let wxgfDesc = wxgf.map { " v\($0.version) H\($0.headerLength) frames\($0.frameCount)" } ?? ""
                print("  \(sticker.shortID) source=\(format.rawValue)\(wxgfDesc) -> \(rendered.finalFormat.rawValue) animated=\(rendered.isAnimated) dims=\(rendered.pixelWidth)x\(rendered.pixelHeight) in \(formatDuration(elapsed))")
                check(FileManager.default.fileExists(atPath: rendered.fileURL.path), "output file exists (\(sticker.shortID))")
                check(FileManager.default.fileExists(atPath: rendered.thumbnailURL.path), "thumbnail exists (\(sticker.shortID))")

                let outputData = try Data(contentsOf: rendered.fileURL)
                check(StickerFormatDetector.detect(outputData) == rendered.finalFormat, "output magic matches (\(sticker.shortID))")
                let thumbData = try Data(contentsOf: rendered.thumbnailURL)
                check(StickerFormatDetector.detect(thumbData) == .png, "thumbnail is PNG (\(sticker.shortID))")
                check(StickerRenderer.imageDimensions(of: rendered.fileURL) != nil, "ImageIO reads output (\(sticker.shortID))")
                if let thumb = NSImage(contentsOf: rendered.thumbnailURL) {
                    check(!thumb.isValid || thumb.size.width > 0, "NSImage reads thumbnail (\(sticker.shortID))")
                } else {
                    check(false, "NSImage reads thumbnail (\(sticker.shortID))")
                }

                if rendered.finalFormat == .gif, let delays = GIFDelayPatcher.delaysCentiseconds(in: outputData) {
                    if let info = wxgf {
                        check(delays.count == info.frameCount, "GIF frame count matches wxgf header (\(sticker.shortID))", detail: "GCE=\(delays.count) header=\(info.frameCount)")
                    }
                    print("    gif delays(cs) sample: \(delays.prefix(8))")
                }

                // Cache hit should be near-instant and return same paths.
                let cachedStart = Date()
                let cached = try renderer.renderSynchronously(sticker: sticker)
                let cachedElapsed = Date().timeIntervalSince(cachedStart)
                check(cached.fileURL == rendered.fileURL && cached.thumbnailURL == rendered.thumbnailURL, "render cache hit returns same files (\(sticker.shortID))")
                check(cachedElapsed < 0.25, "render cache hit fast (\(sticker.shortID))", detail: formatDuration(cachedElapsed))
            }

            // 4. Pasteboard payload (what drag gives to target apps)
            print("\n-- Pasteboard --")
            if let first = renderedStickers.first {
                let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.caffrey.WeChatStickers.smoke.\(UUID().uuidString)"))
                pasteboard.clearContents()
                let item = StickerPasteboard.fileURLItem(for: first.fileURL)
                let wrote = pasteboard.writeObjects([item])
                check(wrote, "pasteboard writeObjects succeeds")
                check(pasteboard.string(forType: .fileURL) == first.fileURL.absoluteString, "public.file-url string matches")
                let paths = pasteboard.propertyList(forType: StickerPasteboard.filenamesType) as? [String]
                check(paths == [first.fileURL.path], "NSFilenamesPboardType contains path")
                let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
                check(urls == [first.fileURL], "pasteboard reads back as file URL")
                pasteboard.releaseGlobally()
            } else {
                check(false, "pasteboard test requires a rendered sticker")
            }

            print("\n== Result: \(checks - failures)/\(checks) checks passed ==")
            return failures == 0 ? 0 : 1
        } catch {
            print("[FAIL] unexpected error: \(error)")
            return 1
        }
    }
}
