import GokeCore
import GokeShared
import SwiftUI

/// Modal cross-entity global search sheet across live Courses, Exams, Events, and Todos.
struct GlobalSearchSheet: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var query: String = ""
    @State private var selectedCategory: GlobalSearchCategory = .all
    @FocusState private var isSearchFocused: Bool

    private var filterItems: [GokeInlineFilterItem<GlobalSearchCategory>] {
        [
            GokeInlineFilterItem(id: .all, title: "全部"),
            GokeInlineFilterItem(id: .courses, title: "课程"),
            GokeInlineFilterItem(id: .todos, title: "待办"),
            GokeInlineFilterItem(id: .events, title: "日程"),
            GokeInlineFilterItem(id: .exams, title: "考试"),
        ]
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchResult: GlobalSearchResult {
        GlobalSearch.search(
            snapshot: container.liveSnapshot,
            query: trimmedQuery,
            category: selectedCategory
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchHeader
                Divider()
                contentBody
            }
            .navigationTitle("全局搜索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            isSearchFocused = true
        }
    }

    private var searchHeader: some View {
        VStack(spacing: GokeSpacing.sm) {
            HStack(spacing: GokeSpacing.sm) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(theme.muted)
                    .accessibilityHidden(true)

                TextField("搜索课程、考试、日程、待办（支持 #清单 @标签 !优先级）", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($isSearchFocused)
                    .accessibilityLabel("全局搜索输入框")

                if !query.isEmpty {
                    Button {
                        query = ""
                        isSearchFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.muted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空搜索")
                }
            }
            .padding(.horizontal, GokeSpacing.md)
            .padding(.vertical, GokeSpacing.sm)
            .background(
                RoundedRectangle(cornerRadius: GokeRadius.md, style: .continuous)
                    .fill(theme.surfaceHigh)
            )
            .padding(.horizontal, GokeSpacing.md)
            .padding(.top, GokeSpacing.sm)

            GokeInlineFilterStrip(
                items: filterItems,
                selectedID: selectedCategory,
                distribution: .scrollable
            ) { category in
                selectedCategory = category
            }
            .padding(.horizontal, GokeSpacing.md)
        }
        .background(theme.paper)
    }

    @ViewBuilder
    private var contentBody: some View {
        if trimmedQuery.isEmpty {
            ContentUnavailableView(
                "全局搜索",
                systemImage: "magnifyingglass",
                description: Text("搜索课程、考试、日程与待办，支持 #清单、@标签、!优先级")
            )
        } else if searchResult.isEmpty {
            ContentUnavailableView {
                Label("没有匹配的结果", systemImage: "magnifyingglass")
            } description: {
                Text("换个关键词，或切换分类筛选试试。")
            } actions: {
                if selectedCategory != .all {
                    Button("查看全部分类") {
                        selectedCategory = .all
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button("清空搜索") {
                    query = ""
                    selectedCategory = .all
                    isSearchFocused = true
                }
                .buttonStyle(.bordered)
            }
        } else {
            List {
                if !searchResult.courses.isEmpty {
                    hitSection(title: "课程", hits: searchResult.courses)
                }
                if !searchResult.exams.isEmpty {
                    hitSection(title: "考试", hits: searchResult.exams)
                }
                if !searchResult.events.isEmpty {
                    hitSection(title: "日程", hits: searchResult.events)
                }
                if !searchResult.todos.isEmpty {
                    hitSection(title: "待办", hits: searchResult.todos)
                }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func hitSection(title: String, hits: [GlobalSearchHit]) -> some View {
        Section("\(title) · \(hits.count)") {
            ForEach(hits) { hit in
                Button {
                    activate(hit)
                } label: {
                    hitRow(hit)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityText(for: hit, sectionTitle: title))
            }
        }
    }

    private func hitRow(_ hit: GlobalSearchHit) -> some View {
        let isDoneTask = hit.task?.done == true
        return HStack(spacing: GokeSpacing.md) {
            Image(systemName: iconName(for: hit))
                .font(.body.weight(.medium))
                .foregroundStyle(iconTint(for: hit))
                .frame(width: 24, alignment: .center)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(hit.title)
                    .font(.body)
                    .foregroundStyle(isDoneTask ? theme.muted : theme.ink)
                    .strikethrough(isDoneTask)
                    .lineLimit(1)

                if !hit.subtitle.isEmpty {
                    Text(hit.subtitle)
                        .font(.caption)
                        .foregroundStyle(theme.muted)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.muted.opacity(0.7))
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    private func iconName(for hit: GlobalSearchHit) -> String {
        switch hit.category {
        case .courses:
            "book.closed"
        case .exams:
            "graduationcap"
        case .events:
            "calendar"
        case .todos:
            hit.task?.done == true ? "checkmark.circle.fill" : "circle"
        case .all:
            "magnifyingglass"
        }
    }

    private func iconTint(for hit: GlobalSearchHit) -> Color {
        switch hit.category {
        case .courses:
            return theme.accent
        case .exams:
            return theme.error
        case .events:
            return theme.secondary
        case .todos:
            if hit.task?.done == true {
                return theme.success
            }
            if let priority = hit.task?.priority, let color = theme.priorityColor(priority) {
                return color
            }
            return theme.accent
        case .all:
            return theme.accent
        }
    }

    private func accessibilityText(for hit: GlobalSearchHit, sectionTitle: String) -> String {
        if hit.subtitle.isEmpty {
            return "\(sectionTitle)，\(hit.title)"
        }
        return "\(sectionTitle)，\(hit.title)，\(hit.subtitle)"
    }

    private func activate(_ hit: GlobalSearchHit) {
        switch hit.entityKind {
        case .course:
            router.dismissSheet()
            router.selectTab(.timetable, popToRoot: false)
            router.push(.courseDetail(courseId: hit.id), in: .timetable)
        case .task:
            router.dismissAndPresent(.todoEdit(taskId: hit.id))
        case .event:
            if let date = hit.eventDate {
                router.requestedCalendarDate = date
            }
            router.selectTab(.calendar, popToRoot: false)
            router.dismissAndPresent(.eventEdit(eventId: hit.id))
        }
    }
}
