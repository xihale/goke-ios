import Foundation

/// Canonical `UserDefaults` keys for Apple Calendar (EventKit) synchronization preferences.
public enum EventKitSyncStorageKeys {
    public static let sourceCalendarIds = "app.goke.ios.calendarSync.sourceIds.v1"
    public static let targetCalendarId = "app.goke.ios.calendarSync.targetId.v1"
    public static let syncEnabled = "app.goke.ios.calendarSync.enabled.v1"
    public static let exportCourses = "app.goke.ios.calendarSync.exportCourses.v1"
}

/// Centralized eligibility rules for Apple Calendar (EventKit) sync and store-change observation.
public enum EventKitSyncEligibility {
    /// Resolves whether Calendar Sync is enabled from the explicit toggle flag with legacy fallback
    /// when source or target calendar identifiers were previously configured.
    public static func isSyncEnabled(
        explicitFlag: Bool?,
        sourceCalendarIds: [String],
        targetCalendarId: String?
    ) -> Bool {
        if let explicitFlag {
            return explicitFlag
        }
        return !sourceCalendarIds.isEmpty || targetCalendarId != nil
    }

    /// Reads Calendar Sync enablement from `UserDefaults` using `EventKitSyncStorageKeys`.
    public static func isSyncEnabled(in defaults: UserDefaults) -> Bool {
        let explicitFlag: Bool? =
            defaults.object(forKey: EventKitSyncStorageKeys.syncEnabled) != nil
            ? defaults.bool(forKey: EventKitSyncStorageKeys.syncEnabled)
            : nil
        return isSyncEnabled(
            explicitFlag: explicitFlag,
            sourceCalendarIds: defaults.stringArray(forKey: EventKitSyncStorageKeys.sourceCalendarIds) ?? [],
            targetCalendarId: defaults.string(forKey: EventKitSyncStorageKeys.targetCalendarId)
        )
    }

    /// Returns `true` only when Calendar Sync is enabled and full EventKit access has been granted.
    public static func isEligible(isSyncEnabled: Bool, hasFullAccess: Bool) -> Bool {
        isSyncEnabled && hasFullAccess
    }

    /// Convenience check combining persisted preferences in `defaults` and EventKit authorization.
    public static func isEligible(in defaults: UserDefaults, hasFullAccess: Bool) -> Bool {
        hasFullAccess && isSyncEnabled(in: defaults)
    }
}

/// `@MainActor` lifecycle controller for `.EKEventStoreChanged` observation.
///
/// Ensures store-change subscriptions are only active when Calendar Sync is enabled and authorized
/// with `.fullAccess`, cancels immediately on opt-out or permission loss, and never triggers
/// downstream side-effect refreshes unless a store change actually mutates app snapshot state.
@MainActor
public final class EventKitObserverController {
    private nonisolated(unsafe) var observerTask: Task<Void, Never>?
    private var activeTaskId: UUID?
    private var stopGeneration: UInt64 = 0

    /// Whether an EventKit store-change observer task is currently active.
    public var isObserving: Bool {
        observerTask != nil
    }

    public init() {}

    deinit {
        observerTask?.cancel()
    }

    /// Cancels any active EventKit observer task immediately.
    public func stop() {
        stopGeneration &+= 1
        activeTaskId = nil
        observerTask?.cancel()
        observerTask = nil
    }

    /// Reconciles observer subscription state against current Calendar Sync eligibility.
    ///
    /// - Parameters:
    ///   - isEligible: Asynchronous eligibility predicate (persisted opt-in + `.fullAccess`).
    ///   - makeStream: Factory for the `.EKEventStoreChanged` stream; invoked only when eligible.
    ///   - onStoreChanged: Handler invoked per store-change event; returns `true` only if snapshot state mutated.
    ///   - onSnapshotMutated: Side-effect callback invoked only when `onStoreChanged` returns `true`.
    public func syncLifecycle(
        isEligible: @escaping @MainActor () async -> Bool,
        makeStream: @escaping @Sendable () -> AsyncStream<Void>,
        onStoreChanged: @escaping @MainActor () async -> Bool = { false },
        onSnapshotMutated: @escaping @MainActor () -> Void = {}
    ) async {
        let generationAtStart = stopGeneration
        let eligible = await isEligible()
        guard stopGeneration == generationAtStart else { return }
        guard eligible else {
            stop()
            return
        }
        guard observerTask == nil else { return }

        let taskId = UUID()
        activeTaskId = taskId
        observerTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.activeTaskId == taskId {
                    self.observerTask = nil
                    self.activeTaskId = nil
                }
            }
            let stream = makeStream()
            for await _ in stream {
                guard !Task.isCancelled, let self, self.activeTaskId == taskId else { break }
                let stillEligible = await isEligible()
                guard !Task.isCancelled, self.activeTaskId == taskId else { break }
                guard stillEligible else {
                    self.stop()
                    break
                }
                let didMutateSnapshot = await onStoreChanged()
                guard !Task.isCancelled, self.activeTaskId == taskId else { break }
                if didMutateSnapshot {
                    onSnapshotMutated()
                }
            }
        }
    }
}
