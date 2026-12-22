import Foundation
import GokeCore
import SwiftUI
import GokeShared
#if canImport(Combine)
    import Combine
#endif
#if canImport(UIKit)
    import UIKit
#endif

extension Notification.Name {
    /// Posted when the user activates an iOS Home Screen Quick Action (`UIApplicationShortcutItem`).
    static let gokeDidTriggerShortcutItem = Notification.Name("app.goke.ios.didTriggerShortcutItem")
}

#if canImport(UIKit)
    /// Minimal `UIApplicationDelegate` bridging iOS Home Screen Quick Actions (`UIApplicationShortcutItem`)
    /// into SwiftUI's `AppRouter`, including cold-launch shortcut buffering.
    @MainActor
    final class GokeAppDelegate: NSObject, UIApplicationDelegate {
        fileprivate static var pendingShortcutType: String?

        func application(
            _ application: UIApplication,
            configurationForConnecting connectingSceneSession: UISceneSession,
            options: UIScene.ConnectionOptions
        ) -> UISceneConfiguration {
            if let shortcutItem = options.shortcutItem {
                Self.deliverShortcut(shortcutItem.type)
            }
            let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
            configuration.delegateClass = GokeSceneDelegate.self
            return configuration
        }

        static func consumePendingShortcutType() -> String? {
            let type = pendingShortcutType
            pendingShortcutType = nil
            return type
        }

        fileprivate static func deliverShortcut(_ type: String) {
            pendingShortcutType = type
            NotificationCenter.default.post(
                name: .gokeDidTriggerShortcutItem,
                object: nil,
                userInfo: ["type": type]
            )
        }
    }

    @MainActor
    final class GokeSceneDelegate: NSObject, UIWindowSceneDelegate {
        func windowScene(
            _ windowScene: UIWindowScene,
            performActionFor shortcutItem: UIApplicationShortcutItem,
            completionHandler: @escaping (Bool) -> Void
        ) {
            GokeAppDelegate.deliverShortcut(shortcutItem.type)
            completionHandler(true)
        }
    }
#endif

/// Main SwiftUI entry point for Goke iOS.
@main
public struct GokeApp: App {
    #if canImport(UIKit)
        @UIApplicationDelegateAdaptor(GokeAppDelegate.self) private var appDelegate
    #endif

    @State private var container: AppContainer
    @State private var showTelemetryNotice: Bool = false
    @State private var bgRefreshAlertReason: BackgroundRefreshAlertReason?
    @Environment(\.scenePhase) private var scenePhase

    private static let bgRefreshPromptDismissedKey = "goke.bgRefreshPromptDismissed.v1"

    private enum BackgroundRefreshAlertReason {
        case systemDenied
        case systemRestricted
        case taskNotPermitted

        var title: String {
            switch self {
            case .systemDenied: "未开启后台 App 刷新"
            case .systemRestricted: "后台 App 刷新受限"
            case .taskNotPermitted: "后台刷新暂未获系统授权"
            }
        }

        var message: String {
            switch self {
            case .systemDenied:
                "开启系统「后台 App 刷新」后，课前提醒与小组件可在后台保持同步。请前往「设置 → 通用 → 后台 App 刷新」中为 Goke 开启。"
            case .systemRestricted:
                "当前受低电量模式或系统策略限制，后台刷新暂不可用。关闭低电量模式或检查「屏幕使用时间」限制后即可恢复。"
            case .taskNotPermitted:
                "系统拒绝了后台任务提交（常见于未开启后台 App 刷新、低电量模式，或自签重签权限受限）。前台打开、课前本地通知和小组件时间线仍可正常使用。"
            }
        }
    }

    public init() {
        let appContainer = AppContainer()
        // Install UNUserNotificationCenter delegate and BGTaskScheduler handlers synchronously during launch
        // so cold-launch notification actions and background wakes are never discarded by iOS.
        appContainer.installNotificationDelegate()
        appContainer.backgroundOrchestrator.registerTasks()
        _container = State(initialValue: appContainer)
    }

    public var body: some Scene {
        WindowGroup {
            RootTabView()
                .gokeQuickSnoozeHost()
                .environment(container)
                .environment(container.router)
                .environment(container.actions)
                .environment(container.settingsStore)
                .gokeTheme(.native)
                .gokePerformanceObserver()
                .preferredColorScheme(container.settingsStore.preferredColorScheme)
                .onAppear {
                    container.markRootViewMounted()
                }
                .task {
                    await container.bootstrap()
                    await container.liveActivityManager.sync(
                        snapshot: container.liveSnapshot,
                        enabled: container.settingsStore.liveActivityEnabled
                    )
                    await container.backgroundOrchestrator.scheduleNextRefresh(snapshot: container.liveSnapshot)
                    await container.backgroundOrchestrator.scheduleMaintenanceIfNeeded()
                    await container.backgroundOrchestrator.checkGradesOpportunisticallyIfDue(
                        snapshot: container.liveSnapshot,
                        settings: container.settingsStore.settings,
                        jxfwClient: container.jxfwClient
                    )
                    if !container.settingsStore.settings.telemetryNoticeSeen {
                        showTelemetryNotice = true
                    } else {
                        await evaluateBackgroundRefreshPromptIfNeeded()
                    }
                    #if canImport(UIKit)
                        if let shortcutType = GokeAppDelegate.consumePendingShortcutType() {
                            _ = container.router.handleShortcutItemType(shortcutType)
                        }
                    #endif
                }
                .onOpenURL { url in
                    container.handleOpenURL(url)
                }
                .alert("匿名活跃统计说明", isPresented: $showTelemetryNotice) {
                    Button("知道了，保持开启") {
                        container.settingsStore.update {
                            $0.telemetryEnabled = true
                            $0.telemetryNoticeSeen = true
                        }
                        Task {
                            await container.maybePingTelemetryDaily()
                            await evaluateBackgroundRefreshPromptIfNeeded()
                        }
                    }
                    Button("关闭统计", role: .cancel) {
                        container.settingsStore.update {
                            $0.telemetryEnabled = false
                            $0.telemetryNoticeSeen = true
                        }
                        Task {
                            await evaluateBackgroundRefreshPromptIfNeeded()
                        }
                    }
                } message: {
                    Text(
                        "为了解各版本与系统的使用分布，工课默认开启「每日匿名活跃统计」：\n\n• 每天前台最多发送 1 次极简计数（仅含平台、渠道、版本号与系统版本）。\n• 不采集设备 ID、IP 不落盘，不包含课表、待办等任何个人数据，无第三方统计 SDK。\n• 异常报错堆栈仅在你主动点击「一键匿名上报」时才会上传并生成排查识别码。\n\n你现在就可以选择关闭，后续也可随时在「我的 → 关于」中调整。"
                    )
                }
                .alert(
                    bgRefreshAlertReason?.title ?? "",
                    isPresented: Binding(
                        get: { bgRefreshAlertReason != nil },
                        set: { if !$0 { bgRefreshAlertReason = nil } }
                    )
                ) {
                    #if canImport(UIKit)
                        Button("前往设置") {
                            bgRefreshAlertReason = nil
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    #endif
                    Button("不再提醒") {
                        UserDefaults.standard.set(true, forKey: Self.bgRefreshPromptDismissedKey)
                        bgRefreshAlertReason = nil
                    }
                    Button("稍后再说", role: .cancel) {
                        bgRefreshAlertReason = nil
                    }
                } message: {
                    Text(bgRefreshAlertReason?.message ?? "")
                }
                .onChange(of: scenePhase) { _, newPhase in
                    switch newPhase {
                    case .active:
                        #if DEBUG && canImport(UIKit)
                            if container.isHydrated {
                                UIApplication.shared.isIdleTimerDisabled = true
                                DebugBridgeServer.shared.start(router: container.router, container: container)
                            }
                        #endif
                        Task {
                            await container.handleForegroundRefresh()
                            await container.backgroundOrchestrator.checkGradesOpportunisticallyIfDue(
                                snapshot: container.liveSnapshot,
                                settings: container.settingsStore.settings,
                                jxfwClient: container.jxfwClient
                            )
                        }
                    case .background:
                        container.handleEnterBackground()
                        let snapshotForSchedule = container.liveSnapshot
                        let orchestrator = container.backgroundOrchestrator
                        Task {
                            await orchestrator.scheduleNextRefresh(snapshot: snapshotForSchedule)
                            await orchestrator.scheduleMaintenanceIfNeeded()
                        }
                    case .inactive:
                        break
                    @unknown default:
                        break
                    }
                }
                .onChange(of: container.settingsStore.settings) { _, _ in
                    container.notifySettingsChanged()
                }
                .onChange(of: container.settingsStore.liveActivityEnabled) { _, enabled in
                    Task {
                        if enabled {
                            await container.liveActivityManager.sync(
                                snapshot: container.liveSnapshot,
                                enabled: true
                            )
                        } else {
                            await container.liveActivityManager.endAll()
                        }
                    }
                }
                .onReceive(
                    NotificationCenter.default.publisher(for: .gokeIntentDidMutateData)
                        .receive(on: RunLoop.main)
                ) { _ in
                    Task {
                        await container.handleExternalDataMutation()
                    }
                }
                .onReceive(
                    NotificationCenter.default.publisher(for: .gokeIntentDidRequestTab)
                        .receive(on: RunLoop.main)
                ) { _ in
                    container.router.consumePendingIntentTab(from: container.intentBridge)
                }
                .onReceive(
                    NotificationCenter.default.publisher(for: .gokeFocusFilterDidChange)
                        .receive(on: RunLoop.main)
                ) { _ in
                    container.notifySettingsChanged()
                }
                .onReceive(
                    NotificationCenter.default.publisher(for: .gokeDidTriggerShortcutItem)
                        .receive(on: RunLoop.main)
                ) { notification in
                    #if canImport(UIKit)
                        _ = GokeAppDelegate.consumePendingShortcutType()
                    #endif
                    if let type = notification.userInfo?["type"] as? String {
                        _ = container.router.handleShortcutItemType(type)
                    }
                }
        }
    }

    @MainActor
    private func evaluateBackgroundRefreshPromptIfNeeded() async {
        #if canImport(UIKit)
            let status = UIApplication.shared.backgroundRefreshStatus
            let submitDenied = await container.backgroundOrchestrator.isLastSubmissionDenied
            let isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

            if status == .available && !submitDenied {
                if UserDefaults.standard.bool(forKey: Self.bgRefreshPromptDismissedKey) {
                    UserDefaults.standard.removeObject(forKey: Self.bgRefreshPromptDismissedKey)
                }
                return
            }

            guard !UserDefaults.standard.bool(forKey: Self.bgRefreshPromptDismissedKey) else {
                return
            }

            switch status {
            case .denied:
                bgRefreshAlertReason = .systemDenied
            case .restricted:
                bgRefreshAlertReason = .systemRestricted
            case .available:
                if submitDenied && !isLowPower {
                    bgRefreshAlertReason = .taskNotPermitted
                }
            @unknown default:
                break
            }
        #endif
    }
}
