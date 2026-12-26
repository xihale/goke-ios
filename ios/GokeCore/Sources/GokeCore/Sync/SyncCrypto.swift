import Foundation
import GokeCoreModel

#if canImport(CryptoKit)
    import CryptoKit
#endif
#if canImport(CommonCrypto)
    import CommonCrypto
#endif

public enum SyncCryptoError: Error, Sendable, Equatable, LocalizedError {
    case passphraseRequired
    case encryptionRequired
    case wrongPassphraseOrCorrupted
    case unsupportedFormat
    case invalidPayload

    public var errorDescription: String? {
        switch self {
        case .passphraseRequired:
            "远端快照已加密，请输入端到端加密口令后再同步"
        case .encryptionRequired:
            "已设置端到端加密口令，但远端快照未加密，已拒绝加载；若为旧明文快照，请先清理远端文件或确认后再同步"
        case .wrongPassphraseOrCorrupted:
            "加密口令错误或远端快照已损坏，本地数据未受影响"
        case .unsupportedFormat:
            "远端快照加密格式不受当前版本支持，请更新应用"
        case .invalidPayload:
            "远端快照格式无效，无法解析"
        }
    }
}

/// Versioned client-side encryption envelope wire-compatible with Android `SyncEnvelope`.
public struct SyncEnvelope: Sendable, Hashable, Codable {
    public static let formatName = "goke-webdav-sync"
    public static let currentVersion = 1
    public static let kdfName = "PBKDF2-HMAC-SHA256"
    public static let cipherName = "AES-256-GCM"
    public static let defaultIterations = 100_000
    public static let minIterations = 10_000
    public static let maxIterations = 1_000_000
    public static let saltBytes = 16
    public static let nonceBytes = 12
    public static let keyBytes = 32
    public static let tagBytes = 16
    public static let aadData = Data("goke-webdav-sync:v1".utf8)

    public var format: String
    public var version: Int
    public var encrypted: Bool
    public var kdf: String
    public var iterations: Int
    public var salt: String
    public var cipher: String
    public var nonce: String
    public var ciphertext: String

    public init(
        format: String = Self.formatName,
        version: Int = Self.currentVersion,
        encrypted: Bool = true,
        kdf: String = Self.kdfName,
        iterations: Int = Self.defaultIterations,
        salt: String,
        cipher: String = Self.cipherName,
        nonce: String,
        ciphertext: String
    ) {
        self.format = format
        self.version = version
        self.encrypted = encrypted
        self.kdf = kdf
        self.iterations = iterations
        self.salt = salt
        self.cipher = cipher
        self.nonce = nonce
        self.ciphertext = ciphertext
    }
}

/// Cross-platform AES-256-GCM + PBKDF2-HMAC-SHA256 codec for `ExportBundle` WebDAV snapshots.
public enum SyncCrypto {
    public static func encodeBundle(
        _ bundle: ExportBundle,
        passphrase: String?,
        iterations: Int = SyncEnvelope.defaultIterations
    ) throws -> Data {
        let plainJson = try BackupCodec.encode(bundle, pretty: false)
        let plainData = Data(plainJson.utf8)
        guard let passphrase, !passphrase.isEmpty else {
            return plainData
        }
        let salt = randomBytes(count: SyncEnvelope.saltBytes)
        let nonce = randomBytes(count: SyncEnvelope.nonceBytes)
        let envelope = try encryptBytes(
            plaintext: plainData,
            passphrase: passphrase,
            salt: salt,
            nonce: nonce,
            iterations: iterations
        )
        return try MintJSON.makeEncoder().encode(envelope)
    }

    private struct EnvelopeHeader: Decodable {
        let format: String?
        let encrypted: Bool?

        private enum CodingKeys: String, CodingKey {
            case format
            case encrypted
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.format = try? container.decodeIfPresent(String.self, forKey: .format)
            self.encrypted = try? container.decodeIfPresent(Bool.self, forKey: .encrypted)
        }

        var isEncryptedSyncEnvelope: Bool {
            format == SyncEnvelope.formatName && encrypted == true
        }
    }

    private enum DecodedSyncPayload: Decodable {
        case encrypted(SyncEnvelope)
        case plaintext
        case malformedEncrypted

        init(from decoder: Decoder) throws {
            let header = try EnvelopeHeader(from: decoder)
            if header.isEncryptedSyncEnvelope {
                do {
                    self = .encrypted(try SyncEnvelope(from: decoder))
                } catch {
                    self = .malformedEncrypted
                }
            } else {
                self = .plaintext
            }
        }
    }

    public static func decodeBundle(
        _ payload: Data,
        passphrase: String?
    ) throws -> ExportBundle {
        let decoder = MintJSON.makeDecoder()
        let decodedPayload: DecodedSyncPayload
        do {
            decodedPayload = try decoder.decode(DecodedSyncPayload.self, from: payload)
        } catch {
            throw SyncCryptoError.invalidPayload
        }

        switch decodedPayload {
        case .malformedEncrypted:
            throw SyncCryptoError.invalidPayload
        case .encrypted(let envelope):
            guard let passphrase, !passphrase.isEmpty else {
                throw SyncCryptoError.passphraseRequired
            }
            let plainData = try decryptBytes(envelope: envelope, passphrase: passphrase)
            guard let plainText = String(data: plainData, encoding: .utf8) else {
                throw SyncCryptoError.invalidPayload
            }
            do {
                return try BackupCodec.decode(plainText)
            } catch {
                throw SyncCryptoError.invalidPayload
            }
        case .plaintext:
            if let passphrase, !passphrase.isEmpty {
                throw SyncCryptoError.encryptionRequired
            }
            guard let text = String(data: payload, encoding: .utf8) else {
                throw SyncCryptoError.invalidPayload
            }
            do {
                return try BackupCodec.decode(text)
            } catch {
                throw SyncCryptoError.invalidPayload
            }
        }
    }

    public static func isEncryptedPayload(_ payload: Data) -> Bool {
        guard let header = try? MintJSON.makeDecoder().decode(EnvelopeHeader.self, from: payload) else {
            return false
        }
        return header.isEncryptedSyncEnvelope
    }

    /// Encrypts a raw attachment binary using `SyncEnvelope` (PBKDF2-HMAC-SHA256 + AES-256-GCM).
    /// Wire-compatible with Android `SyncCrypto.encodeAttachmentBlob`. Never allows empty passphrases
    /// or payloads exceeding `Attachment.maxAttachmentBytes` (20 MB).
    public static func encodeAttachmentBlob(
        _ plaintext: Data,
        passphrase: String?,
        iterations: Int = SyncEnvelope.defaultIterations
    ) throws -> Data {
        guard let passphrase, !passphrase.isEmpty else {
            throw SyncCryptoError.passphraseRequired
        }
        guard plaintext.count <= Attachment.maxAttachmentBytes else {
            throw SyncCryptoError.invalidPayload
        }
        let salt = randomBytes(count: SyncEnvelope.saltBytes)
        let nonce = randomBytes(count: SyncEnvelope.nonceBytes)
        let envelope = try encryptBytes(
            plaintext: plaintext,
            passphrase: passphrase,
            salt: salt,
            nonce: nonce,
            iterations: iterations
        )
        return try MintJSON.makeEncoder().encode(envelope)
    }

    /// Decrypts a `SyncEnvelope`-wrapped attachment binary. Always requires a non-empty passphrase.
    public static func decodeAttachmentBlob(
        _ payload: Data,
        passphrase: String?,
        maxPlainBytes: Int = Attachment.maxAttachmentBytes
    ) throws -> Data {
        guard let passphrase, !passphrase.isEmpty else {
            throw SyncCryptoError.passphraseRequired
        }
        let envelope: SyncEnvelope
        do {
            envelope = try MintJSON.makeDecoder().decode(SyncEnvelope.self, from: payload)
        } catch {
            throw SyncCryptoError.invalidPayload
        }
        guard envelope.format == SyncEnvelope.formatName, envelope.encrypted else {
            throw SyncCryptoError.invalidPayload
        }
        let plainData = try decryptBytes(envelope: envelope, passphrase: passphrase)
        guard plainData.count <= maxPlainBytes else {
            throw SyncCryptoError.invalidPayload
        }
        return plainData
    }

    public static func encryptBytes(
        plaintext: Data,
        passphrase: String,
        salt: Data,
        nonce: Data,
        iterations: Int = SyncEnvelope.defaultIterations
    ) throws -> SyncEnvelope {
        guard salt.count == SyncEnvelope.saltBytes,
            nonce.count == SyncEnvelope.nonceBytes,
            (SyncEnvelope.minIterations...SyncEnvelope.maxIterations).contains(iterations)
        else {
            throw SyncCryptoError.invalidPayload
        }
        let key = deriveKey(passphrase: passphrase, salt: salt, iterations: iterations)
        let ciphertextWithTag = try aesGcmSeal(
            plaintext: plaintext,
            key: key,
            nonce: nonce,
            aad: SyncEnvelope.aadData
        )
        return SyncEnvelope(
            iterations: iterations,
            salt: salt.base64EncodedString(),
            nonce: nonce.base64EncodedString(),
            ciphertext: ciphertextWithTag.base64EncodedString()
        )
    }

    public static func decryptBytes(
        envelope: SyncEnvelope,
        passphrase: String
    ) throws -> Data {
        guard envelope.format == SyncEnvelope.formatName,
            envelope.version == SyncEnvelope.currentVersion,
            envelope.kdf == SyncEnvelope.kdfName,
            envelope.cipher == SyncEnvelope.cipherName,
            (SyncEnvelope.minIterations...SyncEnvelope.maxIterations).contains(envelope.iterations)
        else {
            throw SyncCryptoError.unsupportedFormat
        }
        guard let salt = Data(base64Encoded: envelope.salt),
            let nonce = Data(base64Encoded: envelope.nonce),
            let ciphertextWithTag = Data(base64Encoded: envelope.ciphertext),
            salt.count == SyncEnvelope.saltBytes,
            nonce.count == SyncEnvelope.nonceBytes,
            ciphertextWithTag.count >= SyncEnvelope.tagBytes
        else {
            throw SyncCryptoError.invalidPayload
        }
        let key = deriveKey(passphrase: passphrase, salt: salt, iterations: envelope.iterations)
        return try aesGcmOpen(
            ciphertextWithTag: ciphertextWithTag,
            key: key,
            nonce: nonce,
            aad: SyncEnvelope.aadData
        )
    }

    public static func deriveKey(passphrase: String, salt: Data, iterations: Int) -> Data {
        #if canImport(CommonCrypto)
            let passwordBytes = Array(passphrase.utf8)
            let saltBytes = Array(salt)
            var derived = [UInt8](repeating: 0, count: SyncEnvelope.keyBytes)
            let status = derived.withUnsafeMutableBytes { derivedPtr in
                passwordBytes.withUnsafeBufferPointer { passPtr in
                    saltBytes.withUnsafeBufferPointer { saltPtr in
                        CCKeyDerivationPBKDF(
                            CCPBKDFAlgorithm(kCCPBKDF2),
                            passPtr.baseAddress?.withMemoryRebound(to: Int8.self, capacity: passwordBytes.count) { $0 },
                            passwordBytes.count,
                            saltPtr.baseAddress,
                            saltBytes.count,
                            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                            UInt32(iterations),
                            derivedPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                            SyncEnvelope.keyBytes
                        )
                    }
                }
            }
            if status == kCCSuccess {
                return Data(derived)
            }
        #endif
        return PureSwiftCrypto.pbkdf2HmacSha256(
            password: Array(passphrase.utf8),
            salt: Array(salt),
            iterations: iterations,
            keyLength: SyncEnvelope.keyBytes
        )
    }

    private static func aesGcmSeal(plaintext: Data, key: Data, nonce: Data, aad: Data) throws -> Data {
        #if canImport(CryptoKit)
            let symKey = SymmetricKey(data: key)
            let gcmNonce = try AES.GCM.Nonce(data: nonce)
            let sealed = try AES.GCM.seal(plaintext, using: symKey, nonce: gcmNonce, authenticating: aad)
            var out = Data(capacity: sealed.ciphertext.count + sealed.tag.count)
            out.append(sealed.ciphertext)
            out.append(sealed.tag)
            return out
        #else
            return PureSwiftCrypto.aes256GcmSeal(
                plaintext: Array(plaintext),
                key: Array(key),
                nonce: Array(nonce),
                aad: Array(aad)
            )
        #endif
    }

    private static func aesGcmOpen(ciphertextWithTag: Data, key: Data, nonce: Data, aad: Data) throws -> Data {
        #if canImport(CryptoKit)
            let splitIndex = ciphertextWithTag.count - SyncEnvelope.tagBytes
            let ciphertext = ciphertextWithTag.prefix(splitIndex)
            let tag = ciphertextWithTag.suffix(SyncEnvelope.tagBytes)
            do {
                let symKey = SymmetricKey(data: key)
                let gcmNonce = try AES.GCM.Nonce(data: nonce)
                let box = try AES.GCM.SealedBox(nonce: gcmNonce, ciphertext: ciphertext, tag: tag)
                return try AES.GCM.open(box, using: symKey, authenticating: aad)
            } catch {
                throw SyncCryptoError.wrongPassphraseOrCorrupted
            }
        #else
            guard
                let plain = PureSwiftCrypto.aes256GcmOpen(
                    ciphertextWithTag: Array(ciphertextWithTag),
                    key: Array(key),
                    nonce: Array(nonce),
                    aad: Array(aad)
                )
            else {
                throw SyncCryptoError.wrongPassphraseOrCorrupted
            }
            return plain
        #endif
    }

    private static func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        var rng = SystemRandomNumberGenerator()
        for idx in 0..<count {
            bytes[idx] = UInt8.random(in: 0...255, using: &rng)
        }
        return Data(bytes)
    }
}

// MARK: - Pure Swift RFC-Compliant Fallback (Linux SwiftPM & Cross-Platform Parity)

private enum PureSwiftCrypto {
    // MARK: SHA-256 (FIPS 180-4)

    private static let sha256K: [UInt32] = [
        0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
        0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
        0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
        0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7, 0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
        0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
        0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
        0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
        0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
    ]

    static func sha256(_ input: [UInt8]) -> [UInt8] {
        var h0: UInt32 = 0x6a09_e667
        var h1: UInt32 = 0xbb67_ae85
        var h2: UInt32 = 0x3c6e_f372
        var h3: UInt32 = 0xa54f_f53a
        var h4: UInt32 = 0x510e_527f
        var h5: UInt32 = 0x9b05_688c
        var h6: UInt32 = 0x1f83_d9ab
        var h7: UInt32 = 0x5be0_cd19

        var msg = input
        let bitLen = UInt64(msg.count) * 8
        msg.append(0x80)
        while (msg.count % 64) != 56 {
            msg.append(0)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            msg.append(UInt8((bitLen >> UInt64(shift)) & 0xff))
        }

        var w = [UInt32](repeating: 0, count: 64)
        for chunkStart in stride(from: 0, to: msg.count, by: 64) {
            for i in 0..<16 {
                let j = chunkStart + i * 4
                w[i] =
                    (UInt32(msg[j]) << 24) | (UInt32(msg[j + 1]) << 16)
                    | (UInt32(msg[j + 2]) << 8) | UInt32(msg[j + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }

            var a = h0
            var b = h1
            var c = h2
            var d = h3
            var e = h4
            var f = h5
            var g = h6
            var h = h7

            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ ((~e) & g)
                let temp1 = h &+ s1 &+ ch &+ sha256K[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ maj

                h = g
                g = f
                f = e
                e = d &+ temp1
                d = c
                c = b
                b = a
                a = temp1 &+ temp2
            }

            h0 = h0 &+ a
            h1 = h1 &+ b
            h2 = h2 &+ c
            h3 = h3 &+ d
            h4 = h4 &+ e
            h5 = h5 &+ f
            h6 = h6 &+ g
            h7 = h7 &+ h
        }

        var out = [UInt8](repeating: 0, count: 32)
        for (idx, val) in [h0, h1, h2, h3, h4, h5, h6, h7].enumerated() {
            out[idx * 4] = UInt8((val >> 24) & 0xff)
            out[idx * 4 + 1] = UInt8((val >> 16) & 0xff)
            out[idx * 4 + 2] = UInt8((val >> 8) & 0xff)
            out[idx * 4 + 3] = UInt8(val & 0xff)
        }
        return out
    }

    @inline(__always)
    private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x >> n) | (x << (32 - n))
    }

    // MARK: HMAC-SHA256 & PBKDF2-HMAC-SHA256 (RFC 2104 / RFC 2898)

    static func hmacSha256(key: [UInt8], message: [UInt8]) -> [UInt8] {
        var k = key.count > 64 ? sha256(key) : key
        if k.count < 64 {
            k.append(contentsOf: repeatElement(0, count: 64 - k.count))
        }
        var oPad = [UInt8](repeating: 0, count: 64 + 32)
        var iPad = [UInt8](repeating: 0, count: 64 + message.count)
        for i in 0..<64 {
            oPad[i] = k[i] ^ 0x5c
            iPad[i] = k[i] ^ 0x36
        }
        for i in 0..<message.count {
            iPad[64 + i] = message[i]
        }
        let inner = sha256(iPad)
        for i in 0..<32 {
            oPad[64 + i] = inner[i]
        }
        return sha256(oPad)
    }

    static func pbkdf2HmacSha256(
        password: [UInt8],
        salt: [UInt8],
        iterations: Int,
        keyLength: Int
    ) -> Data {
        let blockCount = (keyLength + 31) / 32
        var output = [UInt8]()
        output.reserveCapacity(blockCount * 32)
        for blockIdx in 1...blockCount {
            var blockInput = salt
            let idx32 = UInt32(blockIdx)
            blockInput.append(UInt8((idx32 >> 24) & 0xff))
            blockInput.append(UInt8((idx32 >> 16) & 0xff))
            blockInput.append(UInt8((idx32 >> 8) & 0xff))
            blockInput.append(UInt8(idx32 & 0xff))

            var u = hmacSha256(key: password, message: blockInput)
            var t = u
            if iterations > 1 {
                for _ in 2...iterations {
                    u = hmacSha256(key: password, message: u)
                    for i in 0..<32 {
                        t[i] ^= u[i]
                    }
                }
            }
            output.append(contentsOf: t)
        }
        return Data(output.prefix(keyLength))
    }

    // MARK: AES-256 (FIPS 197) + GCM (NIST SP 800-38D)

    private static let sbox: [UInt8] = [
        0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
        0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
        0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
        0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
        0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
        0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
        0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
        0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
        0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
        0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
        0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
        0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
        0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
        0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
        0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
        0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16,
    ]

    private static let rcon: [UInt8] = [0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40]

    private static func expandAes256Key(_ key: [UInt8]) -> [UInt8] {
        var expanded = [UInt8](repeating: 0, count: 240)
        for i in 0..<32 {
            expanded[i] = key[i]
        }
        var bytesGenerated = 32
        var rconIdx = 1
        var temp = [UInt8](repeating: 0, count: 4)
        while bytesGenerated < 240 {
            for i in 0..<4 {
                temp[i] = expanded[bytesGenerated - 4 + i]
            }
            if bytesGenerated % 32 == 0 {
                let t = temp[0]
                temp[0] = sbox[Int(temp[1])] ^ rcon[rconIdx]
                temp[1] = sbox[Int(temp[2])]
                temp[2] = sbox[Int(temp[3])]
                temp[3] = sbox[Int(t)]
                rconIdx += 1
            } else if bytesGenerated % 32 == 16 {
                for i in 0..<4 {
                    temp[i] = sbox[Int(temp[i])]
                }
            }
            for i in 0..<4 {
                expanded[bytesGenerated] = expanded[bytesGenerated - 32] ^ temp[i]
                bytesGenerated += 1
            }
        }
        return expanded
    }

    @inline(__always)
    private static func xtime(_ x: UInt8) -> UInt8 {
        let shifted = x << 1
        return (x & 0x80) != 0 ? (shifted ^ 0x1b) : shifted
    }

    private static func aes256EncryptBlock(_ input: [UInt8], roundKeys: [UInt8]) -> [UInt8] {
        var s = input
        for i in 0..<16 { s[i] ^= roundKeys[i] }

        for round in 1...14 {
            for i in 0..<16 { s[i] = sbox[Int(s[i])] }
            // ShiftRows
            let t1 = s[1]
            s[1] = s[5]
            s[5] = s[9]
            s[9] = s[13]
            s[13] = t1
            let t2 = s[2]
            let t6 = s[6]
            s[2] = s[10]
            s[6] = s[14]
            s[10] = t2
            s[14] = t6
            let t15 = s[15]
            s[15] = s[11]
            s[11] = s[7]
            s[7] = s[3]
            s[3] = t15

            if round < 14 {
                for col in 0..<4 {
                    let i = col * 4
                    let a0 = s[i]
                    let a1 = s[i + 1]
                    let a2 = s[i + 2]
                    let a3 = s[i + 3]
                    let t = a0 ^ a1 ^ a2 ^ a3
                    s[i] ^= t ^ xtime(a0 ^ a1)
                    s[i + 1] ^= t ^ xtime(a1 ^ a2)
                    s[i + 2] ^= t ^ xtime(a2 ^ a3)
                    s[i + 3] ^= t ^ xtime(a3 ^ a0)
                }
            }
            let offset = round * 16
            for i in 0..<16 { s[i] ^= roundKeys[offset + i] }
        }
        return s
    }

    private static func gf128Mul(_ x: [UInt8], _ y: [UInt8]) -> [UInt8] {
        var z = [UInt8](repeating: 0, count: 16)
        var v = y
        for byteIdx in 0..<16 {
            let xByte = x[byteIdx]
            for bit in 0..<8 {
                if (xByte & (0x80 >> bit)) != 0 {
                    for i in 0..<16 { z[i] ^= v[i] }
                }
                let lsb = (v[15] & 1) != 0
                for i in stride(from: 15, through: 1, by: -1) {
                    v[i] = (v[i] >> 1) | ((v[i - 1] & 1) << 7)
                }
                v[0] >>= 1
                if lsb {
                    v[0] ^= 0xe1
                }
            }
        }
        return z
    }

    private static func ghash(h: [UInt8], aad: [UInt8], ciphertext: [UInt8]) -> [UInt8] {
        var y = [UInt8](repeating: 0, count: 16)
        func feed(_ data: [UInt8]) {
            var idx = 0
            while idx < data.count {
                let end = min(idx + 16, data.count)
                for i in 0..<(end - idx) {
                    y[i] ^= data[idx + i]
                }
                y = gf128Mul(y, h)
                idx += 16
            }
        }
        feed(aad)
        feed(ciphertext)

        let aadBits = UInt64(aad.count) * 8
        let ctBits = UInt64(ciphertext.count) * 8
        var lenBlock = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 {
            lenBlock[i] = UInt8((aadBits >> UInt64((7 - i) * 8)) & 0xff)
            lenBlock[8 + i] = UInt8((ctBits >> UInt64((7 - i) * 8)) & 0xff)
        }
        for i in 0..<16 { y[i] ^= lenBlock[i] }
        return gf128Mul(y, h)
    }

    private static func inc32(_ counter: inout [UInt8]) {
        var val =
            (UInt32(counter[12]) << 24) | (UInt32(counter[13]) << 16)
            | (UInt32(counter[14]) << 8) | UInt32(counter[15])
        val = val &+ 1
        counter[12] = UInt8((val >> 24) & 0xff)
        counter[13] = UInt8((val >> 16) & 0xff)
        counter[14] = UInt8((val >> 8) & 0xff)
        counter[15] = UInt8(val & 0xff)
    }

    private static func gctr(roundKeys: [UInt8], initialCounter: [UInt8], input: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: input.count)
        var counter = initialCounter
        var idx = 0
        while idx < input.count {
            let keystream = aes256EncryptBlock(counter, roundKeys: roundKeys)
            let chunk = min(16, input.count - idx)
            for i in 0..<chunk {
                out[idx + i] = input[idx + i] ^ keystream[i]
            }
            idx += 16
            inc32(&counter)
        }
        return out
    }

    static func aes256GcmSeal(plaintext: [UInt8], key: [UInt8], nonce: [UInt8], aad: [UInt8]) -> Data {
        let roundKeys = expandAes256Key(key)
        let h = aes256EncryptBlock([UInt8](repeating: 0, count: 16), roundKeys: roundKeys)
        var j0 = nonce
        j0.append(contentsOf: [0x00, 0x00, 0x00, 0x01])
        var ctr = j0
        inc32(&ctr)
        let ciphertext = gctr(roundKeys: roundKeys, initialCounter: ctr, input: plaintext)
        let s = ghash(h: h, aad: aad, ciphertext: ciphertext)
        let j0Enc = aes256EncryptBlock(j0, roundKeys: roundKeys)
        var tag = [UInt8](repeating: 0, count: 16)
        for i in 0..<16 { tag[i] = s[i] ^ j0Enc[i] }
        var combined = ciphertext
        combined.append(contentsOf: tag)
        return Data(combined)
    }

    static func aes256GcmOpen(ciphertextWithTag: [UInt8], key: [UInt8], nonce: [UInt8], aad: [UInt8]) -> Data? {
        guard ciphertextWithTag.count >= 16 else { return nil }
        let split = ciphertextWithTag.count - 16
        let ciphertext = Array(ciphertextWithTag[0..<split])
        let expectedTag = Array(ciphertextWithTag[split..<ciphertextWithTag.count])

        let roundKeys = expandAes256Key(key)
        let h = aes256EncryptBlock([UInt8](repeating: 0, count: 16), roundKeys: roundKeys)
        var j0 = nonce
        j0.append(contentsOf: [0x00, 0x00, 0x00, 0x01])
        let s = ghash(h: h, aad: aad, ciphertext: ciphertext)
        let j0Enc = aes256EncryptBlock(j0, roundKeys: roundKeys)
        var diff: UInt8 = 0
        for i in 0..<16 {
            diff |= (s[i] ^ j0Enc[i]) ^ expectedTag[i]
        }
        guard diff == 0 else { return nil }

        var ctr = j0
        inc32(&ctr)
        return Data(gctr(roundKeys: roundKeys, initialCounter: ctr, input: ciphertext))
    }
}
