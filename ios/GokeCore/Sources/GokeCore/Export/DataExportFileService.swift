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

/// Pure file-level helper for export preparation and backup deletion so errors are
/// surfaced explicitly instead of swallowed with `try?`.
public enum DataExportFileService {
    /// Prepares JSON backup, ICS calendar, and XLSX timetable files inside `directory`,
    /// capturing per-format errors rather than silently returning `nil`.
    public static func prepareExportFiles(
        fullSnapshot: AppSnapshot,
        liveSnapshot: AppSnapshot,
        includeTeacher: Bool,
        nowMillis: Int64,
        dateStamp: String,
        directory: URL = FileManager.default.temporaryDirectory
    ) -> PreparedExportFiles {
        let jsonOutcome: ExportFileOutcome
        do {
            let bundle = ExportBundle(exportedAt: nowMillis, snapshot: fullSnapshot)
            let encoded = try BackupCodec.encode(bundle, pretty: true)
            let url = directory.appendingPathComponent("goke-backup-\(dateStamp).json", isDirectory: false)
            try Data(encoded.utf8).write(to: url, options: .atomic)
            jsonOutcome = .ready(url)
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
