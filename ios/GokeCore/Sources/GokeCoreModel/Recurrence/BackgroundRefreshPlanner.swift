import Foundation

// MARK: - Smart Background Refresh Planner

/// Policy parameters for `BackgroundRefreshPlanner`.
public struct BackgroundRefreshPolicy: Sendable, Equatable, Hashable {
    public var leadWindowMinutes: Int
    public var preClassWakeBufferMinutes: Int
    public var minIntervalSeconds: TimeInterval
    public var idleIntervalSeconds: TimeInterval
    public var lowPowerMultiplier: Double
    public var maxBackoffSeconds: TimeInterval

    public static let `default` = BackgroundRefreshPolicy()

    public init(
        leadWindowMinutes: Int = 45,
        preClassWakeBufferMinutes: Int = 10,
        minIntervalSeconds: TimeInterval = 15 * 60,
        idleIntervalSeconds: TimeInterval = 4 * 3600,
        lowPowerMultiplier: Double = 2.0,
        maxBackoffSeconds: TimeInterval = 6 * 3600
    ) {
        self.leadWindowMinutes = leadWindowMinutes
        self.preClassWakeBufferMinutes = preClassWakeBufferMinutes
        self.minIntervalSeconds = minIntervalSeconds
        self.idleIntervalSeconds = idleIntervalSeconds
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
        case periodicFallback
        case failureBackoff
    }

    public init(earliestBeginDate: Date, reason: Reason) {
        self.earliestBeginDate = earliestBeginDate
        self.reason = reason
    }
}

/// Pure, deterministic planner computing the optimal `BGAppRefreshTaskRequest.earliestBeginDate`
/// aligned to class/exam/work-study/midnight boundaries with Low Power throttling & exponential backoff.
public enum BackgroundRefreshPlanner {
    private struct Candidate {
        let date: Date
        let reason: BackgroundRefreshPlan.Reason
        let priority: Int
    }

    public static func nextRefreshDate(
        snapshot: AppSnapshot,
        now: Date,
        timeZone: TimeZone = .current,
        policy: BackgroundRefreshPolicy = .default,
        isLowPowerOrThrottled: Bool = false,
        consecutiveFailures: Int = 0
    ) -> BackgroundRefreshPlan {
        let effectiveMinInterval: TimeInterval =
            isLowPowerOrThrottled
            ? max(30 * 60, policy.minIntervalSeconds * policy.lowPowerMultiplier)
            : policy.minIntervalSeconds
        let capInterval: TimeInterval =
            isLowPowerOrThrottled
            ? policy.idleIntervalSeconds * policy.lowPowerMultiplier
            : policy.idleIntervalSeconds

        let minDate = now.addingTimeInterval(effectiveMinInterval)
        let capDate = now.addingTimeInterval(capInterval)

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
            candidates.append(Candidate(date: d, reason: reason, priority: priority))
        }

        // 1. Course & exam boundaries for today & tomorrow.
        if let sem = live.currentSemester {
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

        // 2. Timed events (including work-study shifts) and timed task blocks for today & tomorrow.
        for day in [today, tomorrow] {
            let items = AgendaEngine.forDay(
                snapshot: live,
                date: day,
                includeDoneTasks: false
            )
            for item in items {
                switch item {
                case .event(_, let start, let end, let allDay):
                    if !allDay {
                        addCandidate(start.addingMinutes(-15), reason: .examOrShiftBoundary, priority: 2)
                        addCandidate(end, reason: .examOrShiftBoundary, priority: 3)
                    }
                case .block(_, let start, let end):
                    addCandidate(start.addingMinutes(-15), reason: .examOrShiftBoundary, priority: 2)
                    addCandidate(end, reason: .examOrShiftBoundary, priority: 3)
                case .course, .task:
                    break
                }
            }
        }

        // 3. Midnight rollover (tomorrow 00:02).
        let midnightRollover = tomorrow.atTime(LocalTime(hour: 0, minute: 2))
        addCandidate(midnightRollover, reason: .midnightRollover, priority: 5)

        // 4. Periodic fallback.
        candidates.append(Candidate(date: capDate, reason: .periodicFallback, priority: 6))

        // Select earliest candidate in [minDate, capDate].
        let eligible = candidates.filter { $0.date >= minDate && $0.date <= capDate }
        let selected: Candidate
        if let best = eligible.min(by: { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            return lhs.priority < rhs.priority
        }) {
            selected = best
        } else {
            selected = Candidate(date: capDate, reason: .periodicFallback, priority: 6)
        }

        // Apply exponential backoff clamp if failures occurred.
        if let backoffDate, backoffDate > selected.date {
            return BackgroundRefreshPlan(earliestBeginDate: backoffDate, reason: .failureBackoff)
        }

        return BackgroundRefreshPlan(earliestBeginDate: selected.date, reason: selected.reason)
    }
}
