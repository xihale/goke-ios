import Foundation
import GokeCoreModel
#if canImport(ActivityKit)
    import ActivityKit
#endif
#if canImport(os)
    import os
#endif

/// Cross-platform dismissal policy mirroring `ActivityUIDismissalPolicy`.
public enum LiveActivityDismissalMode: Sendable, Equatable {
    case immediate
    case after(Date)
}

/// Shared ActivityKit reconciler used by both `GokeApp` (`LiveActivityManager`, `BackgroundRefreshOrchestrator`,
/// `GokeAppIntents`) and `GokeWidgetExtension` (`RefreshLiveActivityIntent`, `DismissLiveActivityIntent`,
/// `ToggleWidgetTaskIntent`).
public actor LiveActivityReconciler {
    public static let shared = LiveActivityReconciler()

    public static let liveActivityEnabledKey = "app.goke.ios.liveActivityEnabled.v1"
    public static let dismissedCourseKeyStorageKey = "app.goke.ios.liveActivity.dismissedCourseKey.v1"

    /// Most recent `Activity.request(...)` error description (`domain (code): localizedDescription`), cleared on each `reconcile`.
    public private(set) var lastError: String?

    public init() {}

    /// Returns whether Live Activities are authorized for Goke in iOS Settings.
    public func areActivitiesEnabled() -> Bool {
        #if canImport(ActivityKit)
            if #available(iOS 16.2, *) {
                return ActivityAuthorizationInfo().areActivitiesEnabled
            }
        #endif
        return false
    }

    /// Reads the user's in-app Live Activity toggle from shared `AppGroupContainer.userDefaults`.
    public func isUserEnabled(in container: AppGroupContainer = .shared) -> Bool {
        let defaults = container.userDefaults
        guard defaults.object(forKey: Self.liveActivityEnabledKey) != nil else {
            return true
        }
        return defaults.bool(forKey: Self.liveActivityEnabledKey)
    }

    /// Returns the `courseId` currently displayed in an active Live Activity, if any.
    public func activeCourseId() -> String? {
        #if canImport(ActivityKit)
            if #available(iOS 16.2, *) {
                return Activity<GokeClassActivityAttributes>.activities.first?.content.state.courseId
            }
        #endif
        return nil
    }

    /// Returns the `sessionDate` (`YYYY-MM-DD`) of the active day-session Live Activity, if any.
    public func activeSessionDate() -> String? {
        #if canImport(ActivityKit)
            if #available(iOS 16.2, *) {
                return Activity<GokeClassActivityAttributes>.activities.first?.attributes.sessionDate
            }
        #endif
        return nil
    }

    /// Reads the currently suppressed dismissal key (`"YYYY-MM-DD:courseId"`), if any.
    public func dismissedCourseKey(in container: AppGroupContainer = .shared) -> String? {
        let raw = container.userDefaults.string(forKey: Self.dismissedCourseKeyStorageKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }

    /// Persists a dismissal key so background refreshes won't resurrect a class the user just dismissed.
    public func recordDismissal(
        sessionDate: String,
        courseId: String,
        in container: AppGroupContainer = .shared
    ) {
        guard !sessionDate.isEmpty, !courseId.isEmpty else { return }
        container.userDefaults.set("\(sessionDate):\(courseId)", forKey: Self.dismissedCourseKeyStorageKey)
    }

    /// Clears any recorded dismissal suppression key.
    public func clearDismissal(in container: AppGroupContainer = .shared) {
        container.userDefaults.removeObject(forKey: Self.dismissedCourseKeyStorageKey)
    }

    /// Reconciles active `GokeClassActivityAttributes` activities against `LiveClassStateMachine`.
    ///
    /// - Parameters:
    ///   - snapshot: Latest `AppSnapshot` (tombstones stripped internally).
    ///   - now: Current local date-time.
    ///   - timeZone: Active time zone.
    ///   - policy: Lead, break, and day-completed grace windows.
    ///   - enabled: Optional override for the user's Live Activity preference.
    ///   - allowStartNew: Pass `true` in foreground or user-initiated actions; pass `false` in
    ///     background `BGAppRefreshTask` or background intents so `Activity.request()` is never attempted
    ///     when iOS disallows creating new Live Activities.
    ///   - container: Shared `AppGroupContainer` for dismissal-key and settings lookup.
    @discardableResult
    public func reconcile(
        snapshot: AppSnapshot,
        now: LocalDateTime = .now(),
        timeZone: TimeZone = .current,
        policy: LiveClassPolicy = .default,
        enabled: Bool? = nil,
        allowStartNew: Bool = true,
        container: AppGroupContainer = .shared
    ) async -> String? {
        lastError = nil
        #if canImport(ActivityKit)
            guard #available(iOS 16.2, *) else {
                return nil
            }

            let isEnabled = enabled ?? isUserEnabled(in: container)
            guard isEnabled else {
                await endAll(dismissalPolicy: .immediate)
                return nil
            }
            guard ActivityAuthorizationInfo().areActivitiesEnabled else {
                return nil
            }

            let todayPrefix = "\(now.date):"
            var activeDismissalKey = dismissedCourseKey(in: container)
            if let existingKey = activeDismissalKey, !existingKey.hasPrefix(todayPrefix) {
                clearDismissal(in: container)
                activeDismissalKey = nil
            }

            guard
                let resolved = LiveClassStateMachine.resolve(
                    snapshot: snapshot,
                    now: now,
                    policy: policy,
                    dismissedCourseKey: activeDismissalKey
                )
            else {
                await endAll(dismissalPolicy: .immediate)
                return nil
            }

            // Auto-clear an older dismissal key once the schedule advances to a different course.
            if let existingKey = activeDismissalKey, existingKey != resolved.dismissalKey {
                clearDismissal(in: container)
            }

            let sessionDate = resolved.sessionDate.description
            let attributes = GokeClassActivityAttributes(
                sessionDate: sessionDate,
                weekNumber: resolved.weekNumber
            )
            let state = GokeClassActivityState(resolved: resolved, timeZone: timeZone)
            let staleDate = resolved.staleAt?.toDate(in: timeZone)
            let content = ActivityContent(
                state: state,
                staleDate: staleDate,
                relevanceScore: resolved.relevanceScore
            )

            let existing = Activity<GokeClassActivityAttributes>.activities
            let dayMatch = existing.first(where: { $0.attributes.sessionDate == sessionDate })

            if resolved.phase == .dayCompleted {
                for other in existing where other.id != dayMatch?.id {
                    await other.end(nil, dismissalPolicy: .immediate)
                }
                if let dayMatch {
                    let policy: ActivityUIDismissalPolicy =
                        resolved.dismissalAt
                        .map { .after($0.toDate(in: timeZone)) } ?? .immediate
                    await dayMatch.end(content, dismissalPolicy: policy)
                    return dayMatch.id
                }
                return nil
            }

            if let dayMatch {
                for other in existing where other.id != dayMatch.id {
                    await other.end(nil, dismissalPolicy: .immediate)
                }
                if dayMatch.content.state == state,
                    dayMatch.content.staleDate == staleDate,
                    dayMatch.content.relevanceScore == resolved.relevanceScore
                {
                    return dayMatch.id
                }
                await dayMatch.update(content)
                return dayMatch.id
            }

            // End stale activities from prior days before deciding whether to start a new one.
            for stale in existing {
                await stale.end(nil, dismissalPolicy: .immediate)
            }

            guard allowStartNew else {
                return nil
            }

            do {
                let created = try Activity<GokeClassActivityAttributes>.request(
                    attributes: attributes,
                    content: content,
                    pushType: nil
                )
                return created.id
            } catch {
                let nsError = error as NSError
                let message = "\(nsError.domain) (\(nsError.code)): \(nsError.localizedDescription)"
                lastError = message
                #if canImport(os)
                    Logger(subsystem: "app.goke.ios", category: "LiveActivity")
                        .error("Failed to request Live Activity: \(message, privacy: .public)")
                #endif
                return nil
            }
        #else
            return nil
        #endif
    }

    /// Dismisses the currently active Live Activity immediately and records its dismissal key
    /// so the next background refresh won't resurrect the same class.
    public func dismissActive(in container: AppGroupContainer = .shared) async {
        #if canImport(ActivityKit)
            guard #available(iOS 16.2, *) else { return }
            if let active = Activity<GokeClassActivityAttributes>.activities.first {
                recordDismissal(
                    sessionDate: active.attributes.sessionDate,
                    courseId: active.content.state.courseId,
                    in: container
                )
            }
        #endif
        await endAll(dismissalPolicy: .immediate)
    }

    /// Ends all active Goke class Live Activities with the given dismissal policy.
    public func endAll(dismissalPolicy: LiveActivityDismissalMode = .immediate) async {
        #if canImport(ActivityKit)
            guard #available(iOS 16.2, *) else { return }
            let uiPolicy: ActivityUIDismissalPolicy =
                switch dismissalPolicy {
                case .immediate:
                    .immediate
                case .after(let date):
                    .after(date)
                }
            for activity in Activity<GokeClassActivityAttributes>.activities {
                var endedState = activity.content.state
                endedState.phase = .ended
                let finalContent = ActivityContent(
                    state: endedState,
                    staleDate: nil,
                    relevanceScore: 0
                )
                await activity.end(finalContent, dismissalPolicy: uiPolicy)
            }
        #endif
    }
}
