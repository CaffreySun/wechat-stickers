import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import WeChatStickersCore

enum TestSupport {
    static func tempDirectory(_ prefix: String = "WeChatStickersTests") -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func hexID(_ byte: UInt8) -> String {
        String(repeating: String(format: "%02x", byte), count: 16)
    }

    static func write(_ data: Data, to url: URL, mtime: Date? = nil) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        if let mtime {
            try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path)
        }
    }

    static func encrypt(_ plaintext: Data, key: Data) throws -> Data {
        try XCTUnwrap(WeChatCrypto.aes128CBCEncrypt(plaintext, key: key))
    }

    static func makeImageData(type: UTType, width: Int = 12, height: Int = 10, frames: Int = 1, delay: Double = 0.1) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            data as CFMutableData,
            type.identifier as CFString,
            frames,
            nil
        ))
        for frame in 0..<frames {
            let context = try XCTUnwrap(CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            let hue = CGFloat(frame) / CGFloat(max(1, frames))
            context.setFillColor(CGColor(red: 0.2 + 0.7 * hue, green: 0.3, blue: 0.8 - 0.5 * hue, alpha: 1.0))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let cgImage = try XCTUnwrap(context.makeImage())
            let properties: CFDictionary?
            if type == .gif {
                properties = [
                    kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]
                ] as CFDictionary
            } else {
                properties = nil
            }
            CGImageDestinationAddImage(destination, cgImage, properties)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    // MARK: - wxgf builders

    private struct BitWriter {
        var bytes: [UInt8] = []
        var bitCount = 0

        mutating func write(_ value: Int, bits: Int) {
            for shift in stride(from: bits - 1, through: 0, by: -1) {
                let bit = (value >> shift) & 1
                if bitCount % 8 == 0 { bytes.append(0) }
                bytes[bytes.count - 1] |= UInt8(bit << (7 - (bitCount % 8)))
                bitCount += 1
            }
        }
    }

    /// Builds a valid wxgf header (bytes starting with "wxgf", header length at
    /// byte 4, version at bytes 5..6, width/height at 7..10, etc.).
    static func makeWXGFHeader(
        width: Int,
        height: Int,
        frameCount: Int,
        version: Int = 0,
        durationRaw: Int = 100,
        fixedDuration: Bool = true,
        hasAlpha: Bool = false,
        alphaType: Int = 0,
        fixedDisposal: Bool = true,
        disposal: Int = 0,
        hasPalette: Bool = false,
        paletteExponent: Int = 0,
        progressive: Bool = false,
        loopCount: Int = 0
    ) -> Data {
        var writer = BitWriter()
        writer.write(version, bits: 16)
        writer.write(width, bits: 16)
        writer.write(height, bits: 16)
        writer.write(frameCount - 1, bits: 16)
        if version >= 2 {
            writer.write(progressive ? 1 : 0, bits: 8)
        }
        writer.write(loopCount, bits: 16)
        writer.write(hasAlpha ? 1 : 0, bits: 1)
        if hasAlpha { writer.write(alphaType & 0x7F, bits: 7) }
        writer.write(fixedDuration ? 1 : 0, bits: 1)
        if fixedDuration { writer.write(durationRaw & 0xFFFF, bits: 16) }
        writer.write(fixedDisposal ? 1 : 0, bits: 1)
        if fixedDisposal { writer.write(disposal & 0x03, bits: 2) }
        writer.write(hasPalette ? 1 : 0, bits: 1)
        if hasPalette { writer.write(paletteExponent & 0x0F, bits: 4) }
        let headerLength = 5 + writer.bytes.count
        var data = Data([0x77, 0x78, 0x67, 0x66, UInt8(headerLength)])
        data.append(contentsOf: writer.bytes)
        return data
    }

    static func u16BE(_ value: Int) -> Data {
        Data([UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
    }

    static func u32BE(_ value: Int) -> Data {
        Data([
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ])
    }

    static func lengthPrefixed(_ payload: Data) -> Data {
        var data = u32BE(payload.count)
        data.append(payload)
        return data
    }

    /// Frame record for wxgf version < 2.
    static func v0FrameRecord(
        colorPayload: Data,
        durationRaw: Int? = nil,
        fixedDuration: Bool = true,
        hasAlpha: Bool = false,
        alphaPayload: Data = Data()
    ) -> Data {
        var record = Data()
        if !fixedDuration {
            record.append(u16BE(durationRaw ?? 0))
        }
        if hasAlpha {
            record.append(lengthPrefixed(alphaPayload))
        }
        record.append(lengthPrefixed(colorPayload))
        return record
    }

    /// Frame record for wxgf version >= 2 (no progressive extra byte, no
    /// per-frame duration unless the header says variable).
    static func v2FrameRecord(
        colorPayload: Data,
        durationRaw: Int? = nil,
        fixedDuration: Bool = true,
        hasAlpha: Bool = false,
        alphaPayload: Data = Data(),
        progressive: Bool = false
    ) -> Data {
        var record = Data([0x00, 0x00, 0x00]) // b0, b1, b2
        record.append(contentsOf: [0x00, 0x00]) // selector = 0
        record.append(contentsOf: [0x00, 0x00, 0x00, 0x00]) // skip 4 bytes
        if !fixedDuration {
            record.append(u16BE(durationRaw ?? 0))
        }
        if hasAlpha {
            record.append(lengthPrefixed(alphaPayload))
        }
        if progressive {
            record.append(0x00)
        }
        record.append(lengthPrefixed(colorPayload))
        return record
    }

    /// Atom for wxgf version >= 2 (id, version, tag-based length).
    static func atom(id: Int, version: Int = 0, payload: Data) -> Data {
        var data = Data()
        if id >= 0xFF {
            data.append(0xFF)
            data.append(u16BE(id))
        } else {
            data.append(UInt8(id))
        }
        data.append(UInt8(version))
        if payload.count > 1 && payload.count <= 254 {
            data.append(UInt8(payload.count))
        } else if payload.count <= 0xFFFF {
            data.append(0x00)
            data.append(u16BE(payload.count))
        } else {
            data.append(0x01)
            data.append(u32BE(payload.count))
        }
        data.append(payload)
        return data
    }

    /// Minimal GIF89a with the given number of frames and GCE delays. The
    /// image data blocks are structurally valid (sub-blocks) though not
    /// necessarily decodable; useful for testing the GIF block walker.
    static func makeManualGIF(delaysCentiseconds: [Int], fakeGCEInsideImageData: Bool = false) -> Data {
        var data = Data("GIF89a".utf8)
        data.append(contentsOf: [0x01, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00])
        data.append(contentsOf: [0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF])
        for delay in delaysCentiseconds {
            data.append(contentsOf: [
                0x21, 0xF9, 0x04, 0x00,
                UInt8(delay & 0xFF), UInt8((delay >> 8) & 0xFF),
                0x00, 0x00
            ])
            data.append(contentsOf: [0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00])
            data.append(0x02) // LZW minimum code size
            if fakeGCEInsideImageData {
                // Fake GCE byte sequence hidden inside LZW sub-block data.
                let fake: [UInt8] = [0x21, 0xF9, 0x04, 0x11, 0x22, 0x33, 0x44, 0x00]
                data.append(UInt8(fake.count))
                data.append(contentsOf: fake)
                data.append(0x00)
            } else {
                data.append(contentsOf: [0x02, 0x4C, 0x01, 0x00])
            }
        }
        data.append(0x3B)
        return data
    }
}
