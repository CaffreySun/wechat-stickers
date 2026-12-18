import XCTest
import AppKit
import ImageIO
import UniformTypeIdentifiers
@testable import WeChatStickersCore

final class RendererAndPasteboardTests: XCTestCase {
    private let key = WeChatCrypto.emoticonKey(seed: "123456789", wxid: "wxid_testacct")

    private func makeSticker(plaintext: Data, id: String? = nil, named: String? = nil, modifiedAt: Date = Date()) throws -> (sticker: Sticker, root: URL) {
        let root = TestSupport.tempDirectory("wc-render")
        let stickerID = id ?? WeChatCrypto.md5Hex(plaintext)
        let filename = named ?? stickerID
        let encrypted = try TestSupport.encrypt(plaintext, key: key)
        let url = root.appendingPathComponent("cache/2026-12/Emoticon/ab/\(filename)")
        try TestSupport.write(encrypted, to: url)
        let sticker = Sticker(
            id: stickerID,
            sourceURL: url,
            source: .cache,
            modifiedAt: modifiedAt,
            fileSize: encrypted.count
        )
        return (sticker, root)
    }

    func testRenderPNGAndJPEGAndGIF() throws {
        let cacheDir = TestSupport.tempDirectory("wc-render-cache")
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let renderer = StickerRenderer(key: key, cacheDirectory: cacheDir, ffmpegPath: FFmpegLocator.find())

        let cases: [(UTType, StickerFormat, Bool, Int, Int)] = [
            (.png, .png, false, 24, 18),
            (.jpeg, .jpeg, false, 20, 16),
            (.gif, .gif, true, 14, 12)
        ]
        for (type, expectedFormat, expectedAnimated, width, height) in cases {
            let plaintext = try TestSupport.makeImageData(type: type, width: width, height: height)
            let (sticker, root) = try makeSticker(plaintext: plaintext)
            defer { try? FileManager.default.removeItem(at: root) }

            let start = Date()
            let rendered = try renderer.renderSynchronously(sticker: sticker)
            let elapsed = Date().timeIntervalSince(start)
            XCTAssertLessThan(elapsed, 3.0)
            XCTAssertEqual(rendered.sourceFormat, expectedFormat)
            XCTAssertEqual(rendered.finalFormat, expectedFormat)
            XCTAssertEqual(rendered.isAnimated, expectedAnimated)
            XCTAssertEqual(rendered.pixelWidth, width)
            XCTAssertEqual(rendered.pixelHeight, height)
            XCTAssertTrue(FileManager.default.fileExists(atPath: rendered.fileURL.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: rendered.thumbnailURL.path))
            XCTAssertEqual(rendered.fileURL.pathExtension, expectedFormat.fileExtension)

            let output = try Data(contentsOf: rendered.fileURL)
            XCTAssertEqual(StickerFormatDetector.detect(output), expectedFormat)
            let thumb = try Data(contentsOf: rendered.thumbnailURL)
            XCTAssertEqual(StickerFormatDetector.detect(thumb), .png)
            XCTAssertNotNil(NSImage(contentsOf: rendered.thumbnailURL))
            XCTAssertNotNil(renderer.cachedRenderedSticker(for: sticker))

            let cacheStart = Date()
            let again = try renderer.renderSynchronously(sticker: sticker)
            let cacheElapsed = Date().timeIntervalSince(cacheStart)
            XCTAssertEqual(again.fileURL, rendered.fileURL)
            XCTAssertEqual(again.thumbnailURL, rendered.thumbnailURL)
            XCTAssertLessThan(cacheElapsed, 0.2)
        }
    }

    func testRenderCacheKeyedBySourceVariant() throws {
        let root = TestSupport.tempDirectory("wc-render-variants")
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheDir = TestSupport.tempDirectory("wc-render-variants-cache")
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let renderer = StickerRenderer(key: key, cacheDirectory: cacheDir, ffmpegPath: FFmpegLocator.find())
        let sharedID = TestSupport.hexID(0xAB)

        func makeSticker(_ plaintext: Data, modifiedAt: Date, folder: String) throws -> Sticker {
            let encrypted = try TestSupport.encrypt(plaintext, key: key)
            let url = root.appendingPathComponent("\(folder)/\(sharedID)")
            try TestSupport.write(encrypted, to: url)
            return Sticker(id: sharedID, sourceURL: url, source: .cache, modifiedAt: modifiedAt, fileSize: encrypted.count)
        }

        let oldPlaintext = try TestSupport.makeImageData(type: .png, width: 12, height: 10)
        let oldSticker = try makeSticker(oldPlaintext, modifiedAt: Date(timeIntervalSince1970: 1_000), folder: "2026-11")
        let oldRendered = try renderer.renderSynchronously(sticker: oldSticker)
        XCTAssertEqual(oldRendered.pixelWidth, 12)
        XCTAssertEqual(oldRendered.pixelHeight, 10)

        // Same logical ID, newer source variant with different dimensions.
        let newPlaintext = try TestSupport.makeImageData(type: .png, width: 20, height: 18)
        let newSticker = try makeSticker(newPlaintext, modifiedAt: Date(timeIntervalSince1970: 2_000), folder: "2026-12")
        let newRendered = try renderer.renderSynchronously(sticker: newSticker)
        XCTAssertNotEqual(newRendered.fileURL, oldRendered.fileURL)
        XCTAssertEqual(newRendered.pixelWidth, 20)
        XCTAssertEqual(newRendered.pixelHeight, 18)
        let dims = try XCTUnwrap(StickerRenderer.imageDimensions(of: newRendered.fileURL))
        XCTAssertEqual(dims.0, 20)
        XCTAssertEqual(dims.1, 18)

        // Both variants keep their own cache entries.
        XCTAssertEqual(renderer.cachedRenderedSticker(for: oldSticker)?.fileURL, oldRendered.fileURL)
        XCTAssertEqual(renderer.cachedRenderedSticker(for: newSticker)?.fileURL, newRendered.fileURL)
    }

    func testRenderWrongKeyFails() throws {
        let plaintext = try TestSupport.makeImageData(type: .png)
        let (sticker, root) = try makeSticker(plaintext: plaintext)
        defer { try? FileManager.default.removeItem(at: root) }

        let cacheDir = TestSupport.tempDirectory("wc-render-wrongkey")
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let wrongKey = WeChatCrypto.emoticonKey(seed: "987654321", wxid: "wxid_testacct")
        let renderer = StickerRenderer(key: wrongKey, cacheDirectory: cacheDir, ffmpegPath: FFmpegLocator.find())
        XCTAssertThrowsError(try renderer.renderSynchronously(sticker: sticker))
    }

    func testRenderMissingSourceFails() throws {
        let cacheDir = TestSupport.tempDirectory("wc-render-missing")
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let renderer = StickerRenderer(key: key, cacheDirectory: cacheDir, ffmpegPath: FFmpegLocator.find())
        let sticker = Sticker(
            id: TestSupport.hexID(0xAA),
            sourceURL: URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)"),
            source: .cache,
            modifiedAt: Date(),
            fileSize: 100
        )
        XCTAssertThrowsError(try renderer.renderSynchronously(sticker: sticker))
    }

    func testAsyncRenderCoalescesAndCallsBackOnMain() throws {
        let plaintext = try TestSupport.makeImageData(type: .png, width: 32, height: 32)
        let (sticker, root) = try makeSticker(plaintext: plaintext)
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheDir = TestSupport.tempDirectory("wc-render-async")
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let renderer = StickerRenderer(key: key, cacheDirectory: cacheDir, ffmpegPath: FFmpegLocator.find())

        let expectation = expectation(description: "both callbacks")
        expectation.expectedFulfillmentCount = 2
        var mainThreadFlags: [Bool] = []
        var results: [Result<RenderedSticker, Error>] = []
        let lock = NSLock()

        let completion: (Result<RenderedSticker, Error>) -> Void = { result in
            lock.lock()
            mainThreadFlags.append(Thread.isMainThread)
            results.append(result)
            lock.unlock()
            expectation.fulfill()
        }
        renderer.render(sticker: sticker, completion: completion)
        renderer.render(sticker: sticker, completion: completion)
        wait(for: [expectation], timeout: 5.0)

        XCTAssertEqual(mainThreadFlags, [true, true])
        XCTAssertEqual(results.count, 2)
        for result in results {
            guard case .success(let rendered) = result else {
                return XCTFail("render failed: \(result)")
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: rendered.fileURL.path))
        }
    }

    func testDragFileURLProvidesFriendlyHardlink() throws {
        let plaintext = try TestSupport.makeImageData(type: .png, width: 16, height: 16)
        let modifiedAt = Date(timeIntervalSince1970: 1_797_500_000)
        let (sticker, root) = try makeSticker(plaintext: plaintext, modifiedAt: modifiedAt)
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheDir = TestSupport.tempDirectory("wc-render-drag")
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let renderer = StickerRenderer(key: key, cacheDirectory: cacheDir, ffmpegPath: FFmpegLocator.find())

        let rendered = try renderer.renderSynchronously(sticker: sticker)
        let dragURL = renderer.dragFileURL(for: rendered, sticker: sticker)
        let fm = FileManager.default
        XCTAssertNotEqual(dragURL.standardizedFileURL, rendered.fileURL.standardizedFileURL)
        XCTAssertTrue(dragURL.lastPathComponent.hasPrefix("微信表情_"), dragURL.lastPathComponent)
        XCTAssertTrue(dragURL.lastPathComponent.hasSuffix("_\(sticker.shortID).png"), dragURL.lastPathComponent)
        XCTAssertTrue(fm.fileExists(atPath: dragURL.path))
        XCTAssertEqual(try Data(contentsOf: dragURL), try Data(contentsOf: rendered.fileURL))
        // Reuses the same friendly link on repeated drags.
        XCTAssertEqual(renderer.dragFileURL(for: rendered, sticker: sticker).standardizedFileURL, dragURL.standardizedFileURL)
        // Same volume hard link -> same inode.
        let inodeA = (try fm.attributesOfItem(atPath: rendered.fileURL.path)[.systemFileNumber] as? NSNumber)?.intValue
        let inodeB = (try fm.attributesOfItem(atPath: dragURL.path)[.systemFileNumber] as? NSNumber)?.intValue
        XCTAssertNotNil(inodeA)
        XCTAssertEqual(inodeA, inodeB)
    }

    // MARK: - Synthetic wxgf via ffmpeg

    private func runFFmpeg(args: [String]) throws -> Int32 {
        let ffmpeg = try XCTUnwrap(FFmpegLocator.find())
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// Generates a tiny HEVC Annex-B stream with ffmpeg and wraps it in a
    /// valid wxgf container. Animated containers use 3 frames (first frame
    /// carries the whole stream; remaining color payloads are empty).
    private func makeSyntheticWXGF(animated: Bool) throws -> Data? {
        guard FFmpegLocator.find() != nil else { return nil }
        let dir = TestSupport.tempDirectory("wc-hevc")
        defer { try? FileManager.default.removeItem(at: dir) }
        let outURL = dir.appendingPathComponent("out.h265")
        var args = [
            "-y", "-nostdin", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", animated ? "testsrc=size=16x16:rate=5" : "color=c=red:s=16x16",
            "-frames:v", animated ? "3" : "1",
            "-c:v", "libx265", "-pix_fmt", "yuv420p",
            "-x265-params", "log-level=error:keyint=1:min-keyint=1:bframes=0",
            "-f", "hevc", outURL.path
        ]
        let status = try runFFmpeg(args: args)
        guard status == 0, let stream = try? Data(contentsOf: outURL), !stream.isEmpty else {
            return nil
        }
        let frameCount = animated ? 3 : 1
        let header = TestSupport.makeWXGFHeader(
            width: 16, height: 16, frameCount: frameCount,
            version: 0, durationRaw: 100, fixedDuration: true
        )
        var container = header
        container.append(TestSupport.v0FrameRecord(colorPayload: stream, fixedDuration: true))
        if animated {
            container.append(TestSupport.v0FrameRecord(colorPayload: Data(), fixedDuration: true))
            container.append(TestSupport.v0FrameRecord(colorPayload: Data(), fixedDuration: true))
        }
        return container
    }

    func testSyntheticWXGFConversionStaticAndAnimated() throws {
        try XCTSkipIf(FFmpegLocator.find() == nil, "ffmpeg not available")

        let converter = WXGFFConverter(ffmpegPath: FFmpegLocator.find(), timeout: 20)
        let dir = TestSupport.tempDirectory("wc-wxgf-out")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Static -> PNG
        guard let staticData = try makeSyntheticWXGF(animated: false),
              let staticInfo = WXGFInfo(data: staticData) else {
            throw XCTSkip("could not generate synthetic HEVC stream")
        }
        XCTAssertEqual(staticInfo.frameCount, 1)
        XCTAssertFalse(staticInfo.isAnimated)
        XCTAssertEqual(staticInfo.width, 16)
        XCTAssertEqual(staticInfo.height, 16)
        let pngResult = try converter.convert(wxgfData: staticData, info: staticInfo, outputURL: dir.appendingPathComponent("static"))
        XCTAssertEqual(pngResult.format, .png)
        XCTAssertFalse(pngResult.isAnimated)
        XCTAssertEqual(pngResult.outputURL.pathExtension, "png")
        let pngData = try Data(contentsOf: pngResult.outputURL)
        XCTAssertEqual(StickerFormatDetector.detect(pngData), .png)
        let pngDims = try XCTUnwrap(StickerRenderer.imageDimensions(of: pngResult.outputURL))
        XCTAssertEqual(pngDims.0, 16)
        XCTAssertEqual(pngDims.1, 16)

        // Animated -> GIF with rewritten delays (3 frames, 100ms -> 10cs)
        guard let animatedData = try makeSyntheticWXGF(animated: true),
              let animatedInfo = WXGFInfo(data: animatedData) else {
            throw XCTSkip("could not generate synthetic animated HEVC stream")
        }
        XCTAssertEqual(animatedInfo.frameCount, 3)
        XCTAssertTrue(animatedInfo.isAnimated)
        let gifResult = try converter.convert(wxgfData: animatedData, info: animatedInfo, outputURL: dir.appendingPathComponent("animated"))
        XCTAssertEqual(gifResult.format, .gif)
        XCTAssertTrue(gifResult.isAnimated)
        XCTAssertEqual(gifResult.outputURL.pathExtension, "gif")
        let gifData = try Data(contentsOf: gifResult.outputURL)
        XCTAssertEqual(StickerFormatDetector.detect(gifData), .gif)
        let dims = try XCTUnwrap(StickerRenderer.imageDimensions(of: gifResult.outputURL))
        XCTAssertEqual(dims.0, 16)
        XCTAssertEqual(dims.1, 16)
        let delays = try XCTUnwrap(GIFDelayPatcher.delaysCentiseconds(in: gifData))
        XCTAssertEqual(delays.count, 3)
        XCTAssertTrue(delays.allSatisfy { $0 == 10 }, "delays: \(delays)")
    }

    func testConverterRejectsInvalidWXGF() {
        let converter = WXGFFConverter(ffmpegPath: FFmpegLocator.find(), timeout: 5)
        let info = WXGFInfo(data: TestSupport.makeWXGFHeader(width: 10, height: 10, frameCount: 1))!
        let garbage = Data("wxgf".utf8) + Data(repeating: 0, count: 64)
        XCTAssertThrowsError(try converter.convert(wxgfData: garbage, info: info, outputURL: URL(fileURLWithPath: "/tmp/out"))) { error in
            guard case FFmpegError.invalidInput = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    func testConverterReportsMissingFFmpeg() throws {
        let converter = WXGFFConverter(ffmpegPath: nil, timeout: 5)
        let header = TestSupport.makeWXGFHeader(width: 16, height: 16, frameCount: 1, version: 0, durationRaw: 100)
        let data = header + TestSupport.v0FrameRecord(colorPayload: Data([0x00, 0x00, 0x00, 0x01, 0x40, 0x01]))
        let info = try XCTUnwrap(WXGFInfo(data: data))
        XCTAssertThrowsError(try converter.convert(wxgfData: data, info: info, outputURL: URL(fileURLWithPath: "/tmp/out"))) { error in
            guard case FFmpegError.notFound = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    func testConverterRejectsEmptyInput() {
        let converter = WXGFFConverter(ffmpegPath: "/usr/bin/false", timeout: 5)
        let header = TestSupport.makeWXGFHeader(width: 16, height: 16, frameCount: 1)
        let info = WXGFInfo(data: header)!
        XCTAssertThrowsError(try converter.convert(wxgfData: Data(), info: info, outputURL: URL(fileURLWithPath: "/tmp/out"))) { error in
            guard case FFmpegError.emptyInput = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    // MARK: - Pasteboard

    func testFilePasteboardItemContents() {
        let url = URL(fileURLWithPath: "/tmp/WeChatStickers/abc123.gif")
        let item = StickerPasteboard.fileURLItem(for: url)
        XCTAssertEqual(item.string(forType: .fileURL), url.absoluteString)
        XCTAssertEqual(item.types, [.fileURL])

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.caffrey.WeChatStickers.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([item]))
        XCTAssertEqual(pasteboard.string(forType: .fileURL), url.absoluteString)
        // The system synthesizes Finder-compatible flavors from public.file-url.
        XCTAssertTrue(pasteboard.types?.contains(StickerPasteboard.filenamesType) == true)
        XCTAssertEqual(pasteboard.propertyList(forType: StickerPasteboard.filenamesType) as? [String], [url.path])
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        XCTAssertEqual(urls, [url])
    }

    func testWriteFileURLToPasteboard() {
        let url = URL(fileURLWithPath: "/tmp/WeChatStickers/xyz.png")
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.caffrey.WeChatStickers.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(StickerPasteboard.write(fileURL: url, to: pasteboard))
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        XCTAssertEqual(urls, [url])
    }
}
