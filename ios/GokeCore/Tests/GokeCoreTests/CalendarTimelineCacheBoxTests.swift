import Foundation
import Testing
@testable import GokeCore

@Suite("Calendar Timeline Cache Box")
struct CalendarTimelineCacheBoxTests {
    private let baseDate = LocalDate(year: 2026, month: 9, day: 14)  // Monday

    private func makeSnapshot(
        courseCount: Int = 6,
        eventCount: Int = 8,
        taskCount: Int = 30
    ) -> AppSnapshot {
        let semester = Semester(
            id: "sem-1",
            name: "2026 Fall",
            week1Monday: baseDate,
            totalWeeks: 18,
            isCurrent: true
        )
        var courses: [Course] = []
        courses.reserveCapacity(courseCount)
        for idx in 0..<courseCount {
            let dayOfWeek = (idx % 5) + 1
            let startPeriod = ((idx % 4) * 2) + 1
            courses.append(
                Course(
                    id: "c-\(idx)",
                    semesterId: semester.id,
                    name: "Course \(idx)",
                    room: "B\(100 + idx)",
                    dayOfWeek: dayOfWeek,
                    startPeriod: startPeriod,
                    endPeriod: startPeriod + 1,
                    weeks: Set(1...18)
                )
            )
        }

        var events: [Event] = []
        events.reserveCapacity(eventCount)
        for idx in 0..<eventCount {
            let day = baseDate.addingDays(idx % 3)
            let hour = 8 + (idx % 10)
            events.append(
                Event(
                    id: "e-\(idx)",
                    title: "Event \(idx)",
                    start: LocalDateTime(date: day, time: LocalTime(hour: hour, minute: 0)),
                    end: LocalDateTime(date: day, time: LocalTime(hour: hour + 1, minute: 0)),
                    allDay: idx % 5 == 0
                )
            )
        }

        var tasks: [GokeTask] = []
        tasks.reserveCapacity(taskCount)
        for idx in 0..<taskCount {
            let mod = idx % 5
            let task: GokeTask
            switch mod {
            case 0:
                // Scheduled time block
                let day = baseDate.addingDays(idx % 3)
                task = GokeTask(
                    id: "t-\(idx)",
                    title: "Blocked \(idx)",
                    blockStart: LocalDateTime(date: day, time: LocalTime(hour: 10 + (idx % 6), minute: 0)),
                    blockMinutes: nil,
                    sortOrder: idx
                )
            case 1:
                // Overdue unscheduled
                task = GokeTask(
                    id: "t-\(idx)",
                    title: "Overdue \(idx)",
                    priority: idx % 4,
                    due: LocalDateTime(date: baseDate.addingDays(-1), time: LocalTime(hour: 18, minute: 0)),
                    dueHasTime: true,
                    sortOrder: idx
                )
            case 2:
                // Due today unscheduled
                task = GokeTask(
                    id: "t-\(idx)",
                    title: "Today \(idx)",
                    priority: idx % 4,
                    due: LocalDateTime(date: baseDate, time: LocalTime(hour: 20, minute: 0)),
                    dueHasTime: true,
                    sortOrder: idx
                )
            case 3:
                // Inbox unscheduled
                task = GokeTask(
                    id: "t-\(idx)",
                    title: "Inbox \(idx)",
                    priority: idx % 4,
                    sortOrder: idx
                )
            default:
                // Future unscheduled
                task = GokeTask(
                    id: "t-\(idx)",
                    title: "Future \(idx)",
                    priority: idx % 4,
                    due: LocalDateTime(date: baseDate.addingDays(4), time: LocalTime(hour: 12, minute: 0)),
                    dueHasTime: true,
                    sortOrder: idx
                )
            }
            tasks.append(task)
        }

        return AppSnapshot(
            semesters: [semester],
            courses: courses,
            events: events,
            tasks: tasks
        )
    }

    @Test("dayLayouts returns cached result across 120 repeated frame reads and matches uncached output")
    @MainActor
    func dayLayoutsCacheHitAndParity() {
        let snapshot = makeSnapshot()
        let dates = [baseDate, baseDate.addingDays(1), baseDate.addingDays(2)]
        let cache = CalendarTimelineCacheBox()

        let expectedAgenda = AgendaEngine.range(
            snapshot: snapshot,
            from: dates[0],
            to: dates[2],
            defaultBlockMinutes: 45
        )
        let expectedLayouts = dates.map { date in
            TimelineLayout.layoutDay(date: date, items: expectedAgenda[date] ?? [])
        }

        for _ in 0..<120 {
            let result = cache.dayLayouts(
                dates: dates,
                defaultBlockMinutes: 45,
                snapshotRevision: 7,
                snapshot: snapshot
            )
            #expect(result == expectedLayouts)
        }
        #expect(cache.dayLayoutsComputeCount == 1)
    }

    @Test("dayLayouts invalidates when dates, defaultBlockMinutes, or snapshotRevision changes")
    @MainActor
    func dayLayoutsInvalidation() {
        let snapshot = makeSnapshot()
        let day1 = [baseDate]
        let threeDays = [baseDate, baseDate.addingDays(1), baseDate.addingDays(2)]
        let cache = CalendarTimelineCacheBox()

        let initial = cache.dayLayouts(
            dates: day1,
            defaultBlockMinutes: 30,
            snapshotRevision: 1,
            snapshot: snapshot
        )
        #expect(initial.count == 1)
        #expect(cache.dayLayoutsComputeCount == 1)

        // Changing dates invalidates cache
        let expanded = cache.dayLayouts(
            dates: threeDays,
            defaultBlockMinutes: 30,
            snapshotRevision: 1,
            snapshot: snapshot
        )
        #expect(expanded.count == 3)
        #expect(cache.dayLayoutsComputeCount == 2)

        // Changing defaultBlockMinutes invalidates cache
        _ = cache.dayLayouts(
            dates: threeDays,
            defaultBlockMinutes: 60,
            snapshotRevision: 1,
            snapshot: snapshot
        )
        #expect(cache.dayLayoutsComputeCount == 3)

        // Changing snapshotRevision invalidates cache
        _ = cache.dayLayouts(
            dates: threeDays,
            defaultBlockMinutes: 60,
            snapshotRevision: 2,
            snapshot: snapshot
        )
        #expect(cache.dayLayoutsComputeCount == 4)

        // Empty dates returns [] without crashing or incrementing compute count
        let empty = cache.dayLayouts(
            dates: [],
            defaultBlockMinutes: 60,
            snapshotRevision: 2,
            snapshot: snapshot
        )
        #expect(empty.isEmpty)
        #expect(cache.dayLayoutsComputeCount == 4)
    }

    @Test("unscheduledTasks and totalUnscheduledCount cache hits respect minute granularity and filter changes")
    @MainActor
    func unscheduledTasksAndCountCaching() {
        let snapshot = makeSnapshot()
        let cache = CalendarTimelineCacheBox()
        let nowStartOfMinute = LocalDateTime(date: baseDate, time: LocalTime(hour: 10, minute: 30, second: 0))
        let nowMidMinute = LocalDateTime(date: baseDate, time: LocalTime(hour: 10, minute: 30, second: 47))
        let nowNextMinute = LocalDateTime(date: baseDate, time: LocalTime(hour: 10, minute: 31, second: 0))

        let expectedToday = TimelineLayout.unscheduledTasks(snapshot.tasks, filter: .today, now: nowStartOfMinute)
        let expectedInbox = TimelineLayout.unscheduledTasks(snapshot.tasks, filter: .inbox, now: nowStartOfMinute)
        let expectedAllCount = TimelineLayout.unscheduledTasks(
            snapshot.tasks, filter: .all, now: nowStartOfMinute
        ).count

        // Repeated reads within the same minute (even with different seconds) must hit cache
        for frame in 0..<120 {
            let frameNow = frame % 2 == 0 ? nowStartOfMinute : nowMidMinute
            let count = cache.totalUnscheduledCount(
                tasks: snapshot.tasks,
                snapshotRevision: 10,
                now: frameNow
            )
            let todayTasks = cache.unscheduledTasks(
                tasks: snapshot.tasks,
                filter: .today,
                snapshotRevision: 10,
                now: frameNow
            )
            #expect(count == expectedAllCount)
            #expect(todayTasks == expectedToday)
        }
        #expect(cache.totalUnscheduledCountComputeCount == 1)
        #expect(cache.unscheduledTasksComputeCount == 1)

        // Switching filter invalidates unscheduledTasks but keeps totalUnscheduledCount cached
        let inboxTasks = cache.unscheduledTasks(
            tasks: snapshot.tasks,
            filter: .inbox,
            snapshotRevision: 10,
            now: nowStartOfMinute
        )
        let countAfterFilterSwitch = cache.totalUnscheduledCount(
            tasks: snapshot.tasks,
            snapshotRevision: 10,
            now: nowStartOfMinute
        )
        #expect(inboxTasks == expectedInbox)
        #expect(countAfterFilterSwitch == expectedAllCount)
        #expect(cache.unscheduledTasksComputeCount == 2)
        #expect(cache.totalUnscheduledCountComputeCount == 1)

        // Advancing minute invalidates both caches
        _ = cache.unscheduledTasks(
            tasks: snapshot.tasks,
            filter: .inbox,
            snapshotRevision: 10,
            now: nowNextMinute
        )
        _ = cache.totalUnscheduledCount(
            tasks: snapshot.tasks,
            snapshotRevision: 10,
            now: nowNextMinute
        )
        #expect(cache.unscheduledTasksComputeCount == 3)
        #expect(cache.totalUnscheduledCountComputeCount == 2)

        // Advancing snapshotRevision invalidates both caches
        _ = cache.unscheduledTasks(
            tasks: snapshot.tasks,
            filter: .inbox,
            snapshotRevision: 11,
            now: nowNextMinute
        )
        _ = cache.totalUnscheduledCount(
            tasks: snapshot.tasks,
            snapshotRevision: 11,
            now: nowNextMinute
        )
        #expect(cache.unscheduledTasksComputeCount == 4)
        #expect(cache.totalUnscheduledCountComputeCount == 3)

        // clear() evicts all cached entries
        cache.clear()
        _ = cache.totalUnscheduledCount(
            tasks: snapshot.tasks,
            snapshotRevision: 11,
            now: nowNextMinute
        )
        #expect(cache.totalUnscheduledCountComputeCount == 4)
    }

    @Test("Benchmark: 120 simulated frames with CalendarTimelineCacheBox outperform uncached recomputation")
    @MainActor
    func simulated120FrameBenchmark() {
        let snapshot = makeSnapshot(courseCount: 18, eventCount: 40, taskCount: 240)
        let dates = [baseDate, baseDate.addingDays(1), baseDate.addingDays(2)]
        let now = LocalDateTime(date: baseDate, time: LocalTime(hour: 10, minute: 30, second: 0))
        let frames = 120

        let clock = ContinuousClock()

        // Before: uncached per-frame recomputation (1x AgendaEngine.range + 3x layoutDay + 3x unscheduledTasks)
        var uncachedChecksum = 0
        let uncachedDuration = clock.measure {
            for _ in 0..<frames {
                let agendaMap = AgendaEngine.range(
                    snapshot: snapshot,
                    from: dates[0],
                    to: dates[2],
                    defaultBlockMinutes: 30
                )
                let layouts = dates.map { date in
                    TimelineLayout.layoutDay(date: date, items: agendaMap[date] ?? [])
                }
                let totalCount = TimelineLayout.unscheduledTasks(snapshot.tasks, filter: .all, now: now).count
                let isEmpty = TimelineLayout.unscheduledTasks(snapshot.tasks, filter: .today, now: now).isEmpty
                let todayTasks = TimelineLayout.unscheduledTasks(snapshot.tasks, filter: .today, now: now)
                uncachedChecksum &+= layouts.count + totalCount + (isEmpty ? 0 : todayTasks.count)
            }
        }

        // After: CalendarTimelineCacheBox (1 initial computation + O(1) hits across 120 frames)
        let cache = CalendarTimelineCacheBox()
        var cachedChecksum = 0
        let cachedDuration = clock.measure {
            for _ in 0..<frames {
                let layouts = cache.dayLayouts(
                    dates: dates,
                    defaultBlockMinutes: 30,
                    snapshotRevision: 1,
                    snapshot: snapshot
                )
                let totalCount = cache.totalUnscheduledCount(
                    tasks: snapshot.tasks,
                    snapshotRevision: 1,
                    now: now
                )
                let todayTasks = cache.unscheduledTasks(
                    tasks: snapshot.tasks,
                    filter: .today,
                    snapshotRevision: 1,
                    now: now
                )
                cachedChecksum &+= layouts.count + totalCount + (todayTasks.isEmpty ? 0 : todayTasks.count)
            }
        }

        #expect(cachedChecksum == uncachedChecksum)
        #expect(cache.dayLayoutsComputeCount == 1)
        #expect(cache.unscheduledTasksComputeCount == 1)
        #expect(cache.totalUnscheduledCountComputeCount == 1)
        #expect(cachedDuration < uncachedDuration)
    }
}
