import Foundation
import GokeCore
import GokeShared
import SwiftUI

/// Cached monthly cloud timesheet snapshot for offline display.
struct WorkStudyCachedMonth: Sendable, Codable {
    var result: WorkStudyTimesheetResult
    var syncedAt: TimeInterval
}

/// Lightweight storage helper for cached Work-Study job name and per-month cloud timesheet snapshots.
enum WorkStudyPreferencesCache {
    private static let jobNameKey = "app.goke.ios.workstudy.jobName.v1"
    private static let monthsKey = "app.goke.ios.workstudy.months.v1"
    private static let maxCachedMonths = 24

    static func cachedJobName(defaults: UserDefaults = AppGroupContainer.shared.userDefaults) -> String {
        defaults.string(forKey: jobNameKey) ?? ""
    }

    static func saveJobName(_ name: String, defaults: UserDefaults = AppGroupContainer.shared.userDefaults) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        defaults.set(trimmed, forKey: jobNameKey)
    }

    static func cachedMonth(
        _ month: String,
        defaults: UserDefaults = AppGroupContainer.shared.userDefaults
    ) -> WorkStudyCachedMonth? {
        loadAllMonths(defaults: defaults)[month]
    }

    static func saveMonth(
        _ month: String,
        result: WorkStudyTimesheetResult,
        syncedAt: TimeInterval = Date().timeIntervalSince1970,
        defaults: UserDefaults = AppGroupContainer.shared.userDefaults
    ) {
        guard !month.isEmpty else { return }
        var map = loadAllMonths(defaults: defaults)
        map[month] = WorkStudyCachedMonth(result: result, syncedAt: syncedAt)
        if map.count > maxCachedMonths {
            let kept = map.sorted { $0.value.syncedAt > $1.value.syncedAt }.prefix(maxCachedMonths)
            map = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        if let data = try? JSONEncoder().encode(map) {
            defaults.set(data, forKey: monthsKey)
        }
        if !result.jobName.isEmpty {
            saveJobName(result.jobName, defaults: defaults)
        }
    }

    private static func loadAllMonths(defaults: UserDefaults) -> [String: WorkStudyCachedMonth] {
        guard let data = defaults.data(forKey: monthsKey),
            let decoded = try? JSONDecoder().decode([String: WorkStudyCachedMonth].self, from: data)
        else {
            return [:]
        }
        return decoded
    }
}

/// Native SwiftUI Work-Study (勤工俭学) screen:
/// - Month switcher
/// - Calm hero summary card (已上工 ¥/h + 本月预计 ¥/h + quiet cloud hours comparison)
/// - Local-first single Push sheet (`报送本月工时`, fresh remote check, `localHours > cloudHours` gate,
///   optional `1 节课按 1 小时前后扩充` toggle) — strictly NO cloud-to-local pull
/// - Unified `本月排班` list (past shifts dimmed, upcoming shifts cancellable via `CourseException(.CANCEL)`)
/// - Top-bar Refresh button & Settings sheet (hourly wage + optional job application ID)
struct WorkStudyView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(ActionDispatcher.self) private var actions
    @Environment(AppRouter.self) private var router
    @Environment(\.gokeTheme) private var theme

    private static let remoteFreshInterval: TimeInterval = 60

    @State private var selectedMonth: YearMonth = .current()
    @State private var remoteResult: WorkStudyTimesheetResult?
    @State private var cachedJobName: String = ""
    @State private var isLoadingRemote = false
    @State private var lastHandledJxfwAuthTick: Int?
    @State private var isOffline = false
    @State private var hasSavedCasCredentials = true
    @State private var showPushSheet = false
    @State private var showSettingsSheet = false
    @State private var showShiftImportSheet = false
    @State private var shiftToCancel: LocalShiftOccurrence?

    private var currentSemester: Semester? {
        container.liveSnapshot.currentSemester
    }

    private var settings: AppSettings {
        settingsStore.settings
    }

    private var balancePolicy: WorkStudyPolicy {
        WorkStudyPolicy(
            weeklyCapHours: settings.workStudyWeeklyCapHours,
            monthlyCapHours: settings.workStudyMonthlyCapHours,
            enabled: settings.workStudyBalanceEnabled
        )
    }

    private var effectiveHourlyWage: Double {
        if let remoteWage = remoteResult?.brief?.hourlyWage, remoteWage > 0 {
            return remoteWage
        }
        return settings.workStudyHourlyWage
    }

    private var effectiveJobName: String {
        let fromRemote = remoteResult?.jobName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !fromRemote.isEmpty { return fromRemote }
        return cachedJobName
    }

    private var isCurrentMonth: Bool {
        selectedMonth == .current()
    }

    var body: some View {
        let snapshot = container.liveSnapshot
        let wage = effectiveHourlyWage
        let summary = WorkStudyLogic.summarizeMonth(
            snapshot: snapshot,
            month: selectedMonth,
            hourlyWage: wage,
            onePeriodOneHour: settings.workStudyOnePeriodOneHour
        )
        let carryovers = WorkStudyBalancePlanner.decodeCarryovers(settings.workStudyCarryoverJson)
        let policy = balancePolicy
        let carryIn = WorkStudyBalancePlanner.resolveCarryIn(
            snapshot: snapshot,
            targetMonth: selectedMonth,
            recordedCarryovers: carryovers,
            hourlyWage: wage,
            onePeriodOneHour: settings.workStudyOnePeriodOneHour,
            policy: policy
        )
        let balancePlan = WorkStudyBalancePlanner.planMonth(
            snapshot: snapshot,
            summary: summary,
            remoteItems: remoteResult?.items ?? [],
            carryIn: carryIn,
            policy: policy,
            onePeriodOneHour: settings.workStudyOnePeriodOneHour
        )

        return List {
            monthHeaderSection
            heroSummarySection(summary: summary, balancePlan: balancePlan)
            shiftsListSection(summary: summary)
        }
        .listStyle(.insetGrouped)
        .gokeDetailScreen(title: "勤工俭学")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showShiftImportSheet = true
                } label: {
                    Label("导入排班", systemImage: "doc.badge.plus")
                }
                .disabled(currentSemester == nil)

                Button {
                    Task { await refreshRemote(silent: false) }
                } label: {
                    if isLoadingRemote {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("刷新云端", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(isLoadingRemote || !container.workStudyClient.isSupported)

                Button {
                    showSettingsSheet = true
                } label: {
                    Label("勤工俭学设置", systemImage: "gearshape")
                }
            }
        }
        .sheet(isPresented: $showPushSheet) {
            WorkStudyPushSheet(
                month: selectedMonth,
                initialRemote: remoteResult,
                onSubmitted: { updated in
                    remoteResult = updated
                    isOffline = false
                    WorkStudyPreferencesCache.saveMonth(
                        selectedMonth.description,
                        result: updated,
                        defaults: container.appGroup.userDefaults
                    )
                    if !updated.jobName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        cachedJobName = updated.jobName.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
            )
            .gokeSheet(detents: [.medium, .large])
        }
        .sheet(isPresented: $showSettingsSheet) {
            WorkStudySettingsSheet()
                .gokeSheet(detents: [.medium])
        }
        .sheet(isPresented: $showShiftImportSheet) {
            if let semester = currentSemester {
                ShiftImportSheet(semester: semester) { session in
                    router.startTimetableShiftPreview(session)
                }
                .gokeSheet(detents: [.medium, .large])
            }
        }
        .confirmationDialog(
            "取消本次排班",
            isPresented: Binding(
                get: { shiftToCancel != nil },
                set: { if !$0 { shiftToCancel = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let shift = shiftToCancel {
                Button("确认请假 / 取消本次", role: .destructive) {
                    cancelShift(shift)
                    shiftToCancel = nil
                }
            }
            Button("保留排班", role: .cancel) {
                shiftToCancel = nil
            }
        } message: {
            if let shift = shiftToCancel {
                Text(
                    "将通过课表例外取消 \(formatShortDate(shift.date))（第 \(shift.startPeriod)–\(shift.endPeriod) 节）排班，之后可在撤销提示中恢复。"
                )
            }
        }
        .onAppear {
            if let lastTick = lastHandledJxfwAuthTick {
                if router.jxfwAuthTick != lastTick {
                    lastHandledJxfwAuthTick = router.jxfwAuthTick
                    Task { await refreshRemote(silent: false) }
                }
            } else {
                lastHandledJxfwAuthTick = router.jxfwAuthTick
            }
        }
        .task(id: selectedMonth) {
            cachedJobName = WorkStudyPreferencesCache.cachedJobName(defaults: container.appGroup.userDefaults)
            let cached = WorkStudyPreferencesCache.cachedMonth(
                selectedMonth.description,
                defaults: container.appGroup.userDefaults
            )
            remoteResult = cached?.result
            isOffline = false
            let isFresh = cached.map { Date().timeIntervalSince1970 - $0.syncedAt < Self.remoteFreshInterval } ?? false
            if !isFresh {
                await refreshRemote(silent: true)
            }
        }
    }

    // MARK: - Month Switcher

    private var monthHeaderSection: some View {
        Section {
            HStack(spacing: GokeSpacing.sm) {
                Button {
                    selectedMonth = selectedMonth.addingMonths(-1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.body.weight(.semibold))
                        .gokeMinTapTarget(36)
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.accent)
                .accessibilityLabel("上个月")

                Spacer()

                VStack(spacing: 2) {
                    Text(selectedMonth.displayChinese)
                        .font(.headline.weight(.semibold))
                        .monospacedDigit()
                    if !effectiveJobName.isEmpty {
                        Text(effectiveJobName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                if !isCurrentMonth {
                    Button("本月") {
                        selectedMonth = .current()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.mini)
                }

                Button {
                    selectedMonth = selectedMonth.addingMonths(1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.body.weight(.semibold))
                        .gokeMinTapTarget(36)
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.accent)
                .accessibilityLabel("下个月")
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - Calm Hero Summary Card

    private func heroSummarySection(
        summary: WorkStudyMonthSummary,
        balancePlan: WorkStudyBalancePlan
    ) -> some View {
        let hasLocalData = !summary.shifts.isEmpty
        let workedHours = summary.workedHours
        let workedWage = summary.workedWage

        return Section {
            VStack(alignment: .leading, spacing: GokeSpacing.md) {
                HStack(alignment: .firstTextBaseline, spacing: GokeSpacing.lg) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("已上工")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(formatCurrency(workedWage))
                            .font(.title2.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                        Text("\(formatHours(workedHours)) 小时 · \(formatCurrency(summary.hourlyWage))/h")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: GokeSpacing.sm)

                    VStack(alignment: .trailing, spacing: 4) {
                        Text("本月预计")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if hasLocalData {
                            Text(formatCurrency(summary.estimatedWage))
                                .font(.title3.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(theme.accent)
                            Text("\(formatHours(summary.totalHours)) 小时 · 共 \(summary.shifts.count) 班")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        } else {
                            Text("无数据")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Divider()

                cloudComparisonRow(summary: summary)

                if balancePlan.policy.enabled && balancePlan.hasBalancedChanges {
                    balanceSummaryNotes(plan: balancePlan)
                }

                Button {
                    showPushSheet = true
                } label: {
                    Label("报送本月工时", systemImage: "arrow.up.circle.fill")
                        .frame(maxWidth: .infinity)
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accent)
                .controlSize(.regular)
                .disabled(summary.shifts.isEmpty || !container.workStudyClient.isSupported)
            }
            .padding(.vertical, 4)
        } footer: {
            if !container.workStudyClient.isSupported {
                Text("当前版本仅提供本地排班工时统计；如需在线报送工时，请使用官方安装包。")
            }
        }
    }

    @ViewBuilder
    private func cloudComparisonRow(summary: WorkStudyMonthSummary) -> some View {
        let hasLocalData = !summary.shifts.isEmpty
        HStack(spacing: 6) {
            if isLoadingRemote {
                ProgressView()
                    .controlSize(.mini)
                Text("正在核对云端工时…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let remote = remoteResult {
                if isOffline {
                    Image(systemName: "icloud.slash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("网络连接失败 · 已显示云端缓存（\(formatHours(remote.totalHours)) 小时）")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("重试") {
                        Task { await refreshRemote(silent: false) }
                    }
                    .font(.caption.weight(.semibold))
                } else if !hasLocalData {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(theme.accent)
                    Text("云端已报 \(formatHours(remote.totalHours)) 小时（\(remote.items.count) 天）")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else {
                    let diff = WorkStudyLogic.compareWithRemote(summary: summary, remoteHours: remote.totalHours)
                    Image(systemName: diff.isMatched ? "checkmark.circle.fill" : "cloud")
                        .font(.caption)
                        .foregroundStyle(diff.isMatched ? theme.accent : .secondary)
                    Text("云端已报 \(formatHours(remote.totalHours)) 小时（\(remote.items.count) 天）")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer()
                    if diff.isMatched {
                        Text("已一致")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(theme.accent)
                    } else if WorkStudyLogic.canPush(localHours: summary.totalHours, cloudHours: remote.totalHours) {
                        Text("可补报")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(theme.accent)
                    } else if remote.totalHours > summary.totalHours + WorkStudyLogic.hoursEpsilon {
                        Text("云端更高")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            } else if !hasSavedCasCredentials {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("登录统一认证后可核对并报送云端工时")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("去登录") {
                    router.push(.jxfw(returnToCaller: true))
                }
                .font(.caption.weight(.semibold))
            } else if isOffline {
                Image(systemName: "icloud.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("网络连接失败，请检查校园网或 VPN 后重试")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("重试") {
                    Task { await refreshRemote(silent: false) }
                }
                .font(.caption.weight(.semibold))
            } else {
                Image(systemName: "cloud")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("点按右上角刷新核对云端工时")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func balanceSummaryNotes(plan: WorkStudyBalancePlan) -> some View {
        let shavedCount = plan.adjustments.filter { $0.kind == .shavedInMonth }.count
        let filledCount = plan.adjustments.filter {
            $0.kind == .filledFromWeek || $0.kind == .filledFromCarryIn
        }.count
        VStack(alignment: .leading, spacing: 4) {
            if plan.carryInMinutes > 0 {
                Label(
                    "含上月结转 +\(formatHours(plan.carryInHours)) h（可报 \(formatHours(plan.totalReportableHours)) h）",
                    systemImage: "arrow.down.right.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if shavedCount > 0 || filledCount > 0 {
                Label(
                    "已按周 \(formatHours(plan.policy.weeklyCapHours)) h / 月 \(formatHours(plan.policy.monthlyCapHours)) h 规划削峰填谷（削出 \(shavedCount) 笔，填补 \(filledCount) 笔）",
                    systemImage: "slider.horizontal.3"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if plan.carryOutMinutes > 0 {
                Label(
                    "超月上限 \(formatHours(plan.carryOutHours)) h，建议结转至 \(plan.carryOutTargetMonth.displayChinese)",
                    systemImage: "arrow.up.right.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if plan.lockedOverCapWeeks > 0 {
                Label(
                    "有 \(plan.lockedOverCapWeeks) 个自然周云端已报工时超过周上限",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.caption)
                .foregroundStyle(theme.secondary)
            }
        }
        .monospacedDigit()
    }

    // MARK: - Unified Shifts List

    private func shiftsListSection(summary: WorkStudyMonthSummary) -> some View {
        let shifts = summary.shifts
        return Section {
            if shifts.isEmpty {
                ContentUnavailableView {
                    Label("本月暂无排班", systemImage: "calendar.badge.clock")
                } description: {
                    if currentSemester != nil {
                        Text("导入排班表（.xlsx / CSV），系统将自动统计本月工时。")
                    } else {
                        Text("请先在课表页创建或同步当前学期，再导入排班表（.xlsx / CSV）。")
                    }
                } actions: {
                    Button {
                        showShiftImportSheet = true
                    } label: {
                        Label("导入排班", systemImage: "doc.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accent)
                    .disabled(currentSemester == nil)
                }
                .listRowBackground(Color.clear)
            } else {
                ForEach(shifts) { shift in
                    shiftRow(shift)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if !shift.worked {
                                Button(role: .destructive) {
                                    shiftToCancel = shift
                                } label: {
                                    Label("请假", systemImage: "calendar.badge.minus")
                                }
                            }
                        }
                }
            }
        } header: {
            HStack {
                Text("本月排班")
                Spacer()
                if settings.workStudyOnePeriodOneHour {
                    Text("按 1 节 = 1 小时计")
                        .font(.caption2)
                        .foregroundStyle(theme.accent)
                }
            }
        }
    }

    private func shiftRow(_ shift: LocalShiftOccurrence) -> some View {
        HStack(spacing: GokeSpacing.sm) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(formatShortDate(shift.date))
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(shift.worked ? .secondary : .primary)
                    Text(weekdayChinese(shift.date.dayOfWeek))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("第 \(shift.startPeriod)–\(shift.endPeriod) 节")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Text("\(formatHHMM(shift.startTime))–\(formatHHMM(shift.endTime))")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: GokeSpacing.xs)

            VStack(alignment: .trailing, spacing: 3) {
                Text("\(formatHours(shift.hours)) h")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(shift.worked ? .secondary : theme.accent)
                if shift.worked {
                    Text("已上工")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Button("请假") {
                        shiftToCancel = shift
                    }
                    .font(.caption2.weight(.medium))
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .opacity(shift.worked ? 0.72 : 1.0)
        .padding(.vertical, 2)
    }

    // MARK: - Actions

    private func refreshRemote(silent: Bool) async {
        guard container.workStudyClient.isSupported else { return }
        let targetMonth = selectedMonth.description
        let user = (((try? await container.keychain.get(.jxfwAccount)) ?? nil) ?? "").trimmingCharacters(
            in: .whitespacesAndNewlines)
        let pass = ((try? await container.keychain.get(.jxfwPassword)) ?? nil) ?? ""
        hasSavedCasCredentials = !user.isEmpty && !pass.isEmpty
        guard !user.isEmpty, !pass.isEmpty else {
            return
        }

        isLoadingRemote = true
        defer { isLoadingRemote = false }

        do {
            try await container.workStudyClient.login(username: user, password: pass)
            let result = try await container.workStudyClient.fetchTimesheet(
                month: targetMonth,
                jobApplicationId: settings.workStudyJobId
            )
            WorkStudyPreferencesCache.saveMonth(
                targetMonth,
                result: result,
                defaults: container.appGroup.userDefaults
            )
            if selectedMonth.description == targetMonth {
                remoteResult = result
                isOffline = false
                let trimmedJob = result.jobName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedJob.isEmpty {
                    cachedJobName = trimmedJob
                }
            }
        } catch {
            if selectedMonth.description == targetMonth {
                isOffline = true
            }
        }
    }

    private func cancelShift(_ shift: LocalShiftOccurrence) {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let exception = CourseException(
            id: UUID().uuidString.lowercased(),
            courseId: shift.courseId,
            week: shift.week,
            type: .CANCEL,
            updatedAt: nowMs
        )
        let cs = ChangeSet(
            id: UUID().uuidString.lowercased(),
            description: "取消排班 \(formatShortDate(shift.date))",
            source: .MANUAL,
            createdAt: nowMs,
            changes: [.add(after: .courseException(exception))]
        )
        Task {
            await actions.commit(cs, label: "已取消 \(formatShortDate(shift.date)) 排班")
        }
    }
}

// MARK: - Push Sheet (Local-First Monotonic Guard)

private struct WorkStudyPushSheet: View {
    let month: YearMonth
    let initialRemote: WorkStudyTimesheetResult?
    let onSubmitted: (WorkStudyTimesheetResult) -> Void

    @Environment(AppContainer.self) private var container
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    private enum FailedAction {
        case fetchRemote
        case submit
    }

    @State private var remote: WorkStudyTimesheetResult?
    @State private var isCheckingRemote = false
    @State private var isSubmitting = false
    @State private var bannerError: MappedGokeError?
    @State private var lastFailedAction: FailedAction = .fetchRemote

    private var onePeriodOneHourBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.workStudyOnePeriodOneHour },
            set: { newValue in
                settingsStore.update { $0.workStudyOnePeriodOneHour = newValue }
            }
        )
    }

    private var summary: WorkStudyMonthSummary {
        WorkStudyLogic.summarizeMonth(
            snapshot: container.liveSnapshot,
            month: month,
            hourlyWage: settingsStore.settings.workStudyHourlyWage,
            onePeriodOneHour: settingsStore.settings.workStudyOnePeriodOneHour
        )
    }

    private var remoteHours: Double {
        remote?.totalHours ?? 0.0
    }

    private var remoteDates: Set<String> {
        Set((remote?.items ?? []).map { $0.workDate.trimmingCharacters(in: .whitespacesAndNewlines) })
    }

    private var today: LocalDate {
        LocalDate.today()
    }

    private var localHoursUpToToday: Double {
        summary.shifts
            .filter { $0.date <= today }
            .reduce(0.0) { $0 + $1.hours }
    }

    private var plannedEntries: [PlannedTimesheetEntry] {
        WorkStudyLogic.planFromLocalShifts(
            summary: summary,
            existingDates: remoteDates,
            onePeriodOneHour: settingsStore.settings.workStudyOnePeriodOneHour,
            maxDate: today
        )
    }

    private var canPush: Bool {
        remote != nil
            && WorkStudyLogic.canPush(localHours: localHoursUpToToday, cloudHours: remoteHours)
            && !plannedEntries.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("工时核对（\(month.displayChinese)）") {
                    LabeledContent("截至今日本地工时") {
                        Text("\(formatHours(localHoursUpToToday)) 小时")
                            .monospacedDigit()
                            .fontWeight(.semibold)
                    }
                    LabeledContent("云端当前工时") {
                        if isCheckingRemote {
                            ProgressView()
                                .controlSize(.small)
                        } else if let remote {
                            Text("\(formatHours(remote.totalHours)) 小时（\(remote.items.count) 天）")
                                .monospacedDigit()
                        } else {
                            Text("未获取")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Toggle("1 节课按 1 小时前后扩充", isOn: onePeriodOneHourBinding)
                }

                if let bannerError {
                    GokeErrorBannerSection(
                        message: bannerError.message,
                        retryTitle: "重试",
                        onRetry: {
                            Task {
                                switch lastFailedAction {
                                case .fetchRemote:
                                    await fetchFreshRemote()
                                case .submit:
                                    await submit()
                                }
                            }
                        },
                        retryDisabled: isCheckingRemote || isSubmitting,
                        suggestsPortalSelfCheck: bannerError.suggestsPortalSelfCheck,
                        diagnosticSource: "WorkStudy",
                        diagnosticDetail: bannerError.diagnosticDetail
                    )
                }

                if let remote {
                    if !WorkStudyLogic.canPush(localHours: localHoursUpToToday, cloudHours: remote.totalHours) {
                        Section {
                            Label(
                                "本地截至今日工时（\(formatHours(localHoursUpToToday)) h）未超过云端工时（\(formatHours(remote.totalHours)) h），为防止覆盖或回退已报工时，暂不可推送。",
                                systemImage: "shield.checkmark"
                            )
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        }
                    } else if plannedEntries.isEmpty {
                        Section {
                            Label("本月所有本地排班日期均已在云端存在，无需重复报送。", systemImage: "checkmark.circle")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Section("待补报日期（共 \(plannedEntries.count) 天，绝不覆盖已有记录）") {
                            ForEach(plannedEntries) { entry in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(entry.workDate)
                                            .font(.subheadline.weight(.medium))
                                            .monospacedDigit()
                                        Spacer()
                                        Text("\(formatHours(entry.hours)) h")
                                            .font(.caption.weight(.semibold))
                                            .monospacedDigit()
                                            .foregroundStyle(theme.accent)
                                    }
                                    Text(entry.timeSequence.joined(separator: "、"))
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .gokeEditorToolbar(
                title: "报送本月工时",
                canSave: canPush && !isCheckingRemote,
                isDirty: false,
                cancelLabel: "关闭",
                saveLabel: "报送（\(plannedEntries.count)）",
                isSaving: isSubmitting,
                onCancel: { dismiss() },
                onSave: { Task { await submit() } }
            )
            .task {
                remote = initialRemote
                await fetchFreshRemote()
            }
        }
    }

    private func fetchFreshRemote() async {
        guard container.workStudyClient.isSupported else {
            lastFailedAction = .fetchRemote
            bannerError = MappedGokeError(message: "当前版本暂不支持勤工俭学在线报送")
            return
        }
        let user = (((try? await container.keychain.get(.jxfwAccount)) ?? nil) ?? "").trimmingCharacters(
            in: .whitespacesAndNewlines)
        let pass = ((try? await container.keychain.get(.jxfwPassword)) ?? nil) ?? ""
        guard !user.isEmpty, !pass.isEmpty else {
            lastFailedAction = .fetchRemote
            bannerError = MappedGokeError(message: "请先在「教务导入」登录学号与密码", suggestsRelogin: true)
            return
        }
        isCheckingRemote = true
        bannerError = nil
        defer { isCheckingRemote = false }

        do {
            try await container.workStudyClient.login(username: user, password: pass)
            remote = try await container.workStudyClient.fetchTimesheet(
                month: month.description,
                jobApplicationId: settingsStore.settings.workStudyJobId
            )
        } catch {
            lastFailedAction = .fetchRemote
            bannerError = GokeErrorMapper.map(error)
        }
    }

    private func submit() async {
        guard canPush else { return }
        isSubmitting = true
        bannerError = nil
        defer { isSubmitting = false }

        do {
            let result = try await container.workStudyClient.submitEntries(
                month: month.description,
                jobApplicationId: settingsStore.settings.workStudyJobId,
                entries: plannedEntries,
                localTotalHours: localHoursUpToToday
            )
            remote = result.timesheet
            onSubmitted(result.timesheet)
            if result.submittedCount > 0 {
                actions.showToast(message: "已补报 \(result.submittedCount) 天工时")
            } else {
                actions.showToast(message: "云端工时已是最新，未提交重复记录")
            }
            dismiss()
        } catch {
            lastFailedAction = .submit
            bannerError = GokeErrorMapper.map(error)
        }
    }
}

// MARK: - Settings Sheet

private struct WorkStudySettingsSheet: View {
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(\.dismiss) private var dismiss

    @State private var wageText: String = ""
    @State private var jobIdText: String = ""
    @State private var balanceEnabled: Bool = true
    @State private var weeklyCapHours: Double = WorkStudyPolicy.defaultWeeklyCapHours
    @State private var monthlyCapHours: Double = WorkStudyPolicy.defaultMonthlyCapHours
    @State private var didInit: Bool = false
    @State private var baselineSignature: String?

    private var carryovers: [WorkStudyCarryoverRecord] {
        WorkStudyBalancePlanner.decodeCarryovers(settingsStore.settings.workStudyCarryoverJson)
    }

    private var signature: String {
        [
            wageText.trimmingCharacters(in: .whitespacesAndNewlines),
            jobIdText.trimmingCharacters(in: .whitespacesAndNewlines),
            "\(balanceEnabled)",
            String(format: "%.2f", weeklyCapHours),
            String(format: "%.2f", monthlyCapHours),
        ].joined(separator: "\u{1F}")
    }

    private var isDirty: Bool {
        didInit && baselineSignature != nil && baselineSignature != signature
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("薪酬设置") {
                    HStack {
                        Text("时薪（元/小时）")
                        Spacer()
                        TextField("23.7", text: $wageText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(maxWidth: 120)
                    }
                }

                Section {
                    Toggle("启用削峰填谷与结转", isOn: $balanceEnabled)
                    Stepper(value: $weeklyCapHours, in: 1...40, step: 1) {
                        HStack {
                            Text("周工时上限")
                            Spacer()
                            Text("\(formatHours(weeklyCapHours)) h")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!balanceEnabled)
                    Stepper(value: $monthlyCapHours, in: 1...120, step: 1) {
                        HStack {
                            Text("月工时上限")
                            Spacer()
                            Text("\(formatHours(monthlyCapHours)) h")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!balanceEnabled)
                } header: {
                    Text("工时上限规划")
                } footer: {
                    Text("仅在报送规划层进行削峰填谷与跨月结转，绝不修改本地课表与排班。")
                }

                if !carryovers.isEmpty {
                    Section("结转记录") {
                        ForEach(carryovers) { rec in
                            HStack {
                                Text("\(rec.sourceMonth) → \(rec.targetMonth)")
                                    .font(.subheadline)
                                    .monospacedDigit()
                                Spacer()
                                Text("\(formatHours(rec.hours)) h")
                                    .font(.subheadline)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Button("清空结转记录", role: .destructive) {
                            settingsStore.update { $0.workStudyCarryoverJson = "" }
                        }
                    }
                }

                Section {
                    TextField("留空自动识别在岗岗位", text: $jobIdText)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("岗位申请 ID（可选）")
                } footer: {
                    Text("默认自动从学工系统获取当前在岗的勤工助学岗位 ID；仅当存在多个岗位时需手动指定。")
                }
            }
            .gokeKeyboardDoneToolbar()
            .gokeEditorToolbar(
                title: "勤工俭学设置",
                canSave: true,
                isDirty: isDirty,
                onCancel: { dismiss() },
                onSave: { saveSettings() }
            )
            .onAppear {
                guard !didInit else { return }
                didInit = true
                let s = settingsStore.settings
                wageText = String(format: "%.1f", s.workStudyHourlyWage)
                jobIdText = s.workStudyJobId
                balanceEnabled = s.workStudyBalanceEnabled
                weeklyCapHours = max(1, s.workStudyWeeklyCapHours)
                monthlyCapHours = max(1, s.workStudyMonthlyCapHours)
                baselineSignature = signature
            }
        }
    }

    private func saveSettings() {
        let parsedWage = Double(wageText.trimmingCharacters(in: .whitespacesAndNewlines))
        let safeWage = (parsedWage ?? AppSettings.defaultWorkStudyHourlyWage)
        let cleanJob = jobIdText.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeWeekly = max(1, weeklyCapHours)
        let safeMonthly = max(safeWeekly, monthlyCapHours)
        settingsStore.update { s in
            if safeWage > 0 {
                s.workStudyHourlyWage = safeWage
            }
            s.workStudyJobId = cleanJob
            s.workStudyBalanceEnabled = balanceEnabled
            s.workStudyWeeklyCapHours = safeWeekly
            s.workStudyMonthlyCapHours = safeMonthly
        }
        dismiss()
    }
}

// MARK: - Formatting Helpers

private func formatHours(_ hours: Double) -> String {
    let rounded = (hours * 100).rounded() / 100
    if abs(rounded - rounded.rounded()) < 1e-4 {
        return String(format: "%.0f", rounded)
    }
    if abs(rounded * 10 - (rounded * 10).rounded()) < 1e-4 {
        return String(format: "%.1f", rounded)
    }
    return String(format: "%.2f", rounded)
}

private func formatCurrency(_ value: Double) -> String {
    String(format: "¥%.2f", max(0, value))
}

private func formatShortDate(_ date: LocalDate) -> String {
    String(format: "%d月%d日", date.month, date.day)
}

private func formatHHMM(_ time: LocalTime) -> String {
    String(format: "%02d:%02d", time.hour, time.minute)
}

private func weekdayChinese(_ dow: Int) -> String {
    switch dow {
    case 1: "周一"
    case 2: "周二"
    case 3: "周三"
    case 4: "周四"
    case 5: "周五"
    case 6: "周六"
    case 7: "周日"
    default: ""
    }
}
