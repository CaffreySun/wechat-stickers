import XCTest
@testable import WeChatStickersCore

final class CachePruningTests: XCTestCase {
    private func makeDirectory() -> URL {
        TestSupport.tempDirectory("wc-cache-prune")
    }

    @discardableResult
    private func writeFile(_ name: String, bytes: Int, age: TimeInterval, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        let data = Data(repeating: 0x41, count: bytes)
        try TestSupport.write(data, to: url, mtime: Date().addingTimeInterval(-age))
        return url
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    // MARK: - pruneDirectory

    func testPruneDirectoryRemovesOldestFilesUntilUnderFileCountLimit() throws {
        let dir = makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        // file0 is oldest (3600s ago) … file4 is newest (3360s ago).
        let files = try (0..<5).map { index in
            try writeFile("file\(index)", bytes: 16, age: 3600 - Double(index) * 60, in: dir)
        }

        StickerRenderer.pruneDirectory(dir, maxBytes: 1_000_000, maxFiles: 2)

        XCTAssertFalse(exists(files[0]))
        XCTAssertFalse(exists(files[1]))
        XCTAssertFalse(exists(files[2]))
        XCTAssertTrue(exists(files[3]))
        XCTAssertTrue(exists(files[4]))
    }

    func testPruneDirectoryRemovesOldestFilesUntilUnderByteLimit() throws {
        let dir = makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = try (0..<5).map { index in
            try writeFile("file\(index)", bytes: 100, age: 3600 - Double(index) * 60, in: dir)
        }

        // 500 bytes total -> delete the 3 oldest so 200 <= 250 remains.
        StickerRenderer.pruneDirectory(dir, maxBytes: 250, maxFiles: 10)

        XCTAssertFalse(exists(files[0]))
        XCTAssertFalse(exists(files[1]))
        XCTAssertFalse(exists(files[2]))
        XCTAssertTrue(exists(files[3]))
        XCTAssertTrue(exists(files[4]))
        let remainingBytes = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])
            .compactMap { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
            .reduce(0, +)
        XCTAssertEqual(remainingBytes, 200)
    }

    func testPruneDirectoryKeepsRecentlyWrittenFilesProtected() throws {
        let dir = makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = try writeFile("old", bytes: 100, age: 3600, in: dir)
        let fresh1 = try writeFile("fresh1", bytes: 100, age: 5, in: dir)
        let fresh2 = try writeFile("fresh2", bytes: 100, age: 30, in: dir)

        // Over both limits, but only the old file may be pruned: files written
        // within the last 2 minutes stay protected.
        StickerRenderer.pruneDirectory(dir, maxBytes: 50, maxFiles: 1)

        XCTAssertFalse(exists(old))
        XCTAssertTrue(exists(fresh1))
        XCTAssertTrue(exists(fresh2))
    }

    func testPruneDirectoryNoOpWhenUnderLimits() throws {
        let dir = makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = try (0..<3).map { index in
            try writeFile("file\(index)", bytes: 10, age: 3600 - Double(index) * 60, in: dir)
        }

        StickerRenderer.pruneDirectory(dir, maxBytes: 1_000_000, maxFiles: 10)

        XCTAssertTrue(files.allSatisfy(exists))
    }

    func testPruneDirectoryMissingDirectoryDoesNotCrash() {
        let missing = makeDirectory().appendingPathComponent("does-not-exist", isDirectory: true)
        StickerRenderer.pruneDirectory(missing, maxBytes: 0, maxFiles: 0)
    }

    // MARK: - pruneStaleWorkFiles

    func testPruneStaleWorkFilesRemovesOnlyOldFiles() throws {
        let dir = makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = try writeFile("stale.bin", bytes: 16, age: 48 * 3600, in: dir)
        let fresh = try writeFile("fresh.bin", bytes: 16, age: 60, in: dir)

        StickerRenderer.pruneStaleWorkFiles(dir, olderThan: 24 * 3600)

        XCTAssertFalse(exists(old))
        XCTAssertTrue(exists(fresh))
    }

    // MARK: - Renderer init wiring

    func testRendererInitPrunesOversizedOutputDirectory() throws {
        let cacheDir = makeDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let filesDir = cacheDir.appendingPathComponent("\(StickerRenderer.cacheVersion)/files", isDirectory: true)
        try FileManager.default.createDirectory(at: filesDir, withIntermediateDirectories: true)

        // Default output limit is 200 items; create 205 old entries.
        for index in 0..<205 {
            try writeFile("entry\(index)", bytes: 8, age: 3600 + Double(205 - index) * 10, in: filesDir)
        }

        let key = WeChatCrypto.emoticonKey(seed: "123456789", wxid: "wxid_prune")
        _ = StickerRenderer(key: key, cacheDirectory: cacheDir, ffmpegPath: nil)

        let remaining = try FileManager.default.contentsOfDirectory(atPath: filesDir.path)
        XCTAssertEqual(remaining.count, 200)
        XCTAssertFalse(exists(filesDir.appendingPathComponent("entry0")))
        XCTAssertFalse(exists(filesDir.appendingPathComponent("entry4")))
        XCTAssertTrue(exists(filesDir.appendingPathComponent("entry5")))
        XCTAssertTrue(exists(filesDir.appendingPathComponent("entry204")))
    }
}
