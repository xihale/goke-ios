import Foundation

/// Filter options for the collapsible unscheduled todo drawer in Day / 3-Day timeline modes.
public enum UnscheduledTaskFilter: String, CaseIterable, Sendable, Hashable, Identifiable {
    case today
    case inbox
    case all

    public var id: String { rawValue }
}

/// A timed agenda item positioned on a 24-hour day column with side-by-side overlap sub-column metadata.
public struct TimelinePositionedItem: Sendable, Hashable, Identifiable {
    public let item: AgendaItem
    public let startMinute: Int
    public let endMinute: Int
    public let columnIndex: Int
    public let columnCount: Int

    public var id: String { item.id }

    public var durationMinutes: Int {
        max(TimelineLayout.minVisualMinutes, endMinute - startMinute)
    }

    public init(
        item: AgendaItem,
        startMinute: Int,
        endMinute: Int,
        columnIndex: Int,
        columnCount: Int
    ) {
        self.item = item
        self.startMinute = startMinute
        self.endMinute = endMinute
        self.columnIndex = columnIndex
        self.columnCount = columnCount
    }
}

/// Partitioned and laid-out timeline representation for a single calendar day.
public struct TimelineDayLayout: Sendable, Hashable, Identifiable {
    public let date: LocalDate
    public let allDayItems: [AgendaItem]
    public let timedItems: [TimelinePositionedItem]

    public var id: LocalDate { date }

    public init(
        date: LocalDate,
        allDayItems: [AgendaItem],
        timedItems: [TimelinePositionedItem]
    ) {
        self.date = date
        self.allDayItems = allDayItems
        self.timedItems = timedItems
    }
}

/// Pure layout, overlap-column assignment, 15-minute snapping, and unscheduled-task filtering
/// for Day and 3-Day vertical timeline views (1:1 parity with Android `TimelineLayout`).
public enum TimelineLayout {
    public static let minutesPerDay = 24 * 60
    public static let snapStepMinutes = 15
    public static let minVisualMinutes = 15
    public static let minBlockMinutes = 15
    public static let maxBlockMinutes = 12 * 60
    public static let defaultScrollMinute = 8 * 60

    /// Filters open top-level tasks without a scheduled `blockStart` for the unscheduled drawer.
    /// Sorted by overdue first, due ascending (nils last), priority descending, then sortOrder ascending.
    public static func unscheduledTasks(
        _ tasks: [GokeTask],
        filter: UnscheduledTaskFilter,
        now: LocalDateTime
    ) -> [GokeTask] {
        let today = now.date
        let openUnscheduled = TaskLogic.topLevel(tasks).filter { !$0.done && $0.blockStart == nil }
        let filtered: [GokeTask]
        switch filter {
        case .today:
            filtered = openUnscheduled.filter { t in
                TaskLogic.isOverdue(t, now: now)
                    || TaskLogic.dueDate(t) == today
                    || t.startDate == today
            }
        case .inbox:
            filtered = openUnscheduled.filter { t in
                t.due == nil && t.startDate == nil
            }
        case .all:
            filtered = openUnscheduled
        }
        return filtered.sorted { lhs, rhs in
            let lo = TaskLogic.isOverdue(lhs, now: now)
            let ro = TaskLogic.isOverdue(rhs, now: now)
            if lo != ro { return lo }
            if (lhs.due == nil) != (rhs.due == nil) { return lhs.due != nil }
            if let ld = lhs.due, let rd = rhs.due, ld != rd { return ld < rd }
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return lhs.sortOrder < rhs.sortOrder
        }
    }

    /// Partitions a day's `AgendaItem` list into all-day items and overlap-resolved timed blocks.
    public static func layoutDay(
        date: LocalDate,
        items: [AgendaItem]
    ) -> TimelineDayLayout {
        var allDay: [AgendaItem] = []
        var rawTimed: [RawTimedItem] = []

        for item in items {
            switch item {
            case .course(let occ):
                let range = clampToDayMinutes(date: date, start: occ.start, end: occ.end)
                rawTimed.append(RawTimedItem(item: item, startMinute: range.start, endMinute: range.end))
            case .event(_, let start, let end, let isAllDay):
                if isAllDay {
                    allDay.append(item)
                } else {
                    let range = clampToDayMinutes(date: date, start: start, end: end)
                    rawTimed.append(RawTimedItem(item: item, startMinute: range.start, endMinute: range.end))
                }
            case .subscribedEvent(_, let start, let end, let isAllDay, _, _):
                if isAllDay {
                    allDay.append(item)
                } else {
                    let range = clampToDayMinutes(date: date, start: start, end: end)
                    rawTimed.append(RawTimedItem(item: item, startMinute: range.start, endMinute: range.end))
                }
            case .block(_, let start, let end):
                let range = clampToDayMinutes(date: date, start: start, end: end)
                rawTimed.append(RawTimedItem(item: item, startMinute: range.start, endMinute: range.end))
            case .task:
                allDay.append(item)
            }
        }

        let positioned = assignOverlapColumns(rawTimed)
        return TimelineDayLayout(date: date, allDayItems: allDay, timedItems: positioned)
    }

    /// Snaps a minute-of-day value to the nearest `step`-minute increment within `[minMinute, maxMinute]`.
    public static func snapMinutes(
        _ rawMinutes: Int,
        step: Int = snapStepMinutes,
        minMinute: Int = 0,
        maxMinute: Int = minutesPerDay - snapStepMinutes
    ) -> Int {
        let safeStep = max(1, step)
        let snapped = Int((Double(rawMinutes) / Double(safeStep)).rounded()) * safeStep
        let upper = max(minMinute, maxMinute)
        return min(max(snapped, minMinute), upper)
    }

    /// Snaps a block start minute so a block of `durationMinutes` fits cleanly inside `[0, 1440]`.
    public static func snapStartForDuration(
        _ rawMinutes: Int,
        durationMinutes: Int,
        step: Int = snapStepMinutes
    ) -> Int {
        let clampedDuration = min(max(durationMinutes, minBlockMinutes), minutesPerDay)
        let maxStart = max(0, minutesPerDay - clampedDuration)
        return snapMinutes(rawMinutes, step: step, minMinute: 0, maxMinute: maxStart)
    }

    /// Snaps a resized block duration in `step`-minute increments within `[minDuration, maxDuration]`.
    public static func snapDuration(
        _ rawMinutes: Int,
        step: Int = snapStepMinutes,
        minDuration: Int = minBlockMinutes,
        maxDuration: Int = maxBlockMinutes
    ) -> Int {
        let safeStep = max(1, step)
        let snapped = Int((Double(rawMinutes) / Double(safeStep)).rounded()) * safeStep
        let upper = max(minDuration, maxDuration)
        return min(max(snapped, minDuration), upper)
    }

    /// Resolves the initial block duration when scheduling `task` via drag or tap-to-place.
    public static func defaultBlockDuration(
        task: GokeTask,
        defaultBlockMinutes: Int = 30
    ) -> Int {
        let raw = task.blockMinutes ?? task.estimateMinutes ?? defaultBlockMinutes
        return snapDuration(
            raw,
            step: snapStepMinutes,
            minDuration: minBlockMinutes,
            maxDuration: maxBlockMinutes
        )
    }

    /// Converts a target `date` and minute-of-day into a `LocalDateTime`.
    public static func dateTimeAtMinute(date: LocalDate, minuteOfDay: Int) -> LocalDateTime {
        let clamped = min(max(minuteOfDay, 0), minutesPerDay - 1)
        return LocalDateTime(
            date: date,
            time: LocalTime(hour: clamped / 60, minute: clamped % 60)
        )
    }

    /// Computes the initial scroll minute-of-day when opening Day or 3-Day mode:
    /// - If `today` is visible, scrolls to one hour before the current time (clamped >= 0).
    /// - Otherwise scrolls to 30 minutes before the earliest timed course/event/block across `layouts`,
    ///   falling back to 08:00 (`defaultScrollMinute`).
    public static func initialScrollMinute(
        layouts: [TimelineDayLayout],
        today: LocalDate,
        now: LocalDateTime
    ) -> Int {
        if layouts.contains(where: { $0.date == today }) {
            return max(0, now.hour - 1) * 60
        }
        let earliestCourse =
            layouts
            .flatMap(\.timedItems)
            .filter {
                if case .course = $0.item { return true }
                return false
            }
            .map(\.startMinute)
            .min()
        let earliestAny = earliestCourse ?? layouts.flatMap(\.timedItems).map(\.startMinute).min()
        if let earliestAny {
            return min(max(earliestAny - 30, 0), 20 * 60)
        }
        return defaultScrollMinute
    }

    private struct RawTimedItem {
        let item: AgendaItem
        let startMinute: Int
        let endMinute: Int
    }

    private static func clampToDayMinutes(
        date: LocalDate,
        start: LocalDateTime,
        end: LocalDateTime
    ) -> (start: Int, end: Int) {
        let dayStart = date.atStartOfDay()
        let rawStart = Int(dayStart.secondsUntil(start) / 60)
        let rawEnd = Int(dayStart.secondsUntil(end) / 60)
        let clampedStart = min(max(rawStart, 0), minutesPerDay - minVisualMinutes)
        let clampedEnd = min(max(rawEnd, 0), minutesPerDay)
        let effectiveEnd = min(minutesPerDay, max(clampedStart + minVisualMinutes, clampedEnd))
        let effectiveStart = max(0, min(clampedStart, effectiveEnd - minVisualMinutes))
        return (effectiveStart, effectiveEnd)
    }

    private static func assignOverlapColumns(_ rawItems: [RawTimedItem]) -> [TimelinePositionedItem] {
        guard !rawItems.isEmpty else { return [] }
        let sorted = rawItems.sorted { lhs, rhs in
            if lhs.startMinute != rhs.startMinute { return lhs.startMinute < rhs.startMinute }
            return lhs.endMinute > rhs.endMinute
        }

        var result: [TimelinePositionedItem] = []
        result.reserveCapacity(sorted.count)
        var cluster: [RawTimedItem] = []
        var clusterMaxEnd = -1

        func flushCluster() {
            guard !cluster.isEmpty else { return }
            var columnEnds: [Int] = []
            var assigned: [(RawTimedItem, Int)] = []
            assigned.reserveCapacity(cluster.count)

            for entry in cluster {
                var placedCol = -1
                for c in columnEnds.indices where columnEnds[c] <= entry.startMinute {
                    placedCol = c
                    columnEnds[c] = entry.endMinute
                    break
                }
                if placedCol < 0 {
                    placedCol = columnEnds.count
                    columnEnds.append(entry.endMinute)
                }
                assigned.append((entry, placedCol))
            }

            let totalCols = max(1, columnEnds.count)
            for (entry, col) in assigned {
                result.append(
                    TimelinePositionedItem(
                        item: entry.item,
                        startMinute: entry.startMinute,
                        endMinute: entry.endMinute,
                        columnIndex: col,
                        columnCount: totalCols
                    )
                )
            }
            cluster.removeAll(keepingCapacity: true)
        }

        for entry in sorted {
            if cluster.isEmpty {
                cluster.append(entry)
                clusterMaxEnd = entry.endMinute
            } else if entry.startMinute < clusterMaxEnd {
                cluster.append(entry)
                clusterMaxEnd = max(clusterMaxEnd, entry.endMinute)
            } else {
                flushCluster()
                cluster.append(entry)
                clusterMaxEnd = entry.endMinute
            }
        }
        flushCluster()
        return result
    }
}
