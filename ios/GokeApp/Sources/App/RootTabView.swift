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

    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(\.gokeTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    /// Tracks tabs that have been mounted at least once so cold launch only instantiates
    /// the active tab (`.timetable` by default) instead of constructing all 5 root tabs upfront.
    @State private var visitedTabs: Set<GokeTab> = [.timetable]
    @State private var updateManager = AppUpdateManager.shared

    init(screens: GokeRootScreensWiring = GokeRootScreensWiring()) {
        self.screens = screens
    }

    private func isTabMounted(_ tab: GokeTab) -> Bool {
        visitedTabs.contains(tab) || router.selectedTab == tab || !router.path(for: tab).isEmpty
    }

    /// Tabs are covered by a modal sheet when this is non-nil; the sheet hosts its own toast.
    private var tabsCoveredBySheet: Bool {
        router.modalSheetBinding.wrappedValue != nil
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

    private func tabHost<Root: View>(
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
        .tabItem {
            Label(tab.title, systemImage: tab.systemImage)
        }
        .tag(tab)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            // Native TabView: system tab bar (Liquid Glass on iOS 26, standard material before).
            // The tab bar is never repainted; only the accent tint is applied.
            TabView(selection: tabSelectionBinding) {
                tabHost(.today) { screens.makeTodayView() }
                tabHost(.timetable) { screens.makeTimetableView() }
                tabHost(.calendar) { screens.makeCalendarView() }
                tabHost(.todo) { screens.makeTodoView() }
                tabHost(.me) { screens.makeMeView() }
            }
            .tint(theme.accent)
            .gokeAdaptiveTabBarMinimize()
            // Attached to the TabView sibling (NOT the enclosing ZStack) so modal sheets never shadow
            // inner sheets presented from the sibling GokeOverlaySheetContainer (QuickAdd).
            .sheet(item: router.modalSheetBinding) { sheet in
                screens.makeSheetContent(for: sheet)
                    .gokeToastHost()
                    .tint(theme.accent)
            }

            // Keyboard-docked QuickAdd overlay (item-retaining: stays rendered through crisp 0.16s exit).
            // TODO(Phase 2): replaced by a native `.sheet` once QuickAddSheet sets its own detents.
            GokeOverlaySheetContainer(
                item: router.activeQuickAddSheet,
                scrimAlpha: 0.22,
                cornerRadius: GokeRadius.lg,
                onDismiss: {
                    router.dismissSheet()
                }
            ) { quickAddSheet in
                screens.makeSheetContent(for: quickAddSheet)
                    .tint(theme.accent)
            }
            .zIndex(30)
        }
        .onAppear {
            visitedTabs.insert(router.selectedTab)
            wireFeedbackPreferences()
        }
        .task {
            await updateManager.checkOnLaunchIfNeeded()
        }
        .sheet(isPresented: $updateManager.isSheetPresented) {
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
            }
        }
        .onChange(of: router.selectedTab) { _, newTab in
            visitedTabs.insert(newTab)
        }
        .onChange(of: settingsStore.settings.hapticFeedback) { _, _ in
            wireFeedbackPreferences()
        }
        .onChange(of: settingsStore.settings.soundFeedback) { oldValue, newValue in
            wireFeedbackPreferences()
            if !oldValue && newValue {
                GokeFeedback.previewSound()
            }
        }
        .onChange(of: theme) { _, newTheme in
            #if canImport(UIKit)
            GokeChromeAppearance.apply(theme: newTheme, colorScheme: colorScheme)
            #endif
        }
        .onChange(of: colorScheme) { _, newScheme in
            #if canImport(UIKit)
            GokeChromeAppearance.apply(theme: theme, colorScheme: newScheme)
            #endif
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
        .background(
            GokeTabBarVisibilityBridge(
                isActiveTab: isSelectedTab,
                isTabBarHidden: shouldHideTabBar
            )
            .allowsHitTesting(false)
        )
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

// MARK: - Accent-only Bar Chrome

#if canImport(UIKit)
/// Applies only the accent tint to UIKit bars. Bar backgrounds, shadows, and title colors are
/// intentionally left to the system (default blur on iOS 17–25, Liquid Glass + scroll-edge on iOS 26).
@MainActor
enum GokeChromeAppearance {
    private static var lastAccent: GokeTheme?

    /// Launch-time fast path: configures global `UIAppearance` tint proxies before any bar mounts.
    static func applyProxies(theme: GokeTheme) {
        apply(theme: theme, colorScheme: nil, updateLiveRoots: false)
    }

    static func apply(theme: GokeTheme, colorScheme: ColorScheme? = nil, updateLiveRoots: Bool = true) {
        let accentColor = UIColor(theme.accent)
        UINavigationBar.appearance().tintColor = accentColor
        UITabBar.appearance().tintColor = accentColor

        guard updateLiveRoots, lastAccent != theme else {
            lastAccent = theme
            return
        }
        lastAccent = theme
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                if let root = window.rootViewController {
                    applyLiveTint(in: root, accentColor: accentColor)
                }
            }
        }
    }

    private static func applyLiveTint(in vc: UIViewController, accentColor: UIColor) {
        if let nav = vc as? UINavigationController {
            nav.navigationBar.tintColor = accentColor
        }
        if let tab = vc as? UITabBarController {
            tab.tabBar.tintColor = accentColor
        }
        for child in vc.children {
            applyLiveTint(in: child, accentColor: accentColor)
        }
        if let presented = vc.presentedViewController {
            applyLiveTint(in: presented, accentColor: accentColor)
        }
    }
}
#endif
