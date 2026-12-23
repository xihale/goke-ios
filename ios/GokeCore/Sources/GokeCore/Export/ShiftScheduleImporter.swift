import Foundation
import GokeCoreModel

/// Single merged shift entry for a person on a specific date.
public struct ShiftEntry: Sendable, Hashable {
    public let date: LocalDate
    public let startPeriod: Int
    public let endPeriod: Int
    public let person: String

    public init(date: LocalDate, startPeriod: Int, endPeriod: Int, person: String) {
        self.date = date
        self.startPeriod = startPeriod
        self.endPeriod = endPeriod
        self.person = person
    }
}

/// Parsed multi-week shift schedule with people ordered by shift count descending, then first appearance.
public struct ParsedShiftSchedule: Sendable, Hashable {
    public let entries: [ShiftEntry]
    public let people: [String]
    public let shiftCounts: [String: Int]

    public init(entries: [ShiftEntry], people: [String], shiftCounts: [String: Int]) {
        self.entries = entries
        self.people = people
        self.shiftCounts = shiftCounts
    }
}

public enum ShiftMatchSource: String, Sendable, Hashable {
    case remembered
    case shareName
    case onlyOne
}

public struct ShiftPersonMatch: Sendable, Hashable {
    public let name: String
    public let source: ShiftMatchSource

    public init(name: String, source: ShiftMatchSource) {
        self.name = name
        self.source = source
    }
}

/// Non-destructive shift import plan for a chosen person.
public struct ShiftPlan: Sendable, Hashable {
    public let changeSet: ChangeSet
    public let shiftCount: Int
    public let dateRange: ClosedRange<LocalDate>?
    public let skippedDates: [LocalDate]
    public let maxWeek: Int

    public init(
        changeSet: ChangeSet,
        shiftCount: Int,
        dateRange: ClosedRange<LocalDate>?,
        skippedDates: [LocalDate],
        maxWeek: Int
    ) {
        self.changeSet = changeSet
        self.shiftCount = shiftCount
        self.dateRange = dateRange
        self.skippedDates = skippedDates
        self.maxWeek = maxWeek
    }
}

/// Multi-week shift schedule importer supporting `.xlsx` workbooks and CSV/TSV text.
/// Handles repeated weekly header rows, multi-sheet workbooks, merged cell expansion,
/// text dates & Excel serial dates, consecutive period merging, person auto-matching,
/// and non-destructive `ChangeSet` planning with `EventKind.SHIFT`.
public enum ShiftScheduleImporter {
    private static let excelEpoch = LocalDate(year: 1899, month: 12, day: 30)
    private static let minExcelSerial: Int64 = 36526  // 2000-01-01
    private static let maxExcelSerial: Int64 = 73050  // 2099-12-31

    private static let excelSerialRegex = try! NSRegularExpression(pattern: #"^(\d{5})(?:\.\d+)?$"#)
    private static let dateRegex = try! NSRegularExpression(
        pattern: #"(?:(\d{4})[/\-.年])?(\d{1,2})[/\-.月](\d{1,2})[日号]?"#)
    private static let nonPeriodDateHintRegex = try! NSRegularExpression(pattern: #"[/月.年]|\d{4}"#)
    private static let periodRangeRegex = try! NSRegularExpression(
        pattern: #"^\D*(\d{1,2})\s*[-~～—–至到]\s*(\d{1,2})(?!\s*[:：])"#)
    private static let periodRegex = try! NSRegularExpression(pattern: #"^\D*(\d+)"#)
    private static let personSplitRegex = try! NSRegularExpression(pattern: #"[/、,&，;；\r\n]+"#)
    private static let clockRangeRegex = try! NSRegularExpression(pattern: #"\d{1,2}:\d{2}\s*[-–~]\s*\d{1,2}:\d{2}"#)
    private static let weekSheetRegex = try! NSRegularExpression(pattern: #"^第\d+周$"#)
    private static let roomHintRegex = try! NSRegularExpression(pattern: #"(\d|[教实楼室馆厅场区号]|\b[A-Za-z]-?\d)"#)
    private static let weekdayRegex = try! NSRegularExpression(pattern: #"(?:星期|周)([一二三四五六日天])"#)

    private static let weekdayMap: [String: Int] = [
        "一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "日": 7, "天": 7,
    ]

    private struct RawSlot {
        let date: LocalDate
        let period: Int
        let person: String
    }

    private struct SlotKey: Hashable {
        let dow: Int
        let sp: Int
        let ep: Int
    }

    public static func isZipData(_ data: Data) -> Bool {
        data.count >= 4 && data[data.startIndex] == 0x50 && data[data.startIndex + 1] == 0x4B
    }

    public static func looksLikeShiftCsv(_ text: String) -> Bool {
        let rows = parseRows(text)
        guard rows.count >= 2 else { return false }
        var hasHeader = false
        var hasPeriodRow = false
        for row in rows {
            guard row.count >= 2 else { continue }
            let dateCols = row.dropFirst().filter { looksLikeDateCell($0) }.count
            if dateCols >= 2 {
                hasHeader = true
            } else if hasHeader && parsePeriods(row[0]) != nil {
                hasPeriodRow = true
                break
            }
        }
        return hasHeader && hasPeriodRow
    }

    /// Detects whether `.xlsx` bytes represent a shift schedule (excluding standard multi-line course timetable exports).
    public static func looksLikeShiftXlsx(_ data: Data) -> Bool {
        guard isZipData(data) else { return false }
        guard let sheets = XlsxReader.read(data: data).value, !sheets.isEmpty else {
            return false
        }

        var hasShiftStructure = false
        var hasClockPeriodLabels = false
        var dataCells: [String] = []

        for sheet in sheets {
            let (candidateRows, colsByRow) = candidateRowsAndCols(for: sheet)
            guard candidateRows.count >= 2 else { continue }

            var dateCols: [Int] = []
            var headerRow = 0
            var firstDateCol = 2

            for r in candidateRows {
                var foundCols: [Int] = []
                var distinctTokens = Set<String>()
                for c in colsByRow[r] ?? [] {
                    let text = rawHeaderText(sheet: sheet, r: r, c: c)
                    if looksLikeDateCell(text) {
                        foundCols.append(c)
                        distinctTokens.insert(text.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }
                if foundCols.count >= 2 && distinctTokens.count >= 2 {
                    dateCols = foundCols
                    headerRow = r
                    firstDateCol = foundCols.first ?? 2
                    continue
                }
                if dateCols.isEmpty { continue }

                if let labelRaw = findLabelCellText(sheet: sheet, r: r, firstDateCol: firstDateCol),
                    firstMatch(clockRangeRegex, in: labelRaw) != nil
                {
                    hasClockPeriodLabels = true
                }
                guard parseRowPeriods(sheet: sheet, r: r, firstDateCol: firstDateCol) != nil else { continue }
                hasShiftStructure = true

                for col in dateCols {
                    let cell = resolveDataCellText(
                        sheet: sheet, r: r, col: col, headerRow: headerRow, firstDateCol: firstDateCol)
                    if !cell.isEmpty { dataCells.append(cell) }
                }
            }
        }

        guard hasShiftStructure, !dataCells.isEmpty else { return false }
        if dataCells.contains(where: { $0.contains("───") }) { return false }
        if sheets.count >= 8
            && sheets.allSatisfy({
                fullMatch(weekSheetRegex, in: $0.name.trimmingCharacters(in: .whitespacesAndNewlines))
            }) && hasClockPeriodLabels
        {
            return false
        }
        let courseLikeCount = dataCells.filter { looksLikeCourseCard($0) }.count
        if courseLikeCount * 2 >= dataCells.count { return false }
        return true
    }

    public static func parseXlsx(data: Data, semester: Semester) -> ParsedShiftSchedule? {
        guard isZipData(data) else { return nil }
        guard let sheets = XlsxReader.read(data: data).value else { return nil }
        return parseXlsxSheets(sheets, semester: semester)
    }

    public static func parseXlsxSheets(_ sheets: [XlsxSheet], semester: Semester) -> ParsedShiftSchedule? {
        guard !sheets.isEmpty else { return nil }
        let semStart = semester.week1Monday.startOfWeekMonday
        let semEnd = semStart.addingWeeks(semester.totalWeeks).addingDays(-1)
        let semMid = semStart.addingDays((semester.totalWeeks * 7) / 2)

        var raw: [RawSlot] = []
        var firstOrder: [String: Int] = [:]

        for sheet in sheets {
            let (candidateRows, colsByRow) = candidateRowsAndCols(for: sheet)
            guard candidateRows.count >= 2 else { continue }

            var colDates: [(col: Int, date: LocalDate)] = []
            var headerRow = 0
            var firstDateCol = 2

            for r in candidateRows {
                var headerDates: [(col: Int, date: LocalDate)] = []
                for c in colsByRow[r] ?? [] {
                    let text = rawHeaderText(sheet: sheet, r: r, c: c)
                    if text.isEmpty { continue }
                    let aboveHint = r > 1 ? rawHeaderText(sheet: sheet, r: r - 1, c: c) : nil
                    if let date = parseHeaderDate(
                        text, semStart: semStart, semEnd: semEnd, semMid: semMid, weekdayHint: aboveHint)
                    {
                        headerDates.append((c, date))
                    }
                }
                let distinctDates = Set(headerDates.map(\.date))
                if headerDates.count >= 2 && distinctDates.count >= 2 {
                    colDates = headerDates
                    headerRow = r
                    firstDateCol = headerDates.map(\.col).min() ?? 2
                    continue
                }
                if colDates.isEmpty { continue }
                guard let periods = parseRowPeriods(sheet: sheet, r: r, firstDateCol: firstDateCol) else { continue }
                for (col, date) in colDates {
                    let cell = resolveDataCellText(
                        sheet: sheet, r: r, col: col, headerRow: headerRow, firstDateCol: firstDateCol)
                    if cell.isEmpty { continue }
                    for part in splitPeople(cell) {
                        if firstOrder[part] == nil {
                            firstOrder[part] = firstOrder.count
                        }
                        for p in periods {
                            raw.append(RawSlot(date: date, period: p, person: part))
                        }
                    }
                }
            }
        }
        return buildSchedule(raw: raw, firstOrder: firstOrder)
    }

    public static func parse(text: String, semester: Semester) -> ParsedShiftSchedule? {
        let rows = parseRows(text)
        guard !rows.isEmpty else { return nil }
        let semStart = semester.week1Monday.startOfWeekMonday
        let semEnd = semStart.addingWeeks(semester.totalWeeks).addingDays(-1)
        let semMid = semStart.addingDays((semester.totalWeeks * 7) / 2)

        var raw: [RawSlot] = []
        var firstOrder: [String: Int] = [:]
        var colDates: [(col: Int, date: LocalDate)] = []

        for row in rows {
            guard row.count >= 2 else { continue }
            let headerDates = parseHeaderDates(row: row, semStart: semStart, semEnd: semEnd, semMid: semMid)
            if headerDates.count >= 2 {
                colDates = headerDates
                continue
            }
            if colDates.isEmpty { continue }
            guard let periods = parsePeriods(row[0]) else { continue }
            for (col, date) in colDates {
                guard col < row.count else { continue }
                let cell = row[col].trimmingCharacters(in: .whitespacesAndNewlines)
                if cell.isEmpty { continue }
                for part in splitPeople(cell) {
                    if firstOrder[part] == nil {
                        firstOrder[part] = firstOrder.count
                    }
                    for p in periods {
                        raw.append(RawSlot(date: date, period: p, person: part))
                    }
                }
            }
        }
        return buildSchedule(raw: raw, firstOrder: firstOrder)
    }

    private static func buildSchedule(
        raw: [RawSlot],
        firstOrder: [String: Int]
    ) -> ParsedShiftSchedule? {
        guard !raw.isEmpty else { return nil }

        struct PersonDate: Hashable {
            let person: String
            let date: LocalDate
        }

        let grouped = Dictionary(grouping: raw, by: { PersonDate(person: $0.person, date: $0.date) })
        var entries: [ShiftEntry] = []
        for (key, slots) in grouped {
            let sorted = Array(Set(slots.map(\.period))).sorted()
            guard let first = sorted.first else { continue }
            var start = first
            var end = first
            for p in sorted.dropFirst() {
                if p == end + 1 {
                    end = p
                } else {
                    entries.append(ShiftEntry(date: key.date, startPeriod: start, endPeriod: end, person: key.person))
                    start = p
                    end = p
                }
            }
            entries.append(ShiftEntry(date: key.date, startPeriod: start, endPeriod: end, person: key.person))
        }
        entries.sort { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            if lhs.startPeriod != rhs.startPeriod { return lhs.startPeriod < rhs.startPeriod }
            return lhs.person < rhs.person
        }

        var counts: [String: Int] = [:]
        for entry in entries {
            counts[entry.person, default: 0] += 1
        }
        let people = firstOrder.keys.sorted { lhs, rhs in
            let lc = counts[lhs] ?? 0
            let rc = counts[rhs] ?? 0
            if lc != rc { return lc > rc }
            return (firstOrder[lhs] ?? Int.max) < (firstOrder[rhs] ?? Int.max)
        }
        return ParsedShiftSchedule(entries: entries, people: people, shiftCounts: counts)
    }

    /// Auto-matches person by priority: remembered name > share display name > only person in schedule.
    public static func matchPerson(
        people: [String],
        remembered: String,
        shareDisplayName: String = ""
    ) -> ShiftPersonMatch? {
        guard !people.isEmpty else { return nil }
        let rem = remembered.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rem.isEmpty {
            if let hit = people.first(where: { $0.caseInsensitiveCompare(rem) == .orderedSame }) {
                return ShiftPersonMatch(name: hit, source: .remembered)
            }
        }
        let share = shareDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !share.isEmpty {
            if let hit = people.first(where: { $0.caseInsensitiveCompare(share) == .orderedSame }) {
                return ShiftPersonMatch(name: hit, source: .shareName)
            }
            let contained = people.filter { $0.count >= 2 && share.localizedCaseInsensitiveContains($0) }
            if contained.count == 1 {
                return ShiftPersonMatch(name: contained[0], source: .shareName)
            }
        }
        if people.count == 1 {
            return ShiftPersonMatch(name: people[0], source: .onlyOne)
        }
        return nil
    }

    /// Resolves shift course title by priority: jobName > fallback ("勤工俭学"). Never uses imported file name.
    public static func resolveShiftTitle(
        jobName: String,
        fileName: String = "",
        fallback: String = "勤工俭学"
    ) -> String {
        _ = fileName
        let job = jobName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !job.isEmpty { return job }
        let fb = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        return fb.isEmpty ? "勤工俭学" : fb
    }

    /// Builds a non-destructive `ChangeSet` for the selected person: never removes existing courses,
    /// merges weeks into matching shift slots, and tags all shift courses with `EventKind.SHIFT`.
    public static func planForPerson(
        schedule: ParsedShiftSchedule,
        person: String,
        snapshot: AppSnapshot,
        semester: Semester,
        now: Int64,
        courseTitle: String,
        description: String
    ) -> ShiftPlan {
        let cal = SemesterCalendar(semester: semester)
        let mine = schedule.entries.filter { $0.person == person }
        var skipped: [LocalDate] = []
        var maxWeek = 0

        var slotOrder: [SlotKey] = []
        var bySlot: [SlotKey: Set<Int>] = [:]
        var validDates: [LocalDate] = []

        for entry in mine {
            let w = cal.weekOf(entry.date)
            if w > maxWeek { maxWeek = w }
            if !(1...semester.totalWeeks).contains(w) {
                skipped.append(entry.date)
                continue
            }
            validDates.append(entry.date)
            let key = SlotKey(dow: entry.date.dayOfWeek, sp: entry.startPeriod, ep: entry.endPeriod)
            if bySlot[key] == nil {
                slotOrder.append(key)
                bySlot[key] = []
            }
            bySlot[key]?.insert(w)
        }

        let existingShifts = snapshot.courses.filter {
            $0.deletedAt == nil
                && $0.semesterId == semester.id
                && $0.source == .IMPORT
                && ($0.isShift || $0.name == courseTitle)
        }
        let colorIndex = existingShifts.first?.colorIndex ?? (stablePositiveHash(courseTitle) % Palette.size)

        var changes: [Change] = []
        for slot in slotOrder {
            let weeks = bySlot[slot] ?? []
            if let match = existingShifts.first(where: {
                $0.dayOfWeek == slot.dow && $0.startPeriod == slot.sp && $0.endPeriod == slot.ep
            }) {
                let mergedWeeks = match.weeks.union(weeks)
                if mergedWeeks != match.weeks || !match.isShift {
                    var updated = match
                    updated.weeks = mergedWeeks
                    updated.kind = .SHIFT
                    updated.updatedAt = now
                    changes.append(.modify(before: .course(match), after: .course(updated)))
                }
            } else {
                let course = Course(
                    id: UUID().uuidString.lowercased(),
                    semesterId: semester.id,
                    name: courseTitle,
                    dayOfWeek: slot.dow,
                    startPeriod: slot.sp,
                    endPeriod: slot.ep,
                    weeks: weeks,
                    colorIndex: colorIndex,
                    source: .IMPORT,
                    updatedAt: now,
                    kind: .SHIFT
                )
                changes.append(.add(after: .course(course)))
            }
        }

        let dateRange: ClosedRange<LocalDate>?
        if let minD = validDates.min(), let maxD = validDates.max() {
            dateRange = minD...maxD
        } else {
            dateRange = nil
        }

        let cs = ChangeSet(
            id: UUID().uuidString.lowercased(),
            description: description,
            source: .IMPORT,
            createdAt: now,
            changes: changes
        )
        return ShiftPlan(
            changeSet: cs,
            shiftCount: validDates.count,
            dateRange: dateRange,
            skippedDates: Array(Set(skipped)).sorted(),
            maxWeek: maxWeek
        )
    }

    // MARK: - Private Parsing Helpers

    private static func stablePositiveHash(_ s: String) -> Int {
        var h: UInt32 = 2166136261
        for b in s.utf8 {
            h ^= UInt32(b)
            h = h &* 16777619
        }
        return Int(h & 0x7FFF_FFFF)
    }

    private static func splitPeople(_ cell: String) -> [String] {
        let ns = cell as NSString
        let matches = personSplitRegex.matches(in: cell, range: NSRange(location: 0, length: ns.length))
        var result: [String] = []
        var last = 0
        for m in matches {
            if m.range.location > last {
                let piece = ns.substring(with: NSRange(location: last, length: m.range.location - last))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { result.append(piece) }
            }
            last = m.range.location + m.range.length
        }
        if last < ns.length {
            let piece = ns.substring(from: last).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { result.append(piece) }
        }
        return result
    }

    private static func parseHeaderDates(
        row: [String],
        semStart: LocalDate,
        semEnd: LocalDate,
        semMid: LocalDate
    ) -> [(col: Int, date: LocalDate)] {
        var result: [(Int, LocalDate)] = []
        for i in 1..<row.count {
            if let date = parseHeaderDate(row[i], semStart: semStart, semEnd: semEnd, semMid: semMid) {
                result.append((i, date))
            }
        }
        return result
    }

    private static func parseHeaderDate(
        _ raw: String,
        semStart: LocalDate,
        semEnd: LocalDate,
        semMid: LocalDate,
        weekdayHint: String? = nil
    ) -> LocalDate? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if let serial = parseExcelSerialDate(s) { return serial }
        guard let m = firstMatch(dateRegex, in: s) else { return nil }
        let yearStr = group(m, at: 1, in: s) ?? ""
        guard let month = group(m, at: 2, in: s).flatMap(Int.init),
            let day = group(m, at: 3, in: s).flatMap(Int.init),
            (1...12).contains(month),
            (1...31).contains(day)
        else { return nil }

        if !yearStr.isEmpty, let y = Int(yearStr) {
            return LocalDate(validatingYear: y, month: month, day: day)
        }

        let dowMatch = firstMatch(weekdayRegex, in: s) ?? weekdayHint.flatMap { firstMatch(weekdayRegex, in: $0) }
        let expectedDow: Int? = dowMatch.flatMap { m in
            let target = firstMatch(weekdayRegex, in: s) != nil ? s : (weekdayHint ?? s)
            return group(m, at: 1, in: target).flatMap { weekdayMap[$0] }
        }

        let candidates = [semStart.year - 1, semStart.year, semStart.year + 1]
            .compactMap { LocalDate(validatingYear: $0, month: month, day: day) }
        guard !candidates.isEmpty else { return nil }

        return candidates.min { lhs, rhs in
            let lIn = (lhs >= semStart && lhs <= semEnd) ? 0 : 1
            let rIn = (rhs >= semStart && rhs <= semEnd) ? 0 : 1
            if lIn != rIn { return lIn < rIn }
            let lDow = (expectedDow == nil || lhs.dayOfWeek == expectedDow) ? 0 : 1
            let rDow = (expectedDow == nil || rhs.dayOfWeek == expectedDow) ? 0 : 1
            if lDow != rDow { return lDow < rDow }
            return abs(semMid.daysUntil(lhs)) < abs(semMid.daysUntil(rhs))
        }
    }

    private static func parseExcelSerialDate(_ raw: String) -> LocalDate? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let m = firstMatch(excelSerialRegex, in: s),
            let serialStr = group(m, at: 1, in: s),
            let serial = Int64(serialStr),
            serial >= minExcelSerial,
            serial <= maxExcelSerial
        else { return nil }
        return excelEpoch.addingDays(Int(serial))
    }

    private static func looksLikeDateCell(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return false }
        if parseExcelSerialDate(s) != nil { return true }
        guard let m = firstMatch(dateRegex, in: s),
            let month = group(m, at: 2, in: s).flatMap(Int.init),
            let day = group(m, at: 3, in: s).flatMap(Int.init),
            (1...12).contains(month),
            (1...31).contains(day)
        else { return false }
        let year = group(m, at: 1, in: s).flatMap(Int.init) ?? 2024
        return LocalDate(validatingYear: year, month: month, day: day) != nil
    }

    private static func looksLikeCourseCard(_ cell: String) -> Bool {
        let lines =
            cell
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard lines.count >= 2 else { return false }
        if lines.count >= 3 {
            return lines.contains { firstMatch(roomHintRegex, in: $0) != nil || $0.count >= 4 }
        }
        return lines.dropFirst().contains { firstMatch(roomHintRegex, in: $0) != nil }
    }

    private static func candidateRowsAndCols(for sheet: XlsxSheet) -> (rows: [Int], colsByRow: [Int: [Int]]) {
        var rows = Set<Int>()
        var colsByRow: [Int: [Int]] = [:]
        for coord in sheet.cells.keys {
            guard coord.row >= 1, coord.row <= XlsxReader.maxRow,
                coord.col >= 1, coord.col <= XlsxReader.maxCol
            else { continue }
            rows.insert(coord.row)
            colsByRow[coord.row, default: []].append(coord.col)
        }
        for merge in sheet.merges {
            guard merge.r1 >= 1, merge.r2 >= merge.r1, merge.r2 <= XlsxReader.maxRow,
                merge.c1 >= 1, merge.c2 >= merge.c1, merge.c2 <= XlsxReader.maxCol
            else { continue }
            for r in merge.r1...merge.r2 {
                rows.insert(r)
            }
        }
        for row in colsByRow.keys {
            colsByRow[row]?.sort()
        }
        return (rows.sorted(), colsByRow)
    }

    private static func rawHeaderText(sheet: XlsxSheet, r: Int, c: Int) -> String {
        if let m = sheet.mergeAt(row: r, col: c), m.r1 != r || m.c1 != c {
            return ""
        }
        return sheet.text(row: r, col: c).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func findLabelCellText(sheet: XlsxSheet, r: Int, firstDateCol: Int) -> String? {
        var c = max(1, firstDateCol - 1)
        while c >= 1 {
            let m = sheet.mergeAt(row: r, col: c)
            if let m, m.c2 >= firstDateCol { return nil }
            let raw = m.map { sheet.text(row: $0.r1, col: $0.c1) } ?? sheet.text(row: r, col: c)
            if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return raw }
            c -= 1
        }
        return nil
    }

    private static func parseRowPeriods(sheet: XlsxSheet, r: Int, firstDateCol: Int) -> ClosedRange<Int>? {
        var c = max(1, firstDateCol - 1)
        while c >= 1 {
            let m = sheet.mergeAt(row: r, col: c)
            if let m, m.c2 >= firstDateCol { return nil }
            let raw = m.map { sheet.text(row: $0.r1, col: $0.c1) } ?? sheet.text(row: r, col: c)
            if let range = parsePeriods(raw) {
                if let m, m.r2 > m.r1 {
                    let span = m.r2 - m.r1 + 1
                    let count = range.upperBound - range.lowerBound + 1
                    if span == count {
                        let p = range.lowerBound + (r - m.r1)
                        return p...p
                    }
                }
                return range
            }
            c -= 1
        }
        return nil
    }

    private static func resolveDataCellText(
        sheet: XlsxSheet,
        r: Int,
        col: Int,
        headerRow: Int,
        firstDateCol: Int
    ) -> String {
        if let m = sheet.mergeAt(row: r, col: col) {
            if m.r1 <= headerRow || m.c1 < firstDateCol { return "" }
            return sheet.text(row: m.r1, col: m.c1).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return sheet.text(row: r, col: col).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parsePeriods(_ raw: String) -> ClosedRange<Int>? {
        guard
            let first =
                raw
                .split(whereSeparator: \.isNewline)
                .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                .first(where: { !$0.isEmpty })
        else { return nil }

        if parseExcelSerialDate(first) != nil
            || firstMatch(nonPeriodDateHintRegex, in: first) != nil
            || firstMatch(weekdayRegex, in: first) != nil
        {
            return nil
        }
        if let m = firstMatch(periodRangeRegex, in: first),
            let a = group(m, at: 1, in: first).flatMap(Int.init),
            let b = group(m, at: 2, in: first).flatMap(Int.init),
            (1...20).contains(a),
            (a...20).contains(b)
        {
            return a...b
        }
        if let m = firstMatch(periodRegex, in: first),
            let single = group(m, at: 1, in: first).flatMap(Int.init),
            (1...20).contains(single)
        {
            return single...single
        }
        return nil
    }

    private static func parseRows(_ text: String) -> [[String]] {
        let clean = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let lines =
            clean
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                var s = String(line)
                if s.hasSuffix("\r") { s.removeLast() }
                return s
            }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !lines.isEmpty else { return [] }
        let delimiter: Character = lines.contains(where: { $0.contains(",") }) ? "," : "\t"
        return lines.map { parseCsvLine($0, delimiter: delimiter) }
    }

    private static func parseCsvLine(_ line: String, delimiter: Character) -> [String] {
        var out: [String] = []
        var current = ""
        var inQuotes = false
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\"" && inQuotes && i + 1 < chars.count && chars[i + 1] == "\"" {
                current.append("\"")
                i += 1
            } else if ch == "\"" {
                inQuotes.toggle()
            } else if ch == delimiter && !inQuotes {
                out.append(current)
                current = ""
            } else {
                current.append(ch)
            }
            i += 1
        }
        out.append(current)
        return out
    }

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> NSTextCheckingResult? {
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length))
    }

    private static func fullMatch(_ regex: NSRegularExpression, in text: String) -> Bool {
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return false }
        return m.range.location == 0 && m.range.length == ns.length
    }

    private static func group(_ match: NSTextCheckingResult, at index: Int, in text: String) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let range = match.range(at: index)
        guard range.location != NSNotFound else { return nil }
        return (text as NSString).substring(with: range)
    }
}
