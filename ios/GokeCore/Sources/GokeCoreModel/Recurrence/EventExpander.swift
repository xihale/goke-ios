import Foundation

/// A concrete occurrence of a course in a specific week/day.
public struct CourseOccurrence: Sendable, Hashable, Identifiable {
    public var id: String { "\(course.id)#\(originalWeek)#\(week)#\(startPeriod)" }
    public let course: Course
    public let week: Int
    public let date: LocalDate
    public let startPeriod: Int
    public let endPeriod: Int
    public let start: LocalDateTime
    public let end: LocalDateTime
    public let room: String
    public let rescheduled: Bool
    public let originalWeek: Int

    public init(
        course: Course,
        week: Int,
        date: LocalDate,
        startPeriod: Int,
        endPeriod: Int,
        start: LocalDateTime,
        end: LocalDateTime,
        room: String,
        rescheduled: Bool,
        originalWeek: Int? = nil
    ) {
        self.course = course
        self.week = week
        self.date = date
        self.startPeriod = startPeriod
        self.endPeriod = endPeriod
        self.start = start
        self.end = end
        self.room = room
        self.rescheduled = rescheduled
        self.originalWeek = originalWeek ?? week
    }
}

/// A concrete cancelled course occurrence for a specific semester week, used exclusively
/// for week recovery strip and unoccupied grid ghost cards without altering active expansion.
public struct CancelledCourseOccurrence: Sendable, Hashable, Identifiable {
    public var id: String { "\(course.id)#\(week)#\(exception.id)" }
    public let course: Course
    public let exception: CourseException
    public let week: Int
    public let date: LocalDate
    public let startPeriod: Int
    public let endPeriod: Int
    public let start: LocalDateTime
    public let end: LocalDateTime
    public let room: String

    public init(
        course: Course,
        exception: CourseException,
        week: Int,
        date: LocalDate,
        startPeriod: Int,
        endPeriod: Int,
        start: LocalDateTime,
        end: LocalDateTime,
        room: String
    ) {
        self.course = course
        self.exception = exception
        self.week = week
        self.date = date
        self.startPeriod = startPeriod
        self.endPeriod = endPeriod
        self.start = start
        self.end = end
        self.room = room
    }
}

/// Immutable, `Sendable` per-pass index of course occurrences for a single semester.
/// Precomputes `SemesterCalendar`, live courses by `courseId` and `(semesterId, trimmedName)`,
/// live exceptions by `(courseId, week)`, O(1) session & same-date lookups, and sorted
/// post-`promoteExamOccurrences` occurrences per course group for binary-search `nextOccurrence`.
public struct CourseOccurrenceIndex: Sendable {
    private struct GroupKey: Hashable, Sendable {
        let semesterId: String
        let trimmedName: String
    }

    private struct GroupDateKey: Hashable, Sendable {
        let group: GroupKey
        let date: LocalDate
    }

    private struct SessionKey: Hashable, Sendable {
        let courseId: String
        let originalWeek: Int
    }

    public let semester: Semester
    public let calendar: SemesterCalendar
    private let semesterEnd: LocalDate
    private let liveCoursesById: [String: Course]
    private let coursesByGroup: [GroupKey: [Course]]
    private let exceptionsByKey: [CourseExpander.ExceptionKey: CourseException]
    private let byCourseAndOriginalWeek: [SessionKey: CourseOccurrence]
    private let groupOccurrences: [GroupKey: [CourseOccurrence]]
    private let groupOccurrencesByDate: [GroupDateKey: [CourseOccurrence]]

    public init(
        semester: Semester,
        courses: [Course],
        exceptions: [CourseException]
    ) {
        self.semester = semester
        let cal = SemesterCalendar(semester: semester)
        self.calendar = cal
        self.semesterEnd = cal.weekEnd(cal.totalWeeks)

        var byId: [String: Course] = [:]
        byId.reserveCapacity(courses.count)
        var byGroup: [GroupKey: [Course]] = [:]
        for c in courses where c.deletedAt == nil && c.semesterId == semester.id {
            byId[c.id] = c
            let gk = GroupKey(
                semesterId: c.semesterId,
                trimmedName: c.name.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            byGroup[gk, default: []].append(c)
        }
        self.liveCoursesById = byId
        self.coursesByGroup = byGroup

        var exMap: [CourseExpander.ExceptionKey: CourseException] = [:]
        if !exceptions.isEmpty {
            exMap.reserveCapacity(exceptions.count)
            for ex in exceptions where ex.deletedAt == nil {
                exMap[CourseExpander.ExceptionKey(courseId: ex.courseId, week: ex.week)] = ex
            }
        }
        self.exceptionsByKey = exMap

        let dayOverridesBySource = DayScheduleOverrides.indexBySourceDate(semester.dayOverrides)
        var bySession: [SessionKey: CourseOccurrence] = [:]
        var sortedByGroup: [GroupKey: [CourseOccurrence]] = [:]
        sortedByGroup.reserveCapacity(byGroup.count)
        var byGroupDate: [GroupDateKey: [CourseOccurrence]] = [:]

        for (gk, groupCourses) in byGroup {
            var raw: [CourseOccurrence] = []
            for c in groupCourses {
                for w in c.weeks {
                    let ex = exMap.isEmpty ? nil : exMap[CourseExpander.ExceptionKey(courseId: c.id, week: w)]
                    guard
                        let occ = CourseExpander.expandOne(
                            cal: cal,
                            course: c,
                            week: w,
                            exception: ex,
                            dayOverridesBySource: dayOverridesBySource
                        )
                    else {
                        continue
                    }
                    bySession[SessionKey(courseId: c.id, originalWeek: w)] = occ
                    raw.append(occ)
                }
            }
            let promoted = CourseExpander.promoteExamOccurrences(raw).sorted { lhs, rhs in
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                return lhs.course.name < rhs.course.name
            }
            sortedByGroup[gk] = promoted
            for occ in promoted {
                byGroupDate[GroupDateKey(group: gk, date: occ.date), default: []].append(occ)
            }
        }

        self.byCourseAndOriginalWeek = bySession
        self.groupOccurrences = sortedByGroup
        self.groupOccurrencesByDate = byGroupDate
    }

    /// O(1) lookup for a concrete session `(courseId, originalWeek)` (returns `nil` if cancelled or not scheduled).
    public func occurrence(courseId: String, originalWeek: Int) -> CourseOccurrence? {
        byCourseAndOriginalWeek[SessionKey(courseId: courseId, originalWeek: originalWeek)]
    }

    /// O(1) lookup for all sorted occurrences of `courseId` (including same-semester same-name slots) on `date`.
    public func occurrencesOnDate(courseId: String, date: LocalDate) -> [CourseOccurrence] {
        guard let anchor = liveCoursesById[courseId] else { return [] }
        let gk = GroupKey(
            semesterId: anchor.semesterId,
            trimmedName: anchor.name.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        return groupOccurrencesByDate[GroupDateKey(group: gk, date: date)] ?? []
    }

    /// Binary search for the next occurrence strictly after `after` (and within `semesterEnd`),
    /// merging multi-slot courses with the same name in the same semester.
    public func nextOccurrence(courseId: String, after: LocalDateTime) -> CourseOccurrence? {
        guard let anchor = liveCoursesById[courseId] else { return nil }
        let gk = GroupKey(
            semesterId: anchor.semesterId,
            trimmedName: anchor.name.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard let list = groupOccurrences[gk], !list.isEmpty else { return nil }
        var lo = 0
        var hi = list.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if list[mid].start > after {
                hi = mid
            } else {
                lo = mid + 1
            }
        }
        guard lo < list.count else { return nil }
        let candidate = list[lo]
        return candidate.date <= semesterEnd ? candidate : nil
    }
}

public enum CourseExpander {
    internal final class ExpansionCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var _count = 0

        internal var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return _count
        }

        internal func increment() {
            lock.lock()
            _count += 1
            lock.unlock()
        }
    }

    @TaskLocal internal static var testExpansionCounter: ExpansionCounter?

    internal struct ExceptionKey: Hashable, Sendable {
        let courseId: String
        let week: Int
    }

    internal static func expandOne(
        cal: SemesterCalendar,
        course c: Course,
        week w: Int,
        exception ex: CourseException?,
        dayOverridesBySource: [LocalDate: DayScheduleOverride] = [:]
    ) -> CourseOccurrence? {
        testExpansionCounter?.increment()
        if ex?.type == .CANCEL { return nil }
        let isSingleReschedule = ex?.type == .RESCHEDULE
        let sp = isSingleReschedule ? (ex?.newStartPeriod ?? c.startPeriod) : c.startPeriod
        let ep = isSingleReschedule ? (ex?.newEndPeriod ?? c.endPeriod) : c.endPeriod
        let week: Int
        let date: LocalDate
        let rescheduled: Bool
        if isSingleReschedule {
            week = ex?.newWeek ?? w
            let dow = ex?.newDayOfWeek ?? c.dayOfWeek
            date = cal.dateOf(week: week, dayOfWeek: dow)
            rescheduled = true
        } else {
            let baseDate = cal.dateOf(week: w, dayOfWeek: c.dayOfWeek)
            if let dayOverride = dayOverridesBySource.isEmpty ? nil : dayOverridesBySource[baseDate],
                dayOverride.appliesTo(c)
            {
                switch dayOverride.mode {
                case .CANCEL:
                    return nil
                case .MOVE:
                    guard let targetDate = dayOverride.targetDate else { return nil }
                    date = targetDate
                    week = cal.weekOf(targetDate)
                    rescheduled = true
                }
            } else {
                week = w
                date = baseDate
                rescheduled = false
            }
        }
        let useCustomClock = !isSingleReschedule || (ex?.newStartPeriod == nil && ex?.newEndPeriod == nil)
        let startClock = (useCustomClock ? c.startLocalTime : nil) ?? cal.startTime(period: sp)
        let endClock = (useCustomClock ? c.endLocalTime : nil) ?? cal.endTime(period: ep)
        guard let st = startClock, let et = endClock else { return nil }
        return CourseOccurrence(
            course: c,
            week: week,
            date: date,
            startPeriod: sp,
            endPeriod: ep,
            start: date.atTime(st),
            end: date.atTime(et),
            room: (isSingleReschedule ? ex?.newRoom : nil) ?? c.room,
            rescheduled: rescheduled,
            originalWeek: w
        )
    }

    /// Promotes overlapping same-course regular occurrences into the exam occurrence on the same date,
    /// eliminating fake conflict stacks for in-class exams and inheriting room when the exam room is blank.
    /// Matches Android `CourseExpander.promoteExamOccurrences`.
    internal static func promoteExamOccurrences(_ out: [CourseOccurrence]) -> [CourseOccurrence] {
        let exams = out.filter { $0.course.isExam }
        guard !exams.isEmpty else { return out }
        var examRooms = exams.map(\.room)
        var suppressedIndices = Set<Int>()

        for (idx, occ) in out.enumerated() where !occ.course.isExam {
            let examIdx = exams.firstIndex { e in
                e.date == occ.date
                    && ExamTextHelper.isSameCourseForExam(e.course.name, occ.course.name)
                    && ((occ.start < e.end && e.start < occ.end)
                        || (occ.startPeriod <= e.endPeriod && e.startPeriod <= occ.endPeriod))
            }
            if let examIdx {
                suppressedIndices.insert(idx)
                if examRooms[examIdx].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    !occ.room.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    examRooms[examIdx] = occ.room
                }
            }
        }

        guard !suppressedIndices.isEmpty else { return out }
        var nextExamIdx = 0
        var result: [CourseOccurrence] = []
        result.reserveCapacity(out.count - suppressedIndices.count)
        for (idx, occ) in out.enumerated() {
            if suppressedIndices.contains(idx) { continue }
            if occ.course.isExam {
                let inheritedRoom = examRooms[nextExamIdx]
                nextExamIdx += 1
                if inheritedRoom != occ.room {
                    result.append(
                        CourseOccurrence(
                            course: occ.course,
                            week: occ.week,
                            date: occ.date,
                            startPeriod: occ.startPeriod,
                            endPeriod: occ.endPeriod,
                            start: occ.start,
                            end: occ.end,
                            room: inheritedRoom,
                            rescheduled: occ.rescheduled,
                            originalWeek: occ.originalWeek
                        )
                    )
                } else {
                    result.append(occ)
                }
            } else {
                result.append(occ)
            }
        }
        return result
    }

    /// Expands all live courses in `semester` within `[from, to]` (inclusive), applying exceptions.
    public static func occurrences(
        semester: Semester,
        courses: [Course],
        exceptions: [CourseException],
        from: LocalDate,
        to: LocalDate
    ) -> [CourseOccurrence] {
        guard from <= to else { return [] }
        let cal = SemesterCalendar(semester: semester)
        let minWeek = cal.weekOf(from)
        let maxWeek = cal.weekOf(to)
        var exByKey: [ExceptionKey: CourseException] = [:]
        var rescheduledOutsideByCourse: [String: [Int]] = [:]
        if !exceptions.isEmpty {
            exByKey.reserveCapacity(exceptions.count)
            for ex in exceptions where ex.deletedAt == nil {
                exByKey[ExceptionKey(courseId: ex.courseId, week: ex.week)] = ex
            }
            for ex in exByKey.values where ex.type == .RESCHEDULE && (ex.week < minWeek || ex.week > maxWeek) {
                rescheduledOutsideByCourse[ex.courseId, default: []].append(ex.week)
            }
        }
        let dayOverridesBySource = DayScheduleOverrides.indexBySourceDate(semester.dayOverrides)
        var overrideExtraWeeks = Set<Int>()
        if !dayOverridesBySource.isEmpty {
            for ov in dayOverridesBySource.values where ov.mode == .MOVE {
                guard let targetDate = ov.targetDate else { continue }
                if targetDate >= from && targetDate <= to {
                    let sourceWeek = cal.weekOf(ov.sourceDate)
                    if sourceWeek < minWeek || sourceWeek > maxWeek {
                        overrideExtraWeeks.insert(sourceWeek)
                    }
                }
            }
        }
        let weekSpan = maxWeek - minWeek + 1
        var out: [CourseOccurrence] = []
        for c in courses where c.deletedAt == nil && c.semesterId == semester.id {
            if weekSpan <= c.weeks.count {
                for w in minWeek...maxWeek where c.weeks.contains(w) {
                    let ex = exByKey.isEmpty ? nil : exByKey[ExceptionKey(courseId: c.id, week: w)]
                    guard
                        let occ = expandOne(
                            cal: cal,
                            course: c,
                            week: w,
                            exception: ex,
                            dayOverridesBySource: dayOverridesBySource
                        )
                    else { continue }
                    if occ.date < from || occ.date > to { continue }
                    out.append(occ)
                }
                let extraWeeks = rescheduledOutsideByCourse[c.id]
                if let extraWeeks {
                    for w in extraWeeks where c.weeks.contains(w) {
                        let ex = exByKey[ExceptionKey(courseId: c.id, week: w)]
                        guard
                            let occ = expandOne(
                                cal: cal,
                                course: c,
                                week: w,
                                exception: ex,
                                dayOverridesBySource: dayOverridesBySource
                            )
                        else { continue }
                        if occ.date < from || occ.date > to { continue }
                        out.append(occ)
                    }
                }
                if !overrideExtraWeeks.isEmpty {
                    for w in overrideExtraWeeks where c.weeks.contains(w) {
                        if let extraWeeks, extraWeeks.contains(w) { continue }
                        let ex = exByKey.isEmpty ? nil : exByKey[ExceptionKey(courseId: c.id, week: w)]
                        guard
                            let occ = expandOne(
                                cal: cal,
                                course: c,
                                week: w,
                                exception: ex,
                                dayOverridesBySource: dayOverridesBySource
                            )
                        else { continue }
                        if occ.date < from || occ.date > to { continue }
                        out.append(occ)
                    }
                }
            } else {
                for w in c.weeks {
                    let inRange = w >= minWeek && w <= maxWeek
                    let ex = exByKey.isEmpty ? nil : exByKey[ExceptionKey(courseId: c.id, week: w)]
                    if !inRange && ex?.type != .RESCHEDULE && !overrideExtraWeeks.contains(w) { continue }
                    guard
                        let occ = expandOne(
                            cal: cal,
                            course: c,
                            week: w,
                            exception: ex,
                            dayOverridesBySource: dayOverridesBySource
                        )
                    else { continue }
                    if occ.date < from || occ.date > to { continue }
                    out.append(occ)
                }
            }
        }
        return promoteExamOccurrences(out).sorted { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.course.name < rhs.course.name
        }
    }

    /// Expands a single concrete session for `courseId` at `originalWeek` (returns `nil` if cancelled or not scheduled).
    public static func occurrence(
        semester: Semester,
        courses: [Course],
        exceptions: [CourseException],
        courseId: String,
        originalWeek: Int
    ) -> CourseOccurrence? {
        guard
            let c = courses.first(where: {
                $0.id == courseId && $0.deletedAt == nil && $0.semesterId == semester.id
                    && $0.weeks.contains(originalWeek)
            })
        else {
            return nil
        }
        let ex = exceptions.last { $0.deletedAt == nil && $0.courseId == c.id && $0.week == originalWeek }
        let dayOverridesBySource = DayScheduleOverrides.indexBySourceDate(semester.dayOverrides)
        return expandOne(
            cal: SemesterCalendar(semester: semester),
            course: c,
            week: originalWeek,
            exception: ex,
            dayOverridesBySource: dayOverridesBySource
        )
    }

    public static func occurrencesInWeek(
        semester: Semester,
        courses: [Course],
        exceptions: [CourseException],
        week: Int
    ) -> [CourseOccurrence] {
        let cal = SemesterCalendar(semester: semester)
        return occurrences(
            semester: semester,
            courses: courses,
            exceptions: exceptions,
            from: cal.weekStart(week),
            to: cal.weekEnd(week)
        )
    }

    /// Returns all active `.CANCEL` exceptions for `semester` and `week`, sorted by original date,
    /// period range, and course name. Kept strictly separate from `occurrences` / `occurrencesInWeek`.
    public static func cancelledInWeek(
        semester: Semester,
        courses: [Course],
        exceptions: [CourseException],
        week: Int
    ) -> [CancelledCourseOccurrence] {
        guard !exceptions.isEmpty else { return [] }
        let cal = SemesterCalendar(semester: semester)
        var exByCourse: [String: CourseException] = [:]
        for ex in exceptions where ex.deletedAt == nil && ex.week == week {
            exByCourse[ex.courseId] = ex
        }
        guard !exByCourse.isEmpty else { return [] }
        var out: [CancelledCourseOccurrence] = []
        for c in courses where c.deletedAt == nil && c.semesterId == semester.id {
            guard c.weeks.contains(week) else { continue }
            guard let ex = exByCourse[c.id], ex.type == .CANCEL else { continue }
            let date = cal.dateOf(week: week, dayOfWeek: c.dayOfWeek)
            guard let st = c.startLocalTime ?? cal.startTime(period: c.startPeriod),
                let et = c.endLocalTime ?? cal.endTime(period: c.endPeriod)
            else {
                continue
            }
            out.append(
                CancelledCourseOccurrence(
                    course: c,
                    exception: ex,
                    week: week,
                    date: date,
                    startPeriod: c.startPeriod,
                    endPeriod: c.endPeriod,
                    start: date.atTime(st),
                    end: date.atTime(et),
                    room: c.room
                )
            )
        }
        return out.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            if lhs.startPeriod != rhs.startPeriod { return lhs.startPeriod < rhs.startPeriod }
            if lhs.endPeriod != rhs.endPeriod { return lhs.endPeriod < rhs.endPeriod }
            return lhs.course.name < rhs.course.name
        }
    }

    /// Finds the next occurrence strictly after `after`, merging multi-slot courses with the same name in the same semester.
    public static func nextOccurrence(
        semester: Semester,
        courses: [Course],
        exceptions: [CourseException],
        courseId: String,
        after: LocalDateTime
    ) -> CourseOccurrence? {
        let cal = SemesterCalendar(semester: semester)
        let anchor = courses.first { $0.id == courseId && $0.deletedAt == nil }
        let matching = courses.filter { c in
            if c.id == courseId { return true }
            guard let anchor else { return false }
            return c.deletedAt == nil
                && c.semesterId == anchor.semesterId
                && c.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    == anchor.name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let list = occurrences(
            semester: semester,
            courses: matching,
            exceptions: exceptions,
            from: after.date,
            to: cal.weekEnd(cal.totalWeeks)
        )
        return list.first { $0.start > after }
    }
}

/// A concrete occurrence of an `Event`.
public struct EventOccurrence: Sendable, Hashable, Identifiable {
    public var id: String { "\(event.id)#\(start.description)" }
    public let event: Event
    public let start: LocalDateTime
    public let end: LocalDateTime

    public var date: LocalDate { start.date }

    public init(event: Event, start: LocalDateTime, end: LocalDateTime) {
        self.event = event
        self.start = start
        self.end = end
    }
}

public enum EventExpander {
    public static func occurrences(
        event: Event,
        from: LocalDate,
        to: LocalDate
    ) -> [EventOccurrence] {
        guard event.deletedAt == nil else { return [] }
        let rawSeconds = event.start.secondsUntil(event.end)
        let durationSeconds = max(Int64(0), rawSeconds)
        let starts: [LocalDateTime]
        if let rule = event.recurrence {
            let backDays = Int(durationSeconds / 86_400) + 1
            starts =
                RecurrenceEngine
                .dates(rule: rule, anchor: event.start.date, from: from.addingDays(-backDays), to: to)
                .map { LocalDateTime(date: $0, time: event.start.time) }
        } else {
            starts = [event.start]
        }
        return
            starts
            .map { EventOccurrence(event: event, start: $0, end: $0.addingSeconds(durationSeconds)) }
            .filter { $0.end.date >= from && $0.start.date <= to }
            .filter { occ in
                occ.end.date != from || occ.end.time != .midnight || occ.start.date == from || event.allDay
            }
            .sorted { $0.start < $1.start }
    }

    public static func occurrences(
        events: [Event],
        from: LocalDate,
        to: LocalDate
    ) -> [EventOccurrence] {
        events
            .flatMap { occurrences(event: $0, from: from, to: to) }
            .sorted { lhs, rhs in
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                return lhs.event.title < rhs.event.title
            }
    }
}
