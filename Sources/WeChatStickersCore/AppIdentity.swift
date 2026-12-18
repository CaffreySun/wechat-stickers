import Foundation

public enum AppIdentity {
    public static let bundleIdentifier = "com.caffrey.WeChatStickers"
    public static let appName = "微信表情"
    public static let fallbackVersion = "1.0.0"
    public static let fallbackBuild = "1"
    public static let executableName = "WeChatStickers"
    public static let appBundleName = "微信表情.app"
    public static let defaultsSuiteName = bundleIdentifier

    /// Marketing version (CFBundleShortVersionString), falling back to the
    /// compile-time constant when running outside an app bundle.
    public static var version: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? fallbackVersion
    }

    /// Build number (CFBundleVersion).
    public static var build: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? fallbackBuild
    }

    /// Root directory for derived plaintext files and thumbnails.
    public static func defaultCacheDirectory() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches", isDirectory: true)
        return base.appendingPathComponent(bundleIdentifier, isDirectory: true)
    }

    /// Directory for on-disk persisted settings such as the discovered seed.
    public static func defaultSupportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent(bundleIdentifier, isDirectory: true)
    }
}
