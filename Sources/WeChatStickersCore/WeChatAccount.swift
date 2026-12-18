import Foundation

/// A WeChat 4.x account directory under `xwechat_files/`.
public struct WeChatAccount: Equatable, Sendable {
    /// e.g. `~/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_abc123def456_6028`
    public let accountDirectory: URL
    /// e.g. `wxid_abc123def456` (without the `_6028` directory suffix)
    public let wxid: String

    public init(accountDirectory: URL, wxid: String) {
        self.accountDirectory = accountDirectory
        self.wxid = wxid
    }

    public var cacheDirectory: URL {
        accountDirectory.appendingPathComponent("cache", isDirectory: true)
    }

    public var emoticonBusinessDirectory: URL {
        accountDirectory.appendingPathComponent("business/emoticon", isDirectory: true)
    }

    /// Persisted stickers (favourites, added sticker packs, ...; one encrypted
    /// file per sticker).
    public var persistDirectory: URL {
        emoticonBusinessDirectory.appendingPathComponent("Persist", isDirectory: true)
    }

    public var persistStoreDirectory: URL {
        emoticonBusinessDirectory.appendingPathComponent("PersistStore", isDirectory: true)
    }

    public var thumbDirectory: URL {
        emoticonBusinessDirectory.appendingPathComponent("Thumb", isDirectory: true)
    }

    /// Directories holding cached recent sticker payloads: `cache/YYYY-MM/Emoticon`.
    public func cacheEmoticonDirectories() -> [URL] {
        let fm = FileManager.default
        guard let months = try? fm.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var result: [URL] = []
        for month in months {
            let emoticon = month.appendingPathComponent("Emoticon", isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: emoticon.path, isDirectory: &isDir), isDir.boolValue {
                result.append(emoticon)
            }
        }
        return result.sorted { $0.path < $1.path }
    }
}

public enum WeChatDiscovery {
    /// Default `xwechat_files` directory inside WeChat's macOS sandbox container.
    public static func defaultXWeChatFilesRoot() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files", isDirectory: true)
    }

    /// Parses `wxid_abc123def456_6028` -> `wxid_abc123def456`.
    public static func wxid(fromAccountDirectoryName name: String) -> String? {
        guard name.hasPrefix("wxid_") else { return nil }
        let parts = name.split(separator: "_", omittingEmptySubsequences: false)
        if parts.count >= 3,
           let suffix = parts.last,
           suffix.count == 4,
           suffix.allSatisfy({ $0.isHexDigit }) {
            return parts.dropLast().joined(separator: "_")
        }
        // Directory name without the 4-char suffix.
        return name
    }

    /// Enumerates readable WeChat account directories under `root`.
    public static func accounts(in root: URL = defaultXWeChatFilesRoot()) -> [WeChatAccount] {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var accounts: [WeChatAccount] = []
        for child in children {
            let name = child.lastPathComponent
            guard name.hasPrefix("wxid_"), let wxid = wxid(fromAccountDirectoryName: name) else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: child.path, isDirectory: &isDir), isDir.boolValue else { continue }
            // Only treat directories with an emoticon business folder or
            // cache folder as real accounts.
            let hasEmoticon = fm.fileExists(atPath: child.appendingPathComponent("business/emoticon").path)
            let hasCache = fm.fileExists(atPath: child.appendingPathComponent("cache").path)
            if hasEmoticon || hasCache {
                accounts.append(WeChatAccount(accountDirectory: child, wxid: wxid))
            }
        }
        return accounts.sorted { $0.accountDirectory.path < $1.accountDirectory.path }
    }

    /// Latest modification date among the account's sticker files (cache and
    /// Persist). File mtimes are used instead of directory mtimes because new
    /// files in existing hashed subdirectories do not update parent directory
    /// mtimes. Only called when multiple accounts exist.
    public static func latestActivity(of account: WeChatAccount) -> Date? {
        let fm = FileManager.default
        var latest: Date?
        func consider(_ date: Date?) {
            guard let date else { return }
            if latest == nil || date > latest! {
                latest = date
            }
        }
        func scan(_ directory: URL) {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else { return }
            consider((try? directory.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate)
            guard let enumerator = fm.enumerator(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in true }
            ) else { return }
            for case let url as URL in enumerator {
                if let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                    consider(date)
                }
            }
        }
        scan(account.persistDirectory)
        for dir in account.cacheEmoticonDirectories() {
            scan(dir)
        }
        return latest
    }

    /// Picks the account with the most recently active sticker files.
    public static func activeAccount(in root: URL = defaultXWeChatFilesRoot()) -> WeChatAccount? {
        let all = accounts(in: root)
        guard all.count > 1 else { return all.first }
        var activity: [String: Date] = [:]
        for account in all {
            activity[account.accountDirectory.path] = latestActivity(of: account) ?? .distantPast
        }
        let sorted = all.sorted { lhs, rhs in
            let l = activity[lhs.accountDirectory.path] ?? .distantPast
            let r = activity[rhs.accountDirectory.path] ?? .distantPast
            if l != r { return l > r }
            // Prefer the account directory touched most recently as a tie-break.
            let lm = (try? lhs.accountDirectory.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rm = (try? rhs.accountDirectory.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lm > rm
        }
        return sorted.first
    }
}
