import Foundation
import GokeCore
#if canImport(BackgroundTasks)
import BackgroundTasks
#endif

/// Schedules periodic 6-hour hot water arrears checks (`BGAppRefreshTask` + foreground resume fallback)
/// and creates deduplicated arrears recharge `GokeTask` reminders in `RepositoryActor`.
public enum HotWaterArrearsScheduler {
    public static let backgroundTaskIdentifier = "app.goke.ios.hotwater.arrears"
    public static let checkIntervalSeconds: TimeInterval = 6 * 60 * 60
    public static let extraKindKey = HotWaterArrearsTodo.extraKindKey
    public static let extraKindArrears = HotWaterArrearsTodo.extraKindArrears

    private static let dedupActor = ArrearsTodoActor()

    /// Registers `app.goke.ios.hotwater.arrears` with `BGTaskScheduler`.
    /// Call once during app launch alongside other background task registrations.
    @MainActor
    public static func registerBackgroundTask(
        client: HotWaterClient = .shared,
        repository: RepositoryActor
    ) {
        #if canImport(BackgroundTasks) && os(iOS)
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: backgroundTaskIdentifier,
            using: nil
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let box = BGTaskBox(task: refreshTask)
            let work = Task { @MainActor in
                await client.ensureHydrated()
                let snap = client.state
                guard snap.isBound, snap.config.arrearsTodoEnabled else {
                    scheduleNextRefresh(enabled: false)
                    return true
                }
                scheduleNextRefresh(enabled: true)
                let res = await client.refreshStatusAndCheckArrears(probeBle: false, repository: repository)
                return res.ok || res.errorCode != .networkError
            }
            refreshTask.expirationHandler = {
                work.cancel()
            }
            Task {
                let success = await work.value
                box.task.setTaskCompleted(success: success)
            }
        }
        #endif
    }

    /// Submits or cancels the next `BGAppRefreshTaskRequest` (earliest begin date +6h).
    public static func scheduleNextRefresh(enabled: Bool) {
        #if canImport(BackgroundTasks) && os(iOS)
        if enabled {
            let request = BGAppRefreshTaskRequest(identifier: backgroundTaskIdentifier)
            request.earliestBeginDate = Date(timeIntervalSinceNow: checkIntervalSeconds)
            try? BGTaskScheduler.shared.submit(request)
        } else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: backgroundTaskIdentifier)
        }
        #endif
    }

    /// Foreground fallback check: runs when bound, `arrearsTodoEnabled == true`, and `lastCheckAt` is older than 6h.
    @MainActor
    public static func checkForegroundIfDue(
        client: HotWaterClient = .shared,
        repository: RepositoryActor
    ) async {
        await client.ensureHydrated()
        let snap = client.state
        guard snap.isBound, snap.config.arrearsTodoEnabled else { return }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let intervalMs = Int64(checkIntervalSeconds * 1000)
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

#if canImport(BackgroundTasks) && os(iOS)
private struct BGTaskBox: @unchecked Sendable {
    let task: BGAppRefreshTask
}
#endif

private actor ArrearsTodoActor {
    func ensureArrearsTodo(
        balanceYuan: Double,
        repository: RepositoryActor,
        nowMillis: Int64
    ) async {
        let snap = await repository.snapshot
        guard let cs = HotWaterArrearsTodo.plan(
            tasks: snap.tasks,
            balanceYuan: balanceYuan,
            nowMillis: nowMillis
        ) else {
            return
        }
        _ = try? await repository.commit(cs, record: true)
    }
}
