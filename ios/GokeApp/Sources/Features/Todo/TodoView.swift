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

private enum TodoSortMode: String, Hashable, Sendable, CaseIterable {
    case standard
    case priority
    case createdAt

    var title: String {
        switch self {
        case .standard: "按截止时间"
        case .priority: "按优先级"
        case .createdAt: "按创建时间"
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
            indices = TodoSnapshotIndices(
                sortedLists: sortedLists,
                listsById: listsById,
                coursesById: coursesById,
                subtasksByParent: subtasksByParent,
                subtaskProgressByParent: subtaskProgressByParent
            )
            cachedIndicesRevision = snapshotRevision
            cachedIndices = indices
        }

        let filteredTasks = Self.filteredBaseTasks(
            from: live,
            focus: focus,
            selectedPriority: selectedPriority,
            searchText: searchQuery,
            listsById: indices.listsById,
            subtasksByParent: indices.subtasksByParent
        )

        var effectiveDueByTaskId: [String: LocalDateTime] = [:]
        effectiveDueByTaskId.reserveCapacity(filteredTasks.count)
        let currentSemester = live.currentSemester
        for task in filteredTasks where task.parentId == nil {
            if let due = TaskLogic.effectiveDue(
                task: task,
                semester: currentSemester,
                courses: live.courses,
                exceptions: live.exceptions,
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
            let visibleRaw = showCompleted
                ? rawTimelineSections
                : rawTimelineSections.filter { $0.bucket != .DONE }
            timelineSections = visibleRaw.map { section in
                let ordered = (section.bucket == .DONE || sortMode == .standard)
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
                semester: currentSemester,
                courses: live.courses,
                exceptions: live.exceptions,
                now: nowMinute
            )
            smartTasks = (smartList == .DONE || sortMode == .standard)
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
            let scopedTasks: [GokeTask] = if let target = indices.coursesById[courseId] {
                TaskLogic.forCourse(filteredTasks, courses: live.courses, target: target, includeDone: showCompleted)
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

    @State private var selectedFilter: TodoFilter = .timeline
    @State private var selectedPriority: Int? = nil
    @State private var sortMode: TodoSortMode = .standard
    @State private var showCompleted: Bool = true
    @State private var isSearching: Bool = false
    @State private var searchText: String = ""

    @State private var collapsedBuckets: Set<TaskBucket> = [.LATER, .DONE]
    @State private var expandedSubtaskParents: Set<String> = []
    @State private var inlineSubtaskDrafts: [String: String] = [:]

    @State private var isSelecting: Bool = false
    @State private var selectedIds: Set<String> = []
    @State private var showBulkDeleteConfirm: Bool = false

    @State private var showNewListAlert: Bool = false
    @State private var newListName: String = ""
    @State private var newListColorIndex: Int = 1
    @State private var activeSheet: TodoViewSheet?

    @State private var swipeCommitTrigger: Int = 0

    init() {}

    private var hasActiveFilter: Bool {
        selectedFilter != .timeline
            || selectedPriority != nil
            || !showCompleted
            || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var activeListIdForQuickAdd: String? {
        if case .list(let id) = selectedFilter { return id }
        return nil
    }

    var body: some View {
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
        let visibleSelectedTasks = isSelecting
            ? visibleTopTasks.filter { selectedIds.contains($0.id) }
            : []
        let simplifyMotion = GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
        let hasSelection = !visibleSelectedTasks.isEmpty
        let navTitle = isSelecting
            ? "已选 \(visibleSelectedTasks.count) 项"
            : activeFilterTitle(listsById: listsById, coursesById: coursesById)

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
                emptyStateView
            }
        }
        .animation(simplifyMotion ? nil : GokeMotion.snappy, value: container.snapshotRevision)
        .gokeSwipeCommitFeedback(trigger: swipeCommitTrigger)
        .gokeRootScreen(background: .grouped)
        .navigationTitle(navTitle)
        .navigationBarTitleDisplayMode(.large)
        .toolbarTitleMenu {
            if !isSelecting {
                filterMenuItems(
                    lists: sortedLists,
                    courses: live.courses,
                    overdueCount: derived.overdueCount
                )
            }
        }
        .searchable(
            text: $searchText,
            isPresented: $isSearching,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: "搜索待办"
        )
        .submitLabel(.search)
        .toolbar {
            if isSelecting {
                ToolbarItem(placement: .topBarLeading) {
                    let selectableIds = Set(visibleTopTasks.filter { !$0.done }.map(\.id))
                    let allSelected = !selectableIds.isEmpty && selectableIds.isSubset(of: selectedIds)
                    Button(allSelected ? "取消全选" : "全选") {
                        if allSelected {
                            selectedIds.subtract(selectableIds)
                        } else {
                            selectedIds.formUnion(selectableIds)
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
                // Same affordance as `gokeAddToolbarItem`, hidden while multi-selecting.
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        router.presentQuickAdd(defaultListId: activeListIdForQuickAdd)
                    } label: {
                        Label("快速添加", systemImage: "plus")
                    }
                    .accessibilityLabel("快速添加待办")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    moreMenu(listCount: live.lists.count)
                }
            }
        }
        .toolbar(isSelecting ? .hidden : .automatic, for: .tabBar)
        .alert("新建清单", isPresented: $showNewListAlert) {
            TextField("清单名称", text: $newListName)
            Button("取消", role: .cancel) {}
            Button("创建") { createTaskList() }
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
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                clockTick &+= 1
            }
        }
        .onChange(of: router.reselectCount(for: .todo)) { _, _ in
            withAnimation(GokeMotion.standard(reduceMotion: reduceMotion)) {
                selectedFilter = .timeline
                selectedPriority = nil
                isSearching = false
                searchText = ""
                exitSelectionMode()
            }
        }
    }

    // MARK: - Toolbar

    private func moreMenu(listCount: Int) -> some View {
        Menu {
            Button {
                withAnimation(GokeMotion.snappy(policy: performance)) {
                    isSelecting = true
                    selectedIds = []
                }
            } label: {
                Label("批量管理", systemImage: "checklist")
            }

            Picker(selection: Binding(
                get: { sortMode },
                set: { next in
                    withAnimation(GokeMotion.snappy(policy: performance)) { sortMode = next }
                }
            )) {
                ForEach(TodoSortMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            } label: {
                Label("排序：\(sortMode.title)", systemImage: "arrow.up.arrow.down")
            }
            .pickerStyle(.menu)

            Picker(selection: Binding(
                get: { selectedPriority },
                set: { next in
                    withAnimation(GokeMotion.snappy(policy: performance)) { selectedPriority = next }
                }
            )) {
                Text("全部优先级").tag(Int?.none)
                Text("高").tag(Int?.some(3))
                Text("中").tag(Int?.some(2))
                Text("低").tag(Int?.some(1))
            } label: {
                Label(
                    "优先级：\(selectedPriority.map { priorityLabel($0) } ?? "全部")",
                    systemImage: "flag"
                )
            }
            .pickerStyle(.menu)

            Button {
                withAnimation(GokeMotion.snappy(policy: performance)) {
                    showCompleted.toggle()
                }
            } label: {
                Label(
                    showCompleted ? "隐藏已完成" : "显示已完成",
                    systemImage: showCompleted ? "eye.slash" : "eye"
                )
            }

            Divider()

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
                router.present(.todoEdit())
            } label: {
                Label("详细新建", systemImage: "plus.square")
            }

            Divider()

            Button {
                promptNewList(listCount: listCount)
            } label: {
                Label("新建清单…", systemImage: "folder.badge.plus")
            }
        } label: {
            Label("更多", systemImage: "ellipsis.circle")
        }
        .accessibilityLabel("更多待办操作")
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

        Button {
            bulkComplete(selectedTasks, allVisible: allVisibleTasks, now: now)
        } label: {
            Label("完成", systemImage: "checkmark.circle")
        }
        .disabled(!hasSelection)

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

            if !isSelecting {
                activeFilterPills(coursesById: coursesById)
            }

            switch selectedFilter {
            case .timeline:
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
        let isCollapsed = collapsedBuckets.contains(section.bucket)
        let orderedTasks = section.tasks
        let displayTasks = section.bucket == .DONE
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
                showTidyAction: section.bucket == .OVERDUE && orderedTasks.count >= 2,
                showQuickAdd: isDroppableBucket(section.bucket) && !isSelecting,
                onToggleCollapse: { toggleBucket(section.bucket) },
                onQuickAdd: { quickAdd(in: section.bucket, today: now.date) }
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

    private func quickAdd(in bucket: TaskBucket, today: LocalDate) {
        let listId = activeListIdForQuickAdd
        switch bucket {
        case .TODAY:
            router.presentQuickAdd(defaultStartDate: today, defaultBucket: .TODAY, defaultListId: listId)
        case .TOMORROW:
            router.presentQuickAdd(defaultDueDate: today.addingDays(1), defaultBucket: .TOMORROW, defaultListId: listId)
        case .THIS_WEEK:
            router.presentQuickAdd(defaultDueDate: today.addingDays(2), defaultBucket: .THIS_WEEK, defaultListId: listId)
        case .LATER:
            router.presentQuickAdd(defaultDueDate: today.addingDays(7), defaultBucket: .LATER, defaultListId: listId)
        default:
            router.presentQuickAdd(defaultBucket: bucket, defaultListId: listId)
        }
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

    // MARK: - Active Filter Pills

    @ViewBuilder
    private func activeFilterPills(coursesById: [String: Course]) -> some View {
        let scopeTitle: String? = {
            switch selectedFilter {
            case .timeline, .list: return nil
            case .smart(let smart): return smartListTitle(smart)
            case .course(let courseId): return coursesById[courseId]?.name ?? "课程待办"
            }
        }()
        let hasPills = scopeTitle != nil || selectedPriority != nil || sortMode != .standard || !showCompleted

        if hasPills {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: GokeSpacing.sm) {
                        if let scopeTitle {
                            filterPill(title: scopeTitle, systemImage: "line.3.horizontal.decrease.circle") {
                                selectedFilter = .timeline
                            }
                        }
                        if let selectedPriority {
                            filterPill(
                                title: "优先级：\(priorityLabel(selectedPriority))",
                                systemImage: "flag",
                                tint: theme.priorityColor(selectedPriority)
                            ) {
                                self.selectedPriority = nil
                            }
                        }
                        if sortMode != .standard {
                            filterPill(title: sortMode.title, systemImage: "arrow.up.arrow.down") {
                                sortMode = .standard
                            }
                        }
                        if !showCompleted {
                            filterPill(title: "隐藏已完成", systemImage: "eye.slash") {
                                showCompleted = true
                            }
                        }
                    }
                    .padding(.horizontal, GokeSpacing.lg)
                    .padding(.vertical, GokeSpacing.xs)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }
    }

    private func filterPill(
        title: String,
        systemImage: String,
        tint: Color? = nil,
        onClear: @escaping () -> Void
    ) -> some View {
        Button {
            withAnimation(GokeMotion.snappy(policy: performance)) { onClear() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                Text(title).lineLimit(1)
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
            }
            .font(.subheadline.weight(.medium))
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .tint(tint ?? theme.accent)
        .accessibilityLabel("清除筛选 \(title)")
    }

    // MARK: - Section Header

    private func sectionHeader(
        bucket: TaskBucket,
        title: String,
        count: Int,
        isCollapsed: Bool,
        showTidyAction: Bool,
        showQuickAdd: Bool,
        onToggleCollapse: @escaping () -> Void,
        onQuickAdd: @escaping () -> Void
    ) -> some View {
        let isOverdue = bucket == .OVERDUE
        let titleStyle: Color = isOverdue ? theme.removed : (bucket == .DONE ? Color.secondary : Color.primary)

        return HStack(spacing: GokeSpacing.sm) {
            Button(action: onToggleCollapse) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isCollapsed ? -90 : 0))

                    Text(title)
                        .font(.headline)
                        .foregroundStyle(titleStyle)

                    Text("\(count)")
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title)，\(count) 项")
            .accessibilityValue(isCollapsed ? "已折叠" : "已展开")
            .accessibilityHint("双击切换折叠")

            Spacer(minLength: 0)

            if showTidyAction {
                Button("整理") { router.present(.morningTidy) }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .tint(theme.removed)
            }

            if showQuickAdd {
                Button(action: onQuickAdd) {
                    Image(systemName: "plus")
                        .font(.body.weight(.semibold))
                        .gokeMinTapTarget()
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.accent)
                .accessibilityLabel("添加到\(title)")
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

        TodoTaskRow(
            task: task,
            effectiveDue: effectiveDue,
            isOverdue: isOverdue,
            now: now,
            course: task.courseId.flatMap { coursesById[$0] },
            list: task.listId.flatMap { listsById[$0] },
            subtaskProgress: subtaskProgress,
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
            onToggleExpandSubtasks: subtasks.isEmpty ? nil : {
                withAnimation(GokeMotion.snappy(policy: performance)) {
                    if isExpanded {
                        expandedSubtaskParents.remove(task.id)
                    } else {
                        expandedSubtaskParents.insert(task.id)
                    }
                }
            }
        )
        .gokeZoomSource(id: "todo-\(task.id)")
        .listRowInsets(EdgeInsets(top: 2, leading: 8, bottom: 2, trailing: GokeSpacing.lg))
        .listRowBackground(isSelected ? theme.accentContainer.opacity(0.35) : nil)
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
        .accessibilityAction(named: "删除") {
            deleteTask(task)
        }

        // Inline expanded subtasks + quick add
        if isExpanded && !subtasks.isEmpty {
            ForEach(subtasks) { sub in
                HStack(spacing: 2) {
                    GokeCheckBox(
                        isChecked: sub.done,
                        priority: sub.priority,
                        boxSize: 19,
                        accessibilityLabel: sub.done ? "标记子任务未完成" : "标记子任务已完成"
                    ) {
                        toggleTaskCompletion(sub, now: now)
                    }

                    Button {
                        router.present(.todoEdit(taskId: sub.id))
                    } label: {
                        Text(sub.title)
                            .font(.subheadline)
                            .foregroundStyle(sub.done ? Color.secondary : Color.primary)
                            .strikethrough(sub.done)
                            .lineLimit(3)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .animation(GokeMotion.press(policy: performance), value: sub.done)
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 36, bottom: 0, trailing: GokeSpacing.lg))
            }

            HStack(spacing: GokeSpacing.sm) {
                Image(systemName: "plus")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.accent)
                    .frame(width: 24)
                TextField(
                    "添加子任务…",
                    text: Binding(
                        get: { inlineSubtaskDrafts[task.id] ?? "" },
                        set: { inlineSubtaskDrafts[task.id] = $0 }
                    )
                )
                .font(.subheadline)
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
                    .frame(minHeight: 44)
                }
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 44, bottom: 0, trailing: GokeSpacing.lg))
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
        .tint(task.done ? Color.gray : theme.added)
    }

    private func rescheduleSwipeButton(_ task: GokeTask) -> some View {
        Button {
            swipeCommitTrigger &+= 1
            router.present(.rescheduleTask(taskId: task.id))
        } label: {
            Label("改期", systemImage: "calendar.badge.clock")
        }
        .tint(theme.accent)
    }

    private func deleteSwipeButton(_ task: GokeTask) -> some View {
        Button(role: .destructive) {
            deleteTask(task)
        } label: {
            Label("删除", systemImage: "trash")
        }
    }

    // MARK: - Focus Banner & Empty States

    private func focusFilterBanner(focus: GokeFocusFilterConfiguration) -> some View {
        Label {
            Text(focus.hideNonAcademicTasks ? "仅课程待办" : "仅 #\(focus.focusTag ?? "")")
                .font(.subheadline.weight(.medium))
        } icon: {
            Image(systemName: "moon.stars.fill")
                .foregroundStyle(theme.tertiary)
        }
        .listRowBackground(theme.tertiaryContainer.opacity(0.5))
    }

    @ViewBuilder
    private var emptyStateView: some View {
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else if hasActiveFilter {
            GokeEmptyState(
                systemImage: "line.3.horizontal.decrease.circle",
                title: "无匹配待办",
                primaryActionTitle: "清除筛选",
                onPrimaryAction: {
                    withAnimation(GokeMotion.snappy(policy: performance)) {
                        selectedFilter = .timeline
                        selectedPriority = nil
                        sortMode = .standard
                        showCompleted = true
                        isSearching = false
                        searchText = ""
                    }
                },
                secondaryActionTitle: "新建",
                onSecondaryAction: { router.present(.quickAdd()) }
            )
        } else {
            GokeEmptyState(
                systemImage: "checklist",
                title: "暂无待办",
                primaryActionTitle: "快速添加",
                onPrimaryAction: { router.present(.quickAdd()) },
                secondaryActionTitle: "批量添加",
                onSecondaryAction: { router.present(.batchAdd(lines: [])) }
            )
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
            filterMenuButton("今日", systemImage: "sun.max", filter: .smart(.TODAY))
            filterMenuButton("计划", systemImage: "calendar", filter: .smart(.PLANNED))
            filterMenuButton("全部", systemImage: "tray.full", filter: .smart(.ALL))
            filterMenuButton(
                overdueCount > 0 ? "逾期 (\(overdueCount))" : "逾期",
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

    private func isDroppableBucket(_ bucket: TaskBucket) -> Bool {
        switch bucket {
        case .TODAY, .TOMORROW, .THIS_WEEK, .LATER, .INBOX: true
        case .OVERDUE, .DONE: false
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
        let clearedToday = todayRemaining.isEmpty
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

private struct TodoTaskRow: View {
    let task: GokeTask
    let effectiveDue: LocalDateTime?
    let isOverdue: Bool
    let now: LocalDateTime
    let course: Course?
    let list: TaskList?
    let subtaskProgress: (done: Int, total: Int)?
    let isSubtasksExpanded: Bool
    let isSelecting: Bool
    let isSelected: Bool
    let onToggleComplete: () -> Void
    let onOpenDetail: () -> Void
    let onToggleExpandSubtasks: (() -> Void)?

    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance

    var body: some View {
        let listTint = list.map { theme.courseColor(index: $0.colorIndex).foreground }

        HStack(alignment: .center, spacing: 2) {
            if isSelecting {
                Button(action: onToggleComplete) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? theme.accent : Color.secondary)
                        .contentTransition(.symbolEffect(.replace))
                        .gokeMinTapTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(task.title)
                .accessibilityValue(isSelected ? "已选中" : "未选中")
            } else {
                GokeCheckBox(
                    isChecked: task.done,
                    priority: task.priority,
                    listColor: listTint,
                    accessibilityLabel: task.done ? "标记为未完成" : "标记为已完成",
                    onToggle: onToggleComplete
                )
            }

            Button(action: onOpenDetail) {
                VStack(alignment: .leading, spacing: 3) {
                    headlineView

                    if !task.note.isEmpty {
                        Text(task.note)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    metadataRow
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .gokeCompletedOpacity(task.done)
            .animation(GokeMotion.press(policy: performance), value: task.done)
            .accessibilityValue(task.done ? "已完成" : "未完成")

            // Trailing subtask expand chevron (>= 44pt hit target)
            if let onToggleExpandSubtasks, !isSelecting {
                Button(action: onToggleExpandSubtasks) {
                    Image(systemName: "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isSubtasksExpanded ? 180 : 0))
                        .gokeMinTapTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isSubtasksExpanded ? "收起子任务" : "展开子任务")
            }
        }
    }

    @ViewBuilder
    private var headlineView: some View {
        if task.isExam {
            // Exam row: split exam badge + clean title
            let display = JxfwSyncMapper.splitExamDisplay(task.title)
            HStack(spacing: 6) {
                GokeBadge(display.badgeShort, tone: .tertiary)
                titleText(display.title)
            }
        } else {
            titleText(task.title)
        }
    }

    private func titleText(_ text: String) -> some View {
        Text(text)
            .font(.body)
            .foregroundStyle(task.done ? Color.secondary : Color.primary)
            .strikethrough(task.done)
            .lineLimit(3)
            .multilineTextAlignment(.leading)
    }

    @ViewBuilder
    private var metadataRow: some View {
        let hasMetadata = task.dropped
            || effectiveDue != nil
            || course != nil
            || list != nil
            || subtaskProgress != nil
            || task.`repeat` != nil
            || task.blockStart != nil
            || !task.tags.isEmpty
            || !task.attachments.isEmpty

        if hasMetadata {
            // Falls back to a vertical stack when the chips no longer fit (large Dynamic Type).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { metadataItems }
                VStack(alignment: .leading, spacing: 2) { metadataItems }
            }
        }
    }

    @ViewBuilder
    private var metadataItems: some View {
        if task.dropped {
            Text("已放弃")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }

        if let due = effectiveDue {
            HStack(spacing: 3) {
                Image(systemName: task.dueBeforeNextClass ? "bell.badge" : "calendar")
                Text(
                    TodoDateFormatter.dueLabel(
                        due: due,
                        hasTime: task.dueHasTime || task.dueBeforeNextClass,
                        now: now,
                        dueBeforeNextClass: task.dueBeforeNextClass
                    )
                )
                .monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(isOverdue ? theme.removed : (due.date == now.date ? theme.accent : Color.secondary))
        }

        if task.`repeat` != nil {
            Image(systemName: "repeat")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .accessibilityLabel("重复")
        }

        if let subtaskProgress {
            Label("\(subtaskProgress.done)/\(subtaskProgress.total)", systemImage: "checklist")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }

        if !task.attachments.isEmpty {
            let imageCount = task.attachments.filter(\.isImage).count
            Label(
                "\(task.attachments.count)",
                systemImage: imageCount > 0 ? "photo" : "paperclip"
            )
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }

        if let blockStart = task.blockStart {
            Label(TodoDateFormatter.hhmm(blockStart.time), systemImage: "clock")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }

        if let course {
            let courseLabel = task.courseWeek.map { "\(course.name) · 第\($0)周" } ?? course.name
            GokeBadge(courseLabel, tone: .course(course.colorIndex))
        } else if let list {
            GokeBadge(list.name, tone: .muted)
        }

        if let firstTag = task.tags.first {
            Text("@\(firstTag)")
                .font(.caption)
                .foregroundStyle(theme.secondary)
        }
    }
}

