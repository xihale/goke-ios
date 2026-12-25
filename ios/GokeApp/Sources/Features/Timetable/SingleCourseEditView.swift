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
    var onCancel: (() -> Void)?
    var onComplete: (() -> Void)?
    var onManageAllSlots: ((String) -> Void)?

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
    @State private var dayOfWeekEdited: Bool = false
    @State private var startPeriodEdited: Bool = false
    @State private var endPeriodEdited: Bool = false
    @State private var roomEdited: Bool = false
    @State private var noteEdited: Bool = false
    @State private var syncOtherSlots: Bool = false

    @State private var initWeeks: Set<Int> = []
    @State private var didInit: Bool = false
    @State private var isUpdatingNoteFromScope: Bool = false
    @State private var showDeleteConfirm: Bool = false
    @State private var isSaving: Bool = false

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

    private var periodCount: Int {
        max(1, periods.last?.index ?? periods.count)
    }

    private var expectedScopeSlot: ScopeInitialSlot {
        guard let target else {
            return ScopeInitialSlot(dayOfWeek: 1, startPeriod: 1, endPeriod: 2, room: "")
        }
        return CourseEditPlanner.initialSlotForScope(
            snapshot: live,
            target: target,
            focusWeek: focusWeek,
            scope: scope,
            periodCount: periodCount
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
        let expectedSlot = expectedScopeSlot
        return name.trimmingCharacters(in: .whitespacesAndNewlines) != target.name
            || teacher.trimmingCharacters(in: .whitespacesAndNewlines)
                != target.teacher.trimmingCharacters(in: .whitespacesAndNewlines)
            || room.trimmingCharacters(in: .whitespacesAndNewlines)
                != expectedSlot.room.trimmingCharacters(in: .whitespacesAndNewlines)
            || dayOfWeek != expectedSlot.dayOfWeek
            || startPeriod != expectedSlot.startPeriod
            || endPeriod != expectedSlot.endPeriod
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

    private var conflicts: [CourseConflictItem] {
        guard let target else { return [] }
        let weeks = affectedWeeks
        guard !weeks.isEmpty else { return [] }
        let groupIds = Set(CourseEditPlanner.similarGroup(snapshot: live, target: target).map(\.id))
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedEnd = max(startPeriod, endPeriod)
        var results: [CourseConflictItem] = []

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
                CourseConflictItem(
                    id: other.id,
                    title: other.name,
                    detail: "\(TodayFormatters.weekdayLabel(other.dayOfWeek)) \(spanText) · 第 \(weekText) 周"
                )
            )
        }
        return results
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
                        let nextSlot = CourseEditPlanner.initialSlotForScope(
                            snapshot: live,
                            target: target,
                            focusWeek: focusWeek,
                            scope: next,
                            periodCount: periodCount
                        )
                        let resolved = CourseEditPlanner.resolveSlotOnScopeSwitch(
                            current: ScopeInitialSlot(
                                dayOfWeek: dayOfWeek,
                                startPeriod: startPeriod,
                                endPeriod: endPeriod,
                                room: room
                            ),
                            nextScopeInitial: nextSlot,
                            dayOfWeekEdited: dayOfWeekEdited,
                            startPeriodEdited: startPeriodEdited,
                            endPeriodEdited: endPeriodEdited,
                            roomEdited: roomEdited
                        )
                        dayOfWeek = resolved.dayOfWeek
                        startPeriod = resolved.startPeriod
                        endPeriod = resolved.endPeriod
                        room = resolved.room
                        if !noteEdited {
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

            CourseConflictWarningSection(conflicts: conflicts)

            CourseBasicInfoSection(
                name: $name,
                teacher: $teacher,
                kind: $kind,
                remindPersistent: $remindPersistent
            ) {
                if otherSlotsCount > 0 {
                    Toggle("同时更新本课其他 \(otherSlotsCount) 个时段的名称与颜色", isOn: $syncOtherSlots)
                        .tint(theme.accent)
                }
            }

            CourseScheduleSection(
                header: "时间与地点",
                room: Binding(
                    get: { room },
                    set: {
                        if $0 != room {
                            room = $0
                            roomEdited = true
                        }
                    }
                ),
                dayOfWeek: Binding(
                    get: { dayOfWeek },
                    set: {
                        if $0 != dayOfWeek {
                            dayOfWeek = $0
                            dayOfWeekEdited = true
                        }
                    }
                ),
                startPeriod: Binding(
                    get: { startPeriod },
                    set: {
                        if $0 != startPeriod {
                            startPeriod = $0
                            startPeriodEdited = true
                        }
                    }
                ),
                endPeriod: Binding(
                    get: { endPeriod },
                    set: {
                        if $0 != endPeriod {
                            endPeriod = $0
                            endPeriodEdited = true
                        }
                    }
                ),
                periods: periods,
                remindMinutesList: $remindMinutesList,
                suppressReminder: $suppressReminder
            )

            if canEditWeeks {
                CourseWeeksSection(
                    selectedWeeks: $selectedWeeks,
                    totalWeeks: totalWeeks,
                    currentWeek: focusWeek
                )
            }

            CourseColorPaletteSection(colorIndex: $colorIndex)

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
        let scopes = CourseEditPlanner.availableScopes(snapshot: live, target: target, focusWeek: focusWeek)
        let defaultScope: CourseEditScope = scopes.contains(.allSimilar) ? .allSimilar : .thisWeek
        let initSlot = CourseEditPlanner.initialSlotForScope(
            snapshot: live,
            target: target,
            focusWeek: focusWeek,
            scope: defaultScope,
            periodCount: periodCount
        )
        let initialWeeks = CourseEditPlanner.affectedWeeksForScope(
            snapshot: live,
            target: target,
            focusWeek: focusWeek,
            scope: defaultScope
        )

        scope = defaultScope
        name = target.name
        teacher = target.teacher
        room = initSlot.room
        dayOfWeek = initSlot.dayOfWeek
        startPeriod = initSlot.startPeriod
        endPeriod = initSlot.endPeriod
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
        dayOfWeekEdited = false
        startPeriodEdited = false
        endPeriodEdited = false
        roomEdited = false
        noteEdited = false
        syncOtherSlots = false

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
