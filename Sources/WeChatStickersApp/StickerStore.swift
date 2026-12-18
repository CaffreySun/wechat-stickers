import Foundation
import WeChatStickersCore

struct StickerStoreConfig {
    var xwechatRoot: URL
    var supportDirectory: URL
    var cacheDirectory: URL
    var allowSlowScan: Bool

    static func standard() -> StickerStoreConfig {
        let env = ProcessInfo.processInfo.environment
        let root = env["WECHAT_STICKERS_XWECHAT_ROOT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? WeChatDiscovery.defaultXWeChatFilesRoot()
        let support = env["WECHAT_STICKERS_SUPPORT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? AppIdentity.defaultSupportDirectory()
        let cache = env["WECHAT_STICKERS_CACHE_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? AppIdentity.defaultCacheDirectory()
        let allowSlow = env["WECHAT_STICKERS_ALLOW_SLOW_SCAN"] != "0"
        return StickerStoreConfig(xwechatRoot: root, supportDirectory: support, cacheDirectory: cache, allowSlowScan: allowSlow)
    }
}

final class StickerStore {
    struct Snapshot {
        let account: WeChatAccount
        let stickers: [Sticker]
        /// Logical IDs present in `business/emoticon/Persist` (the persisted
        /// sticker set shown in the "已保存" tab).
        let persistedIDs: Set<String>
        let cacheFileCount: Int
        let persistFileCount: Int
        let renderer: StickerRenderer
        let seedSource: String
    }

    enum Failure: Error {
        case noAccount(URL)
        case permissionDenied(URL)
        case seedNotFound(WeChatAccount)
        case noStickerFiles(WeChatAccount)
        case other(String)

        var title: String {
            switch self {
            case .noAccount: return "没有找到微信表情"
            case .permissionDenied: return "需要访问微信数据权限"
            case .seedNotFound: return "无法获取解密密钥"
            case .noStickerFiles: return "微信里还没有表情包"
            case .other: return "读取微信表情失败"
            }
        }

        var detail: String {
            switch self {
            case .noAccount(let root):
                return "未在 \(root.path) 找到微信账号数据。请确认已安装并登录过微信 4.x。"
            case .permissionDenied:
                return "请在系统弹窗“访问其他 App 的数据”中点“允许”。\n若误点拒绝：退出本应用，在终端执行\ntccutil reset SystemPolicyAppData com.caffrey.WeChatStickers\n后重新打开；也可在“完全磁盘访问权限”中允许本应用后重试。"
            case .seedNotFound:
                return "无法从微信数据中自动找到表情解密密钥。请先打开微信并查看几个表情，然后点击重试。"
            case .noStickerFiles:
                return "微信数据目录里没有找到最近收到的表情包。在聊天中接收或使用表情后会自动出现。"
            case .other(let message):
                return message
            }
        }

        var isPermissionDenied: Bool {
            if case .permissionDenied = self { return true }
            return false
        }
    }

    enum State {
        case ready(Snapshot)
        case failure(Failure)
    }

    let config: StickerStoreConfig
    private let queue = DispatchQueue(label: "com.caffrey.WeChatStickers.store", qos: .userInitiated)
    private var cachedRenderer: StickerRenderer?

    init(config: StickerStoreConfig = .standard()) {
        self.config = config
    }

    func reload(completion: @escaping (State) -> Void) {
        queue.async {
            let state = self.performReload()
            DispatchQueue.main.async {
                completion(state)
            }
        }
    }

    /// Refreshes sticker metadata only, reusing the existing renderer when the
    /// key and cache are unchanged. Logs the outcome for diagnostics.
    private func performReload() -> State {
        let state = loadState()
        switch state {
        case .ready(let snapshot):
            StickerLog.library.info("library ready account=\(snapshot.account.wxid, privacy: .private) cache=\(snapshot.cacheFileCount) persist=\(snapshot.persistFileCount) persistedIDs=\(snapshot.persistedIDs.count) stickers=\(snapshot.stickers.count) seedSource=\(snapshot.seedSource, privacy: .public)")
        case .failure(let failure):
            StickerLog.library.error("library failed title=\(failure.title, privacy: .public) detail=\(failure.detail, privacy: .private)")
        }
        return state
    }

    private func loadState() -> State {
        let fm = FileManager.default
        let root = config.xwechatRoot

        do {
            _ = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        } catch {
            if Self.isPermissionError(error) {
                return .failure(.permissionDenied(root))
            }
            return .failure(.noAccount(root))
        }

        let accounts = WeChatDiscovery.accounts(in: root)
        guard let account = WeChatDiscovery.activeAccount(in: root) ?? accounts.first else {
            return .failure(.noAccount(root))
        }

        do {
            let scan = try StickerLibrary.scan(account: account)
            guard !scan.stickers.isEmpty else {
                return .failure(.noStickerFiles(account))
            }

            guard let seedResult = SeedFinder.resolve(
                account: account,
                supportDirectory: config.supportDirectory,
                allowSlowScan: config.allowSlowScan
            ) else {
                return .failure(.seedNotFound(account))
            }

            let key = WeChatCrypto.emoticonKey(seed: seedResult.seed, wxid: account.wxid)
            if cachedRenderer == nil || cachedRenderer?.key != key {
                cachedRenderer = StickerRenderer(key: key, cacheDirectory: config.cacheDirectory)
            }
            guard let renderer = cachedRenderer else {
                return .failure(.other("无法创建表情渲染器"))
            }

            let snapshot = Snapshot(
                account: account,
                stickers: scan.stickers,
                persistedIDs: scan.persistedIDs,
                cacheFileCount: scan.cacheFileCount,
                persistFileCount: scan.persistFileCount,
                renderer: renderer,
                seedSource: seedResult.source
            )
            return .ready(snapshot)
        } catch let error as StickerLibraryError {
            switch error {
            case .permissionDenied(let url):
                return .failure(.permissionDenied(url))
            case .accountNotFound(let url):
                return .failure(.noAccount(url))
            case .noStickerData(let url):
                return .failure(.noStickerFiles(WeChatAccount(accountDirectory: url, wxid: account.wxid)))
            }
        } catch {
            if Self.isPermissionError(error) {
                return .failure(.permissionDenied(account.accountDirectory))
            }
            return .failure(.other(error.localizedDescription))
        }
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
