import Foundation
import GokeCore
import GokeShared
import SwiftUI

/// Native iOS HIG direct single-course editor (matches Android `SingleCourseEditScreen.kt`).
///
/// Allows editing a concrete class occurrence directly without navigating through the
/// multi-slot course overview. Defaults to editing all matching weeks (`.allSimilar`) when
/// multiple weeks exist, with segmented scope switching to `.thisWeek` or `.thisAndFollowing`,
/// inline week-range editing, and one-tap `CourseException` recovery. All mutations commit as
/// a single atomic `ChangeSet`.
struct SingleCourseEditView: View {
    let courseId: String
    let focusWeek: Int
    var embeddedInNavigationStack: Bool = false
    var onCancel: (() -> Void)? = nil
    var onComplete: (() -> Void)? = nil
    var onManageAllSlots: ((String) -> Void)? = nil

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var scope: CourseEditScope = .allSimilar
    @State private var name: String = ""
    @State private var teacher: String = ""
    @State private var room: String = ""
    @State private var dayOfWeek: Int = 1
    @State private var startPeriod: Int = 1
    @State private var endPeriod: Int = 2
    @State private var selectedWeeks: Set<Int> = []
    @State private var colorIndex: Int = 0
    @State private var kind: EventKind = .NORMAL
    @State private var remindMinutesList: [Int] = []
    @State private var suppressReminder: Bool = false
    @State private var remindPersistent: Bool = false
    @State private var startTime: String?
    @State private var endTime: String?
    @State private var note: String = ""
    @State private var noteEdited: Bool = false
    @State private var syncOtherSlots: Bool = false

    @State private var initDayOfWeek: Int = 1
    @State private var initStartPeriod: Int = 1
    @State private var initEndPeriod: Int = 2
    @State private var initRoom: String = ""
    @State private var initWeeks: Set<Int> = []
    @State private var didInit: Bool = false
    @State private var isUpdatingNoteFromScope: Bool = false
    @State private var showDeleteConfirm: Bool = false
    @State private var isSaving: Bool = false

    private struct ConflictItem: Identifiable {
        let id: String
        let title: String
        let detail: String
    }

    private var live: AppSnapshot { container.liveSnapshot }

    private var target: Course? {
        live.courses.first(where: { $0.id == courseId })
    }

    private var semester: Semester? {
        if let target, let sem = live.semesters.first(where: { $0.id == target.semesterId }) {
            return sem
        }
        return live.currentSemester
    }

    private var periods: [PeriodTime] {
        semester?.periods.sorted { $0.index < $1.index } ?? GdutPeriods.default
    }

    private var totalWeeks: Int {
        max(1, semester?.totalWeeks ?? 20)
    }

    private var availableScopes: [CourseEditScope] {
        guard let target else { return [.thisWeek] }
        return CourseEditPlanner.availableScopes(snapshot: live, target: target, focusWeek: focusWeek)
    }

    private var otherSlotsCount: Int {
        guard let target else { return 0 }
        return CourseEditPlanner.otherNamedSlots(snapshot: live, target: target).count
    }

    private var canEditWeeks: Bool {
        scope == .allSimilar || availableScopes.count == 1
    }

    private var affectedWeeks: Set<Int> {
        if canEditWeeks {
            return selectedWeeks
        }
        guard let target else { return [focusWeek] }
        return CourseEditPlanner.affectedWeeksForScope(
            snapshot: live,
            target: target,
            focusWeek: focusWeek,
            scope: scope
        )
    }

    private var expectedScopeNote: String {
        guard let target else { return "" }
        return CourseEditPlanner.initialNoteForScope(
            snapshot: live,
            target: target,
            focusWeek: focusWeek,
            scope: scope,
            maxWeeks: totalWeeks
        )
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && target != nil
            && (!canEditWeeks || !selectedWeeks.isEmpty)
    }

    private var isDirty: Bool {
        guard let target else { return false }
        let targetSuppress = target.effectiveRemindMinutes.isEmpty && target.remindMinutes == 0
        return name.trimmingCharacters(in: .whitespacesAndNewlines) != target.name
            || teacher.trimmingCharacters(in: .whitespacesAndNewlines)
                != target.teacher.trimmingCharacters(in: .whitespacesAndNewlines)
            || room.trimmingCharacters(in: .whitespacesAndNewlines)
                != initRoom.trimmingCharacters(in: .whitespacesAndNewlines)
            || dayOfWeek != initDayOfWeek
            || startPeriod != initStartPeriod
            || endPeriod != initEndPeriod
            || colorIndex != target.colorIndex
            || kind != target.kind
            || Reminders.normalize(remindMinutesList) != target.effectiveRemindMinutes
            || suppressReminder != targetSuppress
            || remindPersistent != target.remindPersistent
            || startTime != target.startTime
            || endTime != target.endTime
            || note.trimmingCharacters(in: .whitespacesAndNewlines)
                != expectedScopeNote.trimmingCharacters(in: .whitespacesAndNewlines)
            || (canEditWeeks && selectedWeeks != initWeeks)
            || (syncOtherSlots && otherSlotsCount > 0)
    }

    private var conflicts: [ConflictItem] {
        guard let target else { return [] }
        let weeks = affectedWeeks
        guard !weeks.isEmpty else { return [] }
        let groupIds = Set(CourseEditPlanner.similarGroup(snapshot: live, target: target).map(\.id))
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedEnd = max(startPeriod, endPeriod)
        var results: [ConflictItem] = []

        for other in live.courses where other.semesterId == target.semesterId {
            guard other.dayOfWeek == dayOfWeek,
                other.startPeriod <= resolvedEnd,
                other.endPeriod >= startPeriod
            else { continue }

            let otherRemainingWeeks: Set<Int>
            if groupIds.contains(other.id) {
                if scope == .allSimilar {
                    continue
                } else if scope == .thisAndFollowing {
                    otherRemainingWeeks = other.weeks.filter { $0 < focusWeek }
                } else if other.id == target.id {
                    otherRemainingWeeks = other.weeks.subtracting([focusWeek])
                } else {
                    otherRemainingWeeks = other.weeks
                }
            } else {
                otherRemainingWeeks = other.weeks
            }

            let overlap = otherRemainingWeeks.intersection(weeks)
            guard !overlap.isEmpty else { continue }

            if kind == .EXAM, !other.isExam,
                !trimmedName.isEmpty,
                JxfwSyncMapper.isSameCourseForExam(trimmedName, other.name)
            {
                continue
            }

            let spanText =
                other.startPeriod == other.endPeriod
                ? "第\(other.startPeriod)节"
                : "第\(other.startPeriod)–\(other.endPeriod)节"
            let weekText = WeekSets.format(overlap)
            results.append(
                ConflictItem(
                    id: other.id,
                    title: other.name,
                    detail: "\(TodayFormatters.weekdayLabel(other.dayOfWeek)) \(spanText) · 第 \(weekText) 周"
                )
            )
        }
        return results
    }

    private var reminderSummary: String {
        if suppressReminder {
            return "不提醒"
        }
        let normalized = Reminders.normalize(remindMinutesList)
        if normalized.isEmpty {
            return "跟随全局"
        }
        return normalized.map { "课前 \($0) 分钟" }.joined(separator: "、")
    }

    private func deleteDialogTitle(courseName: String) -> String {
        switch scope {
        case .thisWeek:
            return "删除第 \(focusWeek) 周的「\(courseName)」？"
        case .thisAndFollowing:
            return "删除第 \(focusWeek) 周及之后的「\(courseName)」？"
        case .allSimilar:
            return "删除全部同类周次的「\(courseName)」？"
        }
    }

    private func scopeLabel(_ s: CourseEditScope) -> String {
        switch s {
        case .thisWeek:
            return "仅第 \(focusWeek) 周"
        case .thisAndFollowing:
            return "第 \(focusWeek) 周及之后"
        case .allSimilar:
            return "全部同类周次"
        }
    }

    private func closeEditor() {
        if let onComplete {
            onComplete()
        } else {
            dismiss()
        }
    }

    private func cancelEditor() {
        if let onCancel {
            onCancel()
        } else {
            dismiss()
        }
    }

    var body: some View {
        Group {
            if embeddedInNavigationStack {
                editorContent
            } else {
                NavigationStack {
                    editorContent
                }
            }
        }
        .onAppear {
            initializeIfNeeded()
        }
    }

    private var editorContent: some View {
        Group {
            if let target {
                editorForm(target: target)
            } else {
                ContentUnavailableView {
                    Label("课程已不存在", systemImage: "book.closed")
                } description: {
                    Text("该课程可能已被删除或移除")
                } actions: {
                    Button("关闭") { closeEditor() }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("编辑课程")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(embeddedInNavigationStack)
        .gokeEditorToolbar(
            title: nil,
            canSave: canSave && !isSaving,
            isDirty: isDirty,
            onCancel: { cancelEditor() },
            onSave: { saveCourse() }
        )
    }

    private func editorForm(target: Course) -> some View {
        Form {
            if availableScopes.count > 1 {
                Section {
                    Picker("编辑范围", selection: $scope) {
                        ForEach(availableScopes, id: \.self) { s in
                            Text(scopeLabel(s)).tag(s)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: scope) { _, next in
                        guard !noteEdited else { return }
                        isUpdatingNoteFromScope = true
                        note = CourseEditPlanner.initialNoteForScope(
                            snapshot: live,
                            target: target,
                            focusWeek: focusWeek,
                            scope: next,
                            maxWeeks: totalWeeks
                        )
                        isUpdatingNoteFromScope = false
                    }
                } header: {
                    Text("编辑范围")
                } footer: {
                    if scope == .thisWeek {
                        Text("仅修改第 \(focusWeek) 周这一节，将自动从原课程中切分，属性相同时自动合并")
                    } else {
                        Text("将同步更新第 \(WeekSets.format(affectedWeeks)) 周，属性相同时自动合并")
                    }
                }
            }

            if !conflicts.isEmpty {
                Section {
                    ForEach(conflicts.prefix(4)) { item in
                        Text("\(item.title)（\(item.detail)）")
                            .font(.subheadline)
                            .monospacedDigit()
                    }
                    if conflicts.count > 4 {
                        Text("另有 \(conflicts.count - 4) 处冲突")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Label("与已有课程时间冲突（\(conflicts.count) 处）", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(theme.error)
                        .textCase(nil)
                }
            }

            Section("基本信息") {
                TextField("课程名称", text: $name)
                    .font(.title3)

                TextField("教师（选填）", text: $teacher)

                Toggle(
                    "标记为考试",
                    isOn: Binding(
                        get: { kind == .EXAM },
                        set: { isExam in
                            kind = isExam ? .EXAM : .NORMAL
                            if isExam {
                                remindPersistent = true
                            }
                        }
                    )
                )
                .tint(theme.accent)

                if kind == .EXAM {
                    Toggle("考试持续提醒", isOn: $remindPersistent)
                        .tint(theme.accent)
                }

                if otherSlotsCount > 0 {
                    Toggle("同时更新本课其他 \(otherSlotsCount) 个时段的名称与颜色", isOn: $syncOtherSlots)
                        .tint(theme.accent)
                }
            }

            Section("时间与地点") {
                TextField("教室（选填）", text: $room)

                Picker("星期", selection: $dayOfWeek) {
                    ForEach(1...7, id: \.self) { dow in
                        Text(TodayFormatters.weekdayLabel(dow)).tag(dow)
                    }
                }
                .tint(theme.accent)

                Picker("开始节次", selection: $startPeriod) {
                    ForEach(periods) { p in
                        Text("第 \(p.index) 节 · \(p.start.description)").tag(p.index)
                    }
                }
                .monospacedDigit()
                .tint(theme.accent)
                .onChange(of: startPeriod) { _, nextStart in
                    if endPeriod < nextStart {
                        endPeriod = nextStart
                    }
                }

                Picker("结束节次", selection: $endPeriod) {
                    ForEach(periods.filter { $0.index >= startPeriod }) { p in
                        Text("第 \(p.index) 节 · \(p.end.description)").tag(p.index)
                    }
                }
                .monospacedDigit()
                .tint(theme.accent)

                LabeledContent("课前提醒") {
                    Menu {
                        Button {
                            suppressReminder = false
                            remindMinutesList = []
                        } label: {
                            if !suppressReminder && remindMinutesList.isEmpty {
                                Label("跟随全局", systemImage: "checkmark")
                            } else {
                                Text("跟随全局")
                            }
                        }
                        Button {
                            suppressReminder = true
                            remindMinutesList = []
                        } label: {
                            if suppressReminder {
                                Label("不提醒", systemImage: "checkmark")
                            } else {
                                Text("不提醒")
                            }
                        }
                        Divider()
                        ForEach([5, 10, 15, 30, 60], id: \.self) { mins in
                            let isOn = !suppressReminder && remindMinutesList.contains(mins)
                            Button {
                                suppressReminder = false
                                var next = remindMinutesList
                                if isOn {
                                    next.removeAll { $0 == mins }
                                } else {
                                    next.append(mins)
                                    next.sort()
                                }
                                remindMinutesList = next
                            } label: {
                                if isOn {
                                    Label("课前 \(mins) 分钟", systemImage: "checkmark")
                                } else {
                                    Text("课前 \(mins) 分钟")
                                }
                            }
                        }
                    } label: {
                        Text(reminderSummary)
                            .foregroundStyle(theme.accent)
                            .monospacedDigit()
                    }
                }
            }

            if canEditWeeks {
                Section {
                    HStack(spacing: 6) {
                        weekPresetPill(title: "全选", target: WeekSets.all(totalWeeks))
                        weekPresetPill(title: "1–16周", target: WeekSets.range(1, min(16, totalWeeks)))
                        weekPresetPill(title: "单周", target: WeekSets.odd(totalWeeks))
                        weekPresetPill(title: "双周", target: WeekSets.even(totalWeeks))
                    }

                    let gridCols = Array(repeating: GridItem(.flexible(), spacing: 6), count: 5)
                    LazyVGrid(columns: gridCols, spacing: 6) {
                        ForEach(1...totalWeeks, id: \.self) { w in
                            weekCellButton(week: w, selected: selectedWeeks.contains(w))
                        }
                    }

                    if !selectedWeeks.isEmpty {
                        Button("清空", role: .destructive) {
                            selectedWeeks = []
                        }
                        .frame(maxWidth: .infinity)
                    }
                } header: {
                    Text("上课周次")
                } footer: {
                    Text(
                        selectedWeeks.isEmpty
                            ? "请至少选 1 周"
                            : "第 \(WeekSets.format(selectedWeeks)) 周 · 共 \(selectedWeeks.count) 周"
                    )
                    .monospacedDigit()
                    .foregroundStyle(selectedWeeks.isEmpty ? theme.error : .secondary)
                }
            }

            Section("课程配色") {
                HStack(spacing: 0) {
                    ForEach(theme.courseColors, id: \.index) { pair in
                        let selected = colorIndex == pair.index
                        Button {
                            colorIndex = pair.index
                        } label: {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle.fill")
                                .font(.title2)
                                .foregroundStyle(pair.foreground)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("配色 \(pair.name)")
                    }
                }
            }

            Section(scope == .thisWeek ? "第 \(focusWeek) 周备注" : "备注") {
                TextField("备注（选填）", text: $note, axis: .vertical)
                    .lineLimit(3...6)
                    .onChange(of: note) { _, _ in
                        if !isUpdatingNoteFromScope && didInit {
                            noteEdited = true
                        }
                    }
            }

            let exceptions = courseExceptions(for: target)
            if !exceptions.isEmpty {
                let coursesById = Dictionary(live.courses.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                Section("单周调停课") {
                    ForEach(exceptions) { ex in
                        let baseCourse = coursesById[ex.courseId] ?? target
                        HStack(spacing: GokeSpacing.md) {
                            Text(ex.type == .CANCEL ? "停课" : "调课")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ex.type == .CANCEL ? theme.error : .secondary)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("原第 \(ex.week) 周")
                                    .font(.body.weight(.medium))
                                    .monospacedDigit()

                                if ex.type == .RESCHEDULE {
                                    Text(rescheduleSummary(ex: ex, course: baseCourse))
                                        .font(.footnote)
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Spacer(minLength: GokeSpacing.xs)

                            Button("恢复", role: .destructive) {
                                restoreException(ex, courseName: target.name)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                            .accessibilityLabel("恢复第 \(ex.week) 周原安排")
                        }
                    }
                }
            }

            Section {
                if let onManageAllSlots {
                    Button {
                        if embeddedInNavigationStack {
                            if isDirty && canSave {
                                saveCourse {
                                    onManageAllSlots(target.id)
                                }
                            } else {
                                onManageAllSlots(target.id)
                            }
                        } else {
                            if isDirty && canSave {
                                saveCourse {
                                    dismiss()
                                    onManageAllSlots(target.id)
                                }
                            } else {
                                dismiss()
                                onManageAllSlots(target.id)
                            }
                        }
                    } label: {
                        Label("管理本课全部时段", systemImage: "calendar.badge.clock")
                    }
                }

                Button("删除课程", role: .destructive) {
                    showDeleteConfirm = true
                }
                .frame(maxWidth: .infinity)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .gokeKeyboardDoneToolbar()
        .confirmationDialog(
            deleteDialogTitle(courseName: target.name),
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("确认删除", role: .destructive) {
                deleteScoped(target: target)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本次仅移除当前所选范围的周次，可通过撤销恢复。")
        }
    }

    @ViewBuilder
    private func weekPresetPill(title: String, target: Set<Int>) -> some View {
        let isActive = selectedWeeks == target
        if isActive {
            Button(title) {
                selectedWeeks = target
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .frame(maxWidth: .infinity)
        } else {
            Button(title) {
                selectedWeeks = target
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func weekCellButton(week: Int, selected: Bool) -> some View {
        let action = {
            if selected {
                selectedWeeks.remove(week)
            } else {
                selectedWeeks.insert(week)
            }
        }
        if selected {
            Button(action: action) {
                Text("\(week)")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        } else {
            Button(action: action) {
                Text("\(week)")
                    .font(.subheadline)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func courseExceptions(for target: Course) -> [CourseException] {
        var ids = Set(
            live.courses
                .filter { $0.semesterId == target.semesterId && $0.name == target.name }
                .map(\.id)
        )
        ids.insert(target.id)
        return live.exceptions
            .filter { ids.contains($0.courseId) }
            .sorted { lhs, rhs in
                if lhs.week != rhs.week { return lhs.week < rhs.week }
                return lhs.id < rhs.id
            }
    }

    private func rescheduleSummary(ex: CourseException, course: Course) -> String {
        let w = ex.newWeek ?? ex.week
        let d = ex.newDayOfWeek ?? course.dayOfWeek
        let sp = ex.newStartPeriod ?? course.startPeriod
        let ep = ex.newEndPeriod ?? course.endPeriod
        var parts = ["调至第 \(w) 周 \(TodayFormatters.weekdayLabel(d)) 第\(sp)–\(ep)节"]
        if let room = ex.newRoom, !room.isEmpty {
            parts.append(room)
        }
        return parts.joined(separator: " · ")
    }

    private func restoreException(_ ex: CourseException, courseName: String) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let cs = ChangeSet(
            description: "恢复第 \(ex.week) 周「\(courseName)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.remove(before: .courseException(ex))]
        )
        Task { _ = await actions.commit(cs, label: "已恢复第 \(ex.week) 周安排") }
    }

    private func initializeIfNeeded() {
        guard !didInit, let target else { return }
        let periodCount = max(1, periods.last?.index ?? periods.count)
        let scopes = CourseEditPlanner.availableScopes(snapshot: live, target: target, focusWeek: focusWeek)
        let defaultScope: CourseEditScope = scopes.contains(.allSimilar) ? .allSimilar : .thisWeek
        let weekException = live.exceptions.first(where: {
            $0.courseId == target.id && $0.week == focusWeek && $0.type == .RESCHEDULE
        })

        let resolvedDow =
            defaultScope == .thisWeek ? (weekException?.newDayOfWeek ?? target.dayOfWeek) : target.dayOfWeek
        let resolvedStart = min(
            max(
                1,
                defaultScope == .thisWeek ? (weekException?.newStartPeriod ?? target.startPeriod) : target.startPeriod),
            periodCount
        )
        let resolvedEnd = min(
            max(
                resolvedStart,
                defaultScope == .thisWeek ? (weekException?.newEndPeriod ?? target.endPeriod) : target.endPeriod),
            periodCount
        )
        let resolvedRoom = defaultScope == .thisWeek ? (weekException?.newRoom ?? target.room) : target.room
        let initialWeeks = CourseEditPlanner.affectedWeeksForScope(
            snapshot: live,
            target: target,
            focusWeek: focusWeek,
            scope: defaultScope
        )

        scope = defaultScope
        name = target.name
        teacher = target.teacher
        room = resolvedRoom
        dayOfWeek = resolvedDow
        startPeriod = resolvedStart
        endPeriod = resolvedEnd
        selectedWeeks = initialWeeks
        colorIndex = target.colorIndex
        kind = target.kind
        remindMinutesList = target.effectiveRemindMinutes
        suppressReminder = target.effectiveRemindMinutes.isEmpty && target.remindMinutes == 0
        remindPersistent = target.remindPersistent
        startTime = target.startTime
        endTime = target.endTime
        isUpdatingNoteFromScope = true
        note = CourseEditPlanner.initialNoteForScope(
            snapshot: live,
            target: target,
            focusWeek: focusWeek,
            scope: defaultScope,
            maxWeeks: totalWeeks
        )
        isUpdatingNoteFromScope = false
        noteEdited = false
        syncOtherSlots = false

        initDayOfWeek = resolvedDow
        initStartPeriod = resolvedStart
        initEndPeriod = resolvedEnd
        initRoom = resolvedRoom
        initWeeks = initialWeeks
        didInit = true
    }

    private func currentPatch() -> SingleCoursePatch {
        SingleCoursePatch(
            name: name,
            teacher: teacher,
            room: room,
            dayOfWeek: dayOfWeek,
            startPeriod: startPeriod,
            endPeriod: max(startPeriod, endPeriod),
            colorIndex: colorIndex,
            kind: kind,
            remindMinutesList: remindMinutesList,
            suppressReminder: suppressReminder,
            remindPersistent: kind == .EXAM ? remindPersistent : false,
            note: note,
            startTime: startTime,
            endTime: endTime,
            syncNameColorToOtherSlots: syncOtherSlots && otherSlotsCount > 0,
            weeks: canEditWeeks ? selectedWeeks : nil
        )
    }

    private func saveCourse(afterSave: (() -> Void)? = nil) {
        guard !isSaving, let target else { return }
        guard isDirty else {
            if let afterSave {
                afterSave()
            } else {
                closeEditor()
            }
            return
        }
        let changes = CourseEditPlanner.planSave(
            snapshot: live,
            targetId: target.id,
            focusWeek: focusWeek,
            scope: scope,
            patch: currentPatch(),
            maxWeeks: totalWeeks
        )
        guard !changes.isEmpty else {
            if let afterSave {
                afterSave()
            } else {
                closeEditor()
            }
            return
        }
        isSaving = true
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let cs = ChangeSet(
            description: "修改课程「\(cleanName)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: "已保存「\(cleanName)」")
            isSaving = false
            if ok {
                if let afterSave {
                    afterSave()
                } else {
                    closeEditor()
                }
            }
        }
    }

    private func deleteScoped(target: Course) {
        guard !isSaving else { return }
        let changes = CourseEditPlanner.planDelete(
            snapshot: live,
            targetId: target.id,
            focusWeek: focusWeek,
            scope: scope,
            maxWeeks: totalWeeks
        )
        guard !changes.isEmpty else {
            closeEditor()
            return
        }
        isSaving = true
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let cs = ChangeSet(
            description: "删除课程「\(target.name)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: "已删除「\(target.name)」")
            isSaving = false
            if ok {
                closeEditor()
            }
        }
    }
}
