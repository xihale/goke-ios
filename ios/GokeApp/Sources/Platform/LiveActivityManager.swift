import Foundation
import GokeCore
import GokeShared
#if canImport(ActivityKit)
    import ActivityKit
#endif

public enum LiveActivityError: Error, Sendable, Equatable, LocalizedError {
    case unsupportedPlatform
    case activitiesDisabled
    case noUpcomingCourse

    public var errorDescription: String? {
        switch self {
        case .unsupportedPlatform:
            "当前设备不支持实时活动。"
        case .activitiesDisabled:
            "系统设置中未开启 Goke 的实时活动权限。"
        case .noUpcomingCourse:
            "近期没有即将开始或进行中的课程。"
        }
    }
}

/// Manages Goke's day-session class Live Activity (`GokeClassActivityAttributes`),
/// delegating core ActivityKit reconciliation to `LiveActivityReconciler` + `LiveClassStateMachine`.
public actor LiveActivityManager {
    public static let shared = LiveActivityManager()

    /// Starts a Live Activity when a class is within this lead window before start (default: 45 minutes).
    public let leadWindowMinutes: Int
    public let policy: LiveClassPolicy
    private let appGroup: AppGroupContainer
    private let reconciler: LiveActivityReconciler
    private var isMutating: Bool = false
    private var mutationWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        leadWindowMinutes: Int = 45,
        policy: LiveClassPolicy? = nil,
        appGroup: AppGroupContainer = .shared,
        reconciler: LiveActivityReconciler = .shared
    ) {
        self.leadWindowMinutes = leadWindowMinutes
        self.policy = policy ?? LiveClassPolicy(leadWindowMinutes: leadWindowMinutes)
        self.appGroup = appGroup
        self.reconciler = reconciler
    }

    /// Returns whether Live Activities are enabled for this app in iOS Settings.
    public func areActivitiesEnabled() async -> Bool {
        await reconciler.areActivitiesEnabled()
    }

    /// Returns the `courseId` currently displayed in an active Live Activity, if any.
    public func activeCourseId() async -> String? {
        await reconciler.activeCourseId()
    }

    /// Returns the `sessionDate` (`YYYY-MM-DD`) of the active day-session Live Activity, if any.
    public func activeSessionDate() async -> String? {
        await reconciler.activeSessionDate()
    }

    /// Returns whether Live Activities are user-enabled, system-authorized, and currently running.
    public func hasActiveActivity() async -> Bool {
        guard await reconciler.isUserEnabled(in: appGroup) else { return false }
        guard await reconciler.areActivitiesEnabled() else { return false }
        return await reconciler.activeSessionDate() != nil
    }

    /// Reconciles the active Live Activity against the latest `AppSnapshot` via `LiveClassStateMachine`.
    /// Updates existing day-session activities in-place across `upcoming -> inProgress -> breakBetweenClasses -> ended`.
    /// Pass `allowStartNew: false` when called from background tasks so `Activity.request()` is not attempted.
    public func sync(
        snapshot: AppSnapshot,
        now: LocalDateTime = .now(),
        timeZone: TimeZone = .current,
        enabled: Bool? = nil,
        allowStartNew: Bool = true
    ) async {
        await beginMutation()
        defer { endMutation() }
        _ = await reconciler.reconcile(
            snapshot: snapshot,
            now: now,
            timeZone: timeZone,
            policy: policy,
            enabled: enabled,
            allowStartNew: allowStartNew,
            container: appGroup
        )
    }

    /// Explicitly starts or updates a day-session Live Activity for a specific `CourseOccurrence`.
    @discardableResult
    public func startOrUpdate(
        occurrence: CourseOccurrence,
        pendingTaskCount: Int = 0,
        followingOccurrence: CourseOccurrence? = nil,
        now: LocalDateTime = .now(),
        timeZone: TimeZone = .current,
        allowStartNew: Bool = true
    ) async throws -> String {
        await beginMutation()
        defer { endMutation() }
        #if canImport(ActivityKit)
            guard ActivityAuthorizationInfo().areActivitiesEnabled else {
                throw LiveActivityError.activitiesDisabled
            }

            await reconciler.clearDismissal(in: appGroup)

            let courseStartDate = occurrence.start.toDate(in: timeZone)
            let courseEndDate = occurrence.end.toDate(in: timeZone)
            let effectiveLeadMinutes =
                occurrence.course.isExam
                ? policy.examLeadWindowMinutes
                : policy.leadWindowMinutes
            let leadStartDate = occurrence.start.addingMinutes(-effectiveLeadMinutes).toDate(in: timeZone)

            let phase: ClassActivityPhase
            let intervalStart: Date
            let intervalEnd: Date
            let staleDate: Date?
            let relevanceScore: Double

            if now >= occurrence.end {
                phase = .ended
                intervalStart = courseStartDate
                intervalEnd = courseEndDate
                staleDate = nil
                relevanceScore = occurrence.course.isExam ? 20.0 : 15.0
            } else if now >= occurrence.start {
                phase = .inProgress
                intervalStart = courseStartDate
                intervalEnd = courseEndDate
                staleDate = courseEndDate
                relevanceScore = occurrence.course.isExam ? 100.0 : 80.0
            } else {
                phase = .upcoming
                intervalStart = leadStartDate
                intervalEnd = courseStartDate
                staleDate = courseStartDate
                let isImminent = now.secondsUntil(occurrence.start) <= 15 * 60
                relevanceScore =
                    occurrence.course.isExam
                    ? (isImminent ? 95.0 : 75.0)
                    : (isImminent ? 70.0 : 50.0)
            }

            let periodRangeText =
                occurrence.startPeriod == occurrence.endPeriod
                ? "第\(occurrence.startPeriod)节"
                : "第\(occurrence.startPeriod)-\(occurrence.endPeriod)节"
            let nextTimeText: String? = followingOccurrence.map { occ in
                String(format: "%02d:%02d", occ.start.hour, occ.start.minute)
            }

            let sessionDate = occurrence.date.description
            let attributes = GokeClassActivityAttributes(
                sessionDate: sessionDate,
                weekNumber: occurrence.week
            )
            let state = GokeClassActivityState(
                phase: phase,
                courseId: occurrence.course.id,
                courseName: occurrence.course.name,
                teacher: occurrence.course.teacher,
                room: LiveClassStateMachine.formattedVenue(for: occurrence),
                colorIndex: occurrence.course.colorIndex,
                periodRangeText: periodRangeText,
                isExam: occurrence.course.isExam,
                startDate: intervalStart,
                endDate: intervalEnd,
                courseStartDate: courseStartDate,
                courseEndDate: courseEndDate,
                nextCourseName: followingOccurrence?.course.name,
                nextCourseRoom: followingOccurrence.map(LiveClassStateMachine.formattedVenue(for:)),
                nextCourseTimeText: nextTimeText,
                pendingTaskCount: pendingTaskCount
            )
            let content = ActivityContent(
                state: state,
                staleDate: staleDate,
                relevanceScore: relevanceScore
            )

            let existing = Activity<GokeClassActivityAttributes>.activities
            if let dayMatch = existing.first(where: { $0.attributes.sessionDate == sessionDate }) {
                for other in existing where other.id != dayMatch.id {
                    await other.end(nil, dismissalPolicy: .immediate)
                }
                await dayMatch.update(content)
                return dayMatch.id
            }

            for other in existing {
                await other.end(nil, dismissalPolicy: .immediate)
            }
            guard allowStartNew else {
                throw LiveActivityError.noUpcomingCourse
            }
            let created = try Activity<GokeClassActivityAttributes>.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
            return created.id
        #else
            throw LiveActivityError.unsupportedPlatform
        #endif
    }

    /// Dismisses the active Live Activity and records its dismissal key to prevent background resurrection.
    public func dismissActive() async {
        await beginMutation()
        defer { endMutation() }
        await reconciler.dismissActive(in: appGroup)
    }

    /// Clears any recorded dismissal suppression key.
    public func clearDismissal() async {
        await reconciler.clearDismissal(in: appGroup)
    }

    /// Ends all active Goke class Live Activities.
    public func endAll(dismissalPolicy: LiveActivityDismissalMode = .immediate) async {
        await beginMutation()
        defer { endMutation() }
        await reconciler.endAll(dismissalPolicy: dismissalPolicy)
    }

    private func beginMutation() async {
        if isMutating {
            await withCheckedContinuation { continuation in
                mutationWaiters.append(continuation)
            }
        }
        isMutating = true
    }

    private func endMutation() {
        if !mutationWaiters.isEmpty {
            let next = mutationWaiters.removeFirst()
            next.resume()
        } else {
            isMutating = false
        }
    }
}
