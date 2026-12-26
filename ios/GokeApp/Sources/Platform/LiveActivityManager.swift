import Foundation
import GokeCore
import GokeShared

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
