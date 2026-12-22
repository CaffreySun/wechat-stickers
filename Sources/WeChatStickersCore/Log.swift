import Foundation
import os

/// Categorized unified-logging loggers for diagnostics.
///
/// Stream them with:
///
///     log stream --predicate 'subsystem == "com.caffrey.WeChatStickers"' --level debug
///
/// Categories:
/// - `seed`: seed discovery path, fallbacks and validation failures.
/// - `library`: sticker library scan results and load failures.
/// - `render`: decrypt / wxgf container / ffmpeg / thumbnail failures per sticker.
/// - `watcher`: FSEvents directory watcher start/stop failures.
///
/// Values that identify the user's account (seed/UIN, wxid, file paths) and
/// error details that may embed filesystem paths are logged with
/// `privacy: .private` so they are redacted unless the log profile enables
/// private data.
public enum StickerLog {
    public static let subsystem = AppIdentity.bundleIdentifier
    public static let seed = Logger(subsystem: subsystem, category: "seed")
    public static let library = Logger(subsystem: subsystem, category: "library")
    public static let render = Logger(subsystem: subsystem, category: "render")
    public static let watcher = Logger(subsystem: subsystem, category: "watcher")
}
