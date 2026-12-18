import XCTest
@testable import WeChatStickersCore

/// Optional deeper checks against real decrypted WeChat samples left in
/// /tmp/dec_cache by earlier investigation. Skipped unless
/// WECHAT_STICKERS_EXTENDED_TESTS=1 is set and the fixtures exist.
final class ExtendedRealDataTests: XCTestCase {
    private func requireExtendedFixtures() throws -> URL {
        guard ProcessInfo.processInfo.environment["WECHAT_STICKERS_EXTENDED_TESTS"] == "1" else {
            throw XCTSkip("extended tests disabled (set WECHAT_STICKERS_EXTENDED_TESTS=1)")
        }
        let dir = URL(fileURLWithPath: "/tmp/dec_cache", isDirectory: true)
        guard FileManager.default.fileExists(atPath: dir.path) else {
            throw XCTSkip("/tmp/dec_cache not present")
        }
        return dir
    }

    private func fixtureURL(in dir: URL, prefix: String) throws -> URL {
        let fm = FileManager.default
        let files = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        guard let match = files.first(where: { $0.lastPathComponent.hasPrefix(prefix) }) else {
            throw XCTSkip("fixture \(prefix) not found")
        }
        return match
    }

    func testParseAllDecryptedWXGFContainers() throws {
        let dir = try requireExtendedFixtures()
        let fm = FileManager.default
        let files = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        var wxgfCount = 0
        var totalFrames = 0
        for url in files {
            let name = url.lastPathComponent
            guard !name.contains(".thumb") else { continue }
            guard let data = try? Data(contentsOf: url), data.count > 4,
                  data.prefix(4) == Data("wxgf".utf8) else { continue }
            wxgfCount += 1
            let parsed = try WXGFContainer.parse(data)
            XCTAssertEqual(parsed.frames.count, parsed.header.frameCount, "frame count mismatch in \(name)")
            XCTAssertFalse(parsed.hevcStream.isEmpty, "empty HEVC stream in \(name)")
            // Every first color payload starts with Annex-B VPS (00 00 00 01 40 01).
            if let firstFrame = parsed.frames.first(where: { $0.colorRange.count >= 6 }) {
                let range = firstFrame.colorRange
                let bytes = [UInt8](data[range.lowerBound..<(range.lowerBound + 6)])
                XCTAssertEqual(bytes, [0x00, 0x00, 0x00, 0x01, 0x40, 0x01], "missing VPS in \(name)")
            }
            totalFrames += parsed.frames.count
        }
        XCTAssertGreaterThan(wxgfCount, 1000, "expected >1000 wxgf fixtures, got \(wxgfCount)")
        print("parsed \(wxgfCount) wxgf containers, \(totalFrames) frames total")
    }

    func testConvertTrickyReferenceSamples() throws {
        let dir = try requireExtendedFixtures()
        struct Case {
            let prefix: String
            let expectFormat: StickerFormat
            let width: Int
            let height: Int
            let frameCount: Int
            let expectedDelay: Int? // nil = variable / unchecked
        }
        let cases: [Case] = [
            // 03: static v0 244x250
            Case(prefix: "81_814f2451", expectFormat: .png, width: 244, height: 250, frameCount: 1, expectedDelay: nil),
            // 10: static v0 559x640 (HEVC decodes 560x640, must RGB-crop to 559x640)
            Case(prefix: "5e_5e83dc3b", expectFormat: .png, width: 559, height: 640, frameCount: 1, expectedDelay: nil),
            // 11: static v2 with palette atoms 240x240
            Case(prefix: "38_384cfe78", expectFormat: .png, width: 240, height: 240, frameCount: 1, expectedDelay: nil),
            // 12: static v0 296x300
            Case(prefix: "7e_7e3fab6e", expectFormat: .png, width: 296, height: 300, frameCount: 1, expectedDelay: nil),
            // 02: animated v0 240x240 25 frames fixed 40ms -> 4cs
            Case(prefix: "77_77532286", expectFormat: .gif, width: 240, height: 240, frameCount: 25, expectedDelay: 4),
            // 06: animated v0 299x300 77 frames fixed 50ms -> 5cs (HEVC decodes 300x300)
            Case(prefix: "a4_a4e879b3", expectFormat: .gif, width: 299, height: 300, frameCount: 77, expectedDelay: 5),
            // 07: animated v0 480x480 48 frames fixed 100ms -> 10cs
            Case(prefix: "ba_ba8abec4", expectFormat: .gif, width: 480, height: 480, frameCount: 48, expectedDelay: 10),
            // 08: animated v0 364x371 30 frames variable durations (HEVC decodes 364x372)
            Case(prefix: "9c_9cf27ae5", expectFormat: .gif, width: 364, height: 371, frameCount: 30, expectedDelay: nil),
            // 09: animated v2 240x240 22 frames fixed 13cs -> 13cs (official header semantics)
            Case(prefix: "5e_5ea5897c", expectFormat: .gif, width: 240, height: 240, frameCount: 22, expectedDelay: 13),
            // 01: animated v0 316x316 179 frames fixed 30ms -> 3cs
            Case(prefix: "43_4385b7ee", expectFormat: .gif, width: 316, height: 316, frameCount: 179, expectedDelay: 3)
        ]
        let converter = WXGFFConverter(ffmpegPath: FFmpegLocator.find(), timeout: 30)
        let outDir = TestSupport.tempDirectory("wc-extended-out")
        defer { try? FileManager.default.removeItem(at: outDir) }

        for testCase in cases {
            let url = try fixtureURL(in: dir, prefix: testCase.prefix)
            let data = try Data(contentsOf: url)
            let info = try XCTUnwrap(WXGFInfo(data: data), "header parse failed for \(testCase.prefix)")
            let start = Date()
            let result = try converter.convert(
                wxgfData: data,
                info: info,
                outputURL: outDir.appendingPathComponent(String(testCase.prefix.dropLast()))
            )
            let elapsed = Date().timeIntervalSince(start)
            let output = try Data(contentsOf: result.outputURL)
            XCTAssertEqual(result.format, testCase.expectFormat, testCase.prefix)
            XCTAssertEqual(result.isAnimated, testCase.frameCount > 1, testCase.prefix)
            XCTAssertEqual(StickerFormatDetector.detect(output), testCase.expectFormat, testCase.prefix)
            let dims = try XCTUnwrap(StickerRenderer.imageDimensions(of: result.outputURL), testCase.prefix)
            XCTAssertEqual(dims.0, testCase.width, "width \(testCase.prefix)")
            XCTAssertEqual(dims.1, testCase.height, "height \(testCase.prefix)")
            if testCase.expectFormat == .gif {
                let delays = try XCTUnwrap(GIFDelayPatcher.delaysCentiseconds(in: output), "GCE parse \(testCase.prefix)")
                XCTAssertEqual(delays.count, testCase.frameCount, "frame count \(testCase.prefix)")
                if let expectedDelay = testCase.expectedDelay {
                    XCTAssertTrue(delays.allSatisfy { $0 == expectedDelay }, "delays \(testCase.prefix): \(Set(delays))")
                }
            }
            print("converted \(testCase.prefix) -> \(testCase.expectFormat.rawValue) \(dims.0)x\(dims.1) frames=\(testCase.frameCount) in \(String(format: "%.0f ms", elapsed * 1000))")
        }
    }
}
