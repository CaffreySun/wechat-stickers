import Foundation

public enum FFmpegError: Error, LocalizedError {
    case notFound
    case launchFailed(String)
    case timedOut(seconds: TimeInterval)
    case failed(status: Int32, stderr: String)
    case invalidInput(String)
    case invalidOutput(expected: StickerFormat)
    case emptyInput

    public var errorDescription: String? {
        switch self {
        case .notFound:
            return "找不到 ffmpeg，可执行 brew install ffmpeg 后重试"
        case .launchFailed(let message):
            return "无法启动 ffmpeg：\(message)"
        case .timedOut(let seconds):
            return "ffmpeg 转换超时（\(Int(seconds)) 秒）"
        case .failed(let status, let stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return "ffmpeg 转换失败（退出码 \(status)）：\(trimmed.suffix(300))"
        case .invalidInput(let detail):
            return "wxgf 数据解析失败：\(detail)"
        case .invalidOutput(let expected):
            return "ffmpeg 输出不是有效的 \(expected.displayName) 文件"
        case .emptyInput:
            return "wxgf 内容为空"
        }
    }
}

public enum FFmpegLocator {
    /// Finds an ffmpeg executable. Checks an explicit override first, then the
    /// usual Homebrew/MacPorts locations, then `PATH`. GUI apps launched from
    /// Finder get a minimal PATH, so absolute locations are checked first.
    public static func find(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let override = environment["WECHAT_STICKERS_FFMPEG"], !override.isEmpty,
           FileManager.default.isExecutableFile(atPath: override) {
            return override
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/opt/local/bin/ffmpeg",
            "/usr/bin/ffmpeg",
            "\(home)/.local/bin/ffmpeg",
            "\(home)/bin/ffmpeg"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        if let pathList = environment["PATH"] {
            for dir in pathList.split(separator: ":") {
                let candidate = String(dir) + "/ffmpeg"
                if FileManager.default.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }
}

public struct WXGFConversionResult: Equatable {
    public let outputURL: URL
    public let format: StickerFormat
    public let isAnimated: Bool
    public let width: Int
    public let height: Int

    public init(outputURL: URL, format: StickerFormat, isAnimated: Bool, width: Int, height: Int) {
        self.outputURL = outputURL
        self.format = format
        self.isAnimated = isAnimated
        self.width = width
        self.height = height
    }
}

/// Traverses GIF blocks to rewrite Graphic Control Extension delays. Using a
/// real block walk (instead of searching for the GCE byte pattern) avoids
/// corrupting LZW image data that happens to contain `21 F9 04`.
public enum GIFDelayPatcher {
    public static func centiseconds(fromMilliseconds milliseconds: Int) -> Int {
        let cs = Int((Double(milliseconds) / 10.0).rounded())
        return max(1, min(65535, cs))
    }

    /// Returns the byte offsets of the two delay bytes inside every real
    /// Graphic Control Extension block, or nil if the GIF is malformed.
    private static func scanDelayOffsets(_ bytes: [UInt8]) -> [Int]? {
        guard bytes.count >= 13,
              bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46,
              bytes[3] == 0x38, (bytes[4] == 0x37 || bytes[4] == 0x39), bytes[5] == 0x61 else {
            return nil
        }
        let packed = bytes[10]
        var pos = 13
        if packed & 0x80 != 0 {
            let globalColorTableSize = 3 * (1 << (Int(packed & 0x07) + 1))
            guard pos + globalColorTableSize <= bytes.count else { return nil }
            pos += globalColorTableSize
        }

        func skipSubBlocks(_ position: inout Int) -> Bool {
            while true {
                guard position < bytes.count else { return false }
                let size = Int(bytes[position])
                position += 1
                if size == 0 { return true }
                guard position + size <= bytes.count else { return false }
                position += size
            }
        }

        var delayOffsets: [Int] = []
        while pos < bytes.count {
            switch bytes[pos] {
            case 0x3B: // trailer
                pos = bytes.count
            case 0x21: // extension introducer
                guard pos + 1 < bytes.count else { return nil }
                let label = bytes[pos + 1]
                pos += 2
                if label == 0xF9 {
                    guard pos < bytes.count else { return nil }
                    let blockSize = Int(bytes[pos])
                    guard blockSize == 4, pos + 1 + blockSize + 1 <= bytes.count else { return nil }
                    // Layout: [blockSize=4][flags][delayLo][delayHi][transIndex][0]
                    delayOffsets.append(pos + 2)
                    pos += 1 + blockSize + 1
                } else {
                    if !skipSubBlocks(&pos) { return nil }
                }
            case 0x2C: // image descriptor
                guard pos + 10 <= bytes.count else { return nil }
                pos += 1
                let flags = bytes[pos + 8]
                pos += 9
                if flags & 0x80 != 0 {
                    let localColorTableSize = 3 * (1 << (Int(flags & 0x07) + 1))
                    guard pos + localColorTableSize <= bytes.count else { return nil }
                    pos += localColorTableSize
                }
                guard pos < bytes.count else { return nil }
                pos += 1 // LZW minimum code size
                if !skipSubBlocks(&pos) { return nil }
            default:
                return nil
            }
        }
        return delayOffsets
    }

    public static func delaysCentiseconds(in gifData: Data) -> [Int]? {
        let bytes = [UInt8](gifData)
        guard let offsets = scanDelayOffsets(bytes) else { return nil }
        return offsets.map { offset in
            Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
        }
    }

    public static func patchDelays(in gifData: Data, delaysCentiseconds: [Int]) -> Data? {
        guard !delaysCentiseconds.isEmpty else { return nil }
        var bytes = [UInt8](gifData)
        guard let delayOffsets = scanDelayOffsets(bytes) else { return nil }
        guard delayOffsets.count == delaysCentiseconds.count else { return nil }
        for (offset, cs) in zip(delayOffsets, delaysCentiseconds) {
            guard offset + 1 < bytes.count else { return nil }
            let clamped = UInt16(max(0, min(65535, cs)))
            bytes[offset] = UInt8(clamped & 0xFF)
            bytes[offset + 1] = UInt8((clamped >> 8) & 0xFF)
        }
        return Data(bytes)
    }
}

private final class DataBox {
    private let lock = NSLock()
    private var value = Data()

    func set(_ newValue: Data) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Converts WeChat `wxgf` containers into PNG/GIF by extracting each frame's
/// color HEVC payload, concatenating them into a clean Annex-B stream and
/// piping that into ffmpeg. GIF frame delays are rewritten from header
/// metadata after encoding.
public final class WXGFFConverter {
    public let ffmpegPath: String?
    public let timeout: TimeInterval

    private static let ignoreSIGPIPE: Void = {
        // Writing to a pipe whose reader (ffmpeg) already exited must not kill
        // the app with SIGPIPE.
        signal(SIGPIPE, SIG_IGN)
    }()

    public init(ffmpegPath: String? = FFmpegLocator.find(), timeout: TimeInterval = 30) {
        _ = Self.ignoreSIGPIPE
        self.ffmpegPath = ffmpegPath
        self.timeout = timeout
    }

    /// Converts decrypted wxgf data. `outputURL` is used as the base path
    /// (extension is chosen from the container: `.png` for 1 frame, `.gif` for
    /// multiple frames). Returns the actual output URL.
    public func convert(wxgfData: Data, info: WXGFInfo, outputURL: URL) throws -> WXGFConversionResult {
        guard !wxgfData.isEmpty else { throw FFmpegError.emptyInput }

        // Validate/parse the container before checking for ffmpeg so that
        // malformed input is reported accurately even on machines without
        // ffmpeg installed.
        let parsed: ParsedWXGF
        do {
            parsed = try WXGFContainer.parse(wxgfData)
        } catch {
            throw FFmpegError.invalidInput(error.localizedDescription)
        }
        guard let ffmpeg = ffmpegPath else { throw FFmpegError.notFound }
        let header = parsed.header
        let fm = FileManager.default
        let baseOutput = outputURL.deletingPathExtension()

        if parsed.isAnimated {
            let gifURL = baseOutput.appendingPathExtension("gif")
            try convertStream(
                ffmpeg: ffmpeg,
                stream: parsed.hevcStream,
                header: header,
                animated: true,
                outputURL: gifURL
            )
            var outputData = try Data(contentsOf: gifURL)
            let delays = parsed.frameDurationsMilliseconds.map(GIFDelayPatcher.centiseconds(fromMilliseconds:))
            if let patched = GIFDelayPatcher.patchDelays(in: outputData, delaysCentiseconds: delays) {
                outputData = patched
                try outputData.write(to: gifURL, options: .atomic)
            }
            guard StickerFormatDetector.detect(outputData) == .gif else {
                try? fm.removeItem(at: gifURL)
                throw FFmpegError.invalidOutput(expected: .gif)
            }
            return WXGFConversionResult(
                outputURL: gifURL,
                format: .gif,
                isAnimated: true,
                width: header.width,
                height: header.height
            )
        } else {
            let pngURL = baseOutput.appendingPathExtension("png")
            try convertStream(
                ffmpeg: ffmpeg,
                stream: parsed.hevcStream,
                header: header,
                animated: false,
                outputURL: pngURL
            )
            guard let outputData = try? Data(contentsOf: pngURL),
                  StickerFormatDetector.detect(outputData) == .png else {
                try? fm.removeItem(at: pngURL)
                throw FFmpegError.invalidOutput(expected: .png)
            }
            return WXGFConversionResult(
                outputURL: pngURL,
                format: .png,
                isAnimated: false,
                width: header.width,
                height: header.height
            )
        }
    }

    // MARK: - Process piping

    private func convertStream(
        ffmpeg: String,
        stream: Data,
        header: WXGFHeader,
        animated: Bool,
        outputURL: URL
    ) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: outputURL)

        let crop = "format=rgb24,crop=\(header.width):\(header.height):0:0"
        var arguments = [
            "-y", "-nostdin", "-hide_banner", "-loglevel", "error",
            "-threads", "2", "-f", "hevc", "-i", "pipe:0"
        ]
        if animated {
            let filter = "\(crop),split[s0][s1];[s0]palettegen=reserve_transparent=0[p];[s1][p]paletteuse=dither=bayer:bayer_scale=5"
            arguments += ["-vf", filter, "-loop", "0", outputURL.path]
        } else {
            arguments += ["-frames:v", "1", "-vf", crop, "-update", "1", outputURL.path]
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = arguments
        let stdinPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderrPipe

        let semaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in semaphore.signal() }

        do {
            try process.run()
        } catch {
            throw FFmpegError.launchFailed(error.localizedDescription)
        }

        // Feed the HEVC stream off the calling thread (large streams would
        // otherwise block or deadlock).
        let writerGroup = DispatchGroup()
        writerGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let handle = stdinPipe.fileHandleForWriting
            do {
                try handle.write(contentsOf: stream)
            } catch {
                // ffmpeg may exit early (e.g. decode error); stderr carries details.
            }
            try? handle.close()
            writerGroup.leave()
        }

        // Drain stderr concurrently so the pipe buffer never fills.
        let stderrBox = DataBox()
        let stderrGroup = DispatchGroup()
        stderrGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            stderrBox.set(data)
            stderrGroup.leave()
        }

        var timedOut = false
        if semaphore.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if semaphore.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = semaphore.wait(timeout: .now() + 2)
            }
        }
        _ = stderrGroup.wait(timeout: .now() + 1)
        _ = writerGroup.wait(timeout: .now() + 1)

        if timedOut {
            try? fm.removeItem(at: outputURL)
            throw FFmpegError.timedOut(seconds: timeout)
        }
        let stderrText = String(data: stderrBox.get(), encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            try? fm.removeItem(at: outputURL)
            throw FFmpegError.failed(status: process.terminationStatus, stderr: stderrText)
        }
        guard let data = try? Data(contentsOf: outputURL), !data.isEmpty else {
            throw FFmpegError.invalidOutput(expected: animated ? .gif : .png)
        }
    }
}
