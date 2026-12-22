import Foundation
import GokeCoreModel

// MARK: - WakeUp (.wakeup_schedule) Timetable Importer

/// Parsed result of a WakeUp `.wakeup_schedule` export file.
public struct WakeUpImport: Sendable, Hashable {
    public let timetable: TimetableImport
    public let tableName: String?
    public let week1Monday: LocalDate?
    public let totalWeeks: Int?
    public let periods: [PeriodTime]

    public init(
        timetable: TimetableImport,
        tableName: String? = nil,
        week1Monday: LocalDate? = nil,
        totalWeeks: Int? = nil,
        periods: [PeriodTime] = []
    ) {
        self.timetable = timetable
        self.tableName = tableName
        self.week1Monday = week1Monday
        self.totalWeeks = totalWeeks
        self.periods = periods
    }
}

/// Pure-Swift importer for WakeUp `.wakeup_schedule` 5-line JSON files:
/// - Line 1: table display config JSON object
/// - Line 2: `[TimeDetailBean]` period schedule JSON array
/// - Line 3: `TableBean` semester metadata JSON object (`startDate`, `maxWeek`, `tableName`)
/// - Line 4: `[CourseBaseBean]` course metadata JSON array (`id`, `courseName`, `note`)
/// - Line 5: `[CourseDetailBean]` course slot JSON array (`id`, `day`, `startNode`, `step`, `startWeek`, `endWeek`, `type`, `room`, `teacher`, `ownTime`, `startTime`, `endTime`)
public enum WakeUpImporter {
    private struct CourseBase {
        let name: String
        let note: String
    }

    private struct SlotKey: Hashable {
        let name: String
        let teacher: String
        let room: String
        let dayOfWeek: Int
        let startPeriod: Int
        let endPeriod: Int
        let startTime: String?
        let endTime: String?
        let note: String
    }

    public static func looksLikeWakeUp(_ text: String) -> Bool {
        let lines = nonBlankLines(text)
        guard lines.count >= 5 else { return false }
        return lines[0].hasPrefix("{") && lines[0].hasSuffix("}")
            && lines[1].hasPrefix("[") && lines[1].hasSuffix("]")
            && lines[2].hasPrefix("{") && lines[2].hasSuffix("}")
            && lines[3].hasPrefix("[") && lines[3].hasSuffix("]")
            && lines[4].hasPrefix("[") && lines[4].hasSuffix("]")
    }

    public static func `import`(
        text: String,
        semester: Semester,
        now: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        idGenerator: () -> String = { UUID().uuidString.lowercased() }
    ) -> ImportResult<WakeUpImport> {
        let lines = nonBlankLines(text)
        guard lines.count >= 5 else {
            return .failure("not_wakeup_schedule")
        }

        guard let periodArray = parseJSONArray(lines[1]),
              let tableObject = parseJSONObject(lines[2]),
              let baseArray = parseJSONArray(lines[3]),
              let detailArray = parseJSONArray(lines[4])
        else {
            return .failure("bad_wakeup_json")
        }

        var warnings: [String] = []

        // Line 2: period schedule
        var periodByIndex: [Int: PeriodTime] = [:]
        for rawItem in periodArray {
            guard let item = rawItem as? [String: Any],
                  let node = intValue(item["node"]),
                  node >= 1,
                  let startRaw = stringValue(item["startTime"]),
                  let endRaw = stringValue(item["endTime"]),
                  let start = LocalTime.parse(startRaw),
                  let end = LocalTime.parse(endRaw),
                  start < end
            else {
                continue
            }
            if periodByIndex[node] == nil {
                periodByIndex[node] = PeriodTime(index: node, start: start, end: end)
            }
        }
        let periods = periodByIndex.values.sorted { $0.index < $1.index }

        // Line 3: semester metadata
        let rawTableName = stringValue(tableObject["tableName"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        let tableName = (rawTableName?.isEmpty == false) ? rawTableName : nil
        let rawStartDate = stringValue(tableObject["startDate"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        let week1Monday: LocalDate?
        if let rawStartDate, !rawStartDate.isEmpty {
            if let parsedDate = LocalDate.parse(rawStartDate) {
                week1Monday = parsedDate.startOfWeekMonday
            } else {
                warnings.append("bad_start_date:\(rawStartDate)")
                week1Monday = nil
            }
        } else {
            week1Monday = nil
        }

        let rawMaxWeek = intValue(tableObject["maxWeek"])
        let suggestedTotalWeeks: Int? = rawMaxWeek.flatMap { (1...60).contains($0) ? $0 : nil }

        // Line 4: course base metadata
        var bases: [Int: CourseBase] = [:]
        for rawItem in baseArray {
            guard let item = rawItem as? [String: Any],
                  let id = intValue(item["id"]),
                  let rawName = stringValue(item["courseName"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawName.isEmpty
            else {
                continue
            }
            let note = stringValue(item["note"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            bases[id] = CourseBase(name: rawName, note: note)
        }

        // Line 5: course slots
        var slotWeeks: [SlotKey: Set<Int>] = [:]
        var slotOrder: [SlotKey] = []
        var skipped: [String] = []

        for (idx, rawItem) in detailArray.enumerated() {
            guard let item = rawItem as? [String: Any],
                  let id = intValue(item["id"]),
                  let base = bases[id]
            else {
                skipped.append("slot_\(idx + 1)_missing_course")
                continue
            }

            guard let day = intValue(item["day"]), (1...7).contains(day) else {
                skipped.append("\(base.name):bad_day")
                continue
            }
            guard let startNode = intValue(item["startNode"]), startNode >= 1 else {
                skipped.append("\(base.name):bad_start_node")
                continue
            }
            let step = max(1, intValue(item["step"]) ?? 1)
            let endPeriod = startNode + step - 1

            guard let startWeek = intValue(item["startWeek"]),
                  let endWeek = intValue(item["endWeek"]),
                  startWeek >= 1,
                  endWeek >= startWeek,
                  endWeek <= 60
            else {
                skipped.append("\(base.name):bad_weeks")
                continue
            }

            let weekType = intValue(item["type"]) ?? 0
            var weeks = Set<Int>()
            for w in startWeek...endWeek {
                switch weekType {
                case 1:
                    if w % 2 != 0 { weeks.insert(w) }
                case 2:
                    if w % 2 == 0 { weeks.insert(w) }
                default:
                    weeks.insert(w)
                }
            }
            guard !weeks.isEmpty else {
                skipped.append("\(base.name):empty_weeks")
                continue
            }

            let room = stringValue(item["room"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let teacher = stringValue(item["teacher"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let ownTime = boolValue(item["ownTime"]) ?? false

            var customStart: String?
            var customEnd: String?
            if ownTime,
               let sRaw = stringValue(item["startTime"]),
               let eRaw = stringValue(item["endTime"]),
               let sTime = LocalTime.parse(sRaw),
               let eTime = LocalTime.parse(eRaw),
               sTime < eTime {
                customStart = sTime.description
                customEnd = eTime.description
            }

            let key = SlotKey(
                name: base.name,
                teacher: teacher,
                room: room,
                dayOfWeek: day,
                startPeriod: startNode,
                endPeriod: endPeriod,
                startTime: customStart,
                endTime: customEnd,
                note: base.note
            )
            if slotWeeks[key] == nil {
                slotOrder.append(key)
            }
            slotWeeks[key, default: []].formUnion(weeks)
        }

        if !skipped.isEmpty {
            warnings.append(contentsOf: skipped)
        }

        guard !slotOrder.isEmpty else {
            return .failure("no_courses", warnings: warnings)
        }

        let sortedKeys = slotOrder.sorted { a, b in
            if a.dayOfWeek != b.dayOfWeek { return a.dayOfWeek < b.dayOfWeek }
            if a.startPeriod != b.startPeriod { return a.startPeriod < b.startPeriod }
            if a.endPeriod != b.endPeriod { return a.endPeriod < b.endPeriod }
            return a.name < b.name
        }

        let colors = Palette.assign(names: sortedKeys.map(\.name))
        let courses: [Course] = sortedKeys.map { k in
            Course(
                id: idGenerator(),
                semesterId: semester.id,
                name: k.name,
                teacher: k.teacher,
                room: k.room,
                dayOfWeek: k.dayOfWeek,
                startPeriod: k.startPeriod,
                endPeriod: k.endPeriod,
                weeks: slotWeeks[k] ?? [],
                colorIndex: colors[k.name] ?? 0,
                note: k.note,
                source: .IMPORT,
                updatedAt: now,
                startTime: k.startTime,
                endTime: k.endTime
            )
        }

        let maxWeek = courses.flatMap(\.weeks).max() ?? 1
        let effectiveLimit = suggestedTotalWeeks ?? semester.totalWeeks
        if maxWeek > effectiveLimit {
            warnings.append("weeks_exceed:\(maxWeek)")
        }

        let imported = WakeUpImport(
            timetable: TimetableImport(courses: courses, maxWeek: maxWeek, skipped: skipped),
            tableName: tableName,
            week1Monday: week1Monday,
            totalWeeks: suggestedTotalWeeks,
            periods: periods
        )
        return ImportResult(value: imported, warnings: warnings)
    }

    // MARK: - JSON Helpers

    private static func nonBlankLines(_ text: String) -> [String] {
        var cleaned = text
        if cleaned.hasPrefix("\u{FEFF}") {
            cleaned.removeFirst()
        }
        return cleaned
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func parseJSONObject(_ line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        return obj
    }

    private static func parseJSONArray(_ line: String) -> [Any]? {
        guard let data = line.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [Any]
        else {
            return nil
        }
        return arr
    }

    private static func stringValue(_ raw: Any?) -> String? {
        if let s = raw as? String { return s }
        if let n = raw as? NSNumber { return n.stringValue }
        return nil
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let n = raw as? Int { return n }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func boolValue(_ raw: Any?) -> Bool? {
        if let b = raw as? Bool { return b }
        if let n = raw as? NSNumber { return n.boolValue }
        if let s = raw as? String {
            switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: return nil
            }
        }
        return nil
    }
}
