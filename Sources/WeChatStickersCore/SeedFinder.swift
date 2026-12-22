import Foundation

public struct SeedDiscoveryResult: Equatable, Sendable {
    public let seed: String
    public let wxid: String
    /// Human readable description of where the seed came from.
    public let source: String
    public let elapsed: TimeInterval

    public init(seed: String, wxid: String, source: String, elapsed: TimeInterval) {
        self.seed = seed
        self.wxid = wxid
        self.source = source
        self.elapsed = elapsed
    }
}

/// Persists the discovered account seed (UIN) between launches so the app does
/// not need to scan WeChat's files every time.
public enum SeedStore {
    private struct StoredState: Codable {
        var seeds: [String: String] = [:]
    }

    public static let stateFileName = "state.json"

    private static func stateURL(supportDirectory: URL) -> URL {
        supportDirectory.appendingPathComponent(stateFileName)
    }

    private static func loadState(supportDirectory: URL) -> StoredState {
        let url = stateURL(supportDirectory: supportDirectory)
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(StoredState.self, from: data) else {
            return StoredState()
        }
        return state
    }

    private static func writeState(_ state: StoredState, supportDirectory: URL) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(state)
            let url = stateURL(supportDirectory: supportDirectory)
            try data.write(to: url, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }

    public static func loadSeed(wxid: String, supportDirectory: URL = AppIdentity.defaultSupportDirectory()) -> String? {
        loadState(supportDirectory: supportDirectory).seeds[wxid]
    }

    @discardableResult
    public static func saveSeed(_ seed: String, wxid: String, supportDirectory: URL = AppIdentity.defaultSupportDirectory()) -> Bool {
        var state = loadState(supportDirectory: supportDirectory)
        state.seeds[wxid] = seed
        return writeState(state, supportDirectory: supportDirectory)
    }

    /// Removes a stored seed for `wxid`. Used when a cached seed no longer
    /// validates against the current sticker data so stale values never linger
    /// in the persisted state. Returns true only if an entry was removed.
    @discardableResult
    public static func removeSeed(wxid: String, supportDirectory: URL = AppIdentity.defaultSupportDirectory()) -> Bool {
        var state = loadState(supportDirectory: supportDirectory)
        guard state.seeds.removeValue(forKey: wxid) != nil else { return false }
        return writeState(state, supportDirectory: supportDirectory)
    }
}

/// Fast in-memory validator for candidate UINs. Only decrypts one AES block per
/// candidate; a matching candidate is then strongly validated by decrypting
/// the entire probe file with PKCS#7 padding.
struct SeedValidator {
    let wxid: String
    let probeURL: URL
    let probePrefix: Data

    init?(wxid: String, probeURL: URL) {
        guard let handle = try? FileHandle(forReadingFrom: probeURL) else { return nil }
        defer { try? handle.close() }
        guard let prefix = try? handle.read(upToCount: 16), prefix.count == 16 else { return nil }
        self.wxid = wxid
        self.probeURL = probeURL
        self.probePrefix = prefix
    }

    /// Fast check (~0.5-0.8µs): derive key and check the decrypted header magic.
    func matchesPrefix(seed: String) -> Bool {
        let key = WeChatCrypto.emoticonKey(seed: seed, wxid: wxid)
        guard let header = WeChatCrypto.aes128CBCDecryptFirstBlock(probePrefix, key: key) else { return false }
        return StickerFormatDetector.detect(header) != .unknown
    }

    /// Strong check: full AES-128-CBC/PKCS#7 decryption of the probe file plus
    /// a second magic check.
    func strongValidate(seed: String) -> Bool {
        let key = WeChatCrypto.emoticonKey(seed: seed, wxid: wxid)
        guard let ciphertext = try? Data(contentsOf: probeURL) else { return false }
        guard ciphertext.count >= 32, ciphertext.count % 16 == 0 else { return false }
        guard let plaintext = WeChatCrypto.aes128CBCDecrypt(ciphertext, key: key) else { return false }
        return StickerFormatDetector.detect(plaintext) != .unknown
    }

    /// Runs fast check first, then strong validation on a hit.
    func validate(seed: String) -> Bool {
        guard matchesPrefix(seed: seed) else { return false }
        return strongValidate(seed: seed)
    }
}

public enum SeedFinder {
    /// Picks a small encrypted sticker file usable for validating candidate
    /// keys. Prefers the newest cache month and skips hidden/partial files.
    public static func findSampleFile(in account: WeChatAccount) -> URL? {
        findSampleFiles(in: account, limit: 1).first
    }

    public static func findSampleFiles(in account: WeChatAccount, limit: Int = 4) -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []
        var seen: Set<String> = []

        func inspect(directory: URL) {
            guard found.count < limit else { return }
            guard let subdirs = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            for subdir in subdirs {
                guard found.count < limit else { return }
                let isDir = (try? subdir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                guard isDir else { continue }
                guard let files = try? fm.contentsOfDirectory(
                    at: subdir,
                    includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }
                for file in files {
                    guard found.count < limit else { return }
                    let name = file.lastPathComponent
                    guard StickerLibrary.isStickerFileName(name), !seen.contains(file.path) else { continue }
                    guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                          values.isRegularFile == true else { continue }
                    let size = values.fileSize ?? 0
                    // Encrypted payload: multiple of 16, at least one block + header.
                    guard size >= 64, size <= 256 * 1024, size % 16 == 0 else { continue }
                    seen.insert(file.path)
                    found.append(file)
                }
            }
        }

        // Newest cache month first (month folder names are YYYY-MM).
        let cacheDirs = account.cacheEmoticonDirectories().sorted { $0.path > $1.path }
        for dir in cacheDirs {
            inspect(directory: dir)
            if found.count >= limit { break }
        }
        if found.count < limit {
            inspect(directory: account.persistDirectory)
        }
        return found
    }

    /// Validates a seed by probing an encrypted sticker file (prefix check plus
    /// full-file PKCS#7 verification on a hit).
    public static func validate(seed: String, wxid: String, sampleFile: URL) -> Bool {
        guard let validator = SeedValidator(wxid: wxid, probeURL: sampleFile) else { return false }
        return validator.validate(seed: seed)
    }

    // MARK: - Candidate extraction helpers

    /// Extracts decimal numbers of length 5...10 from a byte buffer (UIN is a
    /// 5-10 digit number).
    static func extractUINs(from data: Data) -> Set<String> {
        var result = Set<String>()
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            let count = bytes.count
            var i = 0
            while i < count {
                if bytes[i] >= 0x30 && bytes[i] <= 0x39 {
                    let start = i
                    while i < count, bytes[i] >= 0x30 && bytes[i] <= 0x39 {
                        i += 1
                    }
                    let length = i - start
                    if length >= 5 && length <= 10 {
                        result.insert(String(decoding: Array(bytes[start..<i]), as: UTF8.self))
                    }
                } else {
                    i += 1
                }
            }
        }
        return result
    }

    static func extractUINs(fromString string: String) -> Set<String> {
        extractUINs(from: Data(string.utf8))
    }

    static func isDecimalUIN(_ value: String) -> Bool {
        guard value.count >= 5, value.count <= 10 else { return false }
        return value.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
    }

    /// Parses a `last_uin=` value: either plain decimal digits or base64 of the
    /// decimal digits (WeChat stores base64 on macOS).
    static func parseLastUINValue(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if isDecimalUIN(value) { return value }

        var padded = value
        let remainder = padded.count % 4
        if remainder != 0 {
            padded += String(repeating: "=", count: 4 - remainder)
        }
        if let decoded = Data(base64Encoded: padded),
           let text = String(data: decoded, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines),
           isDecimalUIN(text) {
            return text
        }
        return nil
    }

    /// Extracts `last_uin=` from kvcomm config.ini content.
    static func lastUINFromConfigINI(_ data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        for line in text.split(whereSeparator: { $0.isNewline }) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("last_uin=") else { continue }
            let value = String(trimmed.dropFirst("last_uin=".count))
            if let uin = parseLastUINValue(value) {
                return uin
            }
        }
        return nil
    }

    /// Parses a protobuf message starting with field 1 varint (the UIN) from
    /// hex data like `088dbec8830310011800`.
    static func varintUINFromHex(_ hex: String) -> String? {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 4, cleaned.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        // Expect tag 0x08 (field 1, varint) possibly preceded by other fields.
        var cursor = 0
        while cursor < bytes.count {
            let tag = bytes[cursor]
            cursor += 1
            let fieldNumber = tag >> 3
            let wireType = tag & 0x07
            if wireType == 0 {
                var shift: UInt64 = 0
                var value: UInt64 = 0
                var terminated = false
                while cursor < bytes.count, shift < 64 {
                    let b = bytes[cursor]
                    cursor += 1
                    value |= UInt64(b & 0x7F) << shift
                    if b & 0x80 == 0 {
                        terminated = true
                        break
                    }
                    shift += 7
                }
                guard terminated else { return nil }
                if fieldNumber == 1, value >= 10_000, value <= 9_999_999_999 {
                    return String(value)
                }
            } else if wireType == 2 {
                // length-delimited: skip
                var shift: UInt64 = 0
                var length: UInt64 = 0
                var terminated = false
                while cursor < bytes.count, shift < 64 {
                    let b = bytes[cursor]
                    cursor += 1
                    length |= UInt64(b & 0x7F) << shift
                    if b & 0x80 == 0 {
                        terminated = true
                        break
                    }
                    shift += 7
                }
                guard terminated, length <= UInt64(bytes.count - cursor) else { return nil }
                cursor += Int(length)
            } else if wireType == 1 {
                cursor += 8
            } else if wireType == 5 {
                cursor += 4
            } else {
                return nil
            }
        }
        return nil
    }

    /// Extracts protobuf UIN from isolateinfo.ini content
    /// (`<key>=<hex>` per line).
    static func uinFromIsolateInfo(_ data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        for line in text.split(whereSeparator: { $0.isNewline }) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let value = String(trimmed[trimmed.index(after: eq)...])
            if let uin = varintUINFromHex(value) {
                return uin
            }
        }
        return nil
    }

    /// Extracts UIN from a kvcomm file name such as
    /// `key_reportnow_123456789_4066648419_1_1797501988_...statistic`.
    static func uinFromKVCommFileName(_ name: String) -> String? {
        let tokens = name.split(separator: "_").map(String.init)
        for token in tokens {
            if isDecimalUIN(token) {
                return token
            }
        }
        return nil
    }

    // MARK: - Probe matching

    /// Validates against all available probe files. This makes discovery
    /// resilient to one probe being a partial/corrupt file that WeChat is still
    /// writing.
    static func validate(seed: String, with validators: [SeedValidator]) -> Bool {
        for validator in validators where validator.matchesPrefix(seed: seed) {
            if validator.strongValidate(seed: seed) {
                return true
            }
        }
        return false
    }

    /// Convenience for tests/diagnostics: finds a valid seed in a single blob.
    public static func findSeed(in data: Data, wxid: String, sampleFile: URL) -> String? {
        guard let validator = SeedValidator(wxid: wxid, probeURL: sampleFile) else { return nil }
        for candidate in extractUINs(from: data) {
            if validator.validate(seed: candidate) {
                return candidate
            }
        }
        return nil
    }

    // MARK: - Main entry point

    /// Resolves the UIN-derived seed for `account`.
    ///
    /// Order (each fallback logs its rejection reason via `StickerLog.seed`):
    /// 0. cached seed in app support directory (validated against sticker data;
    ///    a cached seed that no longer validates is removed and re-discovered)
    /// 1. tiny kvcomm config.ini files (base64 or plain `last_uin=`)
    /// 2. isolateinfo.ini protobuf varint
    /// 3. kvcomm file names and CSV statistic rows
    /// 4. bounded scan of newest radium web cache files (`uin=`)
    /// 5. bounded small-file scan fallback (when `allowSlowScan`)
    ///
    /// A candidate is persisted only after it passes real sticker validation.
    public static func resolve(
        account: WeChatAccount,
        documentsDirectory: URL? = nil,
        supportDirectory: URL = AppIdentity.defaultSupportDirectory(),
        allowSlowScan: Bool = true
    ) -> SeedDiscoveryResult? {
        let start = Date()
        let probes = findSampleFiles(in: account, limit: 4)
        let validators = probes.compactMap { SeedValidator(wxid: account.wxid, probeURL: $0) }
        guard !validators.isEmpty else {
            StickerLog.seed.error("no encrypted sticker probe available for \(account.wxid, privacy: .private)")
            return nil
        }

        // 0. Cached seed.
        if let cached = SeedStore.loadSeed(wxid: account.wxid, supportDirectory: supportDirectory) {
            if validate(seed: cached, with: validators) {
                StickerLog.seed.debug("cached seed validated for \(account.wxid, privacy: .private), probes=\(validators.count)")
                return SeedDiscoveryResult(
                    seed: cached,
                    wxid: account.wxid,
                    source: "cached",
                    elapsed: Date().timeIntervalSince(start)
                )
            }
            // Stale/invalid cached value: never keep it in persisted state.
            let removed = SeedStore.removeSeed(wxid: account.wxid, supportDirectory: supportDirectory)
            StickerLog.seed.notice("cached seed failed validation for \(account.wxid, privacy: .private); removed=\(removed), re-discovering")
        }

        let documentsRoot: URL = documentsDirectory
            ?? account.accountDirectory
                .deletingLastPathComponent() // xwechat_files
                .deletingLastPathComponent() // Documents
        let appData = documentsRoot.appendingPathComponent("app_data", isDirectory: true)

        var tested = Set<String>()

        func accept(_ seed: String, source: String) -> SeedDiscoveryResult {
            SeedStore.saveSeed(seed, wxid: account.wxid, supportDirectory: supportDirectory)
            let elapsed = Date().timeIntervalSince(start)
            StickerLog.seed.info("seed discovered for \(account.wxid, privacy: .private) source=\(source, privacy: .public) in \(Int(elapsed * 1000)) ms")
            return SeedDiscoveryResult(
                seed: seed,
                wxid: account.wxid,
                source: source,
                elapsed: elapsed
            )
        }

        func tryCandidates(_ candidates: [String], source: String) -> SeedDiscoveryResult? {
            var evaluated = 0
            for candidate in candidates {
                guard isDecimalUIN(candidate), !tested.contains(candidate) else { continue }
                tested.insert(candidate)
                evaluated += 1
                if validate(seed: candidate, with: validators) {
                    return accept(candidate, source: source)
                }
            }
            if evaluated > 0 {
                StickerLog.seed.debug("source \(source, privacy: .public): \(evaluated) candidate(s) rejected by validation")
            } else {
                StickerLog.seed.debug("source \(source, privacy: .public): no usable candidates; falling through")
            }
            return nil
        }

        // 1. Tiny kvcomm config.ini files.
        var configCandidates: [String] = []
        let configPaths = [
            appData.appendingPathComponent("ilink/kvcomm/config.ini"),
            appData.appendingPathComponent("net/kvcomm/config.ini")
        ]
        for path in configPaths {
            if let data = try? Data(contentsOf: path), let uin = lastUINFromConfigINI(data) {
                configCandidates.append(uin)
            }
        }
        let radiumIlinkRoot = appData.appendingPathComponent("radium/ilink", isDirectory: true)
        let fm = FileManager.default
        if let profiles = try? fm.contentsOfDirectory(at: radiumIlinkRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for profile in profiles {
                let config = profile.appendingPathComponent("kvcomm/config.ini")
                if let data = try? Data(contentsOf: config), let uin = lastUINFromConfigINI(data) {
                    configCandidates.append(uin)
                }
            }
        }
        if let hit = tryCandidates(configCandidates, source: "kvcomm-config") {
            return hit
        }

        // 2. isolateinfo.ini protobuf varint.
        var isolateCandidates: [String] = []
        let isolateBase = appData.appendingPathComponent("ilink/netbridge/isolateinfo.ini")
        if let data = try? Data(contentsOf: isolateBase), let uin = uinFromIsolateInfo(data) {
            isolateCandidates.append(uin)
        }
        if let profiles = try? fm.contentsOfDirectory(at: radiumIlinkRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for profile in profiles {
                let isolate = profile.appendingPathComponent("netbridge/isolateinfo.ini")
                if let data = try? Data(contentsOf: isolate), let uin = uinFromIsolateInfo(data) {
                    isolateCandidates.append(uin)
                }
            }
        }
        if let hit = tryCandidates(isolateCandidates, source: "isolateinfo") {
            return hit
        }

        // 3. kvcomm file names and CSV statistic rows.
        var kvcommDirs: [URL] = [appData.appendingPathComponent("net/kvcomm", isDirectory: true)]
        if let profiles = try? fm.contentsOfDirectory(at: radiumIlinkRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for profile in profiles {
                kvcommDirs.append(profile.appendingPathComponent("kvcomm", isDirectory: true))
            }
        }
        var kvcommCandidates: [String] = []
        for dir in kvcommDirs {
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]) else { continue }
            for file in files {
                let name = file.lastPathComponent
                if let uin = uinFromKVCommFileName(name) {
                    kvcommCandidates.append(uin)
                }
                if name.hasPrefix("key_reportnow_") && name.hasSuffix(".statistic") {
                    guard let values = try? file.resourceValues(forKeys: [.fileSizeKey]),
                          (values.fileSize ?? 0) <= 64 * 1024,
                          let data = try? Data(contentsOf: file) else { continue }
                    let text = String(decoding: data, as: UTF8.self)
                    for line in text.split(whereSeparator: { $0.isNewline }) {
                        let columns = line.split(separator: ",", omittingEmptySubsequences: false)
                        guard columns.count >= 7 else { continue }
                        let candidate = String(columns[6]).trimmingCharacters(in: .whitespacesAndNewlines)
                        if isDecimalUIN(candidate) {
                            kvcommCandidates.append(candidate)
                        }
                    }
                }
            }
        }
        if let hit = tryCandidates(kvcommCandidates, source: "kvcomm-files") {
            return hit
        }

        // 4. Newest radium web cache files containing `uin=` / `bind_wx_uin`.
        if let hit = scanRadiumWebCache(appData: appData, tested: &tested, validators: validators, accept: accept) {
            return hit
        }

        // 5. Bounded small-file scan fallback.
        if allowSlowScan {
            if let hit = scanSmallFiles(appData: appData, tested: &tested, validators: validators, accept: accept) {
                return hit
            }
        } else {
            StickerLog.seed.debug("source bounded-scan: skipped (allowSlowScan=false)")
        }

        StickerLog.seed.error("seed discovery exhausted all sources for \(account.wxid, privacy: .private)")
        return nil
    }

    private static func scanRadiumWebCache(
        appData: URL,
        tested: inout Set<String>,
        validators: [SeedValidator],
        accept: (String, String) -> SeedDiscoveryResult
    ) -> SeedDiscoveryResult? {
        let fm = FileManager.default
        let profilesRoot = appData.appendingPathComponent("radium/web/profiles", isDirectory: true)
        guard let profiles = try? fm.contentsOfDirectory(at: profilesRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            StickerLog.seed.debug("radium-cache scan: profiles directory unavailable")
            return nil
        }
        var entries: [(url: URL, mtime: Date, size: Int)] = []
        for profile in profiles {
            let cacheData = profile.appendingPathComponent("Cache/Cache_Data", isDirectory: true)
            guard let files = try? fm.contentsOfDirectory(at: cacheData, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey], options: [.skipsHiddenFiles]) else { continue }
            for file in files {
                let name = file.lastPathComponent
                // Only cache entries (skip index files, lock files etc.)
                guard name.contains("_"), !name.hasPrefix("index"), name != "the-real-index" else { continue }
                guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                      values.isRegularFile == true else { continue }
                let size = values.fileSize ?? 0
                guard size >= 2 * 1024, size <= 256 * 1024 else { continue }
                entries.append((file, values.contentModificationDate ?? .distantPast, size))
            }
        }
        entries.sort { $0.mtime > $1.mtime }
        let selected = entries.prefix(300)
        var totalBytes = 0
        let maxBytes = 20 * 1024 * 1024
        var readFiles = 0
        var evaluatedCandidates = 0
        var cappedByByteBudget = false

        func scanText(_ text: String) -> SeedDiscoveryResult? {
            let patterns = [
                "[?&]uin=(\\d{5,10})(?![0-9])",
                "bind_wx_uin[^0-9]{0,8}(\\d{5,10})(?![0-9])"
            ]
            for pattern in patterns {
                guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
                let ns = text as NSString
                for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                    guard match.numberOfRanges >= 2 else { continue }
                    let candidate = ns.substring(with: match.range(at: 1))
                    guard isDecimalUIN(candidate), !tested.contains(candidate) else { continue }
                    tested.insert(candidate)
                    evaluatedCandidates += 1
                    if validate(seed: candidate, with: validators) {
                        return accept(candidate, "radium-cache")
                    }
                }
            }
            return nil
        }

        for entry in selected {
            if totalBytes + entry.size > maxBytes {
                cappedByByteBudget = true
                break
            }
            totalBytes += entry.size
            guard let data = try? Data(contentsOf: entry.url, options: .mappedIfSafe) else { continue }
            readFiles += 1
            // Cheap byte prefilter before string conversion.
            if data.range(of: Data("uin=".utf8)) == nil && data.range(of: Data("bind_wx_uin".utf8)) == nil {
                continue
            }
            let text = String(decoding: data, as: UTF8.self)
            if let hit = scanText(text) {
                return hit
            }
        }
        StickerLog.seed.debug("radium-cache scan: profiles=\(profiles.count) entries=\(entries.count) selected=\(selected.count) readFiles=\(readFiles) bytes=\(totalBytes) validatedCandidates=\(evaluatedCandidates) byteBudgetCapped=\(cappedByByteBudget)")
        return nil
    }

    private static func scanSmallFiles(
        appData: URL,
        tested: inout Set<String>,
        validators: [SeedValidator],
        accept: (String, String) -> SeedDiscoveryResult
    ) -> SeedDiscoveryResult? {
        let fm = FileManager.default
        let start = Date()
        let budget: TimeInterval = 1.6
        let maxFileSize = 256 * 1024
        let skipDirNames: Set<String> = ["web", "log", "xplugin", "crashinfo", "users", "mmkv"]

        guard let enumerator = fm.enumerator(
            at: appData,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else {
            StickerLog.seed.debug("bounded-scan: app_data unavailable; skipping")
            return nil
        }

        var candidateBuffer = Set<String>()
        var scannedFiles = 0
        var validatedCandidates = 0
        var budgetExhausted = false

        func flush() -> SeedDiscoveryResult? {
            for candidate in candidateBuffer {
                if Date().timeIntervalSince(start) > budget {
                    budgetExhausted = true
                    return nil
                }
                guard !tested.contains(candidate) else { continue }
                tested.insert(candidate)
                validatedCandidates += 1
                if validate(seed: candidate, with: validators) {
                    return accept(candidate, "bounded-scan")
                }
            }
            candidateBuffer.removeAll(keepingCapacity: true)
            return nil
        }

        for case let url as URL in enumerator {
            if Date().timeIntervalSince(start) > budget {
                budgetExhausted = true
                break
            }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey])
            if values?.isDirectory == true {
                let name = url.lastPathComponent
                // Prune as soon as we enter radium (skip its web/log/users subtrees).
                if url.path.contains("/radium/") && skipDirNames.contains(name) {
                    enumerator.skipDescendants()
                } else if skipDirNames.contains(name) && (name == "log" || name == "xplugin" || name == "crashinfo") {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard values?.isRegularFile == true else { continue }
            let size = values?.fileSize ?? 0
            guard size >= 8, size <= maxFileSize else { continue }

            scannedFiles += 1
            // Filename tokens.
            candidateBuffer.formUnion(extractUINs(fromString: url.lastPathComponent))
            if let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
                // Quick prefilter: any digit at all? Just extract.
                candidateBuffer.formUnion(extractUINs(from: data))
            }
            if candidateBuffer.count >= 64 {
                if let hit = flush() { return hit }
                if budgetExhausted { break }
            }
        }
        if let hit = flush() { return hit }
        let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
        StickerLog.seed.debug("bounded-scan: scannedFiles=\(scannedFiles) validatedCandidates=\(validatedCandidates) elapsedMs=\(elapsedMs) budgetExhausted=\(budgetExhausted)")
        return nil
    }
}
