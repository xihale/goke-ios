import Foundation
import GokeCoreModel

/// Decoded contents of a ZIP backup archive: normalized `ExportBundle` plus validated attachment binaries.
public struct BackupArchiveContent: Sendable, Equatable {
    public let bundle: ExportBundle
    public let attachments: [String: Data]

    public init(bundle: ExportBundle, attachments: [String: Data] = [:]) {
        self.bundle = bundle
        self.attachments = attachments
    }
}

public enum BackupArchiveError: Error, LocalizedError, Equatable, Sendable {
    case invalidArchive
    case missingBackupJson
    case entryLimitExceeded
    case sizeLimitExceeded

    public var errorDescription: String? {
        switch self {
        case .invalidArchive:
            "无法解析备份压缩包，文件可能已损坏"
        case .missingBackupJson:
            "备份压缩包中缺少 backup.json"
        case .entryLimitExceeded:
            "备份压缩包内文件数量超过限制"
        case .sizeLimitExceeded:
            "备份压缩包体积超过安全限制"
        }
    }
}

/// Cross-platform ZIP backup writer and reader wire-compatible with Android `BackupArchive.kt`:
/// - `backup.json`: standard v1 `ExportBundle` JSON
/// - `attachments/<fileName>`: single-segment safe filenames referenced by active courses or tasks (20 MB per-file cap)
public enum BackupArchive {
    public static let backupJsonEntry = "backup.json"
    public static let attachmentsPrefix = "attachments/"
    public static let defaultMaxJsonBytes = 16 * 1024 * 1024
    public static let defaultMaxTotalBytes = 200 * 1024 * 1024
    public static let maxEntries = 512

    private static let localHeaderSig: UInt32 = 0x0403_4B50
    private static let centralDirSig: UInt32 = 0x0201_4B50
    private static let eocdSig: UInt32 = 0x0605_4B50

    public static func isZipHeader(_ data: Data) -> Bool {
        data.count >= 4
            && data[data.startIndex] == 0x50
            && data[data.startIndex + 1] == 0x4B
            && data[data.startIndex + 2] == 0x03
            && data[data.startIndex + 3] == 0x04
    }

    public static func writeZip(
        bundle: ExportBundle,
        readAttachment: (String) -> Data?,
        maxAttachmentBytes: Int = Attachment.maxAttachmentBytes
    ) throws -> Data {
        let jsonText = try BackupCodec.encode(bundle, pretty: true)
        var entries: [(name: String, data: Data)] = [
            (backupJsonEntry, Data(jsonText.utf8)),
        ]
        let referenced = AttachmentRefs.referencedFileNames(in: bundle.snapshot, includeDeleted: false).sorted()
        for fileName in referenced where Attachment.isSafeFileName(fileName) {
            guard let bytes = readAttachment(fileName), !bytes.isEmpty, bytes.count <= maxAttachmentBytes else {
                continue
            }
            entries.append(("\(attachmentsPrefix)\(fileName)", bytes))
        }
        return encodeStoredZip(entries: entries)
    }

    public static func readZip(
        _ data: Data,
        maxJsonBytes: Int = defaultMaxJsonBytes,
        maxAttachmentBytes: Int = Attachment.maxAttachmentBytes,
        maxTotalBytes: Int = defaultMaxTotalBytes
    ) throws -> BackupArchiveContent {
        let bytes = [UInt8](data)
        guard bytes.count >= 22 else {
            throw BackupArchiveError.invalidArchive
        }

        let minEocdOffset = max(0, bytes.count - 65557)
        var eocdOffset: Int?
        var pos = bytes.count - 22
        while pos >= minEocdOffset {
            if readUInt32(bytes, at: pos) == eocdSig {
                let commentLen = Int(readUInt16(bytes, at: pos + 20))
                if pos + 22 + commentLen == bytes.count {
                    eocdOffset = pos
                    break
                }
            }
            pos -= 1
        }
        guard let eocd = eocdOffset else {
            throw BackupArchiveError.invalidArchive
        }

        let totalEntries = Int(readUInt16(bytes, at: eocd + 10))
        guard totalEntries <= maxEntries else {
            throw BackupArchiveError.entryLimitExceeded
        }
        let cdSize = Int(readUInt32(bytes, at: eocd + 12))
        let cdOffset = Int(readUInt32(bytes, at: eocd + 16))
        guard cdOffset >= 0, cdOffset + cdSize <= bytes.count else {
            throw BackupArchiveError.invalidArchive
        }

        var jsonText: String?
        var rawAttachments: [String: Data] = [:]
        var totalDecodedBytes = 0
        var cursor = cdOffset

        for _ in 0..<totalEntries {
            guard cursor + 46 <= bytes.count,
                readUInt32(bytes, at: cursor) == centralDirSig
            else {
                throw BackupArchiveError.invalidArchive
            }
            let method = readUInt16(bytes, at: cursor + 10)
            let compressedSize = Int(readUInt32(bytes, at: cursor + 20))
            let uncompressedSize = Int(readUInt32(bytes, at: cursor + 24))
            let nameLen = Int(readUInt16(bytes, at: cursor + 28))
            let extraLen = Int(readUInt16(bytes, at: cursor + 30))
            let commentLen = Int(readUInt16(bytes, at: cursor + 32))
            let localOffset = Int(readUInt32(bytes, at: cursor + 42))

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= bytes.count else {
                throw BackupArchiveError.invalidArchive
            }
            let name = String(decoding: bytes[nameStart..<nameEnd], as: UTF8.self)
            cursor = nameEnd + extraLen + commentLen

            if name.hasSuffix("/") { continue }

            let isJsonEntry = (name == backupJsonEntry)
            let attachmentFileName: String?
            if !isJsonEntry && name.hasPrefix(attachmentsPrefix) {
                let candidate = String(name.dropFirst(attachmentsPrefix.count))
                attachmentFileName = Attachment.isSafeFileName(candidate) ? candidate : nil
            } else {
                attachmentFileName = nil
            }
            if !isJsonEntry && attachmentFileName == nil {
                continue
            }

            guard localOffset + 30 <= bytes.count,
                readUInt32(bytes, at: localOffset) == localHeaderSig
            else {
                throw BackupArchiveError.invalidArchive
            }
            let localNameLen = Int(readUInt16(bytes, at: localOffset + 26))
            let localExtraLen = Int(readUInt16(bytes, at: localOffset + 28))
            let payloadStart = localOffset + 30 + localNameLen + localExtraLen
            let payloadEnd = payloadStart + compressedSize
            guard payloadStart >= 0, payloadEnd >= payloadStart, payloadEnd <= bytes.count else {
                throw BackupArchiveError.invalidArchive
            }

            let perEntryCap = isJsonEntry ? maxJsonBytes : maxAttachmentBytes
            let remaining = maxTotalBytes - totalDecodedBytes
            let effectiveCap = min(perEntryCap, remaining)
            guard effectiveCap >= 0 else {
                throw BackupArchiveError.sizeLimitExceeded
            }

            let decoded: Data
            switch method {
            case 0:
                guard compressedSize <= effectiveCap else {
                    throw BackupArchiveError.sizeLimitExceeded
                }
                decoded = Data(bytes[payloadStart..<payloadEnd])
            case 8:
                let compressed = Data(bytes[payloadStart..<payloadEnd])
                guard
                    let inflated = MiniZipReader.decompressDeflate(
                        compressed,
                        expectedSize: uncompressedSize,
                        maxOutputBytes: effectiveCap
                    ),
                    inflated.count <= effectiveCap
                else {
                    throw BackupArchiveError.sizeLimitExceeded
                }
                decoded = inflated
            default:
                throw BackupArchiveError.invalidArchive
            }

            totalDecodedBytes += decoded.count
            if isJsonEntry {
                guard let text = String(data: decoded, encoding: .utf8) else {
                    throw BackupArchiveError.invalidArchive
                }
                jsonText = text
            } else if let fileName = attachmentFileName, !decoded.isEmpty {
                rawAttachments[fileName] = decoded
            }
        }

        guard let resolvedJson = jsonText else {
            throw BackupArchiveError.missingBackupJson
        }
        let bundle = try BackupCodec.decode(resolvedJson)
        let referenced = AttachmentRefs.referencedFileNames(in: bundle.snapshot, includeDeleted: true)
        let filtered = rawAttachments.filter { fileName, _ in
            Attachment.isSafeFileName(fileName) && referenced.contains(fileName)
        }
        return BackupArchiveContent(bundle: bundle, attachments: filtered)
    }

    // MARK: - Minimal STORE ZIP Writer

    private static let crcTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crcTable[idx] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func appendUInt16(_ value: UInt16, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func readUInt16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func encodeStoredZip(entries: [(name: String, data: Data)]) -> Data {
        var out = Data()
        var centralDir = Data()

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let content = entry.data
            let crc = crc32(content)
            let localOffset = UInt32(out.count)
            let size = UInt32(content.count)
            let nameLen = UInt16(nameData.count)

            appendUInt32(localHeaderSig, to: &out)
            appendUInt16(20, to: &out)
            appendUInt16(0x0800, to: &out)
            appendUInt16(0, to: &out)
            appendUInt16(0, to: &out)
            appendUInt16(0x0021, to: &out)
            appendUInt32(crc, to: &out)
            appendUInt32(size, to: &out)
            appendUInt32(size, to: &out)
            appendUInt16(nameLen, to: &out)
            appendUInt16(0, to: &out)
            out.append(nameData)
            out.append(content)

            appendUInt32(centralDirSig, to: &centralDir)
            appendUInt16(20, to: &centralDir)
            appendUInt16(20, to: &centralDir)
            appendUInt16(0x0800, to: &centralDir)
            appendUInt16(0, to: &centralDir)
            appendUInt16(0, to: &centralDir)
            appendUInt16(0x0021, to: &centralDir)
            appendUInt32(crc, to: &centralDir)
            appendUInt32(size, to: &centralDir)
            appendUInt32(size, to: &centralDir)
            appendUInt16(nameLen, to: &centralDir)
            appendUInt16(0, to: &centralDir)
            appendUInt16(0, to: &centralDir)
            appendUInt16(0, to: &centralDir)
            appendUInt16(0, to: &centralDir)
            appendUInt32(0, to: &centralDir)
            appendUInt32(localOffset, to: &centralDir)
            centralDir.append(nameData)
        }

        let cdOffset = UInt32(out.count)
        let cdSize = UInt32(centralDir.count)
        let count = UInt16(entries.count)
        out.append(centralDir)

        appendUInt32(eocdSig, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(count, to: &out)
        appendUInt16(count, to: &out)
        appendUInt32(cdSize, to: &out)
        appendUInt32(cdOffset, to: &out)
        appendUInt16(0, to: &out)

        return out
    }
}
