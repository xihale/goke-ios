import Combine
import Foundation
import GokeCore
import SwiftUI
import GokeShared
#if canImport(Charts)
    import Charts
#endif
#if canImport(UIKit)
    import UIKit
#endif

// MARK: - Shared Campus Cache Keys & Helpers

/// 校园缓存键；`MeView` 的「成绩单直查」等入口复用同一份，避免出现两套不一致的 key。
enum CampusStorageKeys {
    static let gradesCache = "app.goke.ios.campus.gradesCache.v1"
    static let gradesUpdatedAt = "app.goke.ios.campus.gradesUpdatedAt.v1"
    static let tzcsCache = "app.goke.ios.campus.tzcsCache.v1"
    static let tzcsUpdatedAt = "app.goke.ios.campus.tzcsUpdatedAt.v1"
    static let lastJxfwTerm = "app.goke.ios.campus.lastJxfwTerm.v1"
    static let tzcsCookiesKey: KeychainKey = .custom("campus.tzcs.cookies")
}

extension Notification.Name {
    /// 「成绩单直查」等外部入口改写成绩缓存后广播，成绩页据此重新读取缓存。
    static let gokeCampusGradesCacheDidChange = Notification.Name("app.goke.ios.campus.gradesCacheDidChange")
}

@MainActor
enum CampusHelpers {
    static func suggestedTerms(reference: LocalDate = .today()) -> [String] {
        let current = JxfwParse.currentTerm(today: reference)
        guard current.count == 6, let year = Int(current.prefix(4)) else {
            return [current]
        }
        let suffix = String(current.suffix(2))
        if suffix == "01" {
            return ["\(year)01", "\(year - 1)02", "\(year - 1)01", "\(year)02"]
        } else {
            return ["\(year)02", "\(year)01", "\(year - 1)02", "\(year + 1)01"]
        }
    }

    private static let timestampFormat = Date.VerbatimFormatStyle(
        format: """
            \(month: .twoDigits)-\(day: .twoDigits) \
            \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)
            """,
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .autoupdatingCurrent,
        calendar: Calendar(identifier: .gregorian)
    )

    static func formatTimestamp(_ millis: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(millis) / 1000.0)
        return timestampFormat.format(date)
    }

    static func compactTermLabel(_ termCode: String) -> String {
        let trimmed = termCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 6, let year = Int(trimmed.prefix(4)) else {
            return trimmed
        }
        let y1 = year % 100
        let y2 = (year + 1) % 100
        switch trimmed.suffix(2) {
        case "01": return String(format: "%02d-%02d 秋", y1, y2)
        case "02": return String(format: "%02d-%02d 春", y1, y2)
        default: return trimmed
        }
    }

    static func isValidTermCode(_ termCode: String) -> Bool {
        let trimmed = termCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 6, Int(trimmed.prefix(4)) != nil else { return false }
        let suffix = trimmed.suffix(2)
        return suffix == "01" || suffix == "02"
    }

    static func jxfwErrorMessage(_ error: Error) -> String {
        CampusErrorPresentation.jxfwErrorMessage(error)
    }

    static func isUnexpectedJxfwError(_ error: Error) -> Bool {
        CampusErrorPresentation.isUnexpectedJxfwError(error)
    }

    static func isUnexpectedBannerMessage(_ message: String) -> Bool {
        CampusErrorPresentation.isUnexpectedBannerMessage(message)
    }

    static func campusErrorMessage(_ error: Error) -> String {
        CampusErrorPresentation.campusErrorMessage(error)
    }
}

// MARK: - 1. JxfwImportView (GDUT Academic Portal Timetable & Exams Sync)

public struct JxfwImportView: View {
    private enum SyncMode: String, CaseIterable, Identifiable, Sendable {
        case full
        case weekly

        var id: String { rawValue }
        var title: String {
            switch self {
            case .full: "全量同步"
            case .weekly: "单周校准"
            }
        }
    }

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var username: String = ""
    @State private var password: String = ""
    @State private var savedPassword: String = ""
    @State private var rememberCredentials: Bool = true
    @State private var hasSavedCredentials: Bool = false
    @State private var isAdvancedSyncExpanded: Bool = false

    @State private var termCode: String = JxfwParse.currentTerm(today: .today())
    @State private var showCustomTermAlert: Bool = false
    @State private var customTermInput: String = ""
    @State private var syncMode: SyncMode = .full
    @State private var selectedWeek: Int = 1
    @State private var includeExams: Bool = true

    @State private var isBusy: Bool = false
    @State private var progressMessage: String?
    @State private var bannerError: MappedGokeError?
    @State private var pendingPlan: JxfwPlan?
    @State private var pendingDiffBefore: AppSnapshot?
    @State private var showDiffSheet: Bool = false
    @State private var fetchedWeek1Monday: LocalDate?

    /// 统一认证滑块验证码挑战；登录前呈现，校验通过后才真正 login。
    @State private var captchaChallenge: JxfwSliderChallenge?
    @State private var showCaptchaSheet: Bool = false
    @State private var isPreparingCaptcha: Bool = false
    @State private var syncTask: Task<Void, Never>?

    public let returnToCaller: Bool

    public init(returnToCaller: Bool = false) {
        self.returnToCaller = returnToCaller
    }

    private var currentSemester: Semester? { container.liveSnapshot.currentSemester }
    private var isFirstRun: Bool {
        JxfwSyncMapper.isFirstRun(currentSemester: currentSemester, hasSavedCredentials: hasSavedCredentials)
    }
    private var effectivePassword: String {
        if !password.isEmpty { return password }
        return hasSavedCredentials ? savedPassword : ""
    }
    private var maxWeeks: Int { max(1, currentSemester?.totalWeeks ?? 20) }
    private var termOptions: [String] {
        let suggested = CampusHelpers.suggestedTerms()
        let trimmed = termCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && !suggested.contains(trimmed) {
            return [trimmed] + suggested
        }
        return suggested
    }

    public var body: some View {
        Form {
            if !container.jxfwClient.isSupported {
                Section {
                    Label {
                        Text("当前版本暂不支持教务在线同步，仅支持界面预览；请使用官方安装包")
                            .font(.subheadline)
                            .foregroundStyle(theme.ink)
                    } icon: {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(theme.accent)
                    }
                }
                .listRowBackground(theme.surface)
            }
            credentialsSection

            if !returnToCaller && !isFirstRun {
                syncConfigSection
            }

            if let progressMessage {
                Section {
                    HStack(spacing: GokeSpacing.md) {
                        ProgressView()
                            .controlSize(.small)
                        Text(progressMessage)
                            .font(.subheadline)
                            .foregroundStyle(theme.muted)
                    }
                }
                .listRowBackground(theme.surface)
            }

            if let bannerError {
                GokeErrorBannerSection(
                    message: bannerError.message,
                    retryTitle: "重试",
                    onRetry: {
                        startFetchAndPreview()
                    },
                    retryDisabled: isBusy || isPreparingCaptcha,
                    secondaryTitle: !returnToCaller ? "离线导入 HTML / CSV" : nil,
                    onSecondaryAction: !returnToCaller ? { router.push(.importFile()) } : nil,
                    suggestsPortalSelfCheck: bannerError.suggestsPortalSelfCheck,
                    diagnosticSource: "Jxfw.import",
                    diagnosticDetail: bannerError.diagnosticDetail
                )
            }

            if returnToCaller {
                fetchActionSection
            } else if isFirstRun {
                fetchActionSection
                if let plan = pendingPlan {
                    planPreviewSection(plan)
                }
                advancedSyncDisclosureSection
            } else {
                if let plan = pendingPlan {
                    planPreviewSection(plan)
                }
                fetchActionSection
            }

            if !returnToCaller {
                Section("更多") {
                    NavigationLink(value: GokeRoute.courseSelection) {
                        Label("选课", systemImage: "books.vertical")
                    }
                    NavigationLink(value: GokeRoute.jxfwNotices) {
                        Label("教务通知", systemImage: "bell.badge")
                    }
                }
                .listRowBackground(theme.surface)
            }

            if hasSavedCredentials {
                Section {
                    Button("清除已保存密码", role: .destructive) {
                        Task { await clearSavedCredentials() }
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .listRowBackground(theme.surface)
            }
        }
        .scrollContentBackground(.hidden)
        .gokeRootScreen(background: .grouped)
        .scrollDismissesKeyboard(.interactively)
        .gokeKeyboardDoneToolbar()
        .gokeDetailScreen(title: returnToCaller ? "登录教务" : "教务系统")
        .alert("自定义学期代码", isPresented: $showCustomTermAlert) {
            TextField("如 202601", text: $customTermInput)
                .keyboardType(.numberPad)
            Button("取消", role: .cancel) {}
            Button("确定") {
                let trimmed = customTermInput.trimmingCharacters(in: .whitespacesAndNewlines)
                if CampusHelpers.isValidTermCode(trimmed) {
                    termCode = trimmed
                } else {
                    actions.showToast(message: "请输入 6 位学期代码（如 202601 或 202602）")
                }
            }
        } message: {
            Text("输入 6 位学期代码（如 202601 表示 2026-2027 第一学期，02 表示第二学期）。")
        }
        .sheet(isPresented: $showCaptchaSheet) {
            if let challenge = captchaChallenge {
                sliderCaptchaSheet(challenge: challenge)
                    .gokeSheet(detents: [.medium, .large])
            }
        }
        .sheet(isPresented: $showDiffSheet) {
            if let plan = pendingPlan, let beforeSnap = pendingDiffBefore {
                let afterSnap = beforeSnap.applying(plan.changeSet, at: plan.changeSet.createdAt)
                let report = TimetableDiff.fromChangeSet(before: beforeSnap, changeSet: plan.changeSet)
                TimetableDiffView(
                    before: beforeSnap,
                    after: afterSnap,
                    report: report,
                    onConfirm: {
                        Task { await commitPendingPlan(plan) }
                    }
                )
                .gokeSheet(detents: [.large])
            }
        }
        .task {
            await loadInitialState()
        }
        .onDisappear {
            syncTask?.cancel()
            syncTask = nil
        }
    }

    private var credentialsSection: some View {
        Section {
            LabeledContent("学号") {
                TextField("请输入学号", text: $username)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .textContentType(.username)
                    .foregroundStyle(theme.ink)
            }

            LabeledContent("密码") {
                SecureField(hasSavedCredentials ? "已保存，留空则沿用" : "请输入密码", text: $password)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.password)
                    .foregroundStyle(theme.ink)
            }

            Toggle("保存密码", isOn: $rememberCredentials)
        } header: {
            Text("教务账号")
        } footer: {
            Text("密码仅加密保存在本机，直连学校教务。")
        }
        .listRowBackground(theme.surface)
    }

    @ViewBuilder
    private var syncConfigControls: some View {
        Picker("同步模式", selection: $syncMode) {
            ForEach(SyncMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }

        Picker("学期", selection: $termCode) {
            ForEach(termOptions, id: \.self) { code in
                Text(JxfwParse.termLabel(code)).tag(code)
            }
        }

        LabeledContent("学期代码") {
            Button("自定义（\(termCode)）") {
                customTermInput = termCode
                showCustomTermAlert = true
            }
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(theme.accent)
        }

        if syncMode == .weekly {
            Stepper(value: $selectedWeek, in: 1...maxWeeks) {
                LabeledContent("目标周次") {
                    Text("第 \(selectedWeek) 周")
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
            }
        }

        Toggle("同时同步考试", isOn: $includeExams)

        Toggle(
            isOn: Binding(
                get: { container.settingsStore.settings.autoGradeCheckEnabled },
                set: { enabled in
                    container.settingsStore.update { $0.autoGradeCheckEnabled = enabled }
                }
            )
        ) {
            VStack(alignment: .leading, spacing: 2) {
                Text("考后自动查成绩")
                    .font(.body)
                    .foregroundStyle(theme.ink)
                Text("考试结束 7 天后每日检测未出分科目并提醒")
                    .font(.caption)
                    .foregroundStyle(theme.muted)
            }
        }
    }

    private var syncConfigFooterText: String {
        if let sem = currentSemester {
            return "写入「\(sem.name)」，保留手动课程"
        }
        return "将自动创建「\(JxfwParse.termLabel(termCode))」学期并导入课表"
    }

    private var syncConfigSection: some View {
        Section {
            syncConfigControls
        } header: {
            Text("同步配置")
        } footer: {
            Text(syncConfigFooterText)
        }
        .listRowBackground(theme.surface)
    }

    private var advancedSyncDisclosureSection: some View {
        Section {
            DisclosureGroup("高级同步选项", isExpanded: $isAdvancedSyncExpanded) {
                syncConfigControls
            }
        } footer: {
            Text(syncConfigFooterText)
        }
        .listRowBackground(theme.surface)
    }

    private func planPreviewSection(_ plan: JxfwPlan) -> some View {
        Section("变更预览") {
            LabeledContent("同步状态") {
                if plan.isNoop {
                    Text("已是最新")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.success)
                } else {
                    Text("\(plan.changeSet.changes.count) 项变更")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(theme.accent)
                }
            }

            if let skipped = plan.skippedReason {
                Text(skipped)
                    .font(.subheadline)
                    .foregroundStyle(theme.muted)
            } else {
                LabeledContent("解析课程") {
                    Text("\(plan.courseCount) 门")
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
                if includeExams {
                    LabeledContent("解析考试") {
                        Text("\(plan.examCount) 场")
                            .monospacedDigit()
                            .contentTransition(.numericText())
                    }
                }
                if plan.exceptionCount > 0 {
                    LabeledContent("调停课记录") {
                        Text("\(plan.exceptionCount) 条")
                            .monospacedDigit()
                            .contentTransition(.numericText())
                    }
                }

                if !plan.isNoop {
                    LabeledContent("新增") {
                        Text("\(plan.changeSet.addCount)")
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .foregroundStyle(theme.added)
                    }
                    LabeledContent("更新") {
                        Text("\(plan.changeSet.modifyCount)")
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .foregroundStyle(CourseColorPair.botanical[0].barColor)
                    }
                    LabeledContent("移除") {
                        Text("\(plan.changeSet.removeCount)")
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .foregroundStyle(theme.removed)
                    }
                }

                if let monday = fetchedWeek1Monday {
                    LabeledContent("第 1 周周一") {
                        Text(monday.description)
                            .monospacedDigit()
                    }
                }
            }

            if !plan.isNoop {
                Button {
                    showDiffSheet = true
                } label: {
                    Label("查看课表变更预览", systemImage: "rectangle.stack.badge.play")
                        .font(.body.weight(.medium))
                }
                .disabled(isBusy)

                Button {
                    Task { await commitPendingPlan(plan) }
                } label: {
                    Label("确认导入", systemImage: "checkmark.circle.fill")
                        .font(.body.weight(.semibold))
                }
                .disabled(isBusy)
            }
        }
        .listRowBackground(theme.surface)
    }

    private var fetchButtonTitle: String {
        if returnToCaller {
            return isBusy ? "登录中…" : "登录教务"
        }
        if isBusy { return "获取中…" }
        if syncMode == .weekly { return "校准第 \(selectedWeek) 周" }
        return isFirstRun ? "登录并导入课表" : "获取课表"
    }

    private var fetchActionSection: some View {
        Section {
            Button {
                startFetchAndPreview()
            } label: {
                HStack(spacing: 8) {
                    if isBusy {
                        ProgressView().controlSize(.small)
                    }
                    Text(fetchButtonTitle)
                        .font(.body.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .disabled(
                isBusy
                    || isPreparingCaptcha
                    || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || effectivePassword.isEmpty
            )
        }
        .listRowBackground(theme.surface)
    }

    // MARK: - Actions

    private func loadInitialState() async {
        let savedAccount = (try? await container.keychain.get(.jxfwAccount)) ?? nil
        let storedPassword = (try? await container.keychain.get(.jxfwPassword)) ?? nil
        if let savedAccount, !savedAccount.isEmpty {
            username = savedAccount
        }
        if let storedPassword, !storedPassword.isEmpty {
            savedPassword = storedPassword
            password = ""
            hasSavedCredentials = true
        } else {
            savedPassword = ""
            hasSavedCredentials = false
        }
        if let savedTerm = container.appGroup.userDefaults.string(forKey: CampusStorageKeys.lastJxfwTerm),
            !savedTerm.isEmpty
        {
            termCode = savedTerm
        }
        if let sem = currentSemester {
            selectedWeek = SemesterCalendar(semester: sem).currentWeek(today: .today())
        }
    }

    private func clearSavedCredentials() async {
        try? await container.keychain.delete(.jxfwAccount)
        try? await container.keychain.delete(.jxfwPassword)
        await container.jxfwClient.resetSession()
        AppSettingsStore.clearGradeCheckState(in: container.appGroup.userDefaults)
        hasSavedCredentials = false
        savedPassword = ""
        password = ""
        actions.showToast(message: "已清除本地保存的教务凭据")
    }

    private func startFetchAndPreview() {
        syncTask?.cancel()
        syncTask = Task {
            await runFetchAndPreview()
        }
    }

    private func startPerformFetchAndPreview(retryLeft: Int) {
        syncTask?.cancel()
        syncTask = Task {
            await performFetchAndPreview(retryLeft: retryLeft)
        }
    }

    private static func progressText(for progress: JxfwSyncProgress) -> String {
        switch progress {
        case .fetchingFullTimetable(let includeExams):
            includeExams ? "正在并行拉取全学期课表与考试安排..." : "正在拉取全学期课表与开学日期..."
        case .calibratingAmbiguousWeeks(let completed, let total, _):
            "正在校准多教室/多教师周次（\(completed)/\(total)）..."
        case .fetchingWeekTimetable(let week, let includeExams):
            includeExams ? "正在并行拉取第 \(week) 周课表与考试安排..." : "正在拉取第 \(week) 周课表..."
        }
    }

    /// 拉取入口：先向教务准备滑块验证码挑战；无需验证码（或准备失败）时沿用原有直接登录。
    private func runFetchAndPreview() async {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let pwd = effectivePassword
        guard !user.isEmpty, !pwd.isEmpty else { return }

        isPreparingCaptcha = true
        defer { isPreparingCaptcha = false }
        let challenge = try? await container.jxfwClient.prepareLoginCaptcha(username: user)
        guard let challenge else {
            await performFetchAndPreview(retryLeft: 1)
            return
        }
        captchaChallenge = challenge
        showCaptchaSheet = true
    }

    /// 验证码通过或无需验证码后的登录 + 拉取；`retryLeft` 归零后不再重新准备挑战，避免死循环。
    private func performFetchAndPreview(retryLeft: Int) async {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let pwd = effectivePassword
        let term = termCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, !pwd.isEmpty else { return }

        isBusy = true
        bannerError = nil
        pendingPlan = nil
        pendingDiffBefore = nil
        fetchedWeek1Monday = nil
        var didSaveCredentials = false
        defer {
            isBusy = false
            progressMessage = nil
            if didSaveCredentials {
                savedPassword = pwd
                password = ""
                hasSavedCredentials = true
            }
        }

        do {
            if !returnToCaller {
                container.appGroup.userDefaults.set(term, forKey: CampusStorageKeys.lastJxfwTerm)
            }

            progressMessage = "正在登录广工统一身份认证..."
            try await container.jxfwClient.login(username: user, password: pwd)

            // Only persist or clear Keychain credentials AFTER authentication succeeds.
            if rememberCredentials {
                try? await container.keychain.set(user, for: .jxfwAccount)
                try? await container.keychain.set(pwd, for: .jxfwPassword)
                didSaveCredentials = true
            } else if hasSavedCredentials {
                try? await container.keychain.delete(.jxfwPassword)
                savedPassword = ""
                hasSavedCredentials = false
            }

            if returnToCaller {
                GokeFeedback.play(.success)
                actions.showToast(message: "教务登录成功")
                router.jxfwAuthTick += 1
                router.pop()
                return
            }

            let coordinator = JxfwTimetableSyncCoordinator(client: container.jxfwClient)
            let onProgress: @Sendable (JxfwSyncProgress) -> Void = { progress in
                Task { @MainActor in
                    guard isBusy else { return }
                    progressMessage = Self.progressText(for: progress)
                }
            }

            switch syncMode {
            case .full:
                let syncData = try await coordinator.fetchFullSync(
                    term: term,
                    includeExams: includeExams,
                    onProgress: onProgress
                )
                fetchedWeek1Monday = syncData.week1Monday

                let beforeSnap = container.snapshot
                let isFirstEverImport = beforeSnap.live().courses.isEmpty
                let plan = JxfwSyncMapper.fullImport(
                    snapshot: beforeSnap,
                    semester: currentSemester,
                    term: term,
                    lessons: syncData.lessons,
                    exams: syncData.exams,
                    week1Monday: syncData.week1Monday,
                    weekInstances: syncData.weekInstances
                )
                if !plan.isNoop && isFirstEverImport {
                    let ok = await actions.commit(plan.changeSet, label: plan.changeSet.description)
                    if ok {
                        GokeFeedback.play(.success)
                        router.selectTab(.timetable, popToRoot: true)
                        return
                    }
                }
                pendingDiffBefore = beforeSnap
                pendingPlan = plan
                GokeFeedback.play(.success)

            case .weekly:
                guard let semester = currentSemester else {
                    bannerError = GokeErrorMapper.mapMessage(
                        "单周校准需要先有学期，请改用「全量同步」自动创建学期并导入课表。"
                    )
                    return
                }
                let syncData = try await coordinator.fetchWeeklySync(
                    term: term,
                    week: selectedWeek,
                    includeExams: includeExams,
                    onProgress: onProgress
                )
                let beforeSnap = container.snapshot
                let plan = JxfwSyncMapper.weeklyUpdate(
                    snapshot: beforeSnap,
                    semester: semester,
                    term: term,
                    week: selectedWeek,
                    instances: syncData.instances,
                    exams: syncData.exams
                )
                pendingDiffBefore = beforeSnap
                pendingPlan = plan
                GokeFeedback.play(.success)
            }
        } catch is CancellationError {
            return
        } catch let err as JxfwError where err.kind == .captcha && retryLeft > 0 {
            // 登录被滑块验证码拦截：重新准备一次挑战（有界重试）。
            await presentCaptchaForRetry(retryLeft: retryLeft - 1)
        } catch {
            let fallback =
                returnToCaller ? "登录教务失败，请稍后重试" : "同步教务课表失败，请稍后重试"
            bannerError = GokeErrorMapper.map(error, fallback: fallback)
            if CampusHelpers.isUnexpectedJxfwError(error) {
                container.recordError(source: "Jxfw.import", error: error)
            }
        }
    }

    /// 重新准备挑战并呈现；服务端判定无需验证码时直接再试一次（重试次数已收敛）。
    private func presentCaptchaForRetry(retryLeft: Int) async {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty else { return }
        do {
            if let challenge = try await container.jxfwClient.prepareLoginCaptcha(username: user) {
                captchaChallenge = challenge
                showCaptchaSheet = true
                return
            }
            await performFetchAndPreview(retryLeft: retryLeft)
        } catch {
            bannerError = GokeErrorMapper.map(error, fallback: "准备登录验证失败，请稍后重试")
            if CampusHelpers.isUnexpectedJxfwError(error) {
                container.recordError(source: "Jxfw.import", error: error)
            }
        }
    }

    @ViewBuilder
    private func sliderCaptchaSheet(challenge: JxfwSliderChallenge) -> some View {
        let client = container.jxfwClient
        let loginUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        SliderCaptchaSheet(
            challenge: challenge,
            onVerify: { canvasLength, moveLength, tracks in
                try await client.verifyLoginCaptcha(
                    canvasLength: canvasLength,
                    moveLength: moveLength,
                    tracks: tracks
                )
            },
            onReload: { try await client.prepareLoginCaptcha(username: loginUser) },
            onSolved: {
                showCaptchaSheet = false
                captchaChallenge = nil
                // 复用 prepareLoginCaptcha 准备好的会话，故不再 resetSession。
                startPerformFetchAndPreview(retryLeft: 1)
            },
            onCancel: {
                showCaptchaSheet = false
                captchaChallenge = nil
            }
        )
    }

    private func commitPendingPlan(_ plan: JxfwPlan) async {
        isBusy = true
        defer { isBusy = false }
        let ok = await actions.commit(plan.changeSet, label: plan.changeSet.description)
        if ok {
            pendingPlan = nil
            pendingDiffBefore = nil
            showDiffSheet = false
            router.selectTab(.timetable, popToRoot: true)
        }
    }
}

// MARK: - 2. GradesView (Grades & Weighted GPA Simulator)

public struct GradesView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    @State private var grades: [JxfwGrade] = []
    @State private var lastUpdatedMillis: Int64?
    @State private var selectedTerm: String?
    @State private var selectedScale: GpaScale = .gdut5
    @State private var isTrendExpanded: Bool = true
    @State private var isSimulatorMode: Bool = false
    @State private var excludedCategories: Set<String> = []
    @State private var excludedKeys: Set<String> = []
    @State private var scoreOverrides: [String: String] = [:]
    @State private var hypotheticals: [JxfwHypotheticalGrade] = []
    @State private var targetGpaText: String = ""
    @State private var plannedCreditsText: String = "12"
    @State private var showAddHypotheticalSheet: Bool = false
    @State private var editingHypothetical: JxfwHypotheticalGrade?
    @State private var hypName: String = ""
    @State private var hypCredit: String = "3"
    @State private var hypScore: String = "90"
    @State private var detailOverrideScoreText: String = ""
    @State private var detailOverrideInvalid: Bool = false
    @State private var searchText: String = ""
    /// 当前专业培养方案内的课程编号（kcbh）；抓不到方案时为空，页面保持全课程口径、不分组。
    @State private var planCodes: [String] = []

    private var hasSimulationEdits: Bool {
        !excludedKeys.isEmpty
            || !excludedCategories.isEmpty
            || !scoreOverrides.isEmpty
            || !hypotheticals.isEmpty
    }

    @State private var username: String = ""
    @State private var password: String = ""
    @State private var hasSavedCredentials: Bool = false
    @State private var showLoginSheet: Bool = false
    @State private var inspectedGrade: GradesDerivedRow?
    @State private var derivedCache = GradesDerivedCacheBox()
    private enum GradesLoadAction {
        case refresh
        case transcript
    }

    @State private var isLoading: Bool = false
    @State private var isTranscriptLoading: Bool = false
    @State private var showTranscriptConfirmSheet: Bool = false
    @State private var lastFailedAction: GradesLoadAction = .refresh
    @State private var bannerError: MappedGokeError?
    @State private var finishedExamsExpanded: Bool = false

    private var isBusy: Bool { isLoading || isTranscriptLoading }

    /// 统一认证滑块验证码挑战；`showCaptchaSheet` 挂在登录面板上，`showRootCaptchaSheet` 挂在成绩页根上。
    @State private var captchaChallenge: JxfwSliderChallenge?
    @State private var showCaptchaSheet: Bool = false
    @State private var showRootCaptchaSheet: Bool = false
    @State private var isPreparingCaptcha: Bool = false

    public init() {}

    private func resolveDerived() -> GradesDerivedSnapshot {
        let settings = container.settingsStore.settings
        return derivedCache.resolve(
            grades: grades,
            planCodes: planCodes,
            selectedTerm: selectedTerm,
            searchText: searchText,
            excludedKeys: excludedKeys,
            excludedCategories: excludedCategories,
            snapshotRevision: container.snapshotRevision,
            snapshot: container.liveSnapshot,
            deferredExamKeys: settings.deferredExamKeys,
            dismissedAutoDeferredExamKeys: settings.dismissedAutoDeferredExamKeys,
            hasSavedCredentials: hasSavedCredentials,
            autoGradeCheckEnabled: settings.autoGradeCheckEnabled,
            now: LocalDateTime.now(),
            scale: selectedScale,
            scoreOverrides: scoreOverrides,
            hypotheticals: hypotheticals
        )
    }

    private func formatScaleValue(_ value: Double, scale: GpaScale) -> String {
        if scale.fractionDigits == 1 {
            return String(format: "%.1f", value)
        }
        return String(format: "%.2f", value)
    }

    private func formatSignedDelta(_ delta: Double, scale: GpaScale) -> String {
        let sign = delta >= 0.0 ? "+" : "-"
        return "\(sign)\(formatScaleValue(abs(delta), scale: scale))"
    }

    private func compactTrendTermLabel(_ termCode: String) -> String {
        let trimmed = termCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 6 else { return trimmed }
        let year = String(trimmed.prefix(4))
        let sem: String
        switch trimmed.suffix(2) {
        case "01": sem = "1"
        case "02": sem = "2"
        default: sem = String(trimmed.suffix(2))
        }
        return "\(year)-\(sem)"
    }

    private func resetSimulation() {
        withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
            excludedKeys.removeAll()
            excludedCategories.removeAll()
            scoreOverrides.removeAll()
            hypotheticals.removeAll()
            targetGpaText = ""
            plannedCreditsText = "12"
        }
    }

    public var body: some View {
        Group {
            if grades.isEmpty && !isBusy && bannerError == nil {
                ContentUnavailableView {
                    Label(
                        container.jxfwClient.isSupported ? "暂无成绩" : "当前版本暂不支持成绩同步",
                        systemImage: "chart.bar.doc.horizontal"
                    )
                } description: {
                    Text(
                        container.jxfwClient.isSupported
                            ? (hasSavedCredentials ? "下拉或点击下方按钮获取最新成绩" : "登录教务后获取")
                            : "当前版本暂不支持教务在线同步，仅支持界面预览；请使用官方安装包"
                    )
                } actions: {
                    if container.jxfwClient.isSupported {
                        Button(hasSavedCredentials ? "获取成绩" : "登录教务") {
                            Task { await refreshGrades(allowPrompt: true) }
                        }
                        .buttonStyle(.borderedProminent)

                        Button("成绩单直查") {
                            requestTranscriptLookup()
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if !container.jxfwClient.isSupported {
                        Section {
                            Label {
                                Text("当前版本暂不支持教务在线同步，仅支持界面预览；请使用官方安装包")
                                    .font(.subheadline)
                                    .foregroundStyle(theme.ink)
                            } icon: {
                                Image(systemName: "info.circle.fill")
                                    .foregroundStyle(theme.accent)
                            }
                        }
                        .listRowBackground(theme.surface)
                    }

                    if isTranscriptLoading {
                        Section {
                            HStack(spacing: GokeSpacing.md) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("正在通过成绩单直查获取隐藏成绩…")
                                    .font(.subheadline)
                                    .foregroundStyle(theme.muted)
                            }
                        }
                        .listRowBackground(theme.surface)
                    }

                    if let bannerError {
                        GokeErrorBannerSection(
                            message: bannerError.message,
                            retryTitle: "重试",
                            onRetry: {
                                Task {
                                    switch lastFailedAction {
                                    case .refresh:
                                        await refreshGrades(allowPrompt: false)
                                    case .transcript:
                                        await fetchGradesViaTranscript()
                                    }
                                }
                            },
                            retryDisabled: isBusy,
                            secondaryTitle: "重新登录",
                            onSecondaryAction: {
                                showLoginSheet = true
                            },
                            suggestsPortalSelfCheck: bannerError.suggestsPortalSelfCheck,
                            diagnosticSource: lastFailedAction == .transcript ? "Jxfw.transcript" : "Jxfw.grades",
                            diagnosticDetail: bannerError.diagnosticDetail
                        )
                    }

                    if !grades.isEmpty {
                        let derived = resolveDerived()
                        gpaSummarySection(derived)
                        gpaTrendSection(derived)
                        gradesListSection(derived)
                        excludedGradesSections(derived)
                        finishedExamsSection(derived)
                    } else if isLoading {
                        Section {
                            HStack(spacing: GokeSpacing.md) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("加载中…")
                                    .font(.subheadline)
                                    .foregroundStyle(theme.muted)
                            }
                        }
                        .listRowBackground(theme.surface)
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .gokeRootScreen(background: .grouped)
                .searchable(text: $searchText, prompt: "搜索课程名、代码或类别")
                .refreshable {
                    await refreshGrades(allowPrompt: true)
                }
            }
        }
        .background(theme.groupedBackground.ignoresSafeArea())
        .gokeDetailScreen(title: "成绩与绩点")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if container.jxfwClient.isSupported {
                    Button {
                        requestTranscriptLookup()
                    } label: {
                        Image(systemName: "note.text")
                    }
                    .disabled(isBusy)
                    .accessibilityLabel(isTranscriptLoading ? "正在直查成绩单" : "成绩单直查")
                }

                Button {
                    showLoginSheet = true
                } label: {
                    Image(systemName: "person.crop.circle")
                }
                .accessibilityLabel("教务登录")

                Button {
                    Task { await refreshGrades(allowPrompt: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .gokeSpinningSymbol(isActive: isLoading)
                }
                .disabled(isBusy)
                .accessibilityLabel(isLoading ? "正在刷新成绩" : "刷新成绩")
            }
        }
        .sheet(isPresented: $showLoginSheet) {
            casLoginSheet
                .gokeSheet(detents: [.medium, .large])
        }
        .sheet(isPresented: $showTranscriptConfirmSheet) {
            transcriptConfirmSheet
                .gokeSheet(detents: [.medium])
        }
        .sheet(item: $inspectedGrade) { item in
            gradeDetailSheet(item.grade)
                .gokeSheet(detents: [.medium, .large])
        }
        .sheet(isPresented: $showAddHypotheticalSheet) {
            hypotheticalCourseSheet
                .gokeSheet(detents: [.medium])
        }
        .task {
            loadCachedGrades()
            loadCachedStudyPlan()
            await loadSavedCredentials()
            if grades.isEmpty && hasSavedCredentials && container.jxfwClient.isSupported {
                await refreshGrades(allowPrompt: false)
            }
        }
        .sheet(isPresented: $showRootCaptchaSheet) {
            if let challenge = captchaChallenge {
                sliderCaptchaSheet(challenge: challenge)
                    .gokeSheet(detents: [.medium, .large])
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .gokeCampusGradesCacheDidChange)) { _ in
            loadCachedGrades()
            loadCachedStudyPlan()
        }
    }

    private func gpaSummarySection(_ derived: GradesDerivedSnapshot) -> some View {
        let summary = derived.summary
        let officialSummary = derived.officialSummary
        let availableTerms = derived.availableTerms
        let averageScore = derived.averageScore
        let categories = derived.categories
        let scale = derived.scale
        let gpaTitle: String =
            hasSimulationEdits
            ? "模拟均绩 (GPA)"
            : (scale == .percentage100 ? "加权百分均分" : "加权绩点")

        return Section {
            // Hero GPA Summary
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(gpaTitle)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(theme.muted)

                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(summary.weightedGpa.map { formatScaleValue($0, scale: scale) } ?? "—")
                                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .animation(GokeMotion.snappy(reduceMotion: simplifyMotion), value: summary.weightedGpa)
                                .foregroundStyle(theme.accent)

                            if let delta = derived.gpaDelta, abs(delta) >= 0.0005 {
                                Text("\(formatSignedDelta(delta, scale: scale)) 较官方")
                                    .font(.caption.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(delta >= 0.0 ? theme.success : theme.error)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(
                                        (delta >= 0.0 ? theme.success : theme.error).opacity(0.14),
                                        in: Capsule()
                                    )
                            }
                        }

                        if hasSimulationEdits, let baseGpa = officialSummary.weightedGpa {
                            Text("官方基线 \(formatScaleValue(baseGpa, scale: scale))")
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(theme.muted)
                        }
                    }

                    Spacer(minLength: 8)

                    VStack(alignment: .trailing, spacing: 6) {
                        Menu {
                            ForEach(GpaScale.allCases) { candidate in
                                Button {
                                    withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                                        selectedScale = candidate
                                    }
                                } label: {
                                    if selectedScale == candidate {
                                        Label(candidate.displayName, systemImage: "checkmark")
                                    } else {
                                        Text(candidate.displayName)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(selectedScale.displayName)
                                    .font(.caption.weight(.semibold))
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(theme.surfaceHighest, in: Capsule())
                        }
                        .accessibilityLabel("切换绩点制式")

                        if !availableTerms.isEmpty {
                            Menu {
                                Button {
                                    withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                                        selectedTerm = nil
                                    }
                                } label: {
                                    if selectedTerm == nil {
                                        Label("全部学期", systemImage: "checkmark")
                                    } else {
                                        Text("全部学期")
                                    }
                                }
                                ForEach(availableTerms, id: \.self) { term in
                                    Button {
                                        withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                                            selectedTerm = term
                                        }
                                    } label: {
                                        if selectedTerm == term {
                                            Label(JxfwParse.termLabel(term), systemImage: "checkmark")
                                        } else {
                                            Text(JxfwParse.termLabel(term))
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(selectedTerm.map(JxfwParse.termLabel) ?? "全部学期")
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.caption2.weight(.semibold))
                                }
                                .foregroundStyle(theme.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(theme.surfaceHighest, in: Capsule())
                            }
                        }
                    }
                }

                Divider()

                HStack(spacing: 0) {
                    gpaMetricItem(
                        title: "加权均分",
                        value: averageScore.map { String(format: "%.1f", $0) } ?? "—"
                    )
                    Divider()
                        .frame(height: 26)
                    gpaMetricItem(
                        title: "已获/总学分",
                        value: "\(formatDecimal(summary.earnedCredits))/\(formatDecimal(summary.totalCredits))"
                    )
                    Divider()
                        .frame(height: 26)
                    gpaMetricItem(
                        title: "计入课程",
                        value: "\(summary.count) 门"
                    )
                }
            }
            .padding(.vertical, 4)

            Toggle("绩点试算", isOn: $isSimulatorMode.animation(GokeMotion.snappy(reduceMotion: simplifyMotion)))

            if isSimulatorMode {
                targetGpaSolverRow(summary: summary, scale: scale)

                HStack(spacing: 10) {
                    Button {
                        editingHypothetical = nil
                        hypName = ""
                        hypCredit = "3"
                        hypScore = "90"
                        showAddHypotheticalSheet = true
                    } label: {
                        Label("添加计划课程", systemImage: "plus.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    if hasSimulationEdits {
                        Button(role: .destructive) {
                            resetSimulation()
                        } label: {
                            Text("重置试算")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }

            if container.jxfwClient.isSupported {
                Button {
                    requestTranscriptLookup()
                } label: {
                    HStack {
                        Label("成绩单直查", systemImage: "note.text")
                            .foregroundStyle(theme.ink)
                        Spacer()
                        if isTranscriptLoading {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("补齐未评教成绩")
                                .font(.footnote)
                                .foregroundStyle(theme.muted)
                        }
                    }
                }
                .disabled(isBusy)
            }

            if isSimulatorMode && !categories.isEmpty {
                DisclosureGroup("按类别排除（已排除 \(excludedCategories.count)）") {
                    ForEach(categories, id: \.self) { cat in
                        Toggle(
                            cat,
                            isOn: Binding(
                                get: { !excludedCategories.contains(cat) },
                                set: { included in
                                    withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                                        if included {
                                            excludedCategories.remove(cat)
                                        } else {
                                            excludedCategories.insert(cat)
                                        }
                                    }
                                }
                            ))
                    }
                }
            }

            if !isSimulatorMode && hasSimulationEdits {
                Button("重置试算", role: .destructive) {
                    resetSimulation()
                }
            }
        } footer: {
            if let ts = lastUpdatedMillis, isSimulatorMode {
                Text("更新于 \(CampusHelpers.formatTimestamp(ts)) · 点击课程可模拟改分或排除，仅在内存生效")
            } else if isSimulatorMode {
                Text("点击课程可模拟改分或排除，仅在内存生效")
            } else if let ts = lastUpdatedMillis {
                Text("更新于 \(CampusHelpers.formatTimestamp(ts))")
            }
        }
        .listRowBackground(theme.surface)
    }

    @ViewBuilder
    private func targetGpaSolverRow(summary: JxfwGradeSummary, scale: GpaScale) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("目标均绩")
                        .font(.caption2)
                        .foregroundStyle(theme.muted)
                    TextField(
                        formatScaleValue(scale.maxValue * 0.8, scale: scale),
                        text: $targetGpaText
                    )
                    .keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("后续学分")
                        .font(.caption2)
                        .foregroundStyle(theme.muted)
                    TextField("12", text: $plannedCreditsText)
                        .keyboardType(.decimalPad)
                        .textFieldStyle(.roundedBorder)
                        .monospacedDigit()
                }
            }

            let trimmedTarget = targetGpaText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedTarget.isEmpty {
                let target = Double(trimmedTarget)
                let planned = Double(plannedCreditsText.trimmingCharacters(in: .whitespacesAndNewlines))
                let result: JxfwTargetGpaResult = {
                    guard let target, let planned, let currentGpa = summary.weightedGpa else {
                        return .invalidInput
                    }
                    return JxfwParse.solveTargetGpa(
                        currentGpaCredits: summary.gpaCredits,
                        currentGpa: currentGpa,
                        plannedCredits: planned,
                        targetGpa: target,
                        scale: scale
                    )
                }()

                switch result {
                case .invalidInput:
                    Text("请输入有效目标（0–\(formatScaleValue(scale.maxValue, scale: scale))）与学分")
                        .font(.caption)
                        .foregroundStyle(theme.muted)
                case .alreadyMet:
                    Text("已达成目标均绩")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.success)
                case let .achievable(requiredGpa):
                    let plannedVal = planned ?? 0
                    Text("需均绩 \(formatScaleValue(requiredGpa, scale: scale))（后续 \(formatDecimal(plannedVal)) 学分）")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(theme.accent)
                case let .impossible(requiredGpa, maxScale):
                    Text(
                        "超出上限（需 \(formatScaleValue(requiredGpa, scale: scale)) / \(formatScaleValue(maxScale, scale: scale))）"
                    )
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(theme.error)
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func gpaTrendSection(_ derived: GradesDerivedSnapshot) -> some View {
        let points = derived.trendPoints
        let scale = derived.scale
        if points.count >= 2 {
            Section {
                DisclosureGroup(isExpanded: $isTrendExpanded) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            HStack(spacing: 5) {
                                Capsule()
                                    .fill(theme.accent)
                                    .frame(width: 14, height: 3)
                                Text("学期均绩")
                                    .font(.caption2)
                                    .foregroundStyle(theme.muted)
                            }
                            HStack(spacing: 5) {
                                Capsule()
                                    .fill(theme.muted)
                                    .frame(width: 14, height: 2)
                                Text("累计均绩")
                                    .font(.caption2)
                                    .foregroundStyle(theme.muted)
                            }
                            Spacer()
                            Text("点选学期可筛选")
                                .font(.caption2)
                                .foregroundStyle(theme.muted)
                        }

                        #if canImport(Charts)
                            let minVal = points.flatMap { [$0.termGpa, $0.cumulativeGpa] }.min() ?? 0.0
                            let maxVal = points.flatMap { [$0.termGpa, $0.cumulativeGpa] }.max() ?? scale.maxValue
                            let pad = max((maxVal - minVal) * 0.18, scale == .percentage100 ? 4.0 : 0.25)
                            let domainLow = max(0.0, minVal - pad)
                            let domainHigh = min(scale.maxValue, maxVal + pad)

                            Chart {
                                ForEach(points) { point in
                                    LineMark(
                                        x: .value("学期", compactTrendTermLabel(point.term)),
                                        y: .value("均绩", point.cumulativeGpa),
                                        series: .value("序列", "累计均绩")
                                    )
                                    .foregroundStyle(theme.muted.opacity(0.75))
                                    .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 4]))

                                    LineMark(
                                        x: .value("学期", compactTrendTermLabel(point.term)),
                                        y: .value("均绩", point.termGpa),
                                        series: .value("序列", "学期均绩")
                                    )
                                    .foregroundStyle(theme.accent)
                                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))

                                    PointMark(
                                        x: .value("学期", compactTrendTermLabel(point.term)),
                                        y: .value("均绩", point.termGpa)
                                    )
                                    .foregroundStyle(theme.accent)
                                    .symbolSize(selectedTerm == point.term ? 70 : 38)
                                }
                            }
                            .chartYScale(domain: domainLow...max(domainHigh, domainLow + 0.1))
                            .chartLegend(.hidden)
                            .frame(height: 150)
                            .animation(
                                simplifyMotion ? nil : GokeMotion.snappy(reduceMotion: false),
                                value: points
                            )
                        #endif

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(points) { point in
                                    let isSelected = selectedTerm == point.term
                                    Button {
                                        withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                                            selectedTerm = isSelected ? nil : point.term
                                        }
                                    } label: {
                                        Text(
                                            "\(compactTrendTermLabel(point.term)) · \(formatScaleValue(point.termGpa, scale: scale))"
                                        )
                                        .font(.caption2.weight(isSelected ? .semibold : .regular))
                                        .monospacedDigit()
                                        .foregroundStyle(isSelected ? Color.white : theme.ink)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(
                                            isSelected ? theme.accent : theme.surfaceHighest,
                                            in: Capsule()
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                } label: {
                    Text("学期绩点趋势")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.ink)
                }
            }
            .listRowBackground(theme.surface)
        }
    }

    private func gpaMetricItem(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Text(title)
                .font(.caption2)
                .foregroundStyle(theme.muted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func gradeScoreColumn(
        scoreText: String,
        scoreColor: Color,
        isSuperseded: Bool,
        isDeferred: Bool,
        isUngraded: Bool,
        gpa: Double?,
        scale: GpaScale = .gdut5,
        overrideBadge: String? = nil
    ) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            if let overrideBadge {
                Text(overrideBadge)
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(theme.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(theme.accent.opacity(0.14), in: Capsule())
            } else {
                Text(scoreText)
                    .font(.headline)
                    .monospacedDigit()
                    .strikethrough(isSuperseded && !isDeferred && !isUngraded)
                    .foregroundStyle(scoreColor)
            }
            if isSuperseded {
                Text("已重修")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(theme.muted)
            } else if !isDeferred && !isUngraded, let gpa {
                Text(
                    scale == .percentage100
                        ? "折算 \(formatScaleValue(gpa, scale: scale))"
                        : "绩点 \(formatScaleValue(gpa, scale: scale))"
                )
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(theme.muted)
            }
        }
    }

    private func gradesListSection(_ derived: GradesDerivedSnapshot) -> some View {
        Section {
            if derived.displayedRows.isEmpty
                && derived.preTransferRows.isEmpty
                && derived.otherExcludedRows.isEmpty
                && hypotheticals.isEmpty
            {
                ContentUnavailableView(
                    searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "暂无成绩"
                        : "未找到「\(searchText)」",
                    systemImage: "magnifyingglass"
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(hypotheticals) { hyp in
                    hypotheticalCourseRow(hyp, scale: derived.scale)
                }
                ForEach(derived.displayedRows) { item in
                    gradeRow(item, supersededKeys: derived.supersededKeys, scale: derived.scale)
                }
            }
        } header: {
            Text("成绩明细（\(derived.displayedRows.count + hypotheticals.count)）")
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .listRowBackground(theme.surface)
    }

    @ViewBuilder
    private func hypotheticalCourseRow(_ hyp: JxfwHypotheticalGrade, scale: GpaScale) -> some View {
        let convertedGpa = JxfwParse.deriveGpaFromScore(hyp.score, scale: scale)
        Button {
            editingHypothetical = hyp
            hypName = hyp.name
            hypCredit = formatDecimal(hyp.credit)
            hypScore = hyp.score
            showAddHypotheticalSheet = true
        } label: {
            HStack(alignment: .center, spacing: GokeSpacing.md) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("计划：\(hyp.name)")
                        .font(.body.weight(.medium))
                        .foregroundStyle(theme.ink)
                        .lineLimit(2)
                    Text("\(formatDecimal(hyp.credit)) 学分 · 计划课程")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(theme.muted)
                }
                Spacer(minLength: GokeSpacing.sm)
                VStack(alignment: .trailing, spacing: 3) {
                    Text("预计 \(hyp.score)")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(theme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(theme.accent.opacity(0.14), in: Capsule())
                    if let convertedGpa {
                        Text(
                            scale == .percentage100
                                ? "折算 \(formatScaleValue(convertedGpa, scale: scale))"
                                : "绩点 \(formatScaleValue(convertedGpa, scale: scale))"
                        )
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(theme.muted)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(theme.ink)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                    hypotheticals.removeAll { $0.id == hyp.id }
                }
            } label: {
                Label("移除", systemImage: "trash")
            }
        }
    }

    /// 不计入汇总的课程照常渲染在计入课程之后：其中「转专业前」的课带一个标题，其余（未通过 / 重修旧记录）不带。
    @ViewBuilder
    private func excludedGradesSections(_ derived: GradesDerivedSnapshot) -> some View {
        if derived.grouping {
            if !derived.preTransferRows.isEmpty {
                Section {
                    ForEach(derived.preTransferRows) { item in
                        gradeRow(
                            item,
                            supersededKeys: derived.supersededKeys,
                            appliesCategoryExclusion: false,
                            scale: derived.scale
                        )
                    }
                } header: {
                    Text("转专业前 · \(derived.preTransferRows.count) 门")
                }
                .listRowBackground(theme.surface)
            }
            if !derived.otherExcludedRows.isEmpty {
                Section {
                    ForEach(derived.otherExcludedRows) { item in
                        gradeRow(
                            item,
                            supersededKeys: derived.supersededKeys,
                            appliesCategoryExclusion: false,
                            scale: derived.scale
                        )
                    }
                }
                .listRowBackground(theme.surface)
            }
        }
    }

    /// 已考完考试折叠列表；对正在自动查分（考完满 7 天且尚未出分）的科目展示静默小铃铛提示。
    @ViewBuilder
    private func finishedExamsSection(_ derived: GradesDerivedSnapshot) -> some View {
        let items = derived.finishedExams
        if !items.isEmpty {
            let checkingKeys = derived.pendingGradeExamKeys
            Section {
                DisclosureGroup(isExpanded: $finishedExamsExpanded) {
                    ForEach(items) { exam in
                        finishedExamRow(exam, isCheckingGrade: checkingKeys.contains(exam.key))
                    }
                } label: {
                    Text("已考完（\(items.count)）")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(theme.ink)
                }
            }
            .listRowBackground(theme.surface)
        }
    }

    private func finishedExamRow(_ exam: ExamEntry, isCheckingGrade: Bool) -> some View {
        let dateText = String(
            format: "%02d-%02d %02d:%02d",
            exam.start.date.month,
            exam.start.date.day,
            exam.start.time.hour,
            exam.start.time.minute
        )
        let subtitle = exam.room.isEmpty ? dateText : "\(dateText) · \(exam.room)"
        return HStack(alignment: .center, spacing: GokeSpacing.md) {
            VStack(alignment: .leading, spacing: 3) {
                Text(exam.title)
                    .font(.body)
                    .foregroundStyle(theme.ink)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: GokeSpacing.sm)
            HStack(spacing: 4) {
                if isCheckingGrade {
                    Image(systemName: "bell.badge")
                        .font(.caption)
                        .foregroundStyle(theme.accent)
                        .accessibilityLabel("自动查分中")
                }
                Text("已考完")
                    .font(.subheadline)
                    .foregroundStyle(theme.muted)
            }
        }
    }

    /// 单行成绩；计入课程与不计入课程共用同一套行内标记（缓考 / 未出分 / 未评教 / 已重修 / 未通过）。
    /// `appliesCategoryExclusion` 只对计入课程为 true：不计入课程本来就不在汇总里，类别筛选不该把它们也置灰。
    @ViewBuilder
    private func gradeRow(
        _ item: GradesDerivedRow,
        supersededKeys: Set<String>,
        appliesCategoryExclusion: Bool = true,
        scale: GpaScale = .gdut5
    ) -> some View {
        let grade = item.grade
        let overrideRaw = scoreOverrides[grade.filterKey]
        let effectiveScore = overrideRaw ?? grade.score
        let effectiveGpa: Double? = {
            if let overrideRaw, let derived = JxfwParse.deriveGpaFromScore(overrideRaw, scale: scale) {
                return derived
            }
            return JxfwParse.gradeGpa(grade, scale: scale)
        }()
        let overrideBadge: String? = overrideRaw.map { "\($0)（原 \(grade.score)）" }
        let isExcluded =
            excludedKeys.contains(grade.filterKey)
            || (appliesCategoryExclusion
                && (excludedCategories.contains(grade.category) || excludedCategories.contains(grade.studyMode)))
        let isDeferred = JxfwParse.isDeferredGrade(grade)
        let isUngraded = JxfwParse.isUngradedGrade(grade)
        let isUnevaluated = grade.unevaluated
        let isSuperseded = supersededKeys.contains(grade.filterKey)
        let passed = JxfwParse.isPassedGrade(grade)
        let trimmedScore = effectiveScore.trimmingCharacters(in: .whitespacesAndNewlines)
        let numericScore = Double(trimmedScore)
        let isNumericFail = numericScore.map { $0 < 60.0 } ?? false
        let isFailed =
            !isDeferred && !isUngraded && !isSuperseded && overrideRaw == nil
            && (grade.gpa == 0.0 || isNumericFail || (!passed && (grade.credit ?? 1.0) > 0.0))
        let scoreText =
            isUnevaluated
            ? "未评教"
            : (isDeferred ? "缓考" : (isUngraded ? "—" : (trimmedScore.isEmpty ? "—" : trimmedScore)))
        let scoreColor: Color = {
            if isExcluded || isDeferred || isUngraded || isSuperseded || isUnevaluated {
                return theme.muted
            }
            if isFailed {
                return theme.error
            }
            if let score = numericScore {
                if score >= 90.0 { return theme.success }
                if score >= 80.0 { return theme.accent }
                return theme.ink
            }
            if trimmedScore.contains("优") { return theme.success }
            if trimmedScore.contains("良") { return theme.accent }
            return theme.ink
        }()

        HStack(alignment: .center, spacing: GokeSpacing.md) {
            if isSimulatorMode {
                Button {
                    withAnimation(GokeMotion.press(reduceMotion: simplifyMotion)) {
                        if excludedKeys.contains(grade.filterKey) {
                            excludedKeys.remove(grade.filterKey)
                        } else {
                            excludedKeys.insert(grade.filterKey)
                        }
                    }
                } label: {
                    Image(systemName: isExcluded ? "circle" : "checkmark.circle.fill")
                        .foregroundStyle(isExcluded ? theme.muted : theme.accent)
                        .contentTransition(simplifyMotion ? .identity : .symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExcluded ? "重新计入：\(grade.name)" : "临时排除：\(grade.name)")
            }

            Button {
                inspectedGrade = item
            } label: {
                HStack(alignment: .center, spacing: GokeSpacing.md) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(grade.name)
                            .font(.body)
                            .foregroundStyle(theme.ink)
                            .strikethrough(isExcluded || isSuperseded)
                            .lineLimit(2)

                        let subtitle = gradeRowSubtitle(grade)
                        if !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(theme.muted)
                                .lineLimit(2)
                        }
                    }

                    Spacer(minLength: GokeSpacing.sm)

                    if !isUnevaluated {
                        gradeScoreColumn(
                            scoreText: scoreText,
                            scoreColor: scoreColor,
                            isSuperseded: isSuperseded,
                            isDeferred: isDeferred,
                            isUngraded: isUngraded,
                            gpa: effectiveGpa,
                            scale: scale,
                            overrideBadge: overrideBadge
                        )
                    }
                }
                .contentShape(Rectangle())
            }
            .foregroundStyle(theme.ink)

            if isUnevaluated {
                // 未评教：分数位显示「未评教」，绩点位换成主色「去评教」；
                // 独立按钮（不嵌在行按钮里），点击后经 AppRouter 进教评页。
                Button {
                    router.push(.evaluation(courseName: grade.name))
                } label: {
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(scoreText)
                            .font(.headline)
                            .foregroundStyle(scoreColor)
                        Text("去评教")
                            .font(.caption)
                            .foregroundStyle(theme.accent)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("去评教：\(grade.name)")
            }
        }
        .opacity(isExcluded ? 0.45 : ((isSuperseded || isDeferred) ? 0.62 : 1.0))
    }

    private var casLoginSheet: some View {
        NavigationStack {
            Form {
                Section("教务账号") {
                    LabeledContent("学号") {
                        TextField("请输入学号", text: $username)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.asciiCapable)
                            .textContentType(.username)
                            .foregroundStyle(theme.ink)
                    }

                    LabeledContent("密码") {
                        SecureField("请输入密码", text: $password)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .textContentType(.password)
                            .foregroundStyle(theme.ink)
                    }
                }
                .listRowBackground(theme.surface)

                Section {
                    Button {
                        Task { await startLogin() }
                    } label: {
                        Text("登录")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(
                        username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || password.isEmpty
                            || isPreparingCaptcha
                    )
                }
                .listRowBackground(theme.surface)
            }
            .scrollContentBackground(.hidden)
            .gokeRootScreen(background: .grouped)
            .scrollDismissesKeyboard(.interactively)
            .gokeKeyboardDoneToolbar()
            .navigationTitle("登录教务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showLoginSheet = false }
                }
            }
        }
        .tint(theme.accent)
        .sheet(isPresented: $showCaptchaSheet) {
            if let challenge = captchaChallenge {
                sliderCaptchaSheet(challenge: challenge)
                    .gokeSheet(detents: [.medium, .large])
            }
        }
    }

    private func gradeRowSubtitle(_ grade: JxfwGrade) -> String {
        var parts: [String] = []
        if !grade.term.isEmpty {
            parts.append(CampusHelpers.compactTermLabel(grade.term))
        }
        if let credit = grade.credit {
            parts.append("\(formatDecimal(credit)) 学分")
        }
        if !grade.category.isEmpty {
            parts.append(grade.category)
        }
        if !grade.examType.isEmpty, grade.examType != "正常考试" {
            parts.append(grade.examType)
        }
        let status = grade.status.trimmingCharacters(in: .whitespacesAndNewlines)
        if !status.isEmpty, status != grade.examType, !status.hasPrefix("成绩导入") {
            parts.append(status)
        }
        return parts.joined(separator: " · ")
    }

    private func gradeDetailSheet(_ grade: JxfwGrade) -> some View {
        NavigationStack {
            List {
                Section("课程信息") {
                    LabeledContent("课程名称", value: grade.name)
                    if !grade.code.isEmpty {
                        LabeledContent("课程代码") {
                            Text(grade.code).monospacedDigit()
                        }
                    }
                    if !grade.term.isEmpty {
                        LabeledContent("开课学期", value: JxfwParse.termLabel(grade.term))
                    }
                    if let credit = grade.credit {
                        LabeledContent("学分") {
                            Text(formatDecimal(credit)).monospacedDigit()
                        }
                    }
                    if !grade.category.isEmpty {
                        LabeledContent("课程类别", value: grade.category)
                    }
                    if !grade.studyMode.isEmpty {
                        LabeledContent("修读方式", value: grade.studyMode)
                    }
                }
                .listRowBackground(theme.surface)

                Section("成绩详情") {
                    LabeledContent("成绩") {
                        Text(grade.score.isEmpty ? "—" : grade.score)
                            .font(.headline)
                            .monospacedDigit()
                    }
                    if let scaledGpa = JxfwParse.gradeGpa(grade, scale: selectedScale) {
                        LabeledContent("\(selectedScale.displayName)绩点") {
                            Text(formatScaleValue(scaledGpa, scale: selectedScale)).monospacedDigit()
                        }
                    }
                    if !grade.examType.isEmpty {
                        LabeledContent("考试性质", value: grade.examType)
                    }
                    if !grade.status.isEmpty {
                        LabeledContent("状态备注", value: grade.status)
                    }
                }
                .listRowBackground(theme.surface)

                Section {
                    LabeledContent("模拟成绩") {
                        TextField("如 95 或 优秀", text: $detailOverrideScoreText)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .foregroundStyle(theme.ink)
                    }

                    if detailOverrideInvalid {
                        Text("请输入 0–100 分数或五级制（优秀/良好/中等/及格/不及格）")
                            .font(.caption)
                            .foregroundStyle(theme.error)
                    }

                    HStack(spacing: 12) {
                        Button("应用模拟分") {
                            let trimmed = detailOverrideScoreText.trimmingCharacters(in: .whitespacesAndNewlines)
                            if JxfwParse.deriveGpaFromScore(trimmed, scale: .gdut5) != nil {
                                detailOverrideInvalid = false
                                isSimulatorMode = true
                                scoreOverrides[grade.filterKey] = trimmed
                                inspectedGrade = nil
                            } else {
                                detailOverrideInvalid = true
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        if scoreOverrides[grade.filterKey] != nil {
                            Button("恢复原成绩", role: .destructive) {
                                scoreOverrides.removeValue(forKey: grade.filterKey)
                                detailOverrideScoreText = grade.score
                                detailOverrideInvalid = false
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    Toggle(
                        "从试算中排除此课程",
                        isOn: Binding(
                            get: { excludedKeys.contains(grade.filterKey) },
                            set: { exclude in
                                if exclude {
                                    isSimulatorMode = true
                                    excludedKeys.insert(grade.filterKey)
                                } else {
                                    excludedKeys.remove(grade.filterKey)
                                }
                            }
                        )
                    )
                } header: {
                    Text("模拟改分（仅内存生效）")
                } footer: {
                    Text("官方原成绩：\(grade.score.isEmpty ? "—" : grade.score)，不会修改教务缓存。")
                }
                .listRowBackground(theme.surface)

                if let breakdown = grade.breakdown {
                    let components = breakdown.activeComponents
                    if !components.isEmpty {
                        Section("成绩构成") {
                            ForEach(components, id: \.label) { component in
                                LabeledContent {
                                    Text(component.score ?? "—")
                                        .monospacedDigit()
                                } label: {
                                    if let weight = component.weight, !weight.isEmpty, weight != "0" {
                                        Text("\(component.label)（\(weight)%）")
                                            .monospacedDigit()
                                    } else {
                                        Text(component.label)
                                    }
                                }
                            }
                        }
                        .listRowBackground(theme.surface)
                    }

                    if breakdown.hasMetadata {
                        Section("录入信息") {
                            if let recordedBy = breakdown.recordedBy?.trimmingCharacters(in: .whitespacesAndNewlines),
                                !recordedBy.isEmpty
                            {
                                LabeledContent("录入教师", value: recordedBy)
                            }
                            if let recordedAt = breakdown.recordedAt?.trimmingCharacters(in: .whitespacesAndNewlines),
                                !recordedAt.isEmpty
                            {
                                LabeledContent("录入时间") {
                                    Text(recordedAt).monospacedDigit()
                                }
                            }
                        }
                        .listRowBackground(theme.surface)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .gokeRootScreen(background: .grouped)
            .navigationTitle("成绩详情")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { inspectedGrade = nil }
                }
            }
            .onAppear {
                detailOverrideScoreText = scoreOverrides[grade.filterKey] ?? grade.score
                detailOverrideInvalid = false
            }
        }
        .tint(theme.accent)
    }

    private var hypotheticalCourseSheet: some View {
        let trimmedName = hypName.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedCredit = Double(hypCredit.trimmingCharacters(in: .whitespacesAndNewlines))
        let trimmedScore = hypScore.trimmingCharacters(in: .whitespacesAndNewlines)
        let previewGpa = JxfwParse.deriveGpaFromScore(trimmedScore, scale: selectedScale)
        let canSave = !trimmedName.isEmpty && (parsedCredit ?? 0) > 0 && previewGpa != nil

        return NavigationStack {
            Form {
                Section("计划课程（仅内存试算）") {
                    LabeledContent("课程名称") {
                        TextField("例如：机器学习", text: $hypName)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(theme.ink)
                    }
                    LabeledContent("学分") {
                        TextField("3", text: $hypCredit)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.decimalPad)
                            .monospacedDigit()
                            .foregroundStyle(theme.ink)
                    }
                    LabeledContent("预计成绩") {
                        TextField("如 90 或 优秀", text: $hypScore)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .foregroundStyle(theme.ink)
                    }
                    if let previewGpa {
                        LabeledContent("折算\(selectedScale.displayName)") {
                            Text(formatScaleValue(previewGpa, scale: selectedScale))
                                .monospacedDigit()
                                .foregroundStyle(theme.accent)
                        }
                    }
                }
                .listRowBackground(theme.surface)

                if let existing = editingHypothetical {
                    Section {
                        Button("移除计划课程", role: .destructive) {
                            withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                                hypotheticals.removeAll { $0.id == existing.id }
                            }
                            editingHypothetical = nil
                            showAddHypotheticalSheet = false
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .listRowBackground(theme.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .gokeRootScreen(background: .grouped)
            .scrollDismissesKeyboard(.interactively)
            .gokeKeyboardDoneToolbar()
            .navigationTitle(editingHypothetical == nil ? "添加计划课程" : "编辑计划课程")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        editingHypothetical = nil
                        showAddHypotheticalSheet = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(editingHypothetical == nil ? "加入试算" : "保存修改") {
                        guard let credit = parsedCredit, credit > 0 else { return }
                        isSimulatorMode = true
                        withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                            if let existing = editingHypothetical,
                                let idx = hypotheticals.firstIndex(where: { $0.id == existing.id })
                            {
                                hypotheticals[idx].name = trimmedName
                                hypotheticals[idx].credit = credit
                                hypotheticals[idx].score = trimmedScore
                            } else {
                                hypotheticals.append(
                                    JxfwHypotheticalGrade(
                                        name: trimmedName,
                                        credit: credit,
                                        score: trimmedScore,
                                        term: selectedTerm ?? ""
                                    )
                                )
                            }
                        }
                        editingHypothetical = nil
                        showAddHypotheticalSheet = false
                    }
                    .disabled(!canSave)
                }
            }
        }
        .tint(theme.accent)
    }

    // MARK: - Data Loading

    /// 读取本机缓存的当前专业培养方案；抓不到（nil / 空）时保持全课程口径、不分组。
    private func loadCachedStudyPlan() {
        planCodes = container.jxfwClient.cachedStudyPlan()?.courseCodes ?? []
    }

    private func loadCachedGrades() {
        let defaults = container.appGroup.userDefaults
        if let data = defaults.data(forKey: CampusStorageKeys.gradesCache),
            let decoded = try? MintJSON.makeDecoder().decode([JxfwGrade].self, from: data)
        {
            grades = decoded
        }
        let ts = defaults.object(forKey: CampusStorageKeys.gradesUpdatedAt) as? Int64
        lastUpdatedMillis = ts
    }

    private func saveGradesCache(_ list: [JxfwGrade]) {
        let defaults = container.appGroup.userDefaults
        if let data = try? MintJSON.makeEncoder().encode(list) {
            defaults.set(data, forKey: CampusStorageKeys.gradesCache)
        }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        defaults.set(now, forKey: CampusStorageKeys.gradesUpdatedAt)
        lastUpdatedMillis = now
        let effectiveKeys = AppSettingsStore.gradeCheckKnownEffectiveKeys(in: defaults).union(
            list.filter(JxfwGradeCheck.isEffectiveGrade).map(\.filterKey)
        )
        AppSettingsStore.setGradeCheckHasBaseline(true, in: defaults)
        AppSettingsStore.setGradeCheckKnownEffectiveKeys(effectiveKeys, in: defaults)
        ExamAutoDeferralSync.sync(
            snapshot: container.liveSnapshot,
            settings: container.settingsStore.settings,
            grades: list,
            source: .userMutation,
            container: container.appGroup
        )
    }

    private func loadSavedCredentials() async {
        if let acc = (try? await container.keychain.get(.jxfwAccount)) ?? nil {
            username = acc
        }
        if let pwd = (try? await container.keychain.get(.jxfwPassword)) ?? nil {
            password = pwd
        }
        hasSavedCredentials = !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
    }

    private var transcriptConfirmSheet: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: GokeSpacing.sm) {
                        Text("用于补齐因尚未评教而被教务系统隐藏的课程成绩。")
                            .font(.body)
                            .foregroundStyle(theme.ink)
                        Text("每次直查都会在教务门户生成一条成绩单申请草稿（仅发起、不提交），仅在你确认后才会执行。")
                            .font(.footnote)
                            .foregroundStyle(theme.muted)
                    }
                    .padding(.vertical, 4)
                }
                .listRowBackground(theme.surface)

                Section {
                    Button {
                        showTranscriptConfirmSheet = false
                        Task { await fetchGradesViaTranscript() }
                    } label: {
                        Text("开始直查")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(isBusy)
                }
                .listRowBackground(theme.surface)
            }
            .scrollContentBackground(.hidden)
            .gokeRootScreen(background: .grouped)
            .navigationTitle("成绩单直查")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showTranscriptConfirmSheet = false }
                }
            }
        }
        .tint(theme.accent)
    }

    private func requestTranscriptLookup() {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !hasSavedCredentials || user.isEmpty || password.isEmpty {
            showLoginSheet = true
            return
        }
        showTranscriptConfirmSheet = true
    }

    private func refreshGrades(allowPrompt: Bool) async {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if user.isEmpty || password.isEmpty {
            if allowPrompt {
                showLoginSheet = true
            }
            return
        }

        guard !isBusy else { return }
        isLoading = true
        lastFailedAction = .refresh
        bannerError = nil
        defer { isLoading = false }

        do {
            let authed = await container.jxfwClient.isAuthenticated
            if !authed {
                try await loginAndPersistCredentials(user: user)
            }
            let fetched = try await fetchGradesWithRelogin(user: user)
            applyFetchedGrades(fetched)
        } catch let err as JxfwError where err.kind == .captcha {
            // 登录被滑块验证码拦截：重新准备一次挑战，而不是直接报错退出。
            await retryLoginWithCaptcha(user: user)
        } catch {
            handleLoadError(error)
        }
    }

    private func fetchGradesViaTranscript() async {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if user.isEmpty || password.isEmpty {
            showLoginSheet = true
            return
        }

        guard !isBusy else { return }
        isTranscriptLoading = true
        lastFailedAction = .transcript
        bannerError = nil
        defer { isTranscriptLoading = false }

        do {
            let rows = try await container.jxfwClient.fetchGradesViaTranscript(
                username: user,
                password: password
            )
            let merged = JxfwParse.mergeTranscript(rows, into: grades)
            grades = merged
            saveGradesCache(merged)
            loadCachedStudyPlan()
            NotificationCenter.default.post(name: .gokeCampusGradesCacheDidChange, object: nil)
            GokeFeedback.play(.success)
            actions.showToast(message: "成绩单直查完成，已合并 \(rows.count) 门成绩")
        } catch {
            handleLoadError(error, source: "Jxfw.transcript")
        }
    }

    private func loginAndPersistCredentials(user: String) async throws {
        try await container.jxfwClient.login(username: user, password: password)
        try? await container.keychain.set(user, for: .jxfwAccount)
        try? await container.keychain.set(password, for: .jxfwPassword)
        hasSavedCredentials = true
    }

    private func fetchGradesWithRelogin(user: String) async throws -> [JxfwGrade] {
        do {
            return try await container.jxfwClient.fetchGrades(termCode: "")
        } catch let err as JxfwError where err.kind == .session {
            try await loginAndPersistCredentials(user: user)
            return try await container.jxfwClient.fetchGrades(termCode: "")
        }
    }

    /// 写入缓存前保留成绩单补齐的成绩：仅对教务仍标记「未评教」的行沿用缓存里的分数。
    private func applyFetchedGrades(_ fetched: [JxfwGrade]) {
        let merged = JxfwParse.carryOverHidden(fresh: fetched, existing: grades)
        grades = merged
        saveGradesCache(merged)
        // 成绩刷新成功后再读一次方案：适配器可能顺手更新了培养方案缓存。
        loadCachedStudyPlan()
        GokeFeedback.play(.success)
        actions.showToast(message: "已更新 \(fetched.count) 门课程成绩")
    }

    private func handleLoadError(_ error: Error, source: String = "Jxfw.grades") {
        bannerError = GokeErrorMapper.map(error, fallback: "加载成绩失败，请稍后重试")
        if CampusHelpers.isUnexpectedJxfwError(error) {
            container.recordError(source: source, error: error)
        }
    }

    // MARK: - Login & Slider Captcha

    /// 登录按钮入口：先向教务准备滑块验证码挑战；无需验证码（或准备失败）时沿用原有直接登录。
    private func startLogin() async {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, !password.isEmpty else { return }

        isPreparingCaptcha = true
        defer { isPreparingCaptcha = false }

        let challenge = try? await container.jxfwClient.prepareLoginCaptcha(username: user)
        guard let challenge else {
            await completeLogin(user: user, resetSession: true, allowCaptchaRetry: true)
            return
        }
        presentCaptcha(challenge)
    }

    /// 验证码通过或无需验证码后的登录 + 拉取成绩。
    private func completeLogin(user: String, resetSession: Bool, allowCaptchaRetry: Bool) async {
        isLoading = true
        bannerError = nil
        defer { isLoading = false }

        do {
            if resetSession {
                await container.jxfwClient.resetSession()
            }
            try await loginAndPersistCredentials(user: user)
            let fetched = try await fetchGradesWithRelogin(user: user)
            applyFetchedGrades(fetched)
            showLoginSheet = false
        } catch let err as JxfwError where err.kind == .captcha {
            if allowCaptchaRetry {
                await retryLoginWithCaptcha(user: user)
            } else {
                handleLoadError(err)
                showLoginSheet = false
            }
        } catch {
            handleLoadError(error)
            showLoginSheet = false
        }
    }

    private func retryLoginWithCaptcha(user: String) async {
        do {
            if let challenge = try await container.jxfwClient.prepareLoginCaptcha(username: user) {
                presentCaptcha(challenge)
                return
            }
            await completeLogin(user: user, resetSession: false, allowCaptchaRetry: false)
        } catch {
            handleLoadError(error)
            showLoginSheet = false
        }
    }

    /// 登录面板仍打开时用内嵌 sheet，否则用成绩页根级 sheet，避免同时呈现两个 sheet。
    private func presentCaptcha(_ challenge: JxfwSliderChallenge) {
        captchaChallenge = challenge
        if showLoginSheet {
            showCaptchaSheet = true
        } else {
            showRootCaptchaSheet = true
        }
    }

    @ViewBuilder
    private func sliderCaptchaSheet(challenge: JxfwSliderChallenge) -> some View {
        let client = container.jxfwClient
        let loginUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        SliderCaptchaSheet(
            challenge: challenge,
            onVerify: { canvasLength, moveLength, tracks in
                try await client.verifyLoginCaptcha(
                    canvasLength: canvasLength,
                    moveLength: moveLength,
                    tracks: tracks
                )
            },
            onReload: { try await client.prepareLoginCaptcha(username: loginUser) },
            onSolved: {
                showCaptchaSheet = false
                showRootCaptchaSheet = false
                captchaChallenge = nil
                // 复用 prepareLoginCaptcha 准备好的会话，故不再 resetSession。
                Task { await completeLogin(user: loginUser, resetSession: false, allowCaptchaRetry: true) }
            },
            onCancel: {
                showCaptchaSheet = false
                showRootCaptchaSheet = false
                captchaChallenge = nil
            }
        )
    }

    private func formatDecimal(_ value: Double) -> String {
        if value.rounded() == value {
            return String(format: "%.0f", value)
        }
        return String(format: "%.1f", value)
    }
}

// MARK: - 3. PhysicalTestView (GDUT TZCS Physical Fitness Reports)

public struct PhysicalTestView: View {
    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    @State private var reports: [TzcsYearReport] = []
    @State private var selectedYear: Int?
    @State private var lastUpdatedMillis: Int64?

    @State private var username: String = ""
    @State private var password: String = ""
    @State private var vercode: String = ""
    @State private var captchaData: Data?
    @State private var showLoginCard: Bool = false

    @State private var isLoading: Bool = false
    @State private var isFetchingCaptcha: Bool = false
    @State private var bannerError: MappedGokeError?
    @State private var showCleartextConsentAlert: Bool = false

    public init() {}

    private var summary: TzcsSummary {
        TzcsParse.summarizeReports(reports)
    }

    private var graduationEstimate: TzcsGraduationEstimate {
        let trimmedNo = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let slots = TzcsGraduationEstimator.scoresFromReports(
            reports,
            studentNo: trimmedNo.isEmpty ? nil : trimmedNo
        )
        return TzcsGraduationEstimator.estimate(slots)
    }

    private var activeReport: TzcsYearReport? {
        if let selectedYear, let found = reports.first(where: { $0.year == selectedYear }) {
            return found
        }
        return summary.latestReport ?? reports.first
    }

    public var body: some View {
        List {
            if !container.tzcsClient.isSupported {
                Section {
                    Label {
                        Text("当前版本暂不支持体测在线查询，仅支持界面预览；请使用官方安装包")
                            .font(.subheadline)
                            .foregroundStyle(theme.ink)
                    } icon: {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(theme.accent)
                    }
                }
                .listRowBackground(theme.surface)
            }

            if let bannerError {
                GokeErrorBannerSection(
                    message: bannerError.message,
                    retryTitle: "重试",
                    onRetry: {
                        Task { await refreshUsingSessionOrPrompt() }
                    },
                    retryDisabled: isLoading,
                    suggestsPortalSelfCheck: bannerError.suggestsPortalSelfCheck,
                    diagnosticSource: "Tzcs",
                    diagnosticDetail: bannerError.diagnosticDetail
                )
            }

            if showLoginCard || reports.isEmpty {
                tzcsLoginSection
            }

            if !reports.isEmpty {
                summarySection
                if graduationEstimate.status != .noData {
                    TzcsGraduationBannerSection(estimate: graduationEstimate)
                }
                if let report = activeReport {
                    reportDetailsSection(report)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .gokeRootScreen(background: .grouped)
        .scrollDismissesKeyboard(.interactively)
        .gokeKeyboardDoneToolbar()
        .refreshable {
            if reports.isEmpty {
                await loadCaptcha()
            } else {
                await refreshUsingSessionOrPrompt()
            }
        }
        .gokeDetailScreen(title: "体测成绩")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await refreshUsingSessionOrPrompt() }
                } label: {
                    if isLoading {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(isLoading)
                .accessibilityLabel("刷新体测成绩")
            }
        }
        .task {
            loadCachedReports()
            await loadSavedCredentials()
            if reports.isEmpty {
                showLoginCard = true
                await loadCaptcha()
            }
        }
        .alert("确认使用明文 HTTP 登录？", isPresented: $showCleartextConsentAlert) {
            Button("继续登录") {
                Task { await loginAndFetchReports(allowCleartextLogin: true) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("学校体测平台（tzcs.gdut.edu.cn）仅支持未加密的 HTTP 连接，登录时将以明文传输体测密码及会话 Cookie。请仅在校园网或可信网络下继续。")
        }
    }

    private var tzcsLoginSection: some View {
        Group {
            Section {
                LabeledContent("学号") {
                    TextField("请输入学号", text: $username)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                        .textContentType(.username)
                        .foregroundStyle(theme.ink)
                }

                LabeledContent("密码") {
                    SecureField("初始为身份证后六位", text: $password)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.password)
                        .foregroundStyle(theme.ink)
                }

                LabeledContent("验证码") {
                    HStack(spacing: GokeSpacing.md) {
                        TextField("4 位", text: $vercode)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.asciiCapable)
                            .monospacedDigit()
                            .foregroundStyle(theme.ink)

                        Button {
                            Task { await loadCaptcha() }
                        } label: {
                            ZStack {
                                RoundedRectangle(cornerRadius: GokeRadius.xs, style: .continuous)
                                    .fill(theme.surfaceHighest)
                                    .frame(width: 108, height: 38)

                                if isFetchingCaptcha {
                                    ProgressView()
                                        .controlSize(.small)
                                } else if let captchaData {
                                    captchaImageView(data: captchaData)
                                } else {
                                    Text("点击获取")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(theme.accent)
                                }
                            }
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("刷新图形验证码")
                    }
                }

                if !reports.isEmpty {
                    Button("收起登录") {
                        showLoginCard = false
                    }
                    .foregroundStyle(theme.muted)
                }
            } header: {
                Text("登录体测平台")
            } footer: {
                Text("需连接校园网")
            }
            .listRowBackground(theme.surface)

            Section {
                Button {
                    if container.tzcsClient.requiresCleartextLogin {
                        showCleartextConsentAlert = true
                    } else {
                        Task { await loginAndFetchReports(allowCleartextLogin: false) }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if isLoading {
                            ProgressView().controlSize(.small)
                        }
                        Text(isLoading ? "查询中…" : "登录并查询")
                            .font(.body.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(
                    isLoading
                        || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || password.isEmpty
                        || vercode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
            .listRowBackground(theme.surface)
        }
    }

    @ViewBuilder
    private func captchaImageView(data: Data) -> some View {
        #if canImport(UIKit)
            if let uiImage = UIImage(data: data) {
                Image(uiImage: uiImage)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .frame(width: 104, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: GokeRadius.xs, style: .continuous))
            } else {
                Text("加载失败")
                    .font(.caption2)
                    .foregroundStyle(theme.error)
            }
        #else
            Text("已获取")
                .font(.caption2)
                .foregroundStyle(theme.muted)
        #endif
    }

    private var summarySection: some View {
        Section {
            if reports.count > 1 {
                Picker(
                    "选择学年",
                    selection: Binding(
                        get: { activeReport?.year ?? reports[0].year },
                        set: { selectedYear = $0 }
                    )
                ) {
                    ForEach(reports, id: \.year) { report in
                        let yearText = String(report.year)
                        Text(
                            report.totalGrade.isEmpty
                                ? "\(yearText) 年"
                                : "\(yearText) 年 · \(report.totalGrade)"
                        )
                        .tag(report.year)
                    }
                }
            }

            // Physical Test Hero Summary
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .lastTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(activeReport.map { "\(String($0.year)) 年度总分" } ?? "体测总分")
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(theme.muted)
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(activeReport?.totalScore.isEmpty == false ? activeReport!.totalScore : "—")
                                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .animation(GokeMotion.snappy(reduceMotion: simplifyMotion), value: activeReport?.year)
                                .foregroundStyle(totalScoreColor(for: activeReport))
                            if let grade = activeReport?.totalGrade, !grade.isEmpty {
                                Text(grade)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(gradeColor(grade))
                            }
                        }
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 16) {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(summary.bestScore.map { String(format: "%.1f", $0) } ?? "—")
                                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .foregroundStyle(theme.ink)
                            Text("历史最高")
                                .font(.caption2)
                                .foregroundStyle(theme.muted)
                        }

                        VStack(alignment: .trailing, spacing: 2) {
                            Text("\(summary.recordedYearCount)/\(summary.yearCount) 年")
                                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .foregroundStyle(theme.ink)
                            Text("已记录")
                                .font(.caption2)
                                .foregroundStyle(theme.muted)
                        }
                    }
                }
            }
            .padding(.vertical, 4)

            Button("重新登录") {
                showLoginCard = true
                Task { await loadCaptcha() }
            }
        } footer: {
            if let ts = lastUpdatedMillis {
                Text("上次同步：\(CampusHelpers.formatTimestamp(ts))")
            }
        }
        .listRowBackground(theme.surface)
    }

    private func reportDetailsSection(_ report: TzcsYearReport) -> some View {
        Section("单项明细（\(report.items.count)）") {
            if report.items.isEmpty {
                ContentUnavailableView("本学年暂无单项记录", systemImage: "figure.run")
                    .listRowBackground(Color.clear)
            } else {
                ForEach(Array(report.items.enumerated()), id: \.offset) { _, item in
                    VStack(alignment: .leading, spacing: GokeSpacing.xs) {
                        LabeledContent {
                            HStack(spacing: GokeSpacing.xs) {
                                if !item.itemScore.isEmpty {
                                    Text(item.itemScore)
                                        .font(.headline)
                                        .monospacedDigit()
                                        .foregroundStyle(theme.ink)
                                }
                                if !item.grade.isEmpty {
                                    Text(item.grade)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(gradeColor(item.grade))
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .font(.body)
                                    .foregroundStyle(theme.ink)
                                HStack(spacing: GokeSpacing.sm) {
                                    if !item.rawValue.isEmpty {
                                        Text("成绩 \(Self.formatRawValue(item.rawValue))")
                                            .monospacedDigit()
                                    }
                                    if let weighted = item.weightedScore {
                                        Text("加权 \(String(format: "%.1f", weighted))")
                                            .monospacedDigit()
                                    }
                                    if let bonus = item.bonusScore, bonus > 0 {
                                        Text("附加 +\(String(format: "%.1f", bonus))")
                                            .monospacedDigit()
                                            .foregroundStyle(theme.success)
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(theme.muted)
                            }
                        }

                        if let score = Double(item.itemScore.trimmingCharacters(in: .whitespacesAndNewlines)) {
                            ProgressView(value: min(max(score, 0), 100), total: 100)
                                .tint(progressTint(for: item.grade))
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .listRowBackground(theme.surface)
    }

    private func totalScoreColor(for report: TzcsYearReport?) -> Color {
        guard let report else { return theme.accent }
        let trimmedScore = report.totalScore.trimmingCharacters(in: .whitespacesAndNewlines)
        if report.totalGrade.contains("不及格") {
            return theme.error
        }
        if let numeric = Double(trimmedScore), numeric < 60.0 {
            return theme.error
        }
        if report.totalGrade.contains("优") {
            return theme.success
        }
        return theme.accent
    }

    private static func formatRawValue(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("分.秒") else { return trimmed }
        let numericPart =
            trimmed
            .replacingOccurrences(of: "分.秒", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = numericPart.split(separator: ".", maxSplits: 1)
        if parts.count == 2,
            let mins = Int(parts[0]),
            let secs = Int(parts[1])
        {
            return String(format: "%d分%02d秒", mins, secs)
        }
        return trimmed
    }

    private func gradeColor(_ grade: String) -> Color {
        if grade.contains("优") { return theme.success }
        if grade.contains("良") { return theme.accent }
        if grade.contains("不及格") { return theme.error }
        return theme.secondary
    }

    private func progressTint(for grade: String) -> Color {
        if grade.contains("优") { return theme.success }
        if grade.contains("不及格") { return theme.error }
        return theme.accent
    }

    // MARK: - Networking & Persistence

    private func loadCachedReports() {
        let defaults = container.appGroup.userDefaults
        if let data = defaults.data(forKey: CampusStorageKeys.tzcsCache),
            let decoded = try? MintJSON.makeDecoder().decode([TzcsYearReport].self, from: data)
        {
            reports = decoded
            selectedYear = TzcsParse.summarizeReports(decoded).latestReport?.year
        }
        lastUpdatedMillis = defaults.object(forKey: CampusStorageKeys.tzcsUpdatedAt) as? Int64
    }

    private func saveReportsCache(_ list: [TzcsYearReport]) {
        let defaults = container.appGroup.userDefaults
        if let data = try? MintJSON.makeEncoder().encode(list) {
            defaults.set(data, forKey: CampusStorageKeys.tzcsCache)
        }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        defaults.set(now, forKey: CampusStorageKeys.tzcsUpdatedAt)
        lastUpdatedMillis = now
    }

    private func loadSavedCredentials() async {
        if let acc = (try? await container.keychain.get(.jxfwAccount)) ?? nil {
            username = acc
        }
        if let pwd = (try? await container.keychain.get(.tzcsPassword)) ?? nil {
            password = pwd
        }
        if let rawCookies = (try? await container.keychain.get(CampusStorageKeys.tzcsCookiesKey)) ?? nil,
            !rawCookies.isEmpty
        {
            _ = await container.tzcsClient.importCookies(rawCookies)
        }
    }

    private func loadCaptcha(clearError: Bool = true) async {
        isFetchingCaptcha = true
        if clearError {
            bannerError = nil
        }
        defer { isFetchingCaptcha = false }
        do {
            captchaData = try await container.tzcsClient.fetchCaptchaChallenge()
            vercode = ""
        } catch {
            if bannerError == nil {
                bannerError = GokeErrorMapper.map(error, fallback: "获取体测验证码失败，请稍后重试")
            }
        }
    }

    private func refreshUsingSessionOrPrompt() async {
        isLoading = true
        bannerError = nil
        defer { isLoading = false }
        do {
            let fetched = try await container.tzcsClient.fetchAllReports()
            applyFetchedReports(fetched)
            showLoginCard = false
            GokeFeedback.play(.success)
            actions.showToast(message: "体测成绩已刷新")
        } catch {
            showLoginCard = true
            bannerError = GokeErrorMapper.map(error, fallback: "刷新体测成绩失败，请稍后重试")
            await loadCaptcha(clearError: false)
        }
    }

    private func loginAndFetchReports(allowCleartextLogin: Bool = false) async {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = vercode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, !password.isEmpty, !code.isEmpty else { return }

        isLoading = true
        bannerError = nil
        defer { isLoading = false }

        do {
            try await container.tzcsClient.login(
                username: user,
                password: password,
                vercode: code,
                allowCleartextLogin: allowCleartextLogin
            )
            try? await container.keychain.set(user, for: .jxfwAccount)
            try? await container.keychain.set(password, for: .tzcsPassword)
            let exportedCookies = await container.tzcsClient.exportCookies()
            try? await container.keychain.set(exportedCookies, for: CampusStorageKeys.tzcsCookiesKey)

            let fetched = try await container.tzcsClient.fetchAllReports()
            applyFetchedReports(fetched)
            showLoginCard = false
            GokeFeedback.play(.success)
            actions.showToast(message: "已获取 \(fetched.count) 个学年体测报告")
        } catch {
            bannerError = GokeErrorMapper.map(error, fallback: "登录体测系统失败，请稍后重试")
            if let tzErr = error as? TzcsError, tzErr.kind == .captcha {
                await loadCaptcha(clearError: false)
            }
        }
    }

    private func applyFetchedReports(_ incoming: [TzcsYearReport]) {
        let merged = TzcsParse.mergeReports(existing: reports, incoming: incoming)
        let filtered = TzcsParse.filterApplicableItems(merged)
        reports = filtered
        if selectedYear == nil || !filtered.contains(where: { $0.year == selectedYear }) {
            selectedYear = TzcsParse.summarizeReports(filtered).latestReport?.year
        }
        saveReportsCache(filtered)
    }
}

// MARK: - 4. EmptyClassroomsView (GDUT jwcwx Empty Classroom Finder)

public struct EmptyClassroomsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var username: String = ""
    @State private var password: String = ""
    @State private var hasSavedCredentials: Bool = false
    @State private var isAuthenticated: Bool = false
    @State private var showLoginSheet: Bool = false

    @State private var buildings: [ClassroomBuilding] = []
    @State private var selectedCampus: String = ""
    @State private var selectedBuildingCode: String = ""
    @State private var selectedDate: LocalDate = .today()
    @State private var selectedPeriods: Set<Int> = []
    @State private var searchQuery: String = ""

    @State private var rooms: [ClassroomRoom] = []
    @State private var occupancy: [ClassroomOccupancy] = []
    @State private var hasLoadedOccupancy: Bool = false
    @State private var loadedBuildingName: String = ""
    @State private var loadedDate: LocalDate = .today()
    @State private var loadGeneration: Int = 0
    @State private var inspectedRoom: ClassroomRoom?

    private enum CaptchaContinuation {
        case signIn
        case loadBuildings
        case loadRooms
    }

    @State private var isLoadingAuth: Bool = false
    @State private var isLoadingRooms: Bool = false
    @State private var bannerError: MappedGokeError?
    @State private var captchaChallenge: JxfwSliderChallenge?
    @State private var captchaContinuation: CaptchaContinuation?
    @State private var showCaptchaSheet: Bool = false
    @State private var showRootCaptchaSheet: Bool = false

    @State private var dragAnchorPeriod: Int?
    @State private var dragSelectMode: Bool = true
    @State private var dragLastPeriod: Int?
    @State private var dragStarted: Bool = false
    @State private var dragAborted: Bool = false
    @State private var dragPreviewPeriods: Set<Int>?

    private struct QueryKey: Equatable {
        let isAuthenticated: Bool
        let buildingCode: String
        let date: LocalDate
    }

    public init() {}

    private var campuses: [String] {
        let sorted = ClassroomPickerLogic.sortedCampuses(buildings)
        if !sorted.isEmpty { return sorted }
        return buildings.isEmpty ? [] : ["默认校区"]
    }

    private var campusBuildings: [ClassroomBuilding] {
        let scoped: [ClassroomBuilding]
        if selectedCampus.isEmpty {
            scoped = buildings
        } else {
            scoped = buildings.filter { ($0.campusName.isEmpty ? "默认校区" : $0.campusName) == selectedCampus }
        }
        return ClassroomPickerLogic.sortBuildings(scoped)
    }

    private var selectedBuildingName: String {
        buildings.first(where: { $0.code == selectedBuildingCode })?.name ?? "教学楼"
    }

    private var occupiedByRoom: [String: [ClassroomOccupancy]] {
        var map: [String: [ClassroomOccupancy]] = [:]
        for item in occupancy {
            if !item.roomCode.isEmpty {
                map[item.roomCode, default: []].append(item)
            }
            if !item.roomName.isEmpty && item.roomName != item.roomCode {
                map[item.roomName, default: []].append(item)
            }
        }
        return map
    }

    private func occupiedPeriods(for room: ClassroomRoom) -> Set<Int> {
        let items = occupiedByRoom[room.code] ?? occupiedByRoom[room.name] ?? []
        var out = Set<Int>()
        for item in items {
            out.formUnion(item.periods)
        }
        return out
    }

    private var filteredRooms: [ClassroomRoom] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filterByPeriods = hasLoadedOccupancy && !selectedPeriods.isEmpty
        let matched = rooms.filter { room in
            if !q.isEmpty && !room.name.localizedCaseInsensitiveContains(q) { return false }
            if filterByPeriods
                && !ClassroomPickerLogic.isRoomFree(
                    occupiedPeriods: occupiedPeriods(for: room),
                    targetPeriods: selectedPeriods
                )
            {
                return false
            }
            return true
        }
        return ClassroomPickerLogic.sortRooms(matched)
    }

    private struct RoomGroup: Identifiable {
        let title: String
        let rooms: [ClassroomRoom]
        var id: String { title }
    }

    private var displayedBuildingName: String {
        loadedBuildingName.isEmpty ? selectedBuildingName : loadedBuildingName
    }

    private var groupedRooms: [RoomGroup] {
        guard !filteredRooms.isEmpty else { return [] }
        let prefixes = filteredRooms.compactMap { room -> String? in
            let parts = room.name.split(separator: "-", maxSplits: 1)
            return parts.count == 2 ? String(parts[0]) : nil
        }
        let distinctPrefixes = Set(prefixes)
        if distinctPrefixes.count > 1 {
            var order: [String] = []
            var buckets: [String: [ClassroomRoom]] = [:]
            for room in filteredRooms {
                let parts = room.name.split(separator: "-", maxSplits: 1)
                let key = parts.count == 2 ? String(parts[0]) : displayedBuildingName
                if buckets[key] == nil {
                    order.append(key)
                }
                buckets[key, default: []].append(room)
            }
            return order.map { RoomGroup(title: $0, rooms: buckets[$0] ?? []) }
        }
        return [RoomGroup(title: displayedBuildingName, rooms: filteredRooms)]
    }

    public var body: some View {
        List {
            if !container.jwcwxClient.isSupported {
                Section {
                    Label {
                        Text("当前版本暂不支持教务在线同步，仅支持界面预览；请使用官方安装包")
                            .font(.subheadline)
                            .foregroundStyle(theme.ink)
                    } icon: {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(theme.accent)
                    }
                }
                .listRowBackground(theme.surface)
            }

            if let bannerError {
                let canRetry = isAuthenticated && !selectedBuildingCode.isEmpty
                GokeErrorBannerSection(
                    message: bannerError.message,
                    retryTitle: "重试",
                    onRetry: canRetry ? { Task { await loadRoomsAndOccupancy() } } : nil,
                    retryDisabled: isLoadingRooms || isLoadingAuth,
                    secondaryTitle: "重新登录",
                    onSecondaryAction: {
                        showLoginSheet = true
                    },
                    suggestsPortalSelfCheck: bannerError.suggestsPortalSelfCheck,
                    diagnosticSource: "Jwcwx",
                    diagnosticDetail: bannerError.diagnosticDetail
                )
            }

            if !isAuthenticated && buildings.isEmpty {
                casLoginSection
            } else {
                queryFilterSection
                roomsResultSections
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .gokeRootScreen(background: .grouped)
        .scrollDismissesKeyboard(.interactively)
        .gokeKeyboardDoneToolbar()
        .searchable(text: $searchQuery, prompt: "搜索教室号")
        .refreshable {
            if isAuthenticated && !selectedBuildingCode.isEmpty {
                await loadRoomsAndOccupancy()
            }
        }
        .gokeDetailScreen(title: "空教室")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showLoginSheet = true
                } label: {
                    Image(systemName: "person.crop.circle")
                }
                .accessibilityLabel("教务账号")

                if isAuthenticated {
                    Button {
                        Task { await loadRoomsAndOccupancy() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .gokeSpinningSymbol(isActive: isLoadingRooms)
                    }
                    .disabled(isLoadingRooms || selectedBuildingCode.isEmpty)
                    .accessibilityLabel(isLoadingRooms ? "正在刷新教室状态" : "刷新教室状态")
                }
            }
        }
        .sheet(isPresented: $showLoginSheet) {
            casLoginSheet
                .gokeSheet(detents: [.medium, .large])
        }
        .sheet(isPresented: $showRootCaptchaSheet) {
            if let challenge = captchaChallenge {
                sliderCaptchaSheet(challenge: challenge)
                    .gokeSheet(detents: [.medium, .large])
            }
        }
        .sheet(
            item: Binding(
                get: { inspectedRoom.map(InspectedRoomItem.init) },
                set: { inspectedRoom = $0?.room }
            )
        ) { item in
            roomDetailSheet(room: item.room)
                .gokeSheet(detents: [.medium, .large])
        }
        .task {
            await bootstrapClassrooms()
        }
        .task(id: QueryKey(isAuthenticated: isAuthenticated, buildingCode: selectedBuildingCode, date: selectedDate)) {
            guard isAuthenticated, !selectedBuildingCode.isEmpty else { return }
            await loadRoomsAndOccupancy()
        }
    }

    private struct InspectedRoomItem: Identifiable {
        let room: ClassroomRoom
        var id: String { room.code }
    }

    private var casLoginSheet: some View {
        NavigationStack {
            Form {
                if let bannerError {
                    GokeErrorBannerSection(
                        message: bannerError.message,
                        suggestsPortalSelfCheck: bannerError.suggestsPortalSelfCheck,
                        diagnosticSource: "Jwcwx",
                        diagnosticDetail: bannerError.diagnosticDetail
                    )
                }
                casLoginSection
            }
            .scrollContentBackground(.hidden)
            .gokeRootScreen(background: .grouped)
            .scrollDismissesKeyboard(.interactively)
            .gokeKeyboardDoneToolbar()
            .navigationTitle("登录教务")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showLoginSheet = false }
                }
            }
        }
        .tint(theme.accent)
        .sheet(isPresented: $showCaptchaSheet) {
            if let challenge = captchaChallenge {
                sliderCaptchaSheet(challenge: challenge)
                    .gokeSheet(detents: [.medium, .large])
            }
        }
    }

    private var casLoginSection: some View {
        Section("教务账号") {
            LabeledContent("学号") {
                TextField("请输入学号", text: $username)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .textContentType(.username)
                    .foregroundStyle(theme.ink)
            }

            LabeledContent("密码") {
                SecureField("请输入密码", text: $password)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.password)
                    .foregroundStyle(theme.ink)
            }

            Button {
                Task { await signInAndLoadBuildings() }
            } label: {
                HStack {
                    Text(isLoadingAuth ? "登录中…" : "登录")
                        .font(.body.weight(.semibold))
                    Spacer()
                    if isLoadingAuth {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(
                isLoadingAuth
                    || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || password.isEmpty
            )
        }
        .listRowBackground(theme.surface)
    }

    private var queryFilterSection: some View {
        Section("查询条件") {
            if campuses.count > 1 {
                Picker(
                    "校区",
                    selection: Binding(
                        get: { selectedCampus },
                        set: { newCampus in
                            selectedCampus = newCampus
                            if let first = campusBuildings.first {
                                selectedBuildingCode = first.code
                            }
                        }
                    )
                ) {
                    ForEach(campuses, id: \.self) { campus in
                        Text(campus).tag(campus)
                    }
                }
            }

            if !campusBuildings.isEmpty {
                GokeInlineFilterStrip(
                    items: campusBuildings.map { GokeInlineFilterItem(id: $0.code, title: $0.name) },
                    selectedID: selectedBuildingCode
                ) { buildingCode in
                    selectedBuildingCode = buildingCode
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            }

            DatePicker(
                "日期",
                selection: Binding(
                    get: { selectedDate.atStartOfDay().toDate() },
                    set: { newDate in
                        selectedDate = LocalDateTime.fromDate(newDate).date
                    }
                ),
                displayedComponents: .date
            )

            periodSelectorStrip
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
        }
        .listRowBackground(theme.surface)
    }

    private var periodSelectorStrip: some View {
        let gap: CGFloat = 2
        let groupGap: CGFloat = 6
        let displaySelected = dragPreviewPeriods ?? selectedPeriods

        return GeometryReader { geo in
            HStack(spacing: 0) {
                ForEach(1...12, id: \.self) { p in
                    let isSelected = displaySelected.contains(p)
                    Text("\(p)")
                        .font(GokeTypography.labelSmall)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(isSelected ? theme.onAccent : theme.muted)
                        .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28)
                        .background(
                            isSelected ? theme.accent : theme.surfaceHighest,
                            in: RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous)
                        )
                        .accessibilityAddTraits(isSelected ? .isSelected : [])

                    if p == 4 || p == 9 {
                        Spacer().frame(width: groupGap)
                    } else if p < 12 {
                        Spacer().frame(width: gap)
                    }
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        let width = Double(geo.size.width)
                        guard width > 0 else { return }
                        if dragAborted { return }

                        if dragAnchorPeriod == nil {
                            let anchor = ClassroomPickerLogic.periodIndexAtX(
                                Double(value.startLocation.x),
                                width: width,
                                gap: Double(gap),
                                groupGap: Double(groupGap)
                            )
                            let selectMode = !selectedPeriods.contains(anchor)
                            dragAnchorPeriod = anchor
                            dragSelectMode = selectMode
                            dragLastPeriod = anchor
                            dragStarted = false
                            dragPreviewPeriods = ClassroomPickerLogic.applyPeriodDrag(
                                baseSelected: selectedPeriods,
                                anchorPeriod: anchor,
                                currentPeriod: anchor,
                                selectMode: selectMode
                            )
                            return
                        }

                        let dx = value.translation.width
                        let dy = value.translation.height
                        if !dragStarted && abs(dy) > 12 && abs(dy) > abs(dx) {
                            dragAborted = true
                            dragPreviewPeriods = nil
                            return
                        }
                        if !dragStarted && abs(dx) > 6 {
                            dragStarted = true
                        }
                        guard let anchor = dragAnchorPeriod else { return }
                        let current = ClassroomPickerLogic.periodIndexAtX(
                            Double(value.location.x),
                            width: width,
                            gap: Double(gap),
                            groupGap: Double(groupGap)
                        )
                        if current != dragLastPeriod {
                            dragLastPeriod = current
                            dragStarted = true
                            GokeFeedback.play(.softTick)
                            dragPreviewPeriods = ClassroomPickerLogic.applyPeriodDrag(
                                baseSelected: selectedPeriods,
                                anchorPeriod: anchor,
                                currentPeriod: current,
                                selectMode: dragSelectMode
                            )
                        }
                    }
                    .onEnded { _ in
                        if !dragAborted, let preview = dragPreviewPeriods {
                            selectedPeriods = preview
                        }
                        dragAnchorPeriod = nil
                        dragLastPeriod = nil
                        dragStarted = false
                        dragAborted = false
                        dragPreviewPeriods = nil
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(periodStripAccessibilityLabel(displaySelected))
        }
        .frame(height: 28)
    }

    private func periodStripAccessibilityLabel(_ periods: Set<Int>) -> String {
        if periods.isEmpty {
            return "节次筛选：全天，点按或拖动选择节次"
        }
        return "节次筛选：第 \(ClassroomPickerLogic.formatPeriodSpans(periods)) 节，点按或拖动调整"
    }

    private func statusBadgeColors(status: ClassroomStatus, freeRatio: Double) -> (bg: Color, fg: Color) {
        switch status {
        case .unknown:
            return (theme.surfaceHighest, theme.muted)
        case .fullFree:
            return (theme.accentContainer, theme.onAccentContainer)
        case .fullOccupied:
            return (theme.errorContainer, theme.onErrorContainer)
        case .partialFree:
            let clamped = min(1.0, max(0.0, freeRatio))
            let tintOpacity = 0.08 + clamped * 0.14
            return (theme.accent.opacity(tintOpacity), clamped >= 0.4 ? theme.onAccentContainer : theme.ink)
        }
    }

    @ViewBuilder
    private var roomsResultSections: some View {
        if isLoadingRooms && rooms.isEmpty {
            Section {
                HStack(spacing: GokeSpacing.md) {
                    ProgressView()
                        .controlSize(.small)
                    Text("查询中…")
                        .font(.subheadline)
                        .foregroundStyle(theme.muted)
                }
            }
            .listRowBackground(theme.surface)
        } else if filteredRooms.isEmpty {
            let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            Section {
                if !trimmedQuery.isEmpty {
                    ContentUnavailableView(
                        "未找到「\(trimmedQuery)」",
                        systemImage: "magnifyingglass"
                    )
                } else if !rooms.isEmpty && hasLoadedOccupancy && !selectedPeriods.isEmpty {
                    ContentUnavailableView {
                        Label("所选节次暂无空闲教室", systemImage: "building.2")
                    } description: {
                        Text("第 \(ClassroomPickerLogic.formatPeriodSpans(selectedPeriods)) 节所有教室均有占用")
                    } actions: {
                        Button("清空节次") {
                            selectedPeriods = []
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    ContentUnavailableView(
                        "暂无教室数据",
                        systemImage: "building.2",
                        description: Text("切换教学楼或下拉刷新试试")
                    )
                }
            }
            .listRowBackground(Color.clear)
        } else {
            let isPeriodScoped = !selectedPeriods.isEmpty
            ForEach(groupedRooms) { group in
                Section {
                    ForEach(group.rooms, id: \.code) { room in
                        let occupied = occupiedPeriods(for: room)
                        let status = ClassroomPickerLogic.roomStatus(
                            occupiedPeriods: occupied,
                            targetPeriods: selectedPeriods,
                            hasOccupancyData: hasLoadedOccupancy
                        )
                        let ratio = ClassroomPickerLogic.freeRatio(
                            occupiedPeriods: occupied,
                            targetPeriods: selectedPeriods,
                            hasOccupancyData: hasLoadedOccupancy
                        )
                        let badgeColors = statusBadgeColors(status: status, freeRatio: ratio)

                        Button {
                            inspectedRoom = room
                        } label: {
                            VStack(alignment: .leading, spacing: GokeSpacing.sm) {
                                HStack {
                                    Text(room.name)
                                        .font(.headline)
                                        .monospacedDigit()
                                        .foregroundStyle(theme.ink)
                                    if let cap = room.capacity {
                                        Text("\(cap) 座")
                                            .font(.caption)
                                            .monospacedDigit()
                                            .foregroundStyle(theme.muted)
                                    }
                                    Spacer()
                                    Text(status.badgeLabel(isPeriodScoped: isPeriodScoped))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(badgeColors.fg)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(badgeColors.bg, in: Capsule())
                                }

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 0) {
                                        ForEach(1...12, id: \.self) { p in
                                            let isOcc = occupied.contains(p)
                                            let isTargeted = selectedPeriods.contains(p)
                                            let fillColor: Color = {
                                                guard hasLoadedOccupancy else {
                                                    return theme.surfaceHighest
                                                }
                                                return isOcc
                                                    ? theme.outline.opacity(0.35)
                                                    : theme.accent.opacity(isTargeted ? 0.85 : 0.3)
                                            }()
                                            let borderColor: Color =
                                                (hasLoadedOccupancy && isOcc) ? theme.error : theme.accent

                                            RoundedRectangle(cornerRadius: GokeRadius.xs, style: .continuous)
                                                .fill(fillColor)
                                                .frame(height: 8)
                                                .overlay {
                                                    if isTargeted {
                                                        RoundedRectangle(
                                                            cornerRadius: GokeRadius.xs, style: .continuous
                                                        )
                                                        .strokeBorder(borderColor, lineWidth: 1)
                                                    }
                                                }

                                            if p == 4 || p == 9 {
                                                Spacer().frame(width: 6)
                                            } else if p < 12 {
                                                Spacer().frame(width: 2)
                                            }
                                        }
                                    }
                                    HStack {
                                        Text("1–4")
                                        Spacer()
                                        Text("5–9")
                                        Spacer()
                                        Text("10–12")
                                    }
                                    .font(GokeTypography.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(theme.muted)
                                }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(periodBarAccessibilityLabel(occupied: occupied))
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .foregroundStyle(theme.ink)
                    }
                } header: {
                    Text("\(group.title) · \(loadedDate.description)（\(group.rooms.count)）")
                } footer: {
                    Text("绿色/主题色表示空闲，灰色表示已占用；所选节次以描边标示（占用为红色）")
                }
                .listRowBackground(theme.surface)
            }
        }
    }

    private func roomDetailSheet(room: ClassroomRoom) -> some View {
        let items = (occupiedByRoom[room.code] ?? occupiedByRoom[room.name] ?? [])
            .sorted { ($0.periods.first ?? 0) < ($1.periods.first ?? 0) }
        return NavigationStack {
            List {
                if items.isEmpty {
                    Section {
                        ContentUnavailableView("全天空闲", systemImage: "checkmark.circle")
                    }
                    .listRowBackground(Color.clear)
                } else {
                    Section("\(loadedDate.description) 占用记录") {
                        ForEach(items, id: \.id) { occ in
                            VStack(alignment: .leading, spacing: GokeSpacing.xs) {
                                HStack {
                                    Text(occ.courseName.isEmpty ? occupancyTypeLabel(occ.type) : occ.courseName)
                                        .font(.headline)
                                        .foregroundStyle(theme.ink)
                                    Spacer()
                                    Text(occupancyTypeLabel(occ.type))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(occ.type == .EXAM ? theme.error : theme.secondary)
                                }
                                Text("节次：第 \(occ.periods.map(String.init).joined(separator: ", ")) 节")
                                    .font(.subheadline)
                                    .monospacedDigit()
                                    .foregroundStyle(theme.accent)
                                if !occ.teacher.isEmpty {
                                    Text("教师：\(occ.teacher)")
                                        .font(.footnote)
                                        .foregroundStyle(theme.muted)
                                }
                                if !occ.className.isEmpty {
                                    Text("班级：\(occ.className)")
                                        .font(.footnote)
                                        .foregroundStyle(theme.muted)
                                }
                                if !occ.note.isEmpty {
                                    Text(occ.note)
                                        .font(.caption)
                                        .foregroundStyle(theme.muted)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .listRowBackground(theme.surface)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .gokeRootScreen(background: .grouped)
            .navigationTitle(room.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { inspectedRoom = nil }
                }
            }
        }
        .tint(theme.accent)
    }

    private func periodBarAccessibilityLabel(occupied: Set<Int>) -> String {
        if !hasLoadedOccupancy {
            return "暂未获取占用数据"
        }
        let occupiedSorted = occupied.filter { $0 >= 1 && $0 <= 12 }.sorted()
        if occupiedSorted.isEmpty {
            return "全天 1 至 12 节全部空闲"
        }
        let freeSorted = (1...12).filter { !occupied.contains($0) }
        let occDesc = occupiedSorted.map(String.init).joined(separator: "、")
        if freeSorted.isEmpty {
            return "全天均被占用，占用节次：第 \(occDesc) 节"
        }
        let freeDesc = freeSorted.map(String.init).joined(separator: "、")
        return "空闲节次：第 \(freeDesc) 节；已占用节次：第 \(occDesc) 节"
    }

    private func occupancyTypeLabel(_ type: OccupancyType) -> String {
        switch type {
        case .COURSE: "排课"
        case .BORROWED: "借用"
        case .LOCKED: "锁定"
        case .EXAM: "考试"
        case .OTHER: "占用"
        }
    }

    // MARK: - Networking

    private func bootstrapClassrooms() async {
        if let acc = (try? await container.keychain.get(.jxfwAccount)) ?? nil {
            username = acc
        }
        if let pwd = (try? await container.keychain.get(.jxfwPassword)) ?? nil {
            password = pwd
        }
        hasSavedCredentials = !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
        let alreadyAuthed = await container.jwcwxClient.isAuthenticated
        isAuthenticated = alreadyAuthed
        if alreadyAuthed {
            await loadBuildings()
        } else if hasSavedCredentials {
            await signInAndLoadBuildings()
        }
    }

    private func signInAndLoadBuildings(retryLeft: Int = 1) async {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, !password.isEmpty else { return }
        isLoadingAuth = true
        bannerError = nil
        defer { isLoadingAuth = false }

        do {
            try await container.jwcwxClient.login(username: user, password: password)
            // Persist credentials to Keychain ONLY after authentication succeeds.
            try? await container.keychain.set(user, for: .jxfwAccount)
            try? await container.keychain.set(password, for: .jxfwPassword)
            hasSavedCredentials = true
            isAuthenticated = true
            showLoginSheet = false
            await loadBuildings()
            if !selectedBuildingCode.isEmpty {
                await loadRoomsAndOccupancy()
            }
        } catch let err as JxfwError where err.kind == .captcha && retryLeft > 0 {
            await presentCaptchaForRetry(
                continuation: .signIn,
                retryLeft: retryLeft - 1,
                fallbackError: err,
                errorSource: "Jwcwx.login"
            )
        } catch {
            bannerError = GokeErrorMapper.map(error, fallback: "登录空教室查询失败，请稍后重试")
            if CampusHelpers.isUnexpectedJxfwError(error) {
                container.recordError(source: "Jwcwx.login", error: error)
            }
        }
    }

    private func reloginSilentlyIfPossible() async throws -> Bool {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, !password.isEmpty else { return false }
        do {
            try await container.jwcwxClient.login(username: user, password: password)
            isAuthenticated = true
            return true
        } catch let err as JxfwError where err.kind == .captcha {
            isAuthenticated = false
            throw err
        } catch {
            isAuthenticated = false
            return false
        }
    }

    private func loadBuildings(retryLeft: Int = 1) async {
        isLoadingAuth = true
        bannerError = nil
        defer { isLoadingAuth = false }
        do {
            let list: [ClassroomBuilding]
            do {
                list = try await container.jwcwxClient.fetchBuildings()
            } catch let err as JxfwError where err.kind == .session {
                if try await reloginSilentlyIfPossible() {
                    list = try await container.jwcwxClient.fetchBuildings()
                } else {
                    throw err
                }
            }
            buildings = list
            if selectedCampus.isEmpty {
                selectedCampus = campuses.first ?? ""
            }
            if selectedBuildingCode.isEmpty, let first = campusBuildings.first ?? list.first {
                selectedBuildingCode = first.code
            }
        } catch let err as JxfwError where err.kind == .captcha && retryLeft > 0 {
            await presentCaptchaForRetry(
                continuation: .loadBuildings,
                retryLeft: retryLeft - 1,
                fallbackError: err,
                errorSource: "Jwcwx.buildings"
            )
        } catch {
            if let err = error as? JxfwError, err.kind == .session {
                isAuthenticated = false
            }
            bannerError = GokeErrorMapper.map(error, fallback: "加载教学楼列表失败，请稍后重试")
            if CampusHelpers.isUnexpectedJxfwError(error) {
                container.recordError(source: "Jwcwx.buildings", error: error)
            }
        }
    }

    private func loadRoomsAndOccupancy(retryLeft: Int = 1) async {
        guard !selectedBuildingCode.isEmpty else { return }
        loadGeneration += 1
        let gen = loadGeneration
        isLoadingRooms = true
        bannerError = nil
        defer {
            if gen == loadGeneration {
                isLoadingRooms = false
            }
        }

        let code = selectedBuildingCode
        let buildingName = buildings.first(where: { $0.code == code })?.name ?? "教学楼"
        let date = selectedDate
        let client = container.jwcwxClient
        do {
            let (r, o): ([ClassroomRoom], [ClassroomOccupancy])
            do {
                async let fetchedRooms = client.fetchRooms(buildingCode: code)
                async let fetchedOcc = client.fetchOccupancy(buildingCode: code, date: date)
                (r, o) = try await (fetchedRooms, fetchedOcc)
            } catch let err as JxfwError where err.kind == .session {
                if try await reloginSilentlyIfPossible() {
                    async let retryRooms = client.fetchRooms(buildingCode: code)
                    async let retryOcc = client.fetchOccupancy(buildingCode: code, date: date)
                    (r, o) = try await (retryRooms, retryOcc)
                } else {
                    throw err
                }
            }
            guard gen == loadGeneration else { return }
            rooms = r
            occupancy = o
            hasLoadedOccupancy = true
            loadedBuildingName = buildingName
            loadedDate = date
            GokeFeedback.play(.success)
        } catch let err as JxfwError where err.kind == .captcha && retryLeft > 0 {
            guard gen == loadGeneration else { return }
            await presentCaptchaForRetry(
                continuation: .loadRooms,
                retryLeft: retryLeft - 1,
                fallbackError: err,
                errorSource: "Jwcwx.rooms"
            )
        } catch {
            guard gen == loadGeneration else { return }
            hasLoadedOccupancy = false
            if let err = error as? JxfwError, err.kind == .session {
                isAuthenticated = false
            }
            bannerError = GokeErrorMapper.map(error, fallback: "加载空教室数据失败，请稍后重试")
            if CampusHelpers.isUnexpectedJxfwError(error) {
                container.recordError(source: "Jwcwx.rooms", error: error)
            }
        }
    }

    private func presentCaptchaForRetry(
        continuation: CaptchaContinuation,
        retryLeft: Int,
        fallbackError: Error,
        errorSource: String
    ) async {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, !password.isEmpty else {
            bannerError = GokeErrorMapper.map(fallbackError, fallback: fallbackMessage(for: continuation))
            return
        }
        do {
            if let challenge = try await container.jwcwxClient.prepareLoginCaptcha(username: user) {
                captchaContinuation = continuation
                presentCaptcha(challenge)
                return
            }
            await retryDirectlyAfterNilCaptcha(continuation, retryLeft: retryLeft)
        } catch {
            bannerError = GokeErrorMapper.map(error, fallback: "准备登录验证失败，请稍后重试")
            if CampusHelpers.isUnexpectedJxfwError(error) {
                container.recordError(source: errorSource, error: error)
            }
        }
    }

    /// 登录面板仍打开时用内嵌 sheet，否则用空教室页根级 sheet，避免同时呈现两个 sheet。
    private func presentCaptcha(_ challenge: JxfwSliderChallenge) {
        captchaChallenge = challenge
        if showLoginSheet {
            showCaptchaSheet = true
        } else {
            showRootCaptchaSheet = true
        }
    }

    private func retryDirectlyAfterNilCaptcha(_ continuation: CaptchaContinuation, retryLeft: Int) async {
        switch continuation {
        case .signIn:
            await signInAndLoadBuildings(retryLeft: retryLeft)
        case .loadBuildings:
            await loadBuildings(retryLeft: retryLeft)
        case .loadRooms:
            await loadRoomsAndOccupancy(retryLeft: retryLeft)
        }
    }

    private func continueAfterCaptcha(_ continuation: CaptchaContinuation) async {
        switch continuation {
        case .signIn:
            await signInAndLoadBuildings(retryLeft: 0)
        case .loadBuildings:
            let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !user.isEmpty, !password.isEmpty else { return }
            isLoadingAuth = true
            bannerError = nil
            do {
                // 复用 prepareLoginCaptcha 准备好的会话，故不再 resetSession。
                try await container.jwcwxClient.login(username: user, password: password)
                isAuthenticated = true
            } catch {
                isLoadingAuth = false
                bannerError = GokeErrorMapper.map(error, fallback: "加载教学楼列表失败，请稍后重试")
                if CampusHelpers.isUnexpectedJxfwError(error) {
                    container.recordError(source: "Jwcwx.buildings", error: error)
                }
                return
            }
            isLoadingAuth = false
            await loadBuildings(retryLeft: 0)
        case .loadRooms:
            let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !user.isEmpty, !password.isEmpty else { return }
            isLoadingRooms = true
            bannerError = nil
            do {
                // 复用 prepareLoginCaptcha 准备好的会话，故不再 resetSession。
                try await container.jwcwxClient.login(username: user, password: password)
                isAuthenticated = true
            } catch {
                isLoadingRooms = false
                bannerError = GokeErrorMapper.map(error, fallback: "加载空教室数据失败，请稍后重试")
                if CampusHelpers.isUnexpectedJxfwError(error) {
                    container.recordError(source: "Jwcwx.rooms", error: error)
                }
                return
            }
            isLoadingRooms = false
            await loadRoomsAndOccupancy(retryLeft: 0)
        }
    }

    private func fallbackMessage(for continuation: CaptchaContinuation) -> String {
        switch continuation {
        case .signIn: "登录空教室查询失败，请稍后重试"
        case .loadBuildings: "加载教学楼列表失败，请稍后重试"
        case .loadRooms: "加载空教室数据失败，请稍后重试"
        }
    }

    @ViewBuilder
    private func sliderCaptchaSheet(challenge: JxfwSliderChallenge) -> some View {
        let client = container.jwcwxClient
        let loginUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        SliderCaptchaSheet(
            challenge: challenge,
            onVerify: { canvasLength, moveLength, tracks in
                try await client.verifyLoginCaptcha(
                    canvasLength: canvasLength,
                    moveLength: moveLength,
                    tracks: tracks
                )
            },
            onReload: { try await client.prepareLoginCaptcha(username: loginUser) },
            onSolved: {
                showCaptchaSheet = false
                showRootCaptchaSheet = false
                captchaChallenge = nil
                let continuation = captchaContinuation
                captchaContinuation = nil
                // 复用 prepareLoginCaptcha 准备好的会话，故不再 resetSession。
                guard let continuation else { return }
                Task { await continueAfterCaptcha(continuation) }
            },
            onCancel: {
                showCaptchaSheet = false
                showRootCaptchaSheet = false
                captchaChallenge = nil
                captchaContinuation = nil
            }
        )
    }
}
