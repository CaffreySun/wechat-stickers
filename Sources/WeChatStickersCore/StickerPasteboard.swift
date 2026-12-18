import AppKit

/// Builds drag pasteboard contents equivalent to dragging an image file from
/// Finder. The system automatically synthesizes the legacy flavors
/// (`NSFilenamesPboardType`, `CorePasteboardFlavorType 0x6675726C`,
/// `Apple URL pasteboard type`) from `public.file-url` when writing.
public enum StickerPasteboard {
    public static let fileURLType: NSPasteboard.PasteboardType = .fileURL
    public static let filenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")

    public static func fileURLItem(for url: URL) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: fileURLType)
        return item
    }

    /// Writes the file URL to a pasteboard (used by diagnostics/tests).
    @discardableResult
    public static func write(fileURL: URL, to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.writeObjects([fileURL as NSURL])
    }
}
