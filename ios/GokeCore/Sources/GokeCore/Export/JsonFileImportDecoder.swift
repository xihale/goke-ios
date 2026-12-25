import Foundation
import GokeCoreModel

/// Result of classifying a JSON import file into either a single-semester `goke.timetable.v1`
/// timetable payload or a full `ExportBundle` (including legacy `mintcal-web` backups).
public enum JsonFileImportPayload: Sendable, Equatable {
    case sharedTimetable(SharedTimetableImport, warnings: [String])
    case backup(ExportBundle)
}

/// User-facing localized errors produced when decoding a JSON import file.
public enum JsonFileImportError: Error, Sendable, Equatable, LocalizedError {
    case emptyCourses
    case unsupportedFormat

    public var errorDescription: String? {
        switch self {
        case .emptyCourses:
            "该课表文件中没有可导入的课程。"
        case .unsupportedFormat:
            "无法识别该文件格式，支持 .xlsx、.wakeup_schedule、.ics、JSON 课表及 JSON 备份。"
        }
    }
}

/// Decodes text-based JSON import files, checking `goke.timetable.v1` shared timetables
/// before falling back to full `ExportBundle` / legacy `mintcal-web` backups.
public enum JsonFileImportDecoder {
    public static func decode(
        text: String,
        semester: Semester,
        now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> Result<JsonFileImportPayload, JsonFileImportError> {
        if let payload = try? SharedTimetable.fromJSON(text) {
            guard payload.schema == SharedTimetablePayload.schemaV1 else {
                return .failure(.unsupportedFormat)
            }
            let converted = SharedTimetable.toImport(payload: payload, semester: semester, now: now)
            if let imported = converted.value {
                return .success(.sharedTimetable(imported, warnings: converted.warnings))
            }
            if converted.error == "no_courses" {
                return .failure(.emptyCourses)
            }
            return .failure(.unsupportedFormat)
        }

        if let bundle = try? BackupCodec.decode(text) {
            return .success(.backup(bundle))
        }

        return .failure(.unsupportedFormat)
    }
}
