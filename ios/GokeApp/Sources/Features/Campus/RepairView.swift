import Foundation
import GokeCore
import GokeShared
import SwiftUI
#if canImport(PhotosUI)
    import PhotosUI
#endif
#if canImport(UIKit)
    import UIKit
#endif

// MARK: - Repair Local Cache Keys

enum RepairStorageKeys {
    static let stateCache = "app.goke.ios.campus.repairState.v1"
    static let quickDraftPrefs = "app.goke.ios.campus.repairQuickDraftPrefs.v1"
}

extension Notification.Name {
    static let gokeCampusRepairCacheDidChange = Notification.Name("app.goke.ios.campus.repairCacheDidChange")
}

// MARK: - RepairView (General Affairs Repair / 校园报修)

public struct RepairView: View {
    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.openURL) private var openURL

    private static let repairPortalURL = URL(string: "http://hqgl.gdut.edu.cn/wechat/")!

    @State private var state: RepairState = RepairState()
    @State private var prefs: RepairQuickDraftPrefs = RepairQuickDraftPrefs()
    @State private var isAuthenticatedSession: Bool = false
    @State private var bannerError: MappedGokeError?

    @State private var showLoginSheet: Bool = false
    @State private var showLogoutConfirm: Bool = false
    @State private var showSubmitSheet: Bool = false
    @State private var showCleartextConsentAlert: Bool = false
    @State private var pendingConsentOpenSubmit: Bool = false
    @State private var selectedOrder: RepairOrder?

    public init() {}

    private var isSupported: Bool {
        container.repairClient.isSupported
    }

    private var activeOrders: [RepairOrder] {
        state.orders.filter { $0.isEffectivelyActive(locallyCompletedIds: prefs.locallyCompletedOrderIds) }
    }

    private var historyOrders: [RepairOrder] {
        state.orders.filter { !$0.isEffectivelyActive(locallyCompletedIds: prefs.locallyCompletedOrderIds) }
    }

    public var body: some View {
        List {
            if !isSupported {
                unsupportedBannerSection
            } else if !isAuthenticatedSession {
                cleartextNoticeSection
            }

            if let bannerError {
                GokeErrorBannerSection(
                    message: bannerError.message,
                    retryTitle: "重试",
                    onRetry: {
                        Task {
                            if isAuthenticatedSession {
                                await refreshOrders()
                            } else {
                                await requestCleartextSync(openSubmitAfter: false)
                            }
                        }
                    },
                    retryDisabled: state.phase == .loading,
                    secondaryTitle: bannerError.suggestsRelogin ? "重新登录" : nil,
                    onSecondaryAction: bannerError.suggestsRelogin ? { showLoginSheet = true } : nil,
                    diagnosticSource: "Repair",
                    diagnosticDetail: bannerError.diagnosticDetail
                )
            }

            if state.orders.isEmpty {
                emptyOrdersSection
            } else {
                if !activeOrders.isEmpty {
                    Section {
                        ForEach(activeOrders) { order in
                            orderRowButton(order, isHistory: false)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button {
                                        toggleLocalCompleted(orderId: order.id, completed: true)
                                    } label: {
                                        Label("标记完工", systemImage: "checkmark.circle")
                                    }
                                    .tint(theme.accent)
                                }
                        }
                    } header: {
                        Text("进行中（\(activeOrders.count)）")
                    } footer: {
                        Text("提交超过 \(RepairConstants.autoCompleteDays) 天的未完结工单将自动归入历史记录，也可左滑手动标记完工。")
                    }
                }

                if !historyOrders.isEmpty {
                    Section("历史工单（\(historyOrders.count)）") {
                        ForEach(historyOrders) { order in
                            orderRowButton(order, isHistory: true)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    if prefs.locallyCompletedOrderIds.contains(String(order.id)) {
                                        Button {
                                            toggleLocalCompleted(orderId: order.id, completed: false)
                                        } label: {
                                            Label("移回进行中", systemImage: "arrow.uturn.backward")
                                        }
                                        .tint(GokeIconTint.campusTool.color(in: theme))
                                    }
                                }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .gokeRootScreen(background: .grouped)
        .gokeDetailScreen(title: "校园报修")
        .refreshable {
            if isAuthenticatedSession {
                await refreshOrders()
            } else {
                await requestCleartextSync(openSubmitAfter: false)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        if isAuthenticatedSession {
                            await refreshOrders()
                        } else {
                            await requestCleartextSync(openSubmitAfter: false)
                        }
                    }
                } label: {
                    if state.phase == .loading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(state.phase == .loading || !isSupported)
                .accessibilityLabel("刷新报修工单")
            }

            GokeAddToolbarItem(
                label: "新建报修",
                disabled: !isSupported
            ) {
                if !isAuthenticatedSession && isSupported {
                    Task { await requestCleartextSync(openSubmitAfter: true) }
                } else {
                    showSubmitSheet = true
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showLoginSheet = true
                    } label: {
                        Label(isAuthenticatedSession ? "切换账号" : "登录账号", systemImage: "person.badge.key")
                    }
                    .disabled(!isSupported)

                    if isAuthenticatedSession || !state.orders.isEmpty {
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
            RepairLoginSheet {
                isAuthenticatedSession = true
                let openSubmit = pendingConsentOpenSubmit
                pendingConsentOpenSubmit = false
                Task {
                    await refreshOrders()
                    if openSubmit && isAuthenticatedSession {
                        showSubmitSheet = true
                    }
                }
            }
            .gokeSheet(detents: [.medium, .large])
        }
        .sheet(isPresented: $showSubmitSheet) {
            RepairSubmitSheet(
                state: $state,
                prefs: $prefs,
                onPrefsChanged: { savePrefs($0) },
                onSubmitted: {
                    Task { await refreshOrders() }
                }
            )
            .gokeSheet(detents: [.large])
        }
        .sheet(item: $selectedOrder) { order in
            RepairOrderDetailSheet(
                order: order,
                isAuthenticatedSession: isAuthenticatedSession,
                isLocallyCompleted: prefs.locallyCompletedOrderIds.contains(String(order.id)),
                onToggleLocalCompleted: { completed in
                    toggleLocalCompleted(orderId: order.id, completed: completed)
                },
                onMutated: {
                    Task { await refreshOrders() }
                }
            )
            .gokeSheet(detents: [.large])
        }
        .alert("确认使用明文 HTTP 登录？", isPresented: $showCleartextConsentAlert) {
            Button("继续登录") {
                Task { await confirmCleartextLoginAndSync() }
            }
            Button("浏览器打开") {
                pendingConsentOpenSubmit = false
                openURL(Self.repairPortalURL)
            }
            Button("取消", role: .cancel) {
                pendingConsentOpenSubmit = false
            }
        } message: {
            Text("学校后勤报修系统（hqgl.gdut.edu.cn）仅支持未加密的 HTTP 连接，登录时将以明文传输统一身份认证密码。请仅在校园网或可信网络下继续，也可改在浏览器中访问。")
        }
        .confirmationDialog("退出校园报修登录", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
            Button("退出并清除本地缓存", role: .destructive) {
                Task { await logout() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清除本地保存的报修登录凭据与工单缓存。")
        }
        .task {
            loadLocalCache()
        }
    }

    // MARK: - Sections & Rows

    private var unsupportedBannerSection: some View {
        Section {
            Label {
                Text("当前版本暂不支持校园报修在线服务，仅支持界面预览；请使用官方安装包。")
                    .font(.subheadline)
                    .foregroundStyle(theme.ink)
            } icon: {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(theme.accent)
            }
        }
        .listRowBackground(theme.surface)
    }

    private var cleartextNoticeSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Label {
                    Text("学校后勤系统（hqgl.gdut.edu.cn）仅支持未加密的 HTTP 连接。为避免静默明文发送统一认证密码，当前仅展示本地缓存。")
                        .font(.subheadline)
                        .foregroundStyle(theme.ink)
                } icon: {
                    Image(systemName: "lock.open.trianglebadge.exclamationmark")
                        .foregroundStyle(theme.secondary)
                }

                HStack(spacing: 12) {
                    Button("确认并同步") {
                        Task { await requestCleartextSync(openSubmitAfter: false) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(state.phase == .loading)

                    Button("浏览器打开") {
                        openURL(Self.repairPortalURL)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.vertical, 2)
        }
        .listRowBackground(theme.surface)
    }

    private var emptyOrdersSection: some View {
        Section {
            ContentUnavailableView {
                Label(
                    isSupported ? "暂无报修工单" : "暂无本地工单缓存",
                    systemImage: "wrench.and.screwdriver"
                )
            } description: {
                Text(
                    isSupported
                        ? "确认明文 HTTP 风险并登录后可同步历史工单或点击右上角 + 提交新宿舍报修。"
                        : "当前版本暂不支持在线查询或提交报修，请使用官方安装包。"
                )
            } actions: {
                if isSupported {
                    Button(isAuthenticatedSession ? "新建报修" : "确认并同步") {
                        if isAuthenticatedSession {
                            showSubmitSheet = true
                        } else {
                            Task { await requestCleartextSync(openSubmitAfter: false) }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .listRowBackground(Color.clear)
        }
    }

    private func orderRowButton(_ order: RepairOrder, isHistory: Bool) -> some View {
        Button {
            selectedOrder = order
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: GokeSpacing.sm) {
                    Text(order.smallName.isEmpty ? "宿舍报修" : order.smallName)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    orderStatusBadge(order, isHistory: isHistory)
                }

                if !order.content.isEmpty {
                    Text(order.content)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                let location = [order.schoolName, order.buildingName, order.address]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                if !location.isEmpty {
                    Label(location, systemImage: "mappin.and.ellipse")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack {
                    if !order.dateCreated.isEmpty {
                        Text(order.dateCreated)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if order.isAutoCompletedByAge() {
                        Text("超 \(RepairConstants.autoCompleteDays) 天自动归档")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else if prefs.locallyCompletedOrderIds.contains(String(order.id)) {
                        Text("已本地标记完工")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else if !order.workerName.isEmpty {
                        Text("维修师傅：\(order.workerName)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .tint(.primary)
    }

    private func orderStatusBadge(_ order: RepairOrder, isHistory: Bool) -> some View {
        let label: String = {
            if order.isAutoCompletedByAge() || prefs.locallyCompletedOrderIds.contains(String(order.id)) {
                return "已完成"
            }
            return order.statusName.isEmpty ? (isHistory ? "已完成" : "处理中") : order.statusName
        }()

        let tint: Color = {
            if label.contains("取消") || label.contains("已完成") || label.contains("已完工") || label.contains("已评价") {
                return .secondary
            }
            if label.contains("待评价") {
                return theme.secondary
            }
            if label.contains("维修") || label.contains("派单") || label.contains("受理") {
                return GokeIconTint.campusTool.color(in: theme)
            }
            return theme.accent
        }()

        return Text(label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.14), in: Capsule())
            .foregroundStyle(tint)
    }

    // MARK: - Persistence & Networking

    private func loadLocalCache() {
        let defaults = container.appGroup.userDefaults
        if let data = defaults.data(forKey: RepairStorageKeys.stateCache),
            let decoded = try? MintJSON.makeDecoder().decode(RepairState.self, from: data)
        {
            state = decoded
        }
        if let data = defaults.data(forKey: RepairStorageKeys.quickDraftPrefs),
            let decoded = try? MintJSON.makeDecoder().decode(RepairQuickDraftPrefs.self, from: data)
        {
            prefs = decoded
        }
    }

    private func persistState(_ next: RepairState) {
        let defaults = container.appGroup.userDefaults
        if let data = try? MintJSON.makeEncoder().encode(next) {
            defaults.set(data, forKey: RepairStorageKeys.stateCache)
            NotificationCenter.default.post(name: .gokeCampusRepairCacheDidChange, object: nil)
        }
    }

    private func savePrefs(_ next: RepairQuickDraftPrefs) {
        prefs = next
        let defaults = container.appGroup.userDefaults
        if let data = try? MintJSON.makeEncoder().encode(next) {
            defaults.set(data, forKey: RepairStorageKeys.quickDraftPrefs)
            NotificationCenter.default.post(name: .gokeCampusRepairCacheDidChange, object: nil)
        }
    }

    private func toggleLocalCompleted(orderId: Int, completed: Bool) {
        var next = prefs
        if completed {
            next.locallyCompletedOrderIds.insert(String(orderId))
        } else {
            next.locallyCompletedOrderIds.remove(String(orderId))
        }
        savePrefs(next)
        actions.showToast(message: completed ? "已标记为本地完工" : "已移回进行中")
    }

    private func requestCleartextSync(openSubmitAfter: Bool) async {
        guard isSupported else { return }
        let creds = await container.repairCredentials()
        if let account = creds.account, let password = creds.password,
            !account.isEmpty, !password.isEmpty
        {
            pendingConsentOpenSubmit = openSubmitAfter
            showCleartextConsentAlert = true
        } else {
            pendingConsentOpenSubmit = openSubmitAfter
            showLoginSheet = true
        }
    }

    private func confirmCleartextLoginAndSync() async {
        guard isSupported else { return }
        let openSubmit = pendingConsentOpenSubmit
        pendingConsentOpenSubmit = false
        let creds = await container.repairCredentials()
        guard let account = creds.account, let password = creds.password,
            !account.isEmpty, !password.isEmpty
        else {
            showLoginSheet = true
            return
        }
        state.phase = .loading
        bannerError = nil
        do {
            try await container.repairClient.login(
                username: account,
                password: password,
                allowCleartextLogin: true
            )
            isAuthenticatedSession = true
            await refreshOrders()
            if openSubmit && isAuthenticatedSession {
                showSubmitSheet = true
            }
        } catch {
            isAuthenticatedSession = false
            state.phase = .error
            bannerError = GokeErrorMapper.map(error)
        }
    }

    private func refreshOrders() async {
        guard isSupported, isAuthenticatedSession else { return }

        state.phase = .loading
        bannerError = nil
        do {
            let orders = try await container.repairClient.fetchOrders()
            var updated = state
            updated.orders = orders
            updated.phase = .idle
            updated.message = nil
            updated.lastSyncAt = Int64(Date().timeIntervalSince1970 * 1000)
            state = updated
            persistState(updated)
        } catch let err as RepairError where err.kind == .session || err.kind == .credentials {
            isAuthenticatedSession = false
            state.phase = .error
            bannerError = GokeErrorMapper.map(err)
        } catch {
            state.phase = .error
            bannerError = GokeErrorMapper.map(error)
        }
    }

    private func logout() async {
        await container.clearRepairCredentials()
        isAuthenticatedSession = false
        state = RepairState()
        bannerError = nil
        container.appGroup.userDefaults.removeObject(forKey: RepairStorageKeys.stateCache)
        NotificationCenter.default.post(name: .gokeCampusRepairCacheDidChange, object: nil)
        actions.showToast(message: "已退出校园报修登录")
    }
}

// MARK: - RepairLoginSheet

private struct RepairLoginSheet: View {
    let onSuccess: () -> Void

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var account: String = ""
    @State private var password: String = ""
    @State private var isSubmitting: Bool = false
    @State private var showCleartextConfirm: Bool = false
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
                    Text("提示：后勤报修系统（hqgl.gdut.edu.cn）仅支持未加密的 HTTP 连接，登录时将以明文传输统一身份认证密码。请仅在校园网或可信网络下登录；凭据加密保存在本机钥匙串中。")
                }

                if let errorText {
                    Section {
                        Text(errorText)
                            .font(.subheadline)
                            .foregroundStyle(theme.error)
                    }
                }

                Section {
                    Button {
                        showCleartextConfirm = true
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
            .scrollDismissesKeyboard(.interactively)
            .gokeKeyboardDoneToolbar()
            .navigationTitle("登录校园报修")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .alert("确认使用明文 HTTP 登录？", isPresented: $showCleartextConfirm) {
                Button("继续登录") {
                    Task { await submitLogin() }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("登录请求将通过未加密的 HTTP 发送至 hqgl.gdut.edu.cn。请确认当前网络可信。")
            }
            .task {
                let creds = await container.repairCredentials()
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
            try await container.repairClient.login(
                username: trimmedAccount,
                password: password,
                allowCleartextLogin: true
            )
            await container.saveRepairCredentials(account: trimmedAccount, password: password)
            actions.showToast(message: "校园报修登录成功")
            onSuccess()
            dismiss()
        } catch {
            errorText = CampusHelpers.campusErrorMessage(error)
        }
    }
}

// MARK: - RepairOrderDetailSheet

private struct RepairOrderDetailSheet: View {
    let order: RepairOrder
    let isAuthenticatedSession: Bool
    let isLocallyCompleted: Bool
    let onToggleLocalCompleted: (Bool) -> Void
    let onMutated: () -> Void

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var detail: RepairOrderDetail?
    @State private var ratings: [RepairRating] = []
    @State private var isLoading: Bool = false
    @State private var isSubmittingAction: Bool = false
    @State private var showCancelConfirm: Bool = false
    @State private var ratingStars: Int = 5
    @State private var ratingMemo: String = ""
    @State private var localCompletedFlag: Bool = false
    @State private var loadError: String?

    var body: some View {
        NavigationStack {
            List {
                Section("工单信息") {
                    LabeledContent("报修项目", value: order.smallName.isEmpty ? "宿舍报修" : order.smallName)
                    LabeledContent("当前状态", value: order.statusName.isEmpty ? "—" : order.statusName)
                    if !order.dateCreated.isEmpty {
                        LabeledContent("提交时间") {
                            Text(order.dateCreated).monospacedDigit()
                        }
                    }
                    let address =
                        detail?.repairAddress.isEmpty == false
                        ? detail!.repairAddress
                        : [order.schoolName, order.buildingName, order.address].filter { !$0.isEmpty }.joined(
                            separator: " ")
                    if !address.isEmpty {
                        LabeledContent("报修地点", value: address)
                    }
                    let content = detail?.repairContent.isEmpty == false ? detail!.repairContent : order.content
                    if !content.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("故障描述")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(content)
                                .font(.subheadline)
                                .textSelection(.enabled)
                        }
                    }
                }

                if !order.workerName.isEmpty || !order.workerPhone.isEmpty {
                    Section("维修人员") {
                        if !order.workerName.isEmpty {
                            LabeledContent("维修师傅", value: order.workerName)
                        }
                        if !order.workerPhone.isEmpty {
                            Button {
                                let digits = order.workerPhone.filter { $0.isNumber || $0 == "+" }
                                if let url = URL(string: "tel://\(digits)") {
                                    openURL(url)
                                }
                            } label: {
                                LabeledContent("联系电话") {
                                    Text(order.workerPhone)
                                        .monospacedDigit()
                                        .foregroundStyle(theme.accent)
                                }
                            }
                            .tint(.primary)
                        }
                    }
                }

                if let timeline = detail?.timeline, !timeline.isEmpty {
                    Section("处理进度") {
                        ForEach(Array(timeline.enumerated()), id: \.offset) { _, node in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(node.title)
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    if !node.time.isEmpty {
                                        Text(node.time)
                                            .font(.caption)
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                ForEach(Array(node.details.enumerated()), id: \.offset) { _, field in
                                    Text("\(field.label)：\(field.value)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                if !ratings.isEmpty {
                    Section("已有评价") {
                        ForEach(Array(ratings.enumerated()), id: \.offset) { _, r in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 4) {
                                    ForEach(1...5, id: \.self) { star in
                                        Image(systemName: star <= r.stars ? "star.fill" : "star")
                                            .font(.caption)
                                            .foregroundStyle(star <= r.stars ? theme.secondary : .secondary)
                                    }
                                    Spacer()
                                    if !r.dateCreated.isEmpty {
                                        Text(r.dateCreated)
                                            .font(.caption2)
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                if !r.content.isEmpty {
                                    Text(r.content)
                                        .font(.subheadline)
                                }
                            }
                        }
                    }
                }

                if order.canRate && container.repairClient.isSupported {
                    Section("服务评价") {
                        HStack {
                            Text("评分")
                            Spacer()
                            HStack(spacing: 6) {
                                ForEach(1...5, id: \.self) { star in
                                    Button {
                                        ratingStars = star
                                    } label: {
                                        Image(systemName: star <= ratingStars ? "star.fill" : "star")
                                            .font(.title3)
                                            .foregroundStyle(star <= ratingStars ? theme.secondary : .secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("\(star) 星")
                                }
                            }
                        }

                        TextField("评价留言（选填）", text: $ratingMemo, axis: .vertical)
                            .lineLimit(2...4)

                        Button {
                            Task { await submitRating() }
                        } label: {
                            HStack {
                                Spacer()
                                if isSubmittingAction {
                                    ProgressView().controlSize(.small)
                                }
                                Text("提交评价")
                                    .font(.body.weight(.semibold))
                                Spacer()
                            }
                        }
                        .disabled(isSubmittingAction)
                    }
                }

                if let loadError {
                    Section {
                        Text(loadError)
                            .font(.caption)
                            .foregroundStyle(theme.error)
                    }
                }

                Section("工单操作") {
                    if order.isActive && !order.isAutoCompletedByAge() {
                        Button(localCompletedFlag ? "移回进行中" : "本地标记已完工") {
                            localCompletedFlag.toggle()
                            onToggleLocalCompleted(localCompletedFlag)
                        }
                    }

                    if order.canCancel && container.repairClient.isSupported {
                        Button("撤销报修单", role: .destructive) {
                            showCancelConfirm = true
                        }
                        .disabled(isSubmittingAction)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("工单详情")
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
            .confirmationDialog("撤销报修单", isPresented: $showCancelConfirm, titleVisibility: .visible) {
                Button("确认撤销", role: .destructive) {
                    Task { await cancelOrder() }
                }
                Button("保留工单", role: .cancel) {}
            } message: {
                Text("撤销后该工单将被取消，无法恢复。")
            }
            .task {
                localCompletedFlag = isLocallyCompleted
                await loadDetailAndRatings()
            }
        }
    }

    private func loadDetailAndRatings() async {
        guard container.repairClient.isSupported, isAuthenticatedSession else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            async let detailTask = container.repairClient.fetchOrderDetail(orderId: order.id)
            async let ratingsTask = container.repairClient.fetchRatings(orderId: order.id)
            detail = try await detailTask
            ratings = (try? await ratingsTask) ?? []
        } catch {
            loadError = CampusHelpers.campusErrorMessage(error)
        }
    }

    private func cancelOrder() async {
        isSubmittingAction = true
        defer { isSubmittingAction = false }
        do {
            try await container.repairClient.cancelOrder(orderId: order.id)
            actions.showToast(message: "已撤销报修单")
            onMutated()
            dismiss()
        } catch {
            actions.showToast(message: "撤销失败：\(CampusHelpers.campusErrorMessage(error))")
        }
    }

    private func submitRating() async {
        isSubmittingAction = true
        defer { isSubmittingAction = false }
        let memo = String(
            ratingMemo.trimmingCharacters(in: .whitespacesAndNewlines).prefix(RepairConstants.maxRatingMemoLength))
        do {
            let msg = try await container.repairClient.submitRating(
                orderId: order.id,
                num: order.num,
                stars: ratingStars,
                memo: memo
            )
            actions.showToast(message: msg.isEmpty ? "评价已提交" : msg)
            onMutated()
            dismiss()
        } catch {
            actions.showToast(message: "评价提交失败：\(CampusHelpers.campusErrorMessage(error))")
        }
    }
}

// MARK: - RepairSubmitSheet

private struct RepairSubmitSheet: View {
    private struct UploadedPhotoItem: Identifiable {
        let id = UUID()
        let serverIndex: Int
        let jpegData: Data
        #if canImport(UIKit)
            let thumbnail: UIImage?
        #endif
    }

    @Binding var state: RepairState
    @Binding var prefs: RepairQuickDraftPrefs
    let onPrefsChanged: (RepairQuickDraftPrefs) -> Void
    let onSubmitted: () -> Void

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var selectedSchoolId: String = ""
    @State private var selectedBuildingId: String = ""
    @State private var address: String = ""
    @State private var selectedCategoryName: String = ""
    @State private var selectedFaultId: String = ""
    @State private var selectedAcBrand: String = RepairConstants.acBrands.first ?? "美的"
    @State private var content: String = ""
    @State private var phone: String = ""
    @State private var onTime: String = ""

    @State private var isLoadingMeta: Bool = false
    @State private var isLoadingBuildings: Bool = false
    @State private var isUploadingPhoto: Bool = false
    @State private var isSubmitting: Bool = false
    @State private var uploadedPhotos: [UploadedPhotoItem] = []
    @State private var formError: String?
    @State private var initialSignature: String?

    #if canImport(PhotosUI)
        @State private var pickedPhotoItem: PhotosPickerItem?
    #endif

    private var currentBuildings: [RepairBuilding] {
        state.buildingsBySchool[selectedSchoolId] ?? []
    }

    private var currentFaultItems: [RepairFaultType] {
        state.faultCategories.first(where: { $0.largeName == selectedCategoryName })?.items ?? []
    }

    private var selectedFaultType: RepairFaultType? {
        currentFaultItems.first(where: { $0.id == selectedFaultId })
    }

    private var canSubmit: Bool {
        !isSubmitting
            && !isUploadingPhoto
            && !selectedSchoolId.isEmpty
            && !selectedBuildingId.isEmpty
            && !selectedFaultId.isEmpty
            && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !phone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var formSignature: String {
        [
            selectedSchoolId,
            selectedBuildingId,
            address.trimmingCharacters(in: .whitespacesAndNewlines),
            selectedCategoryName,
            selectedFaultId,
            selectedAcBrand,
            content.trimmingCharacters(in: .whitespacesAndNewlines),
            phone.trimmingCharacters(in: .whitespacesAndNewlines),
            onTime.trimmingCharacters(in: .whitespacesAndNewlines),
        ].joined(separator: "\u{1F}")
    }

    private var isDirty: Bool {
        if !uploadedPhotos.isEmpty || isUploadingPhoto {
            return true
        }
        if !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !onTime.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return true
        }
        if let initialSignature {
            return formSignature != initialSignature
        }
        return !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !phone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                if !prefs.presets.isEmpty {
                    Section("常用位置") {
                        GokeInlineFilterStrip(
                            items: prefs.presets.map { GokeInlineFilterItem(id: $0.id, title: $0.label) },
                            selectedID: prefs.activePresetId
                        ) { presetId in
                            if let preset = prefs.presets.first(where: { $0.id == presetId }) {
                                applyPreset(preset)
                            }
                        }
                    }
                }

                Section("报修位置") {
                    Picker("校区", selection: $selectedSchoolId) {
                        Text("请选择校区").tag("")
                        ForEach(state.schools) { school in
                            Text(school.name).tag(school.id)
                        }
                    }

                    Picker("楼栋", selection: $selectedBuildingId) {
                        if isLoadingBuildings {
                            Text("加载楼栋中…").tag("")
                        } else {
                            Text("请选择楼栋").tag("")
                            ForEach(currentBuildings) { building in
                                Text(building.name).tag(building.id)
                            }
                        }
                    }
                    .disabled(selectedSchoolId.isEmpty || isLoadingBuildings)

                    LabeledContent("房间号 / 位置") {
                        TextField("如 西三 408", text: $address)
                            .multilineTextAlignment(.trailing)
                    }
                }

                Section("故障信息") {
                    Picker("故障大类", selection: $selectedCategoryName) {
                        Text("请选择分类").tag("")
                        ForEach(state.faultCategories, id: \.largeName) { group in
                            Text(group.largeName).tag(group.largeName)
                        }
                    }

                    Picker("具体项目", selection: $selectedFaultId) {
                        Text("请选择项目").tag("")
                        ForEach(currentFaultItems) { item in
                            Text(item.name).tag(item.id)
                        }
                    }
                    .disabled(currentFaultItems.isEmpty)

                    if selectedFaultType?.requiresAcBrand == true {
                        Picker("空调品牌", selection: $selectedAcBrand) {
                            ForEach(RepairConstants.acBrands, id: \.self) { brand in
                                Text(brand).tag(brand)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        TextField("请描述具体故障现象", text: $content, axis: .vertical)
                            .lineLimit(3...6)
                        HStack {
                            Spacer()
                            Text("\(content.count)/\(RepairConstants.maxContentLength)")
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(
                                    content.count > RepairConstants.maxContentLength ? theme.error : .secondary)
                        }
                    }
                }

                Section("联系方式与预约") {
                    LabeledContent("联系电话") {
                        TextField("便于师傅联系", text: $phone)
                            .multilineTextAlignment(.trailing)
                            #if os(iOS)
                                .keyboardType(.phonePad)
                            #endif
                    }
                    LabeledContent("预约时段") {
                        TextField("选填，如 下午 3 点后", text: $onTime)
                            .multilineTextAlignment(.trailing)
                    }
                }

                photoSection

                if let formError {
                    Section {
                        Text(formError)
                            .font(.subheadline)
                            .foregroundStyle(theme.error)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .gokeKeyboardDoneToolbar()
            .gokeEditorToolbar(
                title: "新建报修",
                canSave: canSubmit,
                isDirty: isDirty,
                saveLabel: "提交",
                isSaving: isSubmitting,
                onCancel: {
                    Task { await container.repairClient.resetPendingPhotos() }
                    dismiss()
                },
                onSave: {
                    Task { await submitRepair() }
                }
            )
            .onChange(of: selectedSchoolId) { _, newSchoolId in
                guard !newSchoolId.isEmpty else {
                    selectedBuildingId = ""
                    return
                }
                if !currentBuildings.contains(where: { $0.id == selectedBuildingId }) {
                    selectedBuildingId = ""
                }
                if state.buildingsBySchool[newSchoolId]?.isEmpty ?? true {
                    Task { await loadBuildings(for: newSchoolId) }
                }
            }
            .onChange(of: selectedCategoryName) { _, _ in
                if !currentFaultItems.contains(where: { $0.id == selectedFaultId }) {
                    selectedFaultId = currentFaultItems.first?.id ?? ""
                }
            }
            #if canImport(PhotosUI)
                .onChange(of: pickedPhotoItem) { _, newItem in
                    guard let newItem else { return }
                    pickedPhotoItem = nil
                    Task { await handlePickedPhoto(newItem) }
                }
            #endif
            .task {
                await container.repairClient.resetPendingPhotos()
                await loadMetadata()
                prefillFromPresetOrHistory()
                if initialSignature == nil {
                    initialSignature = formSignature
                }
            }
        }
    }

    @ViewBuilder
    private var photoSection: some View {
        Section {
            if !uploadedPhotos.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: GokeSpacing.sm) {
                        ForEach(uploadedPhotos) { item in
                            ZStack(alignment: .topTrailing) {
                                #if canImport(UIKit)
                                    if let uiImage = item.thumbnail {
                                        Image(uiImage: uiImage)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 72, height: 72)
                                            .clipShape(
                                                RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous))
                                    } else {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous)
                                                .fill(theme.surfaceHighest)
                                            Image(systemName: "photo")
                                                .foregroundStyle(.secondary)
                                        }
                                        .frame(width: 72, height: 72)
                                    }
                                #else
                                    RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous)
                                        .fill(theme.surfaceHighest)
                                        .frame(width: 72, height: 72)
                                #endif

                                Button {
                                    Task { await removePhoto(item) }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(theme.onError, theme.error)
                                }
                                .offset(x: 4, y: -4)
                                .accessibilityLabel("删除照片")
                            }
                            .padding(.top, 4)
                            .padding(.trailing, 4)
                        }
                    }
                }
            }

            #if canImport(PhotosUI)
                if uploadedPhotos.count < RepairConstants.maxPhotos {
                    PhotosPicker(
                        selection: $pickedPhotoItem,
                        matching: .images,
                        photoLibrary: .shared()
                    ) {
                        HStack {
                            Label(
                                isUploadingPhoto
                                    ? "上传照片中…" : "添加现场照片（\(uploadedPhotos.count)/\(RepairConstants.maxPhotos)）",
                                systemImage: "photo.badge.plus"
                            )
                            if isUploadingPhoto {
                                Spacer()
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(isUploadingPhoto || !container.repairClient.isSupported)
                }
            #endif
        } header: {
            Text("现场照片（选填）")
        } footer: {
            Text("最多上传 \(RepairConstants.maxPhotos) 张图片，上传后可直接随工单提交。")
        }
    }

    private func loadMetadata() async {
        guard container.repairClient.isSupported else { return }
        isLoadingMeta = true
        defer { isLoadingMeta = false }
        do {
            async let schoolsTask = container.repairClient.fetchSchools(forceRefresh: state.schools.isEmpty)
            async let faultsTask = container.repairClient.fetchFaultTypes(forceRefresh: state.faultCategories.isEmpty)
            let (schools, faults) = try await (schoolsTask, faultsTask)
            state.schools = schools
            state.faultCategories = faults
            if selectedSchoolId.isEmpty, let first = schools.first {
                selectedSchoolId = first.id
                await loadBuildings(for: first.id)
            }
            if selectedCategoryName.isEmpty, let firstCat = faults.first {
                selectedCategoryName = firstCat.largeName
                selectedFaultId = firstCat.items.first?.id ?? ""
            }
        } catch {
            formError = CampusHelpers.campusErrorMessage(error)
        }
    }

    private func loadBuildings(for schoolId: String) async {
        guard container.repairClient.isSupported, !schoolId.isEmpty else { return }
        isLoadingBuildings = true
        defer { isLoadingBuildings = false }
        do {
            let buildings = try await container.repairClient.fetchBuildings(schoolId: schoolId, forceRefresh: false)
            state.buildingsBySchool[schoolId] = buildings
        } catch {
            formError = CampusHelpers.campusErrorMessage(error)
        }
    }

    private func prefillFromPresetOrHistory() {
        if let activeId = prefs.activePresetId,
            let preset = prefs.presets.first(where: { $0.id == activeId })
        {
            applyPreset(preset)
        } else if let first = prefs.presets.first {
            applyPreset(first)
        }
        if phone.isEmpty, let recentPhone = state.orders.first(where: { !$0.phone.isEmpty })?.phone {
            phone = recentPhone
        }
    }

    private func applyPreset(_ preset: RepairLocationPreset) {
        selectedSchoolId = preset.schoolId
        selectedBuildingId = preset.buildingId
        address = preset.address
        if !preset.defaultAcBrand.isEmpty {
            selectedAcBrand = preset.defaultAcBrand
        }
        var next = prefs
        next.activePresetId = preset.id
        onPrefsChanged(next)
        if state.buildingsBySchool[preset.schoolId]?.isEmpty ?? true {
            Task { await loadBuildings(for: preset.schoolId) }
        }
    }

    #if canImport(PhotosUI)
        private func handlePickedPhoto(_ item: PhotosPickerItem) async {
            isUploadingPhoto = true
            formError = nil
            defer { isUploadingPhoto = false }
            do {
                guard let rawData = try await item.loadTransferable(type: Data.self) else {
                    return
                }
                #if canImport(UIKit)
                    let processed = await Task.detached(priority: .userInitiated) { () -> (Data, UIImage?) in
                        if let img = UIImage(data: rawData) {
                            let compressed = img.jpegData(compressionQuality: 0.72) ?? rawData
                            let thumb = img.preparingThumbnail(of: CGSize(width: 216, height: 216)) ?? img
                            return (compressed, thumb)
                        }
                        return (rawData, nil)
                    }.value
                    let jpegData = processed.0
                    let thumbnail = processed.1
                #else
                    let jpegData = rawData
                #endif

                let index = try await container.repairClient.uploadPhoto(
                    jpegData: jpegData,
                    fileName: "repair-\(uploadedPhotos.count + 1).jpg"
                )
                #if canImport(UIKit)
                    uploadedPhotos.append(
                        UploadedPhotoItem(serverIndex: index, jpegData: jpegData, thumbnail: thumbnail)
                    )
                #else
                    uploadedPhotos.append(UploadedPhotoItem(serverIndex: index, jpegData: jpegData))
                #endif
            } catch {
                formError = "上传照片失败：\(CampusHelpers.campusErrorMessage(error))"
            }
        }
    #endif

    private func removePhoto(_ item: UploadedPhotoItem) async {
        do {
            try await container.repairClient.deletePhoto(index: item.serverIndex)
            uploadedPhotos.removeAll { $0.id == item.id }
        } catch {
            formError = "删除照片失败：\(CampusHelpers.campusErrorMessage(error))"
        }
    }

    private func submitRepair() async {
        let trimmedAddress = String(
            address.trimmingCharacters(in: .whitespacesAndNewlines).prefix(RepairConstants.maxAddressLength))
        let trimmedPhone = String(
            phone.trimmingCharacters(in: .whitespacesAndNewlines).prefix(RepairConstants.maxPhoneLength))
        let trimmedContent = String(
            content.trimmingCharacters(in: .whitespacesAndNewlines).prefix(RepairConstants.maxContentLength))
        let ktBrand = selectedFaultType?.requiresAcBrand == true ? selectedAcBrand : ""

        let request = RepairSubmitRequest(
            schoolId: selectedSchoolId,
            buildingId: selectedBuildingId,
            wxType: selectedFaultId,
            address: trimmedAddress,
            phone: trimmedPhone,
            content: trimmedContent,
            ktBrand: ktBrand,
            onTime: onTime.trimmingCharacters(in: .whitespacesAndNewlines)
        )

        isSubmitting = true
        formError = nil
        defer { isSubmitting = false }
        do {
            let msg = try await container.repairClient.submitRepair(request)
            rememberCurrentLocationPreset(address: trimmedAddress, acBrand: ktBrand)
            actions.showToast(message: msg.isEmpty ? "报修单已提交" : msg)
            onSubmitted()
            dismiss()
        } catch {
            formError = CampusHelpers.campusErrorMessage(error)
        }
    }

    private func rememberCurrentLocationPreset(address: String, acBrand: String) {
        let schoolName = state.schools.first(where: { $0.id == selectedSchoolId })?.name ?? ""
        let buildingName = currentBuildings.first(where: { $0.id == selectedBuildingId })?.name ?? ""
        let label = [buildingName, address].filter { !$0.isEmpty }.joined(separator: " ")
        guard !label.isEmpty else { return }

        let id = "\(selectedSchoolId)|\(selectedBuildingId)|\(address)"
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let preset = RepairLocationPreset(
            id: id,
            label: label,
            schoolId: selectedSchoolId,
            schoolName: schoolName,
            buildingId: selectedBuildingId,
            buildingName: buildingName,
            address: address,
            defaultAcBrand: acBrand,
            lastUsedAt: nowMs
        )
        var next = prefs
        next.presets.removeAll { $0.id == id }
        next.presets.insert(preset, at: 0)
        if next.presets.count > 5 {
            next.presets = Array(next.presets.prefix(5))
        }
        next.activePresetId = id
        onPrefsChanged(next)
    }
}
