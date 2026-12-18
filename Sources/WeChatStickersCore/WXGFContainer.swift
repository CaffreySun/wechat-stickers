import Foundation

public enum WXGFError: Error, LocalizedError, Equatable {
    case truncated
    case badMagic
    case badHeaderLength
    case unsupportedVersion(Int)
    case badSize
    case invalidAtom(String)
    case unsupportedFeature(String)
    case invalidFrame(String)

    public var errorDescription: String? {
        switch self {
        case .truncated:
            return "wxgf 数据被截断"
        case .badMagic:
            return "wxgf 文件头损坏"
        case .badHeaderLength:
            return "wxgf 头部长度无效"
        case .unsupportedVersion(let version):
            return "不支持的 wxgf 版本 \(version)"
        case .badSize:
            return "wxgf 尺寸无效"
        case .invalidAtom(let detail):
            return "wxgf atoms 数据无效：\(detail)"
        case .unsupportedFeature(let detail):
            return "暂不支持的 wxgf 特性：\(detail)"
        case .invalidFrame(let detail):
            return "wxgf 帧数据无效：\(detail)"
        }
    }
}

/// Parsed wxgf header. Note: byte 4 is the header length (H), and the real
/// version is the u16 at bytes 5..6 (0, 1 or >=2).
public struct WXGFHeader: Equatable, Sendable {
    public let headerLength: Int
    public let version: Int
    public let width: Int
    public let height: Int
    public let frameCount: Int
    public let progressive: Bool
    public let loopCount: Int
    public let hasAlpha: Bool
    public let fixedDuration: Bool
    public let fixedDisposal: Bool
    public let paletteLength: Int
    public let durationRaw: Int?
    public let disposal: Int?
}

public struct WXGFFrame: Equatable, Sendable {
    /// Clamped frame duration in milliseconds (fallback 100ms for 0, max 10s).
    public let durationMilliseconds: Int
    public let colorRange: Range<Int>
}

public struct ParsedWXGF: Equatable, Sendable {
    public let header: WXGFHeader
    public let frames: [WXGFFrame]
    /// Concatenated HEVC Annex-B color payloads of all frames (alpha ignored).
    public let hevcStream: Data

    public var isAnimated: Bool { header.frameCount > 1 }
    public var frameDurationsMilliseconds: [Int] { frames.map(\.durationMilliseconds) }
}

/// Full parser for WeChat's `wxgf` container (a HEVC payload split into
/// per-frame color chunks, optionally with alpha chunks, palettes and atoms).
public enum WXGFContainer {
    // MARK: - Bit reader (MSB first)

    private struct BitReader {
        let bytes: [UInt8]
        var bit: Int

        init(_ bytes: [UInt8], bit: Int) {
            self.bytes = bytes
            self.bit = bit
        }

        mutating func read(_ count: Int) throws -> Int {
            guard count >= 0, count <= 32 else { throw WXGFError.truncated }
            var value = 0
            for _ in 0..<count {
                let byteIndex = bit >> 3
                guard byteIndex < bytes.count else { throw WXGFError.truncated }
                let bitInByte = bit & 7
                let bitValue = (Int(bytes[byteIndex]) >> (7 - bitInByte)) & 1
                value = (value << 1) | bitValue
                bit += 1
            }
            return value
        }
    }

    // MARK: - Header

    public static func parseHeader(_ data: Data) throws -> WXGFHeader {
        let bytes = [UInt8](data)
        guard bytes.count >= 15 else { throw WXGFError.truncated }
        guard bytes[0] == 0x77, bytes[1] == 0x78, bytes[2] == 0x67, bytes[3] == 0x66 else {
            throw WXGFError.badMagic
        }
        let headerLength = Int(bytes[4])
        guard headerLength >= 15, headerLength <= bytes.count else {
            throw WXGFError.badHeaderLength
        }
        let headerBytes = Array(bytes[0..<headerLength])
        var reader = BitReader(headerBytes, bit: 5 * 8)

        let version = try reader.read(16)
        guard version <= 5 else { throw WXGFError.unsupportedVersion(version) }
        let width = try reader.read(16)
        let height = try reader.read(16)
        guard width > 0, height > 0, width <= 4096, height <= 4096, width * height <= 16_777_216 else {
            throw WXGFError.badSize
        }
        let frameCount = try reader.read(16) + 1

        let progressive: Bool
        if version == 0 {
            progressive = false
        } else if version == 1 {
            progressive = true
        } else {
            progressive = try reader.read(8) >= 1
        }
        let loopCount = try reader.read(16)

        let hasAlpha = try reader.read(1) == 1
        if hasAlpha {
            _ = try reader.read(7) // alpha_type
        }
        let fixedDuration = try reader.read(1) == 1
        let durationRaw: Int? = fixedDuration ? try reader.read(16) : nil
        let fixedDisposal = try reader.read(1) == 1
        let disposal: Int? = fixedDisposal ? try reader.read(2) : nil
        let hasPalette = try reader.read(1) == 1
        let paletteLength: Int
        if hasPalette {
            let exponent = try reader.read(4)
            paletteLength = 3 << exponent
        } else {
            paletteLength = 0
        }

        return WXGFHeader(
            headerLength: headerLength,
            version: version,
            width: width,
            height: height,
            frameCount: frameCount,
            progressive: progressive,
            loopCount: loopCount,
            hasAlpha: hasAlpha,
            fixedDuration: fixedDuration,
            fixedDisposal: fixedDisposal,
            paletteLength: paletteLength,
            durationRaw: durationRaw,
            disposal: disposal
        )
    }

    // MARK: - Full container

    public static func parse(_ data: Data) throws -> ParsedWXGF {
        let bytes = [UInt8](data)
        let header = try parseHeader(data)
        var cursor = header.headerLength

        func readU8() throws -> Int {
            guard cursor < bytes.count else { throw WXGFError.truncated }
            let value = Int(bytes[cursor])
            cursor += 1
            return value
        }

        func readU16() throws -> Int {
            guard cursor + 2 <= bytes.count else { throw WXGFError.truncated }
            let value = (Int(bytes[cursor]) << 8) | Int(bytes[cursor + 1])
            cursor += 2
            return value
        }

        func readU32() throws -> Int {
            guard cursor + 4 <= bytes.count else { throw WXGFError.truncated }
            let value = (Int(bytes[cursor]) << 24) | (Int(bytes[cursor + 1]) << 16)
                | (Int(bytes[cursor + 2]) << 8) | Int(bytes[cursor + 3])
            cursor += 4
            return value
        }

        func skip(_ count: Int) throws {
            guard count >= 0, cursor + count <= bytes.count else { throw WXGFError.truncated }
            cursor += count
        }

        // Version >= 2: atoms before the first frame record.
        if header.version >= 2 {
            var atomCount = 0
            while true {
                guard cursor < bytes.count else { throw WXGFError.truncated }
                let first = Int(bytes[cursor])
                if first == 0 { break }
                cursor += 1
                atomCount += 1
                guard atomCount <= 256 else { throw WXGFError.invalidAtom("too many atoms") }
                let atomID: Int
                if first == 0xFF {
                    atomID = try readU16()
                } else {
                    atomID = first
                }
                let atomVersion = try readU8()
                guard atomVersion <= 5 else { throw WXGFError.invalidAtom("atom version \(atomVersion)") }
                let tag = try readU8()
                let length: Int
                switch tag {
                case 0:
                    length = try readU16()
                case 1:
                    let raw = try readU32()
                    // Interpreted as signed 32-bit big-endian length.
                    guard raw < 0x8000_0000 else { throw WXGFError.invalidAtom("negative atom length") }
                    length = raw
                default:
                    length = tag
                }
                let start = cursor
                try skip(length)
                if atomID == 2 || atomID == 11 {
                    throw WXGFError.unsupportedFeature("grid tiling (atom \(atomID))")
                }
                if atomID == 7 { throw WXGFError.invalidAtom("atom 7") }
                if atomID == 9, length > 0, bytes[start] != 0 {
                    throw WXGFError.unsupportedFeature("VVC (atom 9)")
                }
            }
        } else {
            // Versions 0/1 may carry a leading palette before frame records.
            try skip(header.paletteLength)
        }

        var frames: [WXGFFrame] = []
        frames.reserveCapacity(header.frameCount)
        var hevcStream = Data()
        hevcStream.reserveCapacity(max(0, bytes.count - header.headerLength))

        for frameIndex in 0..<header.frameCount {
            var durationRaw: Int?
            if header.version >= 2 {
                let b0 = try readU8()
                let b1 = try readU8()
                let b2 = try readU8()
                guard b0 == 0, b1 <= 5, b2 <= 3 else {
                    throw WXGFError.invalidFrame("frame header \(b0),\(b1),\(b2) at frame \(frameIndex)")
                }
                let selector = try readU16()
                if selector == 0 {
                    try skip(4)
                } else if selector == 1 {
                    try skip(8)
                }
                // Other selector values are ignored per observed samples.
            }
            if header.fixedDuration {
                durationRaw = header.durationRaw
            } else {
                durationRaw = try readU16()
            }
            if !header.fixedDisposal {
                _ = try readU8()
            }
            if header.hasAlpha {
                let alphaLength = try readU32()
                try skip(alphaLength)
            }
            if header.version >= 2 && header.progressive {
                try skip(1)
            }
            let colorLength = try readU32()
            let colorStart = cursor
            try skip(colorLength)
            if colorLength > 0 {
                hevcStream.append(contentsOf: bytes[colorStart..<(colorStart + colorLength)])
            }
            frames.append(WXGFFrame(
                durationMilliseconds: Self.durationMilliseconds(raw: durationRaw, version: header.version),
                colorRange: colorStart..<(colorStart + colorLength)
            ))
        }

        guard !hevcStream.isEmpty else {
            throw WXGFError.invalidFrame("empty HEVC payload")
        }

        return ParsedWXGF(header: header, frames: frames, hevcStream: hevcStream)
    }

    /// Converts a raw header duration to milliseconds: version 0 uses ms,
    /// version >= 2 uses centiseconds (x10). Zero/invalid values fall back to
    /// 100ms; very large values are clamped to 10s.
    static func durationMilliseconds(raw: Int?, version: Int) -> Int {
        guard let raw, raw > 0 else { return 100 }
        let ms = version == 0 ? raw : raw * 10
        return min(max(ms, 10), 10_000)
    }
}
