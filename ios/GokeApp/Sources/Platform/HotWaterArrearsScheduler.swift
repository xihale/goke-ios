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
    public static let checkIntervalSeconds: TimeInterval = 6 * 60 * 60
    public static let lowPowerCheckIntervalSeconds: TimeInterval = 12 * 60 * 60
    public static let extraKindKey = HotWaterArrearsTodo.extraKindKey
    public static let extraKindArrears = HotWaterArrearsTodo.extraKindArrears

    private static let dedupActor = ArrearsTodoActor()

    /// Returns the Low Power-aware polling interval (6h normal, 12h under Low Power Mode).
    public static func effectiveIntervalSeconds(
        isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    ) -> TimeInterval {
        isLowPowerMode ? lowPowerCheckIntervalSeconds : checkIntervalSeconds
    }

    /// Submits or cancels the next `BGAppRefreshTaskRequest` (earliest begin date +6h / +12h in Low Power).
    public static func scheduleNextRefresh(enabled: Bool) {
        #if canImport(BackgroundTasks) && os(iOS)
            if enabled {
                let request = BGAppRefreshTaskRequest(identifier: backgroundTaskIdentifier)
                request.earliestBeginDate = Date(timeIntervalSinceNow: effectiveIntervalSeconds())
                try? BGTaskScheduler.shared.submit(request)
            } else {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: backgroundTaskIdentifier)
            }
        #endif
    }

    /// Foreground fallback check: runs when bound, `arrearsTodoEnabled == true`, and `lastCheckAt` is older than interval.
    @MainActor
    public static func checkForegroundIfDue(
        client: HotWaterClient = .shared,
        repository: RepositoryActor
    ) async {
        await client.ensureHydrated()
        let snap = client.state
        guard snap.isBound, snap.config.arrearsTodoEnabled else { return }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let intervalMs = Int64(effectiveIntervalSeconds() * 1000)
        if snap.lastCheckAt > 0, (nowMs - snap.lastCheckAt) < intervalMs {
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
