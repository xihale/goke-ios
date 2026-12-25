import Foundation
import GokeAdapterLoader
import GokeCore
import GokeShared
import Observation
import SwiftUI

// MARK: - Persistent Store for Dual-Source Jxfw Notices

@MainActor
@Observable
final class JxfwNoticesStore {
    static let shared = JxfwNoticesStore()

    private enum Keys {
        static let cachedNotices = "app.goke.ios.jxfw.notices.cache.v1"
        static let seenIds = "app.goke.ios.jxfw.notices.seenIds.v1"
        static let unreadIds = "app.goke.ios.jxfw.notices.unreadIds.v1"
        static let fetchedAtMs = "app.goke.ios.jxfw.notices.fetchedAtMs.v1"
        static let publicEtag = "app.goke.ios.jxfw.notices.publicEtag.v1"
        static let publicLastMod = "app.goke.ios.jxfw.notices.publicLastMod.v1"
        static let publicEnabled = "app.goke.ios.jxfw.notices.publicEnabled.v1"
        static let internalEnabled = "app.goke.ios.jxfw.notices.internalEnabled.v1"
    }

    private(set) var notices: [JxfwNotice] = []
    private(set) var unreadIds: Set<String> = []
    private(set) var fetchedAtMs: Int64?
    private(set) var isBusy: Bool = false
    private(set) var lastError: MappedGokeError?
    var publicEnabled: Bool = true
    var internalEnabled: Bool = true

    @ObservationIgnored private var seenIds: [String] = []
    @ObservationIgnored private var hydrated: Bool = false
    @ObservationIgnored private var cacheLoaded: Bool = false
    @ObservationIgnored private let client: any JxfwNoticesAdapterClient =
        CampusAdapterLoader.makeFactory().makeJxfwNoticesClient()
    @ObservationIgnored private var hasAuthenticatedInternal: Bool = false
    @ObservationIgnored private static let cacheFileName = "jxfw-notices-cache.json"

    private static var cacheFileURL: URL {
        AppGroupContainer.shared.rootURL.appendingPathComponent(cacheFileName, isDirectory: false)
    }

    var isSupported: Bool {
        client.isSupported
    }

    private init() {}

    var activeUnreadIds: Set<String> {
        let enabledIds = Set(notices.filter { isSourceEnabled($0.source) }.map(\.id))
        return unreadIds.intersection(enabledIds)
    }

    var activeUnreadCount: Int {
        activeUnreadIds.count
    }

    func isSourceEnabled(_ source: JxfwNoticeSource) -> Bool {
        switch source {
        case .public: publicEnabled
        case .internal: internalEnabled
        }
    }

    func hydrate() {
        guard !hydrated else { return }
        hydrated = true
        let ud = AppGroupContainer.shared.userDefaults
        if ud.object(forKey: Keys.publicEnabled) != nil {
            publicEnabled = ud.bool(forKey: Keys.publicEnabled)
        }
        if ud.object(forKey: Keys.internalEnabled) != nil {
            internalEnabled = ud.bool(forKey: Keys.internalEnabled)
        }
        seenIds = ud.stringArray(forKey: Keys.seenIds) ?? []
        unreadIds = Set(ud.stringArray(forKey: Keys.unreadIds) ?? [])
        let ts = ud.object(forKey: Keys.fetchedAtMs) as? NSNumber
        fetchedAtMs = ts?.int64Value
    }

    func hydrateAsync() async {
        hydrate()
        guard !cacheLoaded else { return }
        cacheLoaded = true
        let url = Self.cacheFileURL
        let decoded = await Task.detached(priority: .utility) { () -> [JxfwNotice]? in
            let decoder = MintJSON.makeDecoder()
            if let data = try? Data(contentsOf: url),
                let list = try? decoder.decode([JxfwNotice].self, from: data)
            {
                return list
            }
            let ud = AppGroupContainer.shared.userDefaults
            if let legacy = ud.data(forKey: Keys.cachedNotices),
                let list = try? decoder.decode([JxfwNotice].self, from: legacy)
            {
                try? legacy.write(to: url, options: .atomic)
                ud.removeObject(forKey: Keys.cachedNotices)
                return list
            }
            return nil
        }.value
        if let decoded, notices.isEmpty {
            notices = decoded
        }
    }

    func setPublicEnabled(_ enabled: Bool) {
        publicEnabled = enabled
        AppGroupContainer.shared.userDefaults.set(enabled, forKey: Keys.publicEnabled)
    }

    func setInternalEnabled(_ enabled: Bool) {
        internalEnabled = enabled
        AppGroupContainer.shared.userDefaults.set(enabled, forKey: Keys.internalEnabled)
    }

    func markRead(_ id: String) {
        guard unreadIds.remove(id) != nil else { return }
        persistReadState()
    }

    func markAllRead() {
        let active = activeUnreadIds
        guard !active.isEmpty else { return }
        unreadIds.subtract(active)
        persistReadState()
    }

    @discardableResult
    func refresh(force: Bool = false) async -> Bool {
        await hydrateAsync()
        guard publicEnabled || internalEnabled else { return false }
        guard !isBusy else { return false }
        isBusy = true
        lastError = nil
        defer { isBusy = false }

        let ud = AppGroupContainer.shared.userDefaults
        let initialPublic = notices.filter { $0.source == .public }
        let initialInternal = notices.filter { $0.source == .internal }
        let shouldFetchPublic = publicEnabled
        let shouldFetchInternal = internalEnabled
        let publicEtag = (force || initialPublic.isEmpty) ? nil : ud.string(forKey: Keys.publicEtag)
        let publicLastMod = (force || initialPublic.isEmpty) ? nil : ud.string(forKey: Keys.publicLastMod)

        async let publicOutcome:
            (
                list: [JxfwNotice], ok: Bool, error: MappedGokeError?, etag: String?, lastMod: String?
            ) = {
                guard shouldFetchPublic else {
                    return ([], false, nil, nil, nil)
                }
                do {
                    let fetched = try await client.fetchPublicNotices(etag: publicEtag, lastModified: publicLastMod)
                    switch fetched {
                    case .notModified:
                        return (initialPublic, true, nil, nil, nil)
                    case .fetched(let list, let respEtag, let respLastMod):
                        return (list, true, nil, respEtag, respLastMod)
                    }
                } catch {
                    let mapped = GokeErrorMapper.map(error, fallback: "公开公告加载失败，请稍后重试")
                    return (
                        initialPublic,
                        false,
                        MappedGokeError(
                            message: "公开公告：\(mapped.message)",
                            diagnosticDetail: mapped.diagnosticDetail,
                            suggestsRelogin: mapped.suggestsRelogin
                        ),
                        nil,
                        nil
                    )
                }
            }()

        let alreadyAuthed = hasAuthenticatedInternal
        async let internalOutcome: (list: [JxfwNotice], ok: Bool, error: MappedGokeError?, authed: Bool?) = {
            guard shouldFetchInternal else {
                return ([], false, nil, nil)
            }
            let account = (try? await KeychainStore.shared.get(.jxfwAccount)) ?? nil
            let password = (try? await KeychainStore.shared.get(.jxfwPassword)) ?? nil
            guard let account, !account.isEmpty, let password, !password.isEmpty else {
                return (initialInternal, false, nil, nil)
            }
            do {
                if !alreadyAuthed {
                    try await client.login(username: account, password: password)
                }
                do {
                    let list = try await client.fetchInternalNotices()
                    return (list, true, nil, true)
                } catch let err as JxfwError where err.kind == .session {
                    try await client.login(username: account, password: password)
                    let list = try await client.fetchInternalNotices()
                    return (list, true, nil, true)
                }
            } catch {
                let mapped = GokeErrorMapper.map(error, fallback: "站内消息加载失败，请稍后重试")
                return (
                    initialInternal,
                    false,
                    MappedGokeError(
                        message: "站内消息：\(mapped.message)",
                        diagnosticDetail: mapped.diagnosticDetail,
                        suggestsRelogin: mapped.suggestsRelogin
                    ),
                    false
                )
            }
        }()

        let (pub, intRes) = await (publicOutcome, internalOutcome)
        if let authed = intRes.authed {
            hasAuthenticatedInternal = authed
        }
        if let respEtag = pub.etag {
            ud.set(respEtag, forKey: Keys.publicEtag)
        }
        if let respLastMod = pub.lastMod {
            ud.set(respLastMod, forKey: Keys.publicLastMod)
        }

        let publicList = pub.list
        let internalList = intRes.list
        let errors = [pub.error, intRes.error].compactMap { $0 }
        let anySuccess = pub.ok || intRes.ok

        if anySuccess {
            let merged = JxfwNoticeDiff.mergeSources(
                publicNotices: publicList,
                internalNotices: internalList
            )
            let isBaseline = seenIds.isEmpty && fetchedAtMs == nil
            let diff = JxfwNoticeDiff.diffNew(
                incoming: merged,
                seenIds: seenIds,
                isInitialBaseline: isBaseline
            )
            seenIds = diff.updatedSeenIds
            for item in diff.newNotices {
                unreadIds.insert(item.id)
            }
            notices = merged
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            fetchedAtMs = nowMs

            let url = Self.cacheFileURL
            Task.detached(priority: .utility) {
                if let encoded = try? MintJSON.makeEncoder(pretty: false).encode(merged) {
                    try? encoded.write(to: url, options: .atomic)
                }
            }
            ud.set(seenIds, forKey: Keys.seenIds)
            ud.set(NSNumber(value: nowMs), forKey: Keys.fetchedAtMs)
            persistReadState()
        }

        if !errors.isEmpty {
            let combinedMessage = errors.map(\.message).joined(separator: "\n")
            let combinedDetail = errors.compactMap(\.diagnosticDetail).joined(separator: "\n---\n")
            lastError = MappedGokeError(
                message: combinedMessage,
                diagnosticDetail: combinedDetail.isEmpty ? nil : combinedDetail,
                suggestsRelogin: errors.contains(where: \.suggestsRelogin)
            )
        }
        return anySuccess
    }

    private func persistReadState() {
        AppGroupContainer.shared.userDefaults.set(Array(unreadIds), forKey: Keys.unreadIds)
    }
}

// MARK: - JxfwNoticesView

public struct JxfwNoticesView: View {
    private enum NoticeFilter: String, CaseIterable, Identifiable {
        case all
        case `internal`
        case `public`

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: "全部"
            case .internal: "站内"
            case .public: "公告"
            }
        }
    }

    @Environment(ActionDispatcher.self) private var actions
    @Environment(AppRouter.self) private var router
    @Environment(\.gokeTheme) private var theme
    @Environment(\.openURL) private var openURL

    @State private var store = JxfwNoticesStore.shared
    @State private var filter: NoticeFilter = .all
    @State private var showSourcesSheet: Bool = false
    @State private var hasSavedCredentials: Bool = false
    @State private var selectedNotice: JxfwNotice?
    @State private var didEnableSourceInSheet: Bool = false
    @State private var lastHandledJxfwAuthTick: Int?

    public init() {}

    private var selectedSourceDisabled: Bool {
        switch filter {
        case .all: !store.publicEnabled && !store.internalEnabled
        case .internal: !store.internalEnabled
        case .public: !store.publicEnabled
        }
    }

    private var visibleNotices: [JxfwNotice] {
        guard !selectedSourceDisabled else { return [] }
        switch filter {
        case .all:
            return store.notices.filter { store.isSourceEnabled($0.source) }
        case .internal:
            return store.notices.filter { $0.source == .internal }
        case .public:
            return store.notices.filter { $0.source == .public }
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            if !store.isSupported {
                Label(
                    "当前版本暂不支持教务在线同步，仅支持界面预览；请使用官方安装包",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.footnote)
                .foregroundStyle(theme.error)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, GokeSpacing.lg)
                .padding(.top, GokeSpacing.sm)
            }

            Picker("来源筛选", selection: $filter) {
                ForEach(NoticeFilter.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, GokeSpacing.lg)
            .padding(.vertical, GokeSpacing.sm)

            if visibleNotices.isEmpty && !store.isBusy {
                emptyContent
            } else {
                List {
                    if let ts = store.fetchedAtMs {
                        Section {
                            Text("上次更新：\(Self.formatTimestamp(ts))")
                                .font(GokeTypography.labelMedium)
                                .monospacedDigit()
                                .foregroundStyle(theme.muted)
                        }
                        .listRowBackground(theme.surface)
                    }

                    if let bannerError = store.lastError {
                        GokeErrorBannerSection(
                            message: bannerError.message,
                            onRetry: {
                                Task { await store.refresh(force: true) }
                            },
                            retryDisabled: store.isBusy,
                            secondaryTitle: bannerError.suggestsRelogin ? "重新登录" : nil,
                            onSecondaryAction: bannerError.suggestsRelogin
                                ? { router.push(.jxfw(returnToCaller: true)) } : nil,
                            suggestsPortalSelfCheck: bannerError.suggestsPortalSelfCheck,
                            diagnosticSource: "Jxfw.notices",
                            diagnosticDetail: bannerError.diagnosticDetail
                        )
                    }

                    Section {
                        ForEach(visibleNotices) { notice in
                            noticeRow(notice)
                        }
                    }
                    .listRowBackground(theme.surface)
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .gokeRootScreen(background: .grouped)
                .refreshable {
                    await store.refresh(force: true)
                }
            }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .gokeDetailScreen(title: "教务通知")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !store.activeUnreadIds.isEmpty {
                    Button("全部已读") {
                        store.markAllRead()
                    }
                }
                Button {
                    showSourcesSheet = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .accessibilityLabel("通知来源设置")

                Button {
                    Task {
                        let ok = await store.refresh(force: true)
                        if ok {
                            actions.showToast(message: "已更新教务通知")
                        }
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .gokeSpinningSymbol(isActive: store.isBusy)
                }
                .disabled(store.isBusy || (!store.publicEnabled && !store.internalEnabled))
                .accessibilityLabel("刷新教务通知")
            }
        }
        .sheet(
            isPresented: $showSourcesSheet,
            onDismiss: {
                if didEnableSourceInSheet {
                    didEnableSourceInSheet = false
                    Task { await store.refresh(force: true) }
                }
            }
        ) {
            sourcesConfigSheet
                .gokeSheet(detents: [.medium])
        }
        .sheet(item: $selectedNotice) { notice in
            noticeDetailSheet(notice)
                .gokeSheet(detents: [.medium, .large])
        }
        .onAppear {
            let authReturned: Bool
            if let lastTick = lastHandledJxfwAuthTick {
                authReturned = router.jxfwAuthTick != lastTick
                lastHandledJxfwAuthTick = router.jxfwAuthTick
            } else {
                lastHandledJxfwAuthTick = router.jxfwAuthTick
                authReturned = false
            }
            Task {
                await refreshCredentialState()
                if authReturned {
                    await store.refresh(force: true)
                }
            }
        }
        .task {
            await store.hydrateAsync()
            await refreshCredentialState()
            if !store.publicEnabled && store.internalEnabled {
                filter = .internal
            } else if store.publicEnabled && !store.internalEnabled {
                filter = .public
            }
            if store.notices.isEmpty && (store.publicEnabled || store.internalEnabled) {
                await store.refresh(force: false)
            }
        }
    }

    private func refreshCredentialState() async {
        let account = (try? await KeychainStore.shared.get(.jxfwAccount)) ?? nil
        let password = (try? await KeychainStore.shared.get(.jxfwPassword)) ?? nil
        let bound = !(account ?? "").isEmpty && !(password ?? "").isEmpty
        let wasBound = hasSavedCredentials
        hasSavedCredentials = bound
        if bound && !wasBound && store.internalEnabled && !store.notices.contains(where: { $0.source == .internal }) {
            await store.refresh(force: false)
        }
    }

    private var needsJxfwBindingForInternal: Bool {
        filter == .internal && !selectedSourceDisabled && !hasSavedCredentials
    }

    @ViewBuilder
    private var emptyContent: some View {
        ScrollView {
            VStack(spacing: 0) {
                if let bannerError = store.lastError {
                    VStack(alignment: .leading, spacing: GokeSpacing.sm) {
                        Label {
                            Text(bannerError.message)
                                .font(.subheadline)
                                .foregroundStyle(theme.error)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(theme.error)
                        }

                        HStack(spacing: GokeSpacing.sm) {
                            Button("重试") {
                                Task { await store.refresh(force: true) }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(store.isBusy)

                            if bannerError.suggestsRelogin {
                                Button("重新登录") {
                                    router.push(.jxfw(returnToCaller: true))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, GokeSpacing.lg)
                    .padding(.vertical, GokeSpacing.sm)
                }

                ContentUnavailableView {
                    Label(
                        emptyTitle,
                        systemImage: needsJxfwBindingForInternal ? "person.crop.circle.badge.exclamationmark" : "bell")
                } description: {
                    Text(emptyHint)
                } actions: {
                    if selectedSourceDisabled {
                        Button("开启通知来源") {
                            showSourcesSheet = true
                        }
                        .buttonStyle(.borderedProminent)
                    } else if needsJxfwBindingForInternal {
                        NavigationLink(value: GokeRoute.jxfw(returnToCaller: true)) {
                            Text("绑定教务账号")
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("立即刷新") {
                            Task { await store.refresh(force: true) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.top, GokeSpacing.xl)
            }
            .frame(maxWidth: .infinity)
        }
        .refreshable {
            await store.refresh(force: true)
        }
    }

    private var emptyTitle: String {
        if selectedSourceDisabled {
            switch filter {
            case .public: return "已关闭公开公告"
            case .internal: return "已关闭站内消息"
            case .all: return "通知来源已全部关闭"
            }
        }
        switch filter {
        case .internal: return "暂无站内消息"
        case .public: return "暂无公开公告"
        case .all: return "暂无教务通知"
        }
    }

    private var emptyHint: String {
        if selectedSourceDisabled {
            return "可在右上角来源设置中重新开启"
        }
        if filter == .internal {
            return "需在「教务系统」保存账号密码后拉取站内个人消息"
        }
        return "下拉或点击右上角刷新获取最新教务处公告"
    }

    private func noticeRow(_ notice: JxfwNotice) -> some View {
        let unread = store.activeUnreadIds.contains(notice.id)
        let isInternal = notice.source == .internal
        return Button {
            store.markRead(notice.id)
            if !notice.url.isEmpty, let url = URL(string: notice.url) {
                openURL(url)
            } else {
                selectedNotice = notice
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                if unread {
                    Circle()
                        .fill(theme.accent)
                        .frame(width: 7, height: 7)
                        .padding(.top, 7)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(notice.title)
                        .font(GokeTypography.bodyLarge)
                        .fontWeight(unread ? .medium : .regular)
                        .foregroundStyle(theme.ink)
                        .lineLimit(2)

                    HStack(spacing: 8) {
                        Text(isInternal ? "站内" : "公告")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(isInternal ? theme.secondary : theme.muted)

                        if !notice.date.isEmpty {
                            Text(notice.date)
                                .font(GokeTypography.labelMedium)
                                .monospacedDigit()
                                .foregroundStyle(theme.muted)
                        }

                        Spacer(minLength: 4)

                        if !notice.url.isEmpty {
                            Image(systemName: "arrow.up.right.square")
                                .font(.caption)
                                .foregroundStyle(theme.muted.opacity(0.75))
                        } else {
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(theme.muted.opacity(0.75))
                        }
                    }
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
    }

    private func noticeDetailSheet(_ notice: JxfwNotice) -> some View {
        let isInternal = notice.source == .internal
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: GokeSpacing.md) {
                    HStack(spacing: GokeSpacing.sm) {
                        Text(isInternal ? "站内消息" : "公开公告")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isInternal ? theme.secondary : theme.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                (isInternal ? theme.secondary : theme.accent).opacity(0.12),
                                in: Capsule()
                            )

                        if !notice.date.isEmpty {
                            Text(notice.date)
                                .font(GokeTypography.labelMedium)
                                .monospacedDigit()
                                .foregroundStyle(theme.muted)
                        }
                    }

                    Text(notice.title)
                        .font(.body)
                        .foregroundStyle(theme.ink)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(GokeSpacing.lg)
            }
            .gokeRootScreen(background: .grouped)
            .navigationTitle("通知详情")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        selectedNotice = nil
                    }
                }
            }
        }
    }

    private var sourcesConfigSheet: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(
                        "教务处公开公告",
                        isOn: Binding(
                            get: { store.publicEnabled },
                            set: { newValue in
                                if !store.publicEnabled && newValue {
                                    didEnableSourceInSheet = true
                                }
                                store.setPublicEnabled(newValue)
                            }
                        ))
                    Toggle(
                        "教务系统站内消息",
                        isOn: Binding(
                            get: { store.internalEnabled },
                            set: { newValue in
                                if !store.internalEnabled && newValue {
                                    didEnableSourceInSheet = true
                                }
                                store.setInternalEnabled(newValue)
                            }
                        ))
                } header: {
                    Text("通知来源")
                } footer: {
                    Text("公开公告免登录拉取教务处官网；站内消息需在「教务系统」保存账号密码，不会自动标为已读。")
                }
                .listRowBackground(theme.surface)
            }
            .scrollContentBackground(.hidden)
            .gokeRootScreen(background: .grouped)
            .navigationTitle("通知来源")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        showSourcesSheet = false
                    }
                }
            }
        }
    }

    private static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    private static func formatTimestamp(_ millis: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(millis) / 1000.0)
        return timestampFormatter.string(from: date)
    }
}
