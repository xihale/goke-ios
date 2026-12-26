import Foundation
import GokeCore
import GokeShared
import SwiftUI
#if canImport(CoreImage)
    import CoreImage
    import CoreImage.CIFilterBuiltins
#endif
#if canImport(PhotosUI)
    import PhotosUI
#endif
#if canImport(UIKit)
    import UIKit
#endif
#if canImport(UniformTypeIdentifiers)
    import UniformTypeIdentifiers
#endif
#if canImport(UserNotifications)
    import UserNotifications
#endif
#if canImport(os)
    import os
#endif

// MARK: - Shared Settings UI Helpers

private enum NotificationPermissionState: Sendable, Equatable {
    case notDetermined
    case denied
    case authorized
}

@MainActor
private enum SettingsUIHelpers {
    static func openAppSettings() {
        #if canImport(UIKit)
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        #endif
    }

    static func notificationPermissionState() async -> NotificationPermissionState {
        #if canImport(UserNotifications)
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            switch settings.authorizationStatus {
            case .notDetermined:
                return .notDetermined
            case .denied:
                return .denied
            case .authorized, .provisional, .ephemeral:
                return .authorized
            @unknown default:
                return .denied
            }
        #else
            return .notDetermined
        #endif
    }

    private static let dateTimeFormat = Date.VerbatimFormatStyle(
        format: """
            \(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits) \
            \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)
            """,
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .autoupdatingCurrent,
        calendar: Calendar(identifier: .gregorian)
    )

    private static let backupStampFormat = Date.VerbatimFormatStyle(
        format: """
            \(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits)-\
            \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)
            """,
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .autoupdatingCurrent,
        calendar: Calendar(identifier: .gregorian)
    )

    private static let fileSizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    static func formatDateTime(millis: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(millis) / 1000.0)
        return dateTimeFormat.format(date)
    }

    static func formatBackupStamp(date: Date = Date()) -> String {
        backupStampFormat.format(date)
    }

    static func formatFileSize(_ bytes: Int64) -> String {
        fileSizeFormatter.string(fromByteCount: bytes)
    }

    static func entityTypeLabel(_ type: EntityType) -> String {
        switch type {
        case .SEMESTER: "学期"
        case .COURSE: "课程"
        case .EXCEPTION: "调停课"
        case .EVENT: "日程"
        case .TASK: "待办"
        case .LIST: "清单"
        case .FOCUS_SESSION: "专注"
        }
    }

    static func sourceLabel(_ raw: String) -> String {
        switch Source(rawValue: raw) {
        case .MANUAL: "手动"
        case .IMPORT: "导入"
        case .PARCEL: "快递"
        case .AI: "AI"
        case .CODE: "脚本"
        case nil: raw
        }
    }

}

// MARK: - 1. AppearanceSettingsView (delegates to unified PreferencesSettingsView)

public struct AppearanceSettingsView: View {
    public init() {}

    public var body: some View {
        PreferencesSettingsView()
    }
}

// MARK: - 1b. PreferencesSettingsView (显示与交互)

public struct PreferencesSettingsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(GokePerformanceMode.userDefaultsKey) private var performanceModeRaw: String = GokePerformanceMode.auto
        .rawValue

    private let blockDurationPresets = [15, 20, 25, 30, 45, 60, 90, 120]

    public init() {}

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    private var darkModeBinding: Binding<DarkMode> {
        Binding(
            get: { settingsStore.settings.darkMode },
            set: { newMode in
                withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                    settingsStore.update { $0.darkMode = newMode }
                }
            }
        )
    }

    private var selectedPerformanceMode: GokePerformanceMode {
        GokePerformanceMode(rawValue: performanceModeRaw) ?? .auto
    }

    private var fluencyStatusSummary: String? {
        guard selectedPerformanceMode != .powerSaver else { return nil }
        guard performance.isDegraded || performance.shouldDisableGlassAndBlur || performance.shouldSimplifyMotion else {
            return nil
        }
        var reasons: [String] = []
        if performance.isLowPowerModeEnabled { reasons.append("低电量") }
        if performance.isThermallyThrottled { reasons.append("设备发热") }
        if performance.isLowMemoryDevice { reasons.append("内存优化") }
        if performance.reduceTransparency { reasons.append("降低透明度") }
        if performance.reduceMotion { reasons.append("减弱动态效果") }
        guard !reasons.isEmpty else { return nil }
        return "已自动降级：\(reasons.joined(separator: "、"))"
    }

    private func friendlyModeDescription(_ mode: GokePerformanceMode) -> String {
        switch mode {
        case .auto: "低电量或发热时自动精简"
        case .standard: "完整视觉与动效"
        case .powerSaver: "精简模糊与动效"
        }
    }

    public var body: some View {
        Form {
            darkModeSection
            scheduleSection
            todoSection
            feedbackSection
            fluencySection
        }
        .scrollContentBackground(.hidden)
        .gokeRootScreen(background: .grouped)
        .scrollDismissesKeyboard(.interactively)
        .gokeDetailScreen(title: "显示与交互")
        .onChange(of: settingsStore.settings) { _, _ in
            actions.refreshSideEffects(snapshot: container.liveSnapshot, triggerSync: false)
        }
    }

    private var darkModeSection: some View {
        Section {
            Picker("外观", selection: darkModeBinding) {
                Text("跟随系统").tag(DarkMode.SYSTEM)
                Text("浅色").tag(DarkMode.LIGHT)
                Text("深色").tag(DarkMode.DARK)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("外观")
        } footer: {
            Text("“跟随系统”将与 iOS 的浅色/深色外观保持一致。")
        }
    }

    private var scheduleSection: some View {
        Section("课表与日历") {
            Toggle(
                "课表显示教师",
                isOn: Binding(
                    get: { settingsStore.settings.showTeacher },
                    set: { val in settingsStore.update { $0.showTeacher = val } }
                )
            )

            Toggle(
                "周一作为一周开始",
                isOn: Binding(
                    get: { settingsStore.settings.weekStartsMonday },
                    set: { val in settingsStore.update { $0.weekStartsMonday = val } }
                )
            )
        }
    }

    private var blockMinutesOptions: [Int] {
        let current = settingsStore.settings.defaultBlockMinutes
        return blockDurationPresets.contains(current)
            ? blockDurationPresets
            : (blockDurationPresets + [current]).sorted()
    }

    private var todoSection: some View {
        Section {
            Picker(
                "默认时间块时长",
                selection: Binding(
                    get: { settingsStore.settings.defaultBlockMinutes },
                    set: { val in settingsStore.update { $0.defaultBlockMinutes = val } }
                )
            ) {
                ForEach(blockMinutesOptions, id: \.self) { mins in
                    Text("\(mins) 分钟").tag(mins)
                }
            }
            .pickerStyle(.menu)

            Stepper(
                value: Binding(
                    get: { settingsStore.settings.defaultBlockMinutes },
                    set: { val in settingsStore.update { $0.defaultBlockMinutes = val } }
                ),
                in: 5...240,
                step: 5
            ) {
                LabeledContent("微调时长") {
                    Text("\(settingsStore.settings.defaultBlockMinutes) 分钟")
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
            }

            Toggle(
                isOn: Binding(
                    get: { settingsStore.settings.swapSwipe },
                    set: { val in settingsStore.update { $0.swapSwipe = val } }
                )
            ) {
                Text("交换滑动方向")
            }
        } header: {
            Text("待办与手势")
        } footer: {
            Text("开启后：左滑完成，右滑改期")
        }
    }

    private var feedbackSection: some View {
        Section {
            Toggle(
                "震动反馈",
                isOn: Binding(
                    get: { settingsStore.settings.hapticFeedback },
                    set: { val in
                        settingsStore.update { $0.hapticFeedback = val }
                        if val {
                            GokeFeedback.previewHaptic()
                        }
                    }
                )
            )

            Toggle(
                "音效反馈",
                isOn: Binding(
                    get: { settingsStore.settings.soundFeedback },
                    set: { val in
                        settingsStore.update { $0.soundFeedback = val }
                        if val {
                            GokeFeedback.previewSound()
                        }
                    }
                )
            )
        } header: {
            Text("交互反馈")
        } footer: {
            Text("震动用于长按、拖拽与滑动提交；音效在完成待办时播放轻提示音。")
        }
    }

    private var fluencySection: some View {
        Section {
            Picker("显示模式", selection: $performanceModeRaw) {
                ForEach(GokePerformanceMode.allCases) { mode in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(mode.displayName)
                        Text(friendlyModeDescription(mode))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .tag(mode.rawValue)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("显示与流畅度")
        } footer: {
            if let summary = fluencyStatusSummary {
                Text(summary)
            }
        }
    }
}

// MARK: - 2. ReminderSettingsView

public struct ReminderSettingsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(ReminderChime.userDefaultsKey) private var selectedChimeRaw: String = ReminderChime.systemDefault
        .rawValue

    @State private var authSnapshot: ReminderAuthorizationSnapshot = .denied
    @State private var notificationPermState: NotificationPermissionState = .notDetermined
    @State private var showNotificationSettingsAlert: Bool = false
    @State private var showAllPlannedReminders: Bool = false
    @State private var plannedReminders: [PlannedReminder] = []
    @State private var liveActivitiesEnabled: Bool = false
    @State private var activeLiveCourseId: String?
    @State private var isRescheduling: Bool = false
    @State private var settingsRescheduleTask: Task<Void, Never>?

    private let courseLeadOptions = [0, 5, 10, 15, 20, 30, 45, 60]
    private let examLeadOptions = [0, 15, 30, 60, 120, 180, 1440, 2880]
    private let quickLeadOptions = [0, 5, 10, 15, 30, 60, 120, 1440]

    public init() {}

    private var selectedChime: ReminderChime {
        ReminderChime(rawValue: selectedChimeRaw) ?? .systemDefault
    }

    private var digestTimeBinding: Binding<Date> {
        Binding(
            get: {
                LocalDate.today()
                    .atTime(hour: settingsStore.settings.digestHour, minute: settingsStore.settings.digestMinute)
                    .toDate()
            },
            set: { newDate in
                let ldt = LocalDateTime.fromDate(newDate)
                settingsStore.update {
                    $0.digestHour = ldt.hour
                    $0.digestMinute = ldt.minute
                }
            }
        )
    }

    private var eveningDigestTimeBinding: Binding<Date> {
        Binding(
            get: {
                LocalDate.today()
                    .atTime(
                        hour: settingsStore.settings.eveningDigestHour,
                        minute: settingsStore.settings.eveningDigestMinute
                    )
                    .toDate()
            },
            set: { newDate in
                let ldt = LocalDateTime.fromDate(newDate)
                settingsStore.update {
                    $0.eveningDigestHour = ldt.hour
                    $0.eveningDigestMinute = ldt.minute
                }
            }
        )
    }

    public var body: some View {
        Form {
            permissionSection
            reminderSwitchesSection
            quickAddRemindSection
            alertChimeAndSnoozeSection
            dailyDigestSection
            liveActivitySection
            upcomingQueueSection
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .gokeKeyboardDoneToolbar()
        .gokeRootScreen(background: .grouped)
        .gokeDetailScreen(title: "提醒与通知")
        .alert("通知权限已关闭", isPresented: $showNotificationSettingsAlert) {
            Button("前往系统设置") {
                SettingsUIHelpers.openAppSettings()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("系统通知权限已被拒绝，请前往系统设置开启通知后再接收提醒。")
        }
        .task {
            await refreshStatusAndPlan()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await refreshStatusAndPlan() }
            }
        }
        .onChange(of: settingsStore.settings) { _, newSettings in
            settingsRescheduleTask?.cancel()
            settingsRescheduleTask = Task {
                _ = await container.reminderScheduler.reschedule(
                    snapshot: container.snapshot,
                    settings: newSettings,
                    force: true
                )
                guard !Task.isCancelled else { return }
                await refreshStatusAndPlan()
            }
        }
        .onDisappear {
            settingsRescheduleTask?.cancel()
            settingsRescheduleTask = nil
        }
    }

    private var permissionSection: some View {
        Section {
            LabeledContent("通知权限") {
                Label(
                    authSnapshot.isAuthorized ? "已开启" : (notificationPermState == .denied ? "已拒绝" : "未授权"),
                    systemImage: authSnapshot.isAuthorized ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
                )
                .font(.subheadline)
                .foregroundStyle(authSnapshot.isAuthorized ? theme.success : theme.error)
            }
            .alignmentGuide(.listRowSeparatorLeading) { dimensions in
                dimensions[.leading]
            }

            if !authSnapshot.isAuthorized {
                if notificationPermState == .notDetermined {
                    Button("开启通知权限") {
                        Task {
                            _ = try? await container.reminderScheduler.requestAuthorization()
                            await refreshStatusAndPlan()
                        }
                    }
                } else {
                    Button("前往系统设置开启通知") {
                        SettingsUIHelpers.openAppSettings()
                    }
                }
            }

            NavigationLink(value: GokeRoute.reliability) {
                Label("权限与自检", systemImage: "checkmark.shield")
            }
        }
    }

    private func ensureNotificationPermissionIfNeeded(enabled: Bool) {
        guard enabled, !authSnapshot.isAuthorized else { return }
        if notificationPermState == .denied {
            showNotificationSettingsAlert = true
            return
        }
        Task {
            _ = try? await container.reminderScheduler.requestAuthorization()
            await refreshStatusAndPlan()
            if !authSnapshot.isAuthorized && notificationPermState == .denied {
                showNotificationSettingsAlert = true
            }
        }
    }

    private var reminderSwitchesSection: some View {
        Section {
            Toggle(
                "上课提醒",
                isOn: Binding(
                    get: { settingsStore.settings.remindCourse },
                    set: { val in
                        settingsStore.update { $0.remindCourse = val }
                        ensureNotificationPermissionIfNeeded(enabled: val)
                    }
                )
            )

            if settingsStore.settings.remindCourse {
                NavigationLink {
                    ReminderLeadMultiPickerView(
                        title: "提前时间",
                        options: courseLeadOptions,
                        selected: Binding(
                            get: { settingsStore.settings.effectiveCourseRemindMinutes },
                            set: { list in
                                let normalized = Reminders.normalize(list)
                                guard let first = normalized.first else { return }
                                settingsStore.update {
                                    $0.courseRemindMinutes = first
                                    $0.courseRemindMinutesList = normalized
                                }
                            }
                        )
                    )
                } label: {
                    LabeledContent("提前时间") {
                        Text(formatLeadSummary(settingsStore.settings.effectiveCourseRemindMinutes))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            Toggle(
                "考试提醒",
                isOn: Binding(
                    get: { settingsStore.settings.remindExam },
                    set: { val in
                        settingsStore.update { $0.remindExam = val }
                        ensureNotificationPermissionIfNeeded(enabled: val)
                    }
                )
            )

            if settingsStore.settings.remindExam {
                NavigationLink {
                    ReminderLeadMultiPickerView(
                        title: "提前时间",
                        options: examLeadOptions,
                        selected: Binding(
                            get: { settingsStore.settings.effectiveExamRemindMinutes },
                            set: { list in
                                let normalized = Reminders.normalize(list)
                                guard !normalized.isEmpty else { return }
                                settingsStore.update {
                                    $0.examRemindMinutesList = normalized
                                }
                            }
                        )
                    )
                } label: {
                    LabeledContent("提前时间") {
                        Text(formatLeadSummary(settingsStore.settings.effectiveExamRemindMinutes))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Toggle(
                    "临考强提醒",
                    isOn: Binding(
                        get: { settingsStore.settings.examRemindPersistent },
                        set: { val in settingsStore.update { $0.examRemindPersistent = val } }
                    )
                )
            }

            Toggle(
                "待办提醒",
                isOn: Binding(
                    get: { settingsStore.settings.remindTask },
                    set: { val in
                        settingsStore.update { $0.remindTask = val }
                        ensureNotificationPermissionIfNeeded(enabled: val)
                    }
                )
            )

            Toggle(
                "日程提醒",
                isOn: Binding(
                    get: { settingsStore.settings.remindEvent },
                    set: { val in
                        settingsStore.update { $0.remindEvent = val }
                        ensureNotificationPermissionIfNeeded(enabled: val)
                    }
                )
            )
        } header: {
            Text("提醒类型")
        } footer: {
            if settingsStore.settings.remindExam && settingsStore.settings.examRemindPersistent {
                Text("考前 2 小时内使用强提醒")
            }
        }
    }

    private var quickAddRemindSection: some View {
        let qCfg = settingsStore.settings.quickAddConfig
        let kw = qCfg.normalizedKeyword.isEmpty ? QuickAddConfig.defaultRemindKeyword : qCfg.normalizedKeyword
        let isModified = qCfg != .default

        return Section {
            LabeledContent("关键词") {
                TextField(
                    QuickAddConfig.defaultRemindKeyword,
                    text: Binding(
                        get: { settingsStore.settings.quickRemindKeyword },
                        set: { raw in
                            let cleaned =
                                raw
                                .replacingOccurrences(of: #"[\s!！#@/]"#, with: "", options: .regularExpression)
                            let limited = String(cleaned.prefix(8))
                            settingsStore.update { $0.quickRemindKeyword = limited }
                        }
                    )
                )
                .multilineTextAlignment(.trailing)
                .foregroundStyle(theme.accent)
            }

            NavigationLink {
                ReminderLeadMultiPickerView(
                    title: "提前时间",
                    options: quickLeadOptions,
                    selected: Binding(
                        get: { qCfg.effectiveRemindMinutes },
                        set: { list in
                            let normalized = Reminders.normalize(list)
                            guard !normalized.isEmpty else { return }
                            settingsStore.update { $0.quickRemindMinutesList = normalized }
                        }
                    )
                )
            } label: {
                LabeledContent("提前时间") {
                    Text(formatLeadSummary(qCfg.effectiveRemindMinutes))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Toggle(
                "「\(kw)!」强提醒",
                isOn: Binding(
                    get: { settingsStore.settings.quickRemindBangPersistent },
                    set: { val in settingsStore.update { $0.quickRemindBangPersistent = val } }
                )
            )

            if settingsStore.settings.quickRemindBangPersistent {
                NavigationLink {
                    ReminderLeadMultiPickerView(
                        title: "强提醒提前",
                        options: quickLeadOptions,
                        selected: Binding(
                            get: { qCfg.effectivePersistentRemindMinutes },
                            set: { list in
                                let normalized = Reminders.normalize(list)
                                guard !normalized.isEmpty else { return }
                                settingsStore.update { $0.quickRemindPersistentMinutesList = normalized }
                            }
                        )
                    )
                } label: {
                    LabeledContent("强提醒提前") {
                        Text(formatLeadSummary(qCfg.effectivePersistentRemindMinutes))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            if isModified {
                Button("恢复默认") {
                    settingsStore.update {
                        $0.quickRemindKeyword = QuickAddConfig.defaultRemindKeyword
                        $0.quickRemindMinutesList = QuickAddConfig.defaultRemindMinutes
                        $0.quickRemindPersistentMinutesList = QuickAddConfig.defaultRemindMinutes
                        $0.quickRemindBangPersistent = true
                    }
                    actions.showToast(message: "已恢复默认配置")
                }
                .foregroundStyle(theme.accent)
            }
        } header: {
            Text("提醒简写")
        } footer: {
            Text("输入「\(kw)」触发提醒，「\(kw)!」触发强提醒")
        }
    }

    private func formatLeadSummary(_ list: [Int]) -> String {
        let normalized = Reminders.normalize(list)
        guard !normalized.isEmpty else { return "未设置" }
        return normalized.map { m in
            m == 0 ? "准时" : "提前\(ReminderScheduler.formatLeadTime(m))"
        }.joined(separator: "、")
    }

    private var alertChimeAndSnoozeSection: some View {
        Section {
            ForEach(ReminderChime.allCases) { chime in
                let isSelected = selectedChime == chime
                HStack(spacing: 12) {
                    Button {
                        selectedChimeRaw = chime.rawValue
                        chime.playPreview()
                        Task {
                            _ = await container.reminderScheduler.reschedule(
                                snapshot: container.snapshot,
                                settings: settingsStore.settings,
                                force: true
                            )
                        }
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(chime.displayName)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                Text(chime.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(theme.accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if chime != .silent {
                        Button {
                            chime.playPreview()
                        } label: {
                            Image(systemName: "speaker.wave.2")
                                .font(.subheadline)
                                .foregroundStyle(theme.accent)
                                .frame(width: 36, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("试听\(chime.displayName)")
                    }
                }
            }

            Button {
                let sampleTarget = LocalDateTime.now().addingMinutes(25)
                let samplePayload = QuickSnoozePayload(
                    entityId: plannedReminders.first?.entityId ?? "",
                    category: plannedReminders.first?.category ?? .course,
                    title: plannedReminders.first?.title ?? "高等数学（上）",
                    subtitle: plannedReminders.first?.subtitle ?? "08:30–10:05 · 教3-201",
                    body: plannedReminders.first?.body ?? "25分钟后上课 · 教3-201",
                    targetAt: plannedReminders.first?.targetAt ?? sampleTarget,
                    timeSensitive: plannedReminders.first?.timeSensitive ?? false,
                    deepLink: plannedReminders.first?.deepLink ?? "goke://today"
                )
                NotificationCenter.default.post(
                    name: .gokePresentQuickSnooze,
                    object: nil,
                    userInfo: ["payload": samplePayload]
                )
            } label: {
                Label("预览稍后提醒", systemImage: "alarm")
                    .foregroundStyle(.primary)
            }
        } header: {
            Text("提示音")
        }
    }

    private var eveningPreviewBody: String {
        let tomorrow = LocalDate.today().addingDays(1)
        let items = AgendaEngine.forDay(
            snapshot: container.liveSnapshot,
            date: tomorrow,
            defaultBlockMinutes: settingsStore.settings.defaultBlockMinutes,
            includeDoneTasks: false
        )
        return DigestPlanner.formatBody(items: items, kind: .evening) ?? DigestPlanner.sampleEveningPreviewBody
    }

    private var dailyDigestSection: some View {
        let eveningTimeLabel = DigestPlanner.formatTime(
            hour: settingsStore.settings.eveningDigestHour,
            minute: settingsStore.settings.eveningDigestMinute
        )
        return Section("每日摘要") {
            Toggle(
                isOn: Binding(
                    get: { settingsStore.settings.dailyDigest },
                    set: { val in
                        settingsStore.update { $0.dailyDigest = val }
                        ensureNotificationPermissionIfNeeded(enabled: val)
                    }
                )
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("晨间今日摘要")
                    Text("每天早上汇总当天课程与待办")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if settingsStore.settings.dailyDigest {
                DatePicker("摘要时间", selection: digestTimeBinding, displayedComponents: .hourAndMinute)
            }

            Toggle(
                isOn: Binding(
                    get: { settingsStore.settings.eveningDigest },
                    set: { val in
                        settingsStore.update { $0.eveningDigest = val }
                        ensureNotificationPermissionIfNeeded(enabled: val)
                    }
                )
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("晚间明日预告")
                    Text("每晚提前预告次日首节课时间与教室")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if settingsStore.settings.eveningDigest {
                DatePicker("预告时间", selection: eveningDigestTimeBinding, displayedComponents: .hourAndMinute)

                VStack(alignment: .leading, spacing: 6) {
                    Text("通知预览")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(DigestKind.evening.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(eveningTimeLabel)
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Text(eveningPreviewBody)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(.secondarySystemGroupedBackground))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color(.separator).opacity(0.35), lineWidth: 0.5)
                    )
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var backgroundRefreshStatusText: (label: String, isAvailable: Bool) {
        #if canImport(UIKit)
            switch UIApplication.shared.backgroundRefreshStatus {
            case .available:
                return ("已开启", true)
            case .denied:
                return ("已关闭", false)
            case .restricted:
                return ("受系统限制", false)
            @unknown default:
                return ("未知", false)
            }
        #else
            return ("不可用", false)
        #endif
    }

    private var liveActivitySection: some View {
        let bgRefresh = backgroundRefreshStatusText
        return Section {
            Toggle(
                "灵动岛课程提醒",
                isOn: Binding(
                    get: { settingsStore.liveActivityEnabled },
                    set: { enabled in
                        settingsStore.liveActivityEnabled = enabled
                        Task {
                            if enabled {
                                await container.liveActivityManager.sync(snapshot: container.snapshot)
                            } else {
                                await container.liveActivityManager.endAll()
                            }
                            liveActivitiesEnabled = await container.liveActivityManager.areActivitiesEnabled()
                            activeLiveCourseId = await container.liveActivityManager.activeCourseId()
                        }
                    }
                )
            )

            LabeledContent("实时活动权限") {
                Text(liveActivitiesEnabled ? "已开启" : "未开启")
                    .foregroundStyle(liveActivitiesEnabled ? theme.success : theme.muted)
            }

            LabeledContent("后台 App 刷新") {
                Text(bgRefresh.label)
                    .foregroundStyle(bgRefresh.isAvailable ? theme.success : theme.modified)
            }

            LabeledContent("当前状态") {
                let statusText: String = {
                    if !settingsStore.liveActivityEnabled {
                        return "已关闭"
                    }
                    if !liveActivitiesEnabled {
                        return "待系统开启"
                    }
                    return activeLiveCourseId != nil ? "正在显示课程" : "待命中"
                }()
                Text(statusText)
                    .foregroundStyle(
                        settingsStore.liveActivityEnabled && liveActivitiesEnabled && activeLiveCourseId != nil
                            ? theme.accent
                            : .secondary
                    )
            }

            if settingsStore.liveActivityEnabled && liveActivitiesEnabled {
                Button("立即检查并更新课程状态") {
                    Task {
                        liveActivitiesEnabled = await container.liveActivityManager.areActivitiesEnabled()
                        activeLiveCourseId = await container.liveActivityManager.activeCourseId()
                        guard liveActivitiesEnabled else {
                            actions.showToast(message: "请在系统设置中开启实时活动")
                            return
                        }
                        await container.liveActivityManager.sync(snapshot: container.snapshot)
                        activeLiveCourseId = await container.liveActivityManager.activeCourseId()
                        await container.backgroundOrchestrator.scheduleNextRefresh(snapshot: container.liveSnapshot)
                        if let errorMessage = await LiveActivityReconciler.shared.lastError {
                            #if canImport(os)
                                Logger(subsystem: "app.goke.ios", category: "LiveActivity")
                                    .error("Manual Live Activity check failed: \(errorMessage, privacy: .public)")
                            #endif
                            actions.showToast(message: "实时活动启动失败：\(errorMessage)")
                        } else {
                            actions.showToast(
                                message: activeLiveCourseId != nil ? "已启动或更新课堂实时活动" : "未来 45 分钟内暂无课程"
                            )
                        }
                    }
                }

                if activeLiveCourseId != nil {
                    Button("结束当前实时活动", role: .destructive) {
                        Task {
                            await container.liveActivityManager.endAll()
                            activeLiveCourseId = nil
                            await container.backgroundOrchestrator.scheduleNextRefresh(snapshot: container.liveSnapshot)
                            actions.showToast(message: "已结束当前实时活动")
                        }
                    }
                }
            }

            if !liveActivitiesEnabled || !bgRefresh.isAvailable {
                Button("前往系统设置开启权限") {
                    SettingsUIHelpers.openAppSettings()
                }
            }
        } header: {
            Text("灵动岛与后台刷新")
        } footer: {
            Text("开启后，开课前 45 分钟会在锁屏与灵动岛显示课程时间与教室；同时开启系统「后台 App 刷新」可保持提醒队列与小组件持续校准。")
        }
    }

    private var upcomingQueueSection: some View {
        let visiblePlanned = showAllPlannedReminders ? plannedReminders : Array(plannedReminders.prefix(6))
        return Section {
            if plannedReminders.isEmpty {
                ContentUnavailableView("未来 7 天暂无提醒", systemImage: "bell.slash")
                    .listRowBackground(Color.clear)
            } else {
                ForEach(visiblePlanned, id: \.identifier) { item in
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.body)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(item.body)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("\(item.fireAt.month)/\(item.fireAt.day) \(item.fireAt.time.description)")
                                .font(.footnote)
                                .monospacedDigit()
                                .foregroundStyle(theme.accent)
                            HStack(spacing: 4) {
                                if item.category == .exam {
                                    Text("考试")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(theme.tertiary)
                                }
                                if item.timeSensitive {
                                    Text("强提醒")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(theme.secondary)
                                }
                            }
                        }
                    }
                }

                if plannedReminders.count > 6 {
                    Button {
                        showAllPlannedReminders.toggle()
                    } label: {
                        Text(showAllPlannedReminders ? "收起列表" : "展开全部 \(plannedReminders.count) 条提醒")
                            .foregroundStyle(theme.accent)
                    }
                }
            }

            Button {
                Task { await forceReschedule() }
            } label: {
                HStack {
                    Text(isRescheduling ? "校准中..." : "重新校准")
                    if isRescheduling {
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(isRescheduling)
        } header: {
            Text("即将提醒（\(plannedReminders.count)）")
        } footer: {
            if !showAllPlannedReminders && plannedReminders.count > 6 {
                Text("仅显示最近 6 条，共 \(plannedReminders.count) 条未来 7 天提醒")
            }
        }
    }

    private func refreshStatusAndPlan() async {
        authSnapshot = await container.reminderScheduler.authorizationStatus()
        notificationPermState = await SettingsUIHelpers.notificationPermissionState()
        liveActivitiesEnabled = await container.liveActivityManager.areActivitiesEnabled()
        activeLiveCourseId = await container.liveActivityManager.activeCourseId()
        plannedReminders = container.reminderScheduler.planReminders(
            snapshot: container.snapshot,
            settings: settingsStore.settings
        )
    }

    private func forceReschedule() async {
        isRescheduling = true
        defer { isRescheduling = false }
        let scheduled = await container.reminderScheduler.reschedule(
            snapshot: container.snapshot,
            settings: settingsStore.settings,
            force: true
        )
        await refreshStatusAndPlan()
        actions.showToast(message: "已重新校准 \(scheduled) 条本地提醒")
    }
}

// MARK: - 3. DataManagementView

public struct DataManagementView: View {
    private typealias BackupFileItem = BackupFileMetadata

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme

    @State private var backupFiles: [BackupFileItem] = []
    @State private var exportJSONURL: URL?
    @State private var exportICSURL: URL?
    @State private var exportXLSXURL: URL?
    @State private var exportJSONError: String?
    @State private var exportICSError: String?
    @State private var exportXLSXError: String?
    @State private var exportRetryToken: Int = 0
    @State private var isPreparingExports: Bool = false
    @State private var isCreatingBackup: Bool = false
    @State private var showResetPrefsConfirm: Bool = false
    @State private var pendingDeleteBackup: BackupFileItem?

    private let backupKeepPresets = [7, 14, 30]

    private var backupKeepOptions: [Int] {
        let current = settingsStore.settings.backupKeep
        return backupKeepPresets.contains(current)
            ? backupKeepPresets
            : (backupKeepPresets + [current]).sorted()
    }

    public init() {}

    private var live: AppSnapshot { container.liveSnapshot }

    public var body: some View {
        List {
            Group {
                storageStatsSection
                exportSection
                importAndHistorySection
                autoBackupSection
                localBackupsListSection
                resetSection
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .gokeRootScreen(background: .grouped)
        .gokeDetailScreen(title: "数据与备份")
        .confirmationDialog(
            "恢复默认偏好设置？",
            isPresented: $showResetPrefsConfirm,
            titleVisibility: .visible
        ) {
            Button("恢复默认", role: .destructive) {
                settingsStore.reset()
                actions.refreshSideEffects(snapshot: container.liveSnapshot, triggerSync: false)
                actions.showToast(message: "已恢复默认应用偏好设置")
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅重置外观、提醒与显示偏好，不会删除课表、日程或待办数据。")
        }
        .confirmationDialog(
            "删除本地备份？",
            isPresented: Binding(
                get: { pendingDeleteBackup != nil },
                set: { if !$0 { pendingDeleteBackup = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let file = pendingDeleteBackup {
                Button("删除「\(file.name)」", role: .destructive) {
                    GokeHaptics.destructiveConfirm()
                    pendingDeleteBackup = nil
                    let fileURL = file.url
                    Task {
                        do {
                            try await Task.detached(priority: .userInitiated) {
                                try DataExportFileService.deleteBackupFile(at: fileURL)
                            }.value
                            await reloadBackupFiles()
                            actions.showToast(message: "已删除本地备份")
                        } catch {
                            container.recordError(source: "DataManagement.DeleteBackup", error: error)
                            await reloadBackupFiles()
                            actions.showToast(message: "删除本地备份失败：\(error.localizedDescription)")
                        }
                    }
                }
            }
            Button("取消", role: .cancel) {
                pendingDeleteBackup = nil
            }
        } message: {
            Text("删除后将无法通过该本地备份恢复数据。")
        }
        .task(id: "\(container.snapshotRevision)-\(exportRetryToken)") {
            await reloadBackupFiles()
            await prepareExportFiles()
        }
    }

    private var storageStatsSection: some View {
        Section("数据概览") {
            LabeledContent("学期") {
                Text("\(live.semesters.count)")
                    .monospacedDigit()
            }
            LabeledContent("课程") {
                Text("\(live.courses.count)")
                    .monospacedDigit()
            }
            LabeledContent("日程") {
                Text("\(live.events.count)")
                    .monospacedDigit()
            }
            LabeledContent("待办") {
                Text("\(live.tasks.count)")
                    .monospacedDigit()
            }
        }
    }

    private var exportSection: some View {
        let hasCurrentSemester = live.currentSemester != nil
        return Section {
            Button {
                router.present(.timetableExport())
            } label: {
                LabeledContent {
                    if !hasCurrentSemester {
                        Text("需先创建学期")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } label: {
                    Label("课表快传与导出图片", systemImage: "qrcode")
                        .foregroundStyle(hasCurrentSemester ? .primary : .secondary)
                }
            }
            .disabled(!hasCurrentSemester)

            if let xlsxURL = exportXLSXURL {
                ShareLink(item: xlsxURL) {
                    Label("导出 Excel (.xlsx)", systemImage: "tablecells")
                        .foregroundStyle(.primary)
                }
            } else if let xlsxError = exportXLSXError, !isPreparingExports {
                exportErrorRow(
                    title: "导出 Excel (.xlsx)",
                    systemImage: "tablecells",
                    errorMessage: xlsxError
                )
            } else {
                LabeledContent {
                    Text(hasCurrentSemester ? (isPreparingExports ? "准备中..." : "暂无课表数据") : "需先创建学期")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } label: {
                    Label("导出 Excel (.xlsx)", systemImage: "tablecells")
                        .foregroundStyle(.secondary)
                }
            }

            if let icsURL = exportICSURL {
                ShareLink(item: icsURL) {
                    Label("导出日历 (.ics)", systemImage: "calendar.badge.plus")
                        .foregroundStyle(.primary)
                }
            } else if let icsError = exportICSError, !isPreparingExports {
                exportErrorRow(
                    title: "导出日历 (.ics)",
                    systemImage: "calendar.badge.plus",
                    errorMessage: icsError
                )
            } else {
                LabeledContent {
                    Text(isPreparingExports ? "准备中..." : "暂不可用")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } label: {
                    Label("导出日历 (.ics)", systemImage: "calendar.badge.plus")
                        .foregroundStyle(.secondary)
                }
            }

            if let jsonURL = exportJSONURL {
                ShareLink(item: jsonURL) {
                    Label("导出备份 (JSON)", systemImage: "doc.badge.arrow.up")
                        .foregroundStyle(.primary)
                }
            } else if let jsonError = exportJSONError, !isPreparingExports {
                exportErrorRow(
                    title: "导出备份 (JSON)",
                    systemImage: "doc.badge.arrow.up",
                    errorMessage: jsonError
                )
            } else {
                LabeledContent {
                    Text(isPreparingExports ? "准备中..." : "暂不可用")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } label: {
                    Label("导出备份 (JSON)", systemImage: "doc.badge.arrow.up")
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("导出与分享")
        } footer: {
            if !hasCurrentSemester {
                Text("当前尚未创建学期，请先在「课表与学期」创建学期后再导出课表图片、快传链接或 Excel 表格。")
            }
        }
    }

    private var importAndHistorySection: some View {
        Section("导入") {
            NavigationLink(value: GokeRoute.importFile()) {
                Label("导入文件", systemImage: "square.and.arrow.down")
            }

            NavigationLink(value: GokeRoute.shareImport()) {
                Label("通过分享链接/口令导入", systemImage: "link.badge.plus")
            }
        }
    }

    private var autoBackupSection: some View {
        Section("自动备份") {
            Toggle(
                "每天自动备份",
                isOn: Binding(
                    get: { settingsStore.settings.autoBackup },
                    set: { val in settingsStore.update { $0.autoBackup = val } }
                )
            )

            if settingsStore.settings.autoBackup {
                Picker(
                    "保留份数",
                    selection: Binding(
                        get: { settingsStore.settings.backupKeep },
                        set: { val in settingsStore.update { $0.backupKeep = val } }
                    )
                ) {
                    ForEach(backupKeepOptions, id: \.self) { count in
                        Text("\(count) 份").tag(count)
                    }
                }
                .pickerStyle(.menu)

                Stepper(
                    value: Binding(
                        get: { settingsStore.settings.backupKeep },
                        set: { val in settingsStore.update { $0.backupKeep = val } }
                    ),
                    in: 1...365
                ) {
                    LabeledContent("微调份数") {
                        Text("\(settingsStore.settings.backupKeep) 份")
                            .monospacedDigit()
                            .contentTransition(.numericText())
                    }
                }
            }

            Button {
                Task { await createLocalBackupNow() }
            } label: {
                Label("立即备份", systemImage: "plus.circle")
                    .foregroundStyle(isCreatingBackup ? .secondary : .primary)
            }
            .disabled(isCreatingBackup)
        }
    }

    private var localBackupsListSection: some View {
        Section {
            if backupFiles.isEmpty {
                ContentUnavailableView("暂无本地备份", systemImage: "externaldrive")
                    .listRowBackground(Color.clear)
            } else {
                ForEach(backupFiles) { file in
                    NavigationLink(value: GokeRoute.importFile(url: file.url)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.name)
                                .font(.body)
                                .monospacedDigit()
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(SettingsUIHelpers.formatFileSize(file.sizeBytes))
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            pendingDeleteBackup = file
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
        } header: {
            Text("本地备份（\(backupFiles.count)）")
        } footer: {
            if !backupFiles.isEmpty {
                Text("轻点恢复，左滑删除")
            }
        }
    }

    private var resetSection: some View {
        Section {
            Button("恢复默认偏好设置", role: .destructive) {
                showResetPrefsConfirm = true
            }
        }
    }

    private func exportErrorRow(
        title: String,
        systemImage: String,
        errorMessage: String
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Label(title, systemImage: systemImage)
                    .foregroundStyle(.primary)
                Text("准备失败：\(errorMessage)")
                    .font(.caption)
                    .foregroundStyle(theme.error)
                    .lineLimit(3)
            }

            Spacer(minLength: 8)

            Button("重试") {
                exportRetryToken += 1
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .disabled(isPreparingExports)
        }
        .padding(.vertical, 2)
    }

    private func prepareExportFiles() async {
        guard !Task.isCancelled else { return }
        isPreparingExports = true

        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let today = LocalDate.today().description
        let fullSnapshot = container.snapshot
        let liveSnapshot = container.liveSnapshot
        let includeTeacher = settingsStore.settings.showTeacher

        let result = await Task.detached(priority: .userInitiated) {
            DataExportFileService.prepareExportFiles(
                fullSnapshot: fullSnapshot,
                liveSnapshot: liveSnapshot,
                includeTeacher: includeTeacher,
                nowMillis: nowMillis,
                dateStamp: today
            )
        }.value

        guard !Task.isCancelled else { return }
        isPreparingExports = false

        exportJSONURL = result.json.url
        exportICSURL = result.ics.url
        exportXLSXURL = result.xlsx.url
        exportJSONError = result.json.errorMessage
        exportICSError = result.ics.errorMessage
        exportXLSXError = result.xlsx.errorMessage

        if let jsonErr = result.json.errorMessage {
            container.recordError(source: "DataManagement.Export.JSON", summary: jsonErr)
        }
        if let icsErr = result.ics.errorMessage {
            container.recordError(source: "DataManagement.Export.ICS", summary: icsErr)
        }
        if let xlsxErr = result.xlsx.errorMessage {
            container.recordError(source: "DataManagement.Export.XLSX", summary: xlsxErr)
        }
    }

    private func createLocalBackupNow() async {
        guard !isCreatingBackup else { return }
        isCreatingBackup = true
        defer { isCreatingBackup = false }

        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let stamp = SettingsUIHelpers.formatBackupStamp()
        let appGroup = container.appGroup
        let snapshot = container.snapshot
        do {
            let url = try await Task.detached(priority: .userInitiated) {
                try DataExportFileService.createLocalBackup(
                    snapshot: snapshot,
                    nowMillis: nowMillis,
                    stamp: stamp,
                    directory: appGroup.backupsDirectoryURL
                )
            }.value
            await reloadBackupFiles()
            actions.showToast(message: "已保存本地备份：\(url.lastPathComponent)")
        } catch {
            actions.showToast(message: "创建备份失败：\(error.localizedDescription)")
        }
    }

    private func reloadBackupFiles() async {
        guard !Task.isCancelled else { return }
        let appGroup = container.appGroup
        let items = await Task.detached(priority: .userInitiated) {
            DataExportFileService.listBackupFiles(in: appGroup.backupsDirectoryURL)
        }.value
        guard !Task.isCancelled else { return }
        backupFiles = items
    }
}

private struct ReminderLeadMultiPickerView: View {
    let title: String
    let options: [Int]
    @Binding var selected: [Int]
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme

    var body: some View {
        Form {
            Section {
                ForEach(options, id: \.self) { minutes in
                    let isSelected = selected.contains(minutes)
                    Button {
                        toggle(minutes)
                    } label: {
                        HStack {
                            Text(minutes == 0 ? "准时提醒" : "提前 \(ReminderScheduler.formatLeadTime(minutes))")
                                .monospacedDigit()
                                .foregroundStyle(.primary)
                            Spacer()
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(theme.accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                Text("可多选，至少保留 1 项")
            }
        }
        .scrollContentBackground(.hidden)
        .gokeRootScreen(background: .grouped)
        .gokeDetailScreen(title: title)
    }

    private func toggle(_ minutes: Int) {
        var set = Set(selected)
        if set.contains(minutes) {
            guard set.count > 1 else {
                actions.showToast(message: "至少保留 1 项提前时间")
                return
            }
            set.remove(minutes)
        } else {
            set.insert(minutes)
        }
        selected = Reminders.normalize(Array(set))
    }
}

// MARK: - 4. ImportFileView

public struct ImportFileView: View {
    private static let maxImportBytes = 10 * 1024 * 1024

    private enum ParsedPayload: Sendable {
        case backup(ExportBundle, filename: String)
        case sharedTimetable(SharedTimetableImport, filename: String, warnings: [String])
        case ics(IcsCalendar, filename: String, warnings: [String])
        case xlsx(TimetableImport, filename: String, warnings: [String], autoSemester: Semester?)
        case courseCsv(TimetableImport, filename: String, warnings: [String], autoSemester: Semester?)
        case easHtml(TimetableImport, filename: String, warnings: [String], autoSemester: Semester?)
        case wakeup(WakeUpImport, filename: String, warnings: [String])
    }

    private enum IcsImportMode: String, CaseIterable, Identifiable, Sendable {
        case timetable
        case eventsAndTasks

        var id: String { rawValue }
        var title: String {
            switch self {
            case .timetable: "当作课表"
            case .eventsAndTasks: "导入为日程与待办"
            }
        }
    }

    public let initialURL: URL?
    public let targetSemesterId: String?

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(AppRouter.self) private var router
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var showFileImporter: Bool = false
    @State private var templateCSVURL: URL?
    @State private var templateCSVError: String?
    @State private var parsedPayload: ParsedPayload?
    @State private var icsMode: IcsImportMode = .eventsAndTasks
    @State private var updateWeek1Monday: Bool = false
    @State private var applyWakeUpSemesterMetadata: Bool = false
    @State private var applySharedSemesterMetadata: Bool = false
    @State private var isLoadingFile: Bool = false
    @State private var targetMode: ImportTargetMode = .existingSemester
    @State private var selectedSemesterId: String = ""
    @State private var replaceImported: Bool = false
    @State private var referenceTableName: String = ""
    @State private var isImporting: Bool = false
    @State private var errorMessage: String?
    @State private var showReplaceConfirm: Bool = false
    @State private var preRestoreFailedBundle: ExportBundle?
    @State private var preRestoreFailedMessage: String?

    public init(initialURL: URL? = nil, targetSemesterId: String? = nil) {
        self.initialURL = initialURL
        self.targetSemesterId = targetSemesterId
    }

    private var activeSemesters: [Semester] {
        ImportDestinationPlanner.sortedActiveSemesters(from: container.liveSnapshot)
    }

    private var effectiveTargetMode: ImportTargetMode {
        if activeSemesters.isEmpty && targetMode == .existingSemester {
            return .autoPrimary
        }
        return targetMode
    }

    private var selectedExistingSemester: Semester? {
        activeSemesters.first { $0.id == selectedSemesterId }
            ?? container.liveSnapshot.currentSemester
            ?? activeSemesters.first
    }

    public var body: some View {
        Form {
            Group {
                if let errorMessage {
                    GokeErrorBannerSection(
                        message: errorMessage,
                        retryTitle: "重新选择文件",
                        onRetry: parsedPayload == nil ? { showFileImporter = true } : nil
                    )
                }

                if let payload = parsedPayload {
                    switch payload {
                    case .backup(let bundle, let filename):
                        backupSections(bundle: bundle, filename: filename)
                    case .sharedTimetable(let imported, let filename, let warnings):
                        sharedTimetableSections(imported: imported, filename: filename, warnings: warnings)
                    case .ics(let calendar, let filename, let warnings):
                        icsSections(calendar: calendar, filename: filename, warnings: warnings)
                    case .xlsx(let imported, let filename, let warnings, let autoSemester):
                        timetableSections(
                            imported: imported,
                            kindLabel: "Excel 课表 (.xlsx)",
                            filename: filename,
                            warnings: warnings,
                            autoSemester: autoSemester
                        )
                    case .courseCsv(let imported, let filename, let warnings, let autoSemester):
                        timetableSections(
                            imported: imported,
                            kindLabel: "CSV 课表 (.csv)",
                            filename: filename,
                            warnings: warnings,
                            autoSemester: autoSemester
                        )
                    case .easHtml(let imported, let filename, let warnings, let autoSemester):
                        timetableSections(
                            imported: imported,
                            kindLabel: "教务离线网页 (.html)",
                            filename: filename,
                            warnings: warnings,
                            autoSemester: autoSemester
                        )
                    case .wakeup(let imported, let filename, let warnings):
                        wakeupSections(imported: imported, filename: filename, warnings: warnings)
                    }
                } else if !isLoadingFile {
                    importHubSections
                }
            }
        }
        .scrollContentBackground(.hidden)
        .gokeRootScreen(background: .grouped)
        .overlay {
            if isLoadingFile {
                ProgressView("正在解析文件...")
            }
        }
        .gokeDetailScreen(title: "导入文件")
        .toolbar {
            if parsedPayload != nil || errorMessage != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("选择文件") {
                        showFileImporter = true
                    }
                }
            }
        }
        #if canImport(UniformTypeIdentifiers)
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [
                    .json,
                    .commaSeparatedText,
                    .html,
                    UTType(filenameExtension: "ics") ?? .calendarEvent,
                    UTType(filenameExtension: "xlsx") ?? .data,
                    UTType(filenameExtension: "wakeup_schedule") ?? .data,
                    .plainText,
                    .data,
                ],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        loadFile(at: url)
                    }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
        #endif
        .confirmationDialog(
            "确认完全覆盖本地数据？",
            isPresented: $showReplaceConfirm,
            titleVisibility: .visible
        ) {
            Button("覆盖恢复", role: .destructive) {
                if case .backup(let bundle, _) = parsedPayload {
                    Task { await replaceWithBackup(bundle) }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将先保存一份恢复前快照，再用备份覆盖当前全部数据，并清空操作历史。")
        }
        .alert(
            "无法保存恢复前快照",
            isPresented: Binding(
                get: { preRestoreFailedBundle != nil },
                set: {
                    if !$0 {
                        preRestoreFailedBundle = nil
                        preRestoreFailedMessage = nil
                    }
                }
            )
        ) {
            Button("重试") {
                if let bundle = preRestoreFailedBundle {
                    preRestoreFailedBundle = nil
                    preRestoreFailedMessage = nil
                    Task { await replaceWithBackup(bundle) }
                }
            }
            Button("取消", role: .cancel) {
                preRestoreFailedBundle = nil
                preRestoreFailedMessage = nil
            }
        } message: {
            Text(preRestoreFailedMessage ?? "未能先备份当前数据，已中止恢复以保护本地数据。请检查存储空间后重试或取消。")
        }
        .task {
            prepareTemplateIfNeeded()
            if let initialURL {
                loadFile(at: initialURL)
            }
        }
    }

    @ViewBuilder
    private var importHubSections: some View {
        Section {
            VStack(alignment: .leading, spacing: GokeSpacing.md) {
                HStack(alignment: .top, spacing: GokeSpacing.md) {
                    Image(systemName: "square.and.arrow.down.fill")
                        .font(.title3)
                        .foregroundStyle(theme.onAccentContainer)
                        .frame(width: 40, height: 40)
                        .background(theme.accentContainer, in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("选择课表或备份文件")
                            .font(.headline)
                            .foregroundStyle(theme.ink)
                        Text("支持 .xlsx、.csv、.html、.wakeup_schedule、.ics 及 JSON 格式")
                            .font(.footnote)
                            .foregroundStyle(theme.muted)
                    }
                }

                VStack(spacing: GokeSpacing.sm) {
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("选择文件", systemImage: "folder")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Button {
                        router.push(.shareImport(targetSemesterId: targetSemesterId))
                    } label: {
                        Label("从分享链接导入", systemImage: "link")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(theme.surface)

        Section {
            VStack(alignment: .leading, spacing: GokeSpacing.md) {
                HStack(alignment: .top, spacing: GokeSpacing.md) {
                    Image(systemName: "tablecells.badge.ellipsis")
                        .font(.title3)
                        .foregroundStyle(theme.onAccentContainer)
                        .frame(width: 40, height: 40)
                        .background(theme.accentContainer, in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("标准 CSV 课表模板")
                            .font(.headline)
                            .foregroundStyle(theme.ink)
                        Text("兼容 WakeUp 7 列格式，含 UTF-8 BOM 防乱码，可直接用 Excel 或 Numbers 编辑。")
                            .font(.footnote)
                            .foregroundStyle(theme.muted)
                    }
                }

                Text("课程名称 · 星期 · 开始节数 · 结束节数 · 老师 · 地点 · 周数")
                    .font(.caption.monospaced())
                    .foregroundStyle(theme.ink)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.surfaceHigh, in: RoundedRectangle(cornerRadius: 8))

                if let templateCSVURL {
                    ShareLink(item: templateCSVURL) {
                        Label("下载 CSV 模板", systemImage: "square.and.arrow.up")
                            .font(.body.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                } else if let templateCSVError {
                    VStack(alignment: .leading, spacing: GokeSpacing.sm) {
                        Text(templateCSVError)
                            .font(.caption)
                            .foregroundStyle(theme.error)
                        Button("重试生成模板") {
                            prepareTemplateIfNeeded()
                        }
                        .buttonStyle(.bordered)
                    }
                } else {
                    Button {
                        prepareTemplateIfNeeded()
                    } label: {
                        Text("准备模板中...")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(true)
                }
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(theme.surface)

        Section {
            VStack(alignment: .leading, spacing: GokeSpacing.md) {
                HStack(alignment: .top, spacing: GokeSpacing.md) {
                    Image(systemName: "doc.richtext")
                        .font(.title3)
                        .foregroundStyle(theme.onTertiaryContainer)
                        .frame(width: 40, height: 40)
                        .background(theme.tertiaryContainer, in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("离线 HTML 课表解析")
                            .font(.headline)
                            .foregroundStyle(theme.ink)
                        Text("教务系统维护或登录异常时，可在电脑或浏览器保存课表网页（.html / .htm）后直接离线导入。")
                            .font(.footnote)
                            .foregroundStyle(theme.muted)
                    }
                }

                Text("支持正方、强智、URP 及广工教务，自动识别 UTF-8 与 GBK 编码")
                    .font(.caption)
                    .foregroundStyle(theme.muted)

                Button {
                    showFileImporter = true
                } label: {
                    Label("选择离线 HTML 网页", systemImage: "doc.badge.plus")
                        .font(.body.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(theme.surface)
    }

    private func prepareTemplateIfNeeded() {
        guard templateCSVURL == nil else { return }
        do {
            templateCSVURL = try DataExportFileService.prepareCourseCsvTemplate(
                in: FileManager.default.temporaryDirectory
            )
            templateCSVError = nil
        } catch {
            templateCSVError = "无法生成模板：\(error.localizedDescription)"
        }
    }

    @ViewBuilder
    private func backupSections(bundle: ExportBundle, filename: String) -> some View {
        let live = bundle.snapshot.live()

        Section("文件信息") {
            LabeledContent("文件名", value: filename)
            LabeledContent("类型", value: "JSON 备份")
            LabeledContent("来源", value: "\(bundle.app) · v\(bundle.version)")
            if bundle.exportedAt > 0 {
                LabeledContent("导出时间") {
                    Text(SettingsUIHelpers.formatDateTime(millis: bundle.exportedAt))
                        .monospacedDigit()
                }
            }
        }

        Section("解析统计") {
            LabeledContent("学期") {
                Text("\(live.semesters.count)")
                    .monospacedDigit()
            }
            LabeledContent("课程") {
                Text("\(live.courses.count)")
                    .monospacedDigit()
            }
            LabeledContent("日程") {
                Text("\(live.events.count)")
                    .monospacedDigit()
            }
            LabeledContent("待办") {
                Text("\(live.tasks.count)")
                    .monospacedDigit()
            }
        }

        Section {
            Button {
                Task { await mergeBackup(bundle) }
            } label: {
                HStack {
                    Text(isImporting ? "正在导入..." : "合并导入")
                        .font(.body.weight(.semibold))
                    if isImporting {
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(isImporting)

            Button("覆盖并恢复", role: .destructive) {
                showReplaceConfirm = true
            }
            .disabled(isImporting)
        }
    }

    @ViewBuilder
    private func icsSections(calendar: IcsCalendar, filename: String, warnings: [String]) -> some View {
        let suggestedMonday = ICSCodec.suggestWeek1Monday(calendar)

        Section("文件信息") {
            LabeledContent("文件名", value: filename)
            LabeledContent("类型", value: ICSCodec.looksLikeTimetable(calendar) ? "ICS 课表" : "ICS 日历")
            if !calendar.prodId.isEmpty {
                LabeledContent("来源", value: calendar.prodId)
            }
        }

        Section {
            LabeledContent("事件") {
                Text("\(calendar.events.count)")
                    .monospacedDigit()
            }
            LabeledContent("待办") {
                Text("\(calendar.todos.count)")
                    .monospacedDigit()
            }
        } header: {
            Text("解析统计")
        } footer: {
            if !warnings.isEmpty {
                let preview = warnings.prefix(3).joined(separator: "；")
                Text("跳过 \(warnings.count) 条：\(preview)\(warnings.count > 3 ? "…" : "")")
            }
        }

        Section("导入方式") {
            Picker("导入方式", selection: $icsMode) {
                ForEach(IcsImportMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }

            if icsMode == .timetable,
                effectiveTargetMode != .autoPrimary,
                let suggestedMonday
            {
                Toggle(
                    "将目标课表第 1 周周一调整为 \(suggestedMonday.description)",
                    isOn: $updateWeek1Monday
                )
            }
        }

        if icsMode == .timetable {
            ImportDestinationFormSection(
                activeSemesters: activeSemesters,
                targetMode: $targetMode,
                selectedSemesterId: $selectedSemesterId,
                referenceTableName: $referenceTableName,
                replaceImported: $replaceImported,
                autoPrimaryName: "默认学期",
                autoPrimaryWeek1: suggestedMonday ?? LocalDate.today().startOfWeekMonday
            )
        }

        Section {
            Button {
                Task { await commitICSImport(calendar: calendar, suggestedMonday: suggestedMonday) }
            } label: {
                HStack {
                    Text(isImporting ? "正在导入..." : "确认导入")
                        .font(.body.weight(.semibold))
                    if isImporting {
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(isImporting)
        }
    }

    @ViewBuilder
    private func timetableSections(
        imported: TimetableImport,
        kindLabel: String,
        filename: String,
        warnings: [String],
        autoSemester: Semester?
    )
        -> some View
    {
        Section("文件信息") {
            LabeledContent("文件名", value: filename)
            LabeledContent("类型", value: kindLabel)
        }

        Section {
            LabeledContent("解析课程") {
                Text("\(imported.courses.count) 门")
                    .monospacedDigit()
            }
            LabeledContent("最大周次") {
                Text("第 \(imported.maxWeek) 周")
                    .monospacedDigit()
            }
        } header: {
            Text("解析统计")
        } footer: {
            if !warnings.isEmpty {
                let preview = warnings.prefix(3).joined(separator: "；")
                Text("跳过 \(warnings.count) 条：\(preview)\(warnings.count > 3 ? "…" : "")")
            }
        }

        if !imported.courses.isEmpty {
            Section("课程预览（前 \(min(imported.courses.count, 5)) 门）") {
                ForEach(Array(imported.courses.prefix(5)), id: \.id) { course in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(course.name)
                            .font(.body)
                            .foregroundStyle(.primary)
                        let detail = [
                            "周\(dayLabel(course.dayOfWeek)) 第\(course.startPeriod)-\(course.endPeriod)节",
                            course.room.isEmpty ? nil : course.room,
                            course.teacher.isEmpty ? nil : course.teacher,
                        ].compactMap { $0 }.joined(separator: " · ")
                        Text(detail)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }

        ImportDestinationFormSection(
            activeSemesters: activeSemesters,
            targetMode: $targetMode,
            selectedSemesterId: $selectedSemesterId,
            referenceTableName: $referenceTableName,
            replaceImported: $replaceImported,
            autoPrimaryName: autoSemester?.name ?? "默认学期",
            autoPrimaryWeek1: autoSemester?.week1Monday ?? LocalDate.today().startOfWeekMonday
        )

        Section {
            Button {
                Task { await commitTimetableImport(imported, autoSemester: autoSemester) }
            } label: {
                HStack {
                    Text(isImporting ? "正在导入..." : "确认导入")
                        .font(.body.weight(.semibold))
                    if isImporting {
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(isImporting)
        }
    }

    @ViewBuilder
    private func wakeupSections(imported: WakeUpImport, filename: String, warnings: [String]) -> some View {
        Section("文件信息") {
            LabeledContent("文件名", value: filename)
            LabeledContent("类型", value: "WakeUp 课表 (.wakeup_schedule)")
            if let tableName = imported.tableName, !tableName.isEmpty {
                LabeledContent("课表名称", value: tableName)
            }
        }

        Section {
            LabeledContent("解析课程") {
                Text("\(imported.timetable.courses.count) 门")
                    .monospacedDigit()
            }
            LabeledContent("最大周次") {
                Text("第 \(imported.timetable.maxWeek) 周")
                    .monospacedDigit()
            }
            if let monday = imported.week1Monday {
                LabeledContent("建议开学周一", value: monday.description)
            }
            if let tw = imported.totalWeeks {
                LabeledContent("建议总周数") {
                    Text("\(tw) 周")
                        .monospacedDigit()
                }
            }
            if !imported.periods.isEmpty {
                LabeledContent("建议节次时间") {
                    Text("\(imported.periods.count) 节")
                        .monospacedDigit()
                }
            }
        } header: {
            Text("解析统计")
        } footer: {
            if !warnings.isEmpty {
                let preview = warnings.prefix(3).joined(separator: "；")
                Text("提示 \(warnings.count) 条：\(preview)\(warnings.count > 3 ? "…" : "")")
            }
        }

        ImportDestinationFormSection(
            activeSemesters: activeSemesters,
            targetMode: $targetMode,
            selectedSemesterId: $selectedSemesterId,
            referenceTableName: $referenceTableName,
            replaceImported: $replaceImported,
            autoPrimaryName: (imported.tableName?.isEmpty == false ? imported.tableName! : "默认学期"),
            autoPrimaryWeek1: imported.week1Monday ?? LocalDate.today().startOfWeekMonday
        )

        if effectiveTargetMode != .autoPrimary,
            imported.week1Monday != nil || imported.totalWeeks != nil || !imported.periods.isEmpty
        {
            Section("学期设置") {
                Toggle("同时应用文件中的开学日期、周数与节次时间到目标课表", isOn: $applyWakeUpSemesterMetadata)
            }
        }

        if !imported.timetable.courses.isEmpty {
            Section("课程预览（前 \(min(imported.timetable.courses.count, 8)) 门）") {
                ForEach(Array(imported.timetable.courses.prefix(8)), id: \.id) { course in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(course.name)
                            .font(.body)
                            .foregroundStyle(.primary)
                        let detail = [
                            "周\(dayLabel(course.dayOfWeek)) 第\(course.startPeriod)-\(course.endPeriod)节",
                            course.room.isEmpty ? nil : course.room,
                            course.teacher.isEmpty ? nil : course.teacher,
                        ].compactMap { $0 }.joined(separator: " · ")
                        Text(detail)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }

        Section {
            Button {
                Task { await commitWakeUpImport(imported) }
            } label: {
                HStack {
                    Text(isImporting ? "正在导入..." : "确认导入")
                        .font(.body.weight(.semibold))
                    if isImporting {
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(isImporting)
        }
    }

    @ViewBuilder
    private func sharedTimetableSections(imported: SharedTimetableImport, filename: String, warnings: [String])
        -> some View
    {
        Section("文件信息") {
            LabeledContent("文件名", value: filename)
            LabeledContent("类型", value: "JSON 课表")
            if !imported.name.isEmpty {
                LabeledContent("课表名称", value: imported.name)
            }
            if !imported.semesterName.isEmpty {
                LabeledContent("来源学期", value: imported.semesterName)
            }
        }

        Section {
            LabeledContent("解析课程") {
                Text("\(imported.courses.count) 门")
                    .monospacedDigit()
            }
            if !imported.exceptions.isEmpty {
                LabeledContent("调停课记录") {
                    Text("\(imported.exceptions.count) 条")
                        .monospacedDigit()
                }
            }
            LabeledContent("最大周次") {
                Text("第 \(imported.maxWeek) 周")
                    .monospacedDigit()
            }
            if let monday = imported.week1Monday {
                LabeledContent("建议开学周一", value: monday.description)
            }
            if let tw = imported.totalWeeks {
                LabeledContent("建议总周数") {
                    Text("\(tw) 周")
                        .monospacedDigit()
                }
            }
            if !imported.periods.isEmpty {
                LabeledContent("建议节次时间") {
                    Text("\(imported.periods.count) 节")
                        .monospacedDigit()
                }
            }
        } header: {
            Text("解析统计")
        } footer: {
            if !warnings.isEmpty {
                let preview = warnings.prefix(3).joined(separator: "；")
                Text("提示 \(warnings.count) 条：\(preview)\(warnings.count > 3 ? "…" : "")")
            }
        }

        ImportDestinationFormSection(
            activeSemesters: activeSemesters,
            targetMode: $targetMode,
            selectedSemesterId: $selectedSemesterId,
            referenceTableName: $referenceTableName,
            replaceImported: $replaceImported,
            autoPrimaryName: imported.semesterName.isEmpty ? "默认学期" : imported.semesterName,
            autoPrimaryWeek1: imported.week1Monday ?? LocalDate.today().startOfWeekMonday
        )

        if effectiveTargetMode == .existingSemester,
            imported.week1Monday != nil || imported.totalWeeks != nil || !imported.periods.isEmpty
        {
            Section("学期设置") {
                Toggle("同时应用文件中的开学日期、周数与节次时间到目标课表", isOn: $applySharedSemesterMetadata)
            }
        }

        if !imported.courses.isEmpty {
            Section("课程预览（前 \(min(imported.courses.count, 8)) 门）") {
                ForEach(Array(imported.courses.prefix(8)), id: \.id) { course in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(course.name)
                            .font(.body)
                            .foregroundStyle(.primary)
                        let detail = [
                            "周\(dayLabel(course.dayOfWeek)) 第\(course.startPeriod)-\(course.endPeriod)节",
                            course.room.isEmpty ? nil : course.room,
                            course.teacher.isEmpty ? nil : course.teacher,
                        ].compactMap { $0 }.joined(separator: " · ")
                        Text(detail)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }

        Section {
            Button {
                Task { await commitSharedTimetableImport(imported) }
            } label: {
                HStack {
                    Text(isImporting ? "正在导入..." : "确认导入")
                        .font(.body.weight(.semibold))
                    if isImporting {
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(isImporting)
        }
    }

    private func dayLabel(_ dow: Int) -> String {
        switch dow {
        case 1: "一"
        case 2: "二"
        case 3: "三"
        case 4: "四"
        case 5: "五"
        case 6: "六"
        default: "日"
        }
    }

    private func loadFile(at url: URL) {
        errorMessage = nil
        parsedPayload = nil
        applyWakeUpSemesterMetadata = false
        applySharedSemesterMetadata = false
        isLoadingFile = true
        let semesters = activeSemesters
        let semester = container.liveSnapshot.currentSemester
        targetMode = ImportDestinationPlanner.defaultTargetMode(
            activeSemesters: semesters,
            isShareImport: false,
            targetSemesterId: targetSemesterId
        )
        selectedSemesterId =
            ImportDestinationPlanner.initialSelectedSemesterId(
                activeSemesters: semesters,
                currentSemester: semester,
                targetSemesterId: targetSemesterId
            ) ?? ""
        replaceImported = false
        let baseName = url.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        referenceTableName = baseName.isEmpty ? "参考课表" : baseName

        let maxBytes = Self.maxImportBytes

        Task {
            let outcome: Result<(ParsedPayload, IcsImportMode?), Error> = await Task.detached(priority: .userInitiated)
            {
                let didAccess = url.startAccessingSecurityScopedResource()
                defer {
                    if didAccess {
                        url.stopAccessingSecurityScopedResource()
                    }
                }

                if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                    let size = attrs[.size] as? NSNumber,
                    size.intValue > maxBytes
                {
                    return .failure(TimetableShareError("文件过大（超过 10 MB），无法导入。"))
                }

                let data: Data
                do {
                    data = try Data(contentsOf: url)
                } catch {
                    return .failure(TimetableShareError("读取文件失败：\(error.localizedDescription)"))
                }
                if data.count > maxBytes {
                    return .failure(TimetableShareError("文件过大（超过 10 MB），无法导入。"))
                }

                let name = url.lastPathComponent
                let ext = url.pathExtension.lowercased()
                let isZipMagic =
                    data.count >= 4
                    && data[data.startIndex] == 0x50
                    && data[data.startIndex + 1] == 0x4B
                    && data[data.startIndex + 2] == 0x03
                    && data[data.startIndex + 3] == 0x04

                if ext == "xlsx" || isZipMagic {
                    let now = Int64(Date().timeIntervalSince1970 * 1000)
                    let existingSemester = semester
                    let targetSemester =
                        existingSemester
                        ?? Semester.autoCreatedForImport(
                            week1Monday: LocalDate.today().startOfWeekMonday,
                            now: now
                        )
                    let res = TimetableXlsxImporter.import(data: data, semester: targetSemester, now: now)
                    if let imported = res.value {
                        var autoSemester: Semester?
                        if existingSemester == nil {
                            var created = targetSemester
                            created.totalWeeks = max(20, imported.maxWeek)
                            autoSemester = created
                        }
                        return .success(
                            (.xlsx(imported, filename: name, warnings: res.warnings, autoSemester: autoSemester), nil)
                        )
                    } else {
                        return .failure(TimetableShareError("XLSX 课表解析失败：\(res.error ?? "格式不受支持")"))
                    }
                }

                if ext == "html" || ext == "htm"
                    || EasHtmlTimetableImporter.looksLikeHtmlData(filename: name, data: data)
                {
                    let now = Int64(Date().timeIntervalSince1970 * 1000)
                    let existingSemester = semester
                    let targetSemester =
                        existingSemester
                        ?? Semester.autoCreatedForImport(
                            week1Monday: LocalDate.today().startOfWeekMonday,
                            now: now
                        )
                    let res = EasHtmlTimetableImporter.import(data: data, semester: targetSemester, now: now)
                    if let imported = res.value {
                        var autoSemester: Semester?
                        if existingSemester == nil {
                            var created = targetSemester
                            created.totalWeeks = max(20, imported.maxWeek)
                            autoSemester = created
                        }
                        let payload = ParsedPayload.easHtml(
                            imported,
                            filename: name,
                            warnings: res.warnings,
                            autoSemester: autoSemester
                        )
                        return .success((payload, nil))
                    } else {
                        let detail = res.error ?? "未识别到课表结构"
                        return .failure(TimetableShareError("HTML 课表解析失败：\(detail)"))
                    }
                }

                let text = EasHtmlTimetableImporter.decodeTextData(data)

                let isCourseCsv = CourseCsvImporter.looksLikeCourseCsv(text)
                if !isCourseCsv && ShiftScheduleImporter.looksLikeShiftCsv(text) {
                    return .failure(
                        TimetableShareError("检测到勤工助学排班 CSV，请前往「勤工助学 → 导入排班」导入。")
                    )
                }
                if isCourseCsv || ext == "csv" {
                    let now = Int64(Date().timeIntervalSince1970 * 1000)
                    let existingSemester = semester
                    let targetSemester =
                        existingSemester
                        ?? Semester.autoCreatedForImport(
                            week1Monday: LocalDate.today().startOfWeekMonday,
                            now: now
                        )
                    let res = CourseCsvImporter.import(text: text, semester: targetSemester, now: now)
                    if let imported = res.value {
                        var autoSemester: Semester?
                        if existingSemester == nil {
                            var created = targetSemester
                            created.totalWeeks = max(20, imported.maxWeek)
                            autoSemester = created
                        }
                        let payload = ParsedPayload.courseCsv(
                            imported,
                            filename: name,
                            warnings: res.warnings,
                            autoSemester: autoSemester
                        )
                        return .success((payload, nil))
                    } else {
                        let detail = res.error ?? "格式不受支持"
                        return .failure(TimetableShareError("CSV 课表解析失败：\(detail)"))
                    }
                }

                if ext == "wakeup_schedule" || WakeUpImporter.looksLikeWakeUp(text) {
                    let now = Int64(Date().timeIntervalSince1970 * 1000)
                    let parseSemester =
                        semester
                        ?? Semester.autoCreatedForImport(
                            week1Monday: LocalDate.today().startOfWeekMonday,
                            now: now
                        )
                    let res = WakeUpImporter.import(text: text, semester: parseSemester, now: now)
                    if let imported = res.value {
                        return .success((.wakeup(imported, filename: name, warnings: res.warnings), nil))
                    } else {
                        return .failure(TimetableShareError("WakeUp 课表解析失败：\(res.error ?? "格式不受支持")"))
                    }
                }

                if text.contains("BEGIN:VCALENDAR") || ext == "ics" {
                    let res = ICSCodec.parse(text)
                    if let cal = res.value {
                        let mode: IcsImportMode = ICSCodec.looksLikeTimetable(cal) ? .timetable : .eventsAndTasks
                        return .success((.ics(cal, filename: name, warnings: res.warnings), mode))
                    } else {
                        return .failure(TimetableShareError("ICS 文件解析失败：\(res.error ?? "格式不受支持")"))
                    }
                }

                let now = Int64(Date().timeIntervalSince1970 * 1000)
                let parseSemester =
                    semester
                    ?? Semester.autoCreatedForImport(
                        week1Monday: LocalDate.today().startOfWeekMonday,
                        now: now
                    )
                switch JsonFileImportDecoder.decode(text: text, semester: parseSemester, now: now) {
                case .success(.sharedTimetable(let imported, let warnings)):
                    return .success((.sharedTimetable(imported, filename: name, warnings: warnings), nil))
                case .success(.backup(let bundle)):
                    return .success((.backup(bundle, filename: name), nil))
                case .failure(let err):
                    if let codecError = err as? BackupCodecError {
                        return .failure(codecError)
                    }
                    return .failure(TimetableShareError(err.localizedDescription))
                }
            }.value

            isLoadingFile = false
            switch outcome {
            case .success(let (payload, mode)):
                parsedPayload = payload
                if case .sharedTimetable(let imported, _, _) = payload {
                    if !imported.name.isEmpty {
                        referenceTableName = imported.name
                    } else if !imported.semesterName.isEmpty {
                        referenceTableName = imported.semesterName
                    }
                }
                if let mode {
                    icsMode = mode
                }
            case .failure(let err):
                errorMessage = err.localizedDescription
            }
        }
    }

    private func commitSharedTimetableImport(_ imported: SharedTimetableImport) async {
        isImporting = true
        defer { isImporting = false }

        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let trimmedRef = referenceTableName.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName =
            !imported.name.isEmpty
            ? imported.name
            : (!imported.semesterName.isEmpty ? imported.semesterName : "参考课表")
        let resolvedRefName = trimmedRef.isEmpty ? fallbackName : trimmedRef
        let autoPrimaryName = imported.semesterName.isEmpty ? "默认学期" : imported.semesterName
        let cs = ImportDestinationPlanner.planShareImport(
            snapshot: container.snapshot,
            mode: effectiveTargetMode,
            existingSemester: selectedExistingSemester,
            baseFallbackSemester: container.liveSnapshot.currentSemester ?? selectedExistingSemester,
            imported: imported,
            now: now,
            referenceName: resolvedRefName,
            autoPrimaryName: autoPrimaryName,
            fallbackWeek1Monday: LocalDate.today().startOfWeekMonday,
            applySemesterMetadata: applySharedSemesterMetadata,
            replaceImported: replaceImported
        )
        guard !cs.isEmpty else {
            actions.showToast(message: "课表内容与本地一致，无需变更")
            dismiss()
            return
        }
        let label =
            effectiveTargetMode == .newReference
            ? "已导入参考课表「\(resolvedRefName)」（\(imported.courses.count) 门）"
            : "已导入 \(imported.courses.count) 门课程"
        if await actions.commit(cs, label: label) {
            router.finishTimetableImport()
        }
    }

    private func commitWakeUpImport(_ imported: WakeUpImport) async {
        isImporting = true
        defer { isImporting = false }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let trimmedRef = referenceTableName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedRefName =
            trimmedRef.isEmpty
            ? (imported.tableName?.isEmpty == false ? imported.tableName! : "参考课表")
            : trimmedRef
        let autoPrimaryName = (imported.tableName?.isEmpty == false ? imported.tableName! : "默认学期")
        let cs = ImportDestinationPlanner.planWakeUpImport(
            snapshot: container.snapshot,
            mode: effectiveTargetMode,
            existingSemester: selectedExistingSemester,
            baseFallbackSemester: container.liveSnapshot.currentSemester ?? selectedExistingSemester,
            imported: imported,
            now: now,
            referenceName: resolvedRefName,
            autoPrimaryName: autoPrimaryName,
            fallbackWeek1Monday: LocalDate.today().startOfWeekMonday,
            applySemesterMetadata: applyWakeUpSemesterMetadata,
            replaceImported: replaceImported
        )
        guard !cs.isEmpty else {
            actions.showToast(message: "课表内容与本地一致，无需变更")
            dismiss()
            return
        }
        let label =
            effectiveTargetMode == .newReference
            ? "已导入参考课表「\(resolvedRefName)」（\(imported.timetable.courses.count) 门）"
            : "已导入 \(imported.timetable.courses.count) 门课程"
        if await actions.commit(cs, label: label) {
            router.finishTimetableImport()
        }
    }

    private func commitTimetableImport(_ imported: TimetableImport, autoSemester: Semester?) async {
        isImporting = true
        defer { isImporting = false }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        guard !imported.courses.isEmpty else {
            errorMessage = "未在文件中找到可导入的课程。"
            return
        }
        let trimmedName = referenceTableName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? "参考课表" : trimmedName
        let label =
            effectiveTargetMode == .newReference
            ? "已导入参考课表「\(resolvedName)」（\(imported.courses.count) 门）"
            : "已导入 \(imported.courses.count) 门课程"
        let cs = ImportDestinationPlanner.planTimetableCoursesImport(
            snapshot: container.snapshot,
            mode: effectiveTargetMode,
            existingSemester: selectedExistingSemester,
            baseFallbackSemester: container.liveSnapshot.currentSemester ?? selectedExistingSemester,
            courses: imported.courses,
            maxWeek: imported.maxWeek,
            now: now,
            description: label,
            referenceName: resolvedName,
            autoPrimaryName: autoSemester?.name ?? "默认学期",
            fallbackWeek1Monday: autoSemester?.week1Monday ?? LocalDate.today().startOfWeekMonday,
            applyMetadata: false,
            replaceImported: replaceImported
        )
        guard !cs.isEmpty else {
            actions.showToast(message: "课表内容与本地一致，无需变更")
            dismiss()
            return
        }
        if await actions.commit(cs, label: label) {
            router.finishTimetableImport()
        }
    }

    private func mergeBackup(_ bundle: ExportBundle) async {
        isImporting = true
        defer { isImporting = false }

        let now = Int64(Date().timeIntervalSince1970 * 1000)
        var merged = container.snapshot
        for rec in bundle.snapshot.live().allRecords() {
            merged = merged.put(rec.withMeta(updatedAt: now, deletedAt: nil))
        }
        let changes = SnapshotDiff.diff(before: container.snapshot, after: merged)
        guard !changes.isEmpty else {
            actions.showToast(message: "备份内容与本地完全一致，无需变更")
            return
        }
        let cs = ChangeSet(
            description: "合并导入 JSON 备份",
            source: .IMPORT,
            createdAt: now,
            changes: changes
        )
        let ok = await actions.commit(cs, label: "已合并导入 \(changes.count) 项记录")
        if ok {
            dismiss()
        }
    }

    private struct PreRestoreSnapshotError: Error {
        let underlying: Error
    }

    private func replaceWithBackup(_ bundle: ExportBundle) async {
        isImporting = true
        defer { isImporting = false }
        let backupsDir = container.appGroup.backupsDirectoryURL
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let stamp = SettingsUIHelpers.formatBackupStamp()
        do {
            try await container.repository.replaceAll(with: bundle.snapshot) { currentSnapshot in
                do {
                    _ = try DataExportFileService.createPreRestoreSnapshot(
                        snapshot: currentSnapshot,
                        nowMillis: nowMillis,
                        stamp: stamp,
                        directory: backupsDir
                    )
                } catch {
                    throw PreRestoreSnapshotError(underlying: error)
                }
            }
            let updated = await container.repository.snapshot
            actions.refreshSideEffects(snapshot: updated, triggerSync: true)
            actions.showToast(message: "已保存恢复前快照，并从备份完全恢复本地数据")
            dismiss()
        } catch let snapshotError as PreRestoreSnapshotError {
            container.recordError(source: "DataManagement.PreRestoreSnapshot", error: snapshotError.underlying)
            let message = "未能保存恢复前快照，已中止恢复以保护本地数据（\(snapshotError.underlying.localizedDescription)）。请检查存储空间后重试或取消。"
            errorMessage = message
            preRestoreFailedMessage = message
            preRestoreFailedBundle = bundle
        } catch {
            errorMessage = "恢复失败：\(error.localizedDescription)"
        }
    }

    private func commitICSImport(calendar: IcsCalendar, suggestedMonday: LocalDate?) async {
        isImporting = true
        defer { isImporting = false }
        let now = Int64(Date().timeIntervalSince1970 * 1000)

        var changes: [Change] = []
        switch icsMode {
        case .timetable:
            let trimmedName = referenceTableName.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = trimmedName.isEmpty ? "参考课表" : trimmedName
            let targetSem = ImportDestinationPlanner.resolveTargetSemester(
                mode: effectiveTargetMode,
                existingSemester: selectedExistingSemester,
                baseFallbackSemester: container.liveSnapshot.currentSemester ?? selectedExistingSemester,
                referenceName: resolvedName,
                autoPrimaryName: "默认学期",
                fallbackWeek1Monday: LocalDate.today().startOfWeekMonday,
                now: now,
                applyMetadata: effectiveTargetMode == .autoPrimary ? true : updateWeek1Monday,
                suggestedWeek1Monday: suggestedMonday
            )
            let result = ICSCodec.toCourses(calendar, semester: targetSem, now: now)
            guard let imported = result.value else {
                errorMessage = result.error ?? "课表转换失败"
                return
            }
            guard !imported.courses.isEmpty else {
                errorMessage = "未在文件中找到可导入的课程。"
                return
            }
            let label =
                effectiveTargetMode == .newReference
                ? "已导入参考课表「\(resolvedName)」（\(imported.courses.count) 门）"
                : "导入 ICS 课表（\(imported.courses.count) 门）"
            let cs = ImportDestinationPlanner.planTimetableCoursesImport(
                snapshot: container.snapshot,
                mode: effectiveTargetMode,
                existingSemester: selectedExistingSemester,
                baseFallbackSemester: container.liveSnapshot.currentSemester ?? selectedExistingSemester,
                courses: imported.courses,
                maxWeek: imported.maxWeek,
                now: now,
                description: label,
                newSemesterId: targetSem.id,
                referenceName: resolvedName,
                autoPrimaryName: "默认学期",
                fallbackWeek1Monday: LocalDate.today().startOfWeekMonday,
                applyMetadata: effectiveTargetMode == .autoPrimary ? true : updateWeek1Monday,
                suggestedWeek1Monday: suggestedMonday,
                replaceImported: replaceImported
            )
            guard !cs.isEmpty else {
                actions.showToast(message: "课表内容与本地一致，无需变更")
                dismiss()
                return
            }
            if await actions.commit(cs, label: label) {
                router.finishTimetableImport()
            }

        case .eventsAndTasks:
            let evs = ICSCodec.toEvents(calendar, now: now).value ?? []
            let tasks = ICSCodec.toTasks(calendar, now: now).value ?? []
            for e in evs { changes.append(.add(after: .event(e))) }
            for t in tasks { changes.append(.add(after: .task(t))) }
            guard !changes.isEmpty else {
                errorMessage = "未在文件中找到可导入的日程或待办。"
                return
            }
            let cs = ChangeSet(
                description: "导入 ICS（\(evs.count) 日程 · \(tasks.count) 待办）",
                source: .IMPORT,
                createdAt: now,
                changes: changes
            )
            if await actions.commit(cs) {
                dismiss()
            }
        }
    }
}

// MARK: - 4b. ShareImportView

/// Imports a shared Goke timetable (`goke.timetable.v1`) via share link, share code, `goke://share/...` deep link, or QR code image.
public struct ShareImportView: View {
    public let initialInput: String?
    public let targetSemesterId: String?

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(AppRouter.self) private var router
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var inputText: String = ""
    @State private var isFetching: Bool = false
    @State private var isImporting: Bool = false
    @State private var errorMessage: String?
    @State private var fetchedImport: SharedTimetableImport?
    @State private var fetchedCode: String?
    @State private var applySemesterMetadata: Bool = false
    @State private var targetMode: ImportTargetMode = .newReference
    @State private var selectedSemesterId: String = ""
    @State private var replaceImported: Bool = false
    @State private var referenceTableName: String = ""
    @State private var didAutoFetchInitial: Bool = false
    #if canImport(PhotosUI)
        @State private var selectedQRPhoto: PhotosPickerItem?
    #endif

    public init(initialInput: String? = nil, targetSemesterId: String? = nil) {
        self.initialInput = initialInput
        self.targetSemesterId = targetSemesterId
    }

    private var activeSemesters: [Semester] {
        ImportDestinationPlanner.sortedActiveSemesters(from: container.liveSnapshot)
    }

    private var effectiveTargetMode: ImportTargetMode {
        if activeSemesters.isEmpty && targetMode == .existingSemester {
            return .autoPrimary
        }
        return targetMode
    }

    private var selectedExistingSemester: Semester? {
        activeSemesters.first { $0.id == selectedSemesterId }
            ?? container.liveSnapshot.currentSemester
            ?? activeSemesters.first
    }

    public var body: some View {
        Form {
            Section {
                TextField("粘贴 Goke 课表分享链接、分享码或口令", text: $inputText, axis: .vertical)
                    .lineLimit(2...4)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)

                HStack(spacing: 12) {
                    #if canImport(UIKit)
                        Button {
                            if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                                !clip.isEmpty
                            {
                                inputText = clip
                                errorMessage = nil
                            } else {
                                actions.showToast(message: "剪贴板为空")
                            }
                        } label: {
                            Label("粘贴", systemImage: "doc.on.clipboard")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    #endif

                    #if canImport(PhotosUI)
                        PhotosPicker(selection: $selectedQRPhoto, matching: .images) {
                            Label("识别二维码图片", systemImage: "qrcode.viewfinder")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    #endif
                }

                Button {
                    Task { await fetchShare() }
                } label: {
                    HStack {
                        Text(isFetching ? "正在获取课表..." : "获取课表")
                            .font(.body.weight(.semibold))
                        if isFetching {
                            Spacer()
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(isFetching || inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                Text("分享链接 / 分享码")
            } footer: {
                Text("支持 goke.xeed.ink 分享链接、6-12 位分享码、goke:// 链接以及包含分享二维码的截图。")
            }

            if let errorMessage {
                GokeErrorBannerSection(message: errorMessage)
            }

            if let imported = fetchedImport {
                Section("分享信息") {
                    if !imported.name.isEmpty {
                        LabeledContent("分享名称", value: imported.name)
                    }
                    if let code = fetchedCode, !code.isEmpty {
                        LabeledContent("分享码", value: code)
                    }
                    if !imported.semesterName.isEmpty {
                        LabeledContent("来源学期", value: imported.semesterName)
                    }
                }

                Section {
                    LabeledContent("课程数量") {
                        Text("\(imported.courses.count) 门")
                            .monospacedDigit()
                    }
                    if !imported.exceptions.isEmpty {
                        LabeledContent("调停课记录") {
                            Text("\(imported.exceptions.count) 条")
                                .monospacedDigit()
                        }
                    }
                    LabeledContent("最大周次") {
                        Text("第 \(imported.maxWeek) 周")
                            .monospacedDigit()
                    }
                    if let monday = imported.week1Monday {
                        LabeledContent("来源开学周一", value: monday.description)
                    }
                } header: {
                    Text("解析统计")
                } footer: {
                    if !imported.warnings.isEmpty {
                        let preview = imported.warnings.prefix(3).joined(separator: "；")
                        Text("提示 \(imported.warnings.count) 条：\(preview)\(imported.warnings.count > 3 ? "…" : "")")
                    }
                }

                ImportDestinationFormSection(
                    activeSemesters: activeSemesters,
                    targetMode: $targetMode,
                    selectedSemesterId: $selectedSemesterId,
                    referenceTableName: $referenceTableName,
                    replaceImported: $replaceImported,
                    autoPrimaryName: imported.semesterName.isEmpty ? "默认学期" : imported.semesterName,
                    autoPrimaryWeek1: imported.week1Monday ?? LocalDate.today().startOfWeekMonday
                )

                if effectiveTargetMode == .existingSemester,
                    imported.week1Monday != nil || imported.totalWeeks != nil || !imported.periods.isEmpty
                {
                    Section("学期设置") {
                        Toggle("同时更新目标课表的开学日期、周数与节次时间", isOn: $applySemesterMetadata)
                    }
                }

                if !imported.courses.isEmpty {
                    Section("课程预览（前 \(min(imported.courses.count, 8)) 门）") {
                        ForEach(Array(imported.courses.prefix(8)), id: \.id) { course in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(course.name)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                let detail = [
                                    "周\(dayLabel(course.dayOfWeek)) 第\(course.startPeriod)-\(course.endPeriod)节",
                                    course.room.isEmpty ? nil : course.room,
                                    course.teacher.isEmpty ? nil : course.teacher,
                                ].compactMap { $0 }.joined(separator: " · ")
                                Text(detail)
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Section {
                    Button {
                        Task { await commitShareImport(imported) }
                    } label: {
                        HStack {
                            Text(isImporting ? "正在导入..." : "确认导入")
                                .font(.body.weight(.semibold))
                            if isImporting {
                                Spacer()
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .disabled(isImporting)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .gokeKeyboardDoneToolbar()
        .gokeRootScreen(background: .grouped)
        .gokeDetailScreen(title: "分享链接导入")
        #if canImport(PhotosUI)
            .onChange(of: selectedQRPhoto) { _, newItem in
                guard let newItem else { return }
                Task { await decodeQRPhoto(newItem) }
            }
        #endif
        .task {
            if !didAutoFetchInitial, let initial = initialInput?.trimmingCharacters(in: .whitespacesAndNewlines),
                !initial.isEmpty
            {
                didAutoFetchInitial = true
                inputText = initial
                await fetchShare()
            }
        }
    }

    private func dayLabel(_ dow: Int) -> String {
        switch dow {
        case 1: "一"
        case 2: "二"
        case 3: "三"
        case 4: "四"
        case 5: "五"
        case 6: "六"
        default: "日"
        }
    }

    #if canImport(PhotosUI)
        private func decodeQRPhoto(_ item: PhotosPickerItem) async {
            errorMessage = nil
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    errorMessage = "无法读取所选图片。"
                    return
                }
                let decoded = await Task.detached(priority: .userInitiated) {
                    TimetableQRCodeDecoder.decodeFirstQRString(from: data)
                }.value
                selectedQRPhoto = nil
                guard let decoded, !decoded.isEmpty else {
                    errorMessage = "未在图片中识别到二维码。"
                    return
                }
                inputText = decoded
                await fetchShare()
            } catch {
                selectedQRPhoto = nil
                errorMessage = "读取二维码图片失败：\(error.localizedDescription)"
            }
        }
    #endif

    private func fetchShare() async {
        errorMessage = nil
        fetchedImport = nil
        fetchedCode = nil

        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = TimetableShareClient.parseShareInput(trimmed) else {
            errorMessage = "未识别到有效的 Goke 课表分享链接或分享码。"
            return
        }

        let configured = TimetableShareStorage.loadCustomServerURL()
        guard
            let allowedServer = TimetableShareClient.resolveAllowedServer(
                parsedServerURL: parsed.serverURL,
                configuredServerURL: configured.isEmpty ? nil : configured
            )
        else {
            errorMessage = "该分享链接指向未受信任的服务器；如需使用自建服务，请先在「导出与分享」中配置自定义服务器地址。"
            return
        }

        isFetching = true
        defer { isFetching = false }

        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let parseSemester =
            container.liveSnapshot.currentSemester
            ?? Semester.autoCreatedForImport(
                week1Monday: LocalDate.today().startOfWeekMonday,
                now: now
            )

        do {
            let client = try TimetableShareClient(baseURL: allowedServer)
            let payload = try await client.getShare(code: parsed.code)
            let converted = await Task.detached(priority: .userInitiated) {
                SharedTimetable.toImport(payload: payload, semester: parseSemester, now: now)
            }.value
            if let imported = converted.value {
                let semesters = activeSemesters
                targetMode = ImportDestinationPlanner.defaultTargetMode(
                    activeSemesters: semesters,
                    isShareImport: true,
                    targetSemesterId: targetSemesterId
                )
                selectedSemesterId =
                    ImportDestinationPlanner.initialSelectedSemesterId(
                        activeSemesters: semesters,
                        currentSemester: container.liveSnapshot.currentSemester,
                        targetSemesterId: targetSemesterId
                    ) ?? ""
                replaceImported = false
                applySemesterMetadata = false
                referenceTableName =
                    !imported.name.isEmpty
                    ? imported.name
                    : (!imported.semesterName.isEmpty ? imported.semesterName : "同学的课表")
                fetchedImport = imported
                fetchedCode = payload.code ?? parsed.code
            } else {
                errorMessage = "课表数据解析失败：\(converted.error ?? "格式不受支持")"
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func commitShareImport(_ imported: SharedTimetableImport) async {
        isImporting = true
        defer { isImporting = false }

        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let trimmedRef = referenceTableName.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName =
            !imported.name.isEmpty
            ? imported.name
            : (!imported.semesterName.isEmpty ? imported.semesterName : "同学的课表")
        let resolvedRefName = trimmedRef.isEmpty ? fallbackName : trimmedRef
        let autoPrimaryName = imported.semesterName.isEmpty ? "默认学期" : imported.semesterName
        let cs = ImportDestinationPlanner.planShareImport(
            snapshot: container.snapshot,
            mode: effectiveTargetMode,
            existingSemester: selectedExistingSemester,
            baseFallbackSemester: container.liveSnapshot.currentSemester ?? selectedExistingSemester,
            imported: imported,
            now: now,
            referenceName: resolvedRefName,
            autoPrimaryName: autoPrimaryName,
            fallbackWeek1Monday: LocalDate.today().startOfWeekMonday,
            applySemesterMetadata: applySemesterMetadata,
            replaceImported: replaceImported
        )
        guard !cs.isEmpty else {
            actions.showToast(message: "课表内容与本地一致，无需变更")
            dismiss()
            return
        }
        let label =
            effectiveTargetMode == .newReference
            ? "已导入参考课表「\(resolvedRefName)」（\(imported.courses.count) 门）"
            : "已导入 \(imported.courses.count) 门课程"
        if await actions.commit(cs, label: label) {
            router.finishTimetableImport()
        }
    }
}

private struct ImportDestinationFormSection: View {
    let activeSemesters: [Semester]
    @Binding var targetMode: ImportTargetMode
    @Binding var selectedSemesterId: String
    @Binding var referenceTableName: String
    @Binding var replaceImported: Bool
    let autoPrimaryName: String
    let autoPrimaryWeek1: LocalDate

    var body: some View {
        Section {
            if activeSemesters.isEmpty {
                Picker("目标方式", selection: $targetMode) {
                    Text("自动新建主学期").tag(ImportTargetMode.autoPrimary)
                    Text("新建参考课表").tag(ImportTargetMode.newReference)
                }

                if targetMode == .newReference {
                    LabeledContent("参考课表名称") {
                        TextField("例如：室友课表", text: $referenceTableName)
                            .multilineTextAlignment(.trailing)
                    }
                } else {
                    LabeledContent("目标学期") {
                        Text("自动创建「\(autoPrimaryName)」（第 1 周 \(autoPrimaryWeek1.description)）")
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Picker("目标方式", selection: $targetMode) {
                    Text("新建参考课表").tag(ImportTargetMode.newReference)
                    Text("导入已有课表").tag(ImportTargetMode.existingSemester)
                }

                if targetMode == .newReference {
                    LabeledContent("参考课表名称") {
                        TextField("例如：室友课表", text: $referenceTableName)
                            .multilineTextAlignment(.trailing)
                    }
                } else {
                    Picker("目标课表", selection: $selectedSemesterId) {
                        ForEach(activeSemesters, id: \.id) { sem in
                            Text(semesterLabel(sem)).tag(sem.id)
                        }
                    }

                    Picker("冲突处理", selection: $replaceImported) {
                        Text("合并保留已有").tag(false)
                        Text("替换已导入课程").tag(true)
                    }
                }
            }
        } header: {
            Text("导入目标")
        } footer: {
            if targetMode == .newReference {
                Text("新建独立的参考课表保存本次导入，不影响当前主课表、今日视图、提醒与小组件。")
            } else if activeSemesters.isEmpty || targetMode == .autoPrimary {
                Text("将使用导入文件中的学期设置自动创建主学期。")
            } else if replaceImported {
                Text("将用本次导入内容替换目标课表此前导入的课程（保留手动添加课程）。")
            } else {
                Text("保留目标课表已有课程，仅合并补充本次导入内容。")
            }
        }
    }

    private func semesterLabel(_ sem: Semester) -> String {
        if sem.isReference {
            return "\(sem.name)（参考）"
        }
        if sem.isCurrent {
            return "\(sem.name)（当前）"
        }
        return sem.name
    }
}

// MARK: - 5. TrashView

public struct TrashView: View {
    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme

    @State private var selectedFilter: EntityType?
    @State private var searchText: String = ""
    @State private var showEmptyConfirm: Bool = false
    @State private var pendingPurgeRecord: Record?

    public init() {}

    private var deletedRecords: [Record] {
        container.snapshot.allRecords()
            .filter { $0.deletedAt != nil }
            .sorted { ($0.deletedAt ?? 0) > ($1.deletedAt ?? 0) }
    }

    private var visibleRecords: [Record] {
        let byType: [Record]
        if let selectedFilter {
            byType = deletedRecords.filter { $0.entityType == selectedFilter }
        } else {
            byType = deletedRecords
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return byType }
        return byType.filter { record in
            record.displayTitle.localizedCaseInsensitiveContains(query)
                || SettingsUIHelpers.entityTypeLabel(record.entityType).localizedCaseInsensitiveContains(query)
        }
    }

    public var body: some View {
        List {
            if !visibleRecords.isEmpty {
                Section {
                    ForEach(visibleRecords, id: \.id) { record in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(SettingsUIHelpers.entityTypeLabel(record.entityType))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    Text(record.displayTitle.isEmpty ? "(无标题)" : record.displayTitle)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                }
                                if let deletedAt = record.deletedAt {
                                    Text("删除于 \(SettingsUIHelpers.formatDateTime(millis: deletedAt))")
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 8)
                            Button("恢复") {
                                Task { await restore(record) }
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                        }
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button {
                                GokeHaptics.swipeCommit()
                                Task { await restore(record) }
                            } label: {
                                Label("恢复", systemImage: "arrow.uturn.backward")
                            }
                            .tint(theme.success)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                pendingPurgeRecord = record
                            } label: {
                                Label("彻底删除", systemImage: "trash.slash")
                            }
                        }
                    }
                } footer: {
                    Text("保留 30 天后自动清理")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .gokeRootScreen(background: .grouped)
        .searchable(text: $searchText, prompt: "搜索已删除项目")
        .overlay {
            if deletedRecords.isEmpty {
                ContentUnavailableView(
                    "回收站是空的",
                    systemImage: "trash",
                    description: Text("已删除内容保留 30 天")
                )
            } else if visibleRecords.isEmpty {
                if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView(
                        "未找到「\(searchText)」",
                        systemImage: "magnifyingglass"
                    )
                } else {
                    ContentUnavailableView {
                        Label("当前分类暂无项目", systemImage: "line.3.horizontal.decrease.circle")
                    } actions: {
                        if selectedFilter != nil {
                            Button("查看全部") {
                                selectedFilter = nil
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
        }
        .gokeDetailScreen(title: "回收站")
        .toolbar {
            if !deletedRecords.isEmpty {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            selectedFilter = nil
                        } label: {
                            if selectedFilter == nil {
                                Label("全部 (\(deletedRecords.count))", systemImage: "checkmark")
                            } else {
                                Text("全部 (\(deletedRecords.count))")
                            }
                        }
                        ForEach(EntityType.allCases, id: \.self) { type in
                            let count = deletedRecords.filter { $0.entityType == type }.count
                            if count > 0 {
                                Button {
                                    selectedFilter = type
                                } label: {
                                    let title = "\(SettingsUIHelpers.entityTypeLabel(type)) (\(count))"
                                    if selectedFilter == type {
                                        Label(title, systemImage: "checkmark")
                                    } else {
                                        Text(title)
                                    }
                                }
                            }
                        }
                    } label: {
                        Image(
                            systemName: selectedFilter == nil
                                ? "line.3.horizontal.decrease.circle"
                                : "line.3.horizontal.decrease.circle.fill"
                        )
                    }
                    .accessibilityLabel("按类型筛选")

                    Button("清空", role: .destructive) {
                        showEmptyConfirm = true
                    }
                }
            }
        }
        .confirmationDialog(
            "彻底清空回收站？",
            isPresented: $showEmptyConfirm,
            titleVisibility: .visible
        ) {
            Button("全部彻底删除（\(deletedRecords.count) 项）", role: .destructive) {
                GokeHaptics.destructiveConfirm()
                Task { await purge(deletedRecords) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将永久删除 \(deletedRecords.count) 条已删除记录且无法恢复。")
        }
        .confirmationDialog(
            "彻底删除此项目？",
            isPresented: Binding(
                get: { pendingPurgeRecord != nil },
                set: { if !$0 { pendingPurgeRecord = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let record = pendingPurgeRecord {
                Button("彻底删除", role: .destructive) {
                    GokeHaptics.destructiveConfirm()
                    pendingPurgeRecord = nil
                    Task { await purge([record]) }
                }
            }
            Button("取消", role: .cancel) {
                pendingPurgeRecord = nil
            }
        } message: {
            if let record = pendingPurgeRecord {
                let title = record.displayTitle.isEmpty ? "(无标题)" : record.displayTitle
                Text("将永久删除「\(title)」且无法恢复。")
            }
        }
    }

    private func restore(_ record: Record) async {
        do {
            try await container.repository.restoreFromTrash(record)
            let updated = await container.repository.snapshot
            actions.refreshSideEffects(snapshot: updated, triggerSync: true)
            actions.showToast(message: "已恢复「\(record.displayTitle)」")
        } catch {
            actions.showToast(message: "恢复失败：\(error.localizedDescription)")
        }
    }

    private func purge(_ records: [Record]) async {
        do {
            try await container.repository.purge(records)
            let updated = await container.repository.snapshot
            actions.refreshSideEffects(snapshot: updated, triggerSync: true)
            actions.showToast(message: "已彻底删除 \(records.count) 项记录")
        } catch {
            actions.showToast(message: "删除失败：\(error.localizedDescription)")
        }
    }
}

// MARK: - 6. ChangeHistoryView

public struct ChangeHistoryView: View {
    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme

    @State private var ops: [OpRow] = []
    @State private var expandedOpIds: Set<String> = []
    @State private var isLoading: Bool = false
    @State private var busyOpId: String?

    public init() {}

    public var body: some View {
        let undoHistory = UndoHistory(ops: ops)

        List {
            if !ops.isEmpty {
                Section("近期变更记录") {
                    ForEach(ops) { op in
                        let cs = op.decodedChangeSet()
                        let canUndo = undoHistory.canUndo(op, in: container.snapshot)
                        let canRedo = undoHistory.canRedo(op, in: container.snapshot)
                        let isExpanded = expandedOpIds.contains(op.id)

                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .top, spacing: 12) {
                                Button {
                                    if isExpanded {
                                        expandedOpIds.remove(op.id)
                                    } else {
                                        expandedOpIds.insert(op.id)
                                    }
                                } label: {
                                    HStack(alignment: .center, spacing: 8) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            HStack(spacing: 6) {
                                                Text(SettingsUIHelpers.sourceLabel(op.source))
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(.secondary)
                                                if op.undoneAt != nil {
                                                    Text("已撤销")
                                                        .font(.caption2.weight(.semibold))
                                                        .foregroundStyle(theme.secondary)
                                                }
                                                Text(SettingsUIHelpers.formatDateTime(millis: op.createdAt))
                                                    .font(.caption)
                                                    .monospacedDigit()
                                                    .foregroundStyle(.secondary)
                                            }
                                            Text(op.description.isEmpty ? "数据变更" : op.description)
                                                .font(.body)
                                                .foregroundStyle(.primary)
                                                .multilineTextAlignment(.leading)

                                            if let cs {
                                                Text(
                                                    "+\(cs.addCount) 新增 · ~\(cs.modifyCount) 修改 · -\(cs.removeCount) 删除"
                                                )
                                                .font(.caption)
                                                .monospacedDigit()
                                                .foregroundStyle(.secondary)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                        if cs != nil {
                                            Image(systemName: "chevron.right")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.secondary)
                                                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                                                .accessibilityHidden(true)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if canUndo {
                                    Button {
                                        guard busyOpId == nil else { return }
                                        busyOpId = op.id
                                        Task {
                                            defer { busyOpId = nil }
                                            _ = await actions.undo(opId: op.id)
                                            await reloadHistory()
                                        }
                                    } label: {
                                        if busyOpId == op.id {
                                            ProgressView()
                                                .controlSize(.mini)
                                        } else {
                                            Text("撤销")
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .buttonBorderShape(.capsule)
                                    .controlSize(.small)
                                    .disabled(busyOpId != nil)
                                } else if canRedo {
                                    Button {
                                        guard busyOpId == nil else { return }
                                        busyOpId = op.id
                                        Task {
                                            defer { busyOpId = nil }
                                            _ = await actions.redo(opId: op.id)
                                            await reloadHistory()
                                        }
                                    } label: {
                                        if busyOpId == op.id {
                                            ProgressView()
                                                .controlSize(.mini)
                                        } else {
                                            Text("重做")
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .buttonBorderShape(.capsule)
                                    .controlSize(.small)
                                    .disabled(busyOpId != nil)
                                }
                            }

                            if isExpanded, let cs {
                                Divider()
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(Array(cs.changes.prefix(20).enumerated()), id: \.offset) { _, change in
                                        HStack(spacing: 8) {
                                            Text(changeBadgeSymbol(change))
                                                .font(.caption.weight(.bold).monospaced())
                                                .foregroundStyle(changeBadgeColor(change))
                                            Text(SettingsUIHelpers.entityTypeLabel(change.record.entityType))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                            Text(change.record.displayTitle)
                                                .font(.subheadline)
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                        }
                                    }
                                    if cs.changes.count > 20 {
                                        Text("以及其余 \(cs.changes.count - 20) 条变更...")
                                            .font(.caption)
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .gokeRootScreen(background: .grouped)
        .overlay {
            if isLoading && ops.isEmpty {
                ProgressView()
            } else if ops.isEmpty {
                ContentUnavailableView("还没有操作记录", systemImage: "clock.arrow.circlepath")
            }
        }
        .gokeDetailScreen(title: "操作历史")
        .refreshable {
            await reloadHistory()
        }
        .task {
            await reloadHistory()
        }
    }

    private func changeBadgeSymbol(_ change: Change) -> String {
        switch change {
        case .add: "+"
        case .modify: "~"
        case .remove: "-"
        }
    }

    private func changeBadgeColor(_ change: Change) -> Color {
        switch change {
        case .add: theme.added
        case .modify: theme.onModified
        case .remove: theme.removed
        }
    }

    private func reloadHistory() async {
        isLoading = true
        defer { isLoading = false }
        if let loaded = try? await container.repository.ensureHistoryLoaded(limit: 100) {
            ops = loaded
        }
    }
}

// MARK: - 7. ReliabilityView

public struct ReliabilityView: View {
    private enum DiagnosticStatus {
        case ok
        case warning
        case error
        case neutral

        var systemImage: String {
            switch self {
            case .ok: "checkmark.circle.fill"
            case .warning: "exclamationmark.triangle.fill"
            case .error: "xmark.circle.fill"
            case .neutral: "info.circle.fill"
            }
        }

        func color(in theme: GokeTheme) -> Color {
            switch self {
            case .ok: theme.success
            case .warning: theme.modified
            case .error: theme.error
            case .neutral: theme.muted
            }
        }
    }

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    @State private var reminderAuth: ReminderAuthorizationSnapshot = .denied
    @State private var notificationPermState: NotificationPermissionState = .notDetermined
    @State private var eventKitAuth: EventKitAuthorizationState = .notDetermined
    @State private var liveActivitiesEnabled: Bool = false
    @State private var activeLiveCourseId: String?
    private enum BackgroundRefreshDiagnosticState: Equatable {
        case available
        case denied
        case restricted
        case taskNotPermitted
        case unknown

        var detail: String {
            switch self {
            case .available:
                "已开启 · 支持课前提醒续期与小组件校准"
            case .denied:
                "已关闭，请在「设置 → 通用 → 后台 App 刷新」中为 Goke 开启"
            case .restricted:
                "当前受低电量模式或系统策略限制，关闭低电量模式或检查「屏幕使用时间」后可恢复"
            case .taskNotPermitted:
                "系统拒绝了后台任务提交（常见于自签重签权限受限或低电量模式）。前台打开、课前本地通知和小组件时间线仍可正常使用。"
            case .unknown:
                "状态未知，请在系统设置中检查"
            }
        }

        var statusText: String {
            switch self {
            case .available: "正常"
            case .denied: "未开启"
            case .restricted: "受限"
            case .taskNotPermitted: "自签受限"
            case .unknown: "未知"
            }
        }

        var status: DiagnosticStatus {
            switch self {
            case .available: .ok
            case .denied, .restricted, .unknown: .warning
            case .taskNotPermitted: .neutral
            }
        }

        var actionTitle: String? {
            switch self {
            case .available: "重新提交"
            case .denied, .unknown: "去设置"
            case .restricted, .taskNotPermitted: nil
            }
        }
    }

    @State private var bgRefreshState: BackgroundRefreshDiagnosticState = .available
    @State private var plannedReminderCount: Int = 0
    @State private var widgetSnapshotMillis: Int64?
    @State private var showDiagnosticSheet: Bool = false
    @State private var diagnosticReportText: String = ""
    @State private var showClearErrorsConfirm: Bool = false
    @State private var showSheetClearErrorsConfirm: Bool = false
    @State private var showAdvancedDiagnostics: Bool = false
    @State private var copiedDiagnosticReport: Bool = false
    @State private var faqBundle: OfflineFaqBundle = OfflineFaqCatalog.load()
    @State private var faqSearchQuery: String = ""
    @State private var expandedFaqIds: Set<String> = []
    @State private var showQqGroupSheet: Bool = false

    private static let qqGroupNumber = "1137453860"
    private static let qqGroupURLString = "https://qm.qq.com/q/VWUh0uEhKY"

    public init() {}

    public var body: some View {
        List {
            Group {
                summarySection
                portalReachabilitySection
                offlineFaqSection
                permissionsSection
                platformHealthSection
                errorHistorySection
                qqFallbackSection
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .gokeRootScreen(background: .grouped)
        .gokeDetailScreen(title: "权限与自检")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        await runDiagnostics()
                        _ = await container.portalReachability.runCheck()
                        await refreshDiagnosticReportText()
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .gokeSpinningSymbol(isActive: container.portalReachability.snapshot.isChecking)
                }
                .disabled(container.portalReachability.snapshot.isChecking)
                .accessibilityLabel("重新检测校园网与权限")
            }
        }
        .refreshable {
            await runDiagnostics()
            _ = await container.portalReachability.runCheck()
            await refreshDiagnosticReportText()
        }
        .task {
            if container.bootstrapError != nil {
                showAdvancedDiagnostics = true
            }
            await runDiagnostics()
            if container.portalReachability.consumePendingAutoCheck() {
                _ = await container.portalReachability.runCheck()
                await refreshDiagnosticReportText()
            }
        }
        .onChange(of: container.bootstrapError) { _, newError in
            if newError != nil {
                showAdvancedDiagnostics = true
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await runDiagnostics() }
            }
        }
        .sheet(isPresented: $showDiagnosticSheet) {
            diagnosticReportSheet
                .gokeSheet(detents: [.medium, .large])
        }
        .sheet(isPresented: $showQqGroupSheet) {
            reliabilityQqGroupSheet
                .gokeSheet(detents: [.medium])
        }
        .confirmationDialog("清空异常日志", isPresented: $showClearErrorsConfirm, titleVisibility: .visible) {
            Button("清空全部日志", role: .destructive) {
                Task {
                    await container.clearErrorLog()
                    await refreshDiagnosticReportText()
                    actions.showToast(message: "已清空诊断日志")
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除本地保留的所有运行时错误记录，此操作不可撤销。")
        }
    }

    private var summarySection: some View {
        let bgRefreshHealthy = bgRefreshState == .available
        let bootstrapError = container.bootstrapError
        let hasBootstrapError = bootstrapError != nil
        let healthy = reminderAuth.isAuthorized && bgRefreshHealthy && container.isBootstrapped && !hasBootstrapError
        let iconName = healthy ? "checkmark.shield.fill" : "exclamationmark.shield.fill"
        let iconColor = healthy ? theme.success : (hasBootstrapError ? theme.error : theme.modified)
        let titleText =
            healthy
            ? "核心服务运行正常"
            : (hasBootstrapError ? "本地数据库加载失败" : "部分权限待开启")
        let subtitleText =
            healthy
            ? "已就绪"
            : (bootstrapError ?? "请检查下方未授权项")

        return Section {
            HStack(spacing: 14) {
                Image(systemName: iconName)
                    .font(.title2)
                    .foregroundStyle(iconColor)

                VStack(alignment: .leading, spacing: 3) {
                    Text(titleText)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(subtitleText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }

                if hasBootstrapError {
                    Spacer(minLength: 8)
                    Button(container.isBootstrapping ? "重试中..." : "重试") {
                        Task {
                            await container.retryBootstrap()
                            await runDiagnostics()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.error)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .disabled(container.isBootstrapping)
                }
            }
            .padding(.vertical, 4)

            if container.portalReachability.snapshot.hasAnyFailure {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.modified)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("校园网 / 教务入口当前不可达")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("请先确认已连接校园 Wi-Fi 或开启学校 VPN，再点击下方重新检测。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var portalReachabilitySection: some View {
        let snapshot = container.portalReachability.snapshot
        return Section {
            ForEach(snapshot.results) { item in
                portalProbeRow(item)
            }

            Button {
                copySanitizedPortalSummary()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "doc.on.doc")
                        .font(.subheadline)
                        .foregroundStyle(theme.accent)
                    Text("复制诊断摘要")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.accent)
                    Spacer()
                    if let checkedMillis = snapshot.checkedAtMillis {
                        Text(SettingsUIHelpers.formatDateTime(millis: checkedMillis))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
            .tint(theme.accent)
        } header: {
            HStack {
                Text("校园网与教务连通性")
                Spacer()
                Button(snapshot.isChecking ? "检测中..." : (snapshot.hasChecked ? "重新检测" : "开始检测")) {
                    Task {
                        _ = await container.portalReachability.runCheck()
                        await refreshDiagnosticReportText()
                    }
                }
                .font(.caption.weight(.semibold))
                .textCase(nil)
                .disabled(snapshot.isChecking)
            }
        } footer: {
            Text("仅在你主动点击或下拉刷新时执行轻量 HEAD 探测（单主机上限 5 秒），不发送账号密码或 Cookie，也不跟踪登录跳转。")
        }
    }

    @ViewBuilder
    private func portalProbeRow(_ item: PortalProbeResult) -> some View {
        let diagStatus: DiagnosticStatus = {
            switch item.status {
            case .reachable:
                return .ok
            case .dnsFailure, .connectionOrTlsFailure:
                return .warning
            case .offline:
                return .error
            case .idle, .checking:
                return .neutral
            }
        }()
        let statusColor = diagStatus.color(in: theme)

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Image(systemName: diagStatus.systemImage)
                            .font(.subheadline)
                            .foregroundStyle(statusColor)
                        Text(item.target.title)
                            .font(.body)
                            .foregroundStyle(.primary)
                        Text(item.status.displayLabel)
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(statusColor)
                    }
                    Text(item.target.host)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                if let articleId = item.status.recommendedFaqArticleId,
                    let guideTitle = item.status.guideButtonTitle
                {
                    Button(guideTitle) {
                        router.push(.faq(initialArticleId: articleId))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .tint(theme.accent)
                }
            }

            if let hint = portalFailureHint(for: item.status) {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func portalFailureHint(for status: PortalProbeStatus) -> String? {
        switch status {
        case .dnsFailure:
            return "域名解析失败：校外访问通常需连接校园 Wi-Fi 或开启广工 VPN。"
        case .connectionOrTlsFailure(let isTimeout):
            return isTimeout
                ? "连接超时：教务服务响应缓慢或正值选课/查分高峰，可关闭代理后重试。"
                : "连接或证书握手异常：请确认未开启抓包/代理工具，或稍后重试。"
        case .offline:
            return "当前设备处于离线状态，请检查蜂窝网络或 Wi-Fi 连接。"
        case .idle, .checking, .reachable:
            return nil
        }
    }

    private var offlineFaqSection: some View {
        let filtered = OfflineFaqCatalog.filter(bundle: faqBundle, query: faqSearchQuery)
        let previewItems = Array(filtered.prefix(4))
        return Section("离线常见问题") {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                TextField("搜索校园网、导入、小组件或提醒...", text: $faqSearchQuery)
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !faqSearchQuery.isEmpty {
                    Button {
                        faqSearchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if previewItems.isEmpty {
                Text("未找到匹配的常见问题")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(previewItems) { article in
                    OfflineFaqAccordionRow(
                        article: article,
                        isExpanded: Binding(
                            get: { expandedFaqIds.contains(article.id) },
                            set: { isOpen in
                                if isOpen {
                                    expandedFaqIds.insert(article.id)
                                } else {
                                    expandedFaqIds.remove(article.id)
                                }
                            }
                        ),
                        onOpenPortalCheck: article.showPortalCheckShortcut
                            ? {
                                Task {
                                    _ = await container.portalReachability.runCheck()
                                    await refreshDiagnosticReportText()
                                }
                            }
                            : nil
                    )
                }
            }

            NavigationLink(value: GokeRoute.faq()) {
                LabeledContent("查看全部常见问题") {
                    Text("\(faqBundle.articles.count) 条")
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var qqFallbackSection: some View {
        Section {
            Button {
                showQqGroupSheet = true
            } label: {
                LabeledContent {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                } label: {
                    Text("仍未解决？前往 QQ 交流群反馈")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(.primary)
        }
    }

    private var reliabilityQqGroupSheet: some View {
        NavigationStack {
            List {
                Section("QQ 交流群") {
                    LabeledContent("群号") {
                        Text(Self.qqGroupNumber)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        #if canImport(UIKit)
                            UIPasteboard.general.string = Self.qqGroupNumber
                        #endif
                        actions.showToast(message: "已复制 QQ 群号")
                    } label: {
                        Label("复制群号", systemImage: "doc.on.doc")
                    }
                    if let url = URL(string: Self.qqGroupURLString) {
                        Button {
                            openURL(url)
                        } label: {
                            Label("一键加群", systemImage: "arrow.up.right.square")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("QQ 交流群")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showQqGroupSheet = false }
                }
            }
        }
    }

    private func copySanitizedPortalSummary() {
        let latestError = container.recentErrors.first.map { "[\($0.source)] \($0.summary)" }
        let summary = PortalDiagnosticsFormatter.formatSummary(
            snapshot: container.portalReachability.snapshot,
            appVersion: GokeAppVersion.fullLabel,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            recentErrorSummary: latestError
        )
        #if canImport(UIKit)
            UIPasteboard.general.string = summary
        #endif
        actions.showToast(message: "已复制脱敏诊断摘要")
    }

    private var permissionsSection: some View {
        let notifActionTitle: String =
            if reminderAuth.isAuthorized {
                "校准"
            } else if notificationPermState == .notDetermined {
                "开启"
            } else {
                "去设置"
            }

        let calendarDetail: String =
            switch eventKitAuth {
            case .fullAccess: "已开启完全访问"
            case .writeOnly: "仅写入，需升级为完全访问"
            case .denied: "已拒绝，需在系统设置开启"
            case .restricted: "受系统策略限制，无法修改"
            case .notDetermined: "未开启"
            case .unavailable: "当前设备不可用"
            }

        let calendarActionTitle: String? =
            switch eventKitAuth {
            case .fullAccess, .restricted, .unavailable: nil
            case .notDetermined: "授权"
            case .denied, .writeOnly: "去设置"
            }

        return Section("系统权限") {
            diagnosticRow(
                title: "本地通知",
                detail: reminderAuth.isAuthorized
                    ? "已授权 · \(plannedReminderCount) 条待触发"
                    : (notificationPermState == .denied ? "权限已拒绝，请前往系统设置开启" : "未授权，提醒无法送达"),
                statusText: reminderAuth.isAuthorized ? "正常" : (notificationPermState == .denied ? "已拒绝" : "待开启"),
                status: reminderAuth.isAuthorized ? .ok : .error,
                actionTitle: notifActionTitle
            ) {
                if !reminderAuth.isAuthorized && notificationPermState != .notDetermined {
                    SettingsUIHelpers.openAppSettings()
                    return
                }
                Task {
                    if !reminderAuth.isAuthorized {
                        _ = try? await container.reminderScheduler.requestAuthorization()
                    } else {
                        _ = await container.reminderScheduler.reschedule(
                            snapshot: container.snapshot,
                            settings: settingsStore.settings,
                            force: true
                        )
                    }
                    await runDiagnostics()
                }
            }

            diagnosticRow(
                title: "系统日历",
                detail: calendarDetail,
                statusText: eventKitAuth == .fullAccess ? "正常" : (eventKitAuth == .denied ? "已拒绝" : "可选"),
                status: eventKitAuth == .fullAccess ? .ok : (eventKitAuth == .denied ? .warning : .neutral),
                actionTitle: calendarActionTitle
            ) {
                if eventKitAuth == .denied || eventKitAuth == .writeOnly {
                    SettingsUIHelpers.openAppSettings()
                    return
                }
                Task {
                    _ = try? await container.eventKitBridge.requestFullAccess()
                    await runDiagnostics()
                }
            }

            diagnosticRow(
                title: "实时活动与灵动岛",
                detail: liveActivitiesEnabled
                    ? (activeLiveCourseId != nil ? "进行中" : "已开启")
                    : "未开启",
                statusText: liveActivitiesEnabled ? "可用" : "未开启",
                status: liveActivitiesEnabled ? .ok : .neutral,
                actionTitle: liveActivitiesEnabled ? "同步" : "设置"
            ) {
                if liveActivitiesEnabled {
                    Task {
                        await container.liveActivityManager.sync(snapshot: container.snapshot)
                        await runDiagnostics()
                        actions.showToast(message: "已同步实时活动状态")
                    }
                } else {
                    SettingsUIHelpers.openAppSettings()
                }
            }

            diagnosticRow(
                title: "后台 App 刷新",
                detail: bgRefreshState.detail,
                statusText: bgRefreshState.statusText,
                status: bgRefreshState.status,
                actionTitle: bgRefreshState.actionTitle
            ) {
                switch bgRefreshState {
                case .available:
                    container.scheduleBackgroundRefresh()
                    Task {
                        try? await Task.sleep(for: .milliseconds(300))
                        await runDiagnostics()
                        actions.showToast(
                            message: bgRefreshState == .taskNotPermitted ? "系统拒绝提交后台任务" : "已重新提交后台刷新"
                        )
                    }
                case .denied, .unknown:
                    SettingsUIHelpers.openAppSettings()
                case .restricted, .taskNotPermitted:
                    break
                }
            }
        }
    }

    private var platformHealthSection: some View {
        Section {
            DisclosureGroup("高级诊断", isExpanded: $showAdvancedDiagnostics) {
                diagnosticRow(
                    title: "小组件数据共享",
                    detail: container.appGroup.isAppGroupAvailable
                        ? "已开启 · \(container.appGroup.groupIdentifier)"
                        : "本地回退（签名未含 App Group）",
                    statusText: container.appGroup.isAppGroupAvailable ? "共享" : "本地回退",
                    status: container.appGroup.isAppGroupAvailable ? .ok : .warning,
                    actionTitle: "刷新快照"
                ) {
                    do {
                        try container.appGroup.writeWidgetSnapshot(
                            container.snapshot,
                            settings: settingsStore.settings,
                            reloadTimelines: true
                        )
                        Task {
                            await HotWaterStore(keychain: container.keychain, appGroup: container.appGroup)
                                .syncWidgetSnapshotFromPersistence(reloadTimelines: true)
                        }
                        widgetSnapshotMillis = container.appGroup.readWidgetSnapshot()?.generatedAtMillis
                        actions.showToast(message: "已刷新小组件快照")
                    } catch {
                        container.recordError(source: "Reliability.WidgetSnapshot", error: error)
                        actions.showToast(message: "刷新小组件快照失败：\(error.localizedDescription)")
                    }
                }

                diagnosticRow(
                    title: "小组件快照",
                    detail: widgetSnapshotMillis.map { "更新于 \(SettingsUIHelpers.formatDateTime(millis: $0))" }
                        ?? "尚未生成",
                    statusText: widgetSnapshotMillis != nil ? "就绪" : "待写入",
                    status: widgetSnapshotMillis != nil ? .ok : .neutral,
                    actionTitle: nil
                ) {}

                diagnosticRow(
                    title: "本地数据库",
                    detail: container.bootstrapError ?? "正常 · \(container.liveSnapshot.allRecords().count) 条记录",
                    statusText: container.bootstrapError == nil ? "健康" : "异常",
                    status: container.bootstrapError == nil ? .ok : .error,
                    actionTitle: container.bootstrapError == nil
                        ? nil
                        : (container.isBootstrapping ? "重试中..." : "重试")
                ) {
                    guard !container.isBootstrapping else { return }
                    Task {
                        await container.retryBootstrap()
                        await runDiagnostics()
                    }
                }
            }
        }
    }

    private var errorHistorySection: some View {
        Section {
            if container.recentErrors.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(theme.success)
                    Text("暂无异常")
                        .font(.body)
                        .foregroundStyle(.primary)
                }
                .padding(.vertical, 2)
            } else {
                ForEach(container.recentErrors.prefix(20)) { entry in
                    Button {
                        Task { await openDiagnosticSheet() }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(entry.source)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(entry.isFatal ? theme.error : .secondary)
                                if entry.isFatal {
                                    Text("严重")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(theme.error)
                                }
                                if !entry.uploadedCode.isEmpty {
                                    Text(entry.uploadedCode)
                                        .font(.caption2.monospaced().weight(.semibold))
                                        .foregroundStyle(theme.accent)
                                }
                                Spacer(minLength: 4)
                                Text(entry.formattedDateTime)
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            Text(entry.summary)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            Button {
                Task { await openDiagnosticSheet() }
            } label: {
                LabeledContent("查看并复制诊断报告") {
                    Text("\(container.recentErrors.count) 条")
                        .font(.subheadline)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
            }

            if !container.recentErrors.isEmpty {
                Button("清空异常日志", role: .destructive) {
                    showClearErrorsConfirm = true
                }
            }
        } header: {
            Text("异常与诊断日志")
        }
    }

    private var diagnosticReportSheet: some View {
        NavigationStack {
            List {
                Group {
                    Section("报告操作") {
                        HStack {
                            Button {
                                copyDiagnosticReport()
                            } label: {
                                Label(
                                    copiedDiagnosticReport ? "已复制" : "复制诊断报告",
                                    systemImage: copiedDiagnosticReport ? "checkmark" : "doc.on.doc"
                                )
                                .contentTransition(.symbolEffect(.replace))
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                            Spacer()
                            Text("\(container.recentErrors.count) 条记录")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }

                        if !container.recentErrors.isEmpty {
                            Button("清空异常日志", role: .destructive) {
                                showSheetClearErrorsConfirm = true
                            }
                        }
                    }

                    Section("诊断详情") {
                        Text(diagnosticReportText)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .padding(.vertical, 4)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .gokeRootScreen(background: .grouped)
            .navigationTitle("诊断报告")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showDiagnosticSheet = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        copyDiagnosticReport()
                    } label: {
                        Label(
                            copiedDiagnosticReport ? "已复制" : "复制",
                            systemImage: copiedDiagnosticReport ? "checkmark" : "doc.on.doc"
                        )
                        .contentTransition(.symbolEffect(.replace))
                    }
                }
            }
            .confirmationDialog("清空异常日志", isPresented: $showSheetClearErrorsConfirm, titleVisibility: .visible) {
                Button("清空全部日志", role: .destructive) {
                    Task {
                        await container.clearErrorLog()
                        await refreshDiagnosticReportText()
                        actions.showToast(message: "已清空诊断日志")
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除本地保留的所有运行时错误记录，此操作不可撤销。")
            }
        }
        .tint(theme.accent)
    }

    private func copyDiagnosticReport() {
        #if canImport(UIKit)
            UIPasteboard.general.string = diagnosticReportText
        #endif
        copiedDiagnosticReport = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            copiedDiagnosticReport = false
        }
    }

    private func diagnosticRow(
        title: String,
        detail: String,
        statusText: String,
        status: DiagnosticStatus,
        actionTitle: String?,
        action: @escaping () -> Void
    ) -> some View {
        let statusColor = status.color(in: theme)
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: status.systemImage)
                        .font(.subheadline)
                        .foregroundStyle(statusColor)
                    Text(title)
                        .font(.body)
                        .foregroundStyle(.primary)
                    Text(statusText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(statusColor)
                }
                Text(detail)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            if let actionTitle {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    private func runDiagnostics() async {
        reminderAuth = await container.reminderScheduler.authorizationStatus()
        notificationPermState = await SettingsUIHelpers.notificationPermissionState()
        eventKitAuth = await container.eventKitBridge.authorizationStatus()
        liveActivitiesEnabled = await container.liveActivityManager.areActivitiesEnabled()
        activeLiveCourseId = await container.liveActivityManager.activeCourseId()
        let submitDenied = await container.backgroundOrchestrator.isLastSubmissionDenied
        #if canImport(UIKit)
            switch UIApplication.shared.backgroundRefreshStatus {
            case .available:
                bgRefreshState = submitDenied ? .taskNotPermitted : .available
            case .denied:
                bgRefreshState = .denied
            case .restricted:
                bgRefreshState = .restricted
            @unknown default:
                bgRefreshState = .unknown
            }
        #else
            bgRefreshState = submitDenied ? .taskNotPermitted : .available
        #endif
        plannedReminderCount =
            container.reminderScheduler.planReminders(
                snapshot: container.snapshot,
                settings: settingsStore.settings
            ).count
        widgetSnapshotMillis = container.appGroup.readWidgetSnapshot()?.generatedAtMillis
        await container.refreshErrorLog()
        await refreshDiagnosticReportText()
    }

    private func openDiagnosticSheet() async {
        await container.refreshErrorLog()
        await refreshDiagnosticReportText()
        showDiagnosticSheet = true
    }

    private func refreshDiagnosticReportText() async {
        diagnosticReportText = await container.errorLog.formattedDiagnosticReport(
            limit: 20,
            portalSummary: container.portalReachability.latestCompactSummary
        )
    }
}

// MARK: - 9. AboutView

public struct AboutView: View {
    private static let qqGroupNumber = "1137453860"
    private static let qqGroupURLString = "https://qm.qq.com/q/VWUh0uEhKY"
    private static let projectURLString = "https://github.com/xihale/goke"

    private struct OssLibraryItem: Identifiable {
        let id: String
        let name: String
        let license: String
        let url: String
    }

    private static let ossLibraries: [OssLibraryItem] = [
        OssLibraryItem(id: "goke", name: "工课 · Goke", license: "Goke-NC-SA-2.0", url: "https://github.com/xihale/goke"),
        OssLibraryItem(
            id: "swift", name: "Swift & SwiftUI", license: "Apache-2.0 / Apple SDK", url: "https://swift.org"),
        OssLibraryItem(id: "sqlite", name: "SQLite", license: "Public Domain", url: "https://sqlite.org"),
        OssLibraryItem(
            id: "material-kolor", name: "Material Kolor (色板灵感)", license: "MIT",
            url: "https://github.com/jordond/material-kolor"),
    ]

    @Environment(AppContainer.self) private var container
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var qrFallbackIconSize: CGFloat = 72

    private enum AboutActiveSheet: Identifiable {
        case qqGroup
        case license
        case oss
        case errorLogs

        var id: String {
            switch self {
            case .qqGroup: "qqGroup"
            case .license: "license"
            case .oss: "oss"
            case .errorLogs: "errorLogs"
            }
        }
    }

    @State private var activeSheet: AboutActiveSheet?
    @State private var errorLogs: [GokeErrorEntry] = []
    @State private var uploadingErrorIds: Set<String> = []
    @State private var failedUploadErrorIds: Set<String> = []
    @State private var copiedErrorCodeId: String?
    @State private var showClearErrorLogsConfirm: Bool = false
    @State private var updateManager = AppUpdateManager.shared
    @State private var copiedLicenseText: Bool = false

    public init() {}

    public var body: some View {
        List {
            Group {
                brandHeaderSection
                updateCheckerSection
                communityAndDiagnosticsSection
                diagnosticsAndTelemetrySection
                licenseAndAckSection
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .gokeRootScreen(background: .grouped)
        .gokeDetailScreen(title: "关于")
        .task {
            errorLogs = await container.errorLog.entries()
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .qqGroup:
                qqGroupSheet
                    .gokeSheet(detents: [.medium, .large])
            case .license:
                licenseSheet
                    .gokeSheet(detents: [.medium, .large])
            case .oss:
                ossAcknowledgmentsSheet
                    .gokeSheet(detents: [.medium, .large])
            case .errorLogs:
                errorLogsSheet
                    .gokeSheet(detents: [.medium, .large])
            }
        }
    }

    private var brandHeaderSection: some View {
        Section {
            VStack(spacing: 8) {
                GokeBrandMark(size: 72)
                    .padding(.bottom, 4)

                Text("工课 · Goke")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.primary)

                Text("广工课表与日程")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Text(GokeAppVersion.fullLabel)
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .accessibilityElement(children: .combine)
        }
    }

    private var updateCheckerSection: some View {
        Section {
            LabeledContent("当前版本") {
                Text(GokeAppVersion.shortLabel)
                    .monospacedDigit()
            }
            .contextMenu {
                Button {
                    #if canImport(UIKit)
                        UIPasteboard.general.string = GokeAppVersion.fullLabel
                    #endif
                    actions.showToast(message: "已复制版本号")
                } label: {
                    Label("复制版本号", systemImage: "doc.on.doc")
                }
            }

            LabeledContent("构建号") {
                Text(GokeAppVersion.buildNumber)
                    .monospacedDigit()
            }

            Button {
                Task {
                    let result = await updateManager.checkManually()
                    switch result {
                    case .upToDate:
                        actions.showToast(message: "当前已是最新版本")
                    case .failed(let message):
                        actions.showToast(message: message)
                    case .idle, .checking, .available:
                        break
                    }
                }
            } label: {
                LabeledContent {
                    if updateManager.isChecking {
                        ProgressView()
                            .controlSize(.small)
                    } else if let update = updateManager.availableUpdate {
                        HStack(spacing: 6) {
                            Text("有新版本 v\(update.version)")
                                .monospacedDigit()
                                .foregroundStyle(theme.accent)
                            disclosureChevron
                        }
                    } else if updateManager.status == .upToDate {
                        Text("已是最新")
                            .foregroundStyle(.secondary)
                    } else {
                        disclosureChevron
                    }
                } label: {
                    aboutRowLabel("检查更新", systemImage: "arrow.down.circle")
                }
            }
            .tint(.primary)
            .disabled(updateManager.isChecking)

            Button {
                if updateManager.isSideStoreInstalled, let sourceURL = updateManager.sideStoreAddSourceURL {
                    openURL(sourceURL)
                } else {
                    updateManager.copySourceURLToPasteboard()
                    actions.showToast(message: "已复制 SideStore 源地址")
                }
            } label: {
                LabeledContent {
                    HStack(spacing: 6) {
                        Text(updateManager.isSideStoreInstalled ? "一键添加" : "复制地址")
                            .foregroundStyle(.secondary)
                        Image(systemName: updateManager.isSideStoreInstalled ? "arrow.up.right" : "doc.on.doc")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                } label: {
                    aboutRowLabel("SideStore 软件源", systemImage: "plus.app")
                }
            }
            .tint(.primary)
            .contextMenu {
                if let sourceURL = updateManager.sideStoreAddSourceURL {
                    Button {
                        openURL(sourceURL)
                    } label: {
                        Label("用 SideStore 打开", systemImage: "plus.app")
                    }
                }
                Button {
                    updateManager.copySourceURLToPasteboard()
                    actions.showToast(message: "已复制 SideStore 源地址")
                } label: {
                    Label("复制源地址", systemImage: "doc.on.doc")
                }
            }
        } header: {
            Text("版本与更新")
        } footer: {
            Text("通过 GitHub Releases 检查 iOS 新版本，支持订阅 SideStore 软件源自动更新。")
        }
    }

    private var communityAndDiagnosticsSection: some View {
        Section("链接与反馈") {
            if let projectURL = URL(string: Self.projectURLString) {
                Link(destination: projectURL) {
                    LabeledContent {
                        HStack(spacing: 6) {
                            Text("GitHub")
                                .foregroundStyle(.secondary)
                            externalLinkIndicator
                        }
                    } label: {
                        aboutRowLabel("项目主页", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                }
                .tint(.primary)
            }

            NavigationLink(value: GokeRoute.faq()) {
                aboutRowLabel("帮助与常见问题", systemImage: "questionmark.circle")
            }

            Button {
                activeSheet = .qqGroup
            } label: {
                LabeledContent {
                    HStack(spacing: 6) {
                        Text(Self.qqGroupNumber)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        disclosureChevron
                    }
                } label: {
                    aboutRowLabel("QQ 交流群", systemImage: "person.2")
                }
            }
            .tint(.primary)
        }
    }

    private var diagnosticsAndTelemetrySection: some View {
        Section {
            Toggle(
                isOn: Binding(
                    get: { settingsStore.settings.telemetryEnabled },
                    set: { enabled in
                        settingsStore.update {
                            $0.telemetryEnabled = enabled
                            $0.telemetryNoticeSeen = true
                        }
                        if enabled {
                            Task {
                                await container.maybePingTelemetryDaily()
                            }
                        }
                    }
                )
            ) {
                aboutRowLabel("每日匿名活跃统计", systemImage: "chart.bar.xaxis")
            }
            .tint(theme.accent)

            Button {
                Task {
                    errorLogs = await container.errorLog.entries()
                    activeSheet = .errorLogs
                }
            } label: {
                LabeledContent {
                    HStack(spacing: 6) {
                        Text(errorLogs.isEmpty ? "无异常" : "\(errorLogs.count) 条")
                            .monospacedDigit()
                            .foregroundStyle(errorLogs.isEmpty ? Color.secondary : theme.error)
                        disclosureChevron
                    }
                } label: {
                    aboutRowLabel("异常记录", systemImage: "doc.text.magnifyingglass")
                }
            }
            .tint(.primary)
        } header: {
            Text("诊断与统计")
        } footer: {
            Text("每天前台最多发送一次版本、渠道与系统计数，不含设备 ID 与个人数据；异常堆栈仅在你主动点击「一键匿名上报」时上传。")
        }
    }

    private var licenseAndAckSection: some View {
        Section("协议与致谢") {
            Button {
                activeSheet = .license
            } label: {
                LabeledContent {
                    HStack(spacing: 6) {
                        Text("Goke-NC-SA-2.0")
                            .foregroundStyle(.secondary)
                        disclosureChevron
                    }
                } label: {
                    aboutRowLabel("许可协议", systemImage: "doc.text")
                }
            }
            .tint(.primary)

            Button {
                activeSheet = .oss
            } label: {
                LabeledContent {
                    HStack(spacing: 6) {
                        Text("\(Self.ossLibraries.count) 项")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        disclosureChevron
                    }
                } label: {
                    aboutRowLabel("开源致谢", systemImage: "heart.text.square")
                }
            }
            .tint(.primary)
        }
    }

    private func aboutRowLabel(_ title: String, systemImage: String, tint: Color? = nil) -> some View {
        Label {
            Text(title)
                .foregroundStyle(.primary)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(tint ?? theme.accent)
        }
    }

    private var disclosureChevron: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }

    private var externalLinkIndicator: some View {
        Image(systemName: "arrow.up.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var sheetCloseButton: some View {
        if #available(iOS 26, *) {
            Button(role: .close) { activeSheet = nil }
        } else {
            Button("关闭") { activeSheet = nil }
        }
    }

    private var errorLogsSheet: some View {
        NavigationStack {
            List {
                if errorLogs.isEmpty {
                    ContentUnavailableView("暂无异常记录", systemImage: "checkmark.seal")
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } else {
                    ForEach(errorLogs) { entry in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(entry.source)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(entry.isFatal ? theme.error : Color.secondary)
                                Spacer()
                                Text(entry.formattedDateTime)
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            Text(entry.summary)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                            if !entry.detail.isEmpty {
                                Text(entry.detail)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(4)
                            }

                            if !entry.uploadedCode.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("排查识别码（已匿名上报）")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    HStack {
                                        Text(entry.uploadedCode)
                                            .font(.subheadline.monospaced().weight(.semibold))
                                            .foregroundStyle(theme.accent)
                                            .textSelection(.enabled)
                                        Spacer()
                                        Button {
                                            #if canImport(UIKit)
                                                UIPasteboard.general.string = entry.uploadedCode
                                            #endif
                                            copiedErrorCodeId = entry.id
                                            actions.showToast(message: "已复制排查识别码")
                                        } label: {
                                            Label(
                                                copiedErrorCodeId == entry.id ? "已复制" : "复制识别码",
                                                systemImage: copiedErrorCodeId == entry.id ? "checkmark" : "doc.on.doc"
                                            )
                                        }
                                        .buttonStyle(.bordered)
                                        .buttonBorderShape(.capsule)
                                        .controlSize(.small)
                                    }
                                }
                                .padding(.top, 2)
                            } else {
                                HStack(spacing: 8) {
                                    Button {
                                        uploadingErrorIds.insert(entry.id)
                                        failedUploadErrorIds.remove(entry.id)
                                        Task {
                                            let result = await container.uploadErrorEntry(entry)
                                            uploadingErrorIds.remove(entry.id)
                                            switch result {
                                            case .success(let code):
                                                errorLogs = await container.errorLog.entries()
                                                actions.showToast(message: "已匿名上报，识别码：\(code)")
                                            case .failed:
                                                failedUploadErrorIds.insert(entry.id)
                                            }
                                        }
                                    } label: {
                                        if uploadingErrorIds.contains(entry.id) {
                                            ProgressView()
                                                .controlSize(.small)
                                        } else {
                                            Label("一键匿名上报", systemImage: "icloud.and.arrow.up")
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .buttonBorderShape(.capsule)
                                    .controlSize(.small)
                                    .disabled(uploadingErrorIds.contains(entry.id))

                                    Button {
                                        #if canImport(UIKit)
                                            UIPasteboard.general.string =
                                                entry.detail.isEmpty ? entry.summary : entry.detail
                                        #endif
                                        actions.showToast(message: "已复制报错信息，可粘贴发给开发者")
                                    } label: {
                                        Label("复制堆栈", systemImage: "doc.on.doc")
                                    }
                                    .buttonStyle(.bordered)
                                    .buttonBorderShape(.capsule)
                                    .controlSize(.small)
                                }
                                .padding(.top, 2)

                                if failedUploadErrorIds.contains(entry.id) {
                                    Text("上报失败，请检查网络后重试，或直接复制堆栈发给开发者")
                                        .font(.caption2)
                                        .foregroundStyle(theme.error)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .gokeRootScreen(background: .grouped)
            .navigationTitle("异常日志（\(errorLogs.count)）")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    sheetCloseButton
                }
                if !errorLogs.isEmpty {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button("复制报告") {
                            Task {
                                let report = await container.errorLog.formattedDiagnosticReport()
                                #if canImport(UIKit)
                                    UIPasteboard.general.string = report
                                #endif
                                actions.showToast(message: "已复制诊断日志报告")
                            }
                        }
                        Button("清空", role: .destructive) {
                            showClearErrorLogsConfirm = true
                        }
                    }
                }
            }
            .confirmationDialog("清空异常日志", isPresented: $showClearErrorLogsConfirm, titleVisibility: .visible) {
                Button("清空全部日志", role: .destructive) {
                    Task {
                        await container.clearErrorLog()
                        errorLogs = []
                        actions.showToast(message: "已清空异常日志")
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除本地保留的所有运行时错误记录，此操作不可撤销。")
            }
        }
        .tint(theme.accent)
    }

    private var ossAcknowledgmentsSheet: some View {
        NavigationStack {
            List {
                Section("核心依赖与灵感来源") {
                    ForEach(Self.ossLibraries) { item in
                        if let url = URL(string: item.url) {
                            Link(destination: url) {
                                LabeledContent {
                                    HStack(spacing: 6) {
                                        Text(item.license)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        externalLinkIndicator
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name)
                                            .font(.body)
                                            .foregroundStyle(.primary)
                                        Text(item.url)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .tint(.primary)
                        }
                    }
                }

                Section("社区致谢") {
                    Text("感谢所有参与工课测试、提交反馈、分享教务适配与使用建议的广工同学和开源社区贡献者。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .gokeRootScreen(background: .grouped)
            .navigationTitle("开源致谢")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    sheetCloseButton
                }
            }
        }
        .tint(theme.accent)
    }

    private var qqGroupSheet: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 12) {
                        qrCodeView(payload: Self.qqGroupURLString)
                            .frame(width: 200, height: 200)
                            .padding(10)
                            .background(
                                Color.white,
                                in: RoundedRectangle(cornerRadius: GokeRadius.card, style: .continuous)
                            )
                            .accessibilityLabel("Goke 会员制餐厅二维码，QQ \(Self.qqGroupNumber)")

                        VStack(spacing: 4) {
                            Text("Goke 会员制餐厅")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text("QQ \(Self.qqGroupNumber)")
                                .font(.subheadline)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }

                Section {
                    Button {
                        #if canImport(UIKit)
                            UIPasteboard.general.string = Self.qqGroupNumber
                        #endif
                        actions.showToast(message: "已复制 QQ 群号")
                    } label: {
                        LabeledContent {
                            Text(Self.qqGroupNumber)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        } label: {
                            aboutRowLabel("复制群号", systemImage: "doc.on.doc")
                        }
                    }
                    .tint(.primary)

                    if let joinURL = URL(string: Self.qqGroupURLString) {
                        Link(destination: joinURL) {
                            LabeledContent {
                                externalLinkIndicator
                            } label: {
                                aboutRowLabel("打开 QQ", systemImage: "arrow.up.right.square")
                            }
                        }
                        .tint(.primary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .gokeRootScreen(background: .grouped)
            .navigationTitle("QQ 交流群")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    sheetCloseButton
                }
            }
        }
        .tint(theme.accent)
    }

    @ViewBuilder
    private func qrCodeView(payload: String) -> some View {
        #if canImport(CoreImage) && canImport(UIKit)
            if let image = Self.generateQRCodeImage(from: payload) {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
            } else {
                Image(systemName: "qrcode")
                    .resizable()
                    .scaledToFit()
                    .frame(width: qrFallbackIconSize, height: qrFallbackIconSize)
                    .foregroundStyle(.secondary)
            }
        #else
            Image(systemName: "qrcode")
                .resizable()
                .scaledToFit()
                .frame(width: qrFallbackIconSize, height: qrFallbackIconSize)
                .foregroundStyle(.secondary)
        #endif
    }

    #if canImport(CoreImage) && canImport(UIKit)
        private static let qrCIContext = CIContext()
        private static let cachedQqGroupQRImage: UIImage? = renderQRCodeImage(from: qqGroupURLString)

        private static func generateQRCodeImage(from string: String) -> UIImage? {
            if string == qqGroupURLString {
                return cachedQqGroupQRImage
            }
            return renderQRCodeImage(from: string)
        }

        private static func renderQRCodeImage(from string: String) -> UIImage? {
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data(string.utf8)
            filter.correctionLevel = "M"
            guard let outputImage = filter.outputImage else { return nil }
            let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
            guard let cgImage = qrCIContext.createCGImage(scaled, from: scaled.extent) else { return nil }
            return UIImage(cgImage: cgImage)
        }
    #endif

    private var licenseSheet: some View {
        NavigationStack {
            ScrollView {
                Text(Self.gokeLicenseText)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(GokeSpacing.lg)
            }
            .background(theme.systemBackground.ignoresSafeArea())
            .navigationTitle("Goke-NC-SA-2.0")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    sheetCloseButton
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        #if canImport(UIKit)
                            UIPasteboard.general.string = Self.gokeLicenseText
                        #endif
                        copiedLicenseText = true
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(2))
                            copiedLicenseText = false
                        }
                    } label: {
                        Label(
                            copiedLicenseText ? "已复制" : "复制全文",
                            systemImage: copiedLicenseText ? "checkmark" : "doc.on.doc"
                        )
                        .contentTransition(.symbolEffect(.replace))
                    }
                }
            }
        }
        .tint(theme.accent)
    }

    private static let gokeLicenseText = """
        Goke Noncommercial Share-Alike License 2.0 (Goke-NC-SA-2.0)
        Adapted from PolyForm Noncommercial License 1.0.0

        Copyright (c) 2025-2026 xihale (https://github.com/xihale/goke)
        Required Notice: Copyright (c) xihale — Goke (https://github.com/xihale/goke)

        Notice on Adaptation:
        This license is adapted from the PolyForm Noncommercial License 1.0.0
        (https://polyformproject.org/licenses/noncommercial/1.0.0), adding Share-Alike
        and Corresponding Source Availability terms for derivative works and network
        services. Because this document modifies the standard PolyForm text, it is not
        an unmodified PolyForm license and is not an OSI-approved Open Source license.

        ================================================================================

        1. Acceptance

        In order to get any license under these terms, you must agree to them as both
        strict obligations and conditions to all your licenses.

        2. Copyright License

        The licensor grants you a copyright license to use the software for any
        permitted purpose.

        3. Distribution License and Network Use

        The licensor grants you an additional copyright license to distribute copies
        of the software and to make the software accessible to others over a computer
        network, for a permitted purpose, provided that you comply with all conditions
        of Sections 4, 5, and 6.

        4. Changes, Derivative Works, and Share-Alike Source Availability

        The licensor grants you an additional copyright license to make changes and
        new works based on the software—including forks, modified builds, plugins,
        wrappers, companion tools, and bundled distributions—for a permitted purpose,
        conditioned upon all of the following:

          a) Share-Alike: Any modified version, new work, or derivative suite that you
             distribute or make publicly accessible (including over a network) must be
             licensed as a whole under this same License (Goke-NC-SA-2.0). You may not
             add commercial permissions or remove, weaken, or bypass any noncommercial
             or source-availability restriction.

          b) Corresponding Source Availability: If you distribute any binary, build,
             package, container image, or derivative suite, or make any modified or
             unmodified version accessible to external users over a network, you must
             simultaneously make the complete corresponding source code (including all
             modifications, build instructions, and configuration scripts) publicly and
             freely available to every recipient and network user without charge.

          c) Modification Notices: You must retain all original attribution and
             clearly state in modified files and documentation that you changed the
             software and the date of your changes.

        5. Noncommercial Use Restriction

        No license is granted under these terms for commercial activity using either
        the software itself or any modified version, fork, plugin, bundle, service, or
        derivative suite based on the software. Unless you obtain separate written
        permission from the licensor, the following are not permitted:

          a) Commercial Distribution and Bundling: Selling, charging fees for,
             monetizing downloads of, offering paid app-store or package listings for,
             selling pre-installed hardware or images containing, or bundling the
             software or any derivative suite with any commercial product or service.

          b) Commercial Services: Providing paid consulting, paid deployment, paid
             installation, paid customization, paid integration, paid technical
             support, or paid training services centered around the software or any
             derivative suite.

          c) Advertising and Monetization: Injecting, displaying, or operating
             advertisements, ad networks, sponsored placements, affiliate links,
             paywalls, paid memberships, paid feature unlocks, or user-data / traffic
             monetization in or alongside the software, its clients, servers, web
             interfaces, or any derivative suite.

          d) Commercial Hosting and Business Operations: Operating the software or any
             derivative suite as a paid or commercial SaaS/hosted service, or using it
             within or on behalf of any for-profit business or revenue-generating
             activities.

        6. Notices

        You must ensure that anyone who gets a copy of any part of the software or any
        derivative suite from you also gets a copy of these terms, together with the
        full text of all lines above starting with "Required Notice:" and all original
        copyright notices. You may not imply endorsement by or official affiliation
        with the licensor without prior written consent.

        7. Patent License and Patent Defense

        The licensor grants you a patent license to the software, covering patent
        claims the licensor can license, or becomes able to license, that you would
        infringe by using the software, for a permitted purpose.

        If you make any written claim that the software infringes or contributes to
        infringement of any patent, your patent license for the software granted under
        these terms ends immediately. If your company makes such a claim, your patent
        license ends immediately for work on behalf of your company.

        8. Fair Use and No Other Rights

        You may have "fair use" or equivalent statutory rights for the software under
        applicable law. These terms do not limit them. These terms do not grant any
        trademark rights or any other rights not expressly stated.

        9. Violations

        Any intentional violation of Section 4 (Share-Alike and Source Availability)
        or Section 5 (Noncommercial Use Restriction) terminates your licenses under
        these terms immediately.

        For any other first-time inadvertent violation, the first time you are notified
        in writing that you have violated any of these terms, or done anything with
        the software not covered by your licenses, your licenses can nonetheless
        continue if you come into full compliance with these terms, and take practical
        steps to correct past violations, within 32 days of receiving notice. Otherwise,
        all your licenses end immediately.

        10. No Liability

        ***As far as the law allows, the software comes as is, without any warranty or
        condition, and the licensor will not be liable to you for any damages arising
        out of these terms or the use or nature of the software, under any kind of
        legal claim.***

        11. Definitions

        "Licensor" means xihale and the respective copyright holders offering these
        terms.

        "Software" means the publicly released source code, binaries, web interfaces,
        landing pages, and documentation of Goke (工课) made available by the licensor
        under these terms (excluding separate private third-party protocol adapters
        withheld from public source release to prevent protocol abuse).

        "Derivative Suites" means any modified version, fork, repackaged build,
        plugin, extension, companion app, wrapper service, container bundle, or
        combined software suite based on, incorporating, or derived from any
        copyrightable portion of the software.

        "Permitted Purpose" means noncommercial personal use, personal study, private
        entertainment, hobbyist use, academic or public-interest research,
        experimentation, and testing for public knowledge, or noncommercial use by
        noncommercial educational or charitable organizations without direct or
        indirect commercial advantage.

        "Commercial Activity" means any activity intended for or directed toward
        commercial advantage, monetary compensation, advertising revenue, paid service
        delivery, or business monetization, whether direct or indirect.

        "You" means the individual or entity agreeing to these terms.

        "Your company" means any legal entity, sole proprietorship, or other kind of
        organization that you work for, plus all organizations that have control over,
        are under the control of, or are under common control with that organization.

        "Control" means ownership of substantially all the assets of an entity, or the
        power to direct its management and policies by vote, contract, or otherwise.
        Control can be direct or indirect.

        "Your licenses" means all the licenses granted to you for the software under
        these terms.

        "Use" means anything you do with the software requiring one of your licenses.

        ================================================================================

        12. 中文说明（非正式参考译文，如有歧义以英文正文为准）

        本协议为《Goke 非商业共享协议 2.0》（Goke-NC-SA-2.0），基于 PolyForm
        Noncommercial License 1.0.0 修订，补充了衍生作品同协议共享与源码公开要求：

        1. 非商业用途：允许用于个人日常使用、学习研究、兴趣探索及非营利学术/公益场景。
        2. 商业限制：未经著作权人书面许可，不得将本软件及其衍生版本用于商业分发、付费
           服务、广告变现、商业 SaaS 托管或营利性机构业务。
        3. 衍生同协议共享（Share-Alike）：基于本软件的修改、衍生版本或对外提供的网络
           服务，须继续沿用本协议（Goke-NC-SA-2.0）发布，向接收方与网络用户公开对应
           的源代码，并保留原作者版权声明。
        4. 违约与免责：故意违反非商业条款或同协议共享义务的，授权立即终止；其余首次
           非故意违约在收到书面通知后 32 日内纠正的，许可可继续有效。本软件按“现状”
           提供，不承担任何明示或默示担保及赔偿责任。
        """
}
