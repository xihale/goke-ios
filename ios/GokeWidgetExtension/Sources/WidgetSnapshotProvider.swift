import AppIntents
import Foundation
import GokeCoreModel
import SwiftUI
import WidgetKit
import GokeShared

// MARK: - Per-Kind Timeline Scope

/// Bitmask controlling which slices `WidgetTimelineBuilder` computes for a given widget kind,
/// avoiding wasted CPU/memory under iOS's 30 MB WidgetExtension Jetsam cap.
struct WidgetTimelineScope: OptionSet, Sendable {
    let rawValue: Int

    static let nextUp = WidgetTimelineScope(rawValue: 1 << 0)
    static let todayAgenda = WidgetTimelineScope(rawValue: 1 << 1)
    static let checklistTasks = WidgetTimelineScope(rawValue: 1 << 2)
    static let weekLayout = WidgetTimelineScope(rawValue: 1 << 3)
    static let intraDayTicks = WidgetTimelineScope(rawValue: 1 << 4)
    static let examCountdown = WidgetTimelineScope(rawValue: 1 << 5)

    static let all: WidgetTimelineScope = [
        .nextUp,
        .todayAgenda,
        .checklistTasks,
        .weekLayout,
        .intraDayTicks,
        .examCountdown,
    ]
}

// MARK: - Shared Timeline Entry

/// Shared immutable widget context built once per timeline refresh so multiple `GokeWidgetEntry`
/// instances share theme, settings, and per-week/per-day slices without retaining any `AppSnapshot`.
private final class WidgetTimelineBuilder {
    let liveSnapshot: AppSnapshot
    let settings: AppSettings
    let autoDeferredExamKeys: Set<String>
    let theme: GokeTheme
    let currentSemester: Semester?
    let semesterCalendar: SemesterCalendar?
    let courseIndex: CourseOccurrenceIndex?
    let listColorById: [String: Int]
    let scope: WidgetTimelineScope

    private var weekLayoutCache: [Int: TimetableWeekLayout] = [:]
    private var dayAgendaCache: [LocalDate: [AgendaItem]] = [:]
    private var upcomingCoursesCacheByDay: [LocalDate: [CourseOccurrence]] = [:]
    private var allExamsCache: [WidgetExamItem]?

    init(
        payload: WidgetSnapshotPayload?,
        settingsOverride: AppSettings? = nil,
        autoDeferredExamKeys: Set<String> = [],
        scope: WidgetTimelineScope = .all
    ) {
        let live = (payload?.snapshot ?? AppSnapshot()).live()
        let settings = settingsOverride ?? payload?.settings ?? .default
        self.liveSnapshot = live
        self.settings = settings
        self.autoDeferredExamKeys = autoDeferredExamKeys
        self.theme = GokeTheme.resolve(settings: settings)
        self.currentSemester = live.currentSemester
        self.semesterCalendar = live.currentSemester.map(SemesterCalendar.init(semester:))
        self.courseIndex = live.currentSemester.map {
            CourseOccurrenceIndex(semester: $0, courses: live.courses, exceptions: live.exceptions)
        }
        self.scope = scope
        var colorMap: [String: Int] = [:]
        colorMap.reserveCapacity(live.lists.count)
        for list in live.lists where list.deletedAt == nil {
            colorMap[list.id] = list.colorIndex
        }
        self.listColorById = colorMap
    }

    func resolveTaskColorIndex(_ task: GokeTask) -> Int {
        if task.listId == nil && task.isExam {
            return 2
        }
        if let listId = task.listId, let idx = listColorById[listId] {
            return idx
        }
        return 1
    }

    func buildEntry(
        date: Date,
        isPlaceholder: Bool,
        timeZone: TimeZone = .current
    ) -> GokeWidgetEntry {
        let localNow = LocalDateTime.fromDate(date, in: timeZone)
        let today = localNow.date

        // Only surface `currentWeekNumber` when today actually falls within the semester dates (hides clamped week during vacation).
        let isInSemester = semesterCalendar?.isInSemester(today) ?? false
        let displayWeekNumber = semesterCalendar?.currentWeek(today: today)
        let currentWeekNumber = isInSemester ? displayWeekNumber : nil

        let weekLayout: TimetableWeekLayout?
        if scope.contains(.weekLayout), let displayWeekNumber {
            if let cached = weekLayoutCache[displayWeekNumber] {
                weekLayout = cached
            } else if let built = TimetableLayout.buildWeek(
                snapshot: liveSnapshot,
                semester: currentSemester,
                week: displayWeekNumber,
                defaultBlockMinutes: settings.defaultBlockMinutes,
                includeTimedEvents: true
            ) {
                weekLayoutCache[displayWeekNumber] = built
                weekLayout = built
            } else {
                weekLayout = nil
            }
        } else {
            weekLayout = nil
        }

        let weekDateRangeText: String?
        if let firstDate = weekLayout?.columns.first?.date,
            let lastDate = weekLayout?.columns.last?.date
        {
            weekDateRangeText = "\(firstDate.month)/\(firstDate.day)–\(lastDate.month)/\(lastDate.day)"
        } else {
            weekDateRangeText = nil
        }

        var todayCourses: [CourseOccurrence] = []
        var remainingTodayCourses: [CourseOccurrence] = []
        var remainingSchedule: [WidgetScheduleSlot] = []
        if scope.contains(.todayAgenda) {
            // Single AgendaEngine.forDay expansion yields BOTH today's courses AND timed .block items.
            let dayItems: [AgendaItem]
            if let cached = dayAgendaCache[today] {
                dayItems = cached
            } else {
                let built = AgendaEngine.forDay(
                    snapshot: liveSnapshot,
                    date: today,
                    defaultBlockMinutes: settings.defaultBlockMinutes,
                    includeDoneTasks: false
                )
                dayAgendaCache[today] = built
                dayItems = built
            }

            for item in dayItems {
                switch item {
                case .course(let occ):
                    todayCourses.append(occ)
                    if occ.end > localNow {
                        remainingTodayCourses.append(occ)
                        remainingSchedule.append(.course(occ))
                    }
                case .block(let task, let start, let end):
                    if !task.done && task.source != .PARCEL && end > localNow {
                        let colorIdx = resolveTaskColorIndex(task)
                        remainingSchedule.append(
                            .block(WidgetTimedBlock(task: task, start: start, end: end, colorIndex: colorIdx))
                        )
                    }
                case .event(let event, let start, let end, let allDay):
                    if !allDay && end > localNow {
                        remainingSchedule.append(
                            .event(WidgetTimedEvent(event: event, start: start, end: end))
                        )
                    }
                case .subscribedEvent(let event, let start, let end, let allDay, _, _):
                    if !allDay && end > localNow {
                        remainingSchedule.append(
                            .event(WidgetTimedEvent(event: event, start: start, end: end))
                        )
                    }
                case .task:
                    break
                }
            }
            remainingSchedule.sort { lhs, rhs in
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                return lhs.end < rhs.end
            }
        }

        // 7-day course horizon cached per calendar day, serving both `nextUp` and `upcomingCourses(limit: 4)`.
        let upcoming: [CourseOccurrence]
        let nextUp: NextUp?
        if scope.contains(.nextUp) {
            let horizonCourses: [CourseOccurrence]
            if let cached = upcomingCoursesCacheByDay[today] {
                horizonCourses = cached
            } else if let sem = currentSemester {
                let built = CourseExpander.occurrences(
                    semester: sem,
                    courses: liveSnapshot.courses,
                    exceptions: liveSnapshot.exceptions,
                    from: today,
                    to: today.addingDays(7)
                )
                upcomingCoursesCacheByDay[today] = built
                horizonCourses = built
            } else {
                horizonCourses = []
            }

            upcoming = Array(horizonCourses.filter { $0.end > localNow }.prefix(5))
            if let firstOcc = upcoming.first {
                let related = TaskLogic.forOccurrence(
                    liveSnapshot.tasks,
                    index: courseIndex,
                    occurrence: firstOcc,
                    now: localNow
                )
                .filter { $0.source != .PARCEL }
                .map { task in
                    (
                        task: task,
                        due: TaskLogic.effectiveDue(
                            task: task,
                            index: courseIndex,
                            now: localNow
                        )
                    )
                }
                .sorted { lhs, rhs in
                    switch (lhs.due, rhs.due) {
                    case (let a?, let b?): return a < b
                    case (_?, nil): return true
                    case (nil, _?): return false
                    case (nil, nil): return lhs.task.priority > rhs.task.priority
                    }
                }
                .map(\.task)
                nextUp = NextUp(occurrence: firstOcc, tasks: related)
            } else {
                nextUp = nil
            }
        } else {
            upcoming = []
            nextUp = nil
        }

        // Today/overdue open tasks (for TodayOverviewWidget) vs all open checklist tasks (for TodoChecklistWidget),
        // resolving `dueBeforeNextClass` deadlines against the active semester just like TodayView / TodoView.
        let todayTasks: [GokeTask]
        let checklistTasks: [GokeTask]
        var effectiveDueByTaskId: [String: LocalDateTime] = [:]
        var overdueTaskIds = Set<String>()

        if scope.contains(.todayAgenda) || scope.contains(.checklistTasks) {
            todayTasks = TaskLogic.filter(
                liveSnapshot.tasks,
                smartList: .TODAY,
                index: courseIndex,
                now: localNow
            ).filter { !$0.done && $0.source != .PARCEL }

            if scope.contains(.checklistTasks) {
                let todayIds = Set(todayTasks.map(\.id))
                let restTasks = TaskLogic.filter(
                    liveSnapshot.tasks,
                    smartList: .ALL,
                    index: courseIndex,
                    now: localNow
                ).filter { !$0.done && $0.source != .PARCEL && !todayIds.contains($0.id) }
                checklistTasks = todayTasks + restTasks
            } else {
                checklistTasks = todayTasks
            }

            effectiveDueByTaskId.reserveCapacity(checklistTasks.count)
            for task in checklistTasks {
                if let resolvedDue = TaskLogic.effectiveDue(
                    task: task,
                    index: courseIndex,
                    now: localNow
                ) {
                    effectiveDueByTaskId[task.id] = resolvedDue
                    if TaskLogic.isOverdue(task, due: resolvedDue, now: localNow) {
                        overdueTaskIds.insert(task.id)
                    }
                }
            }
        } else {
            todayTasks = []
            checklistTasks = []
        }

        let upcomingExams: [WidgetExamItem]
        if scope.contains(.examCountdown) {
            let allExams: [WidgetExamItem]
            if let cached = allExamsCache {
                allExams = cached
            } else {
                let effectiveDeferredKeys = Self.effectiveDeferredExamKeys(
                    settings: settings,
                    autoDeferredKeys: autoDeferredExamKeys
                )
                let built = Self.collectExams(snapshot: liveSnapshot, deferredKeys: effectiveDeferredKeys)
                allExamsCache = built
                allExams = built
            }
            upcomingExams = Array(
                allExams
                    .filter { $0.end > localNow }
                    .sorted { lhs, rhs in
                        if lhs.start != rhs.start { return lhs.start < rhs.start }
                        return lhs.title < rhs.title
                    }
                    .prefix(6)
            )
        } else {
            upcomingExams = []
        }

        return GokeWidgetEntry(
            date: date,
            localNow: localNow,
            isPlaceholder: isPlaceholder,
            settings: settings,
            theme: theme,
            currentSemesterName: currentSemester?.name,
            currentWeekNumber: currentWeekNumber,
            displayWeekNumber: displayWeekNumber,
            weekDateRangeText: weekDateRangeText,
            nextUp: nextUp,
            todayCourses: todayCourses,
            remainingTodayCourses: remainingTodayCourses,
            upcomingCoursesCache: upcoming,
            remainingTodaySchedule: remainingSchedule,
            todayTasks: todayTasks,
            checklistTasks: checklistTasks,
            effectiveDueByTaskId: effectiveDueByTaskId,
            overdueTaskIds: overdueTaskIds,
            currentWeekLayout: weekLayout,
            upcomingExams: upcomingExams
        )
    }

    /// Combines manually deferred exam keys with persisted grade-auto-deferred keys while respecting user un-deferrals.
    static func effectiveDeferredExamKeys(
        settings: AppSettings,
        autoDeferredKeys: Set<String>
    ) -> Set<String> {
        settings.deferredExamKeys.union(
            autoDeferredKeys.subtracting(settings.dismissedAutoDeferredExamKeys)
        )
    }

    /// Lightweight exam collector built strictly on `GokeCoreModel` + `ExamTextHelper` (no `GokeCore` dependency).
    static func collectExams(snapshot: AppSnapshot, deferredKeys: Set<String>) -> [WidgetExamItem] {
        var out: [WidgetExamItem] = []
        let activeCourses = snapshot.courses.filter { $0.deletedAt == nil && $0.isExam }
        let activeExceptions = snapshot.exceptions.filter { $0.deletedAt == nil }

        for sem in snapshot.semesters where sem.deletedAt == nil && !sem.isReference {
            let semExamCourses = activeCourses.filter { $0.semesterId == sem.id }
            guard !semExamCourses.isEmpty else { continue }
            let cal = SemesterCalendar(semester: sem)
            let allWeeks = semExamCourses.flatMap(\.weeks)
            let minWeek = min(allWeeks.min() ?? 1, 1)
            let maxWeek = max(allWeeks.max() ?? sem.totalWeeks, sem.totalWeeks)
            let occs =
                CourseExpander
                .occurrences(
                    semester: sem,
                    courses: semExamCourses,
                    exceptions: activeExceptions,
                    from: cal.weekStart(minWeek),
                    to: cal.weekEnd(maxWeek)
                )
                .filter { $0.course.isExam }
            for occ in occs {
                let c = occ.course
                let key = "course:\(c.id):\(occ.originalWeek)"
                if deferredKeys.contains(key) { continue }
                let display = WidgetFormat.splitExamDisplay(c.name)
                out.append(
                    WidgetExamItem(
                        id: key,
                        title: display.title,
                        badgeShort: display.badgeShort,
                        start: occ.start,
                        end: occ.end,
                        room: occ.room.trimmingCharacters(in: .whitespacesAndNewlines),
                        seat: ExamTextHelper.extractExamSeat(from: c.note),
                        note: c.note.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                )
            }
        }

        for e in snapshot.events where e.deletedAt == nil && e.kind == .EXAM {
            let key = "event:\(e.id)"
            if deferredKeys.contains(key) { continue }
            let display = WidgetFormat.splitExamDisplay(e.title)
            out.append(
                WidgetExamItem(
                    id: key,
                    title: display.title,
                    badgeShort: display.badgeShort,
                    start: e.start,
                    end: e.end,
                    room: e.location.trimmingCharacters(in: .whitespacesAndNewlines),
                    seat: ExamTextHelper.extractExamSeat(from: e.note),
                    note: e.note.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            )
        }

        for t in snapshot.tasks where t.deletedAt == nil && t.isExam && !t.dropped {
            let key = "task:\(t.id)"
            if deferredKeys.contains(key) { continue }
            let start: LocalDateTime
            let end: LocalDateTime
            if let blockStart = t.blockStart {
                start = blockStart
                end = blockStart.addingMinutes(max(1, t.blockMinutes ?? 120))
            } else if let due = t.due {
                start = due
                end = t.dueHasTime ? due.addingMinutes(120) : due.date.atTime(LocalTime(hour: 23, minute: 59))
            } else if let startDate = t.startDate {
                start = startDate.atTime(LocalTime(hour: 0, minute: 0))
                end = startDate.atTime(LocalTime(hour: 23, minute: 59))
            } else {
                continue
            }
            let display = WidgetFormat.splitExamDisplay(t.title)
            out.append(
                WidgetExamItem(
                    id: key,
                    title: display.title,
                    badgeShort: display.badgeShort,
                    start: start,
                    end: end,
                    room: (t.extra["location"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    seat: ExamTextHelper.extractExamSeat(from: t.note),
                    note: t.note.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            )
        }

        return out
    }
}

/// Lightweight, immutable, `Sendable` timeline entry shared across all Goke WidgetKit widgets.
/// Precomputes display slices and retains ZERO `AppSnapshot` copies to stay well under iOS's 30 MB Jetsam cap.
struct GokeWidgetEntry: TimelineEntry, Sendable {
    let date: Date
    let localNow: LocalDateTime
    let isPlaceholder: Bool
    let settings: AppSettings
    let theme: GokeTheme
    let currentSemesterName: String?
    /// Non-nil ONLY when today falls inside the active semester dates (nil during vacation).
    let currentWeekNumber: Int?
    /// Clamped week number used for mini timetable preview even during vacation.
    let displayWeekNumber: Int?
    /// Short date span for the displayed timetable week (e.g. `"11/24–11/30"`).
    let weekDateRangeText: String?
    let nextUp: NextUp?
    let todayCourses: [CourseOccurrence]
    let remainingTodayCourses: [CourseOccurrence]
    let upcomingCoursesCache: [CourseOccurrence]
    let remainingTodaySchedule: [WidgetScheduleSlot]
    /// Overdue + due-today open tasks (non-parcel), matching Android `Today` / `TodoWidgetProvider`.
    let todayTasks: [GokeTask]
    /// All open tasks (today/overdue first, followed by upcoming/inbox; non-parcel).
    let checklistTasks: [GokeTask]
    /// Resolved effective deadlines (including `dueBeforeNextClass`) keyed by `task.id`.
    let effectiveDueByTaskId: [String: LocalDateTime]
    /// Precomputed overdue task IDs matching `TaskLogic.isOverdue(..., due: effectiveDue, now: localNow)`.
    let overdueTaskIds: Set<String>
    let currentWeekLayout: TimetableWeekLayout?
    /// Upcoming / in-progress exams sorted chronologically for `ExamCountdownWidget`.
    let upcomingExams: [WidgetExamItem]

    init(
        date: Date,
        localNow: LocalDateTime,
        isPlaceholder: Bool,
        settings: AppSettings,
        theme: GokeTheme,
        currentSemesterName: String?,
        currentWeekNumber: Int?,
        displayWeekNumber: Int?,
        weekDateRangeText: String?,
        nextUp: NextUp?,
        todayCourses: [CourseOccurrence],
        remainingTodayCourses: [CourseOccurrence],
        upcomingCoursesCache: [CourseOccurrence],
        remainingTodaySchedule: [WidgetScheduleSlot],
        todayTasks: [GokeTask],
        checklistTasks: [GokeTask],
        effectiveDueByTaskId: [String: LocalDateTime] = [:],
        overdueTaskIds: Set<String> = [],
        currentWeekLayout: TimetableWeekLayout?,
        upcomingExams: [WidgetExamItem] = []
    ) {
        self.date = date
        self.localNow = localNow
        self.isPlaceholder = isPlaceholder
        self.settings = settings
        self.theme = theme
        self.currentSemesterName = currentSemesterName
        self.currentWeekNumber = currentWeekNumber
        self.displayWeekNumber = displayWeekNumber
        self.weekDateRangeText = weekDateRangeText
        self.nextUp = nextUp
        self.todayCourses = todayCourses
        self.remainingTodayCourses = remainingTodayCourses
        self.upcomingCoursesCache = upcomingCoursesCache
        self.remainingTodaySchedule = remainingTodaySchedule
        self.todayTasks = todayTasks
        self.checklistTasks = checklistTasks
        self.effectiveDueByTaskId = effectiveDueByTaskId
        self.overdueTaskIds = overdueTaskIds
        self.currentWeekLayout = currentWeekLayout
        self.upcomingExams = upcomingExams
    }

    init(
        date: Date,
        payload: WidgetSnapshotPayload?,
        settingsOverride: AppSettings? = nil,
        autoDeferredExamKeys: Set<String> = [],
        scope: WidgetTimelineScope = .all,
        isPlaceholder: Bool = false,
        timeZone: TimeZone = .current
    ) {
        self = WidgetTimelineBuilder(
            payload: payload,
            settingsOverride: settingsOverride,
            autoDeferredExamKeys: autoDeferredExamKeys,
            scope: scope
        )
        .buildEntry(date: date, isPlaceholder: isPlaceholder, timeZone: timeZone)
    }

    /// Returns the resolved effective due timestamp (including `dueBeforeNextClass`) for `task`.
    func effectiveDue(for task: GokeTask) -> LocalDateTime? {
        effectiveDueByTaskId[task.id] ?? task.due
    }

    /// Returns whether `task` is overdue at `localNow`, respecting `dueBeforeNextClass`.
    func isOverdue(_ task: GokeTask) -> Bool {
        if overdueTaskIds.contains(task.id) {
            return true
        }
        return TaskLogic.isOverdue(task, due: effectiveDue(for: task), now: localNow)
    }

    /// Upcoming (or ongoing) courses within the next 7 days, precomputed chronologically.
    func upcomingCourses(limit: Int, horizonDays: Int = 7) -> [CourseOccurrence] {
        guard limit > 0 else { return [] }
        return Array(upcomingCoursesCache.prefix(limit))
    }

    /// Whether courses were scheduled today and every one of them has already finished.
    var hasFinishedAllTodayCourses: Bool {
        !todayCourses.isEmpty && remainingTodayCourses.isEmpty
    }

    /// Returns whether `occurrence` is currently in progress at `localNow`.
    func isInProgress(_ occurrence: CourseOccurrence) -> Bool {
        occurrence.start <= localNow && occurrence.end > localNow
    }
}

// MARK: - Timeline Provider

/// Shared WidgetKit `TimelineProvider` reading `AppGroupContainer.shared.readWidgetSnapshot()`.
/// Generates smart transition entries at today's class/block boundaries, mid-class progress ticks,
/// and guaranteed midnight rollover without burning WidgetKit's daily reload budget.
struct WidgetSnapshotProvider: TimelineProvider, Sendable {
    typealias Entry = GokeWidgetEntry

    let scope: WidgetTimelineScope

    init(scope: WidgetTimelineScope = .all) {
        self.scope = scope
    }

    func placeholder(in context: Context) -> GokeWidgetEntry {
        Self.samplePlaceholderEntry(now: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (GokeWidgetEntry) -> Void) {
        let now = Date()
        let appGroup = AppGroupContainer.shared
        let autoDeferredExamKeys = appGroup.readAutoDeferredExamKeys()
        if let payload = Self.loadPayload(appGroup: appGroup) {
            let liveSettings = appGroup.readAppSettings(fallback: payload.settings)
            completion(
                GokeWidgetEntry(
                    date: now,
                    payload: payload,
                    settingsOverride: liveSettings,
                    autoDeferredExamKeys: autoDeferredExamKeys,
                    scope: scope,
                    isPlaceholder: false
                )
            )
        } else if context.isPreview {
            completion(Self.samplePlaceholderEntry(now: now))
        } else {
            let liveSettings = appGroup.readAppSettings(fallback: .default)
            completion(
                GokeWidgetEntry(
                    date: now,
                    payload: nil,
                    settingsOverride: liveSettings,
                    autoDeferredExamKeys: autoDeferredExamKeys,
                    scope: scope,
                    isPlaceholder: false
                )
            )
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<GokeWidgetEntry>) -> Void) {
        let now = Date()
        let appGroup = AppGroupContainer.shared
        let payload = Self.loadPayload(appGroup: appGroup)
        let liveSettings = appGroup.readAppSettings(fallback: payload?.settings ?? .default)
        let autoDeferredExamKeys = appGroup.readAutoDeferredExamKeys()
        let builder = WidgetTimelineBuilder(
            payload: payload,
            settingsOverride: liveSettings,
            autoDeferredExamKeys: autoDeferredExamKeys,
            scope: scope
        )

        // When both widget-snapshot.json and LaunchTimetableCache are absent (e.g. cold install race),
        // retry in 15 minutes instead of staying blank until midnight.
        guard payload != nil else {
            let emptyEntry = builder.buildEntry(date: now, isPlaceholder: false)
            completion(Timeline(entries: [emptyEntry], policy: .after(now.addingTimeInterval(15 * 60))))
            return
        }

        let transitionDates = Self.computeTransitionDates(
            now: now,
            liveSnapshot: builder.liveSnapshot,
            settings: builder.settings,
            autoDeferredExamKeys: autoDeferredExamKeys,
            scope: scope,
            courseIndex: builder.courseIndex
        )

        var entries: [GokeWidgetEntry] = []
        entries.reserveCapacity(transitionDates.count + 1)
        entries.append(builder.buildEntry(date: now, isPlaceholder: false))
        for date in transitionDates {
            entries.append(builder.buildEntry(date: date, isPlaceholder: false))
        }

        // Reload right after the last precomputed transition (typically 00:01 after midnight rollover)
        // instead of burning WidgetKit's daily reload budget every 30 minutes.
        let nextReload: Date
        if let lastTransition = transitionDates.last {
            nextReload = lastTransition.addingTimeInterval(60)
        } else {
            nextReload = now.addingTimeInterval(4 * 3600)
        }

        completion(Timeline(entries: entries, policy: .after(nextReload)))
    }

    /// Loads `widget-snapshot.json` first, gracefully falling back to `LaunchTimetableCache`
    /// if the JSON snapshot is temporarily absent or mid-install.
    static func loadPayload(appGroup: AppGroupContainer = .shared) -> WidgetSnapshotPayload? {
        if let payload = appGroup.readWidgetSnapshot() {
            return payload
        }
        if let cachedSnapshot = appGroup.readLaunchTimetableSnapshot() {
            let settings = appGroup.readAppSettings(fallback: .default)
            return WidgetSnapshotPayload(snapshot: cachedSnapshot, settings: settings)
        }
        return nil
    }

    /// Computes today's upcoming class/block transition timestamps, optional 15-min progress ticks
    /// during any ongoing session, plus a guaranteed midnight rollover entry.
    static func computeTransitionDates(
        now: Date,
        payload: WidgetSnapshotPayload?,
        autoDeferredExamKeys: Set<String> = [],
        scope: WidgetTimelineScope = .all,
        timeZone: TimeZone = .current
    ) -> [Date] {
        let live = (payload?.snapshot ?? AppSnapshot()).live()
        let settings = payload?.settings ?? .default
        return computeTransitionDates(
            now: now,
            liveSnapshot: live,
            settings: settings,
            autoDeferredExamKeys: autoDeferredExamKeys,
            scope: scope,
            timeZone: timeZone
        )
    }

    static func computeTransitionDates(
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

        // WeeklyTimetableWidget only changes on midnight rollover (2 total entries: now + tomorrowStart).
        if !scope.contains(.intraDayTicks) && !scope.contains(.checklistTasks) && !scope.contains(.examCountdown) {
            return tomorrowStart > now ? [tomorrowStart] : []
        }

        var boundaryCandidates: [Date] = []
        var tickCandidates: [Date] = []

        func appendOngoingTicks(start: Date, end: Date) {
            guard start <= now && end > now else { return }
            let tickInterval: TimeInterval = 15 * 60
            var tick = now.addingTimeInterval(tickInterval)
            var count = 0
            while tick < end.addingTimeInterval(-60) && count < 4 {
                tickCandidates.append(tick)
                tick = tick.addingTimeInterval(tickInterval)
                count += 1
            }
        }

        if scope.contains(.intraDayTicks) {
            // Expand today's courses, timed blocks, and timed events in a single pass.
            let dayItems = AgendaEngine.forDay(
                snapshot: snapshot,
                date: localNow.date,
                defaultBlockMinutes: settings.defaultBlockMinutes,
                includeDoneTasks: false
            )
            for item in dayItems {
                switch item {
                case .course(let occ):
                    let startDate = occ.start.toDate(in: timeZone)
                    let endDate = occ.end.toDate(in: timeZone)
                    if startDate > now && startDate < tomorrowStart {
                        boundaryCandidates.append(startDate)
                    }
                    if endDate > now && endDate < tomorrowStart {
                        boundaryCandidates.append(endDate)
                    }
                    appendOngoingTicks(start: startDate, end: endDate)
                case .block(let task, let start, let end):
                    guard !task.done && task.source != .PARCEL else { continue }
                    let startDate = start.toDate(in: timeZone)
                    let endDate = end.toDate(in: timeZone)
                    if startDate > now && startDate < tomorrowStart {
                        boundaryCandidates.append(startDate)
                    }
                    if endDate > now && endDate < tomorrowStart {
                        boundaryCandidates.append(endDate)
                    }
                    appendOngoingTicks(start: startDate, end: endDate)
                case .event(_, let start, let end, let allDay),
                    .subscribedEvent(_, let start, let end, let allDay, _, _):
                    guard !allDay else { continue }
                    let startDate = start.toDate(in: timeZone)
                    let endDate = end.toDate(in: timeZone)
                    if startDate > now && startDate < tomorrowStart {
                        boundaryCandidates.append(startDate)
                    }
                    if endDate > now && endDate < tomorrowStart {
                        boundaryCandidates.append(endDate)
                    }
                    appendOngoingTicks(start: startDate, end: endDate)
                case .task:
                    break
                }
            }
        }

        // Timed task deadlines today so tasks flip to overdue immediately when due passes.
        if scope.contains(.checklistTasks) || scope.contains(.todayAgenda) {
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

        // Today's exam start/end boundaries so exams flip to in-progress / finished cleanly before midnight rollover.
        if scope.contains(.examCountdown) {
            let effectiveDeferredKeys = WidgetTimelineBuilder.effectiveDeferredExamKeys(
                settings: settings,
                autoDeferredKeys: autoDeferredExamKeys
            )
            let exams = WidgetTimelineBuilder.collectExams(
                snapshot: snapshot,
                deferredKeys: effectiveDeferredKeys
            )
            for exam in exams where exam.start.date == localNow.date || exam.end.date == localNow.date {
                let startDate = exam.start.toDate(in: timeZone)
                let endDate = exam.end.toDate(in: timeZone)
                if startDate > now && startDate < tomorrowStart {
                    boundaryCandidates.append(startDate)
                }
                if endDate > now && endDate < tomorrowStart {
                    boundaryCandidates.append(endDate)
                }
            }
        }

        // Prioritize exact boundary transitions over 15-min ongoing progress ticks so evening classes
        // and overdue transitions are never truncated by earlier progress ticks.
        let maxIntraDay = 24
        let sortedBoundaries = Array(Set(boundaryCandidates).sorted().prefix(maxIntraDay))
        let remainingBudget = max(0, maxIntraDay - sortedBoundaries.count)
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

    /// Builds a realistic sample placeholder entry for the iOS Widget Gallery preview.
    static func samplePlaceholderEntry(now: Date) -> GokeWidgetEntry {
        let today = LocalDate.today()
        let week1Monday = today.startOfWeekMonday.addingWeeks(-5)
        let sem = Semester(
            id: "preview-sem",
            name: "2026 秋季学期",
            week1Monday: week1Monday,
            totalWeeks: 20,
            periods: GdutPeriods.default,
            isCurrent: true
        )
        let dow = today.dayOfWeek
        let nextDow = dow < 5 ? dow + 1 : 1
        let courses: [Course] = [
            Course(
                id: "preview-c1",
                semesterId: sem.id,
                name: "高等数学 A(1)",
                teacher: "陈老师",
                room: "教2-301",
                dayOfWeek: dow,
                startPeriod: 1,
                endPeriod: 2,
                weeks: WeekSets.all(16),
                colorIndex: 1
            ),
            Course(
                id: "preview-c2",
                semesterId: sem.id,
                name: "数据结构与算法",
                teacher: "林老师",
                room: "实验楼 B402",
                dayOfWeek: dow,
                startPeriod: 5,
                endPeriod: 6,
                weeks: WeekSets.all(16),
                colorIndex: 0
            ),
            Course(
                id: "preview-c3",
                semesterId: sem.id,
                name: "大学英语",
                teacher: "王老师",
                room: "教4-108",
                dayOfWeek: nextDow,
                startPeriod: 3,
                endPeriod: 4,
                weeks: WeekSets.all(16),
                colorIndex: 2
            ),
        ]
        let tasks: [GokeTask] = [
            GokeTask(
                id: "preview-t1",
                title: "高数第三章习题",
                priority: 2,
                due: today.atTime(hour: 22, minute: 0),
                dueHasTime: true,
                courseId: "preview-c1"
            ),
            GokeTask(
                id: "preview-t2",
                title: "提交数据结构实验报告",
                priority: 3,
                due: today.atTime(hour: 23, minute: 59),
                dueHasTime: true,
                courseId: "preview-c2"
            ),
        ]
        let events: [Event] = [
            Event(
                id: "preview-e1",
                title: "期末考试：高等数学 A(1)",
                start: today.addingDays(3).atTime(hour: 9, minute: 0),
                end: today.addingDays(3).atTime(hour: 11, minute: 0),
                location: "教2-301",
                note: "座位号 18",
                kind: .EXAM
            ),
            Event(
                id: "preview-e2",
                title: "期末考试：数据结构与算法",
                start: today.addingDays(6).atTime(hour: 14, minute: 30),
                end: today.addingDays(6).atTime(hour: 16, minute: 30),
                location: "教4-205",
                note: "座位号 07",
                kind: .EXAM
            ),
        ]
        let snapshot = AppSnapshot(
            semesters: [sem],
            courses: courses,
            events: events,
            tasks: tasks
        )
        let payload = WidgetSnapshotPayload(snapshot: snapshot, settings: .default)
        return GokeWidgetEntry(date: now, payload: payload, isPlaceholder: true)
    }
}

// MARK: - Shared Widget Formatting, Deep Links & Controls

enum WidgetDeepLink {
    static let today = URL(string: "goke://today")!
    static let timetable = URL(string: "goke://timetable")!
    static let todo = URL(string: "goke://todo")!
    static let exams = URL(string: "goke://exams")!
    static let quickAdd = URL(string: "goke://quickadd")!

    static func todoItem(_ id: String) -> URL {
        URL(string: "goke://todo/\(id)") ?? todo
    }

    static func course(_ id: String) -> URL {
        URL(string: "goke://course?id=\(id)") ?? timetable
    }

    static func event(_ id: String) -> URL {
        URL(string: "goke://event/\(id)") ?? today
    }
}

enum WidgetFormat {
    static func hhmm(_ time: LocalTime) -> String {
        String(format: "%02d:%02d", time.hour, time.minute)
    }

    static func timeRange(start: LocalTime, end: LocalTime) -> String {
        "\(hhmm(start))–\(hhmm(end))"
    }

    static func periodRange(start: Int, end: Int) -> String {
        start == end ? "第\(start)节" : "\(start)-\(end)节"
    }

    static func shortDate(_ date: LocalDate) -> String {
        "\(date.month)月\(date.day)日"
    }

    static func weekdayShort(_ dayOfWeek: Int) -> String {
        switch dayOfWeek {
        case 1: "一"
        case 2: "二"
        case 3: "三"
        case 4: "四"
        case 5: "五"
        case 6: "六"
        case 7: "日"
        default: ""
        }
    }

    static func weekdayLabel(_ dayOfWeek: Int) -> String {
        "周\(weekdayShort(dayOfWeek))"
    }

    static func relativeDayLabel(from today: LocalDate, to target: LocalDate) -> String {
        let diff = today.daysUntil(target)
        switch diff {
        case ..<0: return "已逾期"
        case 0: return "今天"
        case 1: return "明天"
        case 2: return "后天"
        default: return "\(diff)天后"
        }
    }

    /// Deterministic FNV-1a color index (0..<8) so colors never shuffle across widget process restarts.
    static func stableColorIndex(for key: String) -> Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return Int(hash % 8)
    }

    /// Safe bounded countdown `Text` that freezes cleanly at `0:00` once `end` passes
    /// (never reverses and counts UP like `Text(date, style: .timer)`).
    static func countdownText(start: Date, end: Date, fallback: String = "0:00") -> Text {
        if end > start {
            return Text(timerInterval: start...end, countsDown: true)
        }
        return Text(fallback)
    }

    /// Returns true on iOS 18+ Tinted / Accented Home Screen rendering modes so widgets drop
    /// opaque pastel fills in favor of clean borders/tints and `.widgetAccentable()` highlights.
    static func isAccentedMode(_ renderingMode: WidgetRenderingMode) -> Bool {
        if #available(iOS 18.0, *) {
            return renderingMode != .fullColor
        }
        return false
    }

    private static var examPrefixRegex: Regex<(Substring, Substring, Substring)> {
        /^((?:期中|期末|随堂|结课|实验|上机)?(?:考试|测验|小测|考核)|(?:期中|期末|随堂|结课)测试|补考|重考|缓考|机考|机试)\s*[:：·\-—]\s*(.*)$/
    }

    /// Formats an exam course location cleanly with extracted seat number when present.
    static func examLocationLine(room: String, note: String) -> String {
        let loc = room.trimmingCharacters(in: .whitespacesAndNewlines)
        let seat = ExamTextHelper.extractExamSeat(from: note)
        switch (loc.isEmpty, seat) {
        case (false, let s?): return "\(loc) · 座位 \(s)"
        case (false, nil): return loc
        case (true, let s?): return "座位 \(s)"
        case (true, nil): return ""
        }
    }

    /// Splits a raw exam title into its deduplicated badge (`badgeFull` / 2-char `badgeShort`)
    /// and clean title without redundant prefixes.
    static func splitExamDisplay(_ rawName: String, fallbackBadge: String = "考试") -> WidgetExamDisplay {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)

        var extractedPrefix: String?
        var extractedRest: String?
        if let match = trimmed.firstMatch(of: examPrefixRegex) {
            let p = String(match.output.1).trimmingCharacters(in: .whitespacesAndNewlines)
            if !p.isEmpty { extractedPrefix = p }
            let rest = String(match.output.2).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty { extractedRest = rest }
        }

        let cleanTitle = (extractedRest ?? trimmed)
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
        let fallback = fallbackBadge.trimmingCharacters(in: .whitespacesAndNewlines)
        let badgeFull = extractedPrefix ?? (fallback.isEmpty ? "考试" : fallback)
        return WidgetExamDisplay(
            badgeFull: badgeFull,
            badgeShort: shortenExamBadge(badgeFull),
            title: cleanTitle
        )
    }

    private static func shortenExamBadge(_ badgeFull: String) -> String {
        if badgeFull.contains("期中") { return "期中" }
        if badgeFull.contains("期末") { return "期末" }
        if badgeFull.contains("随堂") { return "随堂" }
        if badgeFull.contains("结课") { return "结课" }
        if badgeFull.contains("补考") { return "补考" }
        if badgeFull.contains("重考") { return "重考" }
        if badgeFull.contains("缓考") { return "缓考" }
        if badgeFull.contains("机考") || badgeFull.contains("机试") || badgeFull.contains("上机") { return "机考" }
        if badgeFull.contains("实验") { return "实验" }
        if badgeFull.contains("测验") || badgeFull.contains("小测") || badgeFull.contains("测试") { return "测验" }
        return String(badgeFull.prefix(2))
    }

    /// Resolves concise metadata for a scheduled `.block` task (location or primary tag).
    static func blockMetadata(for task: GokeTask) -> String {
        let loc = (task.extra["location"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !loc.isEmpty { return loc }
        if let tag = task.tags.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return tag
        }
        return "日程块"
    }
}

/// Shared layout tokens unifying padding, concentric corner radii, typography, and alignment
/// across all Goke Home Screen widgets (verified against iPhone 11 Small 169×169, Medium 360×169,
/// Large 360×376 with `.contentMarginsDisabled()`).
enum WidgetMetrics {
    /// Editorial outer padding for `NextClass`, `TodayOverview`, `TodoChecklist`, and `HotWater`
    /// (adapts cleanly from 141pt SE/mini canvases up to 170pt+ Pro Max canvases).
    static let editorialPadding: CGFloat = 14
    /// Compact grid padding for `WeeklyTimetableWidget`.
    static let gridPaddingH: CGFloat = 10
    static let gridPaddingV: CGFloat = 11

    /// Returns adaptive editorial padding so narrow 141pt widgets (SE/mini) keep comfortable inner room.
    static func editorialPadding(for size: CGSize) -> CGFloat {
        min(size.width, size.height) < 150 ? 11 : editorialPadding
    }

    /// Returns adaptive horizontal padding for `WeeklyTimetableWidget`.
    static func gridPaddingH(for size: CGSize) -> CGFloat {
        size.width < 150 ? 8 : gridPaddingH
    }

    /// Returns adaptive vertical padding for `WeeklyTimetableWidget`.
    static func gridPaddingV(for size: CGSize) -> CGFloat {
        size.height < 150 ? 8 : gridPaddingV
    }
    /// Concentric inner card radius inside `editorialPadding` of ~22–24pt outer widget radius.
    static let cardRadius: CGFloat = 10
    /// Concentric right-side full-height action tile radius (`HotWaterWidget` Medium).
    static let tileRadius: CGFloat = 12
    /// Unified `+` quick-add button diameter across `TodayOverviewWidget` and `TodoChecklistWidget`.
    static let quickAddSize: CGFloat = 24
    /// Unified leading time column width across `TodayOverviewWidget` and `NextClassWidget`.
    static let timeColumnWidth: CGFloat = 42
    /// Unified task title font size across `TodayOverviewWidget` and `TodoChecklistWidget`.
    static let taskTitleSize: CGFloat = 13
    /// Interactive checkbox hit frame (`24×24`) and visual square (`16×16`) with `-4pt` optical lead.
    static let checkButtonHitSize: CGFloat = 24
    static let checkBoxSize: CGFloat = 16
    static let checkOpticalLeading: CGFloat = -4
}

/// Shared 24×24pt circular `+` quick-add button used across Todo and Today widgets.
struct WidgetQuickAddButton: View {
    let theme: GokeTheme
    let isAccented: Bool

    var body: some View {
        Link(destination: WidgetDeepLink.quickAdd) {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(isAccented ? Color.primary : theme.onAccentContainer)
                .frame(width: WidgetMetrics.quickAddSize, height: WidgetMetrics.quickAddSize)
                .background(
                    isAccented ? Color.primary.opacity(0.14) : theme.accentContainer,
                    in: Circle()
                )
                .widgetAccentable()
        }
        .accessibilityLabel("快速添加待办")
    }
}

/// Shared 24×24pt interactive circular `MintCheck` checkbox (16×16 visual circle) for Todo & Today widgets.
/// Pair with `.padding(.leading, WidgetMetrics.checkOpticalLeading)` (`-4pt`) so the visual circle left edge
/// aligns flush at `x = 0pt` with the widget header.
struct WidgetMintCheckButton: View {
    let task: GokeTask
    let overdue: Bool
    let theme: GokeTheme
    let isAccented: Bool

    var body: some View {
        let strokeColor: Color =
            if isAccented {
                overdue ? Color.primary : Color.secondary
            } else {
                overdue ? theme.error : (theme.priorityColor(task.priority) ?? theme.outline)
            }

        Button(intent: ToggleWidgetTaskIntent(taskId: task.id)) {
            ZStack {
                if task.done {
                    Circle()
                        .fill(isAccented ? Color.primary : theme.accent)
                        .frame(width: WidgetMetrics.checkBoxSize, height: WidgetMetrics.checkBoxSize)
                    Image(systemName: "checkmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(isAccented ? Color.black : theme.onAccent)
                } else {
                    Circle()
                        .strokeBorder(strokeColor, lineWidth: 1.5)
                        .frame(width: WidgetMetrics.checkBoxSize, height: WidgetMetrics.checkBoxSize)
                }
            }
            .frame(width: WidgetMetrics.checkButtonHitSize, height: WidgetMetrics.checkButtonHitSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .widgetAccentable(task.done || overdue)
        .accessibilityLabel(task.done ? "标记「\(task.title)」为未完成" : "完成「\(task.title)」")
    }
}

/// Shared interactive task row with `WidgetMintCheckButton`, deep-linked title, and relative due label
/// used across `TodayOverviewWidget` and `TodoChecklistWidget`.
struct WidgetInteractiveTaskRow: View {
    let task: GokeTask
    let entry: GokeWidgetEntry
    let isAccented: Bool

    var body: some View {
        let theme = entry.theme
        let overdue = entry.isOverdue(task)
        let resolvedDue = entry.effectiveDue(for: task)

        HStack(spacing: 4) {
            WidgetMintCheckButton(
                task: task,
                overdue: overdue,
                theme: theme,
                isAccented: isAccented
            )
            .padding(.leading, WidgetMetrics.checkOpticalLeading)

            Link(destination: WidgetDeepLink.todoItem(task.id)) {
                HStack(spacing: 6) {
                    Text(task.title)
                        .font(.system(size: WidgetMetrics.taskTitleSize, weight: .medium))
                        .foregroundStyle(isAccented ? Color.primary : theme.ink)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer(minLength: 4)
                    if let due = resolvedDue {
                        let hasTime = task.dueHasTime || task.dueBeforeNextClass
                        let label =
                            hasTime && due.date == entry.localNow.date
                            ? WidgetFormat.hhmm(due.time)
                            : WidgetFormat.relativeDayLabel(from: entry.localNow.date, to: due.date)
                        Text(label)
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(
                                isAccented
                                    ? (overdue ? Color.primary : Color.secondary)
                                    : (overdue ? theme.error : theme.muted)
                            )
                            .lineLimit(1)
                            .widgetAccentable(overdue)
                    }
                }
                .frame(minHeight: WidgetMetrics.checkButtonHitSize)
                .contentShape(Rectangle())
            }
        }
    }
}

/// Split exam display metadata (badge + clean title without redundant prefix).
struct WidgetExamDisplay: Sendable, Equatable, Hashable {
    let badgeFull: String
    let badgeShort: String
    let title: String
}

/// Lightweight exam entry projected strictly from `GokeCoreModel` + `ExamTextHelper` for `ExamCountdownWidget`.
struct WidgetExamItem: Sendable, Hashable, Identifiable {
    let id: String
    let title: String
    let badgeShort: String
    let start: LocalDateTime
    let end: LocalDateTime
    let room: String
    let seat: String?
    let note: String

    var locationLine: String {
        WidgetFormat.examLocationLine(room: room, note: note)
    }

    func isInProgress(at now: LocalDateTime) -> Bool {
        start <= now && end > now
    }

    func daysUntil(from now: LocalDateTime) -> Int {
        now.date.daysUntil(start.date)
    }
}

/// Geometry helper ensuring circular widgets and `nxn` square slots render true 1:1 circles
/// without elliptical stretching across different device sizes.
struct WidgetCircleMetrics: Sendable, Equatable {
    let diameter: CGFloat
    let isSquareSlot: Bool
    let isCompactWidth: Bool

    init(size: CGSize) {
        let w = max(1, size.width)
        let h = max(1, size.height)
        self.diameter = min(w, h)
        let ratio = max(w, h) / min(w, h)
        self.isSquareSlot = (h >= w) ? (ratio <= 1.45) : (ratio <= 1.35)
        self.isCompactWidth = w < 155
    }
}

/// Timed `.block` item projected for WidgetKit today schedule rows.
struct WidgetTimedBlock: Sendable, Hashable, Identifiable {
    let task: GokeTask
    let start: LocalDateTime
    let end: LocalDateTime
    let colorIndex: Int

    var id: String { "block:\(task.id)#\(start.description)" }

    var durationMinutes: Int {
        max(1, Int(start.secondsUntil(end) / 60))
    }
}

/// Timed calendar event projected for WidgetKit today schedule rows.
struct WidgetTimedEvent: Sendable, Hashable, Identifiable {
    let event: Event
    let start: LocalDateTime
    let end: LocalDateTime

    var id: String { "event:\(event.id)#\(start.description)" }
}

/// Unified remaining-today schedule entry (course, timed `.block`, or timed `.event`) for `TodayOverviewWidget`.
enum WidgetScheduleSlot: Sendable, Hashable, Identifiable {
    case course(CourseOccurrence)
    case block(WidgetTimedBlock)
    case event(WidgetTimedEvent)

    var id: String {
        switch self {
        case .course(let occ): return "course:\(occ.id)"
        case .block(let block): return block.id
        case .event(let timedEvent): return timedEvent.id
        }
    }

    var start: LocalDateTime {
        switch self {
        case .course(let occ): return occ.start
        case .block(let block): return block.start
        case .event(let timedEvent): return timedEvent.start
        }
    }

    var end: LocalDateTime {
        switch self {
        case .course(let occ): return occ.end
        case .block(let block): return block.end
        case .event(let timedEvent): return timedEvent.end
        }
    }
}

extension View {
    /// Applies explicit Light/Dark appearance when `AppSettings.darkMode` overrides system mode.
    @ViewBuilder
    func widgetPreferredColorScheme(_ darkMode: DarkMode) -> some View {
        switch darkMode {
        case .SYSTEM:
            self
        case .LIGHT:
            self.environment(\.colorScheme, .light)
        case .DARK:
            self.environment(\.colorScheme, .dark)
        }
    }
}
