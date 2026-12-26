import Foundation
import GokeCore
import GokeShared
import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

// MARK: - Shared Single-Week Course Occurrence Actions

@MainActor
enum CourseOccurrenceActions {
    static func semester(for occurrence: CourseOccurrence, in snapshot: AppSnapshot) -> Semester? {
        snapshot.semesters.first(where: { $0.id == occurrence.course.semesterId }) ?? snapshot.currentSemester
    }

    static func cancelSingleWeek(
        _ occ: CourseOccurrence,
        snapshot: AppSnapshot,
        actions: ActionDispatcher
    ) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let existingEx = snapshot.exceptions.first {
            $0.courseId == occ.course.id && $0.week == occ.originalWeek
        }
        let ex = CourseException(
            id: existingEx?.id ?? UUID().uuidString.lowercased(),
            courseId: occ.course.id,
            week: occ.originalWeek,
            type: .CANCEL,
            updatedAt: nowMillis
        )
        let change: Change =
            if let existingEx {
                .modify(before: .courseException(existingEx), after: .courseException(ex))
            } else {
                .add(after: .courseException(ex))
            }
        let cs = ChangeSet(
            description: "第 \(occ.originalWeek) 周停课「\(occ.course.name)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [change]
        )
        Task {
            _ = await actions.commit(cs, label: "已停课第 \(occ.originalWeek) 周「\(occ.course.name)」")
        }
    }

    static func restoreOriginalOccurrence(
        _ occ: CourseOccurrence,
        snapshot: AppSnapshot,
        actions: ActionDispatcher,
        onRestored: (@MainActor () -> Void)? = nil
    ) {
        guard
            let existingEx = snapshot.exceptions.first(where: {
                $0.courseId == occ.course.id && $0.week == occ.originalWeek
            })
        else {
            actions.showToast(message: "未找到调课记录")
            return
        }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let cs = ChangeSet(
            description: "恢复第 \(occ.originalWeek) 周「\(occ.course.name)」原安排",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.remove(before: .courseException(existingEx))]
        )
        Task {
            let ok = await actions.commit(cs, label: "已恢复第 \(occ.originalWeek) 周原安排")
            if ok {
                onRestored?()
            }
        }
    }
}

// MARK: - Course Quick-Preview Sheet (Android CourseSheet 1:1 Parity)

struct CourseQuickPreviewSheet: View {
    private enum PreviewRoute: Hashable {
        case edit(courseId: String, focusWeek: Int)
        case detail(courseId: String)
        case manageAllSlots(courseId: String)
    }

    let occurrence: CourseOccurrence
    let semester: Semester?
    let onCancelWeek: (CourseOccurrence) -> Void
    let onStartReschedule: (CourseOccurrence) -> Void
    let onRestoreOriginal: (CourseOccurrence) -> Void
    let onOpenTask: (String) -> Void

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    @State private var navPath: [PreviewRoute] = []
    @State private var isBindingTodos: Bool = false
    @State private var bindSearchText: String = ""
    @State private var showQuickAddTodo: Bool = false
    @State private var copiedNoteToast: Bool = false
    @State private var showCancelWeekConfirm: Bool = false
    @State private var showDeleteCourseConfirm: Bool = false
    @State private var isDeletingCourse: Bool = false

    private var live: AppSnapshot { container.liveSnapshot }

    private var currentCourse: Course {
        live.courses.first(where: { $0.id == occurrence.course.id }) ?? occurrence.course
    }

    private var pair: CourseColorPair {
        theme.courseColor(index: currentCourse.colorIndex)
    }

    private func occurrenceTodos(index: CourseOccurrenceIndex?, now: LocalDateTime) -> [GokeTask] {
        TaskLogic.forOccurrence(
            live.tasks,
            index: index,
            occurrence: occurrence,
            now: now,
            includeDone: false
        )
        .sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return lhs.sortOrder < rhs.sortOrder
        }
    }

    private func bindableTaskSnapshot(
        index: CourseOccurrenceIndex?,
        now: LocalDateTime
    ) -> (tasks: [GokeTask], boundIds: Set<String>) {
        let all = TaskLogic.topLevel(live.tasks).filter { !$0.done && $0.source != .PARCEL }
        let q = bindSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered =
            q.isEmpty
            ? all
            : all.filter { $0.title.lowercased().contains(q) || $0.note.lowercased().contains(q) }
        var boundIds: Set<String> = []
        boundIds.reserveCapacity(filtered.count)
        for task in filtered
        where TaskLogic.matchesOccurrence(
            task: task,
            occurrence: occurrence,
            index: index,
            now: now
        ) {
            boundIds.insert(task.id)
        }
        let sorted = filtered.sorted { lhs, rhs in
            let lBound = boundIds.contains(lhs.id)
            let rBound = boundIds.contains(rhs.id)
            if lBound != rBound { return lBound }
            return lhs.sortOrder < rhs.sortOrder
        }
        return (sorted, boundIds)
    }

    private var courseNamesById: [String: String] {
        Dictionary(live.courses.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        let now = LocalDateTime.now()
        let courseIndex = semester.map {
            CourseOccurrenceIndex(semester: $0, courses: live.courses, exceptions: live.exceptions)
        }

        NavigationStack(path: $navPath) {
            Group {
                if isBindingTodos {
                    bindingTodosView(courseIndex: courseIndex, now: now)
                        .transition(.opacity)
                } else {
                    previewContentView(courseIndex: courseIndex, now: now)
                        .transition(.opacity)
                }
            }
            .navigationDestination(for: PreviewRoute.self) { route in
                switch route {
                case .edit(let courseId, let focusWeek):
                    SingleCourseEditView(
                        courseId: courseId,
                        focusWeek: focusWeek,
                        embeddedInNavigationStack: true,
                        onCancel: {
                            if !navPath.isEmpty {
                                navPath.removeLast()
                            }
                        },
                        onComplete: {
                            dismiss()
                        },
                        onManageAllSlots: { id in
                            navPath.append(.manageAllSlots(courseId: id))
                        }
                    )
                case .detail(let courseId):
                    CourseDetailView(courseId: courseId)
                case .manageAllSlots(let courseId):
                    CourseEditView(courseId: courseId, isSheet: false)
                }
            }
        }
        .sheet(isPresented: $showQuickAddTodo) {
            TodoEditView(
                taskId: nil,
                initialTitle: nil,
                initialDate: occurrence.date,
                courseId: currentCourse.id,
                courseWeek: occurrence.originalWeek,
                isSheet: true
            )
            .gokeSheet(detents: [.large])
        }
    }

    @ViewBuilder
    private var previewCloseButton: some View {
        if #available(iOS 26, *) {
            Button(role: .close) {
                dismiss()
            }
        } else {
            Button("关闭") {
                dismiss()
            }
        }
    }

    private func previewContentView(courseIndex: CourseOccurrenceIndex?, now: LocalDateTime) -> some View {
        let todos = occurrenceTodos(index: courseIndex, now: now)
        let examDisplay = currentCourse.isExam ? JxfwSyncMapper.splitExamDisplay(currentCourse.name) : nil
        let periodRangeText =
            occurrence.startPeriod == occurrence.endPeriod
            ? "第\(occurrence.startPeriod)节"
            : "第\(occurrence.startPeriod)–\(occurrence.endPeriod)节"
        let timeSummary =
            "\(TodayFormatters.weekdayLabel(occurrence.date.dayOfWeek)) \(occurrence.start.time.description)–\(occurrence.end.time.description) · \(periodRangeText)"
        let maxW = semester?.totalWeeks ?? CourseNotes.defaultMaxWeeks
        let primaryNotes = CourseNotes.parse(currentCourse.note, week: occurrence.originalWeek, maxWeeks: maxW)
        let parsedNotes: CourseNotes.Parsed = {
            if !primaryNotes.focusedNotes.isEmpty || occurrence.week == occurrence.originalWeek {
                return primaryNotes
            }
            return CourseNotes.parse(currentCourse.note, week: occurrence.week, maxWeeks: maxW)
        }()
        let weeksSummary = WeekSets.format(currentCourse.weeks)

        return List {
            // Section 1: Borderless Apple Calendar-style event header
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "circle.fill")
                            .font(GokeTypography.caption)
                            .foregroundStyle(pair.foreground)
                            .baselineOffset(2)

                        if let examDisplay {
                            Text(examDisplay.badgeFull)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(pair.foreground)
                        }

                        Text(examDisplay?.title ?? currentCourse.name)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Text("第 \(occurrence.week) 周 · \(timeSummary)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()

                    if occurrence.rescheduled {
                        let origSpan =
                            currentCourse.startPeriod == currentCourse.endPeriod
                            ? "第\(currentCourse.startPeriod)节"
                            : "第\(currentCourse.startPeriod)–\(currentCourse.endPeriod)节"
                        Text(
                            "原安排：第 \(occurrence.originalWeek) 周 \(TodayFormatters.weekdayLabel(currentCourse.dayOfWeek)) \(origSpan)"
                        )
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme.accent)
                        .monospacedDigit()
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
                .listRowSeparator(.hidden)
            }

            // Section 2: Course metadata (native LabeledContent rows)
            if !occurrence.room.isEmpty || !currentCourse.teacher.isEmpty || !weeksSummary.isEmpty {
                Section {
                    if !occurrence.room.isEmpty {
                        LabeledContent {
                            Text(occurrence.room)
                                .foregroundStyle(.primary)
                        } label: {
                            Label("教室", systemImage: "mappin.and.ellipse")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !currentCourse.teacher.isEmpty {
                        LabeledContent {
                            Text(currentCourse.teacher)
                                .foregroundStyle(.primary)
                        } label: {
                            Label("教师", systemImage: "person")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !weeksSummary.isEmpty {
                        LabeledContent {
                            Text("第 \(weeksSummary) 周")
                                .monospacedDigit()
                                .foregroundStyle(.primary)
                        } label: {
                            Label("周次", systemImage: "calendar")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            // Section 3: Linked todos + native inline actions
            Section(todos.isEmpty ? "本节待办" : "本节待办（\(todos.count)）") {
                ForEach(todos) { task in
                    HStack(spacing: 10) {
                        GokeReminderCheck(
                            isDone: task.done,
                            tint: theme.accent,
                            label: task.title,
                            simplifyMotion: simplifyMotion
                        ) {
                            Task { _ = await actions.completeTask(id: task.id) }
                        }
                        Button {
                            onOpenTask(task.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(task.title)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                if task.dueBeforeNextClass {
                                    Text("下节课前截止")
                                        .font(.caption)
                                        .foregroundStyle(theme.accent)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button {
                    showQuickAddTodo = true
                } label: {
                    Label("新建待办", systemImage: "plus")
                }
                .tint(theme.accent)

                Button {
                    withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                        isBindingTodos = true
                    }
                } label: {
                    Label("关联已有待办", systemImage: "link")
                }
                .tint(theme.accent)
            }

            // Section 4: Course note (native Section header, no fake inner header)
            if !parsedNotes.focusedNotes.isEmpty {
                let noteText = parsedNotes.focusedNotes.joined(separator: "\n")
                Section {
                    Text(noteText)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .textSelection(.enabled)
                        .contextMenu {
                            Button {
                                copyCourseNote(noteText)
                            } label: {
                                Label("复制备注", systemImage: "doc.on.doc")
                            }
                        }
                } header: {
                    HStack {
                        Text("备注")
                        Spacer()
                        Button {
                            copyCourseNote(noteText)
                        } label: {
                            Text(copiedNoteToast ? "已复制" : "复制")
                                .font(.footnote)
                                .textCase(nil)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(theme.accent)
                    }
                }
            }

            // Section 5: Native full-width schedule action rows
            Section {
                Button {
                    navPath.append(.detail(courseId: currentCourse.id))
                } label: {
                    Label("课程详情", systemImage: "info.circle")
                }
                .tint(theme.accent)

                Button {
                    onStartReschedule(occurrence)
                } label: {
                    Label("调课", systemImage: "arrow.left.arrow.right")
                }
                .tint(theme.accent)

                if occurrence.rescheduled {
                    Button {
                        onRestoreOriginal(occurrence)
                    } label: {
                        Label("恢复第 \(occurrence.originalWeek) 周原安排", systemImage: "arrow.uturn.backward")
                            .monospacedDigit()
                    }
                    .tint(theme.accent)
                }

                Button(role: .destructive) {
                    showCancelWeekConfirm = true
                } label: {
                    Label("本周停课", systemImage: "calendar.badge.minus")
                }

                Button(role: .destructive) {
                    showDeleteCourseConfirm = true
                } label: {
                    Label("删除课程", systemImage: "trash")
                }
                .disabled(isDeletingCourse)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(currentCourse.name)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "确认第 \(occurrence.originalWeek) 周停课？",
            isPresented: $showCancelWeekConfirm,
            titleVisibility: .visible
        ) {
            Button("停课", role: .destructive) {
                onCancelWeek(occurrence)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("可在已停课节次或本周停课条中随时恢复。")
        }
        .confirmationDialog(
            "删除「\(currentCourse.name)」？",
            isPresented: $showDeleteCourseConfirm,
            titleVisibility: .visible
        ) {
            Button("确认删除", role: .destructive) {
                deleteCourse()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将移除该课程本时段全部同类周次及调停课记录，可通过撤销恢复。")
        }
        // swiftlint:disable:next no_raw_editor_toolbar - 只读课程预览页（关闭/进入编辑），非表单编辑器
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                previewCloseButton
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("编辑") {
                    navPath.append(.edit(courseId: currentCourse.id, focusWeek: occurrence.originalWeek))
                }
                .fontWeight(.semibold)
            }
        }
    }

    private func deleteCourse() {
        guard !isDeletingCourse else { return }
        let target = currentCourse
        let maxW = semester?.totalWeeks ?? CourseNotes.defaultMaxWeeks
        let changes = CourseEditPlanner.planDelete(
            snapshot: live,
            targetId: target.id,
            focusWeek: occurrence.originalWeek,
            scope: .allSimilar,
            maxWeeks: maxW
        )
        guard !changes.isEmpty else {
            dismiss()
            return
        }
        isDeletingCourse = true
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let cs = ChangeSet(
            description: "删除课程「\(target.name)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: "已删除「\(target.name)」")
            isDeletingCourse = false
            if ok {
                dismiss()
            }
        }
    }

    private func copyCourseNote(_ noteText: String) {
        #if canImport(UIKit)
            UIPasteboard.general.string = noteText
        #endif
        copiedNoteToast = true
        actions.showToast(message: "已复制课程备注")
    }

    private func bindingTodosView(courseIndex: CourseOccurrenceIndex?, now: LocalDateTime) -> some View {
        let bindable = bindableTaskSnapshot(index: courseIndex, now: now)
        let tasks = bindable.tasks
        let boundIds = bindable.boundIds
        let namesById = courseNamesById

        return Group {
            if tasks.isEmpty {
                if bindSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("暂无可关联待办", systemImage: "checklist")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView.search(text: bindSearchText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                List {
                    ForEach(tasks) { task in
                        let bound = boundIds.contains(task.id)
                        let otherCourseHint: String? = {
                            guard let cid = task.courseId, !bound else { return nil }
                            let cname = namesById[cid] ?? "其他课程"
                            if let cw = task.courseWeek {
                                return "已关联：\(cname) 第\(cw)周"
                            }
                            return "已关联：\(cname)"
                        }()

                        Button {
                            toggleBind(task: task, bind: !bound)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: bound ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(bound ? theme.accent : .secondary)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(task.title)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    if let otherCourseHint {
                                        Text(otherCourseHint)
                                            .font(.caption)
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .contentShape(Rectangle())
                        }
                        .tint(.primary)
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .searchable(text: $bindSearchText, prompt: "搜索待办标题…")
        .navigationTitle("关联已有待办")
        .navigationBarTitleDisplayMode(.inline)
        // swiftlint:disable:next no_raw_editor_toolbar - 即时生效的待办关联选择器，非表单编辑器
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("返回") {
                    withAnimation(GokeMotion.dismiss(reduceMotion: simplifyMotion)) {
                        isBindingTodos = false
                    }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") {
                    dismiss()
                }
                .fontWeight(.semibold)
            }
        }
    }

    private func toggleBind(task: GokeTask, bind: Bool) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var updated: GokeTask
        if bind {
            let autoBeforeNext = task.due == nil && task.blockStart == nil
            updated = task.withCourseLink(
                courseId: currentCourse.id,
                courseWeek: occurrence.originalWeek,
                dueBeforeNextClass: task.dueBeforeNextClass || autoBeforeNext
            )
        } else {
            updated = task.withCourseLink(courseId: nil, courseWeek: nil, dueBeforeNextClass: false)
        }
        updated.updatedAt = nowMillis
        let desc =
            bind
            ? "关联待办「\(task.title)」到第 \(occurrence.originalWeek) 周「\(currentCourse.name)」"
            : "取消关联待办「\(task.title)」"
        let cs = ChangeSet(
            description: desc,
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.modify(before: .task(task), after: .task(updated))]
        )
        Task {
            _ = await actions.commit(cs, label: bind ? "已关联到本节课" : "已取消关联")
        }
    }
}
