import Foundation

/// Plaintext format of an emoticon payload (after AES decryption).
public enum StickerFormat: String, Equatable, Sendable {
    case wxgf
    case gif
    case png
    case jpeg
    case webp
    case unknown

    /// File extension used when exporting/displaying this format.
    public var fileExtension: String {
        switch self {
        case .wxgf: return "gif" // default for WeChat's private HEVC container
        case .gif: return "gif"
        case .png: return "png"
        case .jpeg: return "jpg"
        case .webp: return "webp"
        case .unknown: return "dat"
        }
    }

    public var displayName: String {
        switch self {
        case .wxgf: return "微信动图"
        case .gif: return "GIF"
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .webp: return "WebP"
        case .unknown: return "未知"
        }
    }
}

/// Header summary for WeChat's `wxgf` container (a HEVC payload with a
/// WeChat-specific header). See `WXGFHeader` for full fields.
public struct WXGFInfo: Equatable, Sendable {
    public let header: WXGFHeader

    public var version: Int { header.version }
    public var headerLength: Int { header.headerLength }
    public var width: Int { header.width }
    public var height: Int { header.height }
    public var frameCount: Int { header.frameCount }
    public var isAnimated: Bool { header.frameCount > 1 }
    public var convertedFileExtension: String { isAnimated ? "gif" : "png" }

    public init(header: WXGFHeader) {
        self.header = header
    }

    public init?(data: Data) {
        guard let header = try? WXGFContainer.parseHeader(data) else { return nil }
        self.header = header
    }
}

public enum StickerFormatDetector {
    public static func detect(_ data: Data) -> StickerFormat {
        guard !data.isEmpty else { return .unknown }
        return data.withUnsafeBytes { raw -> StickerFormat in
            let bytes = raw.bindMemory(to: UInt8.self)
            return detect(bytes: bytes)
        }
    }

    public static func detect(bytes: UnsafeBufferPointer<UInt8>) -> StickerFormat {
        let count = bytes.count
        guard count >= 4 else { return .unknown }

        // wxgf
        if bytes[0] == 0x77, bytes[1] == 0x78, bytes[2] == 0x67, bytes[3] == 0x66 {
            return .wxgf
        }
        // GIF87a / GIF89a
        if count >= 6,
           bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46,
           bytes[3] == 0x38, (bytes[4] == 0x37 || bytes[4] == 0x39), bytes[5] == 0x61 {
            return .gif
        }
        // PNG
        if count >= 8,
           bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47,
           bytes[4] == 0x0D, bytes[5] == 0x0A, bytes[6] == 0x1A, bytes[7] == 0x0A {
            return .png
        }
        // JPEG
        if count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return .jpeg
        }
        // WebP: "RIFF" .... "WEBP"
        if count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return .webp
        }
        return .unknown
    }

    /// Detects the format from a decrypted header fragment (>= 12 bytes).
    public static func detect(header: Data) -> StickerFormat {
        detect(header)
    }
}
