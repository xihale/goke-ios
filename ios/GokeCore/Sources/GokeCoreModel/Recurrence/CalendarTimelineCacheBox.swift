import Foundation

/// `@MainActor` revision-keyed cache box for `CalendarTimelineView` derived schedule data.
///
/// Memoizes day layouts, filtered unscheduled tasks, and the total unscheduled count so
/// high-frequency scroll and drag pointer updates reuse cached values in O(1) time without
/// re-running `AgendaEngine.range`, `TimelineLayout.layoutDay`, or `TimelineLayout.unscheduledTasks`.
@MainActor
public final class CalendarTimelineCacheBox {
    private struct DayLayoutsKey: Equatable {
        let dates: [LocalDate]
        let defaultBlockMinutes: Int
        let snapshotRevision: UInt64
        let subscriptionRevision: UInt64
    }

    private struct UnscheduledTasksKey: Equatable {
        let snapshotRevision: UInt64
        let filter: UnscheduledTaskFilter
        let nowMinute: LocalDateTime
    }

    private struct TotalUnscheduledKey: Equatable {
        let snapshotRevision: UInt64
        let nowMinute: LocalDateTime
    }

    private var cachedLayoutsKey: DayLayoutsKey?
    private var cachedLayouts: [TimelineDayLayout]?

    private var cachedUnscheduledKey: UnscheduledTasksKey?
    private var cachedUnscheduledTasks: [GokeTask]?

    private var cachedTotalUnscheduledKey: TotalUnscheduledKey?
    private var cachedTotalUnscheduledCount: Int?

    public private(set) var dayLayoutsComputeCount: Int = 0
    public private(set) var unscheduledTasksComputeCount: Int = 0
    public private(set) var totalUnscheduledCountComputeCount: Int = 0

    public init() {}

    public func clear() {
        cachedLayoutsKey = nil
        cachedLayouts = nil
        cachedUnscheduledKey = nil
        cachedUnscheduledTasks = nil
        cachedTotalUnscheduledKey = nil
        cachedTotalUnscheduledCount = nil
    }

    public func dayLayouts(
        dates: [LocalDate],
        defaultBlockMinutes: Int,
        snapshotRevision: UInt64,
        snapshot: AppSnapshot,
        subscriptionRevision: UInt64 = 0,
        subscribedEvents: [SubscribedEvent] = []
    ) -> [TimelineDayLayout] {
        let key = DayLayoutsKey(
            dates: dates,
            defaultBlockMinutes: defaultBlockMinutes,
            snapshotRevision: snapshotRevision,
            subscriptionRevision: subscriptionRevision
        )
        if cachedLayoutsKey == key, let cachedLayouts {
            return cachedLayouts
        }

        let built: [TimelineDayLayout]
        if let first = dates.first, let last = dates.last {
            let agendaMap = AgendaEngine.range(
                snapshot: snapshot,
                from: first,
                to: last,
                defaultBlockMinutes: defaultBlockMinutes,
                subscribedEvents: subscribedEvents
            )
            built = dates.map { date in
                TimelineLayout.layoutDay(date: date, items: agendaMap[date] ?? [])
            }
            dayLayoutsComputeCount += 1
        } else {
            built = []
        }

        cachedLayoutsKey = key
        cachedLayouts = built
        return built
    }

    public func unscheduledTasks(
        tasks: [GokeTask],
        filter: UnscheduledTaskFilter,
        snapshotRevision: UInt64,
        now: LocalDateTime
    ) -> [GokeTask] {
        let nowMinute = Self.minuteQuantized(now)
        let key = UnscheduledTasksKey(
            snapshotRevision: snapshotRevision,
            filter: filter,
            nowMinute: nowMinute
        )
        if cachedUnscheduledKey == key, let cachedUnscheduledTasks {
            return cachedUnscheduledTasks
        }

        let built = TimelineLayout.unscheduledTasks(tasks, filter: filter, now: nowMinute)
        unscheduledTasksComputeCount += 1
        cachedUnscheduledKey = key
        cachedUnscheduledTasks = built

        if filter == .all {
            cachedTotalUnscheduledKey = TotalUnscheduledKey(
                snapshotRevision: snapshotRevision,
                nowMinute: nowMinute
            )
            cachedTotalUnscheduledCount = built.count
        }
        return built
    }

    public func totalUnscheduledCount(
        tasks: [GokeTask],
        snapshotRevision: UInt64,
        now: LocalDateTime
    ) -> Int {
        let nowMinute = Self.minuteQuantized(now)
        let key = TotalUnscheduledKey(
            snapshotRevision: snapshotRevision,
            nowMinute: nowMinute
        )
        if cachedTotalUnscheduledKey == key, let cachedTotalUnscheduledCount {
            return cachedTotalUnscheduledCount
        }

        let count = TimelineLayout.unscheduledTasks(tasks, filter: .all, now: nowMinute).count
        totalUnscheduledCountComputeCount += 1
        cachedTotalUnscheduledKey = key
        cachedTotalUnscheduledCount = count
        return count
    }

    private static func minuteQuantized(_ now: LocalDateTime) -> LocalDateTime {
        LocalDateTime(
            date: now.date,
            time: LocalTime(hour: now.time.hour, minute: now.time.minute, second: 0)
        )
    }
}
