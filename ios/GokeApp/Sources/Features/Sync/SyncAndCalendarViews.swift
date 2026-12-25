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

private enum SyncCalendarStorageKeys {
    static let sourceCalendarIds = "app.goke.ios.calendarSync.sourceIds.v1"
    static let targetCalendarId = "app.goke.ios.calendarSync.targetId.v1"
    static let syncEnabled = "app.goke.ios.calendarSync.enabled.v1"
    static let exportCourses = "app.goke.ios.calendarSync.exportCourses.v1"
}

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
    @State private var lastSyncResult: EventKitSyncResult?
    @State private var bannerError: MappedGokeError?
    @State private var lastFailedAction: FailedSyncAction = .sync
    @State private var showResetLinksConfirm: Bool = false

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
            await reloadEventKitState()
        }
        .gokeDetailScreen(title: "系统日历同步")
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
        .task {
            loadPersistedSelection()
            await reloadEventKitState()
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
        if let savedSources = defaults.stringArray(forKey: SyncCalendarStorageKeys.sourceCalendarIds) {
            selectedSourceIds = Set(savedSources)
        }
        targetCalendarId = defaults.string(forKey: SyncCalendarStorageKeys.targetCalendarId)
        if defaults.object(forKey: SyncCalendarStorageKeys.syncEnabled) != nil {
            syncEnabled = defaults.bool(forKey: SyncCalendarStorageKeys.syncEnabled)
        } else {
            // Backward compatibility: auto-enable if user already selected calendars before this toggle existed.
            syncEnabled = !selectedSourceIds.isEmpty || targetCalendarId != nil
        }
        exportCoursesEnabled = defaults.bool(forKey: SyncCalendarStorageKeys.exportCourses)
    }

    private func persistSelection() {
        let defaults = container.appGroup.userDefaults
        defaults.set(Array(selectedSourceIds).sorted(), forKey: SyncCalendarStorageKeys.sourceCalendarIds)
        defaults.set(targetCalendarId, forKey: SyncCalendarStorageKeys.targetCalendarId)
        defaults.set(syncEnabled, forKey: SyncCalendarStorageKeys.syncEnabled)
        defaults.set(exportCoursesEnabled, forKey: SyncCalendarStorageKeys.exportCourses)
        let orchestrator = container.backgroundOrchestrator
        let currentSettings = settingsStore.settings
        Task {
            await orchestrator.scheduleMaintenanceIfNeeded(settings: currentSettings)
        }
    }

    private func reloadEventKitState() async {
        authState = await container.eventKitBridge.authorizationStatus()
        linkedCount = await container.eventKitBridge.loadLinks().count
        if authState == .fullAccess {
            calendars = await container.eventKitBridge.listCalendars()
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
