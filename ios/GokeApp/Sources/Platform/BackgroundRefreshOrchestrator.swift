import Foundation
import GokeAdapterLoader
import GokeCore
import GokeShared
#if canImport(BackgroundTasks)
    import BackgroundTasks
#endif
#if canImport(os)
    import os
#endif

/// Unified `BGTaskScheduler` orchestrator managing:
/// 1. `app.goke.ios.refresh` (`BGAppRefreshTask`, plus legacy `app.goke.ios.reminders` compatibility) —
///    class/exam/shift/midnight-aware smart refresh via `BackgroundRefreshPlanner`.
/// 2. `app.goke.ios.hotwater.arrears` (`BGAppRefreshTask`) — Low Power-aware hot water balance & arrears check.
/// 3. `app.goke.ios.maintenance` (`BGProcessingTask`) — charging/idle auto-backup, launch cache flush, and calendar sync.
actor BackgroundRefreshOrchestrator {
    static let refreshTaskIdentifier = resolvePermittedIdentifier(
        suffix: ".refresh",
        fallback: "app.goke.ios.refresh"
    )
    static let legacyRemindersTaskIdentifier = resolvePermittedIdentifier(
        suffix: ".reminders",
        fallback: "app.goke.ios.reminders"
    )
    static let hotWaterArrearsTaskIdentifier = HotWaterArrearsScheduler.backgroundTaskIdentifier
    static let maintenanceTaskIdentifier = resolvePermittedIdentifier(
        suffix: ".maintenance",
        fallback: "app.goke.ios.maintenance"
    )

    /// Reads the runtime `BGTaskSchedulerPermittedIdentifiers` from `Info.plist` so sideload
    /// re-signers (AltStore / SideStore / xtool) that rewrite bundle-ID prefixes still match.
    private static func resolvePermittedIdentifier(suffix: String, fallback: String) -> String {
        guard
            let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String]
        else {
            return fallback
        }
        if permitted.contains(fallback) {
            return fallback
        }
        return permitted.first(where: { $0.hasSuffix(suffix) }) ?? fallback
    }

    private static let consecutiveFailuresKey = "goke.bg.consecutiveFailures.v1"
    private static let lastRefreshAtMillisKey = "goke.bg.lastRefreshAtMillis.v1"
    private static let lastMaintenanceAtMillisKey = "goke.bg.lastMaintenanceAtMillis.v1"
    private static let maintenanceMinIntervalSeconds: TimeInterval = 20 * 3600

    private let repository: RepositoryActor
    private let keychain: KeychainStore
    private let appGroup: AppGroupContainer
    private let reminderScheduler: ReminderScheduler
    private let liveActivityManager: LiveActivityManager
    private let eventKitBridge: EventKitBridge
    private let calendarSubscriptions: CalendarSubscriptionManager?
    private let gradeCheckScheduler: JxfwGradeCheckScheduler
    private let jxfwClientProvider: @Sendable () -> any JxfwAdapterClient
    private let errorLog: GokeErrorLog
    private let policy: BackgroundRefreshPolicy

    #if canImport(os)
        private let registrationGuard = OSAllocatedUnfairLock(initialState: false)
    #else
        private let registrationLock = NSLock()
        private nonisolated(unsafe) var isRegistered = false
    #endif

    private var lastSubmitDenied: Bool = false
    private var cachedJxfwClient: (any JxfwAdapterClient)?

    private func resolvedJxfwClient() -> any JxfwAdapterClient {
        if let cachedJxfwClient {
            return cachedJxfwClient
        }
        let client = jxfwClientProvider()
        cachedJxfwClient = client
        return client
    }

    /// Whether the most recent `BGTaskScheduler.submit` was rejected with `.notPermitted` / `.unavailable`.
    var isLastSubmissionDenied: Bool {
        lastSubmitDenied
    }

    init(
        repository: RepositoryActor,
        keychain: KeychainStore = .shared,
        appGroup: AppGroupContainer = .shared,
        reminderScheduler: ReminderScheduler = .shared,
        liveActivityManager: LiveActivityManager = .shared,
        eventKitBridge: EventKitBridge = EventKitBridge(),
        calendarSubscriptions: CalendarSubscriptionManager? = nil,
        gradeCheckScheduler: JxfwGradeCheckScheduler = .shared,
        jxfwClientProvider: @escaping @Sendable () -> any JxfwAdapterClient = {
            CampusAdapterLoader.makeFactory().makeJxfwClient()
        },
        errorLog: GokeErrorLog = .shared,
        policy: BackgroundRefreshPolicy = .default
    ) {
        self.repository = repository
        self.keychain = keychain
        self.appGroup = appGroup
        self.reminderScheduler = reminderScheduler
        self.liveActivityManager = liveActivityManager
        self.eventKitBridge = eventKitBridge
        self.calendarSubscriptions = calendarSubscriptions
        self.gradeCheckScheduler = gradeCheckScheduler
        self.jxfwClientProvider = jxfwClientProvider
        self.errorLog = errorLog
        self.policy = policy
    }

    // MARK: - Registration (Synchronous at Launch)

    /// Registers all Goke `BGTaskScheduler` handlers once synchronously during app launch (`GokeApp.init()`).
    nonisolated func registerTasks() {
        let shouldRegister: Bool
        #if canImport(os)
            shouldRegister = registrationGuard.withLock { registered in
                if registered { return false }
                registered = true
                return true
            }
        #else
            registrationLock.lock()
            if isRegistered {
                shouldRegister = false
            } else {
                isRegistered = true
                shouldRegister = true
            }
            registrationLock.unlock()
        #endif

        guard shouldRegister else { return }

        #if canImport(BackgroundTasks) && os(iOS)
            // Primary smart refresh task (`app.goke.ios.refresh`).
            BGTaskScheduler.shared.register(
                forTaskWithIdentifier: Self.refreshTaskIdentifier,
                using: nil
            ) { [weak self] task in
                guard let self else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.dispatchAppRefreshTask(task)
            }

            // Backward-compatible handler for any in-flight `app.goke.ios.reminders` scheduled before upgrade.
            BGTaskScheduler.shared.register(
                forTaskWithIdentifier: Self.legacyRemindersTaskIdentifier,
                using: nil
            ) { [weak self] task in
                guard let self else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.dispatchAppRefreshTask(task)
            }

            // Consolidated hot water arrears check (`app.goke.ios.hotwater.arrears`).
            BGTaskScheduler.shared.register(
                forTaskWithIdentifier: Self.hotWaterArrearsTaskIdentifier,
                using: nil
            ) { [weak self] task in
                guard let self else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.dispatchHotWaterArrearsTask(task)
            }

            // Heavy maintenance processing task (`app.goke.ios.maintenance`).
            BGTaskScheduler.shared.register(
                forTaskWithIdentifier: Self.maintenanceTaskIdentifier,
                using: nil
            ) { [weak self] task in
                guard let self else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.dispatchMaintenanceTask(task)
            }
        #endif
    }

    // MARK: - Scheduling

    /// Computes and submits the next capability-gated `BGAppRefreshTaskRequest` (`app.goke.ios.refresh`),
    /// or cancels pending requests when no active capability requires background wakeups.
    @discardableResult
    func scheduleNextRefresh(
        snapshot: AppSnapshot? = nil,
        settings: AppSettings? = nil,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) async -> BackgroundRefreshPlan? {
        let resolvedSnapshot: AppSnapshot
        if let snapshot {
            resolvedSnapshot = snapshot
        } else {
            resolvedSnapshot = await repository.snapshot
        }
        let resolvedSettings = settings ?? appGroup.readAppSettings(fallback: .default)
        let capabilities = await resolveCapabilities(
            snapshot: resolvedSnapshot,
            settings: resolvedSettings,
            now: now,
            timeZone: timeZone
        )

        let perf = GokePerformancePolicy.current()
        let isConstrained = perf.isLowPowerModeEnabled || perf.isThermallyThrottled
        let failures = consecutiveFailures()

        guard
            let plan = BackgroundRefreshPlanner.nextRefreshDate(
                snapshot: resolvedSnapshot,
                now: now,
                capabilities: capabilities,
                timeZone: timeZone,
                policy: policy,
                isLowPowerOrThrottled: isConstrained,
                consecutiveFailures: failures
            )
        else {
            #if canImport(BackgroundTasks) && os(iOS)
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshTaskIdentifier)
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.legacyRemindersTaskIdentifier)
            #endif
            lastSubmitDenied = false
            return nil
        }

        #if canImport(BackgroundTasks) && os(iOS)
            let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskIdentifier)
            request.earliestBeginDate = plan.earliestBeginDate
            do {
                try BGTaskScheduler.shared.submit(request)
                lastSubmitDenied = false
            } catch let bgError as BGTaskScheduler.Error
                where bgError.code == .unavailable || bgError.code == .notPermitted
            {
                lastSubmitDenied = true
                // Expected when Background App Refresh is disabled, Low Power Mode is active,
                // or the app is sideloaded without matching BGTask entitlements.
            } catch {
                await errorLog.record(
                    source: "BackgroundRefreshOrchestrator.scheduleNextRefresh",
                    error: error
                )
            }
        #endif

        return plan
    }

    /// Schedules the daily charging/idle `BGProcessingTask` (`app.goke.ios.maintenance`)
    /// when auto-backup or EventKit course sync is active and at least 20 hours have elapsed
    /// since the last run (or when `force == true`). Cancels pending requests when neither is active.
    func scheduleMaintenanceIfNeeded(
        settings: AppSettings? = nil,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        force: Bool = false
    ) async {
        let resolvedSettings = settings ?? appGroup.readAppSettings(fallback: .default)
        let capabilities = await resolveMaintenanceCapabilities(settings: resolvedSettings)

        guard capabilities.hasAnyActive else {
            #if canImport(BackgroundTasks) && os(iOS)
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.maintenanceTaskIdentifier)
            #endif
            lastSubmitDenied = false
            return
        }

        #if canImport(BackgroundTasks) && os(iOS)
            let lastMillis = appGroup.userDefaults.object(forKey: Self.lastMaintenanceAtMillisKey) as? Int64 ?? 0
            let lastMaintenanceAt: Date? =
                lastMillis > 0 ? Date(timeIntervalSince1970: TimeInterval(lastMillis) / 1000.0) : nil

            guard
                let earliestBeginDate = BackgroundRefreshPlanner.nextMaintenanceDate(
                    now: now,
                    lastMaintenanceAt: lastMaintenanceAt,
                    capabilities: capabilities,
                    timeZone: timeZone,
                    minIntervalSeconds: Self.maintenanceMinIntervalSeconds,
                    force: force
                )
            else {
                return
            }

            let request = BGProcessingTaskRequest(identifier: Self.maintenanceTaskIdentifier)
            request.requiresExternalPower = true
            request.requiresNetworkConnectivity = false
            request.earliestBeginDate = earliestBeginDate
            do {
                try BGTaskScheduler.shared.submit(request)
                lastSubmitDenied = false
            } catch let bgError as BGTaskScheduler.Error
                where bgError.code == .unavailable || bgError.code == .notPermitted
            {
                lastSubmitDenied = true
                // Expected when Background App Refresh is disabled, Low Power Mode is active,
                // or the app is sideloaded without matching BGTask entitlements.
            } catch {
                await errorLog.record(
                    source: "BackgroundRefreshOrchestrator.scheduleMaintenance",
                    error: error
                )
            }
        #endif
    }

    // MARK: - Task Handlers

    /// Executes the capability-gated background refresh pipeline:
    /// loads fresh snapshot, updates active Live Activity in-place (no `Activity.request()`),
    /// reschedules rolling notifications when reminders are enabled, syncs schedule widgets when installed,
    /// checks post-exam grades when eligible, and schedules or cancels the next wake.
    func handleBackgroundRefresh() async -> Bool {
        do {
            if Task.isCancelled { return false }

            let loaded = try await repository.load()
            let live = loaded.live()
            let settings = appGroup.readAppSettings(fallback: .default)
            let now = Date()
            let capabilities = await resolveCapabilities(
                snapshot: live,
                settings: settings,
                now: now,
                timeZone: .current
            )

            guard capabilities.hasAnyActive else {
                resetConsecutiveFailures()
                _ = await scheduleNextRefresh(snapshot: live, settings: settings, now: now)
                return true
            }

            if Task.isCancelled { return false }
            if capabilities.hasActiveLiveActivity {
                await liveActivityManager.sync(
                    snapshot: live,
                    allowStartNew: false
                )
            }

            if Task.isCancelled { return false }
            if capabilities.remindersEnabled {
                _ = await reminderScheduler.reschedule(
                    snapshot: live,
                    settings: settings,
                    force: false
                )
            }

            if Task.isCancelled { return false }
            if capabilities.needsWidgetMidnightRollover {
                ExamAutoDeferralSync.sync(
                    snapshot: live,
                    settings: settings,
                    source: .background,
                    container: appGroup
                )
                _ = try? WidgetReloadCoordinator.shared.syncIfChanged(
                    snapshot: live,
                    settings: settings,
                    kinds: GokeWidgetKind.allScheduleKinds,
                    source: .background,
                    container: appGroup
                )
            }

            if !Task.isCancelled && capabilities.needsGradeCheck {
                _ = await gradeCheckScheduler.checkIfDue(
                    snapshot: live,
                    settings: settings,
                    jxfwClient: resolvedJxfwClient()
                )
            }

            let perf = GokePerformancePolicy.current()
            if !Task.isCancelled, !perf.isLowPowerModeEnabled, !perf.isThermallyThrottled {
                let webDavSynced = await WebDavSyncManager.runBackgroundSync(
                    repository: repository,
                    keychain: keychain,
                    appGroup: appGroup,
                    errorLog: errorLog
                )
                if !webDavSynced {
                    await errorLog.record(
                        source: "BackgroundRefreshOrchestrator.WebDavSync",
                        summary: "Background WebDAV sync did not complete",
                        detail: "taskCancelled=\(Task.isCancelled)"
                    )
                }
            }

            if !Task.isCancelled, let subs = calendarSubscriptions {
                let perf = GokePerformancePolicy.current()
                if !perf.isThermallyThrottled {
                    _ = await subs.refreshAll(
                        dueOnly: true,
                        isLowPowerMode: perf.isLowPowerModeEnabled
                    )
                    await subs.flushPendingPersist()
                }
            }

            resetConsecutiveFailures()
            recordLastRefresh()
            _ = await scheduleNextRefresh(snapshot: live, settings: settings)
            return true
        } catch {
            incrementConsecutiveFailures()
            await errorLog.record(
                source: "BackgroundRefreshOrchestrator.handleBackgroundRefresh",
                error: error
            )
            _ = await scheduleNextRefresh()
            return false
        }
    }

    /// Opportunistic foreground scene-active post-exam grade check.
    /// Zero-network when disabled, throttled (< 12h), unauthenticated, or when no finished exam is pending grades.
    @discardableResult
    func checkGradesOpportunisticallyIfDue(
        snapshot: AppSnapshot,
        settings: AppSettings,
        jxfwClient: (any JxfwAdapterClient)? = nil
    ) async -> JxfwGradeCheckOutcome {
        guard settings.autoGradeCheckEnabled else { return .skippedDisabled }
        return await gradeCheckScheduler.checkIfDue(
            snapshot: snapshot,
            settings: settings,
            jxfwClient: jxfwClient ?? resolvedJxfwClient()
        )
    }

    /// Executes heavy maintenance while charging/idle: daily auto-backup, launch cache flush,
    /// and optional EventKit course calendar reconciliation.
    /// Exits early and cancels pending requests before loading SQLite when no capability is active.
    func handleMaintenance() async -> Bool {
        do {
            if Task.isCancelled { return false }

            let settings = appGroup.readAppSettings(fallback: .default)
            let capabilities = await resolveMaintenanceCapabilities(settings: settings)
            guard capabilities.hasAnyActive else {
                await scheduleMaintenanceIfNeeded(settings: settings)
                return true
            }

            if Task.isCancelled { return false }
            let loaded = try await repository.load()
            let live = loaded.live()

            if Task.isCancelled { return false }
            if capabilities.autoBackupEnabled {
                Self.writeDailyAutoBackupIfNeeded(
                    snapshot: loaded,
                    keepCount: settings.backupKeep,
                    backupsDirectory: appGroup.backupsDirectoryURL
                )
            }

            if Task.isCancelled { return false }
            await repository.flushLaunchCacheNow()

            if Task.isCancelled { return false }
            if capabilities.eventKitCourseSyncEnabled {
                await exportEventKitCourses(snapshot: loaded, live: live)
            }

            recordLastMaintenance()
            await scheduleMaintenanceIfNeeded(settings: settings, force: true)
            return true
        } catch {
            await errorLog.record(
                source: "BackgroundRefreshOrchestrator.handleMaintenance",
                error: error
            )
            return false
        }
    }

    // MARK: - Internal Dispatch & Atomic Single-Completion Guard

    #if canImport(BackgroundTasks) && os(iOS)
        private nonisolated func dispatchAppRefreshTask(_ task: BGTask) {
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let completion = AtomicBGTaskCompletion(task: refreshTask)
            let work = Task { [weak self] () -> Bool in
                guard let self else { return false }
                return await self.handleBackgroundRefresh()
            }
            refreshTask.expirationHandler = {
                work.cancel()
                completion.complete(success: false)
            }
            Task {
                let success = await work.value
                completion.complete(success: success)
            }
        }

        private nonisolated func dispatchHotWaterArrearsTask(_ task: BGTask) {
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let completion = AtomicBGTaskCompletion(task: refreshTask)
            let repo = self.repository
            let group = self.appGroup
            let work = Task { @MainActor () -> Bool in
                let client = HotWaterClient.shared
                if Task.isCancelled {
                    if client.store.readConfig().arrearsTodoEnabled {
                        HotWaterArrearsScheduler.scheduleNextRefresh(enabled: true, store: client.store)
                    }
                    return false
                }
                await client.ensureHydrated()
                let snap = client.state
                guard snap.isBound, snap.config.arrearsTodoEnabled else {
                    HotWaterArrearsScheduler.scheduleNextRefresh(enabled: false, store: client.store)
                    return true
                }
                if Task.isCancelled {
                    HotWaterArrearsScheduler.scheduleNextRefresh(enabled: true, store: client.store)
                    return false
                }
                let res = await client.refreshStatusAndCheckArrears(probeBle: false, repository: repo)
                let latest = client.state
                HotWaterArrearsScheduler.scheduleNextRefresh(
                    enabled: latest.isBound && latest.config.arrearsTodoEnabled,
                    store: client.store
                )
                if res.ok {
                    _ = WidgetReloadCoordinator.shared.syncHotWaterIfChanged(
                        HotWaterWidgetSnapshot(from: latest),
                        source: .background
                    )
                }
                return res.ok || res.errorCode != .networkError
            }
            refreshTask.expirationHandler = {
                work.cancel()
                let store = HotWaterStore(appGroup: group)
                if store.readConfig().arrearsTodoEnabled {
                    HotWaterArrearsScheduler.scheduleNextRefresh(enabled: true, store: store)
                }
                completion.complete(success: false)
            }
            Task {
                let success = await work.value
                completion.complete(success: success)
            }
        }

        private nonisolated func dispatchMaintenanceTask(_ task: BGTask) {
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let completion = AtomicBGTaskCompletion(task: processingTask)
            let work = Task { [weak self] () -> Bool in
                guard let self else { return false }
                return await self.handleMaintenance()
            }
            processingTask.expirationHandler = {
                work.cancel()
                completion.complete(success: false)
            }
            Task {
                let success = await work.value
                completion.complete(success: success)
            }
        }
    #endif

    // MARK: - Helpers

    private func resolveCapabilities(
        snapshot: AppSnapshot,
        settings: AppSettings,
        now: Date,
        timeZone: TimeZone
    ) async -> BackgroundRefreshCapabilities {
        let hasActiveLiveActivity = await liveActivityManager.hasActiveActivity()
        let remindersEnabled = settings.hasAnyReminderEnabled
        let needsWidgetMidnightRollover = await WidgetReloadCoordinator.shared.hasActiveScheduleWidgets()
        let needsGradeCheck: Bool
        if settings.autoGradeCheckEnabled {
            needsGradeCheck = await gradeCheckScheduler.hasEligiblePendingExams(
                snapshot: snapshot,
                settings: settings,
                jxfwClient: resolvedJxfwClient(),
                now: now,
                timeZone: timeZone
            )
        } else {
            needsGradeCheck = false
        }
        return BackgroundRefreshCapabilities(
            hasActiveLiveActivity: hasActiveLiveActivity,
            remindersEnabled: remindersEnabled,
            needsWidgetMidnightRollover: needsWidgetMidnightRollover,
            needsGradeCheck: needsGradeCheck
        )
    }

    private func consecutiveFailures() -> Int {
        max(0, appGroup.userDefaults.integer(forKey: Self.consecutiveFailuresKey))
    }

    private func incrementConsecutiveFailures() {
        let next = consecutiveFailures() + 1
        appGroup.userDefaults.set(next, forKey: Self.consecutiveFailuresKey)
    }

    private func resetConsecutiveFailures() {
        appGroup.userDefaults.set(0, forKey: Self.consecutiveFailuresKey)
    }

    private func recordLastRefresh(now: Date = Date()) {
        appGroup.userDefaults.set(Int64(now.timeIntervalSince1970 * 1000), forKey: Self.lastRefreshAtMillisKey)
    }

    private func recordLastMaintenance(now: Date = Date()) {
        appGroup.userDefaults.set(Int64(now.timeIntervalSince1970 * 1000), forKey: Self.lastMaintenanceAtMillisKey)
    }

    private func resolveMaintenanceCapabilities(
        settings: AppSettings
    ) async -> BackgroundMaintenanceCapabilities {
        let eventKitCourseSyncEnabled = await isEventKitCourseSyncActive()
        return BackgroundMaintenanceCapabilities(
            autoBackupEnabled: settings.autoBackup,
            eventKitCourseSyncEnabled: eventKitCourseSyncEnabled
        )
    }

    private func isEventKitCourseSyncActive() async -> Bool {
        let defaults = appGroup.userDefaults
        guard EventKitSyncEligibility.isSyncEnabled(in: defaults) else { return false }

        let auth = await eventKitBridge.authorizationStatus()
        guard EventKitSyncEligibility.isEligible(isSyncEnabled: true, hasFullAccess: auth == .fullAccess) else {
            return false
        }

        if defaults.bool(forKey: EventKitSyncStorageKeys.exportCourses) {
            return true
        }
        let links = await eventKitBridge.loadLinks()
        return links.contains { key, link in
            link.kind == .course || key.hasPrefix("course:")
        }
    }

    private func exportEventKitCourses(snapshot: AppSnapshot, live: AppSnapshot) async {
        let targetId = appGroup.userDefaults.string(forKey: EventKitSyncStorageKeys.targetCalendarId)
        _ = try? await eventKitBridge.exportCourses(
            snapshot: snapshot,
            semester: live.currentSemester,
            toCalendarId: targetId
        )
    }

    private static func writeDailyAutoBackupIfNeeded(
        snapshot: AppSnapshot,
        keepCount: Int,
        backupsDirectory: URL
    ) {
        let fm = FileManager.default
        try? fm.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)

        let today = LocalDate.today().description
        let targetURL = backupsDirectory.appendingPathComponent("goke-backup-\(today).json", isDirectory: false)
        if !fm.fileExists(atPath: targetURL.path) {
            let bundle = ExportBundle(
                exportedAt: Int64(Date().timeIntervalSince1970 * 1000),
                snapshot: snapshot
            )
            if let encoded = try? BackupCodec.encode(bundle, pretty: true),
                let data = encoded.data(using: .utf8)
            {
                try? data.write(to: targetURL, options: .atomic)
            }
        }

        let limit = max(1, keepCount)
        guard
            let entries = try? fm.contentsOfDirectory(
                at: backupsDirectory,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return
        }
        let backups =
            entries
            .filter { $0.lastPathComponent.hasPrefix("goke-backup-") && $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        if backups.count > limit {
            for stale in backups.dropFirst(limit) {
                try? fm.removeItem(at: stale)
            }
        }
    }
}

#if canImport(BackgroundTasks) && os(iOS)
    /// Single-completion guard guaranteeing `BGTask.setTaskCompleted(success:)` is invoked
    /// at most once even if `expirationHandler` races with normal async completion.
    private final class AtomicBGTaskCompletion: @unchecked Sendable {
        private let task: BGTask
        private let completed = OSAllocatedUnfairLock(initialState: false)

        init(task: BGTask) {
            self.task = task
        }

        func complete(success: Bool) {
            let shouldComplete = completed.withLock { alreadyCompleted -> Bool in
                if alreadyCompleted { return false }
                alreadyCompleted = true
                return true
            }
            if shouldComplete {
                task.setTaskCompleted(success: success)
            }
        }
    }
#endif
