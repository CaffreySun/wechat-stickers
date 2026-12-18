import Foundation
import CommonCrypto
import CryptoKit

/// Cryptographic helpers for WeChat 4.x emoticon files.
///
/// WeChat encrypts emoticon payloads with AES-128-CBC (PKCS#7 padding), using
/// the derived key as both key and IV. The key is the MD5 digest of
/// `"\(seed)\(wxid)EMOTICON"` (16 raw bytes).
public enum WeChatCrypto {
    public static let keySize = kCCKeySizeAES128

    // MARK: - Hashing

    public static func md5Data(_ data: Data) -> Data {
        Data(Insecure.MD5.hash(data: data))
    }

    public static func md5Hex(_ data: Data) -> String {
        md5Data(data).map { String(format: "%02x", $0) }.joined()
    }

    public static func md5Hex(_ string: String) -> String {
        md5Hex(Data(string.utf8))
    }

    // MARK: - Key derivation

    /// Derives the emoticon AES key from an account seed and wxid.
    public static func emoticonKey(seed: String, wxid: String) -> Data {
        md5Data(Data("\(seed)\(wxid)EMOTICON".utf8))
    }

    public static func emoticonKeyHex(seed: String, wxid: String) -> String {
        emoticonKey(seed: seed, wxid: wxid).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - AES-128-CBC

    /// Decrypts AES-128-CBC/PKCS#7 data. IV defaults to `key` (WeChat convention).
    public static func aes128CBCDecrypt(_ ciphertext: Data, key: Data, iv: Data? = nil) -> Data? {
        guard key.count == keySize else { return nil }
        let ivData = iv ?? key
        guard ivData.count == kCCBlockSizeAES128 else { return nil }
        guard !ciphertext.isEmpty, ciphertext.count % kCCBlockSizeAES128 == 0 else { return nil }

        // Allocate a small slack so CCCrypt can strip PKCS#7 padding.
        var output = Data(count: ciphertext.count + kCCBlockSizeAES128)
        var outputLength = 0

        let status: CCCryptorStatus = key.withUnsafeBytes { keyBytes in
            ivData.withUnsafeBytes { ivBytes in
                ciphertext.withUnsafeBytes { cipherBytes in
                    output.withUnsafeMutableBytes { outBytes in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress,
                            key.count,
                            ivBytes.baseAddress,
                            cipherBytes.baseAddress,
                            ciphertext.count,
                            outBytes.baseAddress,
                            outBytes.count,
                            &outputLength
                        )
                    }
                }
            }
        }

        guard status == kCCSuccess, outputLength <= output.count else { return nil }
        output.removeSubrange(outputLength..<output.count)
        return output
    }

    /// Encrypts AES-128-CBC/PKCS#7 data. Intended for tests and fixtures.
    public static func aes128CBCEncrypt(_ plaintext: Data, key: Data, iv: Data? = nil) -> Data? {
        guard key.count == keySize else { return nil }
        let ivData = iv ?? key
        guard ivData.count == kCCBlockSizeAES128 else { return nil }

        var output = Data(count: plaintext.count + kCCBlockSizeAES128)
        var outputLength = 0

        let status: CCCryptorStatus = key.withUnsafeBytes { keyBytes in
            ivData.withUnsafeBytes { ivBytes in
                plaintext.withUnsafeBytes { plainBytes in
                    output.withUnsafeMutableBytes { outBytes in
                        CCCrypt(
                            CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress,
                            key.count,
                            ivBytes.baseAddress,
                            plainBytes.baseAddress,
                            plaintext.count,
                            outBytes.baseAddress,
                            outBytes.count,
                            &outputLength
                        )
                    }
                }
            }
        }

        guard status == kCCSuccess, outputLength <= output.count else { return nil }
        output.removeSubrange(outputLength..<output.count)
        return output
    }

    /// Decrypts a prefix (multiple of 16 bytes) with CBC but without removing
    /// PKCS#7 padding. Used to sniff image headers (e.g. the wxgf header can be
    /// up to 21 bytes long, spanning two AES blocks).
    public static func aes128CBCDecryptPrefixNoPadding(_ ciphertextPrefix: Data, key: Data, iv: Data? = nil) -> Data? {
        guard key.count == keySize else { return nil }
        let ivData = iv ?? key
        guard ivData.count == kCCBlockSizeAES128 else { return nil }
        guard !ciphertextPrefix.isEmpty, ciphertextPrefix.count % kCCBlockSizeAES128 == 0 else { return nil }

        var output = Data(count: ciphertextPrefix.count)
        var outputLength = 0
        let status: CCCryptorStatus = key.withUnsafeBytes { keyBytes in
            ivData.withUnsafeBytes { ivBytes in
                ciphertextPrefix.withUnsafeBytes { cipherBytes in
                    output.withUnsafeMutableBytes { outBytes in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(0),
                            keyBytes.baseAddress,
                            key.count,
                            ivBytes.baseAddress,
                            cipherBytes.baseAddress,
                            ciphertextPrefix.count,
                            outBytes.baseAddress,
                            outBytes.count,
                            &outputLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess, outputLength == ciphertextPrefix.count else { return nil }
        return output
    }

    /// Decrypts only the first AES block without unpadding. Useful for
    /// detecting the plaintext format without decrypting a multi-megabyte file.
    public static func aes128CBCDecryptFirstBlock(_ ciphertextPrefix: Data, key: Data, iv: Data? = nil) -> Data? {
        guard ciphertextPrefix.count >= kCCBlockSizeAES128 else { return nil }
        return aes128CBCDecryptPrefixNoPadding(Data(ciphertextPrefix.prefix(kCCBlockSizeAES128)), key: key, iv: iv)
    }
}
