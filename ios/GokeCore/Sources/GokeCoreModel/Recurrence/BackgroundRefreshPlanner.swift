import Foundation

// MARK: - Smart Background Refresh Planner

/// Active background capabilities that justify waking the app via `BGAppRefreshTask`.
public struct BackgroundRefreshCapabilities: Sendable, Equatable, Hashable {
    /// Whether Live Activities are enabled, authorized, and currently running.
    public var hasActiveLiveActivity: Bool
    /// Whether any local reminder setting (course, exam, task, event, or daily digest) is enabled.
    public var remindersEnabled: Bool
    /// Whether active schedule widgets require a midnight day-rollover refresh.
    public var needsWidgetMidnightRollover: Bool
    /// Whether automatic post-exam grade checks are enabled and eligible pending exams exist.
    public var needsGradeCheck: Bool

    public static let none = BackgroundRefreshCapabilities()

    public var hasAnyActive: Bool {
        hasActiveLiveActivity || remindersEnabled || needsWidgetMidnightRollover || needsGradeCheck
    }

    public init(
        hasActiveLiveActivity: Bool = false,
        remindersEnabled: Bool = false,
        needsWidgetMidnightRollover: Bool = false,
        needsGradeCheck: Bool = false
    ) {
        self.hasActiveLiveActivity = hasActiveLiveActivity
        self.remindersEnabled = remindersEnabled
        self.needsWidgetMidnightRollover = needsWidgetMidnightRollover
        self.needsGradeCheck = needsGradeCheck
    }
}

/// Active maintenance capabilities that justify waking the app via `BGProcessingTask`.
public struct BackgroundMaintenanceCapabilities: Sendable, Equatable, Hashable {
    /// Whether automatic daily JSON backup is enabled.
    public var autoBackupEnabled: Bool
    /// Whether EventKit course calendar reconciliation is enabled and authorized.
    public var eventKitCourseSyncEnabled: Bool

    public static let none = BackgroundMaintenanceCapabilities()

    public var hasAnyActive: Bool {
        autoBackupEnabled || eventKitCourseSyncEnabled
    }

    public init(
        autoBackupEnabled: Bool = false,
        eventKitCourseSyncEnabled: Bool = false
    ) {
        self.autoBackupEnabled = autoBackupEnabled
        self.eventKitCourseSyncEnabled = eventKitCourseSyncEnabled
    }
}

/// Policy parameters for `BackgroundRefreshPlanner`.
public struct BackgroundRefreshPolicy: Sendable, Equatable, Hashable {
    public var leadWindowMinutes: Int
    public var preClassWakeBufferMinutes: Int
    public var minIntervalSeconds: TimeInterval
    public var idleIntervalSeconds: TimeInterval
    public var gradeCheckIntervalSeconds: TimeInterval
    public var lowPowerMultiplier: Double
    public var maxBackoffSeconds: TimeInterval

    public static let `default` = BackgroundRefreshPolicy()

    public init(
        leadWindowMinutes: Int = 45,
        preClassWakeBufferMinutes: Int = 10,
        minIntervalSeconds: TimeInterval = 15 * 60,
        idleIntervalSeconds: TimeInterval = 4 * 3600,
        gradeCheckIntervalSeconds: TimeInterval = 12 * 3600,
        lowPowerMultiplier: Double = 2.0,
        maxBackoffSeconds: TimeInterval = 6 * 3600
    ) {
        self.leadWindowMinutes = leadWindowMinutes
        self.preClassWakeBufferMinutes = preClassWakeBufferMinutes
        self.minIntervalSeconds = minIntervalSeconds
        self.idleIntervalSeconds = idleIntervalSeconds
        self.gradeCheckIntervalSeconds = gradeCheckIntervalSeconds
        self.lowPowerMultiplier = lowPowerMultiplier
        self.maxBackoffSeconds = maxBackoffSeconds
    }
}

/// Output of `BackgroundRefreshPlanner.nextRefreshDate(...)`.
public struct BackgroundRefreshPlan: Sendable, Equatable, Hashable {
    public let earliestBeginDate: Date
    public let reason: Reason

    public enum Reason: String, Sendable, Equatable, Hashable, Codable {
        case classStartTransition
        case classEndTransition
        case preClassLeadWindow
        case examOrShiftBoundary
        case midnightRollover
        case gradeCheck
        case periodicFallback
        case failureBackoff
    }

    public init(earliestBeginDate: Date, reason: Reason) {
        self.earliestBeginDate = earliestBeginDate
        self.reason = reason
    }
}

/// Pure, deterministic planner computing the optimal `BGAppRefreshTaskRequest.earliestBeginDate`
/// gated on active capabilities, with Low Power throttling & exponential backoff.
public enum BackgroundRefreshPlanner {
    private struct Candidate {
        let date: Date
        let reason: BackgroundRefreshPlan.Reason
        let priority: Int
    }

    public static func nextRefreshDate(
        snapshot: AppSnapshot,
        now: Date,
        capabilities: BackgroundRefreshCapabilities = .none,
        timeZone: TimeZone = .current,
        policy: BackgroundRefreshPolicy = .default,
        isLowPowerOrThrottled: Bool = false,
        consecutiveFailures: Int = 0
    ) -> BackgroundRefreshPlan? {
        guard capabilities.hasAnyActive else {
            return nil
        }

        let effectiveMinInterval: TimeInterval =
            isLowPowerOrThrottled
            ? max(30 * 60, policy.minIntervalSeconds * policy.lowPowerMultiplier)
            : policy.minIntervalSeconds
        let effectiveGradeCheckInterval: TimeInterval =
            isLowPowerOrThrottled
            ? policy.gradeCheckIntervalSeconds * policy.lowPowerMultiplier
            : policy.gradeCheckIntervalSeconds

        let minDate = now.addingTimeInterval(effectiveMinInterval)

        let backoffDate: Date?
        if consecutiveFailures > 0 {
            let rawBackoff = policy.minIntervalSeconds * pow(2.0, Double(consecutiveFailures - 1))
            let clampedBackoff = min(policy.maxBackoffSeconds, max(effectiveMinInterval, rawBackoff))
            backoffDate = now.addingTimeInterval(clampedBackoff)
        } else {
            backoffDate = nil
        }

        let live = snapshot.live()
        let nowLocal = LocalDateTime.fromDate(now, in: timeZone)
        let today = nowLocal.date
        let tomorrow = today.addingDays(1)
        let horizonEndLocal = tomorrow.atTime(LocalTime(hour: 0, minute: 5))
        let horizonEndDate = horizonEndLocal.toDate(in: timeZone)

        var candidates: [Candidate] = []

        func addCandidate(_ localDateTime: LocalDateTime, reason: BackgroundRefreshPlan.Reason, priority: Int) {
            let d = localDateTime.toDate(in: timeZone)
            guard d > now && d <= horizonEndDate else { return }
            candidates.append(Candidate(date: max(d, minDate), reason: reason, priority: priority))
        }

        // 1. Course & exam boundaries for today & tomorrow (only when a Live Activity is running).
        if capabilities.hasActiveLiveActivity, let sem = live.currentSemester {
            let occurrences = CourseExpander.occurrences(
                semester: sem,
                courses: live.courses,
                exceptions: live.exceptions,
                from: today,
                to: tomorrow
            )
            for occ in occurrences {
                if occ.start <= nowLocal && nowLocal < occ.end {
                    addCandidate(occ.end, reason: .classEndTransition, priority: 1)
                } else if occ.start > nowLocal {
                    if occ.course.isExam {
                        addCandidate(occ.start.addingMinutes(-15), reason: .examOrShiftBoundary, priority: 2)
                        addCandidate(occ.end, reason: .examOrShiftBoundary, priority: 3)
                    }
                    let leadMinutes = occ.course.isExam ? max(policy.leadWindowMinutes, 60) : policy.leadWindowMinutes
                    let leadDateTime = occ.start.addingMinutes(-leadMinutes)
                    addCandidate(leadDateTime, reason: .preClassLeadWindow, priority: 4)
                    addCandidate(occ.start, reason: .classStartTransition, priority: 1)
                }
            }
        }

        // 2. Midnight rollover (tomorrow 00:02), only when reminders or schedule widgets need day rollover.
        if capabilities.remindersEnabled || capabilities.needsWidgetMidnightRollover {
            let midnightRollover = tomorrow.atTime(LocalTime(hour: 0, minute: 2))
            addCandidate(midnightRollover, reason: .midnightRollover, priority: 5)
        }

        // 3. Coarse post-exam automatic grade check (12h normal, 24h in Low Power Mode).
        if capabilities.needsGradeCheck {
            let gradeCheckDate = max(now.addingTimeInterval(effectiveGradeCheckInterval), minDate)
            candidates.append(Candidate(date: gradeCheckDate, reason: .gradeCheck, priority: 6))
        }

        // Select earliest candidate (tie-breaking by priority).
        guard
            let selected = candidates.min(by: { lhs, rhs in
                if lhs.date != rhs.date { return lhs.date < rhs.date }
                return lhs.priority < rhs.priority
            })
        else {
            return nil
        }

        // Apply exponential backoff clamp if failures occurred.
        if let backoffDate, backoffDate > selected.date {
            return BackgroundRefreshPlan(earliestBeginDate: backoffDate, reason: .failureBackoff)
        }

        return BackgroundRefreshPlan(earliestBeginDate: selected.date, reason: selected.reason)
    }

    /// Default minimum interval between daily maintenance runs (20 hours).
    public static let defaultMaintenanceMinIntervalSeconds: TimeInterval = 20 * 3600

    /// Computes the next local 03:00 maintenance date gated on active maintenance capabilities,
    /// enforcing `minIntervalSeconds` since `lastMaintenanceAt` unless `force` is true.
    public static func nextMaintenanceDate(
        now: Date,
        lastMaintenanceAt: Date? = nil,
        capabilities: BackgroundMaintenanceCapabilities = .none,
        timeZone: TimeZone = .current,
        minIntervalSeconds: TimeInterval = defaultMaintenanceMinIntervalSeconds,
        force: Bool = false
    ) -> Date? {
        guard capabilities.hasAnyActive else {
            return nil
        }

        if !force, let lastMaintenanceAt {
            let elapsedSeconds = max(0, now.timeIntervalSince(lastMaintenanceAt))
            if elapsedSeconds < minIntervalSeconds {
                return nil
            }
        }

        let localNow = LocalDateTime.fromDate(now, in: timeZone)
        let todayThreeAM = localNow.date
            .atTime(LocalTime(hour: 3, minute: 0))
            .toDate(in: timeZone)
        if todayThreeAM > now {
            return todayThreeAM
        }
        return localNow.date
            .addingDays(1)
            .atTime(LocalTime(hour: 3, minute: 0))
            .toDate(in: timeZone)
    }
}
