import Combine
import Foundation
import GokeCore
import GokeShared
import SwiftUI

@MainActor
private final class MeCampusSummaryCacheBox {
    var hasDecodedGrades: Bool = false
    var lastGradesData: Data?
    /// 上次计算均绩时用的培养方案课程编号；方案变了要重算。
    var lastPlanCodes: [String]?
    var weightedGpa: Double?

    var hasDecodedTzcs: Bool = false
    var lastTzcsData: Data?
    var physicalScore: String?

    var hasDecodedErke: Bool = false
    var lastErkeData: Data?
    var erkeHoursText: String?

    var hasDecodedRepair: Bool = false
    var lastRepairStateData: Data?
    var lastRepairPrefsData: Data?
    var repairActiveCount: Int = 0
}

/// Root hub for the `Me` tab. Native iOS Settings-style `insetGrouped` list: a profile-style campus
/// hub row, tinted-badge navigation rows with live trailing status, and `.searchable` over the
/// settings catalog.
struct MeView: View {
    private static let gradesCacheKey = CampusStorageKeys.gradesCache
    private static let tzcsCacheKey = "app.goke.ios.campus.tzcsCache.v1"
    private static let calendarSourceIdsKey = "app.goke.ios.calendarSync.sourceIds.v1"
    private static let calendarSyncEnabledKey = "app.goke.ios.calendarSync.enabled.v1"

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    @State private var searchQuery: String = ""

    @State private var jxfwStudentId: String?
    @State private var cachedWeightedGpa: Double?
    @State private var cachedPhysicalScore: String?
    @State private var cachedErkeHoursText: String?
    @State private var cachedRepairActiveCount: Int = 0
    @State private var campusSummaryCache = MeCampusSummaryCacheBox()
    @State private var reminderAuth: ReminderAuthorizationSnapshot = .denied
    @State private var calendarAuthState: EventKitAuthorizationState = .notDetermined
    @State private var calendarSyncEnabled: Bool = false
    @State private var selectedCalendarCount: Int = 0
    @State private var hotWaterClient: HotWaterClient?
    @State private var updateManager = AppUpdateManager.shared

    init() {}

    private var live: AppSnapshot { container.liveSnapshot }
    private var currentSemester: Semester? { live.currentSemester }

    private var currentWeekText: String? {
        guard let sem = currentSemester else { return nil }
        let cal = SemesterCalendar(semester: sem)
        let week = cal.weekOf(.today())
        if week < 1 {
            return "开课前"
        } else if week > sem.totalWeeks {
            return "学期已结束"
        }
        return "第 \(week) 周"
    }

    private var trashCount: Int {
        container.deletedRecordCount
    }

    private var upcomingExamCount: Int {
        let settings = settingsStore.settings
        return container.examSchedule(
            now: LocalDateTime.now(),
            manualDeferredKeys: settings.deferredExamKeys,
            dismissedAutoDeferredKeys: settings.dismissedAutoDeferredExamKeys
        ).upcoming.count
    }

    private var activeCountdownCount: Int {
        CountdownSchedule.build(snapshot: live, today: .today()).allActive.count
    }

    private var appearanceName: String {
        switch settingsStore.settings.darkMode {
        case .SYSTEM: "跟随系统"
        case .LIGHT: "浅色"
        case .DARK: "深色"
        }
    }

    private var enabledReminderCount: Int {
        let s = settingsStore.settings
        var count = 0
        if s.remindCourse { count += 1 }
        if s.remindExam { count += 1 }
        if s.remindTask { count += 1 }
        if s.remindEvent { count += 1 }
        if s.dailyDigest { count += 1 }
        if s.eveningDigest { count += 1 }
        return count
    }

    private var reminderStatusText: String {
        let count = enabledReminderCount
        if count == 0 {
            return "已关闭"
        }
        if !reminderAuth.isAuthorized {
            return "\(count) 项待授权"
        }
        return "已开启 \(count) 项"
    }

    private var calendarSyncStatusText: String {
        let webDavEnabled = container.webDavSync.preferences.enabled
        let activeSubCount = container.calendarSubscriptions.subscriptions.filter(\.enabled).count
        let calPart: String? =
            switch calendarAuthState {
            case .fullAccess:
                if !calendarSyncEnabled {
                    nil
                } else if selectedCalendarCount > 0 {
                    "日历 \(selectedCalendarCount)"
                } else {
                    "日历已开启"
                }
            case .writeOnly:
                "仅写入"
            case .denied, .restricted, .notDetermined, .unavailable:
                nil
            }

        var parts: [String] = []
        if webDavEnabled {
            parts.append("WebDAV")
        }
        if activeSubCount > 0 {
            parts.append("订阅 \(activeSubCount)")
        }
        if let calPart {
            parts.append(calPart)
        }
        if parts.count > 1 {
            return parts.joined(separator: " · ")
        }
        if webDavEnabled {
            return "WebDAV 已开启"
        }
        if activeSubCount > 0 {
            return "订阅 \(activeSubCount) 个"
        }
        switch calendarAuthState {
        case .fullAccess:
            guard calendarSyncEnabled else { return "已关闭" }
            if selectedCalendarCount > 0 {
                return "已选 \(selectedCalendarCount) 个"
            }
            return "已开启"
        case .writeOnly:
            return "仅写入"
        case .denied, .restricted:
            return "未授权"
        case .notDetermined, .unavailable:
            return "未开启"
        }
    }

    private var hotWaterStatusInfo: (text: String, tint: Color?) {
        guard let state = hotWaterClient?.state, state.isBound else { return ("未绑定", nil) }
        if state.phase == .valveOpen {
            return ("出水中", theme.accent)
        }
        if state.isArrearage {
            return ("欠费 ¥\(String(format: "%.2f", state.balanceYuan))", theme.error)
        }
        let threshold = Double(state.config.arrearsThresholdYuan)
        return ("¥\(String(format: "%.2f", state.balanceYuan))", state.balanceYuan <= threshold ? theme.error : nil)
    }

    private var trimmedSearchQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearchActive: Bool {
        !trimmedSearchQuery.isEmpty
    }

    private var searchMatches: [MeSettingsSearchItem] {
        MeSettingsSearchCatalog.search(query: trimmedSearchQuery)
    }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                if isSearchActive {
                    searchResultsContent
                } else {
                    campusHubSection
                    academicSection
                    campusToolsSection
                    settingsSection
                    dataConnectSection
                    aboutSection
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .refreshable {
                await refreshLiveStatuses()
            }
            .onChange(of: router.reselectCount(for: .me)) { _, _ in
                withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                    proxy.scrollTo("me.top", anchor: .top)
                }
            }
        }
        .gokeRootScreen(background: .grouped)
        .navigationTitle("我的")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        .searchable(
            text: $searchQuery,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: "搜索设置、功能或关键词"
        )
        .task {
            await refreshLiveStatuses()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await refreshLiveStatuses() }
            }
        }
        .onChange(of: router.mePath.isEmpty) { _, isAtRoot in
            if isAtRoot {
                Task { await refreshLiveStatuses() }
            }
        }
        .onChange(of: router.selectedTab) { _, newTab in
            if newTab == .me && router.mePath.isEmpty {
                Task { await refreshLiveStatuses() }
            }
        }
        // 成绩缓存变了（成绩页刷新 / 成绩单直查）要重算均绩；只读本机缓存，不触发任何网络请求。
        .onReceive(NotificationCenter.default.publisher(for: .gokeCampusGradesCacheDidChange)) { _ in
            Task { await refreshLiveStatuses() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .gokeCampusErkeCacheDidChange)) { _ in
            Task { await refreshLiveStatuses() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .gokeCampusRepairCacheDidChange)) { _ in
            Task { await refreshLiveStatuses() }
        }
    }

    // MARK: - Search Results

    @ViewBuilder
    private var searchResultsContent: some View {
        if searchMatches.isEmpty {
            ContentUnavailableView.search(text: trimmedSearchQuery)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        } else {
            Section {
                ForEach(searchMatches) { item in
                    NavigationLink(value: item.route) {
                        searchRowLabel(item)
                    }
                }
            } header: {
                Text("搜索结果 \(searchMatches.count)")
            }
        }
    }

    @ViewBuilder
    private func searchRowLabel(_ item: MeSettingsSearchItem) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(highlightedText(item.title, query: trimmedSearchQuery))
                    .font(GokeTypography.body)
                let metaText = item.subtitle.isEmpty ? item.section : "\(item.section) · \(item.subtitle)"
                Text(highlightedText(metaText, query: trimmedSearchQuery))
                    .font(GokeTypography.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } icon: {
            Image(systemName: item.systemImage)
                .foregroundStyle(Self.badgeTint(forSection: item.section, theme: theme))
        }
    }

    private static func badgeTint(forSection section: String, theme: GokeTheme) -> Color {
        switch section {
        case "学业", "校园服务", "课表与学期", "成绩与绩点":
            GokeIconTint.academic.color(in: theme)
        case "校园工具":
            GokeIconTint.campusTool.color(in: theme)
        case "设置", "偏好设置", "显示与交互", "提醒与通知",
            "数据与连接", "同步与数据", "数据与备份",
            "关于", "更多":
            GokeIconTint.neutral.color(in: theme)
        default:
            GokeIconTint.neutral.color(in: theme)
        }
    }

    private func highlightedText(_ text: String, query: String) -> AttributedString {
        var attributed = AttributedString(text)
        let tokens =
            query
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return attributed }

        for token in tokens {
            var searchRange = attributed.startIndex..<attributed.endIndex
            while let range = attributed[searchRange].range(
                of: token, options: [.caseInsensitive, .diacriticInsensitive])
            {
                attributed[range].foregroundColor = theme.accent
                attributed[range].inlinePresentationIntent = .stronglyEmphasized
                if range.upperBound < attributed.endIndex {
                    searchRange = range.upperBound..<attributed.endIndex
                } else {
                    break
                }
            }
        }
        return attributed
    }

    // MARK: - Campus Hub (profile-style row)

    private var campusHubSection: some View {
        Section {
            NavigationLink(value: GokeRoute.jxfw()) {
                MeProfileRow(title: campusHubTitle, subtitle: campusHubSubtitle)
            }
            .id("me.top")
        }
    }

    private var campusHubTitle: String {
        if let sid = jxfwStudentId, !sid.isEmpty {
            return "学号 \(sid)"
        }
        return "绑定广工教务"
    }

    private var campusHubSubtitle: String? {
        if let sid = jxfwStudentId, !sid.isEmpty {
            if let semName = currentSemester?.name, !semName.isEmpty {
                if let week = currentWeekText {
                    return "\(semName) · \(week)"
                }
                return semName
            }
            return currentWeekText ?? "管理课表与考试"
        }
        return "同步课表、考试与成绩"
    }

    // MARK: - Sections

    private var academicSection: some View {
        let academicTint = GokeIconTint.academic.color(in: theme)
        return Section("学业") {
            navRow(
                "课表与学期",
                systemImage: "tablecells",
                tint: academicTint,
                route: .editTimetable()
            )
            let upcomingExams = upcomingExamCount
            navRow(
                "考试安排",
                systemImage: "calendar.badge.clock",
                tint: academicTint,
                detail: upcomingExams > 0 ? "\(upcomingExams) 场待考" : nil,
                detailColor: upcomingExams > 0 ? theme.accent : nil,
                route: .exams
            )
            let activeCountdowns = activeCountdownCount
            navRow(
                "倒数日",
                systemImage: "hourglass",
                tint: academicTint,
                detail: activeCountdowns > 0 ? "\(activeCountdowns) 个进行中" : nil,
                detailColor: activeCountdowns > 0 ? theme.accent : nil,
                route: .countdowns()
            )
            let unreadNotices = JxfwNoticesStore.shared.activeUnreadCount
            navRow(
                "教务通知",
                systemImage: "bell.badge",
                tint: academicTint,
                detail: unreadNotices > 0 ? "\(unreadNotices) 条未读" : nil,
                detailColor: unreadNotices > 0 ? theme.accent : nil,
                route: .jxfwNotices
            )
            navRow(
                "成绩与绩点",
                systemImage: "chart.bar.doc.horizontal",
                tint: academicTint,
                detail: cachedWeightedGpa.map { String(format: "均绩 %.2f", $0) },
                route: .grades
            )
            navRow(
                "体测成绩",
                systemImage: "figure.run",
                tint: academicTint,
                detail: cachedPhysicalScore.map { "\($0) 分" },
                route: .physicalTest
            )
            navRow(
                "第二课堂",
                systemImage: "star.circle",
                tint: academicTint,
                detail: cachedErkeHoursText,
                route: .erke
            )
            navRow(
                "选课",
                systemImage: "books.vertical",
                tint: academicTint,
                route: .courseSelection
            )
            navRow(
                "教评",
                systemImage: "pencil",
                tint: academicTint,
                route: .evaluation()
            )
        }
    }

    private var campusToolsSection: some View {
        let toolTint = GokeIconTint.campusTool.color(in: theme)
        return Section("校园工具") {
            navRow(
                "空教室",
                systemImage: "building.2",
                tint: toolTint,
                route: .classrooms
            )
            let hw = hotWaterStatusInfo
            navRow(
                "智慧热水",
                systemImage: "drop",
                tint: toolTint,
                detail: hw.text,
                detailColor: hw.tint,
                route: .hotWater()
            )
            navRow(
                "校园报修",
                systemImage: "wrench.and.screwdriver",
                tint: toolTint,
                detail: cachedRepairActiveCount > 0 ? "\(cachedRepairActiveCount) 单处理中" : nil,
                detailColor: cachedRepairActiveCount > 0 ? theme.accent : nil,
                route: .repair
            )
            navRow(
                "勤工俭学",
                systemImage: "briefcase",
                tint: toolTint,
                route: .workStudy
            )
            navRow(
                "演出短信识别",
                systemImage: "ticket",
                tint: toolTint,
                route: .showSms
            )
        }
    }

    private var timetableStyleDetailText: String {
        let style = settingsStore.settings.timetableCardStyle
        if style.hasWallpaper {
            return "自定义壁纸"
        }
        return style.isDefault ? "默认" : "已自定义"
    }

    private var settingsSection: some View {
        let neutralTint = GokeIconTint.neutral.color(in: theme)
        return Section("设置") {
            navRow(
                "课表样式",
                systemImage: "paintbrush",
                tint: neutralTint,
                detail: timetableStyleDetailText,
                route: .timetableStyle
            )
            navRow(
                "显示与交互",
                systemImage: "slider.horizontal.3",
                tint: neutralTint,
                detail: appearanceName,
                route: .preferences
            )
            navRow(
                "提醒与通知",
                systemImage: "bell",
                tint: neutralTint,
                detail: reminderStatusText,
                route: .reminders
            )
            navRow(
                "权限与可靠性",
                systemImage: "checkmark.shield",
                tint: neutralTint,
                route: .reliability
            )
        }
    }

    private var dataConnectSection: some View {
        let neutralTint = GokeIconTint.neutral.color(in: theme)
        return Section("数据与连接") {
            navRow(
                "同步与日历",
                systemImage: "arrow.triangle.2.circlepath",
                tint: neutralTint,
                detail: calendarSyncStatusText,
                route: .calendarSync
            )
            navRow(
                "数据与备份",
                systemImage: "arrow.up.arrow.down",
                tint: neutralTint,
                route: .dataManagement
            )
            navRow(
                "回收站",
                systemImage: "trash",
                tint: neutralTint,
                detail: trashCount > 0 ? "\(trashCount)" : nil,
                route: .trash
            )
            navRow(
                "操作历史",
                systemImage: "clock.arrow.circlepath",
                tint: neutralTint,
                route: .history
            )
        }
    }

    private var aboutSection: some View {
        Section("关于") {
            Button {
                if updateManager.availableUpdate != nil {
                    updateManager.presentUpdateSheet()
                } else {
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
                }
            } label: {
                LabeledContent {
                    if updateManager.isChecking {
                        ProgressView()
                            .controlSize(.small)
                    } else if let update = updateManager.availableUpdate {
                        Text("有新版本 v\(update.version)")
                            .monospacedDigit()
                            .foregroundStyle(Color.accentColor)
                            .lineLimit(1)
                    } else if updateManager.status == .upToDate {
                        Text("已是最新")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } label: {
                    Label {
                        Text("检查更新")
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    } icon: {
                        Image(systemName: "arrow.down.circle")
                            .foregroundStyle(updateManager.hasUnreadUpdate ? theme.accent : Color.secondary)
                    }
                }
                .font(GokeTypography.body)
            }
            .tint(.primary)
            .disabled(updateManager.isChecking)

            navRow(
                "关于",
                systemImage: "info.circle",
                tint: GokeIconTint.neutral.color(in: theme),
                detail: GokeAppVersion.shortLabel,
                route: .about
            )
        }
    }

    private func navRow(
        _ title: String,
        systemImage: String,
        tint: Color,
        detail: String? = nil,
        detailColor: Color? = nil,
        route: GokeRoute
    ) -> some View {
        NavigationLink(value: route) {
            LabeledContent {
                if let detail {
                    Text(detail)
                        .monospacedDigit()
                        .foregroundStyle(detailColor ?? Color.secondary)
                        .lineLimit(1)
                }
            } label: {
                Label {
                    Text(title)
                        .lineLimit(1)
                } icon: {
                    Image(systemName: systemImage)
                        .foregroundStyle(tint)
                }
            }
            .font(GokeTypography.body)
        }
    }

    // MARK: - Live Status Refresh

    private func refreshLiveStatuses() async {
        container.calendarSubscriptions.ensureLoaded()
        let defaults = container.appGroup.userDefaults
        let gradesData = defaults.data(forKey: Self.gradesCacheKey)
        let tzcsData = defaults.data(forKey: Self.tzcsCacheKey)
        let erkeData = defaults.data(forKey: ErkeStorageKeys.stateCache)
        let repairStateData = defaults.data(forKey: RepairStorageKeys.stateCache)
        let repairPrefsData = defaults.data(forKey: RepairStorageKeys.quickDraftPrefs)
        let savedIds = defaults.stringArray(forKey: Self.calendarSourceIdsKey) ?? []
        let calendarSyncFlag: Bool =
            if defaults.object(forKey: Self.calendarSyncEnabledKey) != nil {
                defaults.bool(forKey: Self.calendarSyncEnabledKey)
            } else {
                !savedIds.isEmpty
            }

        // 与成绩页同一口径：有培养方案时只汇总方案命中的课程，抓不到方案时保持全课程。
        let planCodes = container.jxfwClient.cachedStudyPlan()?.courseCodes ?? []
        let needsGradesDecode =
            !campusSummaryCache.hasDecodedGrades
            || campusSummaryCache.lastGradesData != gradesData
            || campusSummaryCache.lastPlanCodes != planCodes
        let needsTzcsDecode = !campusSummaryCache.hasDecodedTzcs || campusSummaryCache.lastTzcsData != tzcsData
        let needsErkeDecode = !campusSummaryCache.hasDecodedErke || campusSummaryCache.lastErkeData != erkeData
        let needsRepairDecode =
            !campusSummaryCache.hasDecodedRepair
            || campusSummaryCache.lastRepairStateData != repairStateData
            || campusSummaryCache.lastRepairPrefsData != repairPrefsData
        let existingGpa = campusSummaryCache.weightedGpa
        let existingPhysicalScore = campusSummaryCache.physicalScore
        let existingErkeHours = campusSummaryCache.erkeHoursText
        let existingRepairCount = campusSummaryCache.repairActiveCount

        let summaryTask: Task<(gpa: Double?, physicalScore: String?, erkeHours: String?, repairCount: Int), Never>? =
            (needsGradesDecode || needsTzcsDecode || needsErkeDecode || needsRepairDecode)
            ? Task.detached(priority: .utility) {
                var gpa: Double? = existingGpa
                if needsGradesDecode {
                    gpa = nil
                    if let data = gradesData,
                        let decoded = try? MintJSON.makeDecoder().decode([JxfwGrade].self, from: data),
                        !decoded.isEmpty
                    {
                        let counted: [JxfwGrade]
                        if planCodes.isEmpty {
                            counted = decoded
                        } else {
                            let keys = JxfwParse.countedGradeKeys(planCourseCodes: planCodes, grades: decoded)
                            counted = decoded.filter { keys.contains($0.filterKey) }
                        }
                        gpa = JxfwParse.summarizeGrades(counted).weightedGpa
                    }
                }

                let score: String? =
                    if needsTzcsDecode {
                        if let data = tzcsData,
                            let decoded = try? MintJSON.makeDecoder().decode([TzcsYearReport].self, from: data),
                            let latest = TzcsParse.summarizeReports(decoded).latestReport,
                            !latest.totalScore.isEmpty
                        {
                            latest.totalScore
                        } else {
                            nil
                        }
                    } else {
                        existingPhysicalScore
                    }

                var erkeHours: String? = existingErkeHours
                if needsErkeDecode {
                    erkeHours = nil
                    if let data = erkeData,
                        let decoded = try? MintJSON.makeDecoder().decode(ErkeState.self, from: data),
                        let overview = decoded.overview
                    {
                        erkeHours =
                            overview.totalPeriods.rounded() == overview.totalPeriods
                            ? String(format: "%.0f 学时", overview.totalPeriods)
                            : String(format: "%.1f 学时", overview.totalPeriods)
                    }
                }

                var repairCount: Int = existingRepairCount
                if needsRepairDecode {
                    repairCount = 0
                    if let stateData = repairStateData,
                        let decodedState = try? MintJSON.makeDecoder().decode(RepairState.self, from: stateData)
                    {
                        let localIds: Set<String> =
                            repairPrefsData
                            .flatMap { try? MintJSON.makeDecoder().decode(RepairQuickDraftPrefs.self, from: $0) }?
                            .locallyCompletedOrderIds ?? []
                        repairCount =
                            decodedState.orders.filter { $0.isEffectivelyActive(locallyCompletedIds: localIds) }.count
                    }
                }

                return (gpa, score, erkeHours, repairCount)
            }
            : nil

        let keychain = container.keychain
        let scheduler = container.reminderScheduler
        let ekBridge = container.eventKitBridge
        let hwClient = hotWaterClient ?? HotWaterClient.shared
        if hotWaterClient == nil {
            hotWaterClient = hwClient
        }
        JxfwNoticesStore.shared.hydrate()

        async let savedAccountTask: String? = (try? keychain.get(.jxfwAccount)) ?? nil
        async let hotWaterHydrate: Void = hwClient.ensureHydrated()
        async let reminderAuthTask = scheduler.authorizationStatus()
        async let calendarAuthTask = ekBridge.authorizationStatus()

        let savedAccount = await savedAccountTask
        let trimmedAccount = savedAccount?.trimmingCharacters(in: .whitespacesAndNewlines)
        jxfwStudentId = (trimmedAccount?.isEmpty == false) ? trimmedAccount : nil

        if let summaryTask {
            let summary = await summaryTask.value
            if needsGradesDecode {
                campusSummaryCache.hasDecodedGrades = true
                campusSummaryCache.lastGradesData = gradesData
                campusSummaryCache.lastPlanCodes = planCodes
                campusSummaryCache.weightedGpa = summary.gpa
            }
            if needsTzcsDecode {
                campusSummaryCache.hasDecodedTzcs = true
                campusSummaryCache.lastTzcsData = tzcsData
                campusSummaryCache.physicalScore = summary.physicalScore
            }
            if needsErkeDecode {
                campusSummaryCache.hasDecodedErke = true
                campusSummaryCache.lastErkeData = erkeData
                campusSummaryCache.erkeHoursText = summary.erkeHours
            }
            if needsRepairDecode {
                campusSummaryCache.hasDecodedRepair = true
                campusSummaryCache.lastRepairStateData = repairStateData
                campusSummaryCache.lastRepairPrefsData = repairPrefsData
                campusSummaryCache.repairActiveCount = summary.repairCount
            }
            cachedWeightedGpa = campusSummaryCache.weightedGpa
            cachedPhysicalScore = campusSummaryCache.physicalScore
            cachedErkeHoursText = campusSummaryCache.erkeHoursText
            cachedRepairActiveCount = campusSummaryCache.repairActiveCount
        } else {
            cachedWeightedGpa = existingGpa
            cachedPhysicalScore = existingPhysicalScore
            cachedErkeHoursText = existingErkeHours
            cachedRepairActiveCount = existingRepairCount
        }

        _ = await hotWaterHydrate
        reminderAuth = await reminderAuthTask
        calendarAuthState = await calendarAuthTask
        selectedCalendarCount = savedIds.count
        calendarSyncEnabled = calendarSyncFlag
    }
}

// MARK: - Settings Keyword Search Index (Parity with Android SettingsSearch.kt)

private struct MeSettingsSearchItem: Identifiable {
    let id: String
    let title: String
    let section: String
    let subtitle: String
    let keywords: [String]
    let systemImage: String
    let route: GokeRoute
    let isTopLevel: Bool
}

private enum MeSettingsSearchCatalog {
    static func search(query: String) -> [MeSettingsSearchItem] {
        let tokens =
            query
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return [] }

        let scored: [(item: MeSettingsSearchItem, score: Int)] = allItems.compactMap { item in
            let titleLower = item.title.lowercased()
            let sectionLower = item.section.lowercased()
            let subtitleLower = item.subtitle.lowercased()
            let kwJoined = item.keywords.joined(separator: " ").lowercased()

            var totalScore = 0
            for token in tokens {
                if titleLower == token {
                    totalScore += 120
                } else if titleLower.hasPrefix(token) {
                    totalScore += 90
                } else if titleLower.contains(token) {
                    totalScore += 65
                } else if kwJoined.contains(token) {
                    totalScore += 45
                } else if subtitleLower.contains(token) || sectionLower.contains(token) {
                    totalScore += 25
                } else {
                    return nil
                }
            }
            if item.isTopLevel {
                totalScore += 5
            }
            return (item, totalScore)
        }

        return
            scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.item.title < rhs.item.title
            }
            .map(\.item)
    }

    private static let allItems: [MeSettingsSearchItem] = [
        // Top-level destinations
        MeSettingsSearchItem(
            id: "jxfw",
            title: "教务系统",
            section: "学业",
            subtitle: "同步课表、考试与成绩",
            keywords: ["教务", "课表", "导入", "考试", "gdut", "jxfw", "学号", "统一身份认证"],
            systemImage: "graduationcap",
            route: .jxfw(),
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "courseSelection",
            title: "选课",
            section: "学业",
            subtitle: "选课清单与余量",
            keywords: ["选课", "教务选课", "抢课", "公选", "专业课", "xk"],
            systemImage: "books.vertical",
            route: .courseSelection,
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "evaluation",
            title: "教评",
            section: "学业",
            subtitle: "教师评价与一键提交",
            keywords: ["教评", "评教", "教学评价", "教师评价", "问卷", "eval"],
            systemImage: "pencil",
            route: .evaluation(),
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "jxfwNotices",
            title: "教务通知",
            section: "学业",
            subtitle: "教务处公告与站内消息",
            keywords: ["教务通知", "公告", "通知", "教务处", "站内消息", "jwc", "notice"],
            systemImage: "bell.badge",
            route: .jxfwNotices,
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "exams",
            title: "考试安排",
            section: "学业",
            subtitle: "考试倒计时、考场与座位号",
            keywords: ["考试", "考试安排", "倒计时", "考场", "座位号", "缓考", "期末", "期中", "exam"],
            systemImage: "calendar.badge.clock",
            route: .exams,
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "grades",
            title: "成绩与绩点",
            section: "学业",
            subtitle: "成绩单与均绩",
            keywords: ["成绩", "绩点", "均绩", "gpa", "学分", "挂科", "排名"],
            systemImage: "chart.bar.doc.horizontal",
            route: .grades,
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "transcript",
            title: "成绩单直查",
            section: "成绩与绩点",
            subtitle: "在成绩页发起，补齐未评教隐藏成绩",
            keywords: ["成绩单", "直查", "成绩单直查", "未评教", "transcript"],
            systemImage: "note.text",
            route: .grades,
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "physicalTest",
            title: "体测成绩",
            section: "学业",
            subtitle: "体测报告、毕业预估与成绩计算器",
            keywords: ["体测", "计算器", "毕业", "体育", "跑步", "肺活量", "bmi", "引体向上", "仰卧起坐", "跳远", "体前屈", "tzcs"],
            systemImage: "figure.run",
            route: .physicalTest,
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "erke",
            title: "第二课堂",
            section: "学业",
            subtitle: "学时进度、已报活动与活动广场",
            keywords: ["第二课堂", "二课", "学时", "活动", "劳动学时", "报名", "erke"],
            systemImage: "star.circle",
            route: .erke,
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "classrooms",
            title: "空教室",
            section: "校园工具",
            subtitle: "自习教室检索",
            keywords: ["空教室", "自习", "教学楼", "教室", "大学城", "东风路", "龙洞", "揭阳"],
            systemImage: "building.2",
            route: .classrooms,
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "hotWater",
            title: "智慧热水",
            section: "校园工具",
            subtitle: "控阀、余额与账单",
            keywords: ["热水", "智慧热水", "水表", "洗澡", "蓝牙", "余额", "欠费", "账单", "hotwater", "ble"],
            systemImage: "drop",
            route: .hotWater(),
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "repair",
            title: "校园报修",
            section: "校园工具",
            subtitle: "宿舍报修、工单进度与评价",
            keywords: ["报修", "校园报修", "宿舍维修", "后勤", "空调", "水电", "工单", "hqgl", "repair"],
            systemImage: "wrench.and.screwdriver",
            route: .repair,
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "workStudy",
            title: "勤工俭学",
            section: "校园工具",
            subtitle: "排班工时与月度报送",
            keywords: ["勤工俭学", "勤工助学", "工时", "排班", "薪酬", "xsgl", "workstudy"],
            systemImage: "briefcase",
            route: .workStudy,
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "showSms",
            title: "演出短信识别",
            section: "校园工具",
            subtitle: "识别开演提醒并建日程",
            keywords: ["演出", "短信", "秀动", "大麦", "猫眼", "票星球", "摩天轮", "纷玩岛", "演唱会", "音乐节", "livehouse", "show"],
            systemImage: "ticket",
            route: .showSms,
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "timetableStyle",
            title: "课表样式",
            section: "设置",
            subtitle: "壁纸、透明度、圆角与卡片样式",
            keywords: [
                "课表样式", "课表", "样式", "卡片", "壁纸", "背景", "背景图",
                "透明度", "半透明", "圆角", "边框", "字号", "行高", "网格线",
                "timetable", "style", "wallpaper", "opacity", "corner", "radius",
            ],
            systemImage: "paintbrush",
            route: .timetableStyle,
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "appearance",
            title: "外观",
            section: "显示与交互",
            subtitle: "跟随系统 / 浅色 / 深色",
            keywords: ["外观", "深色", "浅色", "暗黑", "夜间", "appearance", "dark", "light"],
            systemImage: "circle.lefthalf.filled",
            route: .preferences,
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "preferences",
            title: "显示与交互",
            section: "设置",
            subtitle: "外观、课表、手势与流畅度",
            keywords: [
                "显示与交互", "通用偏好", "偏好", "设置", "外观", "深色", "浅色", "暗黑", "教师", "周一", "时间块", "手势", "震动", "音效", "流畅", "省电",
                "preferences", "appearance",
            ],
            systemImage: "slider.horizontal.3",
            route: .preferences,
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "reminders",
            title: "提醒与通知",
            section: "设置",
            subtitle: "课前、考试、摘要与灵动岛",
            keywords: ["提醒", "通知", "铃声", "提示音", "延后", "snooze", "简报", "摘要", "chime", "notification", "灵动岛", "实时活动"],
            systemImage: "bell",
            route: .reminders,
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "reliability",
            title: "权限与可靠性",
            section: "设置",
            subtitle: "通知、日历与实时活动自检",
            keywords: ["权限", "可靠性", "自检", "保活", "通知权限", "reliability"],
            systemImage: "checkmark.shield",
            route: .reliability,
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "editTimetable",
            title: "课表与学期",
            section: "学业",
            subtitle: "切换学期与节次",
            keywords: ["学期", "开学日期", "周数", "课表管理", "复制学期"],
            systemImage: "tablecells",
            route: .editTimetable(),
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "countdowns",
            title: "倒数日",
            section: "学业",
            subtitle: "重要日程与考试倒计时",
            keywords: ["倒数日", "倒计时", "纪念日", "考研", "重要日期", "里程碑", "countdown", "milestone"],
            systemImage: "hourglass",
            route: .countdowns(),
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "calendarSync",
            title: "同步与日历",
            section: "数据与连接",
            subtitle: "WebDAV 同步、日历订阅与 Apple 日历",
            keywords: [
                "webdav", "同步", "云同步", "加密", "端到端", "坚果云", "nextcloud", "快照", "回滚",
                "日历", "apple", "eventkit", "系统日历", "写入日历",
                "订阅", "ics", "webcal", "url", "校历",
            ],
            systemImage: "arrow.triangle.2.circlepath",
            route: .calendarSync,
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "dataManagement",
            title: "数据与备份",
            section: "数据与连接",
            subtitle: "导入、导出与备份",
            keywords: ["备份", "恢复", "导出", "导入", "json", "ics", "xlsx", "excel", "数据"],
            systemImage: "arrow.up.arrow.down",
            route: .dataManagement,
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "trash",
            title: "回收站",
            section: "数据与连接",
            subtitle: "恢复已删除项目",
            keywords: ["回收站", "恢复", "误删", "清空", "trash"],
            systemImage: "trash",
            route: .trash,
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "history",
            title: "操作历史",
            section: "数据与连接",
            subtitle: "查看与撤销变更",
            keywords: ["历史", "撤销", "重做", "undo", "redo", "changelog"],
            systemImage: "clock.arrow.circlepath",
            route: .history,
            isTopLevel: true
        ),
        MeSettingsSearchItem(
            id: "about",
            title: "关于",
            section: "关于",
            subtitle: "版本与日志",
            keywords: ["关于", "关于工课", "版本", "内测", "更新", "github", "about"],
            systemImage: "info.circle",
            route: .about,
            isTopLevel: true
        ),

        // Granular sub-setting items
        MeSettingsSearchItem(
            id: "sub.showTeacher",
            title: "课表显示教师",
            section: "显示与交互",
            subtitle: "",
            keywords: ["教师", "老师", "教师姓名", "showteacher"],
            systemImage: "person.text.rectangle",
            route: .preferences,
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "sub.weekStart",
            title: "周一作为一周开始",
            section: "显示与交互",
            subtitle: "",
            keywords: ["周一", "周日", "起始日", "每周开始", "weekstart"],
            systemImage: "calendar",
            route: .preferences,
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "sub.defaultBlockMinutes",
            title: "默认时间块时长",
            section: "显示与交互",
            subtitle: "",
            keywords: ["时间块", "默认时长", "分钟", "duration"],
            systemImage: "clock",
            route: .preferences,
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "sub.swapSwipe",
            title: "交换滑动方向",
            section: "显示与交互",
            subtitle: "左滑完成，右滑改期",
            keywords: ["滑动", "反转", "左滑", "右滑", "手势", "swipe"],
            systemImage: "hand.draw",
            route: .preferences,
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "sub.hapticFeedback",
            title: "震动反馈",
            section: "显示与交互",
            subtitle: "长按与滑动轻震",
            keywords: ["震动", "触觉", "振动", "haptic", "vibrate"],
            systemImage: "iphone.radiowaves.left.and.right",
            route: .preferences,
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "sub.soundFeedback",
            title: "音效反馈",
            section: "显示与交互",
            subtitle: "完成待办提示音",
            keywords: ["音效", "声音", "提示音", "sound"],
            systemImage: "speaker.wave.2",
            route: .preferences,
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "sub.performanceMode",
            title: "显示与流畅度",
            section: "显示与交互",
            subtitle: "自动 / 标准 / 省电",
            keywords: ["性能", "省电", "流畅", "模糊", "动效", "卡顿"],
            systemImage: "gauge.with.dots.needle.33percent",
            route: .preferences,
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "sub.periods",
            title: "节次时间",
            section: "课表与学期",
            subtitle: "上下课时间",
            keywords: ["节次", "作息时间", "上课时间", "下课时间", "periods"],
            systemImage: "clock.badge.checkmark",
            route: .periods(),
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "sub.remindCourse",
            title: "上课提醒",
            section: "提醒与通知",
            subtitle: "课前提前时间",
            keywords: ["课前", "上课提醒", "提前提醒", "多档提醒"],
            systemImage: "bell",
            route: .reminders,
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "sub.remindExam",
            title: "考试提醒",
            section: "提醒与通知",
            subtitle: "考前与强提醒",
            keywords: ["考试", "考试提醒", "强提醒", "临考"],
            systemImage: "exclamationmark.bubble",
            route: .reminders,
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "sub.dailyDigest",
            title: "每日摘要",
            section: "提醒与通知",
            subtitle: "晨间摘要与晚间明日预告",
            keywords: ["每日摘要", "晨间今日摘要", "晚间明日预告", "明日预告", "早间简报", "每日简报", "digest", "evening"],
            systemImage: "sun.horizon",
            route: .reminders,
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "sub.quickRemind",
            title: "提醒简写",
            section: "提醒与通知",
            subtitle: "快速添加关键词",
            keywords: ["快捷提醒", "关键词", "快速输入", "quickadd"],
            systemImage: "bolt.badge.clock",
            route: .reminders,
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "sub.reliability",
            title: "权限与自检",
            section: "提醒与通知",
            subtitle: "通知与系统检查",
            keywords: ["权限", "自检", "诊断", "后台", "可靠性"],
            systemImage: "checkmark.shield",
            route: .reliability,
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "sub.autoBackup",
            title: "自动备份",
            section: "数据与备份",
            subtitle: "每日备份与保留份数",
            keywords: ["自动备份", "保留份数", "backup"],
            systemImage: "clock.arrow.2.circlepath",
            route: .dataManagement,
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "sub.exportXlsx",
            title: "导出与课表快传",
            section: "数据与备份",
            subtitle: "Excel 与快传链接",
            keywords: ["excel", "xlsx", "课表快传", "快传", "分享课表", "表格"],
            systemImage: "tablecells.badge.ellipsis",
            route: .dataManagement,
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "sub.errorLogs",
            title: "异常日志",
            section: "关于",
            subtitle: "诊断与异常记录",
            keywords: ["异常", "日志", "错误日志", "报错", "崩溃", "log"],
            systemImage: "doc.text.magnifyingglass",
            route: .about,
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "sub.license",
            title: "许可协议",
            section: "关于",
            subtitle: "协议与开源致谢",
            // swiftlint:disable:next no_internal_adapter_jargon
            keywords: ["开源", "半开源", "协议", "许可证", "致谢", "license", "goke-nc-sa"],
            systemImage: "doc.text",
            route: .about,
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "sub.faq",
            title: "帮助与常见问题",
            section: "关于",
            subtitle: "校园网、导入、小组件与提醒排查",
            keywords: ["帮助", "常见问题", "faq", "vpn", "校园网", "教务", "小组件", "sidestore", "提醒", "备份", "排查"],
            systemImage: "questionmark.circle",
            route: .faq(),
            isTopLevel: false
        ),
        MeSettingsSearchItem(
            id: "sub.qqGroup",
            title: "QQ 交流群",
            section: "关于",
            subtitle: "反馈与交流",
            keywords: ["qq", "qq群", "交流群", "反馈", "社区"],
            systemImage: "person.2",
            route: .about,
            isTopLevel: false
        ),
    ]
}

// MARK: - Native Row Components

/// Apple-ID-style profile row for the campus hub.
private struct MeProfileRow: View {
    let title: String
    let subtitle: String?

    @Environment(\.gokeTheme) private var theme
    @ScaledMetric(relativeTo: .title) private var avatar: CGFloat = 48

    var body: some View {
        HStack(spacing: GokeSpacing.md) {
            Image(systemName: "graduationcap.circle.fill")
                .font(.system(size: avatar))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(GokeTypography.headline)
                    .monospacedDigit()
                    .lineLimit(1)

                if let subtitle {
                    Text(subtitle)
                        .font(GokeTypography.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, GokeSpacing.xs)
    }
}
