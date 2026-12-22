import Foundation
import GokeCoreModel
import GokeShared
#if canImport(AppIntents)
    import AppIntents
#endif

#if canImport(AppIntents)
    /// Interactive Lock Screen / Dynamic Island intent that refreshes the active Live Activity
    /// and widget snapshot directly from SQLite in low-memory mode without opening the app.
    @available(iOS 16.2, *)
    struct RefreshLiveActivityIntent: LiveActivityIntent {
        static let title: LocalizedStringResource = "刷新课程状态"
        static let description: IntentDescription? = IntentDescription("立即同步最新课表与待办进度到灵动岛和锁屏实时活动。")
        static let openAppWhenRun: Bool = false

        init() {}

        func perform() async throws -> some IntentResult {
            let container = AppGroupContainer.shared
            let store = try SQLiteStore(path: container.databaseURL.path, deferOpen: false, lowMemory: true)
            let repo = RepositoryActor(
                store: store,
                launchCacheURL: container.launchTimetableCacheFileURL
            )
            let snapshot = try await repo.load()
            let settings = container.readAppSettings(
                fallback: container.readWidgetSnapshot()?.settings ?? .default
            )

            await LiveActivityReconciler.shared.reconcile(
                snapshot: snapshot,
                allowStartNew: false,
                container: container
            )
            _ = try? WidgetReloadCoordinator.shared.syncIfChanged(
                snapshot: snapshot,
                settings: settings,
                kinds: GokeWidgetKind.allScheduleKinds,
                source: .userMutation,
                container: container
            )
            return .result()
        }
    }

    /// Interactive Lock Screen / Dynamic Island intent that dismisses the active class Live Activity
    /// immediately and suppresses re-creation for the same course until the next class or next day.
    @available(iOS 16.2, *)
    struct DismissLiveActivityIntent: LiveActivityIntent {
        static let title: LocalizedStringResource = "关闭实时活动"
        static let description: IntentDescription? = IntentDescription("立即关闭当前课程的灵动岛与锁屏实时活动。")
        static let openAppWhenRun: Bool = false

        init() {}

        func perform() async throws -> some IntentResult {
            await LiveActivityReconciler.shared.dismissActive(in: .shared)
            return .result()
        }
    }
#endif
