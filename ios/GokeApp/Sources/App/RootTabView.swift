import GokeCore
import SwiftUI
import GokeShared
#if canImport(UIKit)
import UIKit
#endif

// MARK: - RootTabView

/// 5-tab native SwiftUI root shell (`Today`, `Timetable`, `Calendar`, `Todo`, `Me`) with
/// per-tab `NavigationStack`, system tab/navigation bars, global `GokeToastHost`, and unified sheet host.
struct RootTabView: View {
    private let screens: GokeRootScreensWiring

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(\.gokeTheme) private var theme

    /// Tracks tabs that have been mounted at least once so cold launch only instantiates
    /// the active tab (`.timetable` by default) instead of constructing all 5 root tabs upfront.
    @State private var visitedTabs: Set<GokeTab> = [.timetable]
    @State private var updateManager = AppUpdateManager.shared
    @State private var quickAddDetent: PresentationDetent = .height(210)
    @State private var quickAddHandoffDraft: TodoEditDraft?
    @State private var pendingQuickAddHandoffDraft: TodoEditDraft?

    init(screens: GokeRootScreensWiring = GokeRootScreensWiring()) {
        self.screens = screens
    }

    private func isTabMounted(_ tab: GokeTab) -> Bool {
        visitedTabs.contains(tab) || router.selectedTab == tab || !router.path(for: tab).isEmpty
    }

    /// Tabs are covered whenever a modal sheet (including QuickAdd, its full-editor handoff,
    /// or the app update prompt) is presented and hosts its own toast.
    private var tabsCoveredBySheet: Bool {
        router.activeSheet != nil || quickAddHandoffDraft != nil || updateManager.isSheetPresented
    }

    /// Defers `AppUpdateSheet` while another root sheet is active so SwiftUI never collides two sheets.
    private var updateSheetBinding: Binding<Bool> {
        Binding(
            get: {
                updateManager.isSheetPresented
                    && updateManager.availableUpdate != nil
                    && router.activeSheet == nil
                    && quickAddHandoffDraft == nil
            },
            set: { isPresented in
                if !isPresented {
                    updateManager.dismissSheet()
                }
            }
        )
    }

    private var tabSelectionBinding: Binding<GokeTab> {
        Binding(
            get: { router.selectedTab },
            set: { newValue in
                visitedTabs.insert(newValue)
                if newValue == router.selectedTab {
                    router.handleTabReselect(newValue)
                } else {
                    router.selectedTab = newValue
                }
            }
        )
    }

    private func tabNavigationHost<Root: View>(
        _ tab: GokeTab,
        @ViewBuilder root: @escaping () -> Root
    ) -> some View {
        GokeTabNavigationHost(
            path: router.pathBinding(for: tab),
            isSelectedTab: router.selectedTab == tab,
            isMounted: isTabMounted(tab),
            isToastActive: router.selectedTab == tab && !tabsCoveredBySheet,
            root: root
        )
    }

    private func legacyTabHost<Root: View>(
        _ tab: GokeTab,
        @ViewBuilder root: @escaping () -> Root
    ) -> some View {
        tabNavigationHost(tab, root: root)
            .tabItem {
                Label(tab.title, systemImage: tab.systemImage)
            }
            .tag(tab)
    }

    @ViewBuilder
    private var rootTabView: some View {
        if #available(iOS 18.0, *) {
            TabView(selection: tabSelectionBinding) {
                Tab(GokeTab.today.title, systemImage: GokeTab.today.systemImage, value: GokeTab.today) {
                    tabNavigationHost(.today) { screens.makeTodayView() }
                }
                Tab(GokeTab.timetable.title, systemImage: GokeTab.timetable.systemImage, value: GokeTab.timetable) {
                    tabNavigationHost(.timetable) { screens.makeTimetableView() }
                }
                Tab(GokeTab.calendar.title, systemImage: GokeTab.calendar.systemImage, value: GokeTab.calendar) {
                    tabNavigationHost(.calendar) { screens.makeCalendarView() }
                }
                Tab(GokeTab.todo.title, systemImage: GokeTab.todo.systemImage, value: GokeTab.todo) {
                    tabNavigationHost(.todo) { screens.makeTodoView() }
                }
                Tab(GokeTab.me.title, systemImage: GokeTab.me.systemImage, value: GokeTab.me) {
                    tabNavigationHost(.me) { screens.makeMeView() }
                }
            }
        } else {
            TabView(selection: tabSelectionBinding) {
                legacyTabHost(.today) { screens.makeTodayView() }
                legacyTabHost(.timetable) { screens.makeTimetableView() }
                legacyTabHost(.calendar) { screens.makeCalendarView() }
                legacyTabHost(.todo) { screens.makeTodoView() }
                legacyTabHost(.me) { screens.makeMeView() }
            }
        }
    }

    /// Every modal sheet gets the toast host. `.quickAdd` uses the compact keyboard-docked
    /// detent with `.gokeSheet` chrome and hands off drafts directly to `TodoEditView`.
    @ViewBuilder
    private func sheetContent(for sheet: GokeSheet) -> some View {
        if case .quickAdd(let initialText, let initialDate) = sheet {
            QuickAddSheet(
                initialText: initialText,
                initialDate: initialDate,
                selectedDetent: $quickAddDetent,
                onOpenDetail: { draft in
                    pendingQuickAddHandoffDraft = draft
                    router.activeSheet = nil
                }
            )
            .gokeSheet(detents: [])
            .presentationDetents([.height(210), .medium, .large], selection: $quickAddDetent)
            .gokeToastHost()
        } else {
            screens.makeSheetContent(for: sheet)
                .gokeToastHost()
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            // Native TabView: iOS 18+ `Tab` builder (Liquid Glass on iOS 26 with scroll-down
            // minimization) and clean `.tabItem` fallback on iOS 17.
            // The tab bar is never repainted; only the root accent tint is applied.
            rootTabView
                .gokeAdaptiveTabBarMinimize()
                .safeAreaInset(edge: .top, spacing: 0) {
                    if let bootstrapError = container.bootstrapError {
                        bootstrapErrorBanner(message: bootstrapError)
                    }
                }
            .sheet(item: router.sheetBinding, onDismiss: {
                if let draft = pendingQuickAddHandoffDraft {
                    pendingQuickAddHandoffDraft = nil
                    quickAddHandoffDraft = draft
                }
            }) { sheet in
                sheetContent(for: sheet)
            }
            .sheet(item: $quickAddHandoffDraft) { draft in
                TodoEditView(draft: draft, isSheet: true)
                    .gokeSheet(detents: [.large])
                    .gokeToastHost()
            }
        }
        .onAppear {
            visitedTabs.insert(router.selectedTab)
            wireFeedbackPreferences()
        }
        .task {
            await updateManager.checkOnLaunchIfNeeded()
        }
        .sheet(isPresented: updateSheetBinding) {
            if let update = updateManager.availableUpdate {
                AppUpdateSheet(
                    update: update,
                    currentVersion: updateManager.currentVersion,
                    isAltStoreInstalled: updateManager.isAltStoreInstalled,
                    onIgnore: {
                        updateManager.ignoreCurrentUpdate()
                    },
                    onDismiss: {
                        updateManager.dismissSheet()
                    }
                )
                .gokeSheet(detents: [.medium, .large])
                .gokeToastHost()
            }
        }
        .onChange(of: router.selectedTab) { _, newTab in
            visitedTabs.insert(newTab)
        }
        .onChange(of: settingsStore.settings.hapticFeedback) { _, _ in
            wireFeedbackPreferences()
        }
        .onChange(of: settingsStore.settings.soundFeedback) { _, _ in
            wireFeedbackPreferences()
        }
    }

    private func bootstrapErrorBanner(message: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(theme.error)

            VStack(alignment: .leading, spacing: 2) {
                Text("本地数据库加载失败")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.onErrorContainer)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(theme.onErrorContainer.opacity(0.85))
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            Button(container.isBootstrapping ? "重试中" : "重试") {
                Task { await container.retryBootstrap() }
            }
            .buttonStyle(.borderedProminent)
            .tint(theme.error)
            .controlSize(.mini)
            .disabled(container.isBootstrapping)

            Button("诊断") {
                router.push(.reliability)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(theme.errorContainer)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(theme.error.opacity(0.25))
                .frame(height: 0.5)
        }
    }

    private func wireFeedbackPreferences() {
        let store = settingsStore
        GokeFeedback.isEnabledProvider = { [weak store] in
            store?.settings.hapticFeedback ?? true
        }
        GokeFeedback.isSoundEnabledProvider = { [weak store] in
            store?.settings.soundFeedback ?? true
        }
    }
}

/// Wraps each tab's `NavigationStack`: hides the system tab bar on pushed routes and hosts the global toast.
/// Unvisited tabs render a lightweight system-background placeholder until first selection or deep-link routing.
private struct GokeTabNavigationHost<Root: View>: View {
    @Binding var path: NavigationPath
    let isSelectedTab: Bool
    let isMounted: Bool
    let isToastActive: Bool
    @ViewBuilder let root: () -> Root

    @Environment(\.gokeTheme) private var theme
    @Namespace private var zoomNamespace

    private var shouldHideTabBar: Bool { !path.isEmpty }

    var body: some View {
        // Keep the lightweight NavigationStack shell mounted per tab so cold deep-links onto
        // unvisited tabs never race stack creation with NavigationPath population or tab-bar hiding,
        // while still deferring heavy root tab content construction until first visit.
        NavigationStack(path: $path) {
            Group {
                if isMounted {
                    root()
                } else {
                    theme.systemBackground
                        .ignoresSafeArea()
                }
            }
            .toolbar(shouldHideTabBar ? .hidden : .visible, for: .tabBar)
            .navigationDestination(for: GokeRoute.self) { route in
                GokeRouteDestinationView(route: route)
                    .gokeHidesTabBar()
            }
        }
        .toolbar(shouldHideTabBar ? .hidden : .visible, for: .tabBar)
        #if canImport(UIKit)
        .background {
            if #unavailable(iOS 18.0) {
                GokeTabBarVisibilityBridge(
                    isActiveTab: isSelectedTab,
                    isTabBarHidden: shouldHideTabBar
                )
                .allowsHitTesting(false)
            }
        }
        #endif
        .gokeToastHost(isActive: isToastActive)
        .environment(\.gokeZoomNamespace, zoomNamespace)
    }
}

#if canImport(UIKit)
/// Guarantees `UITabBar.isHidden` tracks pushed `NavigationPath` state on iOS 17.x where
/// SwiftUI's `.toolbar(.hidden, for: .tabBar)` can be ignored during programmatic pushes.
private struct GokeTabBarVisibilityBridge: UIViewControllerRepresentable {
    let isActiveTab: Bool
    let isTabBarHidden: Bool

    func makeUIViewController(context: Context) -> TabBarVisibilityController {
        let controller = TabBarVisibilityController()
        controller.update(isActiveTab: isActiveTab, isTabBarHidden: isTabBarHidden)
        return controller
    }

    func updateUIViewController(_ uiViewController: TabBarVisibilityController, context: Context) {
        uiViewController.update(isActiveTab: isActiveTab, isTabBarHidden: isTabBarHidden)
    }

    final class TabBarVisibilityController: UIViewController {
        private var isActiveTab: Bool = false
        private var isTabBarHidden: Bool = false
        private var hasPendingAsyncApply: Bool = false
        private weak var cachedTabBarController: UITabBarController?

        override func loadView() {
            let v = UIView(frame: .zero)
            v.isUserInteractionEnabled = false
            v.backgroundColor = .clear
            self.view = v
        }

        func update(isActiveTab: Bool, isTabBarHidden: Bool) {
            let stateChanged = self.isActiveTab != isActiveTab || self.isTabBarHidden != isTabBarHidden
            self.isActiveTab = isActiveTab
            self.isTabBarHidden = isTabBarHidden

            guard isActiveTab else { return }

            if let tbc = resolvedTabBarController() {
                let needsChange = tbc.tabBar.isHidden != isTabBarHidden
                if needsChange {
                    tbc.tabBar.isHidden = isTabBarHidden
                }
                guard stateChanged || needsChange else { return }
            } else if !stateChanged {
                return
            }

            if !hasPendingAsyncApply {
                hasPendingAsyncApply = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.hasPendingAsyncApply = false
                    self.applyIfActive()
                }
            }
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            cachedTabBarController = nil
            applyIfActive()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            applyIfActive()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            applyIfActive()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            applyIfActive()
        }

        private func applyIfActive() {
            guard isActiveTab else { return }
            guard let tbc = resolvedTabBarController() else { return }
            if tbc.tabBar.isHidden != isTabBarHidden {
                tbc.tabBar.isHidden = isTabBarHidden
            }
        }

        private func resolvedTabBarController() -> UITabBarController? {
            if let cached = cachedTabBarController {
                return cached
            }
            if let direct = tabBarController {
                cachedTabBarController = direct
                return direct
            }
            var current: UIViewController? = parent
            while let vc = current {
                if let tbc = vc as? UITabBarController {
                    cachedTabBarController = tbc
                    return tbc
                }
                if let tbc = vc.tabBarController {
                    cachedTabBarController = tbc
                    return tbc
                }
                current = vc.parent
            }
            if let root = view.window?.rootViewController,
               let found = Self.findTabBarController(in: root) {
                cachedTabBarController = found
                return found
            }
            return nil
        }

        private static func findTabBarController(in vc: UIViewController) -> UITabBarController? {
            if let tbc = vc as? UITabBarController {
                return tbc
            }
            for child in vc.children {
                if let found = findTabBarController(in: child) {
                    return found
                }
            }
            return nil
        }
    }
}

#endif
