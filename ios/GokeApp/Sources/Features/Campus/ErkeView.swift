import Foundation
import GokeCore
import GokeShared
import SwiftUI

// MARK: - Erke Local Cache Keys

enum ErkeStorageKeys {
    static let stateCache = "app.goke.ios.campus.erkeState.v1"
}

extension Notification.Name {
    static let gokeCampusErkeCacheDidChange = Notification.Name("app.goke.ios.campus.erkeCacheDidChange")
}

// MARK: - ErkeView (Second Classroom / 第二课堂)

public struct ErkeView: View {
    private enum Segment: String, CaseIterable, Identifiable {
        case overview = "学时统计"
        case myActivities = "我的活动"
        case square = "活动广场"

        var id: String { rawValue }
    }

    private enum SquareStatusFilter: String, CaseIterable, Identifiable {
        case all = ""
        case enrolling = "报名中"
        case ongoing = "进行中"
        case ended = "已结束"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: "全部"
            case .enrolling: "报名中"
            case .ongoing: "进行中"
            case .ended: "已结束"
            }
        }
    }

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme

    @State private var segment: Segment = .overview
    @State private var state: ErkeState = ErkeState()
    @State private var squarePage: ErkeActivityPage = ErkeActivityPage()
    @State private var squareStatusFilter: SquareStatusFilter = .all
    @State private var searchText: String = ""
    @State private var isLoadingSquare: Bool = false
    @State private var isLoadingMoreMy: Bool = false
    @State private var isLoadingMoreSquare: Bool = false
    @State private var isAuthenticatedSession: Bool = false
    @State private var showAllRecords: Bool = false

    @State private var showLoginSheet: Bool = false
    @State private var showLogoutConfirm: Bool = false
    @State private var selectedActivity: ErkeActivity?
    @State private var errorMessage: String?

    public init() {}

    private var isSupported: Bool {
        container.erkeClient.isSupported
    }

    private var hasData: Bool {
        state.overview != nil || !state.modules.isEmpty || !state.myActivities.isEmpty
    }

    public var body: some View {
        VStack(spacing: 0) {
            Picker("第二课堂视图", selection: $segment) {
                ForEach(Segment.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, GokeSpacing.md)
            .padding(.vertical, GokeSpacing.xs)

            List {
                if !isSupported {
                    unsupportedBannerSection
                }

                if let errorMessage, !errorMessage.isEmpty {
                    errorBannerSection(errorMessage)
                }

                switch segment {
                case .overview:
                    overviewContent
                case .myActivities:
                    myActivitiesContent
                case .square:
                    squareContent
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .refreshable {
                await refreshCurrentSegment(allowInteractiveLogin: false)
            }
        }
        .gokeRootScreen(background: .grouped)
        .gokeDetailScreen(title: "第二课堂")
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: segment == .square ? "搜索广场活动" : "筛选活动名称或主办方"
        )
        .onSubmit(of: .search) {
            if segment == .square {
                Task { await loadSquare(page: 1, append: false) }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task { await refreshCurrentSegment(allowInteractiveLogin: true) }
                } label: {
                    if state.phase == .loading || isLoadingSquare {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(state.phase == .loading || isLoadingSquare || !isSupported)
                .accessibilityLabel("刷新第二课堂")

                Menu {
                    Button {
                        showLoginSheet = true
                    } label: {
                        Label(isAuthenticatedSession ? "切换账号" : "登录账号", systemImage: "person.badge.key")
                    }
                    .disabled(!isSupported)

                    if isAuthenticatedSession || hasData {
                        Button(role: .destructive) {
                            showLogoutConfirm = true
                        } label: {
                            Label("退出登录并清除缓存", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("更多操作")
            }
        }
        .sheet(isPresented: $showLoginSheet) {
            ErkeLoginSheet {
                isAuthenticatedSession = true
                Task { await refreshDashboardAndMyActivities() }
            }
            .gokeSheet(detents: [.medium, .large])
        }
        .sheet(item: $selectedActivity) { activity in
            ErkeActivityDetailSheet(
                activity: activity,
                onApplied: {
                    Task { await refreshDashboardAndMyActivities() }
                }
            )
            .gokeSheet(detents: [.large])
        }
        .confirmationDialog("退出第二课堂登录", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
            Button("退出并清除本地缓存", role: .destructive) {
                Task { await logout() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将移除已保存的第二课堂登录令牌与本地学时缓存。")
        }
        .onChange(of: segment) { _, next in
            if next == .square && squarePage.items.isEmpty && isSupported && isAuthenticatedSession {
                Task { await loadSquare(page: 1, append: false) }
            }
        }
        .onChange(of: squareStatusFilter) { _, _ in
            if segment == .square && isSupported && isAuthenticatedSession {
                Task { await loadSquare(page: 1, append: false) }
            }
        }
        .task {
            loadCachedState()
            await bootstrapSessionIfPossible()
        }
    }

    // MARK: - Banners

    private var unsupportedBannerSection: some View {
        Section {
            Label {
                Text("当前半开源构建未包含第二课堂私有协议适配器，仅支持界面预览；请使用官方安装包。")
                    .font(.subheadline)
                    .foregroundStyle(theme.ink)
            } icon: {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(theme.accent)
            }
        }
        .listRowBackground(theme.surface)
    }

    private func errorBannerSection(_ message: String) -> some View {
        Section {
            Label {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(theme.error)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(theme.error)
            }
        }
        .listRowBackground(theme.errorContainer)
    }

    // MARK: - Overview Segment

    @ViewBuilder
    private var overviewContent: some View {
        if let overview = state.overview {
            Section {
                VStack(alignment: .leading, spacing: GokeSpacing.md) {
                    HStack(alignment: .lastTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("累计获得学时")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text(Self.formatPeriods(overview.totalPeriods))
                                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(theme.accent)
                                Text("学时")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer()

                        HStack(spacing: GokeSpacing.lg) {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("\(overview.activitiesCount)")
                                    .font(.system(.headline, design: .rounded, weight: .semibold))
                                    .monospacedDigit()
                                Text("参与活动")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            if overview.canUseLabour || overview.labourPeriods > 0 {
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(Self.formatPeriods(overview.labourPeriods))
                                        .font(.system(.headline, design: .rounded, weight: .semibold))
                                        .monospacedDigit()
                                    Text("劳动学时")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    let totalRequired = state.modules.reduce(0.0) { $0 + max(0, $1.minPeriods) }
                    if totalRequired > 0 {
                        let ratio = min(max(overview.totalPeriods / totalRequired, 0.0), 1.0)
                        VStack(alignment: .leading, spacing: 4) {
                            ProgressView(value: ratio)
                                .tint(ratio >= 1.0 ? theme.success : theme.accent)
                            HStack {
                                Text("各模块最低要求合计 \(Self.formatPeriods(totalRequired)) 学时")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(Int((ratio * 100).rounded()))%")
                                    .font(.caption.weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(ratio >= 1.0 ? theme.success : theme.accent)
                            }
                        }
                    }

                    let metaParts = [overview.studentName, overview.collegeName, overview.majorName]
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    if !metaParts.isEmpty {
                        Text(metaParts.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .padding(.vertical, GokeSpacing.xs)
            } footer: {
                if let ts = state.lastSyncAt {
                    Text("上次同步：\(CampusHelpers.formatTimestamp(ts))")
                }
            }

            if !state.modules.isEmpty {
                Section("五大模块进度") {
                    ForEach(state.modules) { module in
                        moduleProgressRow(module)
                    }
                }
            }

            if !state.periodRecords.isEmpty {
                let visibleRecords = showAllRecords
                    ? state.periodRecords
                    : Array(state.periodRecords.prefix(8))
                Section("学时记录（\(state.periodRecords.count)）") {
                    ForEach(visibleRecords) { record in
                        periodRecordRow(record)
                    }
                    if state.periodRecords.count > 8 {
                        Button(showAllRecords ? "收起记录" : "展开全部 \(state.periodRecords.count) 条记录") {
                            showAllRecords.toggle()
                        }
                        .foregroundStyle(theme.accent)
                    }
                }
            }
        } else {
            emptyStateSection(
                title: isSupported ? "尚未同步第二课堂数据" : "暂无本地缓存",
                subtitle: isSupported ? "登录统一身份认证后可查看学时进度、已报活动与活动广场。" : "当前构建未包含适配器，无法在线同步。"
            )
        }
    }

    private func moduleProgressRow(_ module: ErkeModuleProgress) -> some View {
        let target = max(module.minPeriods, 0.0)
        let isMet = target > 0 && module.earnedPeriods >= target
        let progressTotal = max(target, module.maxPeriods, module.earnedPeriods, 1.0)
        let clampedValue = min(max(module.earnedPeriods, 0.0), progressTotal)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(module.name)
                    .font(.body)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    Text(Self.formatPeriods(module.earnedPeriods))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(isMet ? theme.success : theme.accent)
                    if target > 0 {
                        Text("/ \(Self.formatPeriods(target)) 学时")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } else {
                        Text("学时")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            ProgressView(value: clampedValue, total: progressTotal)
                .tint(isMet ? theme.success : theme.accent)

            if module.maxCredit > 0 || module.maxPeriods > 0 {
                HStack {
                    if module.maxPeriods > 0 {
                        Text("上限 \(Self.formatPeriods(module.maxPeriods)) 学时")
                    }
                    if module.maxCredit > 0 {
                        Text("最高 \(Self.formatPeriods(module.maxCredit)) 学分")
                    }
                    Spacer()
                    if isMet {
                        Text("已达标")
                            .foregroundStyle(theme.success)
                    }
                }
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func periodRecordRow(_ record: ErkePeriodRecord) -> some View {
        LabeledContent {
            Text("+\(Self.formatPeriods(record.periods))")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(theme.accent)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(record.activityName.isEmpty ? "学时记录" : record.activityName)
                    .font(.body)
                    .lineLimit(2)
                let meta = [record.termLabel, record.sourceType, record.createdAtText]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                if !meta.isEmpty {
                    Text(meta)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    // MARK: - My Activities Segment

    private var filteredMyActivities: [ErkeActivity] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return state.myActivities }
        return state.myActivities.filter {
            $0.name.lowercased().contains(q)
                || $0.host.lowercased().contains(q)
                || $0.groupName.lowercased().contains(q)
                || $0.address.lowercased().contains(q)
        }
    }

    @ViewBuilder
    private var myActivitiesContent: some View {
        if filteredMyActivities.isEmpty {
            emptyStateSection(
                title: state.myActivities.isEmpty ? "暂无我的活动" : "未找到匹配活动",
                subtitle: state.myActivities.isEmpty ? "已报名或参与过的第二课堂活动会显示在这里。" : "请尝试调整搜索关键词。"
            )
        } else {
            Section("我的活动（\(state.myActivitiesTotal > 0 ? state.myActivitiesTotal : filteredMyActivities.count)）") {
                ForEach(filteredMyActivities) { activity in
                    Button {
                        selectedActivity = activity
                    } label: {
                        activityRow(activity)
                    }
                    .tint(.primary)
                }

                if state.myActivitiesPage < state.myActivitiesLastPage {
                    Button {
                        Task { await loadMoreMyActivities() }
                    } label: {
                        HStack {
                            Spacer()
                            if isLoadingMoreMy {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("加载更多")
                                    .foregroundStyle(theme.accent)
                            }
                            Spacer()
                        }
                    }
                    .disabled(isLoadingMoreMy)
                }
            }
        }
    }

    // MARK: - Square Segment

    @ViewBuilder
    private var squareContent: some View {
        Section {
            Picker("活动状态", selection: $squareStatusFilter) {
                ForEach(SquareStatusFilter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.segmented)
        }

        if squarePage.items.isEmpty {
            if isLoadingSquare {
                Section {
                    HStack {
                        Spacer()
                        ProgressView("加载活动广场…")
                        Spacer()
                    }
                    .padding(.vertical, GokeSpacing.md)
                }
            } else {
                emptyStateSection(
                    title: "暂无广场活动",
                    subtitle: isSupported ? "下拉刷新或登录账号后浏览近期可报名的第二课堂活动。" : "当前半开源构建未包含适配器。"
                )
            }
        } else {
            Section("活动广场（\(squarePage.total > 0 ? squarePage.total : squarePage.items.count)）") {
                ForEach(squarePage.items) { activity in
                    Button {
                        selectedActivity = activity
                    } label: {
                        activityRow(activity)
                    }
                    .tint(.primary)
                }

                if squarePage.hasMore {
                    Button {
                        Task { await loadSquare(page: squarePage.currentPage + 1, append: true) }
                    } label: {
                        HStack {
                            Spacer()
                            if isLoadingMoreSquare {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("加载更多")
                                    .foregroundStyle(theme.accent)
                            }
                            Spacer()
                        }
                    }
                    .disabled(isLoadingMoreSquare)
                }
            }
        }
    }

    private func activityRow(_ activity: ErkeActivity) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: GokeSpacing.sm) {
                Text(activity.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                statusBadge(for: activity)
            }

            HStack(spacing: GokeSpacing.sm) {
                if activity.periods > 0 {
                    Text("\(Self.formatPeriods(activity.periods)) 学时")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(theme.accent)
                }
                if !activity.groupName.isEmpty {
                    Text(activity.groupName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if activity.applyLimit > 0 {
                    Text("\(activity.enrolledCount)/\(activity.applyLimit) 人")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            let timeText = [activity.startedAtText, activity.endedAtText]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ~ ")
            if !timeText.isEmpty {
                Label(timeText, systemImage: "clock")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if !activity.address.isEmpty {
                Label(activity.address, systemImage: "mappin.and.ellipse")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func statusBadge(for activity: ErkeActivity) -> some View {
        let label: String = {
            if !activity.applyStatus.isEmpty { return activity.applyStatus }
            if !activity.activityStatus.isEmpty { return activity.activityStatus }
            return ""
        }()
        if !label.isEmpty {
            let tint: Color = {
                if label.contains("已报名") || label.contains("通过") || label.contains("已录取") {
                    return theme.success
                }
                if label.contains("报名中") || label.contains("可报名") {
                    return theme.accent
                }
                if label.contains("满") || label.contains("结束") || label.contains("驳回") {
                    return .secondary
                }
                return theme.accent
            }()
            Text(label)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(tint.opacity(0.14), in: Capsule())
                .foregroundStyle(tint)
        }
    }

    private func emptyStateSection(title: String, subtitle: String) -> some View {
        Section {
            ContentUnavailableView {
                Label(title, systemImage: "star.circle")
            } description: {
                Text(subtitle)
            } actions: {
                if isSupported {
                    Button("登录并同步") {
                        showLoginSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .listRowBackground(Color.clear)
        }
    }

    // MARK: - Networking & Session

    private func loadCachedState() {
        let defaults = container.appGroup.userDefaults
        guard let data = defaults.data(forKey: ErkeStorageKeys.stateCache),
              let decoded = try? MintJSON.makeDecoder().decode(ErkeState.self, from: data)
        else {
            return
        }
        state = decoded
    }

    private func persistState(_ next: ErkeState) {
        let defaults = container.appGroup.userDefaults
        if let data = try? MintJSON.makeEncoder().encode(next) {
            defaults.set(data, forKey: ErkeStorageKeys.stateCache)
            NotificationCenter.default.post(name: .gokeCampusErkeCacheDidChange, object: nil)
        }
    }

    private func bootstrapSessionIfPossible() async {
        guard isSupported else { return }
        let creds = await container.erkeCredentials()
        if let token = creds.token, !token.isEmpty {
            await container.erkeClient.restoreToken(token)
            isAuthenticatedSession = true
            await refreshDashboardAndMyActivities()
            return
        }
        if let account = creds.account, let password = creds.password, !account.isEmpty, !password.isEmpty {
            do {
                let token = try await container.erkeClient.login(username: account, password: password)
                await container.saveErkeCredentials(account: account, password: password, token: token)
                isAuthenticatedSession = true
                await refreshDashboardAndMyActivities()
            } catch {
                if !hasData {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func refreshCurrentSegment(allowInteractiveLogin: Bool) async {
        guard isSupported else { return }
        if !isAuthenticatedSession {
            let creds = await container.erkeCredentials()
            if let token = creds.token, !token.isEmpty {
                await container.erkeClient.restoreToken(token)
                isAuthenticatedSession = true
            } else if let account = creds.account, let password = creds.password, !account.isEmpty, !password.isEmpty {
                do {
                    let token = try await container.erkeClient.login(username: account, password: password)
                    await container.saveErkeCredentials(account: account, password: password, token: token)
                    isAuthenticatedSession = true
                } catch {
                    errorMessage = error.localizedDescription
                    if allowInteractiveLogin { showLoginSheet = true }
                    return
                }
            } else {
                if allowInteractiveLogin { showLoginSheet = true }
                return
            }
        }

        if segment == .square {
            await loadSquare(page: 1, append: false)
        } else {
            await refreshDashboardAndMyActivities()
        }
    }

    private func refreshDashboardAndMyActivities() async {
        guard isSupported else { return }
        state.phase = .loading
        errorMessage = nil
        do {
            async let overviewTask = container.erkeClient.fetchOverview()
            async let modulesTask = container.erkeClient.fetchModules()
            async let recordsTask = container.erkeClient.fetchPeriodRecords()
            async let myPageTask = container.erkeClient.fetchMyActivities(page: 1, query: "")

            let (overview, modules, records, myPage) = try await (
                overviewTask,
                modulesTask,
                recordsTask,
                myPageTask
            )

            let updated = ErkeState(
                overview: overview,
                modules: modules,
                periodRecords: records,
                myActivities: myPage.items,
                myActivitiesTotal: myPage.total,
                myActivitiesPage: myPage.currentPage,
                myActivitiesLastPage: myPage.lastPage,
                phase: .idle,
                message: nil,
                lastSyncAt: Int64(Date().timeIntervalSince1970 * 1000)
            )
            state = updated
            persistState(updated)
        } catch let err as ErkeError where err.kind == .session || err.kind == .credentials {
            if await trySilentRelogin() {
                await refreshDashboardAndMyActivities()
            } else {
                state.phase = .error
                errorMessage = err.localizedDescription
                showLoginSheet = true
            }
        } catch {
            state.phase = .error
            errorMessage = error.localizedDescription
        }
    }

    private func loadMoreMyActivities() async {
        guard isSupported, !isLoadingMoreMy else { return }
        isLoadingMoreMy = true
        defer { isLoadingMoreMy = false }
        let nextPage = state.myActivitiesPage + 1
        do {
            let page = try await container.erkeClient.fetchMyActivities(page: nextPage, query: "")
            var existingIds = Set(state.myActivities.map(\.id))
            let newItems = page.items.filter { existingIds.insert($0.id).inserted }
            state.myActivities.append(contentsOf: newItems)
            state.myActivitiesPage = page.currentPage
            state.myActivitiesLastPage = page.lastPage
            state.myActivitiesTotal = max(state.myActivitiesTotal, page.total)
            persistState(state)
        } catch {
            actions.showToast(message: "加载更多失败：\(error.localizedDescription)")
        }
    }

    private func loadSquare(page: Int, append: Bool) async {
        guard isSupported else { return }
        if append {
            guard !isLoadingMoreSquare else { return }
            isLoadingMoreSquare = true
        } else {
            isLoadingSquare = true
        }
        defer {
            isLoadingSquare = false
            isLoadingMoreSquare = false
        }
        errorMessage = nil
        do {
            let fetched = try await container.erkeClient.fetchSquareActivities(
                page: page,
                query: searchText.trimmingCharacters(in: .whitespacesAndNewlines),
                status: squareStatusFilter.rawValue,
                sortType: nil
            )
            if append {
                var seen = Set(squarePage.items.map(\.id))
                let merged = squarePage.items + fetched.items.filter { seen.insert($0.id).inserted }
                squarePage = ErkeActivityPage(
                    items: merged,
                    currentPage: fetched.currentPage,
                    lastPage: fetched.lastPage,
                    total: fetched.total
                )
            } else {
                squarePage = fetched
            }
        } catch let err as ErkeError where err.kind == .session || err.kind == .credentials {
            if await trySilentRelogin() {
                await loadSquare(page: page, append: append)
            } else {
                errorMessage = err.localizedDescription
                showLoginSheet = true
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func trySilentRelogin() async -> Bool {
        let creds = await container.erkeCredentials()
        guard let account = creds.account, let password = creds.password,
              !account.isEmpty, !password.isEmpty
        else {
            return false
        }
        do {
            let token = try await container.erkeClient.login(username: account, password: password)
            await container.saveErkeCredentials(account: account, password: password, token: token)
            isAuthenticatedSession = true
            return true
        } catch {
            return false
        }
    }

    private func logout() async {
        await container.clearErkeCredentials()
        isAuthenticatedSession = false
        state = ErkeState()
        squarePage = ErkeActivityPage()
        errorMessage = nil
        container.appGroup.userDefaults.removeObject(forKey: ErkeStorageKeys.stateCache)
        NotificationCenter.default.post(name: .gokeCampusErkeCacheDidChange, object: nil)
        actions.showToast(message: "已退出第二课堂登录")
    }

    static func formatPeriods(_ value: Double) -> String {
        if value.rounded() == value {
            return String(format: "%.0f", value)
        }
        return String(format: "%.1f", value)
    }
}

// MARK: - ErkeLoginSheet

private struct ErkeLoginSheet: View {
    let onSuccess: () -> Void

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.dismiss) private var dismiss

    @State private var account: String = ""
    @State private var password: String = ""
    @State private var isSubmitting: Bool = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("学号") {
                        TextField("统一身份认证学号", text: $account)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.asciiCapable)
                            .textContentType(.username)
                    }
                    LabeledContent("密码") {
                        SecureField("统一身份认证密码", text: $password)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .textContentType(.password)
                    }
                } header: {
                    Text("统一身份认证登录")
                } footer: {
                    Text("凭据仅加密保存在本机系统钥匙串中，用于自动续期第二课堂令牌。")
                }

                if let errorText {
                    Section {
                        Text(errorText)
                            .font(.subheadline)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button {
                        Task { await submitLogin() }
                    } label: {
                        HStack {
                            Spacer()
                            if isSubmitting {
                                ProgressView().controlSize(.small)
                            }
                            Text(isSubmitting ? "登录中…" : "登录")
                                .font(.body.weight(.semibold))
                            Spacer()
                        }
                    }
                    .disabled(
                        isSubmitting
                            || account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || password.isEmpty
                    )
                }
            }
            .navigationTitle("登录第二课堂")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .task {
                let creds = await container.erkeCredentials()
                if account.isEmpty, let savedAccount = creds.account {
                    account = savedAccount
                }
                if password.isEmpty, let savedPassword = creds.password {
                    password = savedPassword
                }
            }
        }
    }

    private func submitLogin() async {
        let trimmedAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccount.isEmpty, !password.isEmpty else { return }
        isSubmitting = true
        errorText = nil
        defer { isSubmitting = false }
        do {
            let token = try await container.erkeClient.login(username: trimmedAccount, password: password)
            await container.saveErkeCredentials(account: trimmedAccount, password: password, token: token)
            actions.showToast(message: "第二课堂登录成功")
            onSuccess()
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - ErkeActivityDetailSheet

private struct ErkeActivityDetailSheet: View {
    let activity: ErkeActivity
    let onApplied: () -> Void

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var detail: ErkeActivityDetail?
    @State private var isLoading: Bool = false
    @State private var isApplying: Bool = false
    @State private var loadError: String?

    private var active: ErkeActivity {
        detail?.activity ?? activity
    }

    private var eventId: String {
        "erke-activity/\(active.id)"
    }

    private var isAlreadyInCalendar: Bool {
        container.liveSnapshot.events.contains { $0.id == eventId && $0.deletedAt == nil }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: GokeSpacing.sm) {
                        Text(active.name)
                            .font(.headline)
                        HStack(spacing: GokeSpacing.sm) {
                            if active.periods > 0 {
                                Text("\(ErkeView.formatPeriods(active.periods)) 学时")
                                    .font(.caption.weight(.semibold))
                                    .monospacedDigit()
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(theme.accent.opacity(0.14), in: Capsule())
                                    .foregroundStyle(theme.accent)
                            }
                            if !active.groupName.isEmpty {
                                Text(active.groupName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }

                Section("活动信息") {
                    if !active.host.isEmpty {
                        LabeledContent("主办方", value: active.host)
                    }
                    if !active.startedAtText.isEmpty || !active.endedAtText.isEmpty {
                        LabeledContent("活动时间") {
                            Text([active.startedAtText, active.endedAtText].filter { !$0.isEmpty }.joined(separator: " ~ "))
                                .monospacedDigit()
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    if !active.address.isEmpty {
                        LabeledContent("活动地点", value: active.address)
                    }
                    if !active.applyStartedAtText.isEmpty || !active.applyEndedAtText.isEmpty {
                        LabeledContent("报名时间") {
                            Text([active.applyStartedAtText, active.applyEndedAtText].filter { !$0.isEmpty }.joined(separator: " ~ "))
                                .monospacedDigit()
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    if active.applyLimit > 0 {
                        LabeledContent("报名人数") {
                            Text("\(active.enrolledCount) / \(active.applyLimit)")
                                .monospacedDigit()
                        }
                    }
                    if let detail {
                        if !detail.departmentName.isEmpty {
                            LabeledContent("负责部门", value: detail.departmentName)
                        }
                        if !detail.participateWay.isEmpty {
                            LabeledContent("参与方式", value: detail.participateWay)
                        }
                    }
                }

                if let content = detail?.content, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section("活动详情") {
                        Text(content)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                    }
                }

                if let records = detail?.participateRecords, !records.isEmpty {
                    Section("参与记录") {
                        ForEach(records) { rec in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(rec.startedAtText.isEmpty ? "参与记录" : rec.startedAtText)
                                        .font(.subheadline)
                                        .monospacedDigit()
                                    Spacer()
                                    if rec.periods > 0 {
                                        Text("+\(ErkeView.formatPeriods(rec.periods)) 学时")
                                            .font(.caption.weight(.semibold))
                                            .monospacedDigit()
                                            .foregroundStyle(theme.accent)
                                    }
                                }
                                if !rec.remark.isEmpty {
                                    Text(rec.remark)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                if let loadError {
                    Section {
                        Text(loadError)
                            .font(.caption)
                            .foregroundStyle(theme.error)
                    }
                }

                Section {
                    if container.erkeClient.isSupported && detail?.isApplied != true {
                        Button {
                            Task { await applyNow() }
                        } label: {
                            HStack {
                                Spacer()
                                if isApplying {
                                    ProgressView().controlSize(.small)
                                }
                                Text(isApplying ? "提交报名中…" : "一键报名")
                                    .font(.body.weight(.semibold))
                                Spacer()
                            }
                        }
                        .disabled(isApplying)
                    }

                    Button {
                        Task { await addToCalendar() }
                    } label: {
                        HStack {
                            Spacer()
                            Label(
                                isAlreadyInCalendar ? "更新日历日程" : "添加到日历",
                                systemImage: "calendar.badge.plus"
                            )
                            Spacer()
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("活动详情")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                if isLoading {
                    ToolbarItem(placement: .topBarTrailing) {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .task {
                await loadDetail()
            }
        }
    }

    private func loadDetail() async {
        guard container.erkeClient.isSupported else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            detail = try await container.erkeClient.fetchActivityDetail(activityId: activity.id)
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func applyNow() async {
        isApplying = true
        defer { isApplying = false }
        do {
            let msg = try await container.erkeClient.applyActivity(activityId: active.id)
            actions.showToast(message: msg.isEmpty ? "报名请求已提交" : msg)
            detail?.isApplied = true
            onApplied()
        } catch {
            actions.showToast(message: "报名失败：\(error.localizedDescription)")
        }
    }

    private func addToCalendar() async {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let startLdt: LocalDateTime
        let endLdt: LocalDateTime

        if let sMs = active.startedAtMillis {
            startLdt = LocalDateTime.fromDate(Date(timeIntervalSince1970: TimeInterval(sMs) / 1000.0))
        } else if let parsed = Self.parseDateTime(active.startedAtText) ?? Self.parseDateTime(active.startedAtIso) {
            startLdt = parsed
        } else {
            startLdt = LocalDate.today().atTime(hour: 9, minute: 0)
        }

        if let eMs = active.endedAtMillis {
            endLdt = LocalDateTime.fromDate(Date(timeIntervalSince1970: TimeInterval(eMs) / 1000.0))
        } else if let parsed = Self.parseDateTime(active.endedAtText) ?? Self.parseDateTime(active.endedAtIso) {
            endLdt = parsed
        } else {
            endLdt = LocalDateTime.fromDate(startLdt.toDate().addingTimeInterval(3600))
        }

        // Enforce DESIGN.md <=3h focus-block rule: cross-day or >3h activities become all-day events.
        let durationSeconds = endLdt.toDate().timeIntervalSince(startLdt.toDate())
        let isAllDay = startLdt.date != endLdt.date || durationSeconds > 3 * 3600 || durationSeconds <= 0

        let noteParts = [
            active.groupName.isEmpty ? nil : "模块：\(active.groupName)",
            active.periods > 0 ? "学时：\(ErkeView.formatPeriods(active.periods))" : nil,
            active.host.isEmpty ? nil : "主办：\(active.host)",
        ].compactMap { $0 }

        let newEvent = Event(
            id: eventId,
            title: active.name,
            start: startLdt,
            end: endLdt >= startLdt ? endLdt : startLdt,
            allDay: isAllDay,
            location: active.address,
            note: noteParts.joined(separator: "\n"),
            colorIndex: 1,
            category: "第二课堂",
            source: .MANUAL,
            updatedAt: nowMs
        )

        let existing = container.liveSnapshot.events.first { $0.id == eventId && $0.deletedAt == nil }
        let change: Change = if let existing {
            .modify(before: .event(existing), after: .event(newEvent))
        } else {
            .add(after: .event(newEvent))
        }

        let cs = ChangeSet(
            description: "添加第二课堂活动：\(active.name)",
            source: .MANUAL,
            createdAt: nowMs,
            changes: [change]
        )
        _ = await actions.commit(cs, label: existing == nil ? "已添加到日历" : "已更新日历日程")
    }

    private static func parseDateTime(_ raw: String) -> LocalDateTime? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.replacingOccurrences(of: "T", with: " ")
        let parts = normalized.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let datePart = parts.first,
              let date = LocalDate.parse(String(datePart.prefix(10)))
        else {
            return nil
        }
        if parts.count == 1 {
            return date.atTime(.midnight)
        }
        let timeStr = String(parts[1].prefix(5))
        if let time = LocalTime.parse(timeStr) {
            return date.atTime(time)
        }
        return date.atTime(.midnight)
    }
}
