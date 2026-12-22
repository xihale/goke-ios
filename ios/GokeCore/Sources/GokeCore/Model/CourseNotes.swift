import Foundation
import GokeCoreModel

/// Parses and organizes course remarks by separating jxfw week-scoped entries
/// (`第X周：授课内容`) from user-authored general remarks.
public enum CourseNotes {
    public static let defaultMaxWeeks = 30

    public struct Parsed: Sendable, Hashable {
        public let currentWeekNotes: [String]
        public let generalNotes: [String]
        public let otherWeekLines: [String]

        public var focusedNotes: [String] {
            CourseNotes.deduplicate(currentWeekNotes + generalNotes)
        }

        public var hasOtherWeeks: Bool {
            !otherWeekLines.isEmpty
        }

        public init(
            currentWeekNotes: [String],
            generalNotes: [String],
            otherWeekLines: [String]
        ) {
            self.currentWeekNotes = currentWeekNotes
            self.generalNotes = generalNotes
            self.otherWeekLines = otherWeekLines
        }
    }

    private static let weekLineRegex = try! NSRegularExpression(pattern: #"^第([\d,\-]+)周：(.*)$"#)

    public static func parse(
        _ note: String,
        week: Int?,
        maxWeeks: Int = defaultMaxWeeks
    ) -> Parsed {
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedNote.isEmpty else {
            return Parsed(currentWeekNotes: [], generalNotes: [], otherWeekLines: [])
        }

        var currentWeek: [String] = []
        var general: [String] = []
        var otherWeeks: [String] = []

        for rawLine in note.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            guard let (weekSpec, text) = matchWeekLine(line) else {
                general.append(line)
                continue
            }
            let weeks = WeekSets.parse(weekSpec, total: maxWeeks).filter { (1...maxWeeks).contains($0) }
            if let week, weeks.contains(week) {
                if !text.isEmpty {
                    currentWeek.append(text)
                }
            } else {
                otherWeeks.append(line)
            }
        }

        return Parsed(
            currentWeekNotes: deduplicate(currentWeek),
            generalNotes: deduplicate(general),
            otherWeekLines: deduplicate(otherWeeks)
        )
    }

    public static func summaryForWeek(
        _ note: String,
        week: Int?,
        maxWeeks: Int = defaultMaxWeeks
    ) -> String {
        parse(note, week: week, maxWeeks: maxWeeks)
            .focusedNotes
            .joined(separator: "\n")
    }

    public static func isWeekLine(_ line: String) -> Bool {
        matchWeekLine(line.trimmingCharacters(in: .whitespacesAndNewlines)) != nil
    }

    public static func isCurrentWeekLine(
        _ line: String,
        week: Int?,
        maxWeeks: Int = defaultMaxWeeks
    ) -> Bool {
        guard let week,
            let (weekSpec, text) = matchWeekLine(line.trimmingCharacters(in: .whitespacesAndNewlines)),
            !text.isEmpty
        else {
            return false
        }
        let weeks = WeekSets.parse(weekSpec, total: maxWeeks).filter { (1...maxWeeks).contains($0) }
        return weeks.contains(week)
    }

    public static func stripWeekPrefix(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let (_, text) = matchWeekLine(trimmed) else { return trimmed }
        return text
    }

    public static func appendUserNote(
        existingNote: String,
        addition: String
    ) -> String {
        let clean = addition.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return existingNote }
        let cur = existingNote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cur.isEmpty else { return clean }
        let existingLines =
            cur
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if existingLines.contains(clean) {
            return existingNote
        }
        return "\(cur)\n\(clean)"
    }

    /// Splits a course note into two parts (`keptWeeks` and `splitWeeks`).
    /// General lines (without `第X周：` prefix) are kept on both sides; week-scoped lines are routed by week membership.
    public static func splitForWeeks(
        _ note: String,
        keptWeeks: Set<Int>,
        splitWeeks: Set<Int>,
        maxWeeks: Int = defaultMaxWeeks
    ) -> (kept: String, split: String) {
        guard !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ("", "")
        }
        var keptLines: [String] = []
        var splitLines: [String] = []

        for rawLine in note.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            guard let (weekSpec, text) = matchWeekLine(line) else {
                if !keptLines.contains(line) { keptLines.append(line) }
                if !splitLines.contains(line) { splitLines.append(line) }
                continue
            }
            guard !text.isEmpty else { continue }
            let weeks = Set(WeekSets.parse(weekSpec, total: maxWeeks).filter { (1...maxWeeks).contains($0) })
            let inKept = weeks.intersection(keptWeeks)
            let inSplit = weeks.intersection(splitWeeks)
            if !inKept.isEmpty {
                let formatted =
                    (keptWeeks.count == 1 && inKept == keptWeeks)
                    ? text
                    : "第\(WeekSets.format(inKept))周：\(text)"
                if !keptLines.contains(formatted) { keptLines.append(formatted) }
            }
            if !inSplit.isEmpty {
                let formatted =
                    (splitWeeks.count == 1 && inSplit == splitWeeks)
                    ? text
                    : "第\(WeekSets.format(inSplit))周：\(text)"
                if !splitLines.contains(formatted) { splitLines.append(formatted) }
            }
        }
        return (keptLines.joined(separator: "\n"), splitLines.joined(separator: "\n"))
    }

    /// Losslessly merges notes from multiple course segments.
    /// If all non-empty segments share the exact same note text, deduplicates directly;
    /// otherwise merges week-scoped and general notes, omitting the week prefix when an entry covers all merged weeks.
    public static func mergeNotes(
        _ segments: [(weeks: Set<Int>, note: String)],
        maxWeeks: Int = defaultMaxWeeks
    ) -> String {
        let nonEmpty: [(weeks: Set<Int>, note: String)] = segments.compactMap { seg in
            guard !seg.weeks.isEmpty else { return nil }
            return (seg.weeks, seg.note.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard !nonEmpty.isEmpty else { return "" }

        let distinctNotes = deduplicate(nonEmpty.map(\.note))
        if distinctNotes.count == 1, let single = distinctNotes.first {
            return single
        }

        var allWeeks = Set<Int>()
        for seg in nonEmpty {
            allWeeks.formUnion(seg.weeks)
        }

        var textOrder: [String] = []
        var weeksByText: [String: Set<Int>] = [:]
        for seg in nonEmpty where !seg.note.isEmpty {
            for rawLine in seg.note.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty else { continue }
                if let (weekSpec, text) = matchWeekLine(line) {
                    let parsed = Set(WeekSets.parse(weekSpec, total: maxWeeks).filter { (1...maxWeeks).contains($0) })
                    let ws = parsed.intersection(seg.weeks)
                    guard !text.isEmpty, !ws.isEmpty else { continue }
                    if weeksByText[text] == nil {
                        textOrder.append(text)
                        weeksByText[text] = []
                    }
                    weeksByText[text]?.formUnion(ws)
                } else {
                    if weeksByText[line] == nil {
                        textOrder.append(line)
                        weeksByText[line] = []
                    }
                    weeksByText[line]?.formUnion(seg.weeks)
                }
            }
        }
        guard !textOrder.isEmpty else { return "" }
        return textOrder.compactMap { text in
            guard let ws = weeksByText[text], !ws.isEmpty else { return nil }
            return ws == allWeeks ? text : "第\(WeekSets.format(ws))周：\(text)"
        }.joined(separator: "\n")
    }

    private static func matchWeekLine(_ line: String) -> (weekSpec: String, text: String)? {
        let ns = line as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = weekLineRegex.firstMatch(in: line, range: range),
            match.numberOfRanges >= 3
        else {
            return nil
        }
        let weekSpec = ns.substring(with: match.range(at: 1))
        let text = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
        return (weekSpec, text)
    }

    private static func deduplicate(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        out.reserveCapacity(items.count)
        for item in items where seen.insert(item).inserted {
            out.append(item)
        }
        return out
    }
}
