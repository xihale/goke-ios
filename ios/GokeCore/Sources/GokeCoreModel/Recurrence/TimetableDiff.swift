import Foundation

public enum TimetableDiffCellKind: String, Sendable, Hashable, Codable {
    case normal
    case added
    case modified
    case removed
}

public struct TimetableDiffCell: Sendable, Hashable {
    public let occ: CourseOccurrence
    public let kind: TimetableDiffCellKind

    public init(occ: CourseOccurrence, kind: TimetableDiffCellKind) {
        self.occ = occ
        self.kind = kind
    }
}

/// Time conflict between an incoming preview course and an existing course.
public struct PreviewConflict: Sendable, Hashable, Identifiable {
    public var id: String {
        "\(week)-\(dayOfWeek)-\(startPeriod)-\(endPeriod)-\(incomingCourseId)-\(existingName)"
    }
    public let week: Int
    public let dayOfWeek: Int
    public let startPeriod: Int
    public let endPeriod: Int
    public let incomingCourseId: String
    public let incomingName: String
    public let existingName: String

    public init(
        week: Int,
        dayOfWeek: Int,
        startPeriod: Int,
        endPeriod: Int,
        incomingCourseId: String,
        incomingName: String,
        existingName: String
    ) {
        self.week = week
        self.dayOfWeek = dayOfWeek
        self.startPeriod = startPeriod
        self.endPeriod = endPeriod
        self.incomingCourseId = incomingCourseId
        self.incomingName = incomingName
        self.existingName = existingName
    }
}

/// Computes weekly timetable diff cells and conflict details between a `before` snapshot and a preview `after` snapshot.
public enum TimetableDiff {
    private static func occurrences(in snapshot: AppSnapshot, week: Int) -> [CourseOccurrence] {
        let live = snapshot.live()
        guard let sem = live.currentSemester else { return [] }
        return CourseExpander.occurrencesInWeek(
            semester: sem,
            courses: live.courses,
            exceptions: live.exceptions,
            week: week
        )
    }

    private static func signature(_ o: CourseOccurrence) -> String {
        "\(o.course.id)|\(o.date)|\(o.startPeriod)|\(o.endPeriod)|\(o.room)|\(o.course.name)"
    }

    public static func week(
        before: AppSnapshot,
        after: AppSnapshot?,
        week: Int
    ) -> [TimetableDiffCell] {
        let b = occurrences(in: before, week: week)
        guard let after else {
            return b.map { TimetableDiffCell(occ: $0, kind: .normal) }
        }
        let a = occurrences(in: after, week: week)
        let aSigs = Set(a.map(signature))
        let bSigs = Set(b.map(signature))
        let oldIds = Set(before.live().courses.map(\.id))

        let beforeCells = b.map { occ in
            TimetableDiffCell(occ: occ, kind: aSigs.contains(signature(occ)) ? .normal : .removed)
        }
        let afterCells = a
            .filter { !bSigs.contains(signature($0)) }
            .map { occ in
                TimetableDiffCell(occ: occ, kind: oldIds.contains(occ.course.id) ? .modified : .added)
            }
        return beforeCells + afterCells
    }

    public static func previewConflicts(
        before: AppSnapshot,
        after: AppSnapshot
    ) -> [PreviewConflict] {
        guard let sem = after.live().currentSemester ?? before.live().currentSemester else {
            return []
        }
        var out: [PreviewConflict] = []
        var seen = Set<String>()
        for w in 1...max(1, sem.totalWeeks) {
            let cells = week(before: before, after: after, week: w)
            let incoming = cells.filter { $0.kind == .added || $0.kind == .modified }
            if incoming.isEmpty { continue }
            let existing = cells.filter { $0.kind == .normal }
            if existing.isEmpty { continue }
            for inc in incoming {
                let io = inc.occ
                for ex in existing {
                    let eo = ex.occ
                    if eo.course.id == io.course.id { continue }
                    if eo.date != io.date { continue }
                    if eo.startPeriod <= io.endPeriod && io.startPeriod <= eo.endPeriod {
                        let conflict = PreviewConflict(
                            week: w,
                            dayOfWeek: io.date.dayOfWeek,
                            startPeriod: max(io.startPeriod, eo.startPeriod),
                            endPeriod: min(io.endPeriod, eo.endPeriod),
                            incomingCourseId: io.course.id,
                            incomingName: io.course.name,
                            existingName: eo.course.name
                        )
                        if seen.insert(conflict.id).inserted {
                            out.append(conflict)
                        }
                    }
                }
            }
        }
        return out.sorted { lhs, rhs in
            if lhs.week != rhs.week { return lhs.week < rhs.week }
            if lhs.dayOfWeek != rhs.dayOfWeek { return lhs.dayOfWeek < rhs.dayOfWeek }
            if lhs.startPeriod != rhs.startPeriod { return lhs.startPeriod < rhs.startPeriod }
            return lhs.existingName < rhs.existingName
        }
    }

    public static func weekOfDate(in snapshot: AppSnapshot, date: LocalDate) -> Int? {
        snapshot.live().currentSemester.map { SemesterCalendar(semester: $0).weekOf(date) }
    }
}
