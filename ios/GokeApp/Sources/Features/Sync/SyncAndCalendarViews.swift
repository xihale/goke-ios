import Foundation
import GokeCore
import SwiftUI
import GokeShared
#if canImport(EventKit)
    import EventKit
#endif
#if canImport(UIKit)
    import UIKit
#endif

// MARK: - Local Helpers

@MainActor
private enum SyncUIHelpers {
    static func openAppSettings() {
        #if canImport(UIKit)
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        #endif
    }

    private static let dateTimeFormat = Date.VerbatimFormatStyle(
        format: """
            \(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits) \
            \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)
            """,
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .autoupdatingCurrent,
        calendar: Calendar(identifier: .gregorian)
    )

    static func formatDateTime(millis: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(millis) / 1000.0)
        return dateTimeFormat.format(date)
    }
}

// MARK: - 2. CalendarSyncView (Apple Calendar EventKit Bidirectional Bridge)

public struct CalendarSyncView: View {
    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    @State private var authState: EventKitAuthorizationState = .notDetermined
    @State private var calendars: [EventKitCalendarInfo] = []
    @State private var calendarColors: [String: Color] = [:]
    @State private var syncEnabled: Bool = false
    @State private var exportCoursesEnabled: Bool = false
    @State private var selectedSourceIds: Set<String> = []
    @State private var targetCalendarId: String?
    @State private var linkedCount: Int = 0

    private enum FailedSyncAction {
        case requestAccess
        case ensureCalendar
        case sync
        case exportCourses
    }

    @State private var isSyncing: Bool = false
    @State private var isExportingCourses: Bool = false
    @State private var foregroundRefreshTask: Task<Void, Never>?
    @State private var lastSyncResult: EventKitSyncResult?
    @State private var bannerError: MappedGokeError?
    @State private var lastFailedAction: FailedSyncAction = .sync
    @State private var showResetLinksConfirm: Bool = false

    // MARK: - WebDAV Sync Form State
    private enum FailedWebDavAction {
        case testConnection
        case sync
        case refreshBackups
        case restoreBackup(RemoteBackupInfo)
    }

    @State private var webDavServerUrl: String = ""
    @State private var webDavUsername: String = ""
    @State private var webDavPassword: String = ""
    @State private var webDavRemotePath: String = WebDavConfig.defaultRemotePath
    @State private var webDavPassphrase: String = ""
    @State private var webDavClearPassphrase: Bool = false
    @State private var webDavAllowInsecureHttp: Bool = false
    @State private var webDavAutoSync: Bool = true
    @State private var webDavBackupKeep: Int = WebDavConfig.defaultBackupKeep
    @State private var showDisconnectWebDavConfirm: Bool = false
    @State private var pendingRestoreBackup: RemoteBackupInfo?
    @State private var lastFailedWebDavAction: FailedWebDavAction = .sync
    @State private var isWebDavExpanded: Bool = false

    public init() {}

    private var writableCalendars: [EventKitCalendarInfo] {
        calendars.filter(\.allowsContentModifications)
    }

    private var authBadge: (text: String, color: Color) {
        switch authState {
        case .fullAccess: return ("完全访问", theme.success)
        case .notDetermined: return ("未授权", theme.muted)
        case .writeOnly: return ("仅写入", theme.secondary)
        case .denied: return ("已拒绝", theme.error)
        case .restricted: return ("受限", theme.error)
        case .unavailable: return ("不可用", theme.muted)
        }
    }

    public var body: some View {
        Form {
            if let webDavError = container.webDavSync.lastError {
                GokeErrorBannerSection(
                    message: webDavError.message,
                    retryTitle: "重试",
                    onRetry: {
                        Task {
                            switch lastFailedWebDavAction {
                            case .testConnection:
                                await runWebDavTestConnection()
                            case .sync:
                                await runWebDavSync()
                            case .refreshBackups:
                                await runWebDavRefreshBackups()
                            case .restoreBackup(let backup):
                                await runWebDavRestoreBackup(backup)
                            }
                        }
                    },
                    retryDisabled: isWebDavRetryDisabled,
                    diagnosticSource: "WebDavSync",
                    diagnosticDetail: webDavError.diagnosticDetail
                )
            }

            webDavConfigSection
            if isWebDavExpanded && container.webDavSync.preferences.enabled {
                webDavActionsAndStatusSection
                webDavBackupsSection
            }

            if let bannerError {
                GokeErrorBannerSection(
                    message: bannerError.message,
                    retryTitle: "重试",
                    onRetry: {
                        Task {
                            switch lastFailedAction {
                            case .requestAccess:
                                await requestAccess()
                            case .ensureCalendar:
                                await ensureDedicatedGokeCalendar()
                            case .sync:
                                await runBidirectionalSync()
                            case .exportCourses:
                                await runExportCourses()
                            }
                        }
                    },
                    retryDisabled: isSyncing || isExportingCourses,
                    diagnosticSource: "SystemCalendarSync",
                    diagnosticDetail: bannerError.diagnosticDetail
                )
            }

            CalendarSubscriptionSection()

            permissionSection

            if authState == .fullAccess {
                syncPreferencesSection

                if syncEnabled {
                    targetCalendarSection
                    sourceCalendarsSection
                    syncActionsSection
                }
            }
        }
        .scrollContentBackground(.hidden)
        .gokeRootScreen(background: .grouped)
        .refreshable {
            let subSummary = await container.calendarSubscriptions.refreshAll(dueOnly: false)
            await reloadEventKitState()
            if container.webDavSync.preferences.enabled {
                lastFailedWebDavAction = .sync
                _ = await container.webDavSync.syncNow(manual: true)
            }
            if subSummary.hasFailures {
                actions.showToast(message: subSummary.toastMessage)
            } else if subSummary.shouldPlaySuccessFeedback {
                GokeFeedback.play(.success)
                actions.showToast(message: subSummary.toastMessage)
            }
        }
        .gokeDetailScreen(title: "同步与日历")
        .confirmationDialog(
            "重置日历同步映射？",
            isPresented: $showResetLinksConfirm,
            titleVisibility: .visible
        ) {
            Button("重置映射", role: .destructive) {
                Task {
                    await container.eventKitBridge.clearLinks()
                    linkedCount = 0
                    actions.showToast(message: "已清除本地日历同步映射")
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅清除本地映射，不会删除工课或系统日历中的已有事件。")
        }
        .confirmationDialog(
            "断开 WebDAV 同步？",
            isPresented: $showDisconnectWebDavConfirm,
            titleVisibility: .visible
        ) {
            Button("断开并清除凭据", role: .destructive) {
                Task {
                    await container.webDavSync.disconnect()
                    lastFailedWebDavAction = .sync
                    loadWebDavFormState()
                    actions.showToast(message: "已断开 WebDAV 同步并清除钥匙串凭据")
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将立即从系统钥匙串清除密码与加密口令，但不会删除本机数据或远端 WebDAV 文件。")
        }
        .confirmationDialog(
            "回滚到远端备份？",
            isPresented: Binding(
                get: { pendingRestoreBackup != nil },
                set: { isPresented in
                    if !isPresented { pendingRestoreBackup = nil }
                }
            ),
            titleVisibility: .visible
        ) {
            if let backup = pendingRestoreBackup {
                Button("确认回滚", role: .destructive) {
                    Task { await runWebDavRestoreBackup(backup) }
                }
            }
            Button("取消", role: .cancel) {
                pendingRestoreBackup = nil
            }
        } message: {
            if let backup = pendingRestoreBackup {
                Text("将使用远端快照「\(backup.fileName)」替换当前本机与远端最新快照。")
            }
        }
        .task {
            loadPersistedSelection()
            await container.webDavSync.hydrateCredentialFlags()
            loadWebDavFormState()
            await reloadEventKitState()
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            foregroundRefreshTask?.cancel()
            foregroundRefreshTask = Task {
                await reloadEventKitState()
            }
        }
        .onDisappear {
            foregroundRefreshTask?.cancel()
            foregroundRefreshTask = nil
        }
    }

    // MARK: - WebDAV Sync Sections

    private var webDavStatusBadge: (text: String, color: Color) {
        let mgr = container.webDavSync
        if mgr.isSyncing {
            return ("同步中", theme.accent)
        }
        if mgr.lastError != nil {
            return ("同步异常", theme.error)
        }
        if mgr.preferences.enabled {
            return ("已启用", theme.success)
        }
        return ("未配置", theme.muted)
    }

    private var isHttpServerUrl: Bool {
        webDavServerUrl
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .hasPrefix("http://")
    }

    private var hasValidWebDavTestInputs: Bool {
        !webDavServerUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !webDavUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isWebDavRetryDisabled: Bool {
        let mgr = container.webDavSync
        if mgr.isSyncing || mgr.isTestingConnection || mgr.isLoadingBackups || mgr.isRestoringBackup {
            return true
        }
        if case .testConnection = lastFailedWebDavAction {
            return !hasValidWebDavTestInputs
        }
        return false
    }

    private var webDavSummarySubtitle: String {
        let mgr = container.webDavSync
        if let err = mgr.lastError {
            return err.message
        }
        if mgr.preferences.lastSyncedAtMillis > 0 {
            return "上次同步 \(SyncUIHelpers.formatDateTime(millis: mgr.preferences.lastSyncedAtMillis))"
        }
        let trimmedUrl = mgr.preferences.serverUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedUrl.isEmpty {
            return trimmedUrl
        }
        return "点击展开配置 WebDAV 加密跨设备同步"
    }

    private var webDavConfigSection: some View {
        let mgr = container.webDavSync
        return Section {
            Button {
                if simplifyMotion {
                    isWebDavExpanded.toggle()
                } else {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isWebDavExpanded.toggle()
                    }
                }
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("WebDAV 跨设备同步")
                            .font(.body)
                            .foregroundStyle(theme.ink)
                        Text(webDavSummarySubtitle)
                            .font(.caption)
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text(webDavStatusBadge.text)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(webDavStatusBadge.color)
                    Image(systemName: isWebDavExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.muted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isWebDavExpanded ? "收起 WebDAV 配置" : "展开 WebDAV 配置")

            if isWebDavExpanded {
                TextField("服务器地址（例如 https://dav.jianguoyun.com/dav）", text: $webDavServerUrl)
                    #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()

                TextField("用户名 / 邮箱", text: $webDavUsername)
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()

                SecureField(
                    mgr.hasStoredPassword ? "应用密码（已保存，留空保持不变）" : "密码 / 应用专用密码",
                    text: $webDavPassword
                )

                TextField("远端目录（默认 /goke-sync）", text: $webDavRemotePath)
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()

                SecureField(
                    mgr.hasStoredPassphrase && !webDavClearPassphrase
                        ? "端到端加密口令（已设置，留空保持不变）"
                        : "端到端加密口令（可选，AES-256-GCM）",
                    text: $webDavPassphrase
                )

                if mgr.hasStoredPassphrase && !webDavClearPassphrase {
                    Button("清除已保存的加密口令", role: .destructive) {
                        webDavClearPassphrase = true
                        webDavPassphrase = ""
                    }
                    .font(.footnote)
                }

                if isHttpServerUrl || webDavAllowInsecureHttp {
                    Toggle("允许局域网明文 HTTP（仅限可信局域网）", isOn: $webDavAllowInsecureHttp)
                }

                Stepper(
                    "远端滚动备份：保留 \(webDavBackupKeep) 份",
                    value: $webDavBackupKeep,
                    in: 0...20
                )

                Button {
                    Task { await runWebDavTestConnection() }
                } label: {
                    HStack {
                        Label(
                            mgr.isTestingConnection ? "测试中..." : "测试连接",
                            systemImage: "network"
                        )
                        .foregroundStyle(theme.accent)
                        Spacer()
                        if mgr.isTestingConnection {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(mgr.isTestingConnection || !hasValidWebDavTestInputs)

                Button {
                    Task { await saveWebDavConfig() }
                } label: {
                    Label("保存 WebDAV 配置", systemImage: "checkmark.circle")
                        .foregroundStyle(theme.ink)
                }
                .disabled(
                    webDavServerUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || webDavUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || (webDavPassword.isEmpty && !mgr.hasStoredPassword)
                )
            }
        } header: {
            Text("WebDAV 跨设备加密同步")
        } footer: {
            if isWebDavExpanded {
                Text("数据保存在你自己的 WebDAV 网盘或 NAS（支持坚果云、Nextcloud、群晖等）。设置口令后将在本机使用 AES-256-GCM 加密上传，不依赖工课服务器。")
            }
        }
        .listRowBackground(theme.surface)
    }

    private var webDavActionsAndStatusSection: some View {
        let mgr = container.webDavSync
        let prefs = mgr.preferences
        return Section {
            Toggle(
                "自动同步",
                isOn: Binding(
                    get: { webDavAutoSync },
                    set: { newValue in
                        webDavAutoSync = newValue
                        mgr.setAutoSync(newValue)
                    }
                )
            )

            if prefs.lastSyncedAtMillis > 0 {
                LabeledContent("上次同步") {
                    Text(SyncUIHelpers.formatDateTime(millis: prefs.lastSyncedAtMillis))
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(theme.muted)
                }
                LabeledContent("合并统计") {
                    Text(
                        "拉取 \(prefs.lastPulledCount) · 推送 \(prefs.lastPushedCount) · 冲突 \(prefs.lastConflictCount)"
                    )
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(theme.accent)
                }
            }

            Button {
                Task { await runWebDavSync() }
            } label: {
                HStack {
                    Label {
                        Text(mgr.isSyncing ? "同步中..." : "立即同步")
                    } icon: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .gokeSpinningSymbol(isActive: mgr.isSyncing)
                    }
                    .foregroundStyle(theme.ink)
                    Spacer()
                    if mgr.isSyncing {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(mgr.isSyncing || mgr.isRestoringBackup)

            Button("断开 WebDAV 同步", role: .destructive) {
                showDisconnectWebDavConfirm = true
            }
            .disabled(mgr.isSyncing || mgr.isRestoringBackup)
        } header: {
            Text("同步控制与状态")
        }
        .listRowBackground(theme.surface)
    }

    private var webDavBackupsSection: some View {
        let mgr = container.webDavSync
        return Section {
            Button {
                Task { await runWebDavRefreshBackups() }
            } label: {
                HStack {
                    Label(
                        mgr.isLoadingBackups ? "加载中..." : "加载远端滚动备份",
                        systemImage: "clock.arrow.circlepath"
                    )
                    .foregroundStyle(theme.ink)
                    Spacer()
                    if mgr.isLoadingBackups {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(mgr.isLoadingBackups || mgr.isRestoringBackup)

            ForEach(mgr.remoteBackups) { backup in
                Button {
                    pendingRestoreBackup = backup
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(backup.fileName)
                                .font(.footnote.monospaced())
                                .foregroundStyle(theme.ink)
                            Text("点击回滚到此远端快照")
                                .font(.caption)
                                .foregroundStyle(theme.muted)
                        }
                        Spacer()
                        Image(systemName: "arrow.counterclockwise")
                            .foregroundStyle(theme.accent)
                    }
                }
                .disabled(mgr.isRestoringBackup || mgr.isSyncing)
            }
        } header: {
            Text("远端历史备份")
        } footer: {
            Text("每次跨日同步会自动在远端 backups/ 目录保留一份历史快照，用于误操作或异常后的时间点回滚。")
        }
        .listRowBackground(theme.surface)
    }

    private func loadWebDavFormState() {
        let prefs = container.webDavSync.preferences
        webDavServerUrl = prefs.serverUrl
        webDavUsername = prefs.username
        webDavPassword = ""
        webDavRemotePath = prefs.remotePath
        webDavPassphrase = ""
        webDavClearPassphrase = false
        webDavAllowInsecureHttp = prefs.allowInsecureHttp
        webDavAutoSync = prefs.autoSync
        webDavBackupKeep = prefs.remoteBackupKeep
    }

    private func saveWebDavConfig() async {
        do {
            try await container.webDavSync.saveConfiguration(
                serverUrl: webDavServerUrl,
                username: webDavUsername,
                password: webDavPassword.isEmpty ? nil : webDavPassword,
                remotePath: webDavRemotePath,
                passphrase: webDavPassphrase.isEmpty ? nil : webDavPassphrase,
                clearPassphrase: webDavClearPassphrase,
                allowInsecureHttp: webDavAllowInsecureHttp,
                autoSync: webDavAutoSync,
                remoteBackupKeep: webDavBackupKeep
            )
            webDavPassword = ""
            webDavPassphrase = ""
            webDavClearPassphrase = false
            lastFailedWebDavAction = .sync
            actions.showToast(message: "已保存 WebDAV 配置")
        } catch {
            actions.showToast(message: "保存失败：\(error.localizedDescription)")
        }
    }

    private func runWebDavTestConnection() async {
        lastFailedWebDavAction = .testConnection
        let ok = await container.webDavSync.testConnection(
            serverUrl: webDavServerUrl,
            username: webDavUsername,
            passwordInput: webDavPassword,
            remotePath: webDavRemotePath,
            allowInsecureHttp: webDavAllowInsecureHttp
        )
        if ok {
            lastFailedWebDavAction = .sync
            actions.showToast(message: "WebDAV 连接与目录写入验证成功")
        }
    }

    private func runWebDavSync() async {
        lastFailedWebDavAction = .sync
        if let outcome = await container.webDavSync.syncNow(manual: true) {
            let m = outcome.mergeResult
            actions.showToast(
                message: "WebDAV 同步完成：拉取 \(m.pulledCount) · 推送 \(m.pushedCount)"
            )
        }
    }

    private func runWebDavRefreshBackups() async {
        lastFailedWebDavAction = .refreshBackups
        await container.webDavSync.refreshRemoteBackups()
        if container.webDavSync.lastError == nil {
            lastFailedWebDavAction = .sync
        }
    }

    private func runWebDavRestoreBackup(_ backup: RemoteBackupInfo) async {
        lastFailedWebDavAction = .restoreBackup(backup)
        let ok = await container.webDavSync.restoreRemoteBackup(backup)
        pendingRestoreBackup = nil
        if ok {
            lastFailedWebDavAction = .sync
            actions.showToast(message: "已回滚到备份 \(backup.fileName)")
        }
    }

    private var permissionSection: some View {
        Section {
            LabeledContent("日历权限") {
                Text(authBadge.text)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(authBadge.color)
            }

            if authState == .notDetermined {
                Button {
                    Task { await requestAccess() }
                } label: {
                    Label("授权访问", systemImage: "calendar.badge.checkmark")
                        .foregroundStyle(theme.accent)
                }
            } else if authState == .writeOnly {
                Button {
                    Task { await requestAccess() }
                } label: {
                    Label("升级为完全访问", systemImage: "calendar.badge.checkmark")
                        .foregroundStyle(theme.accent)
                }
                Button {
                    SyncUIHelpers.openAppSettings()
                } label: {
                    Label("前往系统设置", systemImage: "gear")
                        .foregroundStyle(theme.accent)
                }
            } else if authState == .denied {
                Button {
                    SyncUIHelpers.openAppSettings()
                } label: {
                    Label("前往系统设置", systemImage: "gear")
                        .foregroundStyle(theme.accent)
                }
            }

            if let result = lastSyncResult {
                LabeledContent("上次同步") {
                    Text(
                        "推送 \(result.pushedAdded + result.pushedUpdated) · 拉取 \(result.pulledAdded + result.pulledUpdated)"
                    )
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(theme.accent)
                }
            }
        } footer: {
            switch authState {
            case .writeOnly:
                Text("当前仅为「仅写入」权限，双向同步需升级为「完全访问」。若弹窗未出现，请前往系统设置手动修改。")
            case .denied:
                Text("日历权限已被拒绝，请前往系统设置开启「完全访问」后返回。")
            case .restricted:
                Text("日历访问受系统「屏幕使用时间」或设备管理策略限制，无法修改授权。")
            default:
                EmptyView()
            }
        }
        .listRowBackground(theme.surface)
    }

    private var syncPreferencesSection: some View {
        let hasCurrentSemester = container.liveSnapshot.currentSemester != nil
        return Section {
            Toggle(
                "系统日历双向同步",
                isOn: Binding(
                    get: { syncEnabled },
                    set: { newValue in
                        withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                            syncEnabled = newValue
                        }
                        persistSelection()
                        if newValue {
                            actions.showToast(message: "请先确认写入日历（或创建专属 Goke 日历），再点击「立即同步」")
                            Task { await container.refreshEventKitObserverLifecycle() }
                        } else {
                            container.stopEventKitObserver()
                        }
                    }
                )
            )

            if syncEnabled {
                Toggle(
                    "同步课程表到系统日历",
                    isOn: Binding(
                        get: { hasCurrentSemester && exportCoursesEnabled },
                        set: { newValue in
                            guard hasCurrentSemester else {
                                actions.showToast(message: "请先在「课表与学期」创建学期后再同步课表")
                                return
                            }
                            exportCoursesEnabled = newValue
                            persistSelection()
                            if newValue {
                                Task { await runExportCourses() }
                            }
                        }
                    )
                )
                .disabled(!hasCurrentSemester)
            }
        } footer: {
            if syncEnabled {
                if !hasCurrentSemester {
                    Text("当前暂无学期，请先在「课表与学期」创建学期后再同步或导出课表。开启同步后系统日历与工课可能重复提醒，建议仅保留一侧。")
                } else {
                    Text("开启后系统日历与工课可能重复提醒，建议仅保留一侧")
                }
            }
        }
        .listRowBackground(theme.surface)
    }

    private func calendarDotColor(for cal: EventKitCalendarInfo) -> Color {
        if let color = calendarColors[cal.id] {
            return color
        }
        let hash = abs(cal.id.hashValue)
        return theme.courseColor(index: hash).barColor
    }

    private var targetCalendarSection: some View {
        Section {
            if writableCalendars.isEmpty {
                ContentUnavailableView(
                    "未找到可写入日历",
                    systemImage: "calendar.badge.exclamationmark",
                    description: Text("请先在系统日历中启用账户")
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(writableCalendars, id: \.id) { cal in
                    let selected = targetCalendarId == cal.id
                    Button {
                        withAnimation(GokeMotion.press(reduceMotion: simplifyMotion)) {
                            targetCalendarId = cal.id
                        }
                        persistSelection()
                    } label: {
                        HStack(spacing: GokeSpacing.md) {
                            Image(systemName: "circle.fill")
                                .font(GokeTypography.caption)
                                .foregroundStyle(calendarDotColor(for: cal))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(cal.title)
                                    .font(.body)
                                    .foregroundStyle(theme.ink)
                                if !cal.sourceTitle.isEmpty {
                                    Text(cal.sourceTitle)
                                        .font(.caption)
                                        .foregroundStyle(theme.muted)
                                }
                            }

                            Spacer()

                            if cal.isDefault {
                                Text("默认")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }

                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(theme.accent)
                                    .transition(simplifyMotion ? .opacity : .scale(scale: 0.7).combined(with: .opacity))
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .foregroundStyle(theme.ink)
                }
            }

            Button {
                Task { await ensureDedicatedGokeCalendar() }
            } label: {
                Label("创建专属 Goke 日历", systemImage: "calendar.badge.plus")
                    .foregroundStyle(theme.ink)
            }
        } header: {
            Text("写入日历")
        }
        .listRowBackground(theme.surface)
    }

    private var sourceCalendarsSection: some View {
        Section {
            ForEach(calendars, id: \.id) { cal in
                Toggle(
                    isOn: Binding(
                        get: { selectedSourceIds.contains(cal.id) },
                        set: { isIncluded in
                            if isIncluded {
                                selectedSourceIds.insert(cal.id)
                            } else {
                                selectedSourceIds.remove(cal.id)
                            }
                            persistSelection()
                        }
                    )
                ) {
                    HStack(spacing: GokeSpacing.sm) {
                        Image(systemName: "circle.fill")
                            .font(GokeTypography.caption)
                            .foregroundStyle(calendarDotColor(for: cal))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(cal.title)
                                .font(.body)
                                .foregroundStyle(theme.ink)
                            if !cal.sourceTitle.isEmpty {
                                Text(cal.sourceTitle)
                                    .font(.caption)
                                    .foregroundStyle(theme.muted)
                            }
                        }
                        if !cal.allowsContentModifications {
                            Text("只读")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            HStack {
                Text("拉取日历")
                Spacer()
                Text("已选 \(selectedSourceIds.count)")
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(GokeMotion.snappy(reduceMotion: simplifyMotion), value: selectedSourceIds.count)
                    .foregroundStyle(theme.muted)
            }
            .textCase(nil)
        }
        .listRowBackground(theme.surface)
    }

    private var syncActionsSection: some View {
        Section {
            Button {
                Task { await runBidirectionalSync() }
            } label: {
                HStack {
                    Label {
                        Text(isSyncing ? "同步中..." : "立即同步")
                    } icon: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .gokeSpinningSymbol(isActive: isSyncing)
                    }
                    .foregroundStyle(theme.ink)
                    Spacer()
                    if isSyncing {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(isSyncing || isExportingCourses)

            Button {
                Task { await runExportCourses() }
            } label: {
                HStack {
                    Label(
                        isExportingCourses ? "导出中..." : "导出课表",
                        systemImage: "calendar.badge.plus"
                    )
                    .foregroundStyle(theme.ink)
                    Spacer()
                    if isExportingCourses {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(isSyncing || isExportingCourses || container.liveSnapshot.currentSemester == nil)

            if linkedCount > 0 {
                Button("重置同步映射", role: .destructive) {
                    showResetLinksConfirm = true
                }
            }
        } footer: {
            if container.liveSnapshot.currentSemester == nil {
                Text("当前暂无学期，创建学期后即可将课表导出到系统日历。")
            }
        }
        .listRowBackground(theme.surface)
    }

    // MARK: - Actions & Persistence

    private func loadPersistedSelection() {
        let defaults = container.appGroup.userDefaults
        if let savedSources = defaults.stringArray(forKey: EventKitSyncStorageKeys.sourceCalendarIds) {
            selectedSourceIds = Set(savedSources)
        }
        targetCalendarId = defaults.string(forKey: EventKitSyncStorageKeys.targetCalendarId)
        syncEnabled = EventKitSyncEligibility.isSyncEnabled(in: defaults)
        exportCoursesEnabled = defaults.bool(forKey: EventKitSyncStorageKeys.exportCourses)
    }

    private func persistSelection() {
        let defaults = container.appGroup.userDefaults
        defaults.set(Array(selectedSourceIds).sorted(), forKey: EventKitSyncStorageKeys.sourceCalendarIds)
        defaults.set(targetCalendarId, forKey: EventKitSyncStorageKeys.targetCalendarId)
        defaults.set(syncEnabled, forKey: EventKitSyncStorageKeys.syncEnabled)
        defaults.set(exportCoursesEnabled, forKey: EventKitSyncStorageKeys.exportCourses)
        let orchestrator = container.backgroundOrchestrator
        let currentSettings = settingsStore.settings
        Task {
            await orchestrator.scheduleMaintenanceIfNeeded(settings: currentSettings)
        }
    }

    private func reloadEventKitState() async {
        let status = await container.eventKitBridge.authorizationStatus()
        guard !Task.isCancelled else { return }
        authState = status
        await container.refreshEventKitObserverLifecycle()
        guard !Task.isCancelled else { return }
        let links = await container.eventKitBridge.loadLinks()
        guard !Task.isCancelled else { return }
        linkedCount = links.count
        if status == .fullAccess {
            let fetchedCalendars = await container.eventKitBridge.listCalendars()
            guard !Task.isCancelled else { return }
            calendars = fetchedCalendars
            calendarColors = Self.loadSystemCalendarColors()
            if targetCalendarId == nil || !writableCalendars.contains(where: { $0.id == targetCalendarId }) {
                targetCalendarId = writableCalendars.first(where: \.isDefault)?.id ?? writableCalendars.first?.id
            }
        } else {
            calendars = []
            calendarColors = [:]
        }
    }

    private static func loadSystemCalendarColors() -> [String: Color] {
        #if canImport(EventKit)
            let store = EKEventStore()
            var map: [String: Color] = [:]
            for ekCal in store.calendars(for: .event) {
                if let cg = ekCal.cgColor {
                    map[ekCal.calendarIdentifier] = Color(cgColor: cg)
                }
            }
            return map
        #else
            return [:]
        #endif
    }

    private func requestAccess() async {
        bannerError = nil
        do {
            _ = try await container.eventKitBridge.requestFullAccess()
            await reloadEventKitState()
        } catch {
            lastFailedAction = .requestAccess
            bannerError = GokeErrorMapper.map(error, fallback: "获取系统日历权限失败，请稍后重试")
        }
    }

    private func ensureDedicatedGokeCalendar() async {
        bannerError = nil
        do {
            let created = try await container.eventKitBridge.ensureGokeCalendar(title: "Goke")
            await reloadEventKitState()
            targetCalendarId = created.id
            persistSelection()
            actions.showToast(message: "已就绪专属「\(created.title)」系统日历")
        } catch {
            lastFailedAction = .ensureCalendar
            bannerError = GokeErrorMapper.map(error, fallback: "创建专属系统日历失败，请稍后重试")
        }
    }

    private func runBidirectionalSync() async {
        isSyncing = true
        bannerError = nil
        defer { isSyncing = false }

        do {
            let result = try await container.eventKitBridge.syncBidirectional(
                snapshot: container.snapshot,
                sourceCalendarIds: Array(selectedSourceIds),
                targetCalendarId: targetCalendarId,
                defaultBlockMinutes: settingsStore.settings.defaultBlockMinutes
            )
            lastSyncResult = result
            linkedCount = await container.eventKitBridge.loadLinks().count
            if !result.changeSet.isEmpty {
                _ = await actions.commit(result.changeSet, label: "系统日历同步", record: false, undoable: false)
            } else {
                actions.showToast(
                    message: "系统日历同步完成：推送 \(result.pushedAdded + result.pushedUpdated) 项"
                )
            }
        } catch {
            lastFailedAction = .sync
            bannerError = GokeErrorMapper.map(error, fallback: "系统日历同步失败，请稍后重试")
        }
    }

    private func runExportCourses() async {
        isExportingCourses = true
        bannerError = nil
        defer { isExportingCourses = false }

        do {
            let count = try await container.eventKitBridge.exportCourses(
                snapshot: container.snapshot,
                semester: container.liveSnapshot.currentSemester,
                toCalendarId: targetCalendarId
            )
            linkedCount = await container.eventKitBridge.loadLinks().count
            actions.showToast(message: "已导出 \(count) 节课程到系统日历")
        } catch {
            lastFailedAction = .exportCourses
            bannerError = GokeErrorMapper.map(error, fallback: "导出课程到系统日历失败，请稍后重试")
        }
    }
}
