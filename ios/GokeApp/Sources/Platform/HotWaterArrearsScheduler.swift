import Foundation
import GokeCore
import GokeShared
#if canImport(BackgroundTasks)
    import BackgroundTasks
#endif

/// Schedules periodic hot water arrears checks (6h normal, 12h in Low Power Mode)
/// and creates deduplicated arrears recharge `GokeTask` reminders in `RepositoryActor`.
/// Background task registration is consolidated in `BackgroundRefreshOrchestrator`.
public enum HotWaterArrearsScheduler {
    public static let backgroundTaskIdentifier: String = {
        let fallback = "app.goke.ios.hotwater.arrears"
        guard
            let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String]
        else {
            return fallback
        }
        if permitted.contains(fallback) {
            return fallback
        }
        return permitted.first(where: { $0.hasSuffix(".hotwater.arrears") }) ?? fallback
    }()
    public static let checkIntervalSeconds: TimeInterval = HotWaterArrearsBackoff.checkIntervalSeconds
    public static let lowPowerCheckIntervalSeconds: TimeInterval = HotWaterArrearsBackoff.lowPowerCheckIntervalSeconds
    public static let extraKindKey = HotWaterArrearsTodo.extraKindKey
    public static let extraKindArrears = HotWaterArrearsTodo.extraKindArrears

    private static let dedupActor = ArrearsTodoActor()
    @MainActor private static var inFlightClientIDs: Set<ObjectIdentifier> = []

    /// Returns the Low Power-aware polling interval (6h normal, 12h under Low Power Mode).
    public static func effectiveIntervalSeconds(
        isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    ) -> TimeInterval {
        HotWaterArrearsBackoff.effectiveIntervalSeconds(isLowPowerMode: isLowPowerMode)
    }

    /// Submits or cancels the next `BGAppRefreshTaskRequest`, accounting for Low Power Mode and active failure backoff.
    public static func scheduleNextRefresh(
        enabled: Bool,
        store: HotWaterStore = HotWaterStore(),
        now: Date = Date(),
        isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    ) {
        #if canImport(BackgroundTasks) && os(iOS)
            if enabled {
                let nowMs = Int64(now.timeIntervalSince1970 * 1000)
                let delaySeconds = HotWaterArrearsBackoff.nextBackgroundRefreshDelaySeconds(
                    nowMillis: nowMs,
                    consecutiveFailures: store.readConsecutiveFailures(),
                    retryAfterMillis: store.readFailureRetryAfterMillis(),
                    isLowPowerMode: isLowPowerMode
                )
                let request = BGAppRefreshTaskRequest(identifier: backgroundTaskIdentifier)
                request.earliestBeginDate = now.addingTimeInterval(delaySeconds)
                try? BGTaskScheduler.shared.submit(request)
            } else {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: backgroundTaskIdentifier)
            }
        #endif
    }

    /// Foreground fallback check: runs when bound, `arrearsTodoEnabled == true`, not already in flight,
    /// not inside a failure backoff window, and `lastCheckAt` is older than the polling interval.
    @MainActor
    public static func checkForegroundIfDue(
        client: HotWaterClient = .shared,
        repository: RepositoryActor
    ) async {
        let clientID = ObjectIdentifier(client)
        guard !inFlightClientIDs.contains(clientID) else { return }
        inFlightClientIDs.insert(clientID)
        defer { inFlightClientIDs.remove(clientID) }

        await client.ensureHydrated()
        let snap = client.state
        guard snap.isBound, snap.config.arrearsTodoEnabled, !snap.busy else { return }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        let retryAfterMs = client.store.readFailureRetryAfterMillis()
        guard
            HotWaterArrearsBackoff.shouldRunAutomaticCheck(
                nowMillis: nowMs,
                lastCheckAtMillis: snap.lastCheckAt,
                retryAfterMillis: retryAfterMs,
                isLowPowerMode: isLowPowerMode
            )
        else {
            return
        }
        _ = await client.refreshStatusAndCheckArrears(probeBle: false, repository: repository)
    }

    /// Creates a deduplicated arrears recharge `GokeTask` (`priority = 2`, `extra["hotwater_kind"] == "arrears"`)
    /// via `RepositoryActor.commit(ChangeSet)` if no pending arrears task already exists.
    public static func ensureArrearsTodo(
        balanceYuan: Double,
        repository: RepositoryActor,
        nowMillis: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) async {
        await dedupActor.ensureArrearsTodo(
            balanceYuan: balanceYuan,
            repository: repository,
            nowMillis: nowMillis
        )
    }
}

private actor ArrearsTodoActor {
    func ensureArrearsTodo(
        balanceYuan: Double,
        repository: RepositoryActor,
        nowMillis: Int64
    ) async {
        let snap = await repository.snapshot
        guard
            let cs = HotWaterArrearsTodo.plan(
                tasks: snap.tasks,
                balanceYuan: balanceYuan,
                nowMillis: nowMillis
            )
        else {
            return
        }
        _ = try? await repository.commit(cs, record: true)
    }
}
