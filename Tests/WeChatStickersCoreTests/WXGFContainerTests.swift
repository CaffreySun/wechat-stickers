import XCTest
@testable import WeChatStickersCore

final class WXGFContainerTests: XCTestCase {
    func testParseV0StaticContainer() throws {
        let color = Data([0x00, 0x00, 0x00, 0x01, 0x40, 0x01, 0xAA, 0xBB])
        let header = TestSupport.makeWXGFHeader(width: 244, height: 250, frameCount: 1, version: 0, durationRaw: 60)
        var data = header
        data.append(TestSupport.v0FrameRecord(colorPayload: color))

        let parsed = try WXGFContainer.parse(data)
        XCTAssertEqual(parsed.header.headerLength, Int(header[4]))
        XCTAssertEqual(parsed.header.version, 0)
        XCTAssertEqual(parsed.header.width, 244)
        XCTAssertEqual(parsed.header.height, 250)
        XCTAssertEqual(parsed.header.frameCount, 1)
        XCTAssertFalse(parsed.isAnimated)
        XCTAssertEqual(parsed.frames.count, 1)
        XCTAssertEqual(parsed.frames[0].durationMilliseconds, 60)
        XCTAssertEqual(parsed.frames[0].colorRange.count, color.count)
        XCTAssertEqual(parsed.hevcStream, color)
        XCTAssertEqual(parsed.frameDurationsMilliseconds, [60])
    }

    func testParseV0AnimatedVariableDurations() throws {
        let c1 = Data([0x01, 0x02, 0x03])
        let c2 = Data()
        let c3 = Data([0x04, 0x05])
        let header = TestSupport.makeWXGFHeader(width: 100, height: 120, frameCount: 3, version: 0, fixedDuration: false)
        var data = header
        data.append(TestSupport.v0FrameRecord(colorPayload: c1, durationRaw: 50, fixedDuration: false))
        data.append(TestSupport.v0FrameRecord(colorPayload: c2, durationRaw: 150, fixedDuration: false))
        data.append(TestSupport.v0FrameRecord(colorPayload: c3, durationRaw: 0, fixedDuration: false))

        let parsed = try WXGFContainer.parse(data)
        XCTAssertTrue(parsed.isAnimated)
        XCTAssertEqual(parsed.frames.count, 3)
        XCTAssertEqual(parsed.frameDurationsMilliseconds, [50, 150, 100])
        XCTAssertEqual(parsed.hevcStream, c1 + c3)
        XCTAssertEqual(parsed.frames[1].colorRange.count, 0)
    }

    func testParseV0WithAlphaAndPalette() throws {
        let header = TestSupport.makeWXGFHeader(
            width: 64, height: 64, frameCount: 2, version: 0,
            durationRaw: 40, hasAlpha: true, alphaType: 1,
            hasPalette: true, paletteExponent: 2
        )
        let palette = Data(repeating: 0x11, count: 12) // 3 << 2 = 12
        let c1 = Data([0x01, 0x02, 0x03, 0x04])
        let c2 = Data([0x05, 0x06])
        var data = header
        data.append(palette)
        data.append(TestSupport.v0FrameRecord(colorPayload: c1, fixedDuration: true, hasAlpha: true, alphaPayload: Data([0xAA, 0xBB])))
        data.append(TestSupport.v0FrameRecord(colorPayload: c2, fixedDuration: true, hasAlpha: true, alphaPayload: Data()))

        let parsed = try WXGFContainer.parse(data)
        XCTAssertEqual(parsed.frames.count, 2)
        XCTAssertEqual(parsed.hevcStream, c1 + c2)
        XCTAssertEqual(parsed.frameDurationsMilliseconds, [40, 40])
        XCTAssertEqual(parsed.header.paletteLength, 12)
        XCTAssertTrue(parsed.header.hasAlpha)
    }

    func testParseV2WithAtomsAlphaAndProgressive() throws {
        let header = TestSupport.makeWXGFHeader(
            width: 240, height: 240, frameCount: 2, version: 2,
            durationRaw: 7, fixedDuration: true, hasAlpha: true, alphaType: 1,
            hasPalette: true, paletteExponent: 7, progressive: true
        )
        let c1 = Data([0x10, 0x20, 0x30])
        let c2 = Data([0x40, 0x50])
        var data = header
        data.append(TestSupport.atom(id: 1, version: 0, payload: Data(repeating: 0x55, count: 6)))
        data.append(TestSupport.atom(id: 3, version: 0, payload: Data([0x7F, 0xF0])))
        // The first 0 byte of the frame record terminates the atoms stream.
        data.append(TestSupport.v2FrameRecord(
            colorPayload: c1, fixedDuration: true, hasAlpha: true,
            alphaPayload: Data(repeating: 0x99, count: 5), progressive: true
        ))
        data.append(TestSupport.v2FrameRecord(
            colorPayload: c2, fixedDuration: true, hasAlpha: true,
            alphaPayload: Data(), progressive: true
        ))

        let parsed = try WXGFContainer.parse(data)
        XCTAssertEqual(parsed.header.version, 2)
        XCTAssertTrue(parsed.header.progressive)
        XCTAssertEqual(parsed.frames.count, 2)
        XCTAssertEqual(parsed.hevcStream, c1 + c2)
        XCTAssertEqual(parsed.frameDurationsMilliseconds, [70, 70]) // 7cs = 70ms
        XCTAssertTrue(parsed.isAnimated)
    }

    func testParseV2AtomsUnsupportedAndInvalid() throws {
        let header = TestSupport.makeWXGFHeader(width: 64, height: 64, frameCount: 1, version: 2, durationRaw: 10)
        let record = TestSupport.v2FrameRecord(colorPayload: Data([1, 2, 3]), fixedDuration: true)

        // Allowed atom id 9 with payload starting 0.
        let allowed = header + TestSupport.atom(id: 9, payload: Data([0])) + record
        XCTAssertEqual(try WXGFContainer.parse(allowed).hevcStream, Data([1, 2, 3]))

        // Grid tiling atom (2) unsupported.
        let grid = header + TestSupport.atom(id: 2, payload: Data()) + record
        XCTAssertThrowsError(try WXGFContainer.parse(grid)) { error in
            guard case WXGFError.unsupportedFeature = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }

        // VVC atom (9) with non-zero payload unsupported.
        let vvc = header + TestSupport.atom(id: 9, payload: Data([1])) + record
        XCTAssertThrowsError(try WXGFContainer.parse(vvc)) { error in
            guard case WXGFError.unsupportedFeature = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }

        // Atom id 7 is invalid.
        let atom7 = header + TestSupport.atom(id: 7, payload: Data([1])) + record
        XCTAssertThrowsError(try WXGFContainer.parse(atom7)) { error in
            guard case WXGFError.invalidAtom = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    func testParseRejectsInvalidData() {
        XCTAssertThrowsError(try WXGFContainer.parse(Data()))
        XCTAssertThrowsError(try WXGFContainer.parse(Data("notwxgf-header-bytes".utf8)))

        let zeroWidth = TestSupport.makeWXGFHeader(width: 0, height: 10, frameCount: 1)
            + TestSupport.v0FrameRecord(colorPayload: Data([1, 2, 3]))
        XCTAssertThrowsError(try WXGFContainer.parse(zeroWidth)) { error in
            XCTAssertEqual(error as? WXGFError, .badSize)
        }

        let badVersion = TestSupport.makeWXGFHeader(width: 10, height: 10, frameCount: 1, version: 9)
            + TestSupport.v0FrameRecord(colorPayload: Data([1, 2, 3]))
        XCTAssertThrowsError(try WXGFContainer.parse(badVersion)) { error in
            XCTAssertEqual(error as? WXGFError, .unsupportedVersion(9))
        }

        // Color length larger than remaining bytes.
        let header = TestSupport.makeWXGFHeader(width: 10, height: 10, frameCount: 1)
        var truncated = header
        truncated.append(TestSupport.u32BE(100))
        truncated.append(contentsOf: [1, 2, 3])
        XCTAssertThrowsError(try WXGFContainer.parse(truncated)) { error in
            XCTAssertEqual(error as? WXGFError, .truncated)
        }

        // Empty HEVC payload.
        let emptyColor = header + TestSupport.v0FrameRecord(colorPayload: Data())
        XCTAssertThrowsError(try WXGFContainer.parse(emptyColor)) { error in
            guard case WXGFError.invalidFrame = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    func testDurationConversionAndClamping() {
        XCTAssertEqual(WXGFContainer.durationMilliseconds(raw: nil, version: 0), 100)
        XCTAssertEqual(WXGFContainer.durationMilliseconds(raw: 0, version: 0), 100)
        XCTAssertEqual(WXGFContainer.durationMilliseconds(raw: 5, version: 0), 10)
        XCTAssertEqual(WXGFContainer.durationMilliseconds(raw: 60, version: 0), 60)
        XCTAssertEqual(WXGFContainer.durationMilliseconds(raw: 5000, version: 0), 5000)
        XCTAssertEqual(WXGFContainer.durationMilliseconds(raw: 7, version: 2), 70)
        XCTAssertEqual(WXGFContainer.durationMilliseconds(raw: 13, version: 2), 130)
        XCTAssertEqual(WXGFContainer.durationMilliseconds(raw: 0, version: 2), 100)
        XCTAssertEqual(WXGFContainer.durationMilliseconds(raw: 5000, version: 2), 10_000)
    }

    // MARK: - GIF delay patcher

    func testGIFDelayPatcherAndFakeGCEProtection() throws {
        let gif = TestSupport.makeManualGIF(delaysCentiseconds: [10, 10, 10], fakeGCEInsideImageData: true)
        XCTAssertEqual(GIFDelayPatcher.delaysCentiseconds(in: gif), [10, 10, 10])

        let patched = try XCTUnwrap(GIFDelayPatcher.patchDelays(in: gif, delaysCentiseconds: [7, 13, 25]))
        XCTAssertEqual(GIFDelayPatcher.delaysCentiseconds(in: patched), [7, 13, 25])
        XCTAssertEqual(patched.count, gif.count)
        XCTAssertEqual(StickerFormatDetector.detect(patched), .gif)
        // Fake GCE bytes inside LZW data must remain untouched.
        XCTAssertNotNil(patched.range(of: Data([0x21, 0xF9, 0x04, 0x11, 0x22, 0x33, 0x44, 0x00])))

        // Mismatched frame count: refuse to patch.
        XCTAssertNil(GIFDelayPatcher.patchDelays(in: gif, delaysCentiseconds: [7, 13]))
        XCTAssertNil(GIFDelayPatcher.patchDelays(in: gif, delaysCentiseconds: [7, 13, 25, 30]))
        // Truncated / non-GIF input.
        XCTAssertNil(GIFDelayPatcher.patchDelays(in: Data(gif.prefix(20)), delaysCentiseconds: [1]))
        XCTAssertNil(GIFDelayPatcher.patchDelays(in: Data("not a gif".utf8), delaysCentiseconds: [1]))
        XCTAssertNil(GIFDelayPatcher.delaysCentiseconds(in: Data("not a gif".utf8)))
    }

    func testGIFDelayCentisecondsConversion() {
        XCTAssertEqual(GIFDelayPatcher.centiseconds(fromMilliseconds: 0), 1)
        XCTAssertEqual(GIFDelayPatcher.centiseconds(fromMilliseconds: 5), 1)
        XCTAssertEqual(GIFDelayPatcher.centiseconds(fromMilliseconds: 70), 7)
        XCTAssertEqual(GIFDelayPatcher.centiseconds(fromMilliseconds: 130), 13)
        XCTAssertEqual(GIFDelayPatcher.centiseconds(fromMilliseconds: 10_000), 1000)
    }
}
