import Foundation

public enum TimetableDiffCellKind: String, Sendable, Hashable, Codable {
    case normal
    case added
    case modified
    case removed
}

/// Structured sync diff category: green added, blue modified, red removed.
public enum TimetableSyncDiffKind: String, Sendable, Hashable, Codable {
    case added
    case modified
    case removed
}

/// Per-field before/after diff for modified timetable entries.
public struct TimetableFieldDiff: Sendable, Hashable, Identifiable {
    public var id: String { "\(field):\(before)->\(after)" }
    public let field: String
    public let before: String
    public let after: String

    public init(field: String, before: String, after: String) {
        self.field = field
        self.before = before
        self.after = after
    }
}

/// A single structured timetable change produced by academic sync.
public struct TimetableSyncDiffEntry: Sendable, Hashable, Identifiable {
    public let id: String
    public let kind: TimetableSyncDiffKind
    public let courseName: String
    public let isExam: Bool
    public let summary: String
    public let weeks: Set<Int>
    public let fieldDiffs: [TimetableFieldDiff]

    public init(
        id: String,
        kind: TimetableSyncDiffKind,
        courseName: String,
        isExam: Bool = false,
        summary: String = "",
        weeks: Set<Int> = [],
        fieldDiffs: [TimetableFieldDiff] = []
    ) {
        self.id = id
        self.kind = kind
        self.courseName = courseName
        self.isExam = isExam
        self.summary = summary
        self.weeks = weeks
        self.fieldDiffs = fieldDiffs
    }
}

/// Structured timetable sync diff report built from a `ChangeSet`.
public struct TimetableSyncDiffReport: Sendable, Hashable {
    public let entries: [TimetableSyncDiffEntry]

    public init(entries: [TimetableSyncDiffEntry]) {
        self.entries = entries
    }

    public var addedCount: Int { entries.filter { $0.kind == .added }.count }
    public var modifiedCount: Int { entries.filter { $0.kind == .modified }.count }
    public var removedCount: Int { entries.filter { $0.kind == .removed }.count }
    public var isEmpty: Bool { entries.isEmpty }

    public var affectedWeeks: [Int] {
        Array(Set(entries.flatMap(\.weeks))).sorted()
    }

    public var notificationSummary: String {
        var parts: [String] = []
        if addedCount > 0 { parts.append("新增 \(addedCount) 项") }
        if modifiedCount > 0 { parts.append("修改 \(modifiedCount) 项") }
        if removedCount > 0 { parts.append("删除 \(removedCount) 项") }
        return parts.joined(separator: " · ")
    }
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

    private static func slotKey(_ o: CourseOccurrence) -> String {
        "\(o.course.id)|\(o.date)|\(o.startPeriod)|\(o.endPeriod)"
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
        let aSlotKeys = Set(a.map(slotKey))
        let oldIds = Set(before.live().courses.map(\.id))

        let beforeCells: [TimetableDiffCell] = b.compactMap { occ in
            if aSigs.contains(signature(occ)) {
                return TimetableDiffCell(occ: occ, kind: .normal)
            }
            // Same course in the same slot edited in-place (e.g. room or title changed):
            // suppress duplicate REMOVED cell so only the MODIFIED cell renders.
            if aSlotKeys.contains(slotKey(occ)) {
                return nil
            }
            return TimetableDiffCell(occ: occ, kind: .removed)
        }
        let afterCells =
            a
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

    private static let dayLabels = ["", "周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    private static func dayLabel(_ dow: Int) -> String {
        (dow >= 1 && dow < dayLabels.count) ? dayLabels[dow] : "周\(dow)"
    }

    private static func periodLabel(_ start: Int, _ end: Int) -> String {
        start == end ? "第\(start)节" : "\(start)–\(end)节"
    }

    private static func timeLabel(_ c: Course) -> String {
        let base = "\(dayLabel(c.dayOfWeek)) \(periodLabel(c.startPeriod, c.endPeriod))"
        if let st = c.startTime, !st.isEmpty, let et = c.endTime, !et.isEmpty {
            return "\(base) (\(st)–\(et))"
        }
        return base
    }

    private static func courseSummary(_ c: Course) -> String {
        var parts: [String] = [timeLabel(c)]
        if !c.room.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(c.room)
        }
        if !c.weeks.isEmpty {
            parts.append(WeekSets.format(c.weeks))
        }
        return parts.joined(separator: " · ")
    }

    private static func computeCourseFieldDiffs(before: Course, after: Course) -> [TimetableFieldDiff] {
        var diffs: [TimetableFieldDiff] = []
        if before.name != after.name {
            diffs.append(TimetableFieldDiff(field: "名称", before: before.name, after: after.name))
        }
        let bt = timeLabel(before)
        let at = timeLabel(after)
        if bt != at {
            diffs.append(TimetableFieldDiff(field: "时间", before: bt, after: at))
        }
        if before.room != after.room {
            diffs.append(
                TimetableFieldDiff(
                    field: "教室",
                    before: before.room.isEmpty ? "无" : before.room,
                    after: after.room.isEmpty ? "无" : after.room
                ))
        }
        if before.teacher != after.teacher {
            diffs.append(
                TimetableFieldDiff(
                    field: "教师",
                    before: before.teacher.isEmpty ? "无" : before.teacher,
                    after: after.teacher.isEmpty ? "无" : after.teacher
                ))
        }
        if before.weeks != after.weeks {
            diffs.append(
                TimetableFieldDiff(
                    field: "周次",
                    before: WeekSets.format(before.weeks),
                    after: WeekSets.format(after.weeks)
                ))
        }
        if before.note != after.note {
            diffs.append(
                TimetableFieldDiff(
                    field: "备注",
                    before: before.note.isEmpty ? "无" : before.note,
                    after: after.note.isEmpty ? "无" : after.note
                ))
        }
        return diffs
    }

    private static func buildExceptionFieldDiffs(parent: Course?, ex: CourseException) -> [TimetableFieldDiff] {
        var diffs: [TimetableFieldDiff] = []
        if let nw = ex.newWeek, nw != ex.week {
            diffs.append(TimetableFieldDiff(field: "周次", before: "第\(ex.week)周", after: "第\(nw)周"))
        }
        if let parent {
            let newDay = ex.newDayOfWeek ?? parent.dayOfWeek
            let newSp = ex.newStartPeriod ?? parent.startPeriod
            let newEp = ex.newEndPeriod ?? parent.endPeriod
            if newDay != parent.dayOfWeek || newSp != parent.startPeriod || newEp != parent.endPeriod {
                diffs.append(
                    TimetableFieldDiff(
                        field: "时间",
                        before: "\(dayLabel(parent.dayOfWeek)) \(periodLabel(parent.startPeriod, parent.endPeriod))",
                        after: "\(dayLabel(newDay)) \(periodLabel(newSp, newEp))"
                    ))
            }
        }
        if let newRoom = ex.newRoom, newRoom != (parent?.room ?? "") {
            diffs.append(
                TimetableFieldDiff(
                    field: "教室",
                    before: (parent?.room.isEmpty == false) ? parent!.room : "原教室",
                    after: newRoom.isEmpty ? "无" : newRoom
                ))
        }
        return diffs
    }

    /// Converts a sync `ChangeSet` into a structured `TimetableSyncDiffReport` (green added, blue modified, red removed).
    public static func fromChangeSet(before: AppSnapshot, changeSet: ChangeSet) -> TimetableSyncDiffReport {
        var coursesById: [String: Course] = Dictionary(
            before.courses.map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        var removedCourseIds: Set<String> = []
        for change in changeSet.changes {
            switch change {
            case .add(let rec):
                if case .course(let c) = rec { coursesById[c.id] = c }
            case .modify(_, let after):
                if case .course(let c) = after { coursesById[c.id] = c }
            case .remove(let rec):
                if case .course(let c) = rec { removedCourseIds.insert(c.id) }
            }
        }

        var entries: [TimetableSyncDiffEntry] = []
        for change in changeSet.changes {
            switch change {
            case .add(let rec):
                switch rec {
                case .course(let c):
                    entries.append(
                        TimetableSyncDiffEntry(
                            id: "add:\(c.id)",
                            kind: .added,
                            courseName: c.name,
                            isExam: c.isExam,
                            summary: courseSummary(c),
                            weeks: c.weeks
                        ))
                case .courseException(let ex):
                    let parent = coursesById[ex.courseId]
                    let name = parent?.name ?? ex.courseId
                    let isExam = parent?.isExam ?? false
                    if ex.type == .CANCEL {
                        entries.append(
                            TimetableSyncDiffEntry(
                                id: "ex-cancel:\(ex.id)",
                                kind: .removed,
                                courseName: name,
                                isExam: isExam,
                                summary: "第\(ex.week)周停课",
                                weeks: [ex.week]
                            ))
                    } else {
                        var affected: Set<Int> = [ex.week]
                        if let nw = ex.newWeek { affected.insert(nw) }
                        entries.append(
                            TimetableSyncDiffEntry(
                                id: "ex-resched:\(ex.id)",
                                kind: .modified,
                                courseName: name,
                                isExam: isExam,
                                summary: "第\(ex.week)周调课",
                                weeks: affected,
                                fieldDiffs: buildExceptionFieldDiffs(parent: parent, ex: ex)
                            ))
                    }
                default:
                    break
                }

            case .remove(let rec):
                switch rec {
                case .course(let c):
                    entries.append(
                        TimetableSyncDiffEntry(
                            id: "rem:\(c.id)",
                            kind: .removed,
                            courseName: c.name,
                            isExam: c.isExam,
                            summary: courseSummary(c),
                            weeks: c.weeks
                        ))
                case .courseException(let ex):
                    if removedCourseIds.contains(ex.courseId) { continue }
                    let parent = coursesById[ex.courseId]
                    let name = parent?.name ?? ex.courseId
                    let isExam = parent?.isExam ?? false
                    if ex.type == .CANCEL {
                        entries.append(
                            TimetableSyncDiffEntry(
                                id: "ex-restore:\(ex.id)",
                                kind: .added,
                                courseName: name,
                                isExam: isExam,
                                summary: "第\(ex.week)周恢复上课",
                                weeks: [ex.week]
                            ))
                    } else {
                        var affected: Set<Int> = [ex.week]
                        if let nw = ex.newWeek { affected.insert(nw) }
                        entries.append(
                            TimetableSyncDiffEntry(
                                id: "ex-revert:\(ex.id)",
                                kind: .modified,
                                courseName: name,
                                isExam: isExam,
                                summary: "第\(ex.week)周恢复原安排",
                                weeks: affected,
                                fieldDiffs: [TimetableFieldDiff(field: "调课", before: "已调课", after: "恢复原时间/教室")]
                            ))
                    }
                default:
                    break
                }

            case .modify(let bRec, let aRec):
                switch (bRec, aRec) {
                case (.course(let bc), .course(let ac)):
                    let diffs = computeCourseFieldDiffs(before: bc, after: ac)
                    if !diffs.isEmpty {
                        entries.append(
                            TimetableSyncDiffEntry(
                                id: "mod:\(ac.id)",
                                kind: .modified,
                                courseName: ac.name,
                                isExam: ac.isExam,
                                summary: courseSummary(ac),
                                weeks: bc.weeks.union(ac.weeks),
                                fieldDiffs: diffs
                            ))
                    }
                case (.courseException(let be), .courseException(let ae)):
                    let parent = coursesById[ae.courseId]
                    let name = parent?.name ?? ae.courseId
                    let isExam = parent?.isExam ?? false
                    var affected: Set<Int> = [be.week, ae.week]
                    if let nw = be.newWeek { affected.insert(nw) }
                    if let nw = ae.newWeek { affected.insert(nw) }
                    entries.append(
                        TimetableSyncDiffEntry(
                            id: "ex-mod:\(ae.id)",
                            kind: .modified,
                            courseName: name,
                            isExam: isExam,
                            summary: "第\(ae.week)周调课更新",
                            weeks: affected,
                            fieldDiffs: buildExceptionFieldDiffs(parent: parent, ex: ae)
                        ))
                default:
                    break
                }
            }
        }

        let order: [TimetableSyncDiffKind: Int] = [.added: 0, .modified: 1, .removed: 2]
        entries.sort { lhs, rhs in
            let lo = order[lhs.kind] ?? 9
            let ro = order[rhs.kind] ?? 9
            if lo != ro { return lo < ro }
            if lhs.courseName != rhs.courseName { return lhs.courseName < rhs.courseName }
            return lhs.id < rhs.id
        }
        return TimetableSyncDiffReport(entries: entries)
    }
}
