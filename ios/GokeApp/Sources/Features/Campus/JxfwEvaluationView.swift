import Foundation
import GokeCore
import GokeShared
import SwiftUI

// MARK: - JxfwEvaluationView
//
// 「教评」：教师评价列表、一键提交与单门逐项微调。
// 教评只写教务服务端，不写本地仓库，因此不经过 `ActionDispatcher.commit(_:)`。

/// 教评列表页（由路由推入）。
///
/// - Parameter targetCourseName: 从成绩页「去评教」带过来的课程名；命中唯一同名课程时直接打开问卷，
///   0 条或多条时给出明确提示并停在列表。
public struct JxfwEvaluationView: View {
    private let targetCourseName: String?

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme

    @State private var items: [EvalItem] = []
    @State private var isLoading: Bool = false
    @State private var didCheckAuth: Bool = false
    @State private var isAuthenticated: Bool = false
    @State private var errorMessage: String?
    @State private var errorKind: JxfwErrorKind?

    @State private var selectedPreset: EvalPreset = .EXCELLENT
    @State private var batchComment: String = ""
    @State private var showBatchConfirm: Bool = false
    @State private var isBatchRunning: Bool = false
    @State private var batchResult: EvalBatchResult?
    @State private var showBatchResult: Bool = false

    @State private var activeEvaluation: ActiveEvaluation?
    @State private var didHandleTarget: Bool = false

    /// 统一认证滑块验证码挑战；通过后按 `captchaContinuation` 继续登录与原动作。
    @State private var captchaChallenge: JxfwSliderChallenge?
    @State private var showCaptchaSheet: Bool = false
    @State private var captchaContinuation: EvalCaptchaContinuation?
    @State private var isPreparingCaptcha: Bool = false

    public init(targetCourseName: String? = nil) {
        self.targetCourseName = targetCourseName
    }

    // MARK: Derived

    private var pendingItems: [EvalItem] { items.filter { !$0.evaluated } }
    private var doneItems: [EvalItem] { items.filter(\.evaluated) }

    private var metaLine: String {
        var parts = ["已评 \(doneItems.count) / \(items.count)"]
        if let term = items.first?.term, !term.isEmpty {
            parts.append(JxfwParse.termLabel(term))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Body

    public var body: some View {
        Group {
            if !container.jxfwClient.isSupported {
                unsupportedContent
            } else if didCheckAuth, !isAuthenticated, errorMessage == nil {
                notLoggedInContent
            } else if items.isEmpty, !isLoading, errorMessage == nil {
                emptyContent
            } else {
                listContent
            }
        }
        .gokeDetailScreen(title: "教评")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .gokeSpinningSymbol(isActive: isLoading)
                }
                .disabled(isLoading || isBatchRunning || isPreparingCaptcha)
                .accessibilityLabel("刷新")
            }
        }
        .task { await refresh() }
        .sheet(item: $activeEvaluation) { active in
            JxfwEvaluationFormSheet(
                item: active.item,
                defaultPreset: selectedPreset,
                onSubmitted: {
                    activeEvaluation = nil
                    Task { await refresh() }
                },
                onCancel: { activeEvaluation = nil }
            )
            .gokeSheet(detents: [.large])
        }
        .sheet(isPresented: $showBatchResult) {
            if let batchResult {
                batchResultSheet(batchResult)
                    .gokeSheet(detents: [.medium, .large])
            }
        }
        .sheet(isPresented: $showCaptchaSheet) {
            if let challenge = captchaChallenge, let continuation = captchaContinuation {
                sliderCaptchaSheet(challenge: challenge, continuation: continuation)
                    .gokeSheet(detents: [.medium, .large])
            }
        }
        .alert("一键教评", isPresented: $showBatchConfirm) {
            TextField("评语（选填）", text: $batchComment)
            Button("取消", role: .cancel) {}
            Button("提交") {
                Task { await runBatch() }
            }
        } message: {
            Text("将为 \(pendingItems.count) 门待评课程按「\(JxfwEvaluationCopy.presetLabel(selectedPreset))」提交")
        }
        .tint(theme.accent)
    }

    // MARK: Contents

    private var listContent: some View {
        List {
            if let errorMessage {
                errorSection(message: errorMessage)
            }

            if isLoading, items.isEmpty {
                Section {
                    HStack(spacing: GokeSpacing.md) {
                        ProgressView()
                            .controlSize(.small)
                        Text("加载中…")
                            .font(GokeTypography.subheadline)
                            .foregroundStyle(theme.muted)
                    }
                }
                .listRowBackground(theme.surface)
            }

            if !items.isEmpty {
                summarySection
            }

            if !pendingItems.isEmpty {
                Section("待评") {
                    ForEach(pendingItems, id: \.pdm) { item in
                        itemRow(item)
                    }
                }
                .listRowBackground(theme.surface)
            }

            if !doneItems.isEmpty {
                Section("已评") {
                    ForEach(doneItems, id: \.pdm) { item in
                        itemRow(item)
                    }
                }
                .listRowBackground(theme.surface)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .gokeRootScreen(background: .grouped)
        .refreshable { await refresh() }
    }

    private var summarySection: some View {
        Section {
            VStack(alignment: .leading, spacing: GokeSpacing.xs) {
                Text(pendingItems.isEmpty ? "已全部完成" : "待评 \(pendingItems.count) 门")
                    .font(GokeTypography.titleLarge)
                Text(metaLine)
                    .font(GokeTypography.footnote)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }

            if !pendingItems.isEmpty {
                VStack(alignment: .leading, spacing: GokeSpacing.xs) {
                    Text("档位")
                        .font(GokeTypography.footnote)
                        .foregroundStyle(theme.muted)
                    Picker("档位", selection: $selectedPreset) {
                        ForEach(EvalPreset.allCases, id: \.self) { preset in
                            Text(JxfwEvaluationCopy.presetLabel(preset)).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                Button {
                    showBatchConfirm = true
                } label: {
                    HStack(spacing: GokeSpacing.sm) {
                        if isBatchRunning {
                            ProgressView()
                                .controlSize(.small)
                            Text("提交中…")
                        } else {
                            Text("一键教评")
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isBatchRunning || isLoading)
            }
        }
        .listRowBackground(theme.surface)
    }

    private func itemRow(_ item: EvalItem) -> some View {
        Button {
            activeEvaluation = ActiveEvaluation(item: item)
        } label: {
            HStack(spacing: GokeSpacing.md) {
                VStack(alignment: .leading, spacing: GokeSpacing.xs) {
                    Text(item.courseName)
                        .font(GokeTypography.body)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    let subtitle = JxfwEvaluationCopy.subtitle(
                        teacherName: item.teacherName,
                        linkName: item.linkName
                    )
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(GokeTypography.footnote)
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: GokeSpacing.sm)
                Text(item.evaluated ? "已评" : "待评")
                    .font(GokeTypography.caption)
                    .foregroundStyle(item.evaluated ? theme.success : theme.accent)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func errorSection(message: String) -> some View {
        Section {
            VStack(alignment: .leading, spacing: GokeSpacing.sm) {
                Label {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(theme.error)
                        .textSelection(.enabled)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(theme.error)
                }
                HStack(spacing: GokeSpacing.md) {
                    Button("重试") {
                        Task { await refresh() }
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)

                    if errorKind == .credentials || errorKind == .session {
                        NavigationLink(value: GokeRoute.jxfw) {
                            Text("教务账号")
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                    }
                }
            }
        }
        .listRowBackground(theme.errorContainer)
    }

    private var unsupportedContent: some View {
        ContentUnavailableView {
            Label("半开源构建未包含教务适配器", systemImage: "exclamationmark.triangle")
        } description: {
            Text("当前半开源构建未包含教务协议适配器，仅支持界面预览；请使用官方安装包")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var notLoggedInContent: some View {
        ContentUnavailableView {
            Label("未登录教务", systemImage: "person.badge.key")
        } description: {
            Text("本机没有可用的教务账号，请先在「教务系统」页登录")
        } actions: {
            NavigationLink(value: GokeRoute.jxfw) {
                Text("登录教务")
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyContent: some View {
        ContentUnavailableView {
            Label("暂无可评课程", systemImage: "checkmark.circle")
        } actions: {
            Button("刷新") {
                Task { await refresh() }
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func batchResultSheet(_ result: EvalBatchResult) -> some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("成功") {
                        Text("\(result.submitted) 门").monospacedDigit()
                    }
                    LabeledContent("失败") {
                        Text("\(result.failed) 门").monospacedDigit()
                    }
                }
                .listRowBackground(theme.surface)

                if !result.errors.isEmpty {
                    Section("失败明细") {
                        ForEach(Array(result.errors.enumerated()), id: \.offset) { _, failure in
                            VStack(alignment: .leading, spacing: GokeSpacing.xs) {
                                Text(failure.courseName)
                                    .font(.subheadline)
                                Text(failure.message)
                                    .font(GokeTypography.footnote)
                                    .foregroundStyle(theme.error)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .listRowBackground(theme.surface)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .gokeRootScreen(background: .grouped)
            .navigationTitle("一键教评结果")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showBatchResult = false }
                }
            }
        }
        .tint(theme.accent)
    }

    // MARK: Data Loading

    private func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        errorKind = nil
        defer { isLoading = false }

        await start(action: .loadEvaluations, retryLeft: 1)
    }

    /// 已登录则直接执行动作；否则取 Keychain 里的教务凭据，先过滑块验证码再登录。
    private func start(action: EvalPendingAction, retryLeft: Int) async {
        let authed = await container.jxfwClient.isAuthenticated
        didCheckAuth = true
        isAuthenticated = authed
        if authed {
            await perform(action: action, retryLeft: retryLeft)
            return
        }
        guard let credentials = await savedCredentials() else {
            // 本机没有可用凭据：停在「未登录教务」并明确提示去「教务系统」页登录，不静默失败。
            items = []
            return
        }
        await prepareCaptcha(credentials: credentials, action: action, retryLeft: retryLeft)
    }

    /// 登录前先准备滑块挑战：服务端判定无需验证码（或准备失败）时直接登录。
    private func prepareCaptcha(credentials: EvalLoginCredentials, action: EvalPendingAction, retryLeft: Int) async {
        guard !showCaptchaSheet else { return }
        isPreparingCaptcha = true
        defer { isPreparingCaptcha = false }
        do {
            if let challenge = try await container.jxfwClient.prepareLoginCaptcha(username: credentials.user) {
                captchaContinuation = EvalCaptchaContinuation(
                    credentials: credentials,
                    action: action,
                    retryLeft: retryLeft
                )
                captchaChallenge = challenge
                showCaptchaSheet = true
                return
            }
        } catch {
            // 准备挑战失败：按无需验证码处理并继续登录；重试次数由 `retryLeft` 收敛，不会死循环。
        }
        await login(credentials: credentials, action: action, retryLeft: retryLeft)
    }

    private func login(credentials: EvalLoginCredentials, action: EvalPendingAction, retryLeft: Int) async {
        do {
            // 复用 prepareLoginCaptcha 准备好的会话，故不再 resetSession。
            try await container.jxfwClient.login(username: credentials.user, password: credentials.password)
            isAuthenticated = true
            didCheckAuth = true
        } catch let err as JxfwError where err.kind == .captcha {
            await retryAfterCaptcha(error: err, action: action, retryLeft: retryLeft)
            return
        } catch {
            applyError(error, source: "Jxfw.evaluation")
            return
        }
        await perform(action: action, retryLeft: retryLeft)
    }

    private func perform(action: EvalPendingAction, retryLeft: Int) async {
        switch action {
        case .loadEvaluations:
            await loadEvaluations(retryLeft: retryLeft)
        case .batch:
            await submitAllEvaluations(retryLeft: retryLeft)
        }
    }

    private func loadEvaluations(retryLeft: Int) async {
        do {
            items = try await container.jxfwClient.loadEvaluations()
            handleTargetCourseIfNeeded()
        } catch let err as JxfwError where err.kind == .captcha {
            await retryAfterCaptcha(error: err, action: .loadEvaluations, retryLeft: retryLeft)
        } catch {
            applyError(error, source: "Jxfw.evaluation")
        }
    }

    /// 加载 / 提交被滑块验证码拦截：每次重新准备挑战消耗一次 `retryLeft`，用尽后按普通错误提示。
    private func retryAfterCaptcha(error: JxfwError, action: EvalPendingAction, retryLeft: Int) async {
        let source: String
        switch action {
        case .loadEvaluations: source = "Jxfw.evaluation"
        case .batch: source = "Jxfw.evaluationBatch"
        }
        guard retryLeft > 0, let credentials = await savedCredentials() else {
            applyError(error, source: source)
            return
        }
        await prepareCaptcha(credentials: credentials, action: action, retryLeft: retryLeft - 1)
    }

    /// 验证码通过后继续：先登录（复用已准备好的会话），再执行原动作。
    private func continueAfterCaptcha(_ continuation: EvalCaptchaContinuation) async {
        switch continuation.action {
        case .loadEvaluations:
            guard !isLoading else { return }
            isLoading = true
            errorMessage = nil
            errorKind = nil
            defer { isLoading = false }
            await login(
                credentials: continuation.credentials,
                action: .loadEvaluations,
                retryLeft: continuation.retryLeft
            )
        case .batch:
            guard !isBatchRunning else { return }
            isBatchRunning = true
            defer { isBatchRunning = false }
            await login(
                credentials: continuation.credentials,
                action: .batch,
                retryLeft: continuation.retryLeft
            )
        }
    }

    private func savedCredentials() async -> EvalLoginCredentials? {
        let rawAccount = (try? await container.keychain.get(.jxfwAccount)) ?? nil
        let account = (rawAccount ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let password = ((try? await container.keychain.get(.jxfwPassword)) ?? nil) ?? ""
        guard !account.isEmpty, !password.isEmpty else { return nil }
        return EvalLoginCredentials(user: account, password: password)
    }

    private func applyError(_ error: Error, source: String) {
        errorMessage = CampusHelpers.jxfwErrorMessage(error)
        errorKind = (error as? JxfwError)?.kind
        if CampusHelpers.isUnexpectedJxfwError(error) {
            container.recordError(source: source, error: error)
        }
    }

    @ViewBuilder
    private func sliderCaptchaSheet(challenge: JxfwSliderChallenge, continuation: EvalCaptchaContinuation) -> some View
    {
        let client = container.jxfwClient
        let loginUser = continuation.credentials.user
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
                captchaContinuation = nil
                // 复用 prepareLoginCaptcha 准备好的会话，故不再 resetSession。
                Task { await continueAfterCaptcha(continuation) }
            },
            onCancel: {
                showCaptchaSheet = false
                captchaChallenge = nil
                captchaContinuation = nil
            }
        )
    }

    /// 从成绩页「去评教」跳进来：命中唯一同名课程就直接打开问卷，其余情况明确提示并停在列表。
    private func handleTargetCourseIfNeeded() {
        guard let target = targetCourseName, !didHandleTarget else { return }
        didHandleTarget = true
        let matches = items.filter { $0.courseName == target }
        switch matches.count {
        case 1:
            activeEvaluation = ActiveEvaluation(item: matches[0])
        case 0:
            actions.showToast(message: "评教名单里没有「\(target)」")
        default:
            actions.showToast(message: "有 \(matches.count) 门「\(target)」，请手动选择")
        }
    }

    private func runBatch() async {
        guard !isBatchRunning else { return }
        isBatchRunning = true
        defer { isBatchRunning = false }
        await submitAllEvaluations(retryLeft: 1)
    }

    private func submitAllEvaluations(retryLeft: Int) async {
        do {
            let result = try await container.jxfwClient.submitAllEvaluations(
                preset: selectedPreset,
                comment: batchComment
            )
            GokeFeedback.play(.success)
            if result.failed == 0 {
                actions.showToast(message: "已提交 \(result.submitted) 门")
            } else {
                actions.showToast(message: "成功 \(result.submitted) 门，失败 \(result.failed) 门")
                batchResult = result
                showBatchResult = true
            }
            await refresh()
        } catch let err as JxfwError where err.kind == .captcha {
            await retryAfterCaptcha(error: err, action: .batch, retryLeft: retryLeft)
        } catch {
            applyError(error, source: "Jxfw.evaluationBatch")
        }
    }
}

// MARK: - Active Evaluation Identity

/// `EvalItem` 不是 `Identifiable`，用它做 `.sheet(item:)` 的载体。
private struct ActiveEvaluation: Identifiable {
    let item: EvalItem

    var id: String { item.pdm }
}

// MARK: - Login & Slider Captcha Coordination

/// Keychain 里的教务凭据。
private struct EvalLoginCredentials {
    let user: String
    let password: String
}

/// 登录完成后要继续执行的动作。
private enum EvalPendingAction {
    case loadEvaluations
    case batch
}

/// 滑块验证码通过后要继续执行的登录 + 动作；`retryLeft` 每次重新准备挑战减一，保证重试有界。
private struct EvalCaptchaContinuation {
    let credentials: EvalLoginCredentials
    let action: EvalPendingAction
    let retryLeft: Int
}

// MARK: - Single Course Questionnaire Sheet

/// 单门课程问卷：加载问卷、逐题选择、算分校验并提交。
private struct JxfwEvaluationFormSheet: View {
    let item: EvalItem
    let defaultPreset: EvalPreset
    let onSubmitted: () -> Void
    let onCancel: () -> Void

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme

    @State private var form: EvalForm?
    @State private var isLoading: Bool = true
    @State private var isSubmitting: Bool = false
    @State private var errorMessage: String?
    @State private var answers: [String: String] = [:]
    @State private var impressionScore: Int = 0
    @State private var baselineAnswers: [String: String] = [:]
    @State private var baselineImpressionScore: Int = 0
    @State private var comment: String = ""
    @State private var scoreReason: String = ""
    @State private var showResubmitConfirm: Bool = false
    /// 已给出终态（提交成功 / 取消），用于忽略迟到的网络结果。
    @State private var hasFinished: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage {
                    errorSection(errorMessage)
                }

                if let form {
                    headerSection
                    presetSection(form)
                    if item.requireImpression {
                        impressionSection
                    }
                    ForEach(Array(form.questions.enumerated()), id: \.element.id) { index, question in
                        questionSection(index: index, question: question)
                    }
                    if item.hasComment {
                        commentSection
                    }
                    if needsReason {
                        reasonSection
                    }
                } else if isLoading {
                    loadingSection
                } else {
                    retrySection
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .gokeRootScreen(background: .grouped)
            .gokeEditorToolbar(
                title: item.courseName,
                canSave: canSubmit,
                isDirty: isDirty,
                saveLabel: item.evaluated ? "重新提交" : "提交",
                isSaving: isSubmitting,
                onCancel: { finish { onCancel() } },
                onSave: { submit() }
            )
        }
        .confirmationDialog(
            "重新提交评价",
            isPresented: $showResubmitConfirm,
            titleVisibility: .visible
        ) {
            Button("重新提交") {
                if let form {
                    Task { await performSubmit(form: form) }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将覆盖「\(item.courseName)」已有的评价，按当前选择重新提交")
        }
        .tint(theme.accent)
        .task { await load() }
    }

    // MARK: Derived

    private var subtitle: String {
        JxfwEvaluationCopy.subtitle(teacherName: item.teacherName, linkName: item.linkName)
    }

    private var currentScore: Double {
        guard let form else { return 0 }
        return EvalLogic.computeScore(form: form, selectedOptionIds: answers)
    }

    private var needsReason: Bool {
        EvalLogic.requiresScoreReason(item: item, score: currentScore)
    }

    private var isDirty: Bool {
        guard form != nil else { return false }
        return answers != baselineAnswers
            || impressionScore != baselineImpressionScore
            || !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !scoreReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canSubmit: Bool {
        guard let form, !isSubmitting else { return false }
        guard EvalLogic.isComplete(form: form, selectedOptionIds: answers) else { return false }
        if needsReason, scoreReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        return true
    }

    // MARK: Sections

    private var headerSection: some View {
        Section {
            VStack(alignment: .leading, spacing: GokeSpacing.xs) {
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(GokeTypography.footnote)
                        .foregroundStyle(theme.muted)
                }
                Text("\(JxfwEvaluationCopy.formatScore(currentScore)) 分")
                    .font(GokeTypography.titleLarge)
                    .monospacedDigit()
                    .foregroundStyle(theme.accent)
            }
        }
        .listRowBackground(theme.surface)
    }

    private func presetSection(_ form: EvalForm) -> some View {
        Section {
            HStack(spacing: GokeSpacing.sm) {
                ForEach(EvalPreset.allCases, id: \.self) { preset in
                    Button(JxfwEvaluationCopy.presetLabel(preset)) {
                        answers = EvalLogic.buildPresetAnswers(form: form, preset: preset)
                        impressionScore = preset.impressionDefault
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .listRowBackground(theme.surface)
    }

    private var impressionSection: some View {
        Section {
            VStack(alignment: .leading, spacing: GokeSpacing.xs) {
                Text("印象分 \(impressionScore)")
                    .font(GokeTypography.subheadline)
                    .monospacedDigit()
                Slider(
                    value: Binding(
                        get: { Double(impressionScore) },
                        set: { impressionScore = min(max(Int($0.rounded()), 1), 100) }
                    ),
                    in: 1...100,
                    step: 1
                )
            }
        }
        .listRowBackground(theme.surface)
    }

    private func questionSection(index: Int, question: EvalQuestion) -> some View {
        Section("\(index + 1). \(question.title)") {
            ForEach(question.options, id: \.id) { option in
                let isSelected = answers[question.id] == option.id
                Button {
                    answers[question.id] = option.id
                } label: {
                    HStack(spacing: GokeSpacing.sm) {
                        Text(option.label)
                            .foregroundStyle(theme.ink)
                        Spacer(minLength: GokeSpacing.sm)
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(theme.accent)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .listRowBackground(theme.surface)
    }

    private var commentSection: some View {
        Section("评语") {
            TextField("选填", text: $comment, axis: .vertical)
                .lineLimit(2...4)
        }
        .listRowBackground(theme.surface)
    }

    private var reasonSection: some View {
        Section("评分说明") {
            TextField("低于 \(item.minScoreForReason ?? 60) 分必填", text: $scoreReason, axis: .vertical)
                .lineLimit(2...4)
        }
        .listRowBackground(theme.surface)
    }

    private var loadingSection: some View {
        Section {
            HStack(spacing: GokeSpacing.md) {
                ProgressView()
                    .controlSize(.small)
                Text("加载问卷…")
                    .font(GokeTypography.subheadline)
                    .foregroundStyle(theme.muted)
            }
        }
        .listRowBackground(theme.surface)
    }

    private var retrySection: some View {
        Section {
            Button("重试") {
                Task { await load() }
            }
        }
        .listRowBackground(theme.surface)
    }

    private func errorSection(_ message: String) -> some View {
        Section {
            Label {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(theme.error)
                    .textSelection(.enabled)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(theme.error)
            }
        }
        .listRowBackground(theme.errorContainer)
    }

    // MARK: Actions

    private func finish(_ action: () -> Void) {
        guard !hasFinished else { return }
        hasFinished = true
        action()
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let loaded = try await container.jxfwClient.loadEvaluationForm(item: item)
            let presetAnswers = EvalLogic.buildPresetAnswers(form: loaded, preset: defaultPreset)
            form = loaded
            answers = presetAnswers
            impressionScore = defaultPreset.impressionDefault
            baselineAnswers = presetAnswers
            baselineImpressionScore = defaultPreset.impressionDefault
        } catch {
            errorMessage = CampusHelpers.jxfwErrorMessage(error)
            if CampusHelpers.isUnexpectedJxfwError(error) {
                container.recordError(source: "Jxfw.evaluationForm", error: error)
            }
        }
    }

    private func submit() {
        guard let form, canSubmit else { return }
        if form.item.evaluated {
            // 覆盖已有评价前先确认，避免误触把原评价冲掉。
            showResubmitConfirm = true
        } else {
            Task { await performSubmit(form: form) }
        }
    }

    private func performSubmit(form: EvalForm) async {
        guard !isSubmitting, !hasFinished else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        let submission = EvalSubmission(
            item: item,
            selectedOptionIds: answers,
            impressionScore: item.requireImpression ? impressionScore : nil,
            comment: comment,
            scoreReason: scoreReason
        )
        do {
            try await container.jxfwClient.submitEvaluation(form: form, submission: submission)
            GokeFeedback.play(.success)
            actions.showToast(message: form.item.evaluated ? "已重新提交" : "已提交")
            finish { onSubmitted() }
        } catch {
            errorMessage = CampusHelpers.jxfwErrorMessage(error)
            if CampusHelpers.isUnexpectedJxfwError(error) {
                container.recordError(source: "Jxfw.evaluationSubmit", error: error)
            }
        }
    }
}

// MARK: - Shared Copy & Formatting

/// 与 Android `eval_*` 文案保持同一套措辞。
private enum JxfwEvaluationCopy {
    static func presetLabel(_ preset: EvalPreset) -> String {
        switch preset {
        case .EXCELLENT: "满分"
        case .GOOD: "良好"
        case .AVERAGE: "一般"
        }
    }

    /// 整数分不带小数，其余保留一位（对齐 Android `formatEvalScore`）。
    static func formatScore(_ value: Double) -> String {
        let truncated = value.rounded(.towardZero)
        if value == truncated { return String(Int(truncated)) }
        return String(format: "%.1f", value)
    }

    static func subtitle(teacherName: String, linkName: String) -> String {
        [teacherName, linkName]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}
