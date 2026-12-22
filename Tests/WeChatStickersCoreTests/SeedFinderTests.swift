import XCTest
@testable import WeChatStickersCore

final class SeedFinderTests: XCTestCase {
    private struct Fixture {
        let root: URL
        let documents: URL
        let account: WeChatAccount
        let probeURL: URL
    }

    private func makeFixture(seed: String = "123456789", wxid: String = "wxid_testacct") throws -> Fixture {
        let root = TestSupport.tempDirectory("wc-seed")
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let xwechat = documents.appendingPathComponent("xwechat_files", isDirectory: true)
        let accountDir = xwechat.appendingPathComponent("\(wxid)_1234", isDirectory: true)
        let key = WeChatCrypto.emoticonKey(seed: seed, wxid: wxid)

        let pngPlaintext = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 0xAB, count: 56)
        let id = WeChatCrypto.md5Hex(pngPlaintext)
        let encrypted = try TestSupport.encrypt(pngPlaintext, key: key)
        let probeURL = accountDir.appendingPathComponent("cache/2026-12/Emoticon/ab/\(id)")
        try TestSupport.write(encrypted, to: probeURL)
        try FileManager.default.createDirectory(at: accountDir, withIntermediateDirectories: true)

        let account = WeChatAccount(accountDirectory: accountDir, wxid: wxid)
        return Fixture(root: root, documents: documents, account: account, probeURL: probeURL)
    }

    private func writeConfig(_ fixture: Fixture, content: String) throws {
        let url = fixture.documents.appendingPathComponent("app_data/ilink/kvcomm/config.ini")
        try TestSupport.write(Data(content.utf8), to: url)
    }

    // MARK: - Parsing helpers

    func testParseLastUINValue() {
        XCTAssertEqual(SeedFinder.parseLastUINValue("MTIzNDU2Nzg5"), "123456789")
        XCTAssertEqual(SeedFinder.parseLastUINValue("MTIzNDU2Nzg5\n"), "123456789")
        XCTAssertEqual(SeedFinder.parseLastUINValue("123456789"), "123456789")
        XCTAssertEqual(SeedFinder.parseLastUINValue(""), nil)
        XCTAssertNil(SeedFinder.parseLastUINValue("abc"))
        XCTAssertNil(SeedFinder.parseLastUINValue("MTIz")) // "123" too short
    }

    func testLastUINFromConfigINI() {
        let base64INI = "[default]\nlast_uin=MTIzNDU2Nzg5\n[kv]\nkv_clientversion=4066646838\n"
        XCTAssertEqual(SeedFinder.lastUINFromConfigINI(Data(base64INI.utf8)), "123456789")
        let plainINI = "[default]\r\nlast_uin=123456789\r\n"
        XCTAssertEqual(SeedFinder.lastUINFromConfigINI(Data(plainINI.utf8)), "123456789")
        let emptyINI = "[default]\nlast_uin=\n"
        XCTAssertNil(SeedFinder.lastUINFromConfigINI(Data(emptyINI.utf8)))
    }

    func testVarintUINFromHex() {
        XCTAssertEqual(SeedFinder.varintUINFromHex("08959aef3a10011800"), "123456789")
        XCTAssertNil(SeedFinder.varintUINFromHex("10011800"))
        XCTAssertNil(SeedFinder.varintUINFromHex("nothex"))
        XCTAssertNil(SeedFinder.varintUINFromHex("08")) // truncated varint
        // Tag 0x08 + varint for 12345 (0xB9 0x60) + another field.
        XCTAssertEqual(SeedFinder.varintUINFromHex("08b9601001"), "12345")
    }

    func testUINFromIsolateInfo() {
        let content = "d9fefeff=08959aef3a10011800\n"
        XCTAssertEqual(SeedFinder.uinFromIsolateInfo(Data(content.utf8)), "123456789")
        XCTAssertNil(SeedFinder.uinFromIsolateInfo(Data("d9fefeff=\n".utf8)))
    }

    func testUINFromKVCommFileName() {
        XCTAssertEqual(SeedFinder.uinFromKVCommFileName("123456789_4066648419_1_1797499292_393618803_3600_input.statistic"), "123456789")
        XCTAssertEqual(SeedFinder.uinFromKVCommFileName("key_reportnow_123456789_4066648419_1_1797501988_611932598_600_input.statistic"), "123456789")
        XCTAssertEqual(SeedFinder.uinFromKVCommFileName("monitordata_123456789_20804"), "123456789")
        XCTAssertNil(SeedFinder.uinFromKVCommFileName("reportnow_0_-1_ready.statistic"))
    }

    func testExtractUINs() {
        let data = Data("foo 12345 bar 1234567890 baz 1234 qux 1234567890123".utf8)
        let uins = SeedFinder.extractUINs(from: data)
        XCTAssertTrue(uins.contains("12345"))
        XCTAssertTrue(uins.contains("1234567890"))
        XCTAssertFalse(uins.contains("1234"))
        XCTAssertFalse(uins.contains("1234567890123"))
    }

    // MARK: - Validation

    func testValidateSample() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        XCTAssertTrue(SeedFinder.validate(seed: "123456789", wxid: fixture.account.wxid, sampleFile: fixture.probeURL))
        XCTAssertFalse(SeedFinder.validate(seed: "812785422", wxid: fixture.account.wxid, sampleFile: fixture.probeURL))
        XCTAssertFalse(SeedFinder.validate(seed: "123456789", wxid: "wxid_other", sampleFile: fixture.probeURL))
    }

    func testFindSampleFilesSkipsHiddenAndInvalidSizes() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let dir = fixture.probeURL.deletingLastPathComponent()
        try TestSupport.write(Data(repeating: 0, count: 40), to: dir.appendingPathComponent(TestSupport.hexID(0xAA))) // too small / not multiple
        try TestSupport.write(Data(repeating: 0, count: 96), to: dir.appendingPathComponent("\(TestSupport.hexID(0xBB)).thumb"))
        try TestSupport.write(Data(repeating: 0, count: 96), to: dir.appendingPathComponent(".DS_Store"))
        let files = SeedFinder.findSampleFiles(in: fixture.account, limit: 4)
        XCTAssertEqual(files.map(\.standardizedFileURL), [fixture.probeURL.standardizedFileURL])
    }

    // MARK: - Discovery pipeline

    func testResolveFromKVCommConfigAndCache() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try writeConfig(fixture, content: "[default]\nlast_uin=MTIzNDU2Nzg5\n")
        let support = fixture.root.appendingPathComponent("support", isDirectory: true)

        let result = try XCTUnwrap(SeedFinder.resolve(
            account: fixture.account,
            documentsDirectory: fixture.documents,
            supportDirectory: support,
            allowSlowScan: false
        ))
        XCTAssertEqual(result.seed, "123456789")
        XCTAssertEqual(result.source, "kvcomm-config")
        XCTAssertEqual(SeedStore.loadSeed(wxid: fixture.account.wxid, supportDirectory: support), "123456789")

        let cached = try XCTUnwrap(SeedFinder.resolve(
            account: fixture.account,
            documentsDirectory: fixture.documents,
            supportDirectory: support,
            allowSlowScan: false
        ))
        XCTAssertEqual(cached.seed, "123456789")
        XCTAssertEqual(cached.source, "cached")
    }

    func testResolveFallsBackToSecondProbeWhenNewestIsCorrupt() throws {
        let root = TestSupport.tempDirectory("wc-seed-probes")
        defer { try? FileManager.default.removeItem(at: root) }
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let xwechat = documents.appendingPathComponent("xwechat_files", isDirectory: true)
        let wxid = "wxid_probes"
        let accountDir = xwechat.appendingPathComponent("\(wxid)_1234", isDirectory: true)
        let key = WeChatCrypto.emoticonKey(seed: "123456789", wxid: wxid)

        // Newest cache month contains only a corrupt/partial-looking probe
        // (multiple of 16, valid size range, 32-hex name) that cannot decrypt.
        let corruptURL = accountDir.appendingPathComponent("cache/2026-12/Emoticon/aa/\(TestSupport.hexID(0xCD))")
        try TestSupport.write(Data(repeating: 0x5A, count: 80), to: corruptURL)

        // Older cache month has the valid encrypted sticker.
        let pngPlaintext = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 0xAB, count: 56)
        let validID = WeChatCrypto.md5Hex(pngPlaintext)
        let validURL = accountDir.appendingPathComponent("cache/2026-11/Emoticon/bb/\(validID)")
        try TestSupport.write(try TestSupport.encrypt(pngPlaintext, key: key), to: validURL)

        // Config provides the correct UIN candidate.
        let configURL = documents.appendingPathComponent("app_data/ilink/kvcomm/config.ini")
        try TestSupport.write(Data("[default]\nlast_uin=MTIzNDU2Nzg5\n".utf8), to: configURL)

        let account = WeChatAccount(accountDirectory: accountDir, wxid: wxid)
        let probes = SeedFinder.findSampleFiles(in: account, limit: 4)
        XCTAssertEqual(probes.count, 2)
        XCTAssertEqual(probes.first?.standardizedFileURL, corruptURL.standardizedFileURL)
        XCTAssertFalse(SeedFinder.validate(seed: "123456789", wxid: wxid, sampleFile: corruptURL))

        let support = root.appendingPathComponent("support", isDirectory: true)
        let result = try XCTUnwrap(SeedFinder.resolve(
            account: account,
            documentsDirectory: documents,
            supportDirectory: support,
            allowSlowScan: false
        ))
        XCTAssertEqual(result.seed, "123456789")
        XCTAssertEqual(result.source, "kvcomm-config")
        XCTAssertEqual(SeedStore.loadSeed(wxid: wxid, supportDirectory: support), "123456789")
    }

    func testResolveFromRadiumIsolateInfo() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let isolateURL = fixture.documents.appendingPathComponent("app_data/radium/ilink/abc123/netbridge/isolateinfo.ini")
        try TestSupport.write(Data("d9fefeff=08959aef3a10011800\n".utf8), to: isolateURL)
        let support = fixture.root.appendingPathComponent("support", isDirectory: true)

        let result = try XCTUnwrap(SeedFinder.resolve(
            account: fixture.account,
            documentsDirectory: fixture.documents,
            supportDirectory: support,
            allowSlowScan: false
        ))
        XCTAssertEqual(result.seed, "123456789")
        XCTAssertEqual(result.source, "isolateinfo")
    }

    func testResolveIgnoresWrongConfigCandidateAndFindsKVCommFile() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        // Wrong candidate in config (base64 of 999999999).
        let wrong = Data("999999999".utf8).base64EncodedString()
        try writeConfig(fixture, content: "[default]\nlast_uin=\(wrong)\n")
        let kvDir = fixture.documents.appendingPathComponent("app_data/net/kvcomm", isDirectory: true)
        try TestSupport.write(
            Data("stat".utf8),
            to: kvDir.appendingPathComponent("key_reportnow_123456789_4066648419_1_1797501988_611932598_600_input.statistic")
        )
        let support = fixture.root.appendingPathComponent("support", isDirectory: true)

        let result = try XCTUnwrap(SeedFinder.resolve(
            account: fixture.account,
            documentsDirectory: fixture.documents,
            supportDirectory: support,
            allowSlowScan: false
        ))
        XCTAssertEqual(result.seed, "123456789")
        XCTAssertEqual(result.source, "kvcomm-files")
    }

    func testResolveFromRadiumCacheUINParam() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let cacheFile = fixture.documents
            .appendingPathComponent("app_data/radium/web/profiles/multitab_x/Cache/Cache_Data/abcd_0")
        let body = "https://example.invalid/report?pid=1&uin=123456789&rid=0&speeds=1".padding(toLength: 4096, withPad: "x", startingAt: 0)
        try TestSupport.write(Data(body.utf8), to: cacheFile)
        let support = fixture.root.appendingPathComponent("support", isDirectory: true)

        let result = try XCTUnwrap(SeedFinder.resolve(
            account: fixture.account,
            documentsDirectory: fixture.documents,
            supportDirectory: support,
            allowSlowScan: false
        ))
        XCTAssertEqual(result.seed, "123456789")
        XCTAssertEqual(result.source, "radium-cache")
    }

    func testResolveReturnsNilWhenNoSeedAvailable() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let support = fixture.root.appendingPathComponent("support", isDirectory: true)
        XCTAssertNil(SeedFinder.resolve(
            account: fixture.account,
            documentsDirectory: fixture.documents,
            supportDirectory: support,
            allowSlowScan: false
        ))
    }

    func testResolveBoundedScanFallbackFindsSeedInSmallFile() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        // No config.ini / isolateinfo / kvcomm / radium cache: only a small
        // unrelated app_data file contains the UIN, so only the bounded
        // small-file scan can find it.
        let smallFile = fixture.documents.appendingPathComponent("app_data/misc/note.txt")
        try TestSupport.write(Data("uid=123456789 ready".utf8), to: smallFile)
        let support = fixture.root.appendingPathComponent("support", isDirectory: true)

        let result = try XCTUnwrap(SeedFinder.resolve(
            account: fixture.account,
            documentsDirectory: fixture.documents,
            supportDirectory: support,
            allowSlowScan: true
        ))
        XCTAssertEqual(result.seed, "123456789")
        XCTAssertEqual(result.source, "bounded-scan")
        XCTAssertEqual(SeedStore.loadSeed(wxid: fixture.account.wxid, supportDirectory: support), "123456789")
    }

    func testResolveBoundedScanReturnsNilWithoutCandidates() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let smallFile = fixture.documents.appendingPathComponent("app_data/misc/readme.txt")
        try TestSupport.write(Data("no number here".utf8), to: smallFile)
        let support = fixture.root.appendingPathComponent("support", isDirectory: true)

        XCTAssertNil(SeedFinder.resolve(
            account: fixture.account,
            documentsDirectory: fixture.documents,
            supportDirectory: support,
            allowSlowScan: true
        ))
    }

    func testResolveReturnsNilWhenAccountHasNoStickers() throws {
        let root = TestSupport.tempDirectory("wc-seed-empty")
        defer { try? FileManager.default.removeItem(at: root) }
        let accountDir = root.appendingPathComponent("Documents/xwechat_files/wxid_empty_0001", isDirectory: true)
        try FileManager.default.createDirectory(at: accountDir.appendingPathComponent("cache/2026-12/Emoticon"), withIntermediateDirectories: true)
        let account = WeChatAccount(accountDirectory: accountDir, wxid: "wxid_empty")
        XCTAssertNil(SeedFinder.resolve(
            account: account,
            documentsDirectory: root.appendingPathComponent("Documents"),
            supportDirectory: root.appendingPathComponent("support"),
            allowSlowScan: false
        ))
    }

    func testSeedStorePersistsMultipleAccounts() {
        let support = TestSupport.tempDirectory("wc-seed-store")
        defer { try? FileManager.default.removeItem(at: support) }
        XCTAssertNil(SeedStore.loadSeed(wxid: "wxid_a", supportDirectory: support))
        XCTAssertTrue(SeedStore.saveSeed("111111", wxid: "wxid_a", supportDirectory: support))
        XCTAssertTrue(SeedStore.saveSeed("222222", wxid: "wxid_b", supportDirectory: support))
        XCTAssertEqual(SeedStore.loadSeed(wxid: "wxid_a", supportDirectory: support), "111111")
        XCTAssertEqual(SeedStore.loadSeed(wxid: "wxid_b", supportDirectory: support), "222222")
        XCTAssertNil(SeedStore.loadSeed(wxid: "wxid_c", supportDirectory: support))
    }

    func testSeedStoreRemoveSeed() {
        let support = TestSupport.tempDirectory("wc-seed-store")
        defer { try? FileManager.default.removeItem(at: support) }
        XCTAssertTrue(SeedStore.saveSeed("111111", wxid: "wxid_a", supportDirectory: support))
        XCTAssertTrue(SeedStore.saveSeed("222222", wxid: "wxid_b", supportDirectory: support))

        XCTAssertTrue(SeedStore.removeSeed(wxid: "wxid_a", supportDirectory: support))
        XCTAssertNil(SeedStore.loadSeed(wxid: "wxid_a", supportDirectory: support))
        XCTAssertEqual(SeedStore.loadSeed(wxid: "wxid_b", supportDirectory: support), "222222")
        XCTAssertFalse(SeedStore.removeSeed(wxid: "wxid_missing", supportDirectory: support))
    }

    func testResolveClearsStaleCachedSeedAndRediscovers() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try writeConfig(fixture, content: "[default]\nlast_uin=MTIzNDU2Nzg5\n")
        let support = fixture.root.appendingPathComponent("support", isDirectory: true)
        // A stale/wrong seed persisted earlier must not survive validation failure.
        XCTAssertTrue(SeedStore.saveSeed("999999999", wxid: fixture.account.wxid, supportDirectory: support))

        let result = try XCTUnwrap(SeedFinder.resolve(
            account: fixture.account,
            documentsDirectory: fixture.documents,
            supportDirectory: support,
            allowSlowScan: false
        ))
        XCTAssertEqual(result.seed, "123456789")
        XCTAssertEqual(result.source, "kvcomm-config")
        XCTAssertEqual(SeedStore.loadSeed(wxid: fixture.account.wxid, supportDirectory: support), "123456789")
    }

    func testResolveDropsInvalidCachedSeedWhenDiscoveryFindsNothing() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let support = fixture.root.appendingPathComponent("support", isDirectory: true)
        XCTAssertTrue(SeedStore.saveSeed("999999999", wxid: fixture.account.wxid, supportDirectory: support))

        XCTAssertNil(SeedFinder.resolve(
            account: fixture.account,
            documentsDirectory: fixture.documents,
            supportDirectory: support,
            allowSlowScan: false
        ))
        XCTAssertNil(SeedStore.loadSeed(wxid: fixture.account.wxid, supportDirectory: support))
    }
}
