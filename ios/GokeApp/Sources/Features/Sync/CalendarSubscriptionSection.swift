import Foundation
import GokeCore
import GokeShared
import SwiftUI

/// Standalone "URL Subscriptions" section placed above System Calendars in `CalendarSyncView`.
/// Operates completely independently of Apple EventKit calendar permissions.
struct CalendarSubscriptionSection: View {
    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme

    @State private var showAddSheet: Bool = false
    @State private var editingSubscription: CalendarSubscription?

    private var manager: CalendarSubscriptionManager {
        container.calendarSubscriptions
    }

    var body: some View {
        Section {
            if manager.subscriptions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("暂无订阅日历")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.ink)
                    Text("粘贴 https:// 或 webcal:// 链接，无需系统日历权限即可只读叠加校历、节假日或社团日程。")
                        .font(.footnote)
                        .foregroundStyle(theme.muted)
                }
                .padding(.vertical, 6)
            } else {
                ForEach(manager.subscriptions) { sub in
                    subscriptionRow(sub)
                }
            }

            HStack(spacing: 12) {
                Button {
                    Task {
                        let summary = await manager.refreshAll(dueOnly: false)
                        if !summary.hasFailures {
                            GokeFeedback.play(.success)
                        }
                        actions.showToast(message: summary.toastMessage)
                    }
                } label: {
                    HStack(spacing: 6) {
                        if manager.isRefreshingAll {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.footnote.weight(.semibold))
                        }
                        Text("刷新订阅")
                            .font(.subheadline.weight(.semibold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(theme.accent.opacity(0.14), in: Capsule())
                    .foregroundStyle(theme.accent)
                }
                .buttonStyle(.plain)
                .disabled(manager.isRefreshingAll || !manager.subscriptions.contains(where: \.enabled))

                Spacer()

                Text("只读时间轴叠加")
                    .font(.caption)
                    .foregroundStyle(theme.muted)
            }
            .padding(.vertical, 4)
        } header: {
            HStack {
                Text("日历 URL 订阅")
                Spacer()
                Button {
                    showAddSheet = true
                } label: {
                    Label("添加订阅", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(theme.accent, in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .textCase(nil)
            }
        }
        .listRowBackground(theme.surface)
        .task {
            manager.ensureLoaded()
        }
        .sheet(isPresented: $showAddSheet) {
            CalendarSubscriptionEditorSheet(
                initial: nil,
                onSave: { url, title, colorIndex, interval, allowHttp in
                    let result = await manager.addSubscription(
                        rawUrl: url,
                        title: title,
                        colorIndex: colorIndex,
                        refreshInterval: interval,
                        allowInsecureHttp: allowHttp
                    )
                    if case .success(let outcome) = result {
                        if let err = outcome.refreshError {
                            actions.showToast(message: "已添加订阅，但首次拉取失败：\(err)")
                        } else {
                            GokeFeedback.play(.success)
                            actions.showToast(message: "已添加订阅并完成拉取")
                        }
                    }
                    return result
                },
                onDelete: nil,
                onRefreshNow: nil
            )
            .gokeSheet(detents: [.medium, .large])
        }
        .sheet(item: $editingSubscription) { sub in
            CalendarSubscriptionEditorSheet(
                initial: sub,
                onSave: { url, title, colorIndex, interval, allowHttp in
                    let result = await manager.updateSubscription(
                        id: sub.id,
                        rawUrl: url,
                        title: title,
                        colorIndex: colorIndex,
                        refreshInterval: interval,
                        allowInsecureHttp: allowHttp
                    )
                    if case .success(let outcome) = result {
                        if let err = outcome.refreshError {
                            actions.showToast(message: "已保存订阅，但拉取失败：\(err)")
                        } else {
                            GokeFeedback.play(.success)
                            actions.showToast(message: "已保存订阅设置")
                        }
                    }
                    return result
                },
                onDelete: {
                    manager.deleteSubscription(id: sub.id)
                    actions.showToast(message: "已取消订阅「\(sub.title)」")
                },
                onRefreshNow: {
                    await manager.refreshOne(id: sub.id)
                }
            )
            .gokeSheet(detents: [.medium, .large])
        }
    }

    @ViewBuilder
    private func subscriptionRow(_ sub: CalendarSubscription) -> some View {
        let color = theme.courseColor(index: sub.colorIndex).barColor
        let isRefreshing = manager.refreshingIds.contains(sub.id)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Circle()
                    .fill(color.opacity(sub.enabled ? 1.0 : 0.35))
                    .frame(width: 10, height: 10)

                Button {
                    editingSubscription = sub
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sub.title)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(sub.enabled ? theme.ink : theme.muted)
                            .lineLimit(1)
                        Text(subtitleText(for: sub, isRefreshing: isRefreshing))
                            .font(.caption)
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                }

                Toggle(
                    "",
                    isOn: Binding(
                        get: { sub.enabled },
                        set: { newValue in
                            manager.toggleEnabled(id: sub.id, enabled: newValue)
                        }
                    )
                )
                .labelsHidden()
            }

            if let err = sub.lastError, !err.isEmpty {
                HStack(spacing: 8) {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(theme.error)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button("重试") {
                        Task {
                            let outcome = await manager.refreshOne(id: sub.id)
                            switch outcome {
                            case .updated, .notModified:
                                GokeFeedback.play(.success)
                            case .failed, .missing:
                                break
                            }
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.accent)
                    .buttonStyle(.plain)
                    .disabled(isRefreshing)
                }
                .padding(.leading, 22)
            }
        }
        .padding(.vertical, 2)
    }

    private func subtitleText(for sub: CalendarSubscription, isRefreshing: Bool) -> String {
        if !sub.enabled {
            return "已隐藏 · \(sub.refreshInterval.displayLabel)"
        }
        if isRefreshing {
            return "正在刷新…"
        }
        let syncedText = formatRelativeSync(sub.lastSyncedAt ?? sub.lastCheckedAt)
        return "\(sub.refreshInterval.displayLabel) · \(syncedText) · \(sub.eventCount) 条日程"
    }

    private func formatRelativeSync(_ millis: Int64?) -> String {
        guard let millis else { return "尚未同步" }
        let diffSec = max(0, Int64(Date().timeIntervalSince1970) - millis / 1000)
        let mins = diffSec / 60
        if mins < 1 { return "刚刚同步" }
        if mins < 60 { return "\(mins) 分钟前同步" }
        let hours = mins / 60
        if hours < 24 { return "\(hours) 小时前同步" }
        return "\(hours / 24) 天前同步"
    }
}

private struct CalendarSubscriptionEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.gokeTheme) private var theme

    let initial: CalendarSubscription?
    let onSave:
        (String, String, Int, SubscriptionRefreshInterval, Bool) async -> Result<
            SubscriptionSaveOutcome, SubscriptionError
        >
    let onDelete: (() -> Void)?
    let onRefreshNow: (() async -> SubscriptionRefreshOutcome)?

    @State private var url: String
    @State private var title: String
    @State private var colorIndex: Int
    @State private var refreshInterval: SubscriptionRefreshInterval
    @State private var allowInsecureHttp: Bool
    @State private var validationError: String?
    @State private var refreshFeedback: (message: String, isError: Bool)?
    @State private var isSaving: Bool = false
    @State private var isRefreshing: Bool = false
    @State private var showDeleteConfirm: Bool = false

    private var isBusy: Bool {
        isSaving || isRefreshing
    }

    init(
        initial: CalendarSubscription?,
        onSave:
            @escaping (String, String, Int, SubscriptionRefreshInterval, Bool) async -> Result<
                SubscriptionSaveOutcome, SubscriptionError
            >,
        onDelete: (() -> Void)?,
        onRefreshNow: (() async -> SubscriptionRefreshOutcome)?
    ) {
        self.initial = initial
        self.onSave = onSave
        self.onDelete = onDelete
        self.onRefreshNow = onRefreshNow
        _url = State(initialValue: initial?.url ?? "")
        _title = State(initialValue: initial?.title ?? "")
        _colorIndex = State(initialValue: initial?.colorIndex ?? 4)
        _refreshInterval = State(initialValue: initial?.refreshInterval ?? .HOURS_12)
        _allowInsecureHttp = State(initialValue: initial?.allowInsecureHttp ?? false)
    }

    private var isHttpUrl: Bool {
        url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http://")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("订阅地址") {
                    TextField("https:// 或 webcal:// 链接", text: $url)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: url) { _, newValue in
                            validationError = nil
                            refreshFeedback = nil
                            if !newValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix(
                                "http://")
                            {
                                allowInsecureHttp = false
                            }
                        }

                    if isHttpUrl {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("该链接使用未加密的 http:// 协议，可能存在数据被篡改风险。")
                                .font(.caption)
                                .foregroundStyle(theme.error)
                            Toggle("我了解风险，允许使用 http://", isOn: $allowInsecureHttp)
                                .font(.footnote)
                        }
                    }

                    if let validationError {
                        Text(validationError)
                            .font(.caption)
                            .foregroundStyle(theme.error)
                    }
                }
                .listRowBackground(theme.surface)

                Section("显示与刷新") {
                    TextField("显示名称（留空自动识别）", text: $title)

                    Picker("刷新频率", selection: $refreshInterval) {
                        ForEach(SubscriptionRefreshInterval.allCases, id: \.self) { interval in
                            Text(interval.displayLabel).tag(interval)
                        }
                    }

                    HStack(spacing: 12) {
                        Text("颜色")
                        Spacer()
                        ForEach(0..<8, id: \.self) { idx in
                            let color = theme.courseColor(index: idx).barColor
                            Button {
                                colorIndex = idx
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(color)
                                        .frame(width: 24, height: 24)
                                    if idx == colorIndex {
                                        Image(systemName: "checkmark")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(.white)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .listRowBackground(theme.surface)

                if initial != nil {
                    Section {
                        if let onRefreshNow {
                            Button {
                                Task {
                                    isRefreshing = true
                                    refreshFeedback = nil
                                    let outcome = await onRefreshNow()
                                    isRefreshing = false
                                    switch outcome {
                                    case .updated(let sub):
                                        GokeFeedback.play(.success)
                                        refreshFeedback = ("刷新成功，已同步 \(sub.eventCount) 条日程", false)
                                    case .notModified:
                                        GokeFeedback.play(.success)
                                        refreshFeedback = ("已是最新，暂无变更", false)
                                    case .failed(_, let message):
                                        refreshFeedback = (message, true)
                                    case .missing:
                                        refreshFeedback = ("未找到该订阅", true)
                                    }
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    if isRefreshing {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Image(systemName: "arrow.triangle.2.circlepath")
                                    }
                                    Text(isRefreshing ? "正在刷新…" : "立即刷新")
                                }
                            }
                            .disabled(isBusy)

                            if let feedback = refreshFeedback {
                                Text(feedback.message)
                                    .font(.caption)
                                    .foregroundStyle(feedback.isError ? theme.error : theme.success)
                            }
                        }
                        if onDelete != nil {
                            Button(role: .destructive) {
                                showDeleteConfirm = true
                            } label: {
                                Label("取消订阅", systemImage: "trash")
                            }
                            .disabled(isBusy)
                        }
                    }
                    .listRowBackground(theme.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .gokeRootScreen(background: .grouped)
            .navigationTitle(initial == nil ? "添加日历订阅" : "编辑日历订阅")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isBusy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "保存中…" : "保存") {
                        Task {
                            isSaving = true
                            let result = await onSave(url, title, colorIndex, refreshInterval, allowInsecureHttp)
                            isSaving = false
                            switch result {
                            case .success:
                                dismiss()
                            case .failure(let err):
                                validationError = err.message
                            }
                        }
                    }
                    .disabled(isBusy)
                }
            }
            .confirmationDialog("取消订阅？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("取消订阅", role: .destructive) {
                    onDelete?()
                    dismiss()
                }
                Button("保留", role: .cancel) {}
            } message: {
                Text("将移除此订阅链接及其本地缓存的所有只读日程。")
            }
        }
    }
}
