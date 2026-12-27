import Foundation

/// Filter options for the unified Countdown Hub.
public enum CountdownFilter: String, CaseIterable, Identifiable, Hashable, Sendable {
    case all
    case custom
    case exams

    public var id: String { rawValue }
}

/// Normalized countdown entry derived from an `Event` (`.COUNTDOWN` or `.EXAM`).
public struct CountdownEntry: Sendable, Hashable, Identifiable {
    public var id: String { event.id }
    public let event: Event
    public let targetDate: LocalDate
    public let daysRemaining: Int
    public let isPast: Bool
    public let isPinned: Bool
    public let isExam: Bool
    public let category: String
    public let title: String
    public let colorIndex: Int
    public let note: String
    public let location: String

    public init(
        event: Event,
        targetDate: LocalDate,
        daysRemaining: Int,
        isPast: Bool,
        isPinned: Bool,
        isExam: Bool,
        category: String,
        title: String,
        colorIndex: Int,
        note: String,
        location: String
    ) {
        self.event = event
        self.targetDate = targetDate
        self.daysRemaining = daysRemaining
        self.isPast = isPast
        self.isPinned = isPinned
        self.isExam = isExam
        self.category = category
        self.title = title
        self.colorIndex = colorIndex
        self.note = note
        self.location = location
    }
}

/// Partitioned countdown list for the Countdown Hub UI.
public struct CountdownScheduleState: Sendable, Hashable {
    /// Pinned upcoming / today items sorted by target date.
    public let pinned: [CountdownEntry]
    /// Non-pinned upcoming / today items sorted by target date.
    public let upcoming: [CountdownEntry]
    /// Past items sorted most-recently-completed first.
    public let completed: [CountdownEntry]

    public init(
        pinned: [CountdownEntry],
        upcoming: [CountdownEntry],
        completed: [CountdownEntry]
    ) {
        self.pinned = pinned
        self.upcoming = upcoming
        self.completed = completed
    }

    /// All active (today or future) entries: pinned first, then upcoming.
    public var allActive: [CountdownEntry] {
        pinned + upcoming
    }

    /// All entries: pinned, upcoming, then completed.
    public var all: [CountdownEntry] {
        pinned + upcoming + completed
    }
}

/// Widget resolution result for a single Milestone Countdown widget instance.
public struct CountdownWidgetResolution: Sendable, Hashable {
    public let entry: CountdownEntry?
    /// `true` when the widget had an explicit pinned `eventId` that was deleted or no longer exists.
    public let pinnedMissing: Bool

    public init(entry: CountdownEntry?, pinnedMissing: Bool) {
        self.entry = entry
        self.pinnedMissing = pinnedMissing
    }
}

/// Pure, shared countdown collector for both the Countdown Hub and Milestone Countdown widgets.
/// Gathers active `EventKind.COUNTDOWN` and `EventKind.EXAM` events without modifying `ExamSchedule`.
public enum CountdownSchedule {
    private static let recurrenceHorizonYears = 4

    /// Builds partitioned countdown entries from `snapshot` relative to `today`.
    public static func build(
        snapshot: AppSnapshot,
        today: LocalDate,
        filter: CountdownFilter = .all
    ) -> CountdownScheduleState {
        let entries = snapshot.events.compactMap { ev -> CountdownEntry? in
            guard ev.deletedAt == nil else { return nil }
            guard ev.kind == .COUNTDOWN || ev.kind == .EXAM else { return nil }
            switch filter {
            case .all:
                break
            case .custom:
                guard ev.kind == .COUNTDOWN else { return nil }
            case .exams:
                guard ev.kind == .EXAM else { return nil }
            }
            let targetDate = resolveTargetDate(for: ev, today: today)
            let days = today.daysUntil(targetDate)
            return CountdownEntry(
                event: ev,
                targetDate: targetDate,
                daysRemaining: days,
                isPast: days < 0,
                isPinned: ev.important,
                isExam: ev.kind == .EXAM,
                category: ev.category.trimmingCharacters(in: .whitespacesAndNewlines),
                title: ev.title.trimmingCharacters(in: .whitespacesAndNewlines),
                colorIndex: ev.colorIndex,
                note: ev.note.trimmingCharacters(in: .whitespacesAndNewlines),
                location: ev.location.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        let comparator: (CountdownEntry, CountdownEntry) -> Bool = { lhs, rhs in
            if lhs.targetDate != rhs.targetDate { return lhs.targetDate < rhs.targetDate }
            if lhs.title != rhs.title { return lhs.title < rhs.title }
            return lhs.id < rhs.id
        }

        let pinned = entries.filter { !$0.isPast && $0.isPinned }.sorted(by: comparator)
        let upcoming = entries.filter { !$0.isPast && !$0.isPinned }.sorted(by: comparator)
        let completed = entries.filter(\.isPast).sorted { lhs, rhs in
            if lhs.targetDate != rhs.targetDate { return lhs.targetDate > rhs.targetDate }
            if lhs.title != rhs.title { return lhs.title < rhs.title }
            return lhs.id < rhs.id
        }

        return CountdownScheduleState(pinned: pinned, upcoming: upcoming, completed: completed)
    }

    /// Resolves which milestone a widget instance should display:
    /// - If `pinnedEventId` is provided and matches an existing countdown/exam event, displays it.
    /// - If `pinnedEventId` is provided but no longer exists (deleted), sets `pinnedMissing = true`
    ///   and falls back to the next soonest active milestone (pinned first, then soonest upcoming).
    /// - If `pinnedEventId` is `nil` (auto-follow mode), picks the soonest active milestone
    ///   (prioritizing user-pinned milestones, then soonest upcoming).
    public static func resolveForWidget(
        snapshot: AppSnapshot,
        today: LocalDate,
        pinnedEventId: String?
    ) -> CountdownWidgetResolution {
        let state = build(snapshot: snapshot, today: today, filter: .all)
        let trimmedId = pinnedEventId?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = trimmedId, !id.isEmpty {
            if let match = state.all.first(where: { $0.id == id }) {
                return CountdownWidgetResolution(entry: match, pinnedMissing: false)
            }
            return CountdownWidgetResolution(
                entry: state.allActive.first ?? state.completed.first,
                pinnedMissing: true
            )
        }
        return CountdownWidgetResolution(
            entry: state.allActive.first,
            pinnedMissing: false
        )
    }

    private static func resolveTargetDate(for event: Event, today: LocalDate) -> LocalDate {
        guard event.recurrence != nil else {
            return event.start.date
        }
        let horizonEnd = today.addingYears(recurrenceHorizonYears)
        let upcomingOccurrences = EventExpander.occurrences(
            event: event,
            from: today,
            to: horizonEnd
        )
        if let next = upcomingOccurrences.first(where: { $0.start.date >= today }) {
            return next.start.date
        }
        let pastOccurrences = EventExpander.occurrences(
            event: event,
            from: min(event.start.date, today.addingYears(-1)),
            to: today
        )
        return pastOccurrences.last?.start.date ?? event.start.date
    }
}
