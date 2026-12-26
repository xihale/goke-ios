import Foundation
import GokeCoreModel

/// Full JSON backup envelope matching Android `ExportBundle`.
public struct ExportBundle: Sendable, Hashable, Codable {
    public var app: String
    public var version: Int
    public var exportedAt: Int64
    public var snapshot: AppSnapshot

    public init(
        app: String = "goke",
        version: Int = 1,
        exportedAt: Int64,
        snapshot: AppSnapshot
    ) {
        self.app = app
        self.version = version
        self.exportedAt = exportedAt
        self.snapshot = snapshot
    }

    private enum CodingKeys: String, CodingKey {
        case app, version, exportedAt, snapshot
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.app = try c.decodeIfPresent(String.self, forKey: .app) ?? "goke"
        self.version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        self.exportedAt = try c.decodeIfPresent(Int64.self, forKey: .exportedAt) ?? 0
        self.snapshot = try c.decode(AppSnapshot.self, forKey: .snapshot)
    }
}

/// Errors thrown when decoding a backup bundle fails validation.
public enum BackupCodecError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedVersion(found: Int, minSupported: Int, maxSupported: Int)

    public var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let found, _, _):
            return "不支持的备份版本（v\(found)），请先更新工课后再恢复"
        }
    }
}

/// JSON backup encoder/decoder supporting both Goke v1 `ExportBundle` and legacy `mintcal-web` record arrays.
public enum BackupCodec {
    public static let minSupportedVersion = 1
    public static let maxSupportedVersion = 1

    public static func encode(_ bundle: ExportBundle, pretty: Bool = true) throws -> String {
        try MintJSON.encodeToString(bundle, pretty: pretty)
    }

    public static func decode(_ text: String) throws -> ExportBundle {
        let data = Data(text.utf8)
        let decoder = MintJSON.makeDecoder()
        let root = try decoder.decode(JSONValue.self, from: data)
        if let obj = root.objectValue {
            try validateRawVersion(in: obj)
        }
        let bundle: ExportBundle
        if let obj = root.objectValue {
            if obj["snapshot"] != nil {
                bundle = try decoder.decode(ExportBundle.self, from: data)
            } else if obj["app"]?.stringValue == "mintcal-web", let recordsArray = obj["records"]?.arrayValue {
                bundle = decodeLegacyWeb(rootObject: obj, recordsArray: recordsArray)
            } else {
                bundle = try decoder.decode(ExportBundle.self, from: data)
            }
        } else {
            bundle = try decoder.decode(ExportBundle.self, from: data)
        }
        try validateVersion(bundle.version)
        return sanitize(bundle)
    }

    private static func validateRawVersion(in object: [String: JSONValue]) throws {
        guard let versionValue = object["version"] else { return }
        if case .int(let rawVersion) = versionValue {
            try validateVersion(Int(clamping: rawVersion))
        }
    }

    private static func validateVersion(_ version: Int) throws {
        guard (minSupportedVersion...maxSupportedVersion).contains(version) else {
            throw BackupCodecError.unsupportedVersion(
                found: version,
                minSupported: minSupportedVersion,
                maxSupported: maxSupportedVersion
            )
        }
    }

    private static func sanitize(_ bundle: ExportBundle) -> ExportBundle {
        var sanitized = bundle
        var coursesChanged = false
        var courses = sanitized.snapshot.courses
        for idx in courses.indices where courses[idx].attachments.contains(where: { !$0.hasSafeFileName }) {
            courses[idx].attachments = courses[idx].attachments.filter(\.hasSafeFileName)
            coursesChanged = true
        }
        if coursesChanged {
            sanitized.snapshot.courses = courses
        }
        var tasksChanged = false
        var tasks = sanitized.snapshot.tasks
        for idx in tasks.indices where tasks[idx].attachments.contains(where: { !$0.hasSafeFileName }) {
            tasks[idx].attachments = tasks[idx].attachments.filter(\.hasSafeFileName)
            tasksChanged = true
        }
        if tasksChanged {
            sanitized.snapshot.tasks = tasks
        }
        return sanitized
    }

    private static func decodeLegacyWeb(
        rootObject: [String: JSONValue],
        recordsArray: [JSONValue]
    ) -> ExportBundle {
        let exportedAt: Int64
        if let rawInt = rootObject["exportedAt"]?.int64Value {
            exportedAt = rawInt
        } else if let iso = rootObject["exportedAt"]?.stringValue,
            let parsedDate = parseISO8601(iso)
        {
            exportedAt = Int64(parsedDate.timeIntervalSince1970 * 1000)
        } else {
            exportedAt = 0
        }

        let encoder = MintJSON.makeEncoder()
        let decoder = MintJSON.makeDecoder()
        var semesters: [Semester] = []
        var courses: [Course] = []
        var exceptions: [CourseException] = []
        var events: [Event] = []
        var tasks: [GokeTask] = []
        var lists: [TaskList] = []
        var focusSessions: [FocusSession] = []

        for el in recordsArray {
            guard let elData = try? encoder.encode(el),
                let rec = try? decoder.decode(Record.self, from: elData)
            else { continue }
            switch rec {
            case .semester(let v): semesters.append(v)
            case .course(let v): courses.append(v)
            case .courseException(let v): exceptions.append(v)
            case .event(let v): events.append(v)
            case .task(let v): tasks.append(v)
            case .taskList(let v): lists.append(v)
            case .focusSession(let v): focusSessions.append(v)
            }
        }

        return ExportBundle(
            app: "mintcal-web",
            version: 1,
            exportedAt: exportedAt,
            snapshot: AppSnapshot(
                semesters: semesters,
                courses: courses,
                exceptions: exceptions,
                events: events,
                tasks: tasks,
                lists: lists,
                focusSessions: focusSessions
            )
        )
    }

    private static let isoWithFractionFormat = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let isoStandardFormat = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    private static func parseISO8601(_ text: String) -> Date? {
        (try? isoWithFractionFormat.parse(text)) ?? (try? isoStandardFormat.parse(text))
    }
}
