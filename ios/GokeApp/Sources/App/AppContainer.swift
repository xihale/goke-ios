import Foundation
import GokeAdapterLoader
import GokeCore
import Observation
import GokeShared
#if canImport(UIKit)
    import UIKit
#endif
#if canImport(UserNotifications)
    import UserNotifications
#endif

// MARK: - AppContainer

/// Root `@MainActor @Observable` dependency and lifecycle container for `GokeApp`.
///
/// Mirrors Android's ViewModel-free `LocalApp` architecture: holds the single `RepositoryActor`,
/// `AppSnapshot`, platform bridges, campus clients, `AppRouter`, and `ActionDispatcher`.
@MainActor
@Observable
public final class AppContainer {
    private static let examSelfHealVersionKey = "goke_exam_self_heal_v1"
    private static let erkeAccountKey: KeychainKey = .custom("campus.erke.account")
    private static let erkePasswordKey: KeychainKey = .custom("campus.erke.password")
    private static let erkeTokenKey: KeychainKey = .custom("campus.erke.token")
    private static let repairAccountKey: KeychainKey = .custom("campus.repair.account")
    private static let repairPasswordKey: KeychainKey = .custom("campus.repair.password")

    @ObservationIgnored let appGroup: AppGroupContainer
    @ObservationIgnored let settingsStore: AppSettingsStore
    @ObservationIgnored let keychain: KeychainStore
    @ObservationIgnored let repository: RepositoryActor
    @ObservationIgnored let campusAdapterFactory: any CampusAdapterFactory = CampusAdapterLoader.makeFactory()
    @ObservationIgnored lazy var jxfwClient: any JxfwAdapterClient = campusAdapterFactory.makeJxfwClient()
    @ObservationIgnored lazy var tzcsClient: any TzcsAdapterClient = campusAdapterFactory.makeTzcsClient()
    @ObservationIgnored lazy var jwcwxClient: any JwcwxAdapterClient = campusAdapterFactory.makeJwcwxClient()
    @ObservationIgnored lazy var workStudyClient: any WorkStudyAdapterClient =
        campusAdapterFactory.makeWorkStudyClient()
    @ObservationIgnored lazy var erkeClient: any ErkeAdapter = campusAdapterFactory.makeErkeClient()
    @ObservationIgnored lazy var repairClient: any RepairAdapter = campusAdapterFactory.makeRepairClient()
    @ObservationIgnored let eventKitBridge: EventKitBridge
    @ObservationIgnored let webDavSync: WebDavSyncManager
    @ObservationIgnored let calendarSubscriptions: CalendarSubscriptionManager
    @ObservationIgnored let reminderScheduler: ReminderScheduler
    @ObservationIgnored let liveActivityManager: LiveActivityManager
    @ObservationIgnored let backgroundOrchestrator: BackgroundRefreshOrchestrator
    @ObservationIgnored let intentBridge: GokeIntentBridge
    @ObservationIgnored let errorLog: GokeErrorLog
    @ObservationIgnored let portalReachability = PortalReachabilityService()
    @ObservationIgnored let telemetryClient: TelemetryClient
    @ObservationIgnored let router: AppRouter
    @ObservationIgnored let actions: ActionDispatcher
    @ObservationIgnored let focusTimer = FocusTimerManager()
    @ObservationIgnored let examScheduleCache = ExamScheduleCacheBox()

    private(set) var snapshot: AppSnapshot = AppSnapshot()
    private(set) var snapshotRevision: UInt64 = 0
    /// Monotonic revision that increments ONLY when Timetable-relevant records change
    /// (`LaunchTimetableCache.contentEquals` diff), preventing Frame-1 Timetable re-renders
    /// when background SQLite hydration matches the seeded launch cache.
    private(set) var timetableRevision: UInt64 = 0
    /// Monotonic revision that increments ONLY when exam-relevant records change
    /// (semesters, exam courses, course exceptions, exam events, or exam tasks).
    private(set) var examRevision: UInt64 = 0
    private(set) var liveSnapshot: AppSnapshot = AppSnapshot()
    private(set) var deletedRecordCount: Int = 0
    /// `false` until full SQLite `loadWithDerived()` finishes during `bootstrap()`.
    private(set) var isHydrated: Bool = false
    /// `true` when `init()` synchronously seeded `snapshot` / `liveSnapshot` from the binary-plist launch cache.
    private(set) var hasLaunchCache: Bool = false
    private(set) var isBootstrapped: Bool = false
    private(set) var isBootstrapping: Bool = false
    private(set) var bootstrapError: String?
    private(set) var isForegroundRefreshing: Bool = false
    private(set) var recentErrors: [GokeErrorEntry] = []

    /// Pre-resolved clamped current week (`1...totalWeeks`) from the seeded or hydrated active semester,
    /// allowing `TimetableView` to land directly on the active week on Frame 1 with zero Week-1 jump.
    var initialTimetableWeek: Int {
        guard let sem = liveSnapshot.currentSemester else { return 1 }
        let total = max(1, sem.totalWeeks)
        let current = SemesterCalendar(semester: sem).weekOf(.today())
        return max(1, min(total, current))
    }

    @ObservationIgnored private let isInMemory: Bool
    @ObservationIgnored private var hasAppliedSnapshot: Bool = false
    @ObservationIgnored private var lastObservedUndoneOpId: String?
    @ObservationIgnored private var lastTimetablePayload: LaunchTimetableCache?
    @ObservationIgnored private var hasEnteredBackground: Bool = false
    @ObservationIgnored private var lastKnownExternalMutationMillis: Int64 = 0
    @ObservationIgnored private var isRootViewMounted: Bool = false
    @ObservationIgnored private var pendingQuickSnoozePayload: QuickSnoozePayload?
    @ObservationIgnored private nonisolated(unsafe) var snapshotStreamTask: Task<Void, Never>?
    @ObservationIgnored private let eventKitObserverController = EventKitObserverController()
    @ObservationIgnored private nonisolated(unsafe) var calendarCourseSyncTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var deferredStartupTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var deferredForegroundTask: Task<Void, Never>?

    #if canImport(UserNotifications)
        @ObservationIgnored private var notificationDelegate: ReminderNotificationDelegate?
    #endif

    #if canImport(UIKit)
        private final class BackgroundTaskToken: @unchecked Sendable {
            private let lock = NSLock()
            private var id: UIBackgroundTaskIdentifier = .invalid

            func set(_ newId: UIBackgroundTaskIdentifier) {
                lock.lock()
                id = newId
                lock.unlock()
            }

            @MainActor
            func end() {
                lock.lock()
                let toEnd = id
                id = .invalid
                lock.unlock()
                guard toEnd != .invalid else { return }
                UIApplication.shared.endBackgroundTask(toEnd)
            }
        }
    #endif

    init(
        inMemory: Bool = false,
        appGroup: AppGroupContainer = .shared,
        keychain: KeychainStore = .shared,
        settingsStore: AppSettingsStore? = nil,
        eventKitBridge: EventKitBridge? = nil,
        reminderScheduler: ReminderScheduler = .shared,
        liveActivityManager: LiveActivityManager = .shared,
        intentBridge: GokeIntentBridge = .shared,
        errorLog: GokeErrorLog = .shared,
        router: AppRouter = AppRouter()
    ) {
        self.isInMemory = inMemory
        self.appGroup = appGroup
        self.keychain = keychain
        let resolvedSettings = settingsStore ?? AppSettingsStore(container: appGroup)
        self.settingsStore = resolvedSettings
        GokeFeedback.isEnabledProvider = { [weak resolvedSettings] in
            resolvedSettings?.settings.hapticFeedback ?? true
        }
        GokeFeedback.isSoundEnabledProvider = { [weak resolvedSettings] in
            resolvedSettings?.settings.soundFeedback ?? true
        }
        self.eventKitBridge = eventKitBridge ?? EventKitBridge(container: appGroup)
        let subscriptionStore: CalendarSubscriptionStore? =
            inMemory
            ? nil
            : CalendarSubscriptionStore(
                fileURL: appGroup.rootURL.appendingPathComponent("calendar_subscriptions.json", isDirectory: false)
            )
        let subscriptionManager = CalendarSubscriptionManager(store: subscriptionStore)
        self.calendarSubscriptions = subscriptionManager
        self.reminderScheduler = reminderScheduler
        self.liveActivityManager = liveActivityManager
        self.intentBridge = intentBridge
        self.errorLog = errorLog
        self.telemetryClient = TelemetryClient(environment: Self.makeTelemetryEnvironment())
        self.router = router

        // Zero synchronous SQLite WAL open, CREATE TABLE, or directory-creation I/O on @MainActor:
        // SQLiteStore(lazyPath:) opens lazily inside RepositoryActor off the main thread.
        let dbPath =
            inMemory
            ? ":memory:"
            : appGroup.rootURL.appendingPathComponent("goke.db", isDirectory: false).path
        let sqliteStore = SQLiteStore(lazyPath: dbPath)
        let launchCacheURL: URL? = inMemory ? nil : appGroup.launchTimetableCacheFileURL

        let repo = RepositoryActor(store: sqliteStore, launchCacheURL: launchCacheURL)
        self.repository = repo
        self.webDavSync = WebDavSyncManager(
            repository: repo,
            keychain: keychain,
            appGroup: appGroup,
            errorLog: errorLog
        )
        self.backgroundOrchestrator = BackgroundRefreshOrchestrator(
            repository: repo,
            keychain: keychain,
            appGroup: appGroup,
            reminderScheduler: reminderScheduler,
            liveActivityManager: liveActivityManager,
            eventKitBridge: self.eventKitBridge,
            calendarSubscriptions: subscriptionManager,
            errorLog: errorLog
        )

        // Seed Frame-1 Timetable state synchronously from the compact binary-plist cache (~1-3ms).
        if !inMemory,
            let cachedPayload = appGroup.readLaunchTimetableCache(),
            cachedPayload.activeSemester != nil
        {
            let seeded = cachedPayload.toPartialSnapshot()
            self.snapshot = seeded
            self.liveSnapshot = seeded
            self.deletedRecordCount = 0
            self.hasLaunchCache = true
            self.lastTimetablePayload = cachedPayload
        }

        let dispatcher = ActionDispatcher(
            repository: repo,
            settingsStore: resolvedSettings,
            appGroup: appGroup,
            reminderScheduler: reminderScheduler,
            liveActivityManager: liveActivityManager
        )
        self.actions = dispatcher
        self.focusTimer.attach(actions: dispatcher)

        dispatcher.onSyncRequested = { [weak self] in
            self?.webDavSync.scheduleDebouncedSync()
        }

        self.webDavSync.onRemoteApplied = { [weak self] snap in
            guard let self else { return }
            self.applySnapshot(snap)
            self.actions.refreshSideEffects(snapshot: self.liveSnapshot, triggerSync: false)
        }

        dispatcher.onSnapshotChanged = { [weak self] snap in
            guard let self else { return }
            let hadSnapshot = self.hasAppliedSnapshot
            let previousLive = self.liveSnapshot
            let previousDeletedCount = self.deletedRecordCount
            self.applySnapshot(snap)
            guard hadSnapshot else { return }
            let nextLive = self.liveSnapshot
            let nextDeletedCount = self.deletedRecordCount
            if previousLive.courses != nextLive.courses
                || previousLive.exceptions != nextLive.exceptions
                || previousLive.semesters != nextLive.semesters
            {
                self.scheduleCourseCalendarSync()
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let undoneId = self.actions.lastUndoneOpId
                let isUndo = undoneId != nil && undoneId != self.lastObservedUndoneOpId
                self.lastObservedUndoneOpId = undoneId
                self.emitMutationFeedback(
                    previousLive: previousLive,
                    previousDeletedCount: previousDeletedCount,
                    nextLive: nextLive,
                    nextDeletedCount: nextDeletedCount,
                    isUndo: isUndo
                )
            }
        }
    }

    deinit {
        snapshotStreamTask?.cancel()
        calendarCourseSyncTask?.cancel()
        deferredStartupTask?.cancel()
        deferredForegroundTask?.cancel()
    }

    /// Creates an isolated in-memory `AppContainer` suitable for SwiftUI `#Preview` and unit tests.
    static func preview() -> AppContainer {
        AppContainer(inMemory: true)
    }

    /// Returns the cached `ExamScheduleState` for the current `liveSnapshot`, reusing Stage 1 raw
    /// extraction and Stage 2 status classification across `TodayView`, `MeView`, and `ExamsView`.
    func examSchedule(
        now: LocalDateTime,
        grades: [JxfwGrade] = [],
        manualDeferredKeys: Set<String>? = nil,
        dismissedAutoDeferredKeys: Set<String>? = nil,
        semesterId: String? = nil,
        fallbackBadge: String = "考试"
    ) -> ExamScheduleState {
        let settings = settingsStore.settings
        return examScheduleCache.schedule(
            snapshot: liveSnapshot,
            examRevision: examRevision,
            now: now,
            grades: grades,
            manualDeferredKeys: manualDeferredKeys ?? settings.deferredExamKeys,
            dismissedAutoDeferredKeys: dismissedAutoDeferredKeys ?? settings.dismissedAutoDeferredExamKeys,
            semesterId: semesterId,
            fallbackBadge: fallbackBadge
        )
    }

    /// Single-entry snapshot publisher updating `snapshot`, cached `liveSnapshot`, `deletedRecordCount`,
    /// monotonic `snapshotRevision`, Timetable-scoped `timetableRevision`, and exam-scoped `examRevision`
    /// while deduplicating identical assignments and keeping Frame-1 Timetable stable when initial hydration
    /// matches the launch cache.
    @discardableResult
    private func applySnapshot(
        _ next: AppSnapshot,
        precomputedLive: AppSnapshot? = nil,
        precomputedDeletedCount: Int? = nil,
        precomputedTimetablePayload: LaunchTimetableCache? = nil
    ) -> Bool {
        if hasAppliedSnapshot, next == snapshot {
            return false
        }
        let nextLive = precomputedLive ?? next.live()
        let nextDeletedCount = precomputedDeletedCount ?? next.deletedRecordCount

        let timetableChanged: Bool
        if !isHydrated, let prevPayload = lastTimetablePayload {
            let nextPayload = precomputedTimetablePayload ?? LaunchTimetableCache.buildPayload(from: nextLive)
            timetableChanged = !prevPayload.contentEquals(nextPayload)
            lastTimetablePayload = nextPayload
        } else {
            timetableChanged = Self.hasFullTimetableChange(from: liveSnapshot, to: nextLive)
            lastTimetablePayload = nil
        }

        let examChanged = ExamSchedule.hasExamRelevantChange(from: liveSnapshot, to: nextLive)

        hasAppliedSnapshot = true
        snapshot = next
        if liveSnapshot != nextLive {
            liveSnapshot = nextLive
        }
        if deletedRecordCount != nextDeletedCount {
            deletedRecordCount = nextDeletedCount
        }
        snapshotRevision &+= 1
        if timetableChanged {
            timetableRevision &+= 1
        }
        if examChanged {
            examRevision &+= 1
        }
        return true
    }

    private func emitMutationFeedback(
        previousLive: AppSnapshot,
        previousDeletedCount: Int,
        nextLive: AppSnapshot,
        nextDeletedCount: Int,
        isUndo: Bool
    ) {
        if isUndo {
            GokeFeedback.play(.undo)
            return
        }
        let prevTasksById = Dictionary(
            previousLive.tasks.map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        var newlyCompletedIds = Set<String>()
        var hasUncheckedTask = false
        for task in nextLive.tasks {
            if let prev = prevTasksById[task.id] {
                if !prev.done && task.done {
                    newlyCompletedIds.insert(task.id)
                } else if prev.done && !task.done {
                    hasUncheckedTask = true
                }
            }
        }
        if !newlyCompletedIds.isEmpty {
            if newlyCompletedIds.count >= 2
                || GokeFeedback.isClearingTodayTasks(snapshot: previousLive, completingIds: newlyCompletedIds)
            {
                GokeFeedback.play(.celebrate)
            } else {
                GokeFeedback.play(.taskComplete)
            }
        } else if hasUncheckedTask {
            GokeFeedback.play(.softTick)
        } else if nextDeletedCount > previousDeletedCount {
            GokeFeedback.play(.delete)
        } else if previousLive != nextLive {
            GokeFeedback.play(.success)
        }
    }

    /// Compares all Timetable-relevant records across all dates (not clipped to `today ± 14d`)
    /// so edits/additions/deletions/undos in distant weeks always invalidate `TimetableView` caches.
    private static func hasFullTimetableChange(from prev: AppSnapshot, to next: AppSnapshot) -> Bool {
        if prev.semesters != next.semesters
            || prev.courses != next.courses
            || prev.exceptions != next.exceptions
            || prev.lists != next.lists
        {
            return true
        }
        let prevTimedEvents = prev.events.filter { !$0.allDay }
        let nextTimedEvents = next.events.filter { !$0.allDay }
        if prevTimedEvents != nextTimedEvents {
            return true
        }
        let prevBlockTasks = prev.tasks.filter {
            $0.parentId == nil && $0.blockStart != nil && !TimetableLayout.isParcelTask($0)
        }
        let nextBlockTasks = next.tasks.filter {
            $0.parentId == nil && $0.blockStart != nil && !TimetableLayout.isParcelTask($0)
        }
        return prevBlockTasks != nextBlockTasks
    }

    /// Loads the full SQLite snapshot plus derived `liveSnapshot`, `deletedRecordCount`, and
    /// `LaunchTimetableCache` payload entirely off `@MainActor`.
    private nonisolated static func loadDerivedWithTimetablePayload(
        from repository: RepositoryActor
    ) async throws -> (
        snapshot: AppSnapshot,
        live: AppSnapshot,
        deletedRecordCount: Int,
        timetablePayload: LaunchTimetableCache
    ) {
        let derived = try await repository.loadWithDerived()
        let payload = LaunchTimetableCache.buildPayload(from: derived.live)
        return (derived.snapshot, derived.live, derived.deletedRecordCount, payload)
    }

    // MARK: - Lifecycle Bootstrap & Foreground/Background Hooks

    /// Performs one-time launch hydration: opens SQLite & decodes full state off `@MainActor` without
    /// blocking Frame-1 Timetable rendering, then defers all non-essential startup services (notifications,
    /// opt-in EventKit observer lifecycle check, one-time exam self-heal, widgets, cloud sync, debug bridge,
    /// hot-water arrears) past first frame (~350ms at `.utility` priority).
    func bootstrap() async {
        guard !isBootstrapped, !isBootstrapping else { return }
        isBootstrapping = true
        defer { isBootstrapping = false }

        var loadedSnapshot: AppSnapshot?
        let repo = self.repository
        do {
            let loaded = try await Task.detached(priority: .userInitiated) {
                try await Self.loadDerivedWithTimetablePayload(from: repo)
            }.value
            loadedSnapshot = loaded.snapshot
            applySnapshot(
                loaded.snapshot,
                precomputedLive: loaded.live,
                precomputedDeletedCount: loaded.deletedRecordCount,
                precomputedTimetablePayload: loaded.timetablePayload
            )
            bootstrapError = nil
            isHydrated = true
        } catch {
            bootstrapError = error.localizedDescription
            await errorLog.record(source: "Bootstrap.Load", error: error)
            await refreshErrorLog()
        }

        lastKnownExternalMutationMillis = appGroup.externalMutationMillis()
        consumePendingControlDeepLink()
        router.consumePendingIntentTab(from: intentBridge)
        isBootstrapped = true
        startSnapshotStream()

        let initialSnapshot = loadedSnapshot
        deferredStartupTask?.cancel()
        deferredStartupTask = Task(priority: .utility) { @MainActor [weak self] in
            // Let Frame-1 Timetable finish compositing and accept initial taps/swipes at 60/120fps
            // before running non-essential startup services.
            do {
                try await Task.sleep(for: .milliseconds(350))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }

            #if DEBUG && canImport(UIKit)
                UIApplication.shared.isIdleTimerDisabled = true
                DebugBridgeServer.shared.start(router: self.router, container: self)
            #endif

            await self.reminderScheduler.registerCategories()
            guard !Task.isCancelled else { return }

            self.router.startObservingIntentBridge(self.intentBridge)
            await self.refreshEventKitObserverLifecycle()
            guard !Task.isCancelled else { return }

            if let initialSnapshot {
                await self.runStartupExamSelfHealIfNeeded(loaded: initialSnapshot)
            }
            if let initErr = self.bootstrapError {
                await self.errorLog.record(source: "Bootstrap.SQLite", summary: initErr)
            }
            await self.refreshErrorLog()
            guard !Task.isCancelled else { return }

            if self.isHydrated {
                self.actions.refreshSideEffects(snapshot: self.liveSnapshot, triggerSync: false)
                await self.webDavSync.hydrateCredentialFlags()
                if self.webDavSync.preferences.enabled && self.webDavSync.preferences.autoSync {
                    _ = await self.webDavSync.syncNow(manual: false)
                }
            }
            await self.syncHotWaterWidgetSnapshotIfBound()
            await self.checkHotWaterArrearsIfBound()
            await self.maybePingTelemetryDaily()
        }
    }

    /// Retries database bootstrap on demand after a startup load failure.
    /// Guards against concurrent invocations while a bootstrap attempt is already in flight.
    func retryBootstrap() async {
        guard !isBootstrapping else { return }
        isBootstrapped = false
        bootstrapError = nil
        await bootstrap()
    }

    /// Refreshes local database, settings, intents, widgets, reminders, and Live Activity
    /// when returning to foreground from `.background`. Skips cold-launch duplicate reload and transient `.inactive` wakes.
    func handleForegroundRefresh() async {
        guard isBootstrapped, !isBootstrapping, !isForegroundRefreshing else { return }
        let latestExternalMutation = appGroup.externalMutationMillis()
        let hasExternalMutation = latestExternalMutation > lastKnownExternalMutationMillis
        guard hasEnteredBackground || hasExternalMutation else {
            router.consumePendingIntentTab(from: intentBridge)
            consumePendingControlDeepLink()
            return
        }

        hasEnteredBackground = false
        lastKnownExternalMutationMillis = max(lastKnownExternalMutationMillis, latestExternalMutation)
        isForegroundRefreshing = true
        defer { isForegroundRefreshing = false }

        settingsStore.reloadFromDisk()
        router.consumePendingIntentTab(from: intentBridge)
        consumePendingControlDeepLink()
        await refreshEventKitObserverLifecycle()

        let repo = self.repository
        do {
            let reloaded = try await Task.detached(priority: .userInitiated) {
                try await Self.loadDerivedWithTimetablePayload(from: repo)
            }.value
            applySnapshot(
                reloaded.snapshot,
                precomputedLive: reloaded.live,
                precomputedDeletedCount: reloaded.deletedRecordCount,
                precomputedTimetablePayload: reloaded.timetablePayload
            )
            bootstrapError = nil
            isHydrated = true
        } catch {
            await errorLog.record(source: "ForegroundRefresh.Load", error: error)
            await refreshErrorLog()
        }

        deferredForegroundTask?.cancel()
        deferredForegroundTask = Task(priority: .utility) { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }

            if self.isHydrated {
                self.actions.refreshSideEffects(snapshot: self.liveSnapshot, triggerSync: false)
                if self.webDavSync.preferences.enabled && self.webDavSync.preferences.autoSync {
                    _ = await self.webDavSync.syncNow(manual: false)
                }
            }
            await self.syncHotWaterWidgetSnapshotIfBound()
            await self.checkHotWaterArrearsIfBound()
            let perf = GokePerformancePolicy.current()
            if !perf.isThermallyThrottled {
                await self.calendarSubscriptions.refreshAll(
                    dueOnly: true,
                    isLowPowerMode: perf.isLowPowerModeEnabled
                )
            }
            await self.maybePingTelemetryDaily()
        }
    }

    /// Flushes widget snapshot off `@MainActor` and runs optional daily auto-backup.
    /// Background `BGTaskScheduler` submission is orchestrated by `backgroundOrchestrator` in `GokeApp`.
    func handleEnterBackground() {
        hasEnteredBackground = true

        // Never overwrite widget-snapshot.json, launch cache, or today's auto-backup with the partial
        // pre-hydration LaunchTimetableCache (which lacks regular todos, events, and other semesters).
        guard isHydrated else { return }

        actions.cancelPendingSideEffects()
        let currentLiveSnapshot = liveSnapshot
        let currentFullSnapshot = snapshot
        let currentSettings = settingsStore.settings
        let group = appGroup
        let kc = keychain
        let repo = repository
        let backupsDir = appGroup.backupsDirectoryURL

        #if canImport(UIKit)
            let token = BackgroundTaskToken()
            token.set(
                UIApplication.shared.beginBackgroundTask(withName: "GokeBackgroundFlush") {
                    if Thread.isMainThread {
                        MainActor.assumeIsolated {
                            token.end()
                        }
                    } else {
                        Task { @MainActor in
                            token.end()
                        }
                    }
                })
            Task.detached(priority: .utility) {
                await repo.flushLaunchCacheNow()
                ExamAutoDeferralSync.sync(
                    snapshot: currentLiveSnapshot,
                    settings: currentSettings,
                    source: .background,
                    container: group
                )
                _ = try? WidgetReloadCoordinator.shared.syncIfChanged(
                    snapshot: currentLiveSnapshot,
                    settings: currentSettings,
                    source: .background,
                    container: group
                )
                await HotWaterStore(keychain: kc, appGroup: group).syncWidgetSnapshotFromPersistence(
                    reloadTimelines: true,
                    source: .background
                )
                if currentSettings.autoBackup {
                    Self.writeDailyAutoBackupIfNeeded(
                        snapshot: currentFullSnapshot,
                        keepCount: currentSettings.backupKeep,
                        backupsDirectory: backupsDir
                    )
                }
                await token.end()
            }
        #else
            Task.detached(priority: .utility) {
                await repo.flushLaunchCacheNow()
                ExamAutoDeferralSync.sync(
                    snapshot: currentLiveSnapshot,
                    settings: currentSettings,
                    source: .background,
                    container: group
                )
                _ = try? WidgetReloadCoordinator.shared.syncIfChanged(
                    snapshot: currentLiveSnapshot,
                    settings: currentSettings,
                    source: .background,
                    container: group
                )
                await HotWaterStore(keychain: kc, appGroup: group).syncWidgetSnapshotFromPersistence(
                    reloadTimelines: true,
                    source: .background
                )
                if currentSettings.autoBackup {
                    Self.writeDailyAutoBackupIfNeeded(
                        snapshot: currentFullSnapshot,
                        keepCount: currentSettings.backupKeep,
                        backupsDirectory: backupsDir
                    )
                }
            }
        #endif
    }

    /// Handles external mutations posted by AppIntents (`.gokeIntentDidMutateData`).
    func handleExternalDataMutation() async {
        lastKnownExternalMutationMillis = max(lastKnownExternalMutationMillis, appGroup.externalMutationMillis())
        settingsStore.reloadFromDisk()
        let repo = self.repository
        do {
            let reloaded = try await Task.detached(priority: .userInitiated) {
                try await Self.loadDerivedWithTimetablePayload(from: repo)
            }.value
            applySnapshot(
                reloaded.snapshot,
                precomputedLive: reloaded.live,
                precomputedDeletedCount: reloaded.deletedRecordCount,
                precomputedTimetablePayload: reloaded.timetablePayload
            )
            actions.refreshSideEffects(snapshot: liveSnapshot, triggerSync: true)
        } catch {
            await errorLog.record(source: "AppIntent.Load", error: error)
            await refreshErrorLog()
        }
    }

    // MARK: - Diagnostics & Error Log

    func recordError(source: String, error: any Error, isFatal: Bool = false) {
        let log = errorLog
        Task { @MainActor [weak self] in
            await log.record(source: source, error: error, isFatal: isFatal)
            await self?.refreshErrorLog()
        }
    }

    func recordError(source: String, summary: String, detail: String = "", isFatal: Bool = false) {
        let log = errorLog
        Task { @MainActor [weak self] in
            await log.record(source: source, summary: summary, detail: detail, isFatal: isFatal)
            await self?.refreshErrorLog()
        }
    }

    func refreshErrorLog() async {
        recentErrors = await errorLog.entries()
    }

    func acknowledgeErrors() async {
        await errorLog.acknowledgeAll()
        await refreshErrorLog()
    }

    func clearErrorLog() async {
        await errorLog.clear()
        await refreshErrorLog()
    }

    // MARK: - Anonymous Telemetry & One-Tap Error Upload

    func maybePingTelemetryDaily() async {
        guard !isInMemory else { return }
        let st = settingsStore.settings
        guard st.telemetryEnabled, st.telemetryNoticeSeen else { return }
        if let pingedDay = await telemetryClient.maybePingDaily(
            telemetryEnabled: st.telemetryEnabled,
            telemetryNoticeSeen: st.telemetryNoticeSeen,
            lastPingDay: st.lastTelemetryPingDay
        ) {
            settingsStore.update { $0.lastTelemetryPingDay = pingedDay }
        }
    }

    func uploadErrorEntry(_ entry: GokeErrorEntry, note: String = "") async -> ErrorUploadResult {
        let report = TelemetryErrorReport(
            source: entry.source,
            summary: entry.summary,
            detail: entry.detail.isEmpty ? entry.summary : entry.detail,
            fatal: entry.isFatal,
            note: note
        )
        let result = await telemetryClient.uploadErrorReport(report)
        if case .success(let code) = result {
            await errorLog.markUploaded(id: entry.id, code: code)
            await refreshErrorLog()
        }
        return result
    }

    private static func makeTelemetryEnvironment() -> TelemetryEnvironment {
        let channel: String = {
            if let configured = Bundle.main.infoDictionary?["GokeTelemetryChannel"] as? String {
                let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !trimmed.isEmpty { return trimmed }
            }
            #if !DEBUG
                if let receiptURL = Bundle.main.appStoreReceiptURL {
                    if receiptURL.lastPathComponent == "sandboxReceipt" {
                        return "testflight"
                    }
                    if Bundle.main.path(forResource: "embedded", ofType: "mobileprovision") == nil,
                        FileManager.default.fileExists(atPath: receiptURL.path)
                    {
                        return "appstore"
                    }
                }
            #endif
            return "direct"
        }()

        #if canImport(UIKit)
            let osVersion = "iOS \(UIDevice.current.systemVersion)"
            let deviceModel = UIDevice.current.model
        #else
            let osVersion = "iOS"
            let deviceModel = ""
        #endif

        return TelemetryEnvironment(
            platform: "ios",
            channel: channel,
            version: GokeAppVersion.displayVersion,
            os: osVersion,
            deviceModel: deviceModel
        )
    }

    /// Handles incoming `goke://` deep links or imported file URLs.
    func handleOpenURL(_ url: URL) {
        if url.scheme?.lowercased() == "goke" {
            let key = "app.goke.ios.pendingDeepLink"
            if appGroup.userDefaults.string(forKey: key) == url.absoluteString {
                appGroup.userDefaults.removeObject(forKey: key)
            }
        }
        _ = router.handleDeepLink(url)
    }

    private func consumePendingControlDeepLink() {
        let key = "app.goke.ios.pendingDeepLink"
        guard let raw = appGroup.userDefaults.string(forKey: key), !raw.isEmpty else {
            return
        }
        appGroup.userDefaults.removeObject(forKey: key)
        if let url = URL(string: raw) {
            _ = router.handleDeepLink(url)
        }
    }

    /// Refreshes reminders, widgets, Live Activity, and background refresh schedule after `AppSettings` changes.
    func notifySettingsChanged() {
        guard isHydrated else { return }
        actions.refreshSideEffects(snapshot: liveSnapshot, triggerSync: false, debounce: .zero)
        let snapshotForSchedule = liveSnapshot
        let currentSettings = settingsStore.settings
        let orchestrator = backgroundOrchestrator
        Task {
            await orchestrator.scheduleNextRefresh(snapshot: snapshotForSchedule, settings: currentSettings)
            await orchestrator.scheduleMaintenanceIfNeeded(settings: currentSettings)
        }
    }

    /// Syncs persisted Hot Water binding/balance state into `AppGroupContainer` (`hotwater-widget.json`
    /// + `userDefaults`) without initializing `HotWaterAdapterBackend` / `CoreBluetooth`.
    private func syncHotWaterWidgetSnapshotIfBound() async {
        await HotWaterStore(keychain: keychain, appGroup: appGroup)
            .syncWidgetSnapshotFromPersistence(reloadTimelines: true)
    }

    /// Avoids initializing `HotWaterClient.shared` + `HotWaterAdapterBackend` during cold launch for users
    /// who have not bound a campus hot-water account.
    private func checkHotWaterArrearsIfBound() async {
        guard let rawUserId = (try? await keychain.get(HotWaterStore.userIdKeychainKey)) ?? nil,
            !rawUserId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return
        }
        await HotWaterArrearsScheduler.checkForegroundIfDue(
            client: .shared,
            repository: repository
        )
    }

    /// Lightweight, idempotent one-time self-heal for databases synced by older builds:
    /// - Resets any regular `jxfw-course/` course mistakenly marked `kind == .EXAM` back to `.NORMAL`.
    /// - Migrates legacy `jxfw-course-exam/` courses (and legacy exam tasks) to `jxfw-exam-course/`
    ///   while deduping against existing target IDs.
    /// Persists silently (`record: false`) only when records actually need repair, and records a
    /// one-time version flag in `UserDefaults` (`goke_exam_self_heal_v1`) so subsequent launches skip the scan.
    private func runStartupExamSelfHealIfNeeded(loaded: AppSnapshot) async {
        if !isInMemory, appGroup.userDefaults.bool(forKey: Self.examSelfHealVersionKey) {
            return
        }

        var current = loaded
        var didModify = false
        var hadError = false

        if let migration = JxfwSyncMapper.migrateExamTasksToCourses(snapshot: current),
            !migration.isEmpty
        {
            do {
                _ = try await repository.commit(migration, record: false)
                current = await repository.snapshot
                didModify = true
            } catch {
                hadError = true
                await errorLog.record(source: "Bootstrap.ExamSelfHeal", error: error)
                return
            }
        }

        // Catch any remaining legacy/misclassified jxfw course rows regardless of `source`.
        var extraChanges: [Change] = []
        var existingIds = Set(current.courses.map(\.id))

        for course in current.courses where course.deletedAt == nil {
            if course.id.hasPrefix(JxfwSyncMapper.coursePrefix), course.kind == .EXAM {
                var healed = course
                healed.kind = .NORMAL
                healed.remindPersistent = false
                if healed != course {
                    extraChanges.append(.modify(before: .course(course), after: .course(healed)))
                }
            } else if course.id.hasPrefix(JxfwSyncMapper.courseExamPrefix) {
                extraChanges.append(.remove(before: .course(course)))
                let suffix = String(course.id.dropFirst(JxfwSyncMapper.courseExamPrefix.count))
                let targetId = JxfwSyncMapper.examCoursePrefix + suffix
                if !existingIds.contains(targetId) {
                    var migrated = course
                    migrated.id = targetId
                    migrated.kind = .EXAM
                    migrated.remindPersistent = true
                    extraChanges.append(.add(after: .course(migrated)))
                    existingIds.insert(targetId)
                }
            }
        }

        if !extraChanges.isEmpty {
            let healChangeSet = ChangeSet(
                description: "自动修复教务课程考试标记",
                source: .IMPORT,
                createdAt: Int64(Date().timeIntervalSince1970 * 1000),
                changes: extraChanges
            )
            do {
                _ = try await repository.commit(healChangeSet, record: false)
                current = await repository.snapshot
                didModify = true
            } catch {
                hadError = true
                await errorLog.record(source: "Bootstrap.ExamSelfHeal", error: error)
            }
        }

        if didModify {
            applySnapshot(current)
        }
        if !hadError, !isInMemory {
            appGroup.userDefaults.set(true, forKey: Self.examSelfHealVersionKey)
        }
    }

    // MARK: - BGTaskScheduler Submission

    /// Submits next smart refresh and maintenance `BGTaskScheduler` requests via `BackgroundRefreshOrchestrator`.
    func scheduleBackgroundRefresh() {
        let snapshotForSchedule = liveSnapshot
        let orchestrator = backgroundOrchestrator
        Task {
            await orchestrator.scheduleNextRefresh(snapshot: snapshotForSchedule)
            await orchestrator.scheduleMaintenanceIfNeeded()
        }
    }

    // MARK: - Internal Observers & Auto-Backup

    private func startSnapshotStream() {
        snapshotStreamTask?.cancel()
        let repo = self.repository
        snapshotStreamTask = Task { @MainActor [weak self] in
            let stream = await repo.snapshotStream()
            for await next in stream {
                guard !Task.isCancelled else { break }
                guard let self else { break }
                let previousLive = self.liveSnapshot
                if self.applySnapshot(next), self.isHydrated {
                    self.actions.refreshSideEffects(snapshot: self.liveSnapshot, triggerSync: false)
                    let nextLive = self.liveSnapshot
                    if previousLive.courses != nextLive.courses
                        || previousLive.exceptions != nextLive.exceptions
                        || previousLive.semesters != nextLive.semesters
                    {
                        self.scheduleCourseCalendarSync()
                    }
                }
            }
        }
    }

    /// Returns `true` when Calendar Sync is enabled in persisted preferences (with legacy fallback
    /// for configured source or target calendar IDs).
    func isCalendarSyncEnabledInPreferences() -> Bool {
        guard !isInMemory else { return false }
        return EventKitSyncEligibility.isSyncEnabled(in: appGroup.userDefaults)
    }

    /// Returns `true` when Calendar Sync is both enabled in preferences and authorized with `.fullAccess`.
    func isCalendarSyncEligible() async -> Bool {
        guard isCalendarSyncEnabledInPreferences() else { return false }
        let auth = await eventKitBridge.authorizationStatus()
        return EventKitSyncEligibility.isEligible(isSyncEnabled: true, hasFullAccess: auth == .fullAccess)
    }

    /// Auto-syncs course/shift changes (including `CourseException(.CANCEL)`) to Apple Calendar when enabled, debounced.
    private func scheduleCourseCalendarSync() {
        guard isCalendarSyncEnabledInPreferences() else { return }
        let defaults = appGroup.userDefaults
        let exportCoursesEnabled = defaults.bool(forKey: EventKitSyncStorageKeys.exportCourses)
        let targetId = defaults.string(forKey: EventKitSyncStorageKeys.targetCalendarId)

        calendarCourseSyncTask?.cancel()
        calendarCourseSyncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled, let self else { return }
            guard await self.isCalendarSyncEligible() else { return }
            let shouldSync: Bool
            if exportCoursesEnabled {
                shouldSync = true
            } else {
                let links = await self.eventKitBridge.loadLinks()
                shouldSync = links.contains { key, link in
                    link.kind == .course || key.hasPrefix("course:")
                }
            }
            guard shouldSync else { return }
            let latest = self.snapshot
            _ = try? await self.eventKitBridge.exportCourses(
                snapshot: latest,
                semester: latest.live().currentSemester,
                toCalendarId: targetId
            )
        }
    }

    /// Immediately cancels any active `.EKEventStoreChanged` observer task.
    func stopEventKitObserver() {
        eventKitObserverController.stop()
    }

    /// Reconciles `.EKEventStoreChanged` observation against current Calendar Sync eligibility.
    ///
    /// Does not subscribe when Calendar Sync is disabled or EventKit authorization is below `.fullAccess`,
    /// cancels any active observer immediately if eligibility is lost, and never triggers
    /// `actions.refreshSideEffects` on an unchanged `liveSnapshot`.
    func refreshEventKitObserverLifecycle() async {
        let bridge = self.eventKitBridge
        await eventKitObserverController.syncLifecycle(
            isEligible: { [weak self] in
                guard let self else { return false }
                return await self.isCalendarSyncEligible()
            },
            makeStream: {
                bridge.storeChangedStream()
            }
        )
    }

    func installNotificationDelegate() {
        #if canImport(UserNotifications)
            guard notificationDelegate == nil else { return }
            let delegate = ReminderNotificationDelegate(scheduler: reminderScheduler) { [weak self] event in
                await self?.handleNotificationAction(event)
            }
            delegate.install()
            notificationDelegate = delegate
        #endif
    }

    /// Marks the root SwiftUI scene (`QuickSnoozeHostModifier`) as mounted and replays any
    /// cold-launch notification Quick-Snooze trigger that arrived before the view hierarchy appeared.
    func markRootViewMounted() {
        guard !isRootViewMounted else { return }
        isRootViewMounted = true
        guard let payload = pendingQuickSnoozePayload else { return }
        pendingQuickSnoozePayload = nil
        Task { @MainActor in
            await Task.yield()
            NotificationCenter.default.post(
                name: .gokePresentQuickSnooze,
                object: nil,
                userInfo: ["payload": payload]
            )
        }
    }

    private func handleNotificationAction(_ event: ReminderActionEvent) async {
        switch event {
        case .completeTask(let taskId):
            _ = await actions.completeTask(id: taskId)
        case .openDeepLink(let url):
            _ = router.handleDeepLink(url)
        case .presentQuickSnooze(let payload):
            if isRootViewMounted {
                NotificationCenter.default.post(
                    name: .gokePresentQuickSnooze,
                    object: nil,
                    userInfo: ["payload": payload]
                )
            } else {
                pendingQuickSnoozePayload = payload
            }
        case .snoozed:
            break
        }
    }

    // MARK: - Campus Credential Helpers (Erke & Repair)

    func erkeCredentials() async -> (account: String?, password: String?, token: String?) {
        let erkeAccount = ((try? await keychain.get(Self.erkeAccountKey)) ?? nil)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let jxfwAccount = ((try? await keychain.get(.jxfwAccount)) ?? nil)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let account =
            (erkeAccount?.isEmpty == false) ? erkeAccount : ((jxfwAccount?.isEmpty == false) ? jxfwAccount : nil)

        let erkePassword = (try? await keychain.get(Self.erkePasswordKey)) ?? nil
        let jxfwPassword = (try? await keychain.get(.jxfwPassword)) ?? nil
        let password =
            (erkePassword?.isEmpty == false) ? erkePassword : ((jxfwPassword?.isEmpty == false) ? jxfwPassword : nil)

        let rawToken = ((try? await keychain.get(Self.erkeTokenKey)) ?? nil)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let token = (rawToken?.isEmpty == false) ? rawToken : nil
        return (account, password, token)
    }

    func saveErkeCredentials(account: String, password: String?, token: String?) async {
        let trimmedAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedAccount.isEmpty {
            try? await keychain.set(trimmedAccount, for: Self.erkeAccountKey)
        }
        if let password, !password.isEmpty {
            try? await keychain.set(password, for: Self.erkePasswordKey)
        }
        if let token {
            let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedToken.isEmpty {
                try? await keychain.delete(Self.erkeTokenKey)
            } else {
                try? await keychain.set(trimmedToken, for: Self.erkeTokenKey)
            }
        }
    }

    func clearErkeCredentials() async {
        try? await keychain.delete(Self.erkeAccountKey)
        try? await keychain.delete(Self.erkePasswordKey)
        try? await keychain.delete(Self.erkeTokenKey)
        await erkeClient.resetSession()
    }

    func repairCredentials() async -> (account: String?, password: String?) {
        let repairAccount = ((try? await keychain.get(Self.repairAccountKey)) ?? nil)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let account: String?
        if let repairAccount, !repairAccount.isEmpty {
            account = repairAccount
        } else {
            let jxfwAccount = ((try? await keychain.get(.jxfwAccount)) ?? nil)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            account = (jxfwAccount?.isEmpty == false) ? jxfwAccount : nil
        }

        let repairPassword = (try? await keychain.get(Self.repairPasswordKey)) ?? nil
        let password: String?
        if let repairPassword, !repairPassword.isEmpty {
            password = repairPassword
        } else {
            let jxfwPassword = (try? await keychain.get(.jxfwPassword)) ?? nil
            password = (jxfwPassword?.isEmpty == false) ? jxfwPassword : nil
        }
        return (account, password)
    }

    func saveRepairCredentials(account: String, password: String) async {
        let trimmedAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedAccount.isEmpty {
            try? await keychain.set(trimmedAccount, for: Self.repairAccountKey)
        }
        if !password.isEmpty {
            try? await keychain.set(password, for: Self.repairPasswordKey)
        }
    }

    func clearRepairCredentials() async {
        try? await keychain.delete(Self.repairAccountKey)
        try? await keychain.delete(Self.repairPasswordKey)
        await repairClient.resetSession()
    }

    private nonisolated static func writeDailyAutoBackupIfNeeded(
        snapshot: AppSnapshot,
        keepCount: Int,
        backupsDirectory: URL
    ) {
        let fm = FileManager.default
        try? fm.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)

        let today = LocalDate.today().description
        let targetURL = backupsDirectory.appendingPathComponent("goke-backup-\(today).json", isDirectory: false)
        guard !fm.fileExists(atPath: targetURL.path) else {
            return
        }
        let bundle = ExportBundle(
            exportedAt: Int64(Date().timeIntervalSince1970 * 1000),
            snapshot: snapshot
        )
        if let encoded = try? BackupCodec.encode(bundle, pretty: false),
            let data = encoded.data(using: .utf8)
        {
            try? data.write(to: targetURL, options: .atomic)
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
