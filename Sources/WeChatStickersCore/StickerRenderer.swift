import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

/// A sticker that has been decrypted and (if needed) converted to a standard
/// image file, ready to be displayed and dragged.
public struct RenderedSticker: Equatable, Sendable {
    public let sticker: Sticker
    /// Plaintext image file (gif/png/jpg/webp) in the app cache.
    public let fileURL: URL
    /// Small static PNG thumbnail (first frame) in the app cache.
    public let thumbnailURL: URL
    public let sourceFormat: StickerFormat
    public let finalFormat: StickerFormat
    public let isAnimated: Bool
    public let pixelWidth: Int
    public let pixelHeight: Int
    /// Number of frames in the final image (>= 1). Used to estimate decoded
    /// memory before hover animation playback.
    public let frameCount: Int
}

public enum StickerRenderError: Error, LocalizedError {
    case cancelled
    case decryptionFailed
    case unsupportedFormat
    case invalidWXGFHeader
    case thumbnailFailed(String)
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled:
            return "已取消"
        case .decryptionFailed:
            return "解密失败（密钥可能不匹配）"
        case .unsupportedFormat:
            return "不支持的图片格式"
        case .invalidWXGFHeader:
            return "wxgf 文件头损坏"
        case .thumbnailFailed(let reason):
            return "生成缩略图失败：\(reason)"
        case .ioFailed(let reason):
            return "读写缓存失败：\(reason)"
        }
    }
}

/// Decrypts WeChat emoticon files, converts `wxgf` to GIF/PNG with ffmpeg, and
/// generates cached thumbnails. All heavy work happens on background queues;
/// completions are delivered on the main queue.
public final class StickerRenderer {
    /// Bump when conversion/cache semantics change to invalidate old outputs.
    public static let cacheVersion = "v2"

    public let key: Data
    public let cacheDirectory: URL
    public let thumbnailMaxPixelSize: Int
    public let converter: WXGFFConverter

    private let versionDirectory: URL
    private let filesDirectory: URL
    private let thumbsDirectory: URL
    private let workDirectory: URL
    private let dragDirectory: URL

    private let stateQueue = DispatchQueue(label: "com.caffrey.WeChatStickers.renderer.state")
    private let operationQueue: OperationQueue

    private var inflight: [String: [(Result<RenderedSticker, Error>) -> Void]] = [:]

    private final class RenderOperation: Operation, @unchecked Sendable {
        let work: (RenderOperation) -> Void
        init(work: @escaping (RenderOperation) -> Void) {
            self.work = work
        }
        override func main() {
            work(self)
        }
    }

    public init(
        key: Data,
        cacheDirectory: URL = AppIdentity.defaultCacheDirectory(),
        ffmpegPath: String? = FFmpegLocator.find(),
        thumbnailMaxPixelSize: Int = 192,
        maxConcurrentOperations: Int = 2,
        converterTimeout: TimeInterval = 30
    ) {
        self.key = key
        self.cacheDirectory = cacheDirectory
        self.thumbnailMaxPixelSize = thumbnailMaxPixelSize
        self.converter = WXGFFConverter(ffmpegPath: ffmpegPath, timeout: converterTimeout)

        self.versionDirectory = cacheDirectory.appendingPathComponent(Self.cacheVersion, isDirectory: true)
        self.filesDirectory = versionDirectory.appendingPathComponent("files", isDirectory: true)
        self.thumbsDirectory = versionDirectory.appendingPathComponent("thumbs", isDirectory: true)
        self.workDirectory = versionDirectory.appendingPathComponent("work", isDirectory: true)
        self.dragDirectory = versionDirectory.appendingPathComponent("drag", isDirectory: true)

        let queue = OperationQueue()
        queue.name = "com.caffrey.WeChatStickers.renderer.work"
        queue.maxConcurrentOperationCount = max(1, maxConcurrentOperations)
        queue.qualityOfService = .userInitiated
        self.operationQueue = queue

        try? FileManager.default.createDirectory(at: filesDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: thumbsDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: dragDirectory, withIntermediateDirectories: true)

        // Prune over-limit caches synchronously before any render starts
        // (this initializer already runs on StickerStore's background queue),
        // avoiding races with cache lookups/images of the first visible tiles.
        Self.pruneDirectory(filesDirectory, maxBytes: 256 * 1024 * 1024, maxFiles: 200)
        Self.pruneDirectory(thumbsDirectory, maxBytes: 24 * 1024 * 1024, maxFiles: 400)
        Self.pruneStaleWorkFiles(workDirectory, olderThan: 24 * 60 * 60)
        Self.pruneStaleWorkFiles(dragDirectory, olderThan: 24 * 60 * 60)
    }

    // MARK: - Cache pruning

    /// Deletes the oldest files in `directory` until both limits are satisfied.
    /// Files modified within the last 2 minutes are protected from pruning.
    /// Internal (not public) so unit tests can exercise the rules directly.
    static func pruneDirectory(_ directory: URL, maxBytes: Int64, maxFiles: Int) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        var entries: [(url: URL, size: Int64, date: Date)] = []
        var totalBytes: Int64 = 0
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true else { continue }
            let size = Int64(values.fileSize ?? 0)
            let date = values.contentModificationDate ?? .distantPast
            entries.append((url, size, date))
            totalBytes += size
        }
        guard totalBytes > maxBytes || entries.count > maxFiles else { return }
        entries.sort { $0.date < $1.date }
        let protectedCutoff = Date().addingTimeInterval(-120)
        var remaining = entries.count
        for entry in entries {
            if totalBytes <= maxBytes && remaining <= maxFiles { break }
            if entry.date > protectedCutoff { continue } // recently written; skip
            if (try? fm.removeItem(at: entry.url)) != nil {
                totalBytes -= entry.size
                remaining -= 1
            }
        }
    }

    /// Deletes files in `directory` whose mtime is older than `interval`.
    static func pruneStaleWorkFiles(_ directory: URL, olderThan interval: TimeInterval) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-interval)
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
                  let date = values.contentModificationDate, date < cutoff else { continue }
            try? fm.removeItem(at: url)
        }
    }

    // MARK: - Public API

    /// Renders a sticker asynchronously (decrypt + convert + thumbnail) and
    /// invokes `completion` on the main queue. Duplicate concurrent requests
    /// for the same sticker are coalesced.
    public func render(sticker: Sticker, completion: @escaping (Result<RenderedSticker, Error>) -> Void) {
        stateQueue.async { [weak self] in
            guard let self else { return }
            if var existing = self.inflight[sticker.id] {
                existing.append(completion)
                self.inflight[sticker.id] = existing
                return
            }
            self.inflight[sticker.id] = [completion]

            let operation = RenderOperation { [weak self] op in
                guard let self else { return }
                let result: Result<RenderedSticker, Error>
                if op.isCancelled {
                    result = .failure(StickerRenderError.cancelled)
                } else {
                    do {
                        let rendered = try self.process(sticker: sticker, isCancelled: { op.isCancelled })
                        if op.isCancelled {
                            result = .failure(StickerRenderError.cancelled)
                        } else {
                            result = .success(rendered)
                        }
                    } catch {
                        result = .failure(error)
                    }
                }
                self.finish(stickerID: sticker.id, result: result)
            }
            self.operationQueue.addOperation(operation)
        }
    }

    /// Cancels queued/in-flight work. Completions of cancelled items receive
    /// `StickerRenderError.cancelled`.
    public func cancelAll() {
        operationQueue.cancelAllOperations()
    }

    /// Synchronous rendering entry point for command-line diagnostics/tests.
    /// Not intended for UI use (blocks the calling thread).
    public func renderSynchronously(sticker: Sticker) throws -> RenderedSticker {
        try process(sticker: sticker, isCancelled: { false })
    }

    /// Synchronous cache lookup for already-rendered items (used by tests and
    /// diagnostics).
    public func cachedRenderedSticker(for sticker: Sticker) -> RenderedSticker? {
        stateQueue.sync {
            (try? resolveFromCache(sticker: sticker))?.rendered
        }
    }

    // MARK: - Drag file URLs

    /// Returns a hard link (or copy) of the rendered file with a
    /// Finder-friendly name such as `微信表情_20261217-181010_6d9a2494.gif`.
    /// Used as the drag pasteboard URL and for "Show in Finder".
    public func dragFileURL(for rendered: RenderedSticker, sticker: Sticker) -> URL {
        let fm = FileManager.default
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let timestamp = formatter.string(from: sticker.modifiedAt)
        let ext = rendered.fileURL.pathExtension
        let filename = "微信表情_\(timestamp)_\(sticker.shortID).\(ext)"
        let destination = dragDirectory.appendingPathComponent(filename)
        if fm.fileExists(atPath: destination.path) {
            return destination
        }
        try? fm.createDirectory(at: dragDirectory, withIntermediateDirectories: true)
        do {
            try fm.linkItem(at: rendered.fileURL, to: destination)
            return destination
        } catch {
            // Cross-volume or link unsupported: fall back to a copy.
        }
        do {
            try fm.copyItem(at: rendered.fileURL, to: destination)
            return destination
        } catch {
            return rendered.fileURL
        }
    }

    // MARK: - Pipeline

    private func finish(stickerID: String, result: Result<RenderedSticker, Error>) {
        stateQueue.async {
            let callbacks = self.inflight.removeValue(forKey: stickerID) ?? []
            guard !callbacks.isEmpty else { return }
            DispatchQueue.main.async {
                for callback in callbacks {
                    callback(result)
                }
            }
        }
    }

    private struct ResolvedCache {
        let rendered: RenderedSticker
        let needsThumbnail: Bool
    }

    private struct HeaderInfo {
        let format: StickerFormat
        let wxgf: WXGFInfo?
    }

    private func process(sticker: Sticker, isCancelled: () -> Bool) throws -> RenderedSticker {
        do {
            return try processPipeline(sticker: sticker, isCancelled: isCancelled)
        } catch {
            Self.logFailure(error, sticker: sticker)
            throw error
        }
    }

    /// Categorized failure logging: distinguishes decryption, wxgf container,
    /// media conversion (ffmpeg), thumbnail and cache IO failures so a missing
    /// sticker can be diagnosed from the unified log.
    private static func logFailure(_ error: Error, sticker: Sticker) {
        let id = sticker.shortID
        if let renderError = error as? StickerRenderError {
            switch renderError {
            case .cancelled:
                StickerLog.render.debug("render cancelled id=\(id, privacy: .public)")
            case .decryptionFailed:
                StickerLog.render.error("render failed id=\(id, privacy: .public) stage=decrypt: \(renderError.localizedDescription, privacy: .public)")
            case .unsupportedFormat:
                StickerLog.render.error("render failed id=\(id, privacy: .public) stage=sniff: \(renderError.localizedDescription, privacy: .public)")
            case .invalidWXGFHeader:
                StickerLog.render.error("render failed id=\(id, privacy: .public) stage=wxgf-header: \(renderError.localizedDescription, privacy: .public)")
            case .thumbnailFailed:
                StickerLog.render.error("render failed id=\(id, privacy: .public) stage=thumbnail: \(renderError.localizedDescription, privacy: .public)")
            case .ioFailed:
                StickerLog.render.error("render failed id=\(id, privacy: .public) stage=cache-io: \(renderError.localizedDescription, privacy: .public)")
            }
        } else if let wxgfError = error as? WXGFError {
            StickerLog.render.error("render failed id=\(id, privacy: .public) stage=wxgf-container: \(wxgfError.localizedDescription, privacy: .public)")
        } else if let ffmpegError = error as? FFmpegError {
            StickerLog.render.error("render failed id=\(id, privacy: .public) stage=ffmpeg: \(ffmpegError.localizedDescription, privacy: .public)")
        } else {
            StickerLog.render.error("render failed id=\(id, privacy: .public) stage=unknown: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func processPipeline(sticker: Sticker, isCancelled: () -> Bool) throws -> RenderedSticker {
        try ensureNotCancelled(isCancelled)
        let cacheKey = self.cacheKey(for: sticker)

        // 1. Sniff the format by decrypting only the first AES block.
        let headerInfo = try sniffHeader(sticker: sticker)
        let wxgfInfo: WXGFInfo?
        switch headerInfo.format {
        case .wxgf:
            guard let info = headerInfo.wxgf else { throw StickerRenderError.invalidWXGFHeader }
            wxgfInfo = info
        case .gif, .png, .jpeg, .webp:
            wxgfInfo = nil
        case .unknown:
            throw StickerRenderError.unsupportedFormat
        }

        try ensureNotCancelled(isCancelled)

        // 2. If both final file and thumbnail already exist, return quickly.
        if let resolved = try resolveFromCache(sticker: sticker, header: headerInfo) {
            StickerLog.render.debug("render cache hit id=\(sticker.shortID, privacy: .public) format=\(headerInfo.format.rawValue, privacy: .public)")
            if !resolved.needsThumbnail {
                return resolved.rendered
            }
            // Final file exists but thumbnail is missing.
            try ensureNotCancelled(isCancelled)
            let thumb = try makeThumbnailIfNeeded(fileURL: resolved.rendered.fileURL, cacheKey: cacheKey)
            return RenderedSticker(
                sticker: sticker,
                fileURL: resolved.rendered.fileURL,
                thumbnailURL: thumb,
                sourceFormat: resolved.rendered.sourceFormat,
                finalFormat: resolved.rendered.finalFormat,
                isAnimated: resolved.rendered.isAnimated,
                pixelWidth: resolved.rendered.pixelWidth,
                pixelHeight: resolved.rendered.pixelHeight,
                frameCount: resolved.rendered.frameCount
            )
        }

        // 3. Full decrypt.
        let ciphertext: Data
        do {
            ciphertext = try Data(contentsOf: sticker.sourceURL)
        } catch {
            throw StickerRenderError.ioFailed(error.localizedDescription)
        }
        guard let plaintext = WeChatCrypto.aes128CBCDecrypt(ciphertext, key: key) else {
            throw StickerRenderError.decryptionFailed
        }
        let detected = StickerFormatDetector.detect(plaintext)
        guard detected == headerInfo.format else {
            throw StickerRenderError.unsupportedFormat
        }

        try ensureNotCancelled(isCancelled)

        // 4. Materialize a plaintext displayable file.
        let fileURL: URL
        let finalFormat: StickerFormat
        let isAnimated: Bool
        switch detected {
        case .wxgf:
            guard let info = wxgfInfo else { throw StickerRenderError.invalidWXGFHeader }
            let tempBase = workDirectory.appendingPathComponent("\(cacheKey)-\(UUID().uuidString)")
            let result = try converter.convert(wxgfData: plaintext, info: info, outputURL: tempBase)
            try ensureNotCancelled(isCancelled)
            let destination = filesDirectory
                .appendingPathComponent(cacheKey)
                .appendingPathExtension(result.format.fileExtension)
            try installFile(from: result.outputURL, to: destination)
            fileURL = destination
            finalFormat = result.format
            isAnimated = result.isAnimated
        case .gif, .png, .jpeg, .webp:
            let destination = filesDirectory
                .appendingPathComponent(cacheKey)
                .appendingPathExtension(detected.fileExtension)
            try writeAtomically(plaintext, to: destination)
            fileURL = destination
            finalFormat = detected
            isAnimated = (detected == .gif)
        case .unknown:
            throw StickerRenderError.unsupportedFormat
        }

        try ensureNotCancelled(isCancelled)

        // 5. Thumbnail.
        let thumbnailURL = try makeThumbnailIfNeeded(fileURL: fileURL, cacheKey: cacheKey)

        let dims = wxgfInfo.map { (max(0, $0.width), max(0, $0.height)) } ?? Self.imageDimensions(of: fileURL) ?? (0, 0)
        let frameCount = wxgfInfo.map { max(1, $0.frameCount) } ?? Self.imageFrameCount(of: fileURL)
        StickerLog.render.debug("rendered id=\(sticker.shortID, privacy: .public) \(detected.rawValue, privacy: .public)->\(finalFormat.rawValue, privacy: .public) \(isAnimated ? "animated" : "static", privacy: .public) dims=\(dims.0)x\(dims.1) frames=\(frameCount)")

        return RenderedSticker(
            sticker: sticker,
            fileURL: fileURL,
            thumbnailURL: thumbnailURL,
            sourceFormat: detected,
            finalFormat: finalFormat,
            isAnimated: isAnimated,
            pixelWidth: dims.0,
            pixelHeight: dims.1,
            frameCount: frameCount
        )
    }

    private func ensureNotCancelled(_ isCancelled: () -> Bool) throws {
        if isCancelled() {
            throw StickerRenderError.cancelled
        }
    }

    private func sniffHeader(sticker: Sticker) throws -> HeaderInfo {
        let prefix: Data
        do {
            let handle = try FileHandle(forReadingFrom: sticker.sourceURL)
            defer { try? handle.close() }
            // The wxgf header can be up to ~21 bytes, so read two to four AES
            // blocks and decrypt them without removing padding.
            let raw = try handle.read(upToCount: 64) ?? Data()
            let blockAlignedCount = raw.count - (raw.count % 16)
            prefix = blockAlignedCount > 0 ? Data(raw.prefix(blockAlignedCount)) : Data()
        } catch {
            throw StickerRenderError.ioFailed(error.localizedDescription)
        }
        guard let header = WeChatCrypto.aes128CBCDecryptPrefixNoPadding(prefix, key: key) else {
            throw StickerRenderError.decryptionFailed
        }
        let format = StickerFormatDetector.detect(header)
        let wxgf = format == .wxgf ? WXGFInfo(data: header) : nil
        return HeaderInfo(format: format, wxgf: wxgf)
    }

    private func resolveFromCache(sticker: Sticker, header: HeaderInfo? = nil) throws -> ResolvedCache? {
        let info = try header ?? sniffHeader(sticker: sticker)
        let fm = FileManager.default
        let cacheKey = self.cacheKey(for: sticker)

        func candidateURLs() -> [(URL, StickerFormat, Bool)] {
            switch info.format {
            case .wxgf:
                guard let wxgf = info.wxgf else { return [] }
                if wxgf.isAnimated {
                    return [
                        (filesDirectory.appendingPathComponent(cacheKey).appendingPathExtension("gif"), .gif, true)
                    ]
                } else {
                    return [
                        (filesDirectory.appendingPathComponent(cacheKey).appendingPathExtension("png"), .png, false)
                    ]
                }
            case .gif:
                return [(filesDirectory.appendingPathComponent(cacheKey).appendingPathExtension("gif"), .gif, true)]
            case .png:
                return [(filesDirectory.appendingPathComponent(cacheKey).appendingPathExtension("png"), .png, false)]
            case .jpeg:
                return [(filesDirectory.appendingPathComponent(cacheKey).appendingPathExtension("jpg"), .jpeg, false)]
            case .webp:
                return [(filesDirectory.appendingPathComponent(cacheKey).appendingPathExtension("webp"), .webp, false)]
            case .unknown:
                return []
            }
        }

        guard let (fileURL, finalFormat, isAnimated) = candidateURLs().first(where: { fm.fileExists(atPath: $0.0.path) }) else {
            return nil
        }
        let thumbURL = thumbnailURL(for: cacheKey)
        let needsThumbnail = !fm.fileExists(atPath: thumbURL.path)
        let dims: (Int, Int)
        if let wxgf = info.wxgf {
            dims = (max(0, wxgf.width), max(0, wxgf.height))
        } else {
            dims = Self.imageDimensions(of: fileURL) ?? (0, 0)
        }
        let frameCount = info.wxgf.map { max(1, $0.frameCount) } ?? Self.imageFrameCount(of: fileURL)
        let rendered = RenderedSticker(
            sticker: sticker,
            fileURL: fileURL,
            thumbnailURL: thumbURL,
            sourceFormat: info.format,
            finalFormat: finalFormat,
            isAnimated: isAnimated,
            pixelWidth: dims.0,
            pixelHeight: dims.1,
            frameCount: frameCount
        )
        return ResolvedCache(rendered: rendered, needsThumbnail: needsThumbnail)
    }

    /// Cache file key: logical sticker ID plus source fingerprint so that a
    /// changed variant of the same ID (e.g. an older cache month encoding vs a
    /// newer wxgf) never reuses stale converted output.
    private func cacheKey(for sticker: Sticker) -> String {
        let millis = Int64((sticker.modifiedAt.timeIntervalSince1970 * 1000).rounded())
        return "\(sticker.id)-\(millis)-\(sticker.fileSize)"
    }

    private func thumbnailURL(for cacheKey: String) -> URL {
        thumbsDirectory.appendingPathComponent("\(cacheKey)_\(thumbnailMaxPixelSize).png")
    }

    private func makeThumbnailIfNeeded(fileURL: URL, cacheKey: String) throws -> URL {
        let destination = thumbnailURL(for: cacheKey)
        if FileManager.default.fileExists(atPath: destination.path) {
            return destination
        }
        let tempURL = workDirectory.appendingPathComponent("thumb-\(UUID().uuidString).png")
        do {
            try Self.writeThumbnail(from: fileURL, to: tempURL, maxPixelSize: thumbnailMaxPixelSize)
            try installFile(from: tempURL, to: destination)
            return destination
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            if let renderError = error as? StickerRenderError {
                throw renderError
            }
            throw StickerRenderError.thumbnailFailed(error.localizedDescription)
        }
    }

    // MARK: - File helpers

    private func installFile(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) {
            _ = try? fm.removeItem(at: destination)
        }
        do {
            try fm.moveItem(at: source, to: destination)
        } catch {
            // Cross-volume fallback.
            do {
                try fm.copyItem(at: source, to: destination)
                try? fm.removeItem(at: source)
            } catch {
                throw StickerRenderError.ioFailed(error.localizedDescription)
            }
        }
    }

    private func writeAtomically(_ data: Data, to destination: URL) throws {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: destination, options: .atomic)
        } catch {
            throw StickerRenderError.ioFailed(error.localizedDescription)
        }
    }

    // MARK: - ImageIO helpers

    private static func writeThumbnail(from sourceURL: URL, to destinationURL: URL, maxPixelSize: Int) throws {
        guard let source = CGImageSourceCreateWithURL(
            sourceURL as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ) else {
            throw StickerRenderError.thumbnailFailed("无法读取图片")
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw StickerRenderError.thumbnailFailed("无法解码缩略图")
        }
        guard let destination = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw StickerRenderError.thumbnailFailed("无法创建缩略图文件")
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw StickerRenderError.thumbnailFailed("写入缩略图失败")
        }
    }

    public static func imageDimensions(of url: URL) -> (Int, Int)? {
        guard let source = CGImageSourceCreateWithURL(
            url as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ) else { return nil }
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return nil
        }
        let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        if width > 0 || height > 0 {
            return (width, height)
        }
        return nil
    }

    /// Number of frames reported by ImageIO (>= 1). Reads only image metadata.
    public static func imageFrameCount(of url: URL) -> Int {
        guard let source = CGImageSourceCreateWithURL(
            url as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ) else { return 1 }
        return max(1, CGImageSourceGetCount(source))
    }
}
