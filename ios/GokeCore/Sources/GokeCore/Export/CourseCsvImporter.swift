import Foundation
import GokeCoreModel

/// Universal 7-column course CSV/TSV importer and UTF-8 BOM template generator
/// matching WakeUp's CSV columns (`课程名称,星期,开始节数,结束节数,老师,地点,周数`).
public enum CourseCsvImporter {
    public static let templateFilename = "goke-course-template.csv"

    private static let utf8Bom = "\u{FEFF}"
    private static let minPeriod = 1
    private static let maxPeriod = 20
    private static let minWeek = 1
    private static let maxWeek = 52

    private static let nameHeaders: Set<String> = [
        "课程名称", "课程名", "课程", "course", "coursename", "name", "title",
    ]
    private static let dayHeaders: Set<String> = [
        "星期", "周几", "星期几", "day", "weekday", "dayofweek",
    ]
    private static let startHeaders: Set<String> = [
        "开始节数", "开始节次", "起始节", "起始节数", "开始节", "start", "startperiod", "startnode",
    ]
    private static let endHeaders: Set<String> = [
        "结束节数", "结束节次", "结束节", "end", "endperiod", "endnode",
    ]
    private static let periodHeaders: Set<String> = [
        "节次", "节数", "上课节次", "period", "periods", "node",
    ]
    private static let teacherHeaders: Set<String> = [
        "老师", "教师", "任课教师", "授课教师", "teacher", "instructor",
    ]
    private static let roomHeaders: Set<String> = [
        "地点", "教室", "上课地点", "room", "location", "classroom",
    ]
    private static let weeksHeaders: Set<String> = [
        "周数", "周次", "上课周数", "上课周次", "weeks", "week",
    ]

    private static let dayCharMap: [String: Int] = [
        "一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "日": 7, "天": 7,
    ]

    private static var weekRangeRegex: Regex<(Substring, Substring, Substring)> {
        /(\d{1,2})\s*[-~～—–至到]\s*(\d{1,2})/.asciiOnlyDigits()
    }
    private static var firstIntRegex: Regex<(Substring, Substring)> {
        /(\d{1,2})/.asciiOnlyDigits()
    }
    private static var periodPairRegex: Regex<(Substring, Substring, Substring)> {
        /(\d{1,2})\s*[-~～—–至到,，、]\s*(\d{1,2})/.asciiOnlyDigits()
    }
    private static var oddWordRegex: Regex<Substring> { /\bodd\b/.ignoresCase() }
    private static var evenWordRegex: Regex<Substring> { /\beven\b/.ignoresCase() }
    private static var weekSegmentSplitRegex: Regex<Substring> {
        #/[,，、;；\s]+/#.matchingSemantics(.unicodeScalar)
    }

    private struct ColumnMap {
        let name: Int
        let day: Int
        let start: Int?
        let end: Int?
        let period: Int?
        let teacher: Int?
        let room: Int?
        let weeks: Int
    }

    private struct RawEntry {
        let name: String
        let dayOfWeek: Int
        let startPeriod: Int
        let endPeriod: Int
        let teacher: String
        let room: String
        let weeks: Set<Int>
    }

    private struct CourseKey: Hashable {
        let name: String
        let room: String
        let teacher: String
        let dayOfWeek: Int
        let startPeriod: Int
        let endPeriod: Int
    }

    /// Generates a UTF-8 BOM CSV template with 7 WakeUp-compatible columns and 1 sample row.
    public static var templateCsv: String {
        "\(utf8Bom)课程名称,星期,开始节数,结束节数,老师,地点,周数\r\n高等数学,1,1,2,张老师,教1-201,1-16\r\n"
    }

    /// Raw UTF-8 bytes (with BOM) of the 7-column CSV template.
    public static var templateData: Data {
        Data(templateCsv.utf8)
    }

    /// Detects whether `text` has a valid course CSV/TSV header (mutually exclusive with shift CSVs).
    public static func looksLikeCourseCsv(_ text: String) -> Bool {
        let rows = parseCsvRows(text)
        guard let header = rows.first else { return false }
        return resolveColumns(header) != nil
    }

    /// Parses a course CSV/TSV string into a `TimetableImport` without throwing on malformed rows.
    public static func `import`(
        text: String,
        semester: Semester,
        now: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        idGenerator: () -> String = { UUID().uuidString }
    ) -> ImportResult<TimetableImport> {
        let rows = parseCsvRows(text)
        guard let header = rows.first else {
            return .failure("empty_csv")
        }
        guard let cols = resolveColumns(header) else {
            return .failure("missing_course_csv_header")
        }

        var warnings: [String] = []
        var skipped: [String] = []
        var entries: [RawEntry] = []

        for index in 1..<rows.count {
            let row = rows[index]
            if row.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                continue
            }
            let rowNum = index + 1

            let name = cell(row, at: cols.name)
            if name.isEmpty {
                warnings.append("第 \(rowNum) 行：缺少课程名称，已跳过")
                skipped.append("第 \(rowNum) 行")
                continue
            }

            let dayRaw = cell(row, at: cols.day)
            guard let dayOfWeek = parseDayOfWeek(dayRaw) else {
                warnings.append("第 \(rowNum) 行（\(name)）：星期「\(dayRaw)」无法识别，已跳过")
                skipped.append(name)
                continue
            }

            guard let (startPeriod, endPeriod) = parsePeriods(row: row, cols: cols) else {
                warnings.append("第 \(rowNum) 行（\(name)）：节次范围无效，已跳过")
                skipped.append(name)
                continue
            }

            let weeksRaw = cell(row, at: cols.weeks)
            let weeks = parseWeeks(weeksRaw)
            if weeks.isEmpty {
                warnings.append("第 \(rowNum) 行（\(name)）：周数「\(weeksRaw)」无效，已跳过")
                skipped.append(name)
                continue
            }

            let teacher = cols.teacher.map { cell(row, at: $0) } ?? ""
            let room = cols.room.map { cell(row, at: $0) } ?? ""

            entries.append(
                RawEntry(
                    name: name,
                    dayOfWeek: dayOfWeek,
                    startPeriod: startPeriod,
                    endPeriod: endPeriod,
                    teacher: teacher,
                    room: room,
                    weeks: weeks
                )
            )
        }

        guard !entries.isEmpty else {
            return .failure("no_courses", warnings: warnings)
        }

        let imported = buildTimetableImport(
            entries: entries,
            semester: semester,
            now: now,
            idGenerator: idGenerator,
            skipped: skipped
        )
        return ImportResult(value: imported, warnings: warnings)
    }

    static func parseDayOfWeek(_ raw: String) -> Int? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if let n = Int(s), (1...7).contains(n) {
            return n
        }
        let lower = s.lowercased()
        if lower.hasPrefix("mon") { return 1 }
        if lower.hasPrefix("tue") { return 2 }
        if lower.hasPrefix("wed") { return 3 }
        if lower.hasPrefix("thu") { return 4 }
        if lower.hasPrefix("fri") { return 5 }
        if lower.hasPrefix("sat") { return 6 }
        if lower.hasPrefix("sun") { return 7 }

        var stripped = s
        for prefix in ["星期", "周", "礼拜"] where stripped.hasPrefix(prefix) {
            stripped = String(stripped.dropFirst(prefix.count))
        }
        stripped = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        if let n = Int(stripped), (1...7).contains(n) {
            return n
        }
        return dayCharMap[stripped]
    }

    static func parseWeeks(_ raw: String) -> Set<Int> {
        let normalized =
            raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: "－", with: "-")
            .replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "～", with: "-")
            .replacingOccurrences(of: "~", with: "-")
        guard !normalized.isEmpty else { return [] }

        let parts =
            normalized
            .split(separator: weekSegmentSplitRegex)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let standaloneOdd = parts.contains { $0.firstMatch(of: firstIntRegex) == nil && hasOddMarker($0) }
        let standaloneEven = parts.contains { $0.firstMatch(of: firstIntRegex) == nil && hasEvenMarker($0) }

        var out: Set<Int> = []
        for token in parts {
            guard token.firstMatch(of: firstIntRegex) != nil else { continue }
            let tokenOdd = hasOddMarker(token)
            let tokenEven = hasEvenMarker(token)
            let filterOdd = tokenOdd || (!tokenEven && standaloneOdd && !standaloneEven)
            let filterEven = tokenEven || (!tokenOdd && standaloneEven && !standaloneOdd)

            if let match = token.firstMatch(of: weekRangeRegex),
                let a = Int(match.output.1),
                let b = Int(match.output.2),
                a >= minWeek, b >= a, b <= maxWeek
            {
                for w in a...b {
                    if filterOdd && w % 2 == 0 { continue }
                    if filterEven && w % 2 != 0 { continue }
                    out.insert(w)
                }
            } else if let match = token.firstMatch(of: firstIntRegex),
                let single = Int(match.output.1),
                (minWeek...maxWeek).contains(single)
            {
                if filterOdd && single % 2 == 0 { continue }
                if filterEven && single % 2 != 0 { continue }
                out.insert(single)
            }
        }
        return out
    }

    private static func hasOddMarker(_ text: String) -> Bool {
        text.contains("单") || text.firstMatch(of: oddWordRegex) != nil
    }

    private static func hasEvenMarker(_ text: String) -> Bool {
        text.contains("双") || text.firstMatch(of: evenWordRegex) != nil
    }

    private static func parsePeriods(row: [String], cols: ColumnMap) -> (Int, Int)? {
        let startRaw = cols.start.map { cell(row, at: $0) } ?? ""
        let endRaw = cols.end.map { cell(row, at: $0) } ?? ""
        let combinedRaw = cols.period.map { cell(row, at: $0) } ?? ""

        if !startRaw.isEmpty || !endRaw.isEmpty {
            let s = parsePeriodInt(startRaw)
            let e = parsePeriodInt(endRaw)
            if let s, let e {
                return (s >= minPeriod && e >= s && e <= maxPeriod) ? (s, e) : nil
            }
            if let s, endRaw.isEmpty {
                if let match = startRaw.firstMatch(of: periodPairRegex),
                    let a = Int(match.output.1),
                    let b = Int(match.output.2),
                    a >= minPeriod, b >= a, b <= maxPeriod
                {
                    return (a, b)
                }
                return (minPeriod...maxPeriod).contains(s) ? (s, s) : nil
            }
            return nil
        }

        if !combinedRaw.isEmpty {
            if let match = combinedRaw.firstMatch(of: periodPairRegex),
                let a = Int(match.output.1),
                let b = Int(match.output.2),
                a >= minPeriod, b >= a, b <= maxPeriod
            {
                return (a, b)
            }
            if let single = parsePeriodInt(combinedRaw), (minPeriod...maxPeriod).contains(single) {
                return (single, single)
            }
        }
        return nil
    }

    private static func parsePeriodInt(_ raw: String) -> Int? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if let n = Int(s) { return n }
        if let match = s.firstMatch(of: firstIntRegex) {
            return Int(match.output.1)
        }
        return nil
    }

    private static func resolveColumns(_ header: [String]) -> ColumnMap? {
        guard header.count >= 4 else { return nil }
        var nameCol: Int?
        var dayCol: Int?
        var startCol: Int?
        var endCol: Int?
        var periodCol: Int?
        var teacherCol: Int?
        var roomCol: Int?
        var weeksCol: Int?

        for (idx, raw) in header.enumerated() {
            let key = normalizeHeader(raw)
            if nameCol == nil && nameHeaders.contains(key) {
                nameCol = idx
            } else if dayCol == nil && dayHeaders.contains(key) {
                dayCol = idx
            } else if startCol == nil && startHeaders.contains(key) {
                startCol = idx
            } else if endCol == nil && endHeaders.contains(key) {
                endCol = idx
            } else if periodCol == nil && periodHeaders.contains(key) {
                periodCol = idx
            } else if teacherCol == nil && teacherHeaders.contains(key) {
                teacherCol = idx
            } else if roomCol == nil && roomHeaders.contains(key) {
                roomCol = idx
            } else if weeksCol == nil && weeksHeaders.contains(key) {
                weeksCol = idx
            }
        }

        let hasPeriod = (startCol != nil && endCol != nil) || periodCol != nil
        guard let nameCol, let dayCol, hasPeriod, let weeksCol else {
            return nil
        }
        return ColumnMap(
            name: nameCol,
            day: dayCol,
            start: startCol,
            end: endCol,
            period: periodCol,
            teacher: teacherCol,
            room: roomCol,
            weeks: weeksCol
        )
    }

    private static func normalizeHeader(_ raw: String) -> String {
        let stripped = raw.hasPrefix(utf8Bom) ? String(raw.dropFirst()) : raw
        let lowered = stripped.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ignored = CharacterSet(charactersIn: " \t\r\n_-()（）")
        return String(lowered.unicodeScalars.filter { !ignored.contains($0) })
    }

    private static func cell(_ row: [String], at index: Int) -> String {
        guard index >= 0 && index < row.count else { return "" }
        return row[index].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func buildTimetableImport(
        entries: [RawEntry],
        semester: Semester,
        now: Int64,
        idGenerator: () -> String,
        skipped: [String]
    ) -> TimetableImport {
        var byKey: [CourseKey: Set<Int>] = [:]
        var keyOrder: [CourseKey] = []
        for entry in entries {
            let key = CourseKey(
                name: entry.name,
                room: entry.room,
                teacher: entry.teacher,
                dayOfWeek: entry.dayOfWeek,
                startPeriod: entry.startPeriod,
                endPeriod: entry.endPeriod
            )
            if byKey[key] == nil {
                keyOrder.append(key)
            }
            byKey[key, default: []].formUnion(entry.weeks)
        }

        let colors = Palette.assign(names: keyOrder.map(\.name))
        let courses: [Course] = keyOrder.map { k in
            Course(
                id: idGenerator(),
                semesterId: semester.id,
                name: k.name,
                teacher: k.teacher,
                room: k.room,
                dayOfWeek: k.dayOfWeek,
                startPeriod: k.startPeriod,
                endPeriod: k.endPeriod,
                weeks: byKey[k] ?? [],
                colorIndex: colors[k.name] ?? 0,
                source: .IMPORT,
                updatedAt: now
            )
        }
        let maxWeek = courses.flatMap(\.weeks).max() ?? 0
        return TimetableImport(courses: courses, maxWeek: maxWeek, skipped: skipped)
    }

    /// RFC 4180 CSV/TSV parser supporting quoted fields, escaped quotes, embedded commas/newlines,
    /// and automatic comma vs tab delimiter detection.
    static func parseCsvRows(_ text: String) -> [[String]] {
        let clean = text.hasPrefix(utf8Bom) ? String(text.dropFirst()) : text
        guard !clean.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let delimiter = detectDelimiter(clean)

        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        let chars = Array(clean)
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        field.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(ch)
                }
            } else if ch == "\"" && field.isEmpty {
                inQuotes = true
            } else if ch == delimiter {
                row.append(field)
                field = ""
            } else if ch == "\r\n" || ch == "\r" || ch == "\n" {
                if ch == "\r" && i + 1 < chars.count && chars[i + 1] == "\n" {
                    i += 1
                }
                row.append(field)
                field = ""
                if row.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                    rows.append(row)
                }
                row = []
            } else {
                field.append(ch)
            }
            i += 1
        }

        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            if row.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                rows.append(row)
            }
        }
        return rows
    }

    private static func detectDelimiter(_ text: String) -> Character {
        let firstLine =
            text
            .split(whereSeparator: \.isNewline)
            .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
            .map(String.init) ?? ""
        var commas = 0
        var tabs = 0
        var inQuotes = false
        for ch in firstLine {
            if ch == "\"" {
                inQuotes.toggle()
            } else if !inQuotes {
                if ch == "," { commas += 1 }
                if ch == "\t" { tabs += 1 }
            }
        }
        return tabs > commas ? "\t" : ","
    }
}
