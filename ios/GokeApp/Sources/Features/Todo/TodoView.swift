import Foundation
import GokeCore
import GokeShared
import SwiftUI

// MARK: - Todo Filter Selection

private enum TodoFilter: Hashable, Sendable {
    case timeline
    case smart(SmartList)
    case list(String)
    case course(String)
}

private enum TodoViewMode: String, Hashable, Sendable {
    case list
    case matrix
}

private enum TodoSortMode: String, Hashable, Sendable, CaseIterable {
    case standard
    case priority
    case createdAt

    var title: String {
        switch self {
        case .standard: "按截止时间"
        case .priority: "按优先级"
        case .createdAt: "按最近更新"
        }
    }
}

private struct BulkRescheduleRequest: Identifiable, Hashable, Sendable {
    let id = UUID()
    let taskIds: [String]
}

private enum TodoViewSheet: Identifiable {
    case bulkReschedule(BulkRescheduleRequest)

    var id: String {
        switch self {
        case .bulkReschedule(let req):
            return "bulkReschedule:\(req.id.uuidString)"
        }
    }
}

private struct TodoSortedTimelineSection: Identifiable {
    let bucket: TaskBucket
    let tasks: [GokeTask]
    var id: TaskBucket { bucket }
}

private struct TodoSnapshotIndices {
    let sortedLists: [TaskList]
    let listsById: [String: TaskList]
    let coursesById: [String: Course]
    let subtasksByParent: [String: [GokeTask]]
    let subtaskProgressByParent: [String: (done: Int, total: Int)]
    let workspaceTags: [String]
}

private struct TodoDerivedViewData {
    let indices: TodoSnapshotIndices
    let effectiveDueByTaskId: [String: LocalDateTime]
    let overdueCount: Int
    let timelineSections: [TodoSortedTimelineSection]
    let smartTasks: [GokeTask]
    let listTasks: [GokeTask]
    let courseTasks: [GokeTask]
    let visibleTopTasks: [GokeTask]
}

@MainActor
private final class TodoDerivedCacheBox {
    private struct QueryKey: Equatable {
        let snapshotRevision: UInt64
        let focus: GokeFocusFilterConfiguration
        let selectedFilter: TodoFilter
        let selectedTag: String?
        let selectedPriority: Int?
        let searchQuery: String
        let showCompleted: Bool
        let sortMode: TodoSortMode
        let nowMinute: LocalDateTime
    }

    private var cachedIndicesRevision: UInt64?
    private var cachedIndices: TodoSnapshotIndices?
    private var cachedQueryKey: QueryKey?
    private var cachedData: TodoDerivedViewData?

    func resolve(
        snapshotRevision: UInt64,
        live: AppSnapshot,
        focus: GokeFocusFilterConfiguration,
        selectedFilter: TodoFilter,
        selectedTag: String?,
        selectedPriority: Int?,
        searchQuery: String,
        showCompleted: Bool,
        sortMode: TodoSortMode,
        nowMinute: LocalDateTime
    ) -> TodoDerivedViewData {
        let key = QueryKey(
            snapshotRevision: snapshotRevision,
            focus: focus,
            selectedFilter: selectedFilter,
            selectedTag: selectedTag,
            selectedPriority: selectedPriority,
            searchQuery: searchQuery,
            showCompleted: showCompleted,
            sortMode: sortMode,
            nowMinute: nowMinute
        )
        if key == cachedQueryKey, let cachedData {
            return cachedData
        }

        let indices: TodoSnapshotIndices
        if cachedIndicesRevision == snapshotRevision, let existing = cachedIndices {
            indices = existing
        } else {
            let sortedLists = live.lists.sorted { $0.sort < $1.sort }
            let listsById = Dictionary(uniqueKeysWithValues: live.lists.map { ($0.id, $0) })
            let coursesById = Dictionary(uniqueKeysWithValues: live.courses.map { ($0.id, $0) })
            var subtasksByParent: [String: [GokeTask]] = [:]
            for t in live.tasks where t.deletedAt == nil {
                if let pid = t.parentId {
                    subtasksByParent[pid, default: []].append(t)
                }
            }
            var subtaskProgressByParent: [String: (done: Int, total: Int)] = [:]
            subtaskProgressByParent.reserveCapacity(subtasksByParent.count)
            for key in subtasksByParent.keys {
                subtasksByParent[key]?.sort { $0.sortOrder < $1.sortOrder }
                if let subs = subtasksByParent[key], !subs.isEmpty {
                    var doneCount = 0
                    for sub in subs where sub.done { doneCount += 1 }
                    subtaskProgressByParent[key] = (done: doneCount, total: subs.count)
                }
            }
            let workspaceTags = TodoSearch.workspaceTags(from: live.tasks)
            indices = TodoSnapshotIndices(
                sortedLists: sortedLists,
                listsById: listsById,
                coursesById: coursesById,
                subtasksByParent: subtasksByParent,
                subtaskProgressByParent: subtaskProgressByParent,
                workspaceTags: workspaceTags
            )
            cachedIndicesRevision = snapshotRevision
            cachedIndices = indices
        }

        let filteredTasks = Self.filteredBaseTasks(
            from: live,
            focus: focus,
            selectedTag: selectedTag,
            selectedPriority: selectedPriority,
            searchText: searchQuery,
            listsById: indices.listsById,
            subtasksByParent: indices.subtasksByParent
        )

        var effectiveDueByTaskId: [String: LocalDateTime] = [:]
        effectiveDueByTaskId.reserveCapacity(filteredTasks.count)
        let currentSemester = live.currentSemester
        let courseIndex = currentSemester.map {
            CourseOccurrenceIndex(semester: $0, courses: live.courses, exceptions: live.exceptions)
        }
        for task in filteredTasks where task.parentId == nil {
            if let due = TaskLogic.effectiveDue(
                task: task,
                index: courseIndex,
                now: nowMinute
            ) {
                effectiveDueByTaskId[task.id] = due
            }
        }
        let dueLookup: (GokeTask) -> LocalDateTime? = { effectiveDueByTaskId[$0.id] }

        // Single TaskLogic.timeline pass feeds both overdueCount and timeline sections.
        let rawTimelineSections = TaskLogic.timeline(filteredTasks, now: nowMinute, dueOf: dueLookup)
        let overdueCount = rawTimelineSections.first(where: { $0.bucket == .OVERDUE })?.tasks.count ?? 0

        let timelineSections: [TodoSortedTimelineSection]
        let smartTasks: [GokeTask]
        let listTasks: [GokeTask]
        let courseTasks: [GokeTask]
        let visibleTopTasks: [GokeTask]

        switch selectedFilter {
        case .timeline:
            let visibleRaw =
                showCompleted
                ? rawTimelineSections
                : rawTimelineSections.filter { $0.bucket != .DONE }
            timelineSections = visibleRaw.map { section in
                let ordered =
                    (section.bucket == .DONE || sortMode == .standard)
                    ? section.tasks
                    : Self.sortTasks(section.tasks, sortMode: sortMode, dueOf: dueLookup)
                return TodoSortedTimelineSection(bucket: section.bucket, tasks: ordered)
            }
            smartTasks = []
            listTasks = []
            courseTasks = []
            visibleTopTasks = timelineSections.flatMap(\.tasks)

        case .smart(let smartList):
            timelineSections = []
            let rawFiltered = TaskLogic.filter(
                filteredTasks,
                smartList: smartList,
                index: courseIndex,
                now: nowMinute
            )
            smartTasks =
                (smartList == .DONE || sortMode == .standard)
                ? rawFiltered
                : Self.sortTasks(rawFiltered, sortMode: sortMode, dueOf: dueLookup)
            listTasks = []
            courseTasks = []
            visibleTopTasks = smartTasks

        case .list(let listId):
            timelineSections = []
            smartTasks = []
            let baseListTasks = TaskLogic.topLevel(filteredTasks).filter {
                $0.listId == listId && (showCompleted || !$0.done)
            }
            listTasks = Self.sortTasks(baseListTasks, sortMode: sortMode, dueOf: dueLookup)
            courseTasks = []
            visibleTopTasks = listTasks

        case .course(let courseId):
            timelineSections = []
            smartTasks = []
            listTasks = []
            let scopedTasks: [GokeTask] =
                if let target = indices.coursesById[courseId] {
                    TaskLogic.forCourse(
                        filteredTasks, courses: live.courses, target: target, includeDone: showCompleted)
                } else {
                    TaskLogic.topLevel(filteredTasks).filter { $0.courseId == courseId && (showCompleted || !$0.done) }
                }
            courseTasks = Self.sortTasks(scopedTasks, sortMode: sortMode, dueOf: dueLookup)
            visibleTopTasks = courseTasks
        }

        let result = TodoDerivedViewData(
            indices: indices,
            effectiveDueByTaskId: effectiveDueByTaskId,
            overdueCount: overdueCount,
            timelineSections: timelineSections,
            smartTasks: smartTasks,
            listTasks: listTasks,
            courseTasks: courseTasks,
            visibleTopTasks: visibleTopTasks
        )
        cachedQueryKey = key
        cachedData = result
        return result
    }

    private static func filteredBaseTasks(
        from live: AppSnapshot,
        focus: GokeFocusFilterConfiguration,
        selectedTag: String?,
        selectedPriority: Int?,
        searchText: String,
        listsById: [String: TaskList],
        subtasksByParent: [String: [GokeTask]]
    ) -> [GokeTask] {
        var result = live.tasks.filter { $0.deletedAt == nil }
        if focus.hideNonAcademicTasks {
            result = result.filter { $0.courseId != nil }
        }
        if let tag = focus.focusTag?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty {
            result = result.filter { $0.tags.contains(tag) }
        }
        if let tag = selectedTag?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty {
            result = result.filter { $0.parentId != nil || TodoSearch.matchesTag(task: $0, tag: tag) }
        }
        if let p = selectedPriority {
            result = result.filter { $0.parentId != nil || $0.priority == p }
        }
        let parsedQuery = TodoSearch.parse(searchText)
        if !parsedQuery.isEmpty {
            result = result.filter { task in
                if task.parentId != nil { return true }
                let listName = task.listId.flatMap { listsById[$0]?.name }
                let subs = subtasksByParent[task.id] ?? []
                return TodoSearch.matches(
                    query: parsedQuery,
                    task: task,
                    subtasks: subs,
                    listName: listName
                )
            }
        }
        return result
    }

    private static func sortTasks(
        _ tasks: [GokeTask],
        sortMode: TodoSortMode,
        dueOf: (GokeTask) -> LocalDateTime?
    ) -> [GokeTask] {
        tasks.sorted { lhs, rhs in
            if lhs.done != rhs.done { return !lhs.done }
            switch sortMode {
            case .standard:
                let ld = dueOf(lhs)
                let rd = dueOf(rhs)
                if (ld == nil) != (rd == nil) { return ld != nil }
                if let ld, let rd, ld != rd { return ld < rd }
                if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
                return lhs.sortOrder < rhs.sortOrder
            case .priority:
                if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
                let ld = dueOf(lhs)
                let rd = dueOf(rhs)
                if (ld == nil) != (rd == nil) { return ld != nil }
                if let ld, let rd, ld != rd { return ld < rd }
                return lhs.sortOrder < rhs.sortOrder
            case .createdAt:
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return lhs.sortOrder < rhs.sortOrder
            }
        }
    }
}

// MARK: - TodoView

/// Native Todo tab (Reminders-style):
/// - Large navigation title that doubles as the list/smart-view switcher (`toolbarTitleMenu`).
/// - System `.searchable` with structured queries (`#清单 @标签 !高` + subtask title match via `TodoSearch`).
/// - `List(.insetGrouped)` with native `.swipeActions` / `.contextMenu`, collapsible timeline buckets
///   (default collapsed: `LATER, DONE`), per-bucket `+` quick-add and 100-item `DONE` truncation.
/// - Multi-select mode swaps the toolbar (全选 / 完成) and shows a bottom-bar of bulk actions.
/// - Inline subtask expansion and specialised Exam / Dropped rows.
struct TodoView: View {
    private static let maxDoneVisible = 100

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var derivedCache = TodoDerivedCacheBox()
    @State private var clockTick: Int = 0
    @AppStorage("goke.todo.viewMode") private var viewModeRaw: String = TodoViewMode.list.rawValue

    @State private var selectedFilter: TodoFilter = .timeline
    @State private var selectedTag: String?
    @State private var selectedPriority: Int?
    @State private var sortMode: TodoSortMode = .standard
    @State private var showCompleted: Bool = true
    @State private var isSearching: Bool = false
    @State private var searchText: String = ""

    @State private var collapsedBuckets: Set<TaskBucket> = [.LATER, .DONE]
    @State private var expandedSubtaskParents: Set<String> = []
    @State private var inlineSubtaskDrafts: [String: String] = [:]
    @FocusState private var focusedInlineSubtaskParentId: String?

    @State private var isSelecting: Bool = false
    @State private var selectedIds: Set<String> = []
    @State private var showBulkDeleteConfirm: Bool = false

    @State private var showNewListAlert: Bool = false
    @State private var newListName: String = ""
    @State private var newListColorIndex: Int = 1
    @State private var renamingList: TaskList?
    @State private var renameListName: String = ""
    @State private var deletingList: TaskList?
    @State private var activeSheet: TodoViewSheet?

    @State private var swipeCommitTrigger: Int = 0

    init() {}

    private var supportsShowCompletedToggle: Bool {
        if case .smart = selectedFilter { return false }
        return true
    }

    private var hasNonSearchFilter: Bool {
        selectedFilter != .timeline
            || selectedTag != nil
            || selectedPriority != nil
            || (supportsShowCompletedToggle && !showCompleted)
    }

    private var hasSearchQuery: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasActiveFilter: Bool {
        hasNonSearchFilter || hasSearchQuery
    }

    private var viewMode: TodoViewMode {
        TodoViewMode(rawValue: viewModeRaw) ?? .list
    }

    private var activeListIdForQuickAdd: String? {
        if case .list(let id) = selectedFilter { return id }
        return nil
    }

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let
        let _ = clockTick
        let now = LocalDateTime.now()
        let nowMinute = LocalDateTime(
            date: now.date,
            time: LocalTime(hour: now.time.hour, minute: now.time.minute, second: 0)
        )
        let live = container.liveSnapshot
        let focus = container.intentBridge.focusFilter
        let derived = derivedCache.resolve(
            snapshotRevision: container.snapshotRevision,
            live: live,
            focus: focus,
            selectedFilter: selectedFilter,
            selectedTag: selectedTag,
            selectedPriority: selectedPriority,
            searchQuery: searchText,
            showCompleted: showCompleted,
            sortMode: sortMode,
            nowMinute: nowMinute
        )
        let sortedLists = derived.indices.sortedLists
        let coursesById = derived.indices.coursesById
        let listsById = derived.indices.listsById
        let visibleTopTasks = derived.visibleTopTasks
        let visibleSelectedTasks =
            isSelecting
            ? visibleTopTasks.filter { selectedIds.contains($0.id) }
            : []
        let simplifyMotion = GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
        let hasSelection = !visibleSelectedTasks.isEmpty
        let navTitle: String =
            if isSelecting {
                "已选 \(visibleSelectedTasks.count) 项"
            } else {
                activeFilterTitle(listsById: listsById, coursesById: coursesById)
            }

        Group {
            if viewMode == .matrix {
                todoMatrixContent(
                    visibleTopTasks: visibleTopTasks,
                    effectiveDueByTaskId: derived.effectiveDueByTaskId,
                    now: nowMinute,
                    simplifyMotion: simplifyMotion
                )
            } else {
                todoList(
                    derived: derived,
                    now: nowMinute,
                    focus: focus,
                    coursesById: coursesById
                )
                .listStyle(.insetGrouped)
                .listSectionSpacing(.compact)
                .scrollDismissesKeyboard(.interactively)
                .overlay {
                    if visibleTopTasks.isEmpty {
                        emptyStateView(focus: focus)
                    }
                }
            }
        }
        .animation(simplifyMotion ? nil : GokeMotion.snappy, value: container.snapshotRevision)
        .gokeSwipeCommitFeedback(trigger: swipeCommitTrigger)
        .gokeRootScreen(background: .grouped)
        .navigationTitle(navTitle)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $searchText,
            isPresented: $isSearching,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: "搜索待办、#清单、@标签"
        )
        .submitLabel(.search)
        .toolbar {
            if isSelecting {
                ToolbarItem(placement: .topBarLeading) {
                    let hasUndone = visibleTopTasks.contains { !$0.done }
                    let allSelected =
                        !visibleTopTasks.isEmpty
                        && visibleTopTasks.allSatisfy {
                            (hasUndone && $0.done) || selectedIds.contains($0.id)
                        }
                    Button(allSelected ? "取消全选" : "全选") {
                        for task in visibleTopTasks where !hasUndone || !task.done {
                            if allSelected {
                                selectedIds.remove(task.id)
                            } else {
                                selectedIds.insert(task.id)
                            }
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { exitSelectionMode() }
                        .fontWeight(.semibold)
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    bulkToolbar(
                        selectedTasks: visibleSelectedTasks,
                        allVisibleTasks: visibleTopTasks,
                        lists: sortedLists,
                        now: now,
                        hasSelection: hasSelection
                    )
                }
            } else {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        filterMenuItems(
                            lists: sortedLists,
                            courses: live.courses,
                            overdueCount: derived.overdueCount
                        )
                    } label: {
                        Label("切换清单", systemImage: "line.3.horizontal")
                    }
                    .accessibilityLabel("切换待办清单")
                }
                // Hidden while multi-selecting.
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        let next: TodoViewMode = viewMode == .matrix ? .list : .matrix
                        viewModeRaw = next.rawValue
                        if next == .matrix, isSelecting {
                            exitSelectionMode()
                        }
                    } label: {
                        Label(
                            viewMode == .matrix ? "列表视图" : "四象限视图",
                            systemImage: viewMode == .matrix ? "list.bullet" : "square.grid.2x2"
                        )
                    }
                    .accessibilityLabel(viewMode == .matrix ? "切换为列表视图" : "切换为四象限视图")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        router.presentGlobalSearch()
                    } label: {
                        Label("全局搜索", systemImage: "magnifyingglass")
                    }
                    .accessibilityLabel("全局搜索")
                }
                GokeAddToolbarItem(
                    label: "快速添加",
                    accessibilityLabel: "快速添加待办"
                ) {
                    router.presentQuickAdd(defaultListId: activeListIdForQuickAdd)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        router.push(.focusStats, in: .todo)
                    } label: {
                        Image(systemName: "chart.bar.xaxis")
                    }
                    .accessibilityLabel("专注统计")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    moreMenu(
                        listCount: live.lists.count,
                        listsById: listsById,
                        workspaceTags: derived.indices.workspaceTags
                    )
                }
            }
        }
        .toolbar(isSelecting ? .hidden : .automatic, for: .tabBar)
        .alert("新建清单", isPresented: $showNewListAlert) {
            TextField("清单名称", text: $newListName)
            Button("取消", role: .cancel) {}
            Button("创建") { createTaskList() }
                .disabled(newListName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert(
            "重命名清单",
            isPresented: Binding(
                get: { renamingList != nil },
                set: { if !$0 { renamingList = nil } }
            )
        ) {
            TextField("清单名称", text: $renameListName)
            Button("取消", role: .cancel) { renamingList = nil }
            Button("保存") {
                if let list = renamingList {
                    renameTaskList(list, newName: renameListName)
                }
                renamingList = nil
            }
            .disabled(renameListName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog(
            "删除清单「\(deletingList?.name ?? "")」？",
            isPresented: Binding(
                get: { deletingList != nil },
                set: { if !$0 { deletingList = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除清单", role: .destructive) {
                if let list = deletingList {
                    deleteTaskList(list)
                }
                deletingList = nil
            }
            Button("取消", role: .cancel) { deletingList = nil }
        } message: {
            Text("该清单中的待办将移回收集箱，不会丢失。")
        }
        .confirmationDialog(
            "删除 \(visibleSelectedTasks.count) 项待办？",
            isPresented: $showBulkDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("移入回收站", role: .destructive) { bulkDelete(visibleSelectedTasks) }
            Button("取消", role: .cancel) {}
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .bulkReschedule(let req):
                RescheduleTaskSheet(taskIds: req.taskIds) {
                    exitSelectionMode()
                }
                .gokeSheet(detents: [.medium, .large])
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                clockTick &+= 1
            }
        }
        .onChange(of: derived.indices.workspaceTags) { _, tags in
            if let current = selectedTag {
                let normalized = current.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let matched = tags.first { $0.lowercased() == normalized }
                if matched != current {
                    selectedTag = matched
                }
            }
        }
        .onChange(of: router.reselectCount(for: .todo)) { _, _ in
            withAnimation(GokeMotion.standard(reduceMotion: reduceMotion)) {
                selectedFilter = .timeline
                selectedTag = nil
                selectedPriority = nil
                isSearching = false
                searchText = ""
                exitSelectionMode()
            }
        }
    }

    // MARK: - Toolbar

    private var filterIsActive: Bool {
        selectedTag != nil
            || selectedPriority != nil
            || sortMode != .standard
            || (supportsShowCompletedToggle && !showCompleted)
    }

    private func moreMenu(
        listCount: Int,
        listsById: [String: TaskList],
        workspaceTags: [String]
    ) -> some View {
        Menu {
            Section("筛选与排序") {
                Picker(
                    selection: Binding(
                        get: { sortMode },
                        set: { next in
                            withAnimation(GokeMotion.snappy(policy: performance)) { sortMode = next }
                        }
                    )
                ) {
                    ForEach(TodoSortMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                } label: {
                    Label("排序", systemImage: "arrow.up.arrow.down")
                }
                .pickerStyle(.menu)

                if !workspaceTags.isEmpty {
                    Picker(
                        selection: Binding(
                            get: { selectedTag },
                            set: { next in
                                withAnimation(GokeMotion.snappy(policy: performance)) { selectedTag = next }
                            }
                        )
                    ) {
                        Text("全部标签").tag(String?.none)
                        ForEach(workspaceTags, id: \.self) { tag in
                            Text(tag).tag(String?.some(tag))
                        }
                    } label: {
                        Label("标签", systemImage: "tag")
                    }
                    .pickerStyle(.menu)
                }

                Picker(
                    selection: Binding(
                        get: { selectedPriority },
                        set: { next in
                            withAnimation(GokeMotion.snappy(policy: performance)) { selectedPriority = next }
                        }
                    )
                ) {
                    Text("全部优先级").tag(Int?.none)
                    Text("高").tag(Int?.some(3))
                    Text("中").tag(Int?.some(2))
                    Text("低").tag(Int?.some(1))
                } label: {
                    Label("优先级", systemImage: "flag")
                }
                .pickerStyle(.menu)

                if supportsShowCompletedToggle {
                    Toggle(
                        isOn: Binding(
                            get: { showCompleted },
                            set: { next in
                                withAnimation(GokeMotion.snappy(policy: performance)) { showCompleted = next }
                            }
                        )
                    ) {
                        Label("显示已完成", systemImage: "checkmark.circle")
                    }
                }

                if filterIsActive {
                    Button(role: .destructive) {
                        withAnimation(GokeMotion.snappy(policy: performance)) {
                            selectedTag = nil
                            selectedPriority = nil
                            sortMode = .standard
                            showCompleted = true
                        }
                    } label: {
                        Label("清除筛选", systemImage: "xmark.circle")
                    }
                }
            }

            if case .list(let lid) = selectedFilter, let activeList = listsById[lid] {
                Section("当前清单") {
                    Button {
                        renameListName = activeList.name
                        renamingList = activeList
                    } label: {
                        Label("重命名清单", systemImage: "pencil")
                    }

                    Button(role: .destructive) {
                        deletingList = activeList
                    } label: {
                        Label("删除清单", systemImage: "trash")
                    }
                }
            }

            Section("管理") {
                Button {
                    withAnimation(GokeMotion.snappy(policy: performance)) {
                        isSelecting = true
                        selectedIds = []
                    }
                } label: {
                    Label("批量管理", systemImage: "checklist")
                }

                Button {
                    router.present(.morningTidy)
                } label: {
                    Label("整理逾期", systemImage: "sunrise")
                }

                Button {
                    router.present(.batchAdd(lines: []))
                } label: {
                    Label("批量添加", systemImage: "text.badge.plus")
                }

                Button {
                    promptNewList(listCount: listCount)
                } label: {
                    Label("新建清单…", systemImage: "folder.badge.plus")
                }
            }
        } label: {
            Label(
                "更多",
                systemImage: filterIsActive ? "ellipsis.circle.fill" : "ellipsis.circle"
            )
        }
        .accessibilityLabel("更多待办操作")
        .accessibilityValue(filterIsActive ? "已启用筛选" : "")
    }

    @ViewBuilder
    private func bulkToolbar(
        selectedTasks: [GokeTask],
        allVisibleTasks: [GokeTask],
        lists: [TaskList],
        now: LocalDateTime,
        hasSelection: Bool
    ) -> some View {
        Button {
            activeSheet = .bulkReschedule(BulkRescheduleRequest(taskIds: selectedTasks.map(\.id)))
        } label: {
            Label("改期", systemImage: "calendar.badge.clock")
        }
        .disabled(!hasSelection)

        Spacer()

        Menu {
            Button("收集箱") {
                bulkMoveToList(selectedTasks, listId: nil, listName: "收集箱")
            }
            ForEach(lists) { list in
                Button(list.name) {
                    bulkMoveToList(selectedTasks, listId: list.id, listName: list.name)
                }
            }
        } label: {
            Label("清单", systemImage: "folder")
        }
        .disabled(!hasSelection)

        Spacer()

        Menu {
            Button("高") { bulkSetPriority(selectedTasks, priority: 3) }
            Button("中") { bulkSetPriority(selectedTasks, priority: 2) }
            Button("低") { bulkSetPriority(selectedTasks, priority: 1) }
            Button("无") { bulkSetPriority(selectedTasks, priority: 0) }
        } label: {
            Label("优先级", systemImage: "flag")
        }
        .disabled(!hasSelection)

        Spacer()

        let hasUndoneSelected = selectedTasks.contains(where: { !$0.done })
        let hasDoneSelected = selectedTasks.contains(where: { $0.done })
        if !hasUndoneSelected && hasDoneSelected {
            Button {
                bulkReopen(selectedTasks)
            } label: {
                Label("重新打开", systemImage: "arrow.uturn.backward.circle")
            }
            .disabled(!hasSelection)
        } else {
            Button {
                bulkComplete(selectedTasks, allVisible: allVisibleTasks, now: now)
            } label: {
                Label("完成", systemImage: "checkmark.circle")
            }
            .disabled(!hasUndoneSelected)
        }

        Spacer()

        Button(role: .destructive) {
            showBulkDeleteConfirm = true
        } label: {
            Label("删除", systemImage: "trash")
        }
        .disabled(!hasSelection)
    }

    // MARK: - List Content

    private func todoList(
        derived: TodoDerivedViewData,
        now: LocalDateTime,
        focus: GokeFocusFilterConfiguration,
        coursesById: [String: Course]
    ) -> some View {
        let showFocusBanner = focus.hideNonAcademicTasks || (focus.focusTag?.isEmpty == false)

        return List {
            if showFocusBanner {
                Section {
                    focusFilterBanner(focus: focus)
                }
            }

            switch selectedFilter {
            case .timeline:
                if !derived.timelineSections.isEmpty && derived.timelineSections.allSatisfy({ $0.bucket == .DONE }) {
                    Section {
                        VStack(spacing: 10) {
                            Image(systemName: "checkmark.seal")
                                .font(.title2)
                                .foregroundStyle(theme.accent)
                            Text("暂无未完成待办")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text("已完成项已折叠在下方，随时可新建待办")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button("快速添加") {
                                router.presentQuickAdd(defaultListId: activeListIdForQuickAdd)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .padding(.top, 2)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, GokeSpacing.md)
                    }
                }
                ForEach(derived.timelineSections) { section in
                    timelineSection(section, derived: derived, now: now)
                }

            case .smart(let smartList):
                let filtered = derived.smartTasks
                Section {
                    taskRows(
                        smartList == .DONE ? Array(filtered.prefix(Self.maxDoneVisible)) : filtered,
                        derived: derived,
                        now: now
                    )
                } footer: {
                    if smartList == .DONE && filtered.count > Self.maxDoneVisible {
                        truncationFooter(total: filtered.count)
                    }
                }

            case .list:
                Section {
                    taskRows(derived.listTasks, derived: derived, now: now)
                }

            case .course:
                Section {
                    taskRows(derived.courseTasks, derived: derived, now: now)
                }
            }
        }
    }

    private func timelineSection(
        _ section: TodoSortedTimelineSection,
        derived: TodoDerivedViewData,
        now: LocalDateTime
    ) -> some View {
        let isSearchQueryActive = hasSearchQuery
        let isCollapsed = !isSearchQueryActive && collapsedBuckets.contains(section.bucket)
        let orderedTasks = section.tasks
        let displayTasks =
            section.bucket == .DONE
            ? Array(orderedTasks.prefix(Self.maxDoneVisible))
            : orderedTasks

        return Section {
            if !isCollapsed {
                taskRows(displayTasks, derived: derived, now: now)
            }
        } header: {
            sectionHeader(
                bucket: section.bucket,
                title: bucketTitle(section.bucket),
                count: orderedTasks.count,
                isCollapsed: isCollapsed,
                onToggleCollapse: {
                    if !isSearchQueryActive {
                        toggleBucket(section.bucket)
                    }
                }
            )
        } footer: {
            if !isCollapsed && section.bucket == .DONE && orderedTasks.count > Self.maxDoneVisible {
                truncationFooter(total: orderedTasks.count)
            }
        }
    }

    private func truncationFooter(total: Int) -> some View {
        Text("仅显示最近 \(Self.maxDoneVisible) 项，共 \(total) 项")
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .center)
    }

    @ViewBuilder
    private func taskRows(
        _ tasks: [GokeTask],
        derived: TodoDerivedViewData,
        now: LocalDateTime
    ) -> some View {
        ForEach(tasks) { task in
            taskRowWithSubtasks(
                task: task,
                now: now,
                effectiveDue: derived.effectiveDueByTaskId[task.id],
                coursesById: derived.indices.coursesById,
                listsById: derived.indices.listsById,
                subtasks: derived.indices.subtasksByParent[task.id] ?? [],
                subtaskProgress: derived.indices.subtaskProgressByParent[task.id]
            )
        }
    }

    // MARK: - Section Header

    private func sectionHeader(
        bucket: TaskBucket,
        title: String,
        count: Int,
        isCollapsed: Bool,
        onToggleCollapse: @escaping () -> Void
    ) -> some View {
        let titleStyle: Color = bucket == .OVERDUE ? theme.error : .secondary

        return HStack(spacing: 6) {
            Button(action: onToggleCollapse) {
                HStack(spacing: 6) {
                    Text(title)
                        .foregroundStyle(titleStyle)
                    Text("\(count)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline.weight(.semibold))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title)，\(count) 项")
            .accessibilityValue(isCollapsed ? "已折叠" : "已展开")
            .accessibilityHint("双击切换折叠")

            if bucket == .OVERDUE && !isSelecting {
                Button("整理") {
                    router.present(.morningTidy)
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.mini)
                .tint(theme.error)
                .accessibilityLabel("整理逾期待办")
            }
        }
        .textCase(nil)
    }
    // MARK: - Task Row + Inline Subtasks

    @ViewBuilder
    private func taskRowWithSubtasks(
        task: GokeTask,
        now: LocalDateTime,
        effectiveDue: LocalDateTime?,
        coursesById: [String: Course],
        listsById: [String: TaskList],
        subtasks: [GokeTask],
        subtaskProgress: (done: Int, total: Int)?
    ) -> some View {
        let isOverdue = TaskLogic.isOverdue(task, due: effectiveDue, now: now)
        let swapSwipe = container.settingsStore.settings.swapSwipe
        let isExpanded = expandedSubtaskParents.contains(task.id)
        let isSelected = selectedIds.contains(task.id)
        let focusedMinutes = FocusAnalytics.focusedMinutesByTask(in: container.liveSnapshot)[task.id] ?? 0

        TodoTaskRow(
            task: task,
            effectiveDue: effectiveDue,
            isOverdue: isOverdue,
            now: now,
            course: task.courseId.flatMap { coursesById[$0] },
            list: task.listId.flatMap { listsById[$0] },
            subtaskProgress: subtaskProgress,
            focusedMinutes: focusedMinutes,
            isSubtasksExpanded: isExpanded,
            isSelecting: isSelecting,
            isSelected: isSelected,
            onToggleComplete: {
                if isSelecting {
                    toggleSelection(task.id)
                } else {
                    toggleTaskCompletion(task, now: now)
                }
            },
            onOpenDetail: {
                if isSelecting {
                    toggleSelection(task.id)
                } else {
                    router.present(.todoEdit(taskId: task.id))
                }
            },
            onStartFocus: (!task.done && !task.dropped && task.source != .PARCEL)
                ? {
                    router.push(.focusTimer(taskId: task.id), in: .todo)
                }
                : nil,
            onToggleExpandSubtasks: (subtasks.isEmpty && !isExpanded)
                ? nil
                : {
                    withAnimation(GokeMotion.snappy(policy: performance)) {
                        if isExpanded {
                            expandedSubtaskParents.remove(task.id)
                            if focusedInlineSubtaskParentId == task.id {
                                focusedInlineSubtaskParentId = nil
                            }
                        } else {
                            expandedSubtaskParents.insert(task.id)
                        }
                    }
                }
        )
        .gokeZoomSource(id: "todo-\(task.id)")
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if !isSelecting {
                if swapSwipe {
                    rescheduleSwipeButton(task)
                } else {
                    completeSwipeButton(task, now: now)
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: swapSwipe) {
            if !isSelecting {
                if swapSwipe {
                    completeSwipeButton(task, now: now)
                    deleteSwipeButton(task)
                } else {
                    deleteSwipeButton(task)
                    rescheduleSwipeButton(task)
                }
            }
        }
        .contextMenu {
            Button {
                toggleTaskCompletion(task, now: now)
            } label: {
                Label(
                    task.done ? "重新打开" : "标记完成",
                    systemImage: task.done ? "arrow.uturn.backward" : "checkmark.circle"
                )
            }
            Button {
                router.present(.rescheduleTask(taskId: task.id))
            } label: {
                Label("改期", systemImage: "calendar.badge.clock")
            }
            Button {
                router.present(.todoEdit(taskId: task.id))
            } label: {
                Label("编辑详情", systemImage: "pencil")
            }
            if !task.done {
                Button {
                    startInlineSubtaskAdd(for: task)
                } label: {
                    Label("添加子任务", systemImage: "plus.circle")
                }
                Button {
                    withAnimation(GokeMotion.snappy(policy: performance)) {
                        isSelecting = true
                        selectedIds = [task.id]
                    }
                } label: {
                    Label("多选", systemImage: "checklist")
                }
            }
            Divider()
            Button(role: .destructive) {
                deleteTask(task)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
        .accessibilityAction(named: task.done ? "重新打开" : "标记完成") {
            toggleTaskCompletion(task, now: now)
        }
        .accessibilityAction(named: "改期") {
            router.present(.rescheduleTask(taskId: task.id))
        }
        .accessibilityAction(named: "添加子任务") {
            if !task.done {
                startInlineSubtaskAdd(for: task)
            }
        }
        .accessibilityAction(named: "删除") {
            deleteTask(task)
        }

        // Inline expanded subtasks + quick add
        if isExpanded && (!subtasks.isEmpty || !task.done) {
            ForEach(subtasks) { sub in
                HStack(spacing: 12) {
                    Button {
                        toggleTaskCompletion(sub, now: now)
                    } label: {
                        Image(systemName: sub.done ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(sub.done ? Color.secondary : Color.accentColor)
                            .font(.title3)
                            .frame(minWidth: 28, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(sub.done ? "标记子任务未完成" : "标记子任务已完成")

                    Button {
                        router.present(.todoEdit(taskId: sub.id))
                    } label: {
                        Text(sub.title)
                            .font(.subheadline)
                            .foregroundStyle(sub.done ? Color.secondary : Color.primary)
                            .lineLimit(3)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.leading)
            }

            HStack(spacing: 12) {
                // swiftlint:disable:next no_raw_toolbar_plus_button
                Image(systemName: "plus")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 28)
                TextField(
                    "添加子任务…",
                    text: Binding(
                        get: { inlineSubtaskDrafts[task.id] ?? "" },
                        set: { inlineSubtaskDrafts[task.id] = $0 }
                    )
                )
                .font(.subheadline)
                .focused($focusedInlineSubtaskParentId, equals: task.id)
                .submitLabel(.done)
                .onSubmit {
                    commitInlineSubtask(parent: task, existingCount: subtasks.count)
                }
                if !(inlineSubtaskDrafts[task.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("添加") {
                        commitInlineSubtask(parent: task, existingCount: subtasks.count)
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                }
            }
            .padding(.leading)
            .frame(minHeight: 44)
        }
    }

    private func completeSwipeButton(_ task: GokeTask, now: LocalDateTime) -> some View {
        Button {
            swipeCommitTrigger &+= 1
            toggleTaskCompletion(task, now: now)
        } label: {
            Label(
                task.done ? "未完成" : "完成",
                systemImage: task.done ? "arrow.uturn.backward.circle" : "checkmark.circle.fill"
            )
        }
        .tint(task.done ? theme.muted : theme.success)
    }

    private func rescheduleSwipeButton(_ task: GokeTask) -> some View {
        Button {
            swipeCommitTrigger &+= 1
            router.present(.rescheduleTask(taskId: task.id))
        } label: {
            Label("改期", systemImage: "calendar.badge.clock")
        }
        .tint(theme.secondary)
    }

    private func deleteSwipeButton(_ task: GokeTask) -> some View {
        Button(role: .destructive) {
            swipeCommitTrigger &+= 1
            deleteTask(task)
        } label: {
            Label("删除", systemImage: "trash")
        }
    }

    // MARK: - Focus Banner & Empty States

    private func focusFilterBanner(focus: GokeFocusFilterConfiguration) -> some View {
        Label {
            Text(focus.hideNonAcademicTasks ? "仅课程待办" : "仅 #\(focus.focusTag ?? "")")
        } icon: {
            Image(systemName: "moon.stars.fill")
                .foregroundStyle(theme.tertiary)
        }
        .font(.subheadline)
    }

    @ViewBuilder
    private func emptyStateView(focus: GokeFocusFilterConfiguration) -> some View {
        let hasFocusFilter =
            focus.hideNonAcademicTasks
            || (focus.focusTag?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        if hasSearchQuery {
            if hasNonSearchFilter {
                let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                ContentUnavailableView {
                    Label("无“\(trimmedQuery)”的匹配结果", systemImage: "magnifyingglass")
                } description: {
                    Text("当前筛选条件缩小了搜索范围，清除筛选可查看全部匹配待办")
                } actions: {
                    Button("清除筛选") { clearNonSearchFilters() }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                ContentUnavailableView.search(text: searchText)
            }
        } else if hasFocusFilter {
            ContentUnavailableView {
                Label("专注模式已隐藏部分待办", systemImage: "moon.stars")
            } description: {
                Text(focus.hideNonAcademicTasks ? "当前专注模式仅显示课程关联待办" : "当前专注模式仅显示 #\(focus.focusTag ?? "") 标签待办")
            } actions: {
                Button("新建") { router.presentQuickAdd(defaultListId: activeListIdForQuickAdd) }
                    .buttonStyle(.borderedProminent)
            }
        } else if hasActiveFilter {
            ContentUnavailableView {
                Label("无匹配待办", systemImage: "line.3.horizontal.decrease.circle")
            } actions: {
                Button("清除筛选") { clearAllFilters() }
                    .buttonStyle(.borderedProminent)
                Button("新建") { router.presentQuickAdd(defaultListId: activeListIdForQuickAdd) }
            }
        } else {
            ContentUnavailableView {
                Label(
                    EmptyPoetry.pick(kind: .todoAll, tier: .wide, multiline: true),
                    systemImage: "checklist"
                )
            } actions: {
                Button("快速添加") { router.presentQuickAdd(defaultListId: activeListIdForQuickAdd) }
                    .buttonStyle(.borderedProminent)
                Button("批量添加") { router.present(.batchAdd(lines: [])) }
            }
        }
    }

    private func clearNonSearchFilters() {
        withAnimation(GokeMotion.snappy(policy: performance)) {
            selectedFilter = .timeline
            selectedPriority = nil
            sortMode = .standard
            showCompleted = true
        }
    }

    private func clearAllFilters() {
        withAnimation(GokeMotion.snappy(policy: performance)) {
            selectedFilter = .timeline
            selectedTag = nil
            selectedPriority = nil
            sortMode = .standard
            showCompleted = true
            isSearching = false
            searchText = ""
        }
    }

    // MARK: - Filter Menus

    @ViewBuilder
    private func filterMenuItems(
        lists: [TaskList],
        courses: [Course],
        overdueCount: Int
    ) -> some View {
        Section("智能清单") {
            filterMenuButton("时间轴", systemImage: "calendar.day.timeline.leading", filter: .timeline)
            filterMenuButton("今日待办", systemImage: "sun.max", filter: .smart(.TODAY))
            filterMenuButton("未来 7 天", systemImage: "calendar", filter: .smart(.PLANNED))
            filterMenuButton("全部未完成", systemImage: "tray.full", filter: .smart(.ALL))
            filterMenuButton(
                overdueCount > 0 ? "已逾期 (\(overdueCount))" : "已逾期",
                systemImage: "exclamationmark.circle",
                filter: .smart(.OVERDUE)
            )
            filterMenuButton("已完成", systemImage: "checkmark.circle", filter: .smart(.DONE))
        }
        if !lists.isEmpty {
            Section("清单") {
                ForEach(lists) { list in
                    filterMenuButton(list.name, systemImage: "list.bullet", filter: .list(list.id))
                }
            }
        }
        let linkedCourses = TodoQuickHelpers.pickerCourses(
            from: courses,
            currentSemesterId: container.liveSnapshot.currentSemester?.id
        )
        if !linkedCourses.isEmpty {
            Section("课程待办") {
                ForEach(linkedCourses) { course in
                    filterMenuButton(course.name, systemImage: "book.closed", filter: .course(course.id))
                }
            }
        }
        Divider()
        Button {
            promptNewList(listCount: lists.count)
        } label: {
            Label("新建清单…", systemImage: "folder.badge.plus")
        }
    }

    private func filterMenuButton(_ title: String, systemImage: String, filter: TodoFilter) -> some View {
        Button {
            withAnimation(GokeMotion.snappy(reduceMotion: reduceMotion)) {
                selectedFilter = filter
            }
        } label: {
            Label(title, systemImage: selectedFilter == filter ? "checkmark" : systemImage)
        }
    }

    // MARK: - Filtering & Helpers

    private func toggleBucket(_ bucket: TaskBucket) {
        withAnimation(GokeMotion.snappy(policy: performance)) {
            if collapsedBuckets.contains(bucket) {
                collapsedBuckets.remove(bucket)
            } else {
                collapsedBuckets.insert(bucket)
            }
        }
    }

    private func toggleSelection(_ id: String) {
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }

    private func exitSelectionMode() {
        withAnimation(GokeMotion.snappy(policy: performance)) {
            isSelecting = false
            selectedIds = []
        }
    }

    private func activeFilterTitle(
        listsById: [String: TaskList],
        coursesById: [String: Course]
    ) -> String {
        switch selectedFilter {
        case .timeline: "待办"
        case .smart(let smart): smartListTitle(smart)
        case .list(let listId): listsById[listId]?.name ?? "清单"
        case .course(let courseId): coursesById[courseId]?.name ?? "课程待办"
        }
    }

    private func promptNewList(listCount: Int) {
        newListName = ""
        newListColorIndex = (listCount + 1) % max(theme.courseColors.count, 1)
        showNewListAlert = true
    }

    // MARK: - Mutations (Single-Undo Atomic ChangeSets)

    private func todoMatrixContent(
        visibleTopTasks: [GokeTask],
        effectiveDueByTaskId: [String: LocalDateTime],
        now: LocalDateTime,
        simplifyMotion: Bool
    ) -> some View {
        let matrixSections = TaskLogic.eisenhowerMatrix(
            visibleTopTasks,
            now: now,
            dueOf: { effectiveDueByTaskId[$0.id] }
        )
        return TodoMatrixView(
            sections: matrixSections,
            effectiveDueByTaskId: effectiveDueByTaskId,
            now: now,
            simplifyMotion: simplifyMotion,
            onToggleDone: { task in
                toggleTaskCompletion(task, now: now)
            },
            onTapTask: { task in
                router.present(.todoEdit(taskId: task.id))
            },
            onQuickAdd: { quadrant in
                router.presentQuickAdd(
                    defaultQuadrant: quadrant,
                    defaultListId: activeListIdForQuickAdd
                )
            },
            onMoveToQuadrant: { taskId, target in
                let found =
                    visibleTopTasks.first(where: { $0.id == taskId })
                    ?? container.liveSnapshot.tasks.first(where: { $0.id == taskId && $0.deletedAt == nil })
                guard let task = found else { return }
                moveTaskToQuadrant(
                    task,
                    to: target,
                    effectiveDue: effectiveDueByTaskId[task.id],
                    now: now
                )
            }
        )
    }

    private func moveTaskToQuadrant(
        _ task: GokeTask,
        to target: MatrixQuadrant,
        effectiveDue: LocalDateTime?,
        now: LocalDateTime
    ) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let updated = TaskLogic.movedToQuadrant(
            task,
            to: target,
            now: now,
            nowMillis: nowMillis,
            due: effectiveDue
        )
        let cs = ChangeSet(
            description: "移至\(target.title)「\(task.title)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.modify(before: .task(task), after: .task(updated))]
        )
        Task {
            await actions.commit(cs, label: "已移至\(target.title)")
        }
    }

    private func toggleTaskCompletion(_ task: GokeTask, now: LocalDateTime) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let cs: ChangeSet
        let label: String
        if task.done {
            let reopened = TaskLogic.reopen(task, nowMillis: nowMillis)
            cs = ChangeSet(
                description: "重新打开「\(task.title)」",
                source: .MANUAL,
                createdAt: nowMillis,
                changes: [.modify(before: .task(task), after: .task(reopened))]
            )
            label = "已重新打开「\(task.title)」"
        } else {
            let (finished, next) = TaskLogic.complete(task, nowMillis: nowMillis, now: now)
            var changes: [Change] = [.modify(before: .task(task), after: .task(finished))]
            if let next {
                changes.append(.add(after: .task(next)))
            }
            cs = ChangeSet(
                description: "完成「\(task.title)」",
                source: .MANUAL,
                createdAt: nowMillis,
                changes: changes
            )
            label = next != nil ? "已完成并生成下一次重复任务" : "已完成「\(task.title)」"
        }
        Task {
            await actions.commit(cs, label: label)
        }
    }

    private func startInlineSubtaskAdd(for task: GokeTask) {
        withAnimation(GokeMotion.snappy(policy: performance)) {
            expandedSubtaskParents.insert(task.id)
        }
        focusedInlineSubtaskParentId = task.id
    }

    private func commitInlineSubtask(parent: GokeTask, existingCount: Int) {
        let trimmed = (inlineSubtaskDrafts[parent.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        inlineSubtaskDrafts[parent.id] = ""
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let sub = GokeTask(
            title: trimmed,
            listId: parent.listId,
            parentId: parent.id,
            sortOrder: existingCount,
            source: .MANUAL,
            updatedAt: nowMillis
        )
        let cs = ChangeSet(
            description: "添加子任务「\(trimmed)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.add(after: .task(sub))]
        )
        Task {
            await actions.commit(cs, label: "已添加子任务")
        }
    }

    private func bulkMoveToList(_ tasks: [GokeTask], listId: String?, listName: String) {
        guard !tasks.isEmpty else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let changes: [Change] = tasks.map { t in
            var next = t
            next.listId = listId
            next.updatedAt = nowMillis
            return .modify(before: .task(t), after: .task(next))
        }
        let cs = ChangeSet(
            description: "移动 \(tasks.count) 项待办至「\(listName)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: "已移至「\(listName)」")
            if ok { exitSelectionMode() }
        }
    }

    private func bulkSetPriority(_ tasks: [GokeTask], priority: Int) {
        guard !tasks.isEmpty else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let changes: [Change] = tasks.map { t in
            var next = t
            next.priority = priority
            next.updatedAt = nowMillis
            return .modify(before: .task(t), after: .task(next))
        }
        let cs = ChangeSet(
            description: "批量设置 \(tasks.count) 项待办优先级",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: "已更新优先级")
            if ok { exitSelectionMode() }
        }
    }

    private func bulkComplete(_ tasks: [GokeTask], allVisible: [GokeTask], now: LocalDateTime) {
        let undone = tasks.filter { !$0.done }
        guard !undone.isEmpty else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var changes: [Change] = []
        for t in undone {
            let (finished, next) = TaskLogic.complete(t, nowMillis: nowMillis, now: now)
            changes.append(.modify(before: .task(t), after: .task(finished)))
            if let next {
                changes.append(.add(after: .task(next)))
            }
        }
        let undoneIds = Set(undone.map(\.id))
        let todayRemaining = allVisible.filter {
            !$0.done && !undoneIds.contains($0.id) && ($0.due?.date == now.date || $0.startDate == now.date)
        }
        let clearedToday =
            todayRemaining.isEmpty
            && undone.contains(where: { $0.due?.date == now.date || $0.startDate == now.date })
        let label = clearedToday ? "今日待办已全部完成！" : "已完成 \(undone.count) 项待办"

        let cs = ChangeSet(
            description: "批量完成 \(undone.count) 项待办",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: label)
            if ok {
                exitSelectionMode()
            }
        }
    }

    private func bulkReopen(_ tasks: [GokeTask]) {
        let doneTasks = tasks.filter(\.done)
        guard !doneTasks.isEmpty else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let changes: [Change] = doneTasks.map { t in
            let reopened = TaskLogic.reopen(t, nowMillis: nowMillis)
            return .modify(before: .task(t), after: .task(reopened))
        }
        let cs = ChangeSet(
            description: "批量重新打开 \(doneTasks.count) 项待办",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: "已重新打开 \(doneTasks.count) 项待办")
            if ok { exitSelectionMode() }
        }
    }

    private func bulkDelete(_ tasks: [GokeTask]) {
        guard !tasks.isEmpty else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var changes: [Change] = []
        for task in tasks {
            changes.append(.remove(before: .task(task)))
            for sub in TaskLogic.subtasks(container.liveSnapshot.tasks, parentId: task.id) {
                changes.append(.remove(before: .task(sub)))
            }
        }
        let cs = ChangeSet(
            description: "批量删除 \(tasks.count) 项待办",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: "已将 \(tasks.count) 项移入回收站")
            if ok { exitSelectionMode() }
        }
    }

    private func deleteTask(_ task: GokeTask) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let subtasks = TaskLogic.subtasks(container.liveSnapshot.tasks, parentId: task.id)
        var changes: [Change] = [.remove(before: .task(task))]
        for sub in subtasks {
            changes.append(.remove(before: .task(sub)))
        }
        let cs = ChangeSet(
            description: "删除「\(task.title)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            await actions.commit(cs, label: "已移入回收站")
        }
    }

    private func createTaskList() {
        let trimmed = newListName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let list = TaskList(
            name: trimmed,
            colorIndex: newListColorIndex,
            sort: container.liveSnapshot.lists.count,
            updatedAt: nowMillis
        )
        let cs = ChangeSet(
            description: "新建清单「\(trimmed)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.add(after: .taskList(list))]
        )
        Task {
            await actions.commit(cs, label: "已创建清单「\(trimmed)」")
        }
    }

    private func renameTaskList(_ list: TaskList, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != list.name else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var updated = list
        updated.name = trimmed
        updated.updatedAt = nowMillis
        let cs = ChangeSet(
            description: "重命名清单为「\(trimmed)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.modify(before: .taskList(list), after: .taskList(updated))]
        )
        Task {
            await actions.commit(cs, label: "已重命名为「\(trimmed)」")
        }
    }

    private func deleteTaskList(_ list: TaskList) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var changes: [Change] = []
        for task in container.liveSnapshot.tasks where task.deletedAt == nil && task.listId == list.id {
            var moved = task
            moved.listId = nil
            moved.updatedAt = nowMillis
            changes.append(.modify(before: .task(task), after: .task(moved)))
        }
        changes.append(.remove(before: .taskList(list)))
        let cs = ChangeSet(
            description: "删除清单「\(list.name)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: "已删除清单「\(list.name)」")
            if ok && selectedFilter == .list(list.id) {
                selectedFilter = .timeline
            }
        }
    }

    private func bucketTitle(_ bucket: TaskBucket) -> String {
        switch bucket {
        case .OVERDUE: "已逾期"
        case .TODAY: "今天"
        case .TOMORROW: "明天"
        case .THIS_WEEK: "本周"
        case .LATER: "以后"
        case .INBOX: "收集箱"
        case .DONE: "已完成"
        }
    }

    private func smartListTitle(_ smart: SmartList) -> String {
        switch smart {
        case .TODAY: "今日待办"
        case .PLANNED: "未来 7 天"
        case .ALL: "全部未完成"
        case .DONE: "已完成"
        case .OVERDUE: "已逾期"
        }
    }

    private func priorityLabel(_ p: Int) -> String {
        switch p {
        case 3...: "高"
        case 2: "中"
        case 1: "低"
        default: "无"
        }
    }
}

// MARK: - Todo Date Formatting Helpers

enum TodoDateFormatter {
    static func hhmm(_ time: LocalTime) -> String {
        String(format: "%02d:%02d", time.hour, time.minute)
    }

    static func shortDate(_ date: LocalDate) -> String {
        "\(date.month)月\(date.day)日"
    }

    static func dueLabel(
        due: LocalDateTime,
        hasTime: Bool,
        now: LocalDateTime,
        dueBeforeNextClass: Bool = false
    ) -> String {
        let diff = now.date.daysUntil(due.date)
        let dayPart: String
        switch diff {
        case ..<0: dayPart = shortDate(due.date)
        case 0: dayPart = "今天"
        case 1: dayPart = "明天"
        case 2: dayPart = "后天"
        default: dayPart = shortDate(due.date)
        }
        let prefix = dueBeforeNextClass ? "课前 " : ""
        if hasTime {
            return "\(prefix)\(dayPart) \(hhmm(due.time))"
        }
        return "\(prefix)\(dayPart)"
    }
}

// MARK: - TodoTaskRow

/// Reminders-style row: circle button · title (+ `!` priority marks) · optional note ·
/// quiet metadata caption + at most one botanical course/list capsule & inline subtask progress badge.
private struct TodoTaskRow: View {
    let task: GokeTask
    let effectiveDue: LocalDateTime?
    let isOverdue: Bool
    let now: LocalDateTime
    let course: Course?
    let list: TaskList?
    let subtaskProgress: (done: Int, total: Int)?
    let focusedMinutes: Int
    let isSubtasksExpanded: Bool
    let isSelecting: Bool
    let isSelected: Bool
    let onToggleComplete: () -> Void
    let onOpenDetail: () -> Void
    let onStartFocus: (() -> Void)?
    let onToggleExpandSubtasks: (() -> Void)?

    @Environment(\.gokeTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.gokePerformance) private var performance

    private var ringColor: Color {
        if let list {
            return theme.courseColor(index: list.colorIndex).barColor
        }
        return theme.priorityColor(task.priority) ?? Color.accentColor
    }

    /// Quiet botanical category pill: at most one per row (course takes precedence over list).
    private var categoryBadge: (label: String, pair: CourseColorPair)? {
        if let course {
            let label = task.courseWeek.map { "\(course.name) · 第\($0)周" } ?? course.name
            return (label, theme.courseColor(index: course.colorIndex))
        }
        if let list {
            return (list.name, theme.courseColor(index: list.colorIndex))
        }
        return nil
    }

    var body: some View {
        let simplify = reduceMotion || performance.shouldSimplifyMotion

        HStack(alignment: .center, spacing: 8) {
            if isSelecting {
                Button(action: onToggleComplete) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(checkAccessibilityLabel)
                .accessibilityValue(isSelected ? "已选中" : "未选中")
            } else {
                GokeReminderCheck(
                    isDone: task.done,
                    tint: task.done ? Color.secondary : ringColor,
                    label: checkAccessibilityLabel,
                    simplifyMotion: simplify,
                    onToggle: onToggleComplete
                )
            }

            Button(action: onOpenDetail) {
                VStack(alignment: .leading, spacing: 3) {
                    titleText
                    if !task.note.isEmpty {
                        Text(task.note)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if caption != nil || categoryBadge != nil || subtaskProgress != nil || focusedMinutes > 0 {
                        HStack(alignment: .center, spacing: 6) {
                            if let caption {
                                caption
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            if let badge = categoryBadge {
                                Text(badge.label)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(task.done ? Color.secondary : badge.pair.foreground)
                                    .lineLimit(1)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        task.done ? theme.tertiaryFill : badge.pair.background,
                                        in: Capsule()
                                    )
                            }
                            if let subtaskProgress {
                                HStack(spacing: 3) {
                                    Image(systemName: "checklist")
                                        .font(.caption2)
                                    Text("\(subtaskProgress.done)/\(subtaskProgress.total)")
                                        .font(.caption2.weight(.medium))
                                        .monospacedDigit()
                                }
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(theme.tertiaryFill, in: Capsule())
                            }
                            if focusedMinutes > 0 {
                                let label =
                                    task.estimateMinutes.flatMap {
                                        $0 > 0 ? "专注 \(focusedMinutes)/\($0)m" : nil
                                    } ?? "专注 \(focusedMinutes)m"
                                Text(label)
                                    .font(.caption2.weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.tint)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.tint.opacity(0.12), in: Capsule())
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let onStartFocus, !isSelecting {
                Button(action: onStartFocus) {
                    Image(systemName: "play.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.tint)
                        .gokeMinTapTarget(44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("开始专注「\(task.title)」")
            }

            if let onToggleExpandSubtasks, !isSelecting {
                Button(action: onToggleExpandSubtasks) {
                    Image(systemName: "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isSubtasksExpanded ? 180 : 0))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(isSubtasksExpanded ? "收起子任务" : "展开子任务")
            }
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 16))
        .animation(GokeMotion.press(reduceMotion: simplify), value: task.done)
    }

    private var checkAccessibilityLabel: String {
        if isSelecting { return task.title }
        return task.done ? "标记「\(task.title)」为未完成" : "标记「\(task.title)」为已完成"
    }

    private var titleText: Text {
        let bangs = String(repeating: "!", count: min(max(task.priority, 0), 3))
        var display = task.title
        var exam: Text?
        if task.isExam {
            let split = JxfwSyncMapper.splitExamDisplay(task.title)
            display = split.title
            exam = Text(split.badgeShort).fontWeight(.semibold).foregroundStyle(theme.secondary)
        }
        var result = Text(display)
        if let exam { result = Text("\(exam) \(result)") }
        if !bangs.isEmpty {
            result = Text("\(Text(bangs).foregroundStyle(Color.accentColor)) \(result)")
        }
        return
            result
            .font(.body)
            .foregroundStyle(task.done ? Color.secondary : Color.primary)
            .strikethrough(task.done, color: .secondary)
    }

    /// Plain secondary caption: due · repeat · attachments · block time · tag.
    private var caption: Text? {
        var parts: [Text] = []
        if task.dropped { parts.append(Text("已放弃")) }
        if let due = effectiveDue {
            let label = TodoDateFormatter.dueLabel(
                due: due,
                hasTime: task.dueHasTime || task.dueBeforeNextClass,
                now: now,
                dueBeforeNextClass: task.dueBeforeNextClass
            )
            var dueText = Text(label).monospacedDigit()
            if isOverdue {
                dueText = dueText.foregroundStyle(theme.error)
            } else if due.date == now.date {
                dueText = dueText.foregroundStyle(Color.accentColor)
            }
            parts.append(dueText)
        }
        if task.`repeat` != nil { parts.append(Text("\(Image(systemName: "repeat"))")) }
        if !task.attachments.isEmpty {
            let symbol = task.attachments.contains(where: \.isImage) ? "photo" : "paperclip"
            parts.append(Text("\(Image(systemName: symbol)) \(task.attachments.count)").monospacedDigit())
        }
        if let blockStart = task.blockStart {
            parts.append(
                Text("\(Image(systemName: "clock")) \(TodoDateFormatter.hhmm(blockStart.time))").monospacedDigit())
        }
        if let firstTag = task.tags.first { parts.append(Text("@\(firstTag)")) }

        guard var result = parts.first else { return nil }
        for part in parts.dropFirst() { result = Text("\(result) · \(part)") }
        return result
    }
}
