import Foundation
import GokeCore
import GokeShared
import SwiftUI

/// Unified Countdown Hub displaying pinned milestones, upcoming custom countdowns & exams,
/// optional category grouping, and a collapsed completed section.
struct CountdownsView: View {
    let openCreateOnAppear: Bool

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme

    @State private var selectedFilter: CountdownFilter = .all
    @State private var groupByCategory: Bool = false
    @State private var completedExpanded: Bool = false
    @State private var didConsumeCreateOnAppear: Bool = false

    init(openCreateOnAppear: Bool = false) {
        self.openCreateOnAppear = openCreateOnAppear
    }

    private var today: LocalDate {
        LocalDate.today()
    }

    private var scheduleState: CountdownScheduleState {
        CountdownSchedule.build(
            snapshot: container.liveSnapshot,
            today: today,
            filter: selectedFilter
        )
    }

    private var hasAnyEntries: Bool {
        !scheduleState.pinned.isEmpty
            || !scheduleState.upcoming.isEmpty
            || !scheduleState.completed.isEmpty
    }

    var body: some View {
        Group {
            if !hasAnyEntries && selectedFilter == .all {
                emptyStateView
            } else {
                List {
                    filterStripSection

                    if !hasAnyEntries {
                        Section {
                            VStack(spacing: 10) {
                                Text("当前筛选下暂无倒数日")
                                    .font(.subheadline)
                                    .foregroundStyle(theme.muted)
                                Button("新建倒数日") {
                                    openCreateCountdown()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(theme.accent)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                        }
                    } else {
                        if !scheduleState.pinned.isEmpty {
                            Section("置顶") {
                                ForEach(scheduleState.pinned) { entry in
                                    countdownRow(entry)
                                }
                            }
                        }

                        if !scheduleState.upcoming.isEmpty {
                            if groupByCategory {
                                groupedUpcomingSections(entries: scheduleState.upcoming)
                            } else {
                                Section("即将到来") {
                                    ForEach(scheduleState.upcoming) { entry in
                                        countdownRow(entry)
                                    }
                                }
                            }
                        }

                        if !scheduleState.completed.isEmpty {
                            completedSection(entries: scheduleState.completed)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .gokeRootScreen(background: .grouped)
            }
        }
        .background(theme.groupedBackground.ignoresSafeArea())
        .gokeDetailScreen(title: "倒数日")
        .toolbar {
            GokeAddToolbarItem(label: "新建倒数日") {
                openCreateCountdown()
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    withAnimation {
                        groupByCategory.toggle()
                    }
                } label: {
                    Image(systemName: groupByCategory ? "folder.fill" : "folder")
                }
                .accessibilityLabel(groupByCategory ? "取消按分类分组" : "按分类分组")
            }
        }
        .onAppear {
            if openCreateOnAppear && !didConsumeCreateOnAppear {
                didConsumeCreateOnAppear = true
                openCreateCountdown()
            }
        }
    }

    // MARK: - Filter Strip

    private var filterStripSection: some View {
        let items: [GokeInlineFilterItem<CountdownFilter>] = [
            GokeInlineFilterItem(id: .all, title: "全部"),
            GokeInlineFilterItem(id: .custom, title: "自定义"),
            GokeInlineFilterItem(id: .exams, title: "考试"),
        ]

        return Section {
            GokeInlineFilterStrip(
                items: items,
                selectedID: selectedFilter
            ) { selection in
                selectedFilter = selection
            }
        }
        .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 2, trailing: 12))
        .listRowBackground(Color.clear)
    }

    // MARK: - Grouped Upcoming Sections

    @ViewBuilder
    private func groupedUpcomingSections(entries: [CountdownEntry]) -> some View {
        let grouped = Dictionary(grouping: entries) { entry in
            entry.category.isEmpty ? "未分类" : entry.category
        }
        let sortedKeys = grouped.keys.sorted { lhs, rhs in
            if lhs == "未分类" { return false }
            if rhs == "未分类" { return true }
            return lhs < rhs
        }
        ForEach(sortedKeys, id: \.self) { categoryName in
            Section(categoryName) {
                ForEach(grouped[categoryName] ?? []) { entry in
                    countdownRow(entry)
                }
            }
        }
    }

    // MARK: - Completed Section

    private func completedSection(entries: [CountdownEntry]) -> some View {
        Section {
            DisclosureGroup(isExpanded: $completedExpanded) {
                ForEach(entries) { entry in
                    countdownRow(entry)
                }
            } label: {
                HStack(spacing: 6) {
                    Text("已结束")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.muted)
                    Text("\(entries.count)")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(theme.muted)
                }
            }
        }
    }

    // MARK: - Row

    private func countdownRow(_ entry: CountdownEntry) -> some View {
        let pair = theme.courseColor(index: entry.colorIndex)
        let accentColor = entry.isPast ? theme.muted : (entry.daysRemaining == 0 ? theme.error : pair.foreground)

        return Button {
            router.present(.eventEdit(eventId: entry.id))
        } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(accentColor)
                    .frame(width: 4, height: 38)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        if entry.isPinned {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(theme.accent)
                        }
                        Text(entry.title.isEmpty ? "未命名倒数日" : entry.title)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(entry.isPast ? theme.muted : theme.ink)
                            .lineLimit(1)
                    }

                    HStack(spacing: 6) {
                        Text(formatDate(entry.targetDate))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(theme.muted)

                        if entry.isExam {
                            Text("考试")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(theme.accent)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                        } else if !entry.category.isEmpty {
                            Text(entry.category)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(pair.foreground)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(pair.background, in: RoundedRectangle(cornerRadius: 4))
                        }

                        if !entry.note.isEmpty {
                            Text(entry.note)
                                .font(.caption)
                                .foregroundStyle(theme.muted)
                                .lineLimit(1)
                        } else if !entry.location.isEmpty {
                            Text(entry.location)
                                .font(.caption)
                                .foregroundStyle(theme.muted)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 1) {
                    Text(daysHeadline(entry.daysRemaining))
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(accentColor)
                        .lineLimit(1)

                    Text(daysCaption(entry.daysRemaining))
                        .font(.caption2)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                togglePin(entry)
            } label: {
                Label(
                    entry.isPinned ? "取消置顶" : "置顶",
                    systemImage: entry.isPinned ? "star.slash" : "star.fill"
                )
            }
            .tint(theme.accent)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                deleteEntry(entry)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label("还没有倒数日", systemImage: "hourglass")
        } description: {
            Text("记录考研、四六级、生日或重要里程碑，还可在桌面添加倒数日小组件。")
        } actions: {
            Button("新建倒数日") {
                openCreateCountdown()
            }
            .buttonStyle(.borderedProminent)
            .tint(theme.accent)
        }
    }

    // MARK: - Actions

    private func openCreateCountdown() {
        router.present(.eventEdit(initialDate: today.addingDays(7), initialKind: .COUNTDOWN))
    }

    private func togglePin(_ entry: CountdownEntry) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var updated = entry.event
        updated.important.toggle()
        updated.updatedAt = nowMillis
        let label = updated.important ? "已置顶「\(entry.title)」" : "已取消置顶「\(entry.title)」"
        let cs = ChangeSet(
            description: label,
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.modify(before: .event(entry.event), after: .event(updated))]
        )
        Task {
            _ = await actions.commit(cs, label: label)
        }
    }

    private func deleteEntry(_ entry: CountdownEntry) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let cs = ChangeSet(
            description: "删除倒数日「\(entry.title)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.remove(before: .event(entry.event))]
        )
        Task {
            _ = await actions.commit(cs, label: "已删除「\(entry.title)」")
        }
    }

    // MARK: - Formatting

    private func formatDate(_ date: LocalDate) -> String {
        String(format: "%04d/%02d/%02d", date.year, date.month, date.day)
    }

    private func daysHeadline(_ days: Int) -> String {
        if days == 0 { return "今天" }
        return "\(abs(days))天"
    }

    private func daysCaption(_ days: Int) -> String {
        if days > 0 { return "还有" }
        if days < 0 { return "已过" }
        return "就是今天"
    }
}
