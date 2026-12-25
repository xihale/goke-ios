import Foundation
import Testing
@testable import GokeCore

@Suite("EventKit Sync Eligibility & Observer Lifecycle")
struct EventKitSyncPolicyTests {
    private static let storeChangedNotification = Notification.Name("GokeTest.EKEventStoreChanged")

    private func makeIsolatedDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "app.goke.tests.eventkit.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    @Test("Eligibility requires explicit opt-in or legacy calendar config and full access")
    func eligibilityRules() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Default fresh state: disabled even with fullAccess.
        #expect(EventKitSyncEligibility.isSyncEnabled(in: defaults) == false)
        #expect(EventKitSyncEligibility.isEligible(in: defaults, hasFullAccess: true) == false)

        // Legacy fallback: configured source or target calendar enables sync when explicit flag is unset.
        defaults.set(["cal-work"], forKey: EventKitSyncStorageKeys.sourceCalendarIds)
        #expect(EventKitSyncEligibility.isSyncEnabled(in: defaults) == true)
        #expect(EventKitSyncEligibility.isEligible(in: defaults, hasFullAccess: false) == false)
        #expect(EventKitSyncEligibility.isEligible(in: defaults, hasFullAccess: true) == true)

        // Explicit false overrides legacy source/target calendar IDs.
        defaults.set(false, forKey: EventKitSyncStorageKeys.syncEnabled)
        defaults.set("cal-target", forKey: EventKitSyncStorageKeys.targetCalendarId)
        #expect(EventKitSyncEligibility.isSyncEnabled(in: defaults) == false)
        #expect(EventKitSyncEligibility.isEligible(in: defaults, hasFullAccess: true) == false)

        // Explicit true enables sync even with no calendars configured yet, but still requires fullAccess.
        defaults.removeObject(forKey: EventKitSyncStorageKeys.sourceCalendarIds)
        defaults.removeObject(forKey: EventKitSyncStorageKeys.targetCalendarId)
        defaults.set(true, forKey: EventKitSyncStorageKeys.syncEnabled)
        #expect(EventKitSyncEligibility.isSyncEnabled(in: defaults) == true)
        #expect(EventKitSyncEligibility.isEligible(in: defaults, hasFullAccess: false) == false)
        #expect(EventKitSyncEligibility.isEligible(in: defaults, hasFullAccess: true) == true)
    }

    @MainActor
    @Test("Disabled or unauthorized startup never subscribes and EKEventStoreChanged triggers zero side effects")
    func disabledOrUnauthorizedNeverSubscribes() async {
        let controller = EventKitObserverController()
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var streamCreatedCount = 0
        var sideEffectCount = 0

        // Case 1: Calendar Sync disabled (default), even with fullAccess.
        await controller.syncLifecycle(
            isEligible: { EventKitSyncEligibility.isEligible(in: defaults, hasFullAccess: true) },
            makeStream: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            onStoreChanged: {
                streamCreatedCount += 1
                return true
            },
            onSnapshotMutated: { sideEffectCount += 1 }
        )
        #expect(controller.isObserving == false)

        // Case 2: Calendar Sync enabled, but authorization is not fullAccess.
        defaults.set(true, forKey: EventKitSyncStorageKeys.syncEnabled)
        let box = LockedCounter()
        await controller.syncLifecycle(
            isEligible: { EventKitSyncEligibility.isEligible(in: defaults, hasFullAccess: false) },
            makeStream: {
                box.increment()
                return AsyncStream { continuation in
                    let tokenBox = ObserverTokenBox(
                        NotificationCenter.default.addObserver(
                            forName: Self.storeChangedNotification,
                            object: nil,
                            queue: nil
                        ) { _ in
                            continuation.yield(())
                        }
                    )
                    continuation.onTermination = { _ in
                        tokenBox.remove()
                    }
                }
            },
            onStoreChanged: { false },
            onSnapshotMutated: { sideEffectCount += 1 }
        )

        NotificationCenter.default.post(name: Self.storeChangedNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(30))

        #expect(controller.isObserving == false)
        #expect(box.value == 0)
        #expect(streamCreatedCount == 0)
        #expect(sideEffectCount == 0)
    }

    @MainActor
    @Test("Posting EKEventStoreChanged with no snapshot mutation triggers zero side-effect runs")
    func unchangedSnapshotTriggersZeroSideEffects() async {
        let controller = EventKitObserverController()
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: EventKitSyncStorageKeys.syncEnabled)

        var receivedEvents = 0
        var sideEffectRuns = 0
        let streamContinuation = StreamHolder()

        await controller.syncLifecycle(
            isEligible: { EventKitSyncEligibility.isEligible(in: defaults, hasFullAccess: true) },
            makeStream: {
                AsyncStream { continuation in
                    streamContinuation.set(continuation)
                }
            },
            onStoreChanged: {
                receivedEvents += 1
                return false
            },
            onSnapshotMutated: {
                sideEffectRuns += 1
            }
        )

        #expect(controller.isObserving == true)

        // Wait until stream is created, then emit multiple external calendar change events.
        for _ in 0..<20 where !streamContinuation.hasContinuation {
            try? await Task.sleep(for: .milliseconds(10))
        }
        streamContinuation.yield()
        streamContinuation.yield()
        streamContinuation.yield()

        for _ in 0..<30 where receivedEvents < 3 {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(receivedEvents == 3)
        #expect(sideEffectRuns == 0)

        controller.stop()
        #expect(controller.isObserving == false)
    }

    @MainActor
    @Test("Stopping observer or losing fullAccess immediately cancels active observer task")
    func stopAndAuthorizationLossCancelObserver() async {
        let controller = EventKitObserverController()
        let hasFullAccess = LockedFlag(true)
        let terminated = LockedCounter()
        let streamHolder = StreamHolder()

        await controller.syncLifecycle(
            isEligible: { hasFullAccess.value },
            makeStream: {
                AsyncStream { continuation in
                    streamHolder.set(continuation)
                    continuation.onTermination = { _ in
                        terminated.increment()
                    }
                }
            }
        )
        #expect(controller.isObserving == true)
        for _ in 0..<20 where !streamHolder.hasContinuation {
            try? await Task.sleep(for: .milliseconds(10))
        }

        // Toggle off in CalendarSyncView calls stop() immediately.
        controller.stop()
        #expect(controller.isObserving == false)
        for _ in 0..<20 where terminated.value == 0 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(terminated.value == 1)

        // Restart when re-enabled, then simulate foreground refresh after revoking permission.
        let secondHolder = StreamHolder()
        await controller.syncLifecycle(
            isEligible: { hasFullAccess.value },
            makeStream: {
                AsyncStream { continuation in
                    secondHolder.set(continuation)
                    continuation.onTermination = { _ in
                        terminated.increment()
                    }
                }
            }
        )
        #expect(controller.isObserving == true)
        for _ in 0..<20 where !secondHolder.hasContinuation {
            try? await Task.sleep(for: .milliseconds(10))
        }

        hasFullAccess.set(false)
        await controller.syncLifecycle(
            isEligible: { hasFullAccess.value },
            makeStream: { AsyncStream { $0.finish() } }
        )
        #expect(controller.isObserving == false)
        for _ in 0..<20 where terminated.value < 2 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(terminated.value == 2)

        // Restart again, revoke permission without foreground refresh, and verify incoming event tears down observer.
        hasFullAccess.set(true)
        let thirdHolder = StreamHolder()
        var sideEffectRuns = 0
        await controller.syncLifecycle(
            isEligible: { hasFullAccess.value },
            makeStream: {
                AsyncStream { continuation in
                    thirdHolder.set(continuation)
                    continuation.onTermination = { _ in
                        terminated.increment()
                    }
                }
            },
            onStoreChanged: { true },
            onSnapshotMutated: { sideEffectRuns += 1 }
        )
        #expect(controller.isObserving == true)
        for _ in 0..<20 where !thirdHolder.hasContinuation {
            try? await Task.sleep(for: .milliseconds(10))
        }

        hasFullAccess.set(false)
        thirdHolder.yield()
        for _ in 0..<20 where controller.isObserving || terminated.value < 3 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.isObserving == false)
        #expect(terminated.value == 3)
        #expect(sideEffectRuns == 0)
    }

    @MainActor
    @Test("Calling stop while eligibility check is in flight prevents stale observer startup")
    func stopDuringInFlightEligibilityCheckPreventsStaleStart() async {
        let controller = EventKitObserverController()
        let streamCreations = LockedCounter()

        let syncTask = Task { @MainActor in
            await controller.syncLifecycle(
                isEligible: {
                    try? await Task.sleep(for: .milliseconds(40))
                    return true
                },
                makeStream: {
                    streamCreations.increment()
                    return AsyncStream { _ in }
                }
            )
        }

        try? await Task.sleep(for: .milliseconds(10))
        controller.stop()
        await syncTask.value

        #expect(controller.isObserving == false)
        #expect(streamCreations.value == 0)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Bool

    init(_ initial: Bool) {
        self.storage = initial
    }

    var value: Bool {
        lock.withLock { storage }
    }

    func set(_ newValue: Bool) {
        lock.withLock { storage = newValue }
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Int = 0

    var value: Int {
        lock.withLock { storage }
    }

    func increment() {
        lock.withLock { storage += 1 }
    }
}

private final class StreamHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<Void>.Continuation?

    var hasContinuation: Bool {
        lock.withLock { continuation != nil }
    }

    func set(_ continuation: AsyncStream<Void>.Continuation) {
        lock.withLock { self.continuation = continuation }
    }

    func yield() {
        let target = lock.withLock { continuation }
        target?.yield(())
    }
}

private final class ObserverTokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var token: (any NSObjectProtocol)?

    init(_ token: any NSObjectProtocol) {
        self.token = token
    }

    func remove() {
        let current = lock.withLock { () -> (any NSObjectProtocol)? in
            let existing = token
            token = nil
            return existing
        }
        if let current {
            NotificationCenter.default.removeObserver(current)
        }
    }
}
