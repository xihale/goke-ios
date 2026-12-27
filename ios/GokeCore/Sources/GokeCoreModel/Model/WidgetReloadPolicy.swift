import Foundation

/// Registered WidgetKit widget kinds in `GokeWidgetExtension`.
public enum GokeWidgetKind: String, CaseIterable, Sendable, Hashable {
    case today = "app.goke.widget.today"
    case nextClass = "app.goke.widget.nextClass"
    case weeklyTimetable = "app.goke.widget.weeklyTimetable"
    case todoChecklist = "app.goke.widget.todoChecklist"
    case examCountdown = "app.goke.widget.examCountdown"
    case milestoneCountdown = "app.goke.widget.milestoneCountdown"
    case hotWater = "app.goke.widget.hotWater"

    /// All schedule/task widgets backed by `widget-snapshot.json`.
    public static let allScheduleKinds: Set<GokeWidgetKind> = [
        .today,
        .nextClass,
        .weeklyTimetable,
        .todoChecklist,
        .examCountdown,
        .milestoneCountdown,
    ]

    /// Widgets affected by non-course-linked task mutations.
    public static let taskKinds: Set<GokeWidgetKind> = [
        .today,
        .todoChecklist,
        .examCountdown,
    ]

    /// Widgets affected by course-linked task mutations.
    public static let courseTaskKinds: Set<GokeWidgetKind> = [
        .today,
        .todoChecklist,
        .nextClass,
        .examCountdown,
    ]

    /// Deterministic background reload priority (lower rank = higher priority when trimming
    /// background reloads to fit the remaining 24-hour budget).
    public var reloadPriority: Int {
        switch self {
        case .today: 0
        case .nextClass: 1
        case .todoChecklist: 2
        case .weeklyTimetable: 3
        case .examCountdown: 4
        case .milestoneCountdown: 5
        case .hotWater: 6
        }
    }

    /// Returns `kinds` sorted in deterministic priority order (highest priority first).
    public static func prioritized(_ kinds: Set<GokeWidgetKind>) -> [GokeWidgetKind] {
        kinds.sorted { lhs, rhs in
            if lhs.reloadPriority != rhs.reloadPriority {
                return lhs.reloadPriority < rhs.reloadPriority
            }
            return lhs.rawValue < rhs.rawValue
        }
    }

    /// Returns the smallest set of schedule/task widget kinds affected by a single `Record`.
    public static func affectedKinds(for record: Record) -> Set<GokeWidgetKind> {
        switch record {
        case .semester, .course, .courseException:
            return allScheduleKinds
        case .event(let event):
            if event.kind == .EXAM {
                return [.today, .weeklyTimetable, .examCountdown, .milestoneCountdown]
            }
            if event.kind == .COUNTDOWN {
                return [.today, .weeklyTimetable, .milestoneCountdown]
            }
            return [.today, .weeklyTimetable]
        case .taskList:
            return [.today, .todoChecklist, .weeklyTimetable]
        case .task(let task):
            var kinds = task.courseId != nil ? courseTaskKinds : taskKinds
            if task.blockStart != nil {
                kinds.insert(.weeklyTimetable)
            }
            return kinds
        case .focusSession:
            return []
        }
    }

    /// Returns the smallest set of schedule/task widget kinds affected by a single `Change`.
    public static func affectedKinds(for change: Change) -> Set<GokeWidgetKind> {
        switch change {
        case .add(let after):
            return affectedKinds(for: after)
        case .modify(let before, let after):
            return affectedKinds(for: before).union(affectedKinds(for: after))
        case .remove(let before):
            return affectedKinds(for: before)
        }
    }

    /// Returns the union of schedule/task widget kinds affected by all changes in `changeSet`.
    public static func affectedKinds(for changeSet: ChangeSet) -> Set<GokeWidgetKind> {
        guard !changeSet.changes.isEmpty else {
            return []
        }
        var kinds: Set<GokeWidgetKind> = []
        for change in changeSet.changes {
            kinds.formUnion(affectedKinds(for: change))
            if kinds == allScheduleKinds {
                break
            }
        }
        return kinds
    }
}

/// Origin of a WidgetKit reload request, used for background budget enforcement.
public enum WidgetReloadSource: Sendable, Hashable {
    /// Foreground edit or interactive AppIntent — always reloads affected kinds.
    case userMutation
    /// Theme / darkMode / display setting change — reloads all affected kinds.
    case settingsChanged
    /// Background refresh or background flush — subject to the 36/24h budget guard.
    case background
}

/// Result of evaluating a reload request against the rolling 24-hour background reload budget.
public struct WidgetReloadBudgetDecision: Sendable, Equatable, Hashable {
    public let allowedKinds: [GokeWidgetKind]
    public let droppedKinds: [GokeWidgetKind]
    public let updatedTimestamps: [Int64]
    public let remainingBudget: Int

    public init(
        allowedKinds: [GokeWidgetKind],
        droppedKinds: [GokeWidgetKind],
        updatedTimestamps: [Int64],
        remainingBudget: Int
    ) {
        self.allowedKinds = allowedKinds
        self.droppedKinds = droppedKinds
        self.updatedTimestamps = updatedTimestamps
        self.remainingBudget = remainingBudget
    }
}

/// Pure rolling 24-hour per-kind background reload budget evaluator.
public enum WidgetReloadBudget {
    public static let defaultMaxPer24Hours = 36
    public static let windowSeconds: Int64 = 86_400

    /// Filters timestamps to those still within the trailing 24-hour window ending at `now`.
    public static func activeTimestamps(
        from timestamps: [Int64],
        now: Date
    ) -> [Int64] {
        let cutoff = Int64(now.timeIntervalSince1970) - windowSeconds
        return timestamps.filter { $0 >= cutoff }
    }

    /// Evaluates which widget kinds may be reloaded and records one budget slot per reloaded kind
    /// when `source == .background`. Foreground `.userMutation` and `.settingsChanged` requests
    /// are exempt from the budget guard and do not consume background slots.
    public static func evaluate(
        requestedKinds: Set<GokeWidgetKind>,
        source: WidgetReloadSource,
        existingTimestamps: [Int64],
        now: Date,
        maxPer24Hours: Int = defaultMaxPer24Hours
    ) -> WidgetReloadBudgetDecision {
        let ordered = GokeWidgetKind.prioritized(requestedKinds)
        let active = activeTimestamps(from: existingTimestamps, now: now)
        let cap = max(0, maxPer24Hours)

        guard source == .background else {
            return WidgetReloadBudgetDecision(
                allowedKinds: ordered,
                droppedKinds: [],
                updatedTimestamps: active,
                remainingBudget: max(0, cap - active.count)
            )
        }

        let remaining = max(0, cap - active.count)
        let allowedCount = min(ordered.count, remaining)
        let allowed = Array(ordered.prefix(allowedCount))
        let dropped = Array(ordered.dropFirst(allowedCount))

        var updated = active
        if allowedCount > 0 {
            let nowSec = Int64(now.timeIntervalSince1970)
            updated.append(contentsOf: repeatElement(nowSec, count: allowedCount))
        }

        return WidgetReloadBudgetDecision(
            allowedKinds: allowed,
            droppedKinds: dropped,
            updatedTimestamps: updated,
            remainingBudget: max(0, cap - updated.count)
        )
    }
}

/// Accumulates affected widget kinds across rapid debounced mutations so no widget refresh
/// is lost when multiple edits occur within the debounce window.
public struct WidgetReloadAccumulator: Sendable, Equatable {
    public private(set) var pendingKinds: Set<GokeWidgetKind> = []
    public private(set) var pendingSource: WidgetReloadSource = .userMutation

    public init() {}

    public var isEmpty: Bool {
        pendingKinds.isEmpty
    }

    public mutating func merge(
        kinds: Set<GokeWidgetKind>,
        source: WidgetReloadSource = .userMutation
    ) {
        pendingKinds.formUnion(kinds)
        if source == .settingsChanged {
            pendingSource = .settingsChanged
        }
    }

    public mutating func merge(
        changeSet: ChangeSet,
        source: WidgetReloadSource = .userMutation
    ) {
        merge(kinds: GokeWidgetKind.affectedKinds(for: changeSet), source: source)
    }

    public mutating func reset() {
        pendingKinds.removeAll()
        pendingSource = .userMutation
    }
}

/// Helper rules for explicit widget reloads triggered by settings changes.
public enum WidgetReloadPolicy {
    /// Returns `true` when `AppSettings` appearance fields rendered by `HotWaterWidget`
    /// (`themeSource`, `preset`, `seedColorARGB`, `darkMode`) changed between `old` and `new`.
    public static func shouldReloadHotWaterForSettingsChange(
        from old: AppSettings,
        to new: AppSettings
    ) -> Bool {
        old.themeSource != new.themeSource
            || old.preset != new.preset
            || old.seedColorARGB != new.seedColorARGB
            || old.darkMode != new.darkMode
    }
}
