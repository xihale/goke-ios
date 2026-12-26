import Foundation

// MARK: - Per-Kind Timeline Scope

/// Bitmask controlling which slices `WidgetTimelineBuilder` computes for a given widget kind,
/// avoiding wasted CPU/memory under iOS's 30 MB WidgetExtension Jetsam cap.
public struct WidgetTimelineScope: OptionSet, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let nextUp = WidgetTimelineScope(rawValue: 1 << 0)
    public static let todayAgenda = WidgetTimelineScope(rawValue: 1 << 1)
    public static let checklistTasks = WidgetTimelineScope(rawValue: 1 << 2)
    public static let weekLayout = WidgetTimelineScope(rawValue: 1 << 3)
    public static let intraDayBoundaries = WidgetTimelineScope(rawValue: 1 << 4)
    public static let examCountdown = WidgetTimelineScope(rawValue: 1 << 5)
    public static let ongoingProgressTicks = WidgetTimelineScope(rawValue: 1 << 6)

    public static let all: WidgetTimelineScope = [
        .nextUp,
        .todayAgenda,
        .checklistTasks,
        .weekLayout,
        .intraDayBoundaries,
        .ongoingProgressTicks,
        .examCountdown,
    ]
}

// MARK: - Transition Date Computation

/// Pure timeline transition calculator shared by `WidgetSnapshotProvider` and unit tests.
public enum WidgetTimelineTransitions {
    public static let maxIntraDayEntries = 24
    public static let ongoingTickInterval: TimeInterval = 15 * 60
    public static let maxOngoingTicksPerItem = 4

    /// Computes today's upcoming class/block/event transition timestamps, 15-min ongoing progress ticks,
    /// timed task due transitions, exam boundaries, plus a guaranteed midnight rollover entry.
    public static func compute(
        now: Date,
        liveSnapshot snapshot: AppSnapshot,
        settings: AppSettings,
        autoDeferredExamKeys: Set<String> = [],
        scope: WidgetTimelineScope = .all,
        timeZone: TimeZone = .current,
        courseIndex: CourseOccurrenceIndex? = nil
    ) -> [Date] {
        let localNow = LocalDateTime.fromDate(now, in: timeZone)
        let tomorrowStart = localNow.date.addingDays(1).atStartOfDay().toDate(in: timeZone)

        let includeBoundaries = scope.contains(.intraDayBoundaries)
        let includeOngoingTicks = scope.contains(.ongoingProgressTicks)
        let hasIntraDay = includeBoundaries || includeOngoingTicks

        // Scopes without intraday transitions, checklist deadlines, or exam countdowns only roll over at midnight.
        if !hasIntraDay && !scope.contains(.checklistTasks) && !scope.contains(.examCountdown) {
            return tomorrowStart > now ? [tomorrowStart] : []
        }

        var boundaryCandidates: [Date] = []
        var tickCandidates: [Date] = []

        if hasIntraDay {
            collectIntraDayTransitions(
                now: now,
                localNow: localNow,
                tomorrowStart: tomorrowStart,
                snapshot: snapshot,
                settings: settings,
                timeZone: timeZone,
                includeBoundaries: includeBoundaries,
                includeOngoingTicks: includeOngoingTicks,
                boundaryCandidates: &boundaryCandidates,
                tickCandidates: &tickCandidates
            )
        }

        if scope.contains(.checklistTasks) || scope.contains(.todayAgenda) {
            collectTaskDueTransitions(
                now: now,
                localNow: localNow,
                tomorrowStart: tomorrowStart,
                snapshot: snapshot,
                timeZone: timeZone,
                courseIndex: courseIndex,
                boundaryCandidates: &boundaryCandidates
            )
        }

        if scope.contains(.examCountdown) {
            collectExamTransitions(
                now: now,
                localNow: localNow,
                tomorrowStart: tomorrowStart,
                snapshot: snapshot,
                settings: settings,
                autoDeferredExamKeys: autoDeferredExamKeys,
                timeZone: timeZone,
                boundaryCandidates: &boundaryCandidates
            )
        }

        // Prioritize exact boundary transitions over 15-min ongoing progress ticks so evening classes
        // and overdue transitions are never truncated by earlier progress ticks.
        let sortedBoundaries = Array(Set(boundaryCandidates).sorted().prefix(maxIntraDayEntries))
        let remainingBudget = max(0, maxIntraDayEntries - sortedBoundaries.count)
        let boundarySet = Set(sortedBoundaries)
        let selectedTicks = Array(
            Set(tickCandidates)
                .filter { !boundarySet.contains($0) }
                .sorted()
                .prefix(remainingBudget)
        )
        var result = (sortedBoundaries + selectedTicks).sorted()
        if tomorrowStart > now {
            result.append(tomorrowStart)
        }
        return result
    }

    private static func appendOngoingTicks(
        now: Date,
        start: Date,
        end: Date,
        into tickCandidates: inout [Date]
    ) {
        guard start <= now && end > now else { return }
        var tick = now.addingTimeInterval(ongoingTickInterval)
        var count = 0
        while tick < end.addingTimeInterval(-60) && count < maxOngoingTicksPerItem {
            tickCandidates.append(tick)
            tick = tick.addingTimeInterval(ongoingTickInterval)
            count += 1
        }
    }

    private static func appendIntervalTransitions(
        now: Date,
        tomorrowStart: Date,
        startDate: Date,
        endDate: Date,
        includeBoundaries: Bool,
        includeOngoingTicks: Bool,
        boundaryCandidates: inout [Date],
        tickCandidates: inout [Date]
    ) {
        if includeBoundaries {
            if startDate > now && startDate < tomorrowStart {
                boundaryCandidates.append(startDate)
            }
            if endDate > now && endDate < tomorrowStart {
                boundaryCandidates.append(endDate)
            }
        }
        if includeOngoingTicks {
            appendOngoingTicks(now: now, start: startDate, end: endDate, into: &tickCandidates)
        }
    }

    private static func collectIntraDayTransitions(
        now: Date,
        localNow: LocalDateTime,
        tomorrowStart: Date,
        snapshot: AppSnapshot,
        settings: AppSettings,
        timeZone: TimeZone,
        includeBoundaries: Bool,
        includeOngoingTicks: Bool,
        boundaryCandidates: inout [Date],
        tickCandidates: inout [Date]
    ) {
        let dayItems = AgendaEngine.forDay(
            snapshot: snapshot,
            date: localNow.date,
            defaultBlockMinutes: settings.defaultBlockMinutes,
            includeDoneTasks: false
        )
        for item in dayItems {
            switch item {
            case .course(let occ):
                appendIntervalTransitions(
                    now: now,
                    tomorrowStart: tomorrowStart,
                    startDate: occ.start.toDate(in: timeZone),
                    endDate: occ.end.toDate(in: timeZone),
                    includeBoundaries: includeBoundaries,
                    includeOngoingTicks: includeOngoingTicks,
                    boundaryCandidates: &boundaryCandidates,
                    tickCandidates: &tickCandidates
                )
            case .block(let task, let start, let end):
                guard !task.done && task.source != .PARCEL else { continue }
                appendIntervalTransitions(
                    now: now,
                    tomorrowStart: tomorrowStart,
                    startDate: start.toDate(in: timeZone),
                    endDate: end.toDate(in: timeZone),
                    includeBoundaries: includeBoundaries,
                    includeOngoingTicks: includeOngoingTicks,
                    boundaryCandidates: &boundaryCandidates,
                    tickCandidates: &tickCandidates
                )
            case .event(_, let start, let end, let allDay),
                .subscribedEvent(_, let start, let end, let allDay, _, _):
                guard !allDay else { continue }
                appendIntervalTransitions(
                    now: now,
                    tomorrowStart: tomorrowStart,
                    startDate: start.toDate(in: timeZone),
                    endDate: end.toDate(in: timeZone),
                    includeBoundaries: includeBoundaries,
                    includeOngoingTicks: includeOngoingTicks,
                    boundaryCandidates: &boundaryCandidates,
                    tickCandidates: &tickCandidates
                )
            case .task:
                break
            }
        }
    }

    private static func collectTaskDueTransitions(
        now: Date,
        localNow: LocalDateTime,
        tomorrowStart: Date,
        snapshot: AppSnapshot,
        timeZone: TimeZone,
        courseIndex: CourseOccurrenceIndex?,
        boundaryCandidates: inout [Date]
    ) {
        let resolvedCourseIndex: CourseOccurrenceIndex? =
            courseIndex
            ?? snapshot.currentSemester.map {
                CourseOccurrenceIndex(semester: $0, courses: snapshot.courses, exceptions: snapshot.exceptions)
            }
        for task in snapshot.tasks
        where task.deletedAt == nil && task.parentId == nil && !task.done && task.source != .PARCEL {
            guard task.dueHasTime || task.dueBeforeNextClass,
                let resolvedDue = TaskLogic.effectiveDue(
                    task: task,
                    index: resolvedCourseIndex,
                    now: localNow
                ),
                resolvedDue.date == localNow.date
            else { continue }
            let dueDate = resolvedDue.toDate(in: timeZone)
            if dueDate > now && dueDate < tomorrowStart {
                boundaryCandidates.append(dueDate)
            }
        }
    }

    private static func collectExamTransitions(
        now: Date,
        localNow: LocalDateTime,
        tomorrowStart: Date,
        snapshot: AppSnapshot,
        settings: AppSettings,
        autoDeferredExamKeys: Set<String>,
        timeZone: TimeZone,
        boundaryCandidates: inout [Date]
    ) {
        let deferredKeys = settings.deferredExamKeys.union(
            autoDeferredExamKeys.subtracting(settings.dismissedAutoDeferredExamKeys)
        )
        let activeCourses = snapshot.courses.filter { $0.deletedAt == nil && $0.isExam }
        let activeExceptions = snapshot.exceptions.filter { $0.deletedAt == nil }

        func appendIfToday(start: LocalDateTime, end: LocalDateTime) {
            guard start.date == localNow.date || end.date == localNow.date else { return }
            let startDate = start.toDate(in: timeZone)
            let endDate = end.toDate(in: timeZone)
            if startDate > now && startDate < tomorrowStart {
                boundaryCandidates.append(startDate)
            }
            if endDate > now && endDate < tomorrowStart {
                boundaryCandidates.append(endDate)
            }
        }

        for sem in snapshot.semesters where sem.deletedAt == nil && !sem.isReference {
            let semExamCourses = activeCourses.filter { $0.semesterId == sem.id }
            guard !semExamCourses.isEmpty else { continue }
            let cal = SemesterCalendar(semester: sem)
            let allWeeks = semExamCourses.flatMap(\.weeks)
            let minWeek = min(allWeeks.min() ?? 1, 1)
            let maxWeek = max(allWeeks.max() ?? sem.totalWeeks, sem.totalWeeks)
            let occs = CourseExpander.occurrences(
                semester: sem,
                courses: semExamCourses,
                exceptions: activeExceptions,
                from: cal.weekStart(minWeek),
                to: cal.weekEnd(maxWeek)
            ).filter { $0.course.isExam }
            for occ in occs {
                let key = "course:\(occ.course.id):\(occ.originalWeek)"
                if deferredKeys.contains(key) { continue }
                appendIfToday(start: occ.start, end: occ.end)
            }
        }

        for event in snapshot.events where event.deletedAt == nil && event.kind == .EXAM {
            if deferredKeys.contains("event:\(event.id)") { continue }
            appendIfToday(start: event.start, end: event.end)
        }

        for task in snapshot.tasks where task.deletedAt == nil && task.isExam && !task.dropped {
            if deferredKeys.contains("task:\(task.id)") { continue }
            if let blockStart = task.blockStart {
                let end = blockStart.addingMinutes(max(1, task.blockMinutes ?? 120))
                appendIfToday(start: blockStart, end: end)
            } else if let due = task.due {
                let end = task.dueHasTime ? due.addingMinutes(120) : due.date.atTime(LocalTime(hour: 23, minute: 59))
                appendIfToday(start: due, end: end)
            } else if let startDate = task.startDate {
                appendIfToday(
                    start: startDate.atTime(LocalTime(hour: 0, minute: 0)),
                    end: startDate.atTime(LocalTime(hour: 23, minute: 59))
                )
            }
        }
    }
}
