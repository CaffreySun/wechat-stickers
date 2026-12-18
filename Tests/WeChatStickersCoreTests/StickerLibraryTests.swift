import XCTest
@testable import WeChatStickersCore

final class StickerLibraryTests: XCTestCase {
    private func makeAccountRoot() throws -> (root: URL, account: WeChatAccount) {
        let root = TestSupport.tempDirectory("wc-library")
        let accountDir = root.appendingPathComponent("wxid_testacct_1234", isDirectory: true)
        try FileManager.default.createDirectory(at: accountDir, withIntermediateDirectories: true)
        let account = WeChatAccount(accountDirectory: accountDir, wxid: "wxid_testacct")
        return (root, account)
    }

    func testScanMergesCacheAndPersistOccurrences() throws {
        let (root, account) = try makeAccountRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let cacheNov = account.accountDirectory.appendingPathComponent("cache/2026-11/Emoticon/aa", isDirectory: true)
        let cacheDec = account.accountDirectory.appendingPathComponent("cache/2026-12/Emoticon/bb", isDirectory: true)
        let persist = account.accountDirectory.appendingPathComponent("business/emoticon/Persist/cc", isDirectory: true)

        let idA = TestSupport.hexID(0x11) // duplicate across months -> latest wins
        let idB = TestSupport.hexID(0x22) // cache + persist, same mtime -> cache preferred
        let idC = TestSupport.hexID(0x33) // cache only, old
        let idD = TestSupport.hexID(0x44) // cache only, newest (tie with F)
        let idE = TestSupport.hexID(0x55) // persist only -> included
        let idF = TestSupport.hexID(0x66) // cache only, newest (tie with D)

        let tOld = Date(timeIntervalSince1970: 1_000_000)
        let tMid = Date(timeIntervalSince1970: 2_000_000)
        let tNew = Date(timeIntervalSince1970: 3_000_000)
        let tNewest = Date(timeIntervalSince1970: 5_000_000)

        let decAURL = cacheDec.appendingPathComponent(idA)
        try TestSupport.write(Data("nov-a".utf8), to: cacheNov.appendingPathComponent(idA), mtime: tOld)
        try TestSupport.write(Data("dec-a-newer".utf8), to: decAURL, mtime: tNew)
        try TestSupport.write(Data("nov-b".utf8), to: cacheNov.appendingPathComponent(idB), mtime: tNewest)
        try TestSupport.write(Data("persist-b".utf8), to: persist.appendingPathComponent(idB), mtime: tNewest)
        try TestSupport.write(Data("nov-c".utf8), to: cacheNov.appendingPathComponent(idC), mtime: tMid)
        try TestSupport.write(Data("dec-d".utf8), to: cacheDec.appendingPathComponent(idD), mtime: tNewest)
        try TestSupport.write(Data("persist-e".utf8), to: persist.appendingPathComponent(idE), mtime: tNewest)
        try TestSupport.write(Data("dec-f".utf8), to: cacheDec.appendingPathComponent(idF), mtime: tNewest)
        // Ignored files: thumbnails and hidden OS files.
        try TestSupport.write(Data("thumb".utf8), to: cacheDec.appendingPathComponent("\(idC).thumb"), mtime: tNewest)
        try TestSupport.write(Data("ds".utf8), to: cacheDec.appendingPathComponent(".DS_Store"), mtime: tNewest)

        let scan = try StickerLibrary.scan(account: account)
        XCTAssertEqual(scan.cacheFileCount, 6)
        XCTAssertEqual(scan.persistFileCount, 2)
        XCTAssertEqual(scan.persistedIDs, Set([idB, idE]))
        XCTAssertEqual(scan.stickers.map(\.id), [idB, idD, idE, idF, idA, idC])
        // Same mtime on cache + Persist: keep the cache copy as the source.
        XCTAssertEqual(scan.stickers.first(where: { $0.id == idB })?.source, .cache)
        XCTAssertEqual(
            scan.stickers.first(where: { $0.id == idB })?.sourceURL.standardizedFileURL,
            cacheNov.appendingPathComponent(idB).standardizedFileURL
        )
        // Persist-only stickers (e.g. newly favourited/received) are included.
        XCTAssertEqual(scan.stickers.first(where: { $0.id == idE })?.source, .persisted)
        XCTAssertEqual(
            scan.stickers.first(where: { $0.id == idE })?.sourceURL.standardizedFileURL,
            persist.appendingPathComponent(idE).standardizedFileURL
        )

        // The 已保存 tab is the merged list filtered to persisted IDs, keeping
        // newest-first order.
        let favorites = scan.stickers.filter { scan.persistedIDs.contains($0.id) }
        XCTAssertEqual(favorites.map(\.id), [idB, idE])

        let stickerA = try XCTUnwrap(scan.stickers.first(where: { $0.id == idA }))
        XCTAssertEqual(stickerA.sourceURL.standardizedFileURL, decAURL.standardizedFileURL)
        XCTAssertEqual(stickerA.modifiedAt.timeIntervalSince1970, tNew.timeIntervalSince1970, accuracy: 0.01)
        XCTAssertEqual(stickerA.fileSize, Data("dec-a-newer".utf8).count)
    }

    func testScanPrefersNewerPersistCopyOverCacheCopy() throws {
        let (root, account) = try makeAccountRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let cacheDir = account.accountDirectory.appendingPathComponent("cache/2026-12/Emoticon/aa", isDirectory: true)
        let persistDir = account.accountDirectory.appendingPathComponent("business/emoticon/Persist/bb", isDirectory: true)
        let id = TestSupport.hexID(0x77)
        let tCache = Date(timeIntervalSince1970: 1_000_000)
        let tPersist = Date(timeIntervalSince1970: 2_000_000)
        try TestSupport.write(Data("cache-old".utf8), to: cacheDir.appendingPathComponent(id), mtime: tCache)
        let persistURL = persistDir.appendingPathComponent(id)
        try TestSupport.write(Data("persist-newer".utf8), to: persistURL, mtime: tPersist)

        let scan = try StickerLibrary.scan(account: account)
        let sticker = try XCTUnwrap(scan.stickers.first(where: { $0.id == id }))
        XCTAssertEqual(sticker.source, .persisted)
        XCTAssertEqual(sticker.sourceURL.standardizedFileURL, persistURL.standardizedFileURL)
        XCTAssertEqual(sticker.modifiedAt.timeIntervalSince1970, tPersist.timeIntervalSince1970, accuracy: 0.01)
        XCTAssertEqual(sticker.fileSize, Data("persist-newer".utf8).count)
    }

    func testScanEmptyAccountReturnsEmptyList() throws {
        let (root, account) = try makeAccountRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let cacheDir = account.accountDirectory.appendingPathComponent("cache/2026-12/Emoticon", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let scan = try StickerLibrary.scan(account: account)
        XCTAssertTrue(scan.stickers.isEmpty)
        XCTAssertEqual(scan.cacheFileCount, 0)
        XCTAssertEqual(scan.persistFileCount, 0)
    }

    func testScanMissingAccountDirectoryThrows() {
        let missing = WeChatAccount(
            accountDirectory: URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)"),
            wxid: "wxid_missing"
        )
        XCTAssertThrowsError(try StickerLibrary.scan(account: missing)) { error in
            guard case StickerLibraryError.accountNotFound = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    func testStickerRecencyCountsLeadingRecentStickers() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func make(_ offset: TimeInterval, id: String = UUID().uuidString) -> Sticker {
            Sticker(
                id: TestSupport.hexID(UInt8(truncatingIfNeeded: abs(id.hashValue))),
                sourceURL: URL(fileURLWithPath: "/tmp/\(id)"),
                source: .cache,
                modifiedAt: now.addingTimeInterval(offset),
                fileSize: 100
            )
        }
        let day: TimeInterval = 24 * 60 * 60
        let stickers = [
            make(0, id: "a"),
            make(-day, id: "b"),
            make(-2.9 * day, id: "c"),
            make(-3.0 * day - 1, id: "d"),
            make(-40 * day, id: "e")
        ]
        XCTAssertEqual(StickerRecency.recentCount(in: stickers, now: now), 3)
        XCTAssertEqual(StickerRecency.recentCount(in: stickers, now: now, window: day), 2)
        XCTAssertEqual(StickerRecency.recentCount(in: stickers, now: now, window: 60 * day), 5)
        XCTAssertEqual(StickerRecency.recentCount(in: [], now: now), 0)
        // A future-dated file still counts as recent.
        XCTAssertEqual(StickerRecency.recentCount(in: [make(3600, id: "f")], now: now, window: day), 1)
    }

    func testIsStickerFileName() {
        XCTAssertTrue(StickerLibrary.isStickerFileName(TestSupport.hexID(0xab)))
        XCTAssertTrue(StickerLibrary.isStickerFileName("ABCDEF0123456789abcdef0123456789"))
        XCTAssertFalse(StickerLibrary.isStickerFileName("ABCDEF0123456789abcdef012345678")) // 31 chars
        XCTAssertFalse(StickerLibrary.isStickerFileName("zbcdef0123456789abcdef012345678"))
        XCTAssertFalse(StickerLibrary.isStickerFileName("\(TestSupport.hexID(0x12)).thumb"))
        XCTAssertFalse(StickerLibrary.isStickerFileName(".DS_Store"))
    }
}
