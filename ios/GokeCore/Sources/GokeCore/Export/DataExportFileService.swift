import Foundation
import GokeCoreModel

/// Export format identifier used by `DataExportFileService`.
public enum ExportFormatKind: String, Sendable, Hashable, CaseIterable {
    case json
    case ics
    case xlsx
}

/// Outcome of preparing an exportable file on disk.
public enum ExportFileOutcome: Sendable, Hashable {
    case ready(URL)
    case unavailable(String)
    case failed(String)

    public var url: URL? {
        if case .ready(let url) = self { return url }
        return nil
    }

    public var errorMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }

    public var unavailableReason: String? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }
}

/// Aggregated outcomes for JSON, ICS, and XLSX export preparation.
public struct PreparedExportFiles: Sendable, Hashable {
    public let json: ExportFileOutcome
    public let ics: ExportFileOutcome
    public let xlsx: ExportFileOutcome

    public init(
        json: ExportFileOutcome,
        ics: ExportFileOutcome,
        xlsx: ExportFileOutcome
    ) {
        self.json = json
        self.ics = ics
        self.xlsx = xlsx
    }

    public var hasAnyFailure: Bool {
        json.errorMessage != nil || ics.errorMessage != nil || xlsx.errorMessage != nil
    }
}

/// Metadata for a persisted local JSON backup file.
public struct BackupFileMetadata: Identifiable, Hashable, Sendable {
    public let url: URL
    public let name: String
    public let sizeBytes: Int64
    public let modifiedAt: Date

    public var id: String { url.path }

    public init(url: URL, name: String, sizeBytes: Int64, modifiedAt: Date) {
        self.url = url
        self.name = name
        self.sizeBytes = sizeBytes
        self.modifiedAt = modifiedAt
    }
}

/// Pure file-level helper for export preparation and backup management so errors are
/// surfaced explicitly instead of swallowed with `try?`.
public enum DataExportFileService {
    public static let preRestorePrefix = "pre-restore-"
    public static let defaultPreRestoreKeep = 10

    /// Writes the 7-column UTF-8 BOM course CSV template into `directory` for one-tap sharing.
    public static func prepareCourseCsvTemplate(
        in directory: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(CourseCsvImporter.templateFilename, isDirectory: false)
        try CourseCsvImporter.templateData.write(to: url, options: .atomic)
        return url
    }

    /// Encodes `snapshot` as a pretty-printed JSON backup and writes it atomically into `directory`.
    public static func createLocalBackup(
        snapshot: AppSnapshot,
        nowMillis: Int64,
        stamp: String,
        directory: URL
    ) throws -> URL {
        let url = directory.appendingPathComponent("goke-backup-\(stamp).json", isDirectory: false)
        let bundle = ExportBundle(exportedAt: nowMillis, snapshot: snapshot)
        let text = try BackupCodec.encode(bundle, pretty: true)
        try Data(text.utf8).write(to: url, options: .atomic)
        return url
    }

    /// Writes a pre-restore safety snapshot into `directory` with a distinct `pre-restore-` prefix
    /// and prunes older pre-restore snapshots beyond `keep` without touching regular backups.
    public static func createPreRestoreSnapshot(
        snapshot: AppSnapshot,
        nowMillis: Int64,
        stamp: String,
        directory: URL,
        keep: Int = defaultPreRestoreKeep,
        fileManager: FileManager = .default
    ) throws -> URL {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var targetURL = directory.appendingPathComponent("\(preRestorePrefix)\(stamp).json", isDirectory: false)
        var suffix = 1
        while fileManager.fileExists(atPath: targetURL.path) {
            targetURL = directory.appendingPathComponent(
                "\(preRestorePrefix)\(stamp)-\(suffix).json",
                isDirectory: false
            )
            suffix += 1
        }
        let bundle = ExportBundle(exportedAt: nowMillis, snapshot: snapshot)
        let text = try BackupCodec.encode(bundle, pretty: true)
        try Data(text.utf8).write(to: targetURL, options: .atomic)
        pruneFiles(in: directory, prefix: preRestorePrefix, keep: max(1, keep), fileManager: fileManager)
        return targetURL
    }

    private static func pruneFiles(
        in directory: URL,
        prefix: String,
        keep: Int,
        fileManager: FileManager
    ) {
        guard
            let urls = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return
        }
        let matching =
            urls
            .filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension.lowercased() == "json" }
            .sorted { lhs, rhs in
                let lhsDate =
                    (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                    ?? .distantPast
                let rhsDate =
                    (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                    ?? .distantPast
                if lhsDate != rhsDate {
                    return lhsDate > rhsDate
                }
                return lhs.lastPathComponent > rhs.lastPathComponent
            }
        guard matching.count > keep else { return }
        for stale in matching.dropFirst(keep) {
            try? fileManager.removeItem(at: stale)
        }
    }

    /// Enumerates non-hidden `.json` backup files in `directory`, sorted newest-first by modification date.
    public static func listBackupFiles(
        in directory: URL,
        fileManager: FileManager = .default
    ) -> [BackupFileMetadata] {
        guard
            let urls = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return []
        }
        return
            urls
            .filter {
                let ext = $0.pathExtension.lowercased()
                return ext == "json" || ext == "zip"
            }
            .map { url in
                let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                return BackupFileMetadata(
                    url: url,
                    name: url.lastPathComponent,
                    sizeBytes: Int64(vals?.fileSize ?? 0),
                    modifiedAt: vals?.contentModificationDate ?? .distantPast
                )
            }
            .sorted { $0.modifiedAt > $1.modifiedAt }
    }

    /// Prepares JSON backup, ICS calendar, and XLSX timetable files inside `directory`,
    /// capturing per-format errors rather than silently returning `nil`.
    public static func prepareExportFiles(
        fullSnapshot: AppSnapshot,
        liveSnapshot: AppSnapshot,
        includeTeacher: Bool,
        nowMillis: Int64,
        dateStamp: String,
        directory: URL = FileManager.default.temporaryDirectory,
        attachmentsDirectory: URL? = nil
    ) -> PreparedExportFiles {
        let jsonOutcome: ExportFileOutcome
        do {
            let bundle = ExportBundle(exportedAt: nowMillis, snapshot: fullSnapshot)
            let referenced = AttachmentRefs.referencedFileNames(in: fullSnapshot, includeDeleted: false)
            if let attachmentsDir = attachmentsDirectory,
                referenced.contains(where: { AttachmentFileStore.fileExists(fileName: $0, in: attachmentsDir) })
            {
                let zipData = try BackupArchive.writeZip(
                    bundle: bundle,
                    readAttachment: { AttachmentFileStore.readData(fileName: $0, in: attachmentsDir) }
                )
                let url = directory.appendingPathComponent("goke-backup-\(dateStamp).zip", isDirectory: false)
                try zipData.write(to: url, options: .atomic)
                jsonOutcome = .ready(url)
            } else {
                let encoded = try BackupCodec.encode(bundle, pretty: true)
                let url = directory.appendingPathComponent("goke-backup-\(dateStamp).json", isDirectory: false)
                try Data(encoded.utf8).write(to: url, options: .atomic)
                jsonOutcome = .ready(url)
            }
        } catch {
            jsonOutcome = .failed(error.localizedDescription)
        }

        let icsOutcome: ExportFileOutcome
        do {
            let icsText = ICSCodec.write(snapshot: liveSnapshot, nowMillis: nowMillis)
            let url = directory.appendingPathComponent("goke-calendar-\(dateStamp).ics", isDirectory: false)
            try Data(icsText.utf8).write(to: url, options: .atomic)
            icsOutcome = .ready(url)
        } catch {
            icsOutcome = .failed(error.localizedDescription)
        }

        let xlsxOutcome: ExportFileOutcome
        if liveSnapshot.currentSemester == nil {
            xlsxOutcome = .unavailable("需先创建学期")
        } else {
            do {
                let xlsxData = try TimetableXlsxExporter.write(
                    snapshot: liveSnapshot,
                    includeTeacher: includeTeacher
                )
                let url = directory.appendingPathComponent("goke-timetable-\(dateStamp).xlsx", isDirectory: false)
                try xlsxData.write(to: url, options: .atomic)
                xlsxOutcome = .ready(url)
            } catch {
                xlsxOutcome = .failed(error.localizedDescription)
            }
        }

        return PreparedExportFiles(
            json: jsonOutcome,
            ics: icsOutcome,
            xlsx: xlsxOutcome
        )
    }

    /// Removes a local backup file, propagating any filesystem error to the caller.
    public static func deleteBackupFile(
        at url: URL,
        fileManager: FileManager = .default
    ) throws {
        try fileManager.removeItem(at: url)
    }
}

/// Dependency key controlling when timetable preview and PNG image export must regenerate.
public struct TimetableImageExportKey<ThemeKey: Hashable & Sendable>: Equatable, Hashable, Sendable {
    public let isLocalExport: Bool
    public let semesterId: String?
    public let week: Int
    public let showTeacher: Bool
    public let showPeriodTimes: Bool
    public let showWeekend: Bool
    public let useDarkScheme: Bool
    public let watermark: String
    public let exportScale: Double
    public let theme: ThemeKey
    public let defaultBlockMinutes: Int
    public let snapshotRevision: UInt64

    public init(
        isLocalExport: Bool,
        semesterId: String?,
        week: Int,
        showTeacher: Bool,
        showPeriodTimes: Bool,
        showWeekend: Bool,
        useDarkScheme: Bool,
        watermark: String,
        exportScale: Double,
        theme: ThemeKey,
        defaultBlockMinutes: Int = 45,
        snapshotRevision: UInt64
    ) {
        self.isLocalExport = isLocalExport
        self.semesterId = semesterId
        self.week = week
        self.showTeacher = showTeacher
        self.showPeriodTimes = showPeriodTimes
        self.showWeekend = showWeekend
        self.useDarkScheme = useDarkScheme
        self.watermark = watermark
        self.exportScale = exportScale
        self.theme = theme
        self.defaultBlockMinutes = defaultBlockMinutes
        self.snapshotRevision = snapshotRevision
    }
}

/// Dependency key controlling when `.xlsx`, `.ics`, and `.json` document exports must regenerate.
public struct TimetableDocumentExportKey: Equatable, Hashable, Sendable {
    public let isLocalExport: Bool
    public let semesterId: String?
    public let showTeacher: Bool
    public let shareDisplayName: String
    public let snapshotRevision: UInt64

    public init(
        isLocalExport: Bool,
        semesterId: String?,
        showTeacher: Bool,
        shareDisplayName: String,
        snapshotRevision: UInt64
    ) {
        self.isLocalExport = isLocalExport
        self.semesterId = semesterId
        self.showTeacher = showTeacher
        self.shareDisplayName = shareDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.snapshotRevision = snapshotRevision
    }
}
