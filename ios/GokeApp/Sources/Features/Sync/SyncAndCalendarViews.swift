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

    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    static func formatDateTime(millis: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(millis) / 1000.0)
        return dateTimeFormatter.string(from: date)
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

    @State private var isSyncing: Bool = false
    @State private var isExportingCourses: Bool = false
    @State private var lastSyncResult: EventKitSyncResult?
    @State private var errorMessage: String?
    @State private var showResetLinksConfirm: Bool = false

    public init() {}

    private var writableCalendars: [EventKitCalendarInfo] {
        calendars.filter(\.allowsContentModifications)
    }

    private var authBadge: (text: String, tone: GokeBadge.Tone) {
        switch authState {
        case .fullAccess: return ("完全访问", .success)
        case .notDetermined: return ("未授权", .muted)
        case .writeOnly: return ("仅写入", .secondary)
        case .denied: return ("已拒绝", .error)
        case .restricted: return ("受限", .error)
        case .unavailable: return ("不可用", .muted)
        }
    }

    public var body: some View {
        Form {
            if let errorMessage {
                Section {
                    Label {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(theme.error)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(theme.error)
                    }
                }
                .listRowBackground(theme.errorContainer)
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
        .gokePaperListStyle()
        .refreshable {
            await reloadEventKitState()
        }
        .navigationTitle("系统日历同步")
        #if os(iOS)
        .toolbar(.hidden, for: .tabBar)
        #endif
        .alert("重置日历同步映射？", isPresented: $showResetLinksConfirm) {
            Button("取消", role: .cancel) {}
            Button("重置映射", role: .destructive) {
                Task {
                    await container.eventKitBridge.clearLinks()
                    linkedCount = 0
                    actions.showToast(message: "已清除本地日历同步映射")
                }
            }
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
                GokeBadge(authBadge.text, tone: authBadge.tone)
            }

            if authState == .notDetermined || authState == .writeOnly {
                Button {
                    Task { await requestAccess() }
                } label: {
                    Label("授权访问", systemImage: "calendar.badge.checkmark")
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
                    Text("推送 \(result.pushedAdded + result.pushedUpdated) · 拉取 \(result.pulledAdded + result.pulledUpdated)")
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(theme.accent)
                }
            }
        }
        .listRowBackground(theme.surface)
    }

    private var syncPreferencesSection: some View {
        Section {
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
                            Task { await runBidirectionalSync() }
                        }
                    }
                )
            )

            if syncEnabled {
                Toggle(
                    "同步课程表到系统日历",
                    isOn: Binding(
                        get: { exportCoursesEnabled },
                        set: { newValue in
                            exportCoursesEnabled = newValue
                            persistSelection()
                            if newValue, container.liveSnapshot.currentSemester != nil {
                                Task { await runExportCourses() }
                            }
                        }
                    )
                )
            }
        } footer: {
            if syncEnabled {
                Text("开启后系统日历与工课可能重复提醒，建议仅保留一侧")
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
                GokeEmptyState(
                    systemImage: "calendar.badge.exclamationmark",
                    title: "未找到可写入日历",
                    subtitle: "请先在系统日历中启用账户"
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
                            Circle()
                                .fill(calendarDotColor(for: cal))
                                .frame(width: 10, height: 10)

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
                                GokeBadge("默认", tone: .muted)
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
                    .buttonStyle(.mintRow)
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
                Toggle(isOn: Binding(
                    get: { selectedSourceIds.contains(cal.id) },
                    set: { isIncluded in
                        if isIncluded {
                            selectedSourceIds.insert(cal.id)
                        } else {
                            selectedSourceIds.remove(cal.id)
                        }
                        persistSelection()
                    }
                )) {
                    HStack(spacing: GokeSpacing.sm) {
                        Circle()
                            .fill(calendarDotColor(for: cal))
                            .frame(width: 10, height: 10)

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
                            GokeBadge("只读", tone: .muted)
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
        errorMessage = nil
        do {
            _ = try await container.eventKitBridge.requestFullAccess()
            await reloadEventKitState()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func ensureDedicatedGokeCalendar() async {
        errorMessage = nil
        do {
            let created = try await container.eventKitBridge.ensureGokeCalendar(title: "Goke")
            await reloadEventKitState()
            targetCalendarId = created.id
            persistSelection()
            actions.showToast(message: "已就绪专属「\(created.title)」系统日历")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runBidirectionalSync() async {
        isSyncing = true
        errorMessage = nil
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
                _ = await actions.commit(result.changeSet, label: "系统日历同步")
            } else {
                actions.showToast(
                    message: "系统日历同步完成：推送 \(result.pushedAdded + result.pushedUpdated) 项"
                )
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runExportCourses() async {
        isExportingCourses = true
        errorMessage = nil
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
            errorMessage = error.localizedDescription
        }
    }
}
