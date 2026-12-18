import Foundation

/// Where an encrypted sticker payload was found.
public enum StickerSource: String, Equatable, Sendable {
    case cache
    case persisted
}

/// A single sticker, identified by the encrypted file's logical name (32-char
/// hex ID used by WeChat; for non-wxgf files this equals the plaintext MD5).
public struct Sticker: Hashable, Sendable {
    /// 32-char lowercase hex logical ID.
    public let id: String
    /// Encrypted file that will be decrypted when rendering/dragging.
    public let sourceURL: URL
    /// Whether `sourceURL` comes from the transient cache or the persisted set.
    public let source: StickerSource
    /// Most recent modification date across all copies of this sticker.
    public let modifiedAt: Date
    /// Size of the encrypted file in bytes.
    public let fileSize: Int

    public init(id: String, sourceURL: URL, source: StickerSource, modifiedAt: Date, fileSize: Int) {
        self.id = id
        self.sourceURL = sourceURL
        self.source = source
        self.modifiedAt = modifiedAt
        self.fileSize = fileSize
    }

    /// Short id used in diagnostics.
    public var shortID: String {
        String(id.prefix(8))
    }
}

/// Default recency window for the sticker list: only stickers received within
/// the last few days are shown initially, keeping rendering and disk usage
/// small. Older stickers stay available on demand ("加载更早").
public enum StickerRecency {
    /// Default recent window: 3 days.
    public static let defaultWindow: TimeInterval = 3 * 24 * 60 * 60

    /// Number of leading stickers (array sorted newest first) whose
    /// modification date is within `window` of `now`.
    public static func recentCount(
        in stickersSortedNewestFirst: [Sticker],
        now: Date = Date(),
        window: TimeInterval = defaultWindow
    ) -> Int {
        let cutoff = now.addingTimeInterval(-window)
        var count = 0
        for sticker in stickersSortedNewestFirst {
            if sticker.modifiedAt >= cutoff {
                count += 1
            } else {
                break // newest-first order: once older, all following are older
            }
        }
        return count
    }
}

public enum StickerLibraryError: Error, LocalizedError, Equatable {
    case accountNotFound(URL)
    case permissionDenied(URL)
    case noStickerData(URL)

    public var errorDescription: String? {
        switch self {
        case .accountNotFound(let url):
            return "找不到微信账号数据目录：\(url.path)"
        case .permissionDenied(let url):
            return "没有权限读取微信数据：\(url.path)"
        case .noStickerData(let url):
            return "没有在微信目录中找到表情数据：\(url.path)"
        }
    }
}

public struct StickerScanResult: Equatable, Sendable {
    /// All unique stickers found in `cache/*/Emoticon` and
    /// `business/emoticon/Persist` (persisted stickers: favourites, added
    /// sticker packs, ...). For each logical ID the occurrence with the
    /// newest modification date wins. Sorted newest first; ties broken by ID
    /// ascending.
    public let stickers: [Sticker]
    /// Number of encrypted files found in `cache/*/Emoticon` (excluding .thumb).
    public let cacheFileCount: Int
    /// Number of encrypted files found in `business/emoticon/Persist`.
    public let persistFileCount: Int
    /// Unique logical IDs present in Persist (diagnostics only).
    public let persistedIDs: Set<String>

    public init(stickers: [Sticker], cacheFileCount: Int, persistFileCount: Int, persistedIDs: Set<String> = []) {
        self.stickers = stickers
        self.cacheFileCount = cacheFileCount
        self.persistFileCount = persistFileCount
        self.persistedIDs = persistedIDs
    }
}

/// Scans WeChat's encrypted emoticon storage and builds the sticker list:
///
/// - `cache/YYYY-MM/Emoticon/<xx>/<id>` holds recently received/used stickers.
/// - `business/emoticon/Persist/<xx>/<id>` holds persisted stickers (WeChat
///   stores both favourites and added sticker packs here; which is which is
///   only recorded in the encrypted `emoticon.db`). They are included too:
///   WeChat touches/copies a persisted sticker when it is sent again, so its
///   mtime reflects the latest use and must not be hidden.
/// - `.thumb` files are encrypted thumbnails and are ignored.
///
/// Multiple occurrences of the same logical ID (across cache months and/or
/// Persist) are merged keeping the newest modification date and its file.
/// On an exact mtime tie the cache copy is preferred.
public enum StickerLibrary {
    public static func isStickerFileName(_ name: String) -> Bool {
        guard name.count == 32 else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) || // 0-9
            (scalar.value >= 97 && scalar.value <= 102) || // a-f
            (scalar.value >= 65 && scalar.value <= 70) // A-F
        }
    }

    public static func scan(account: WeChatAccount) throws -> StickerScanResult {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: account.accountDirectory.path, isDirectory: &isDir), isDir.boolValue else {
            throw StickerLibraryError.accountNotFound(account.accountDirectory)
        }

        // Probe top-level readability so TCC denials surface as a clear error.
        do {
            _ = try fm.contentsOfDirectory(
                at: account.accountDirectory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
        } catch {
            if isPermissionError(error) {
                throw StickerLibraryError.permissionDenied(account.accountDirectory)
            }
            throw error
        }

        struct Entry {
            let url: URL
            let modifiedAt: Date
            let fileSize: Int
            var source: StickerSource
        }

        let cacheDirectories = account.cacheEmoticonDirectories()
        let sawStickerDirectory = !cacheDirectories.isEmpty || fm.fileExists(atPath: account.persistDirectory.path)
        var permissionDeniedURL: URL?

        func enumerateStickerFiles(in directory: URL, _ body: (_ id: String, _ url: URL, _ mtime: Date, _ size: Int) -> Void) {
            var existsDir: ObjCBool = false
            guard fm.fileExists(atPath: directory.path, isDirectory: &existsDir), existsDir.boolValue else { return }
            guard let enumerator = fm.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { url, error in
                    if isPermissionError(error), permissionDeniedURL == nil {
                        permissionDeniedURL = url
                    }
                    return true
                }
            ) else { return }

            for case let url as URL in enumerator {
                let name = url.lastPathComponent
                guard isStickerFileName(name) else { continue }
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                      values.isRegularFile == true else { continue }
                body(name.lowercased(), url, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
            }
        }

        // 1. Persisted stickers (favourites + added packs), merging duplicates by newest mtime.
        var persistedIDs = Set<String>()
        var persistFileCount = 0
        var persistentEntries: [String: Entry] = [:]
        enumerateStickerFiles(in: account.persistDirectory) { id, url, mtime, size in
            persistedIDs.insert(id)
            persistFileCount += 1
            if let existing = persistentEntries[id] {
                let isNewer = mtime > existing.modifiedAt
                let isSameTimeEarlierPath = mtime == existing.modifiedAt && url.path < existing.url.path
                if isNewer || isSameTimeEarlierPath {
                    persistentEntries[id] = Entry(url: url, modifiedAt: mtime, fileSize: size, source: .persisted)
                }
            } else {
                persistentEntries[id] = Entry(url: url, modifiedAt: mtime, fileSize: size, source: .persisted)
            }
        }

        // 2. Cache stickers, merging duplicate occurrences by newest mtime.
        var cacheFileCount = 0
        var entries: [String: Entry] = [:]
        for dir in cacheDirectories {
            enumerateStickerFiles(in: dir) { id, url, mtime, size in
                cacheFileCount += 1
                if let existing = entries[id] {
                    let isNewer = mtime > existing.modifiedAt
                    let isSameTimeEarlierPath = mtime == existing.modifiedAt && url.path < existing.url.path
                    if isNewer || isSameTimeEarlierPath {
                        entries[id] = Entry(url: url, modifiedAt: mtime, fileSize: size, source: .cache)
                    }
                } else {
                    entries[id] = Entry(url: url, modifiedAt: mtime, fileSize: size, source: .cache)
                }
            }
        }

        // 3. Merge Persist copies: a persisted sticker that was re-sent/used
        // again has a fresh mtime and must show up at the top just like a
        // cached sticker. On equal mtimes keep the cache copy (source of
        // recently used stickers).
        for (id, persistEntry) in persistentEntries {
            if let existing = entries[id] {
                if persistEntry.modifiedAt > existing.modifiedAt {
                    entries[id] = persistEntry
                }
            } else {
                entries[id] = persistEntry
            }
        }

        if let denied = permissionDeniedURL, entries.isEmpty, persistedIDs.isEmpty {
            throw StickerLibraryError.permissionDenied(denied)
        }
        if !sawStickerDirectory {
            throw StickerLibraryError.noStickerData(account.accountDirectory)
        }

        let stickers: [Sticker] = entries
            .map { id, entry in
                Sticker(
                    id: id,
                    sourceURL: entry.url,
                    source: entry.source,
                    modifiedAt: entry.modifiedAt,
                    fileSize: entry.fileSize
                )
            }
            .sorted { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt {
                return lhs.modifiedAt > rhs.modifiedAt
            }
            return lhs.id < rhs.id
        }

        return StickerScanResult(
            stickers: stickers,
            cacheFileCount: cacheFileCount,
            persistFileCount: persistFileCount,
            persistedIDs: persistedIDs
        )
    }

    private static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain,
           ns.code == NSFileReadNoPermissionError || ns.code == NSFileWriteNoPermissionError {
            return true
        }
        if ns.domain == NSPOSIXErrorDomain,
           ns.code == Int(EACCES) || ns.code == Int(EPERM) {
            return true
        }
        return false
    }
}
