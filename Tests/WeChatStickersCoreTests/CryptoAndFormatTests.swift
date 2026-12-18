import XCTest
@testable import WeChatStickersCore

final class CryptoAndFormatTests: XCTestCase {
    func testKnownKeyDerivationVector() {
        let seed = "123456789"
        let wxid = "wxid_testacct"
        XCTAssertEqual(
            WeChatCrypto.emoticonKeyHex(seed: seed, wxid: wxid),
            "3f803c9ca32824cce860220d9f2c966a"
        )
        XCTAssertEqual(WeChatCrypto.emoticonKey(seed: seed, wxid: wxid).count, 16)
    }

    func testMD5Hex() {
        XCTAssertEqual(WeChatCrypto.md5Hex("hello"), "5d41402abc4b2a76b9719d911017c592")
        XCTAssertEqual(WeChatCrypto.md5Hex(Data()), "d41d8cd98f00b204e9800998ecf8427e")
    }

    func testAESRoundTripWithPKCS7AndDefaultIV() throws {
        let key = WeChatCrypto.emoticonKey(seed: "123456789", wxid: "wxid_testacct")
        for length in [0, 1, 15, 16, 17, 31, 32, 100, 4096] {
            var plaintext = Data(count: length)
            for i in 0..<length {
                plaintext[i] = UInt8((i * 37 + 11) & 0xFF)
            }
            let ciphertext = try XCTUnwrap(WeChatCrypto.aes128CBCEncrypt(plaintext, key: key))
            XCTAssertEqual(ciphertext.count % 16, 0)
            XCTAssertGreaterThan(ciphertext.count, plaintext.count) // padding block
            let decrypted = try XCTUnwrap(WeChatCrypto.aes128CBCDecrypt(ciphertext, key: key))
            XCTAssertEqual(decrypted, plaintext, "roundtrip failed for length \(length)")
        }
    }

    func testAESRejectsInvalidInputs() {
        let key = WeChatCrypto.emoticonKey(seed: "1", wxid: "wxid_x")
        XCTAssertNil(WeChatCrypto.aes128CBCDecrypt(Data(), key: key))
        XCTAssertNil(WeChatCrypto.aes128CBCDecrypt(Data([1, 2, 3]), key: key)) // not multiple of 16
        XCTAssertNil(WeChatCrypto.aes128CBCDecrypt(Data(repeating: 0, count: 16), key: Data([1, 2, 3]))) // bad key length
    }

    func testFirstBlockDecryptMatchesFullDecrypt() throws {
        let key = WeChatCrypto.emoticonKey(seed: "42", wxid: "wxid_abc")
        let plaintext = Data((0..<80).map { UInt8($0) })
        let ciphertext = try XCTUnwrap(WeChatCrypto.aes128CBCEncrypt(plaintext, key: key))
        let first = try XCTUnwrap(WeChatCrypto.aes128CBCDecryptFirstBlock(ciphertext.prefix(16), key: key))
        XCTAssertEqual(first.prefix(16), plaintext.prefix(16))
        XCTAssertNil(WeChatCrypto.aes128CBCDecryptFirstBlock(ciphertext.prefix(8), key: key))

        let prefix32 = try XCTUnwrap(WeChatCrypto.aes128CBCDecryptPrefixNoPadding(Data(ciphertext.prefix(32)), key: key))
        XCTAssertEqual(prefix32, Data(plaintext.prefix(32)))
        XCTAssertNil(WeChatCrypto.aes128CBCDecryptPrefixNoPadding(Data(ciphertext.prefix(20)), key: key))
    }

    func testFormatDetection() {
        XCTAssertEqual(StickerFormatDetector.detect(Data("wxgf".utf8) + Data([0x12, 0, 0, 0])), .wxgf)
        XCTAssertEqual(StickerFormatDetector.detect(Data("GIF89a".utf8)), .gif)
        XCTAssertEqual(StickerFormatDetector.detect(Data("GIF87a".utf8)), .gif)
        XCTAssertEqual(StickerFormatDetector.detect(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])), .png)
        XCTAssertEqual(StickerFormatDetector.detect(Data([0xFF, 0xD8, 0xFF, 0xE0])), .jpeg)
        XCTAssertEqual(StickerFormatDetector.detect(Data("RIFF".utf8) + Data(repeating: 0, count: 4) + Data("WEBP".utf8)), .webp)
        XCTAssertEqual(StickerFormatDetector.detect(Data()), .unknown)
        XCTAssertEqual(StickerFormatDetector.detect(Data("not an image".utf8)), .unknown)
    }

    func testWXGFHeaderParsing() {
        // Version 0 static 244x250, fixed 60ms, no alpha/palette.
        let h0 = TestSupport.makeWXGFHeader(width: 244, height: 250, frameCount: 1, version: 0, durationRaw: 60)
        let info0 = WXGFInfo(data: h0)
        XCTAssertEqual(info0?.version, 0)
        XCTAssertEqual(info0?.width, 244)
        XCTAssertEqual(info0?.height, 250)
        XCTAssertEqual(info0?.frameCount, 1)
        XCTAssertEqual(info0?.isAnimated, false)
        XCTAssertEqual(info0?.convertedFileExtension, "png")
        XCTAssertEqual(info0?.headerLength, Int(h0[4]))

        // Version 2 animated 240x240, 9 frames, fixed 7cs, alpha on.
        let h2 = TestSupport.makeWXGFHeader(
            width: 240, height: 240, frameCount: 9, version: 2,
            durationRaw: 7, hasAlpha: true, alphaType: 2, hasPalette: true, paletteExponent: 5
        )
        let info2 = WXGFInfo(data: h2)
        XCTAssertEqual(info2?.version, 2)
        XCTAssertEqual(info2?.width, 240)
        XCTAssertEqual(info2?.height, 240)
        XCTAssertEqual(info2?.frameCount, 9)
        XCTAssertEqual(info2?.isAnimated, true)
        XCTAssertEqual(info2?.convertedFileExtension, "gif")
        XCTAssertEqual(info2?.header.paletteLength, 3 << 5)
        XCTAssertEqual(info2?.header.fixedDuration, true)
        XCTAssertEqual(info2?.header.durationRaw, 7)

        // Version 2 static 1 frame -> PNG.
        let h2s = TestSupport.makeWXGFHeader(width: 240, height: 240, frameCount: 1, version: 2, durationRaw: 0)
        let info2s = WXGFInfo(data: h2s)
        XCTAssertEqual(info2s?.isAnimated, false)
        XCTAssertEqual(info2s?.convertedFileExtension, "png")
        XCTAssertEqual(info2s?.version, 2)

        // Version 0 variable duration, 4 frames.
        let hv = TestSupport.makeWXGFHeader(width: 100, height: 120, frameCount: 4, version: 0, fixedDuration: false, hasAlpha: true)
        let infoV = WXGFInfo(data: hv)
        XCTAssertEqual(infoV?.frameCount, 4)
        XCTAssertEqual(infoV?.header.fixedDuration, false)
        XCTAssertNil(infoV?.header.durationRaw)

        XCTAssertNil(WXGFInfo(data: Data("gif".utf8)))
        XCTAssertNil(WXGFInfo(data: Data([0x77, 0x78, 0x67, 0x66, 0x12])))
        XCTAssertNil(WXGFInfo(data: Data()))
    }

    func testActiveAccountUsesNewestStickerFileMtime() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("wc-active-account-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let tOld = Date(timeIntervalSince1970: 1_000_000)
        let tMid = Date(timeIntervalSince1970: 2_000_000)
        let tNew = Date(timeIntervalSince1970: 3_000_000)

        func makeAccount(_ name: String, fileDate: Date, dirDate: Date) throws -> URL {
            let accountDir = root.appendingPathComponent(name, isDirectory: true)
            let hashDir = accountDir.appendingPathComponent("cache/2026-12/Emoticon/aa", isDirectory: true)
            try fm.createDirectory(at: hashDir, withIntermediateDirectories: true)
            let file = hashDir.appendingPathComponent(TestSupport.hexID(0x12))
            try Data("sticker".utf8).write(to: file)
            try fm.setAttributes([.modificationDate: fileDate], ofItemAtPath: file.path)
            // Make directory mtimes misleading on purpose.
            try fm.setAttributes([.modificationDate: dirDate], ofItemAtPath: hashDir.path)
            try fm.setAttributes([.modificationDate: dirDate], ofItemAtPath: hashDir.deletingLastPathComponent().path)
            try fm.setAttributes([.modificationDate: dirDate], ofItemAtPath: accountDir.path)
            return accountDir
        }

        // Account A has the newest file but older directory mtimes.
        let aDir = try makeAccount("wxid_aaaa_1111", fileDate: tNew, dirDate: tOld)
        // Account B has newer directory mtimes but an older file.
        _ = try makeAccount("wxid_bbbb_2222", fileDate: tOld, dirDate: tMid)

        let active = WeChatDiscovery.activeAccount(in: root)
        XCTAssertEqual(active?.accountDirectory.standardizedFileURL, aDir.standardizedFileURL)
        XCTAssertEqual(active?.wxid, "wxid_aaaa")
    }

    func testAccountDiscoveryAndWxidParsing() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("wc-account-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        // Non-account directories are ignored.
        try fm.createDirectory(at: root.appendingPathComponent("all_users"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("Backup"), withIntermediateDirectories: true)

        let account = root.appendingPathComponent("wxid_abc123def456_6028", isDirectory: true)
        try fm.createDirectory(at: account.appendingPathComponent("cache/2026-12/Emoticon", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: account.appendingPathComponent("business/emoticon/Persist", isDirectory: true), withIntermediateDirectories: true)

        let accounts = WeChatDiscovery.accounts(in: root)
        XCTAssertEqual(accounts.count, 1)
        XCTAssertEqual(accounts.first?.wxid, "wxid_abc123def456")
        XCTAssertEqual(accounts.first?.accountDirectory.standardizedFileURL, account.standardizedFileURL)
        XCTAssertEqual(WeChatDiscovery.wxid(fromAccountDirectoryName: "wxid_abc123def456_6028"), "wxid_abc123def456")
        XCTAssertNil(WeChatDiscovery.wxid(fromAccountDirectoryName: "all_users"))

        let active = WeChatDiscovery.activeAccount(in: root)
        XCTAssertEqual(active?.wxid, "wxid_abc123def456")
    }
}
