import Foundation
import GokeCore
import SwiftUI
import GokeShared
#if canImport(UIKit)
    import UIKit
#endif

// MARK: - 1. CourseDetailView

/// Native iOS HIG detail view for a single `Course` using `List(.insetGrouped)` with
/// a botanical header section, `LabeledContent` attributes, swipeable single-week exceptions,
/// and linked course tasks.
struct CourseDetailView: View {
    let courseId: String

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    @State private var isRoomExpanded: Bool = false
    @State private var isAllNotesExpanded: Bool = false
    @State private var showDeleteConfirm: Bool = false
    @State private var showExceptionSheet: Bool = false
    @State private var showSingleEditSheet: Bool = false

    init(courseId: String) {
        self.courseId = courseId
    }

    private var live: AppSnapshot { container.liveSnapshot }

    private var course: Course? {
        live.courses.first(where: { $0.id == courseId })
    }

    private var semester: Semester? {
        guard let course else { return live.currentSemester }
        return live.semesters.first(where: { $0.id == course.semesterId }) ?? live.currentSemester
    }

    private var exceptions: [CourseException] {
        live.exceptions
            .filter { $0.courseId == courseId }
            .sorted { $0.week < $1.week }
    }

    private var relatedTasks: [GokeTask] {
        guard let course else { return [] }
        return TaskLogic.topLevel(live.tasks)
            .filter { $0.courseId == course.id }
            .sorted { lhs, rhs in
                if lhs.done != rhs.done { return !lhs.done }
                if let ld = lhs.due, let rd = rhs.due, ld != rd { return ld < rd }
                return lhs.sortOrder < rhs.sortOrder
            }
    }

    var body: some View {
        Group {
            if let course {
                detailList(course: course)
            } else {
                ContentUnavailableView {
                    Label("课程已不存在", systemImage: "book.closed")
                } description: {
                    Text("该课程可能已被删除或移除")
                } actions: {
                    Button("返回") { dismiss() }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .gokeDetailScreen(title: "课程详情")
        .toolbar {
            if let course {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("编辑") {
                        if defaultFocusWeek(for: course) != nil {
                            showSingleEditSheet = true
                        } else {
                            router.push(.courseEdit(courseId: course.id))
                        }
                    }
                }
            }
        }
        .confirmationDialog(
            "删除此上课时段？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("仅删除本时段", role: .destructive) {
                if let course {
                    deleteCourse(course)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅移除当前上课时段（及其调停课记录），同课程其他时段不受影响；可在回收站恢复。")
        }
        .sheet(isPresented: $showExceptionSheet) {
            if let course {
                CourseExceptionSheet(
                    course: course,
                    semester: semester
                )
                .gokeSheet(detents: Set([.medium, .large]))
            }
        }
        .sheet(isPresented: $showSingleEditSheet) {
            if let course, let focusWeek = defaultFocusWeek(for: course) {
                SingleCourseEditView(
                    courseId: course.id,
                    focusWeek: focusWeek,
                    onManageAllSlots: { id in
                        router.push(.courseEdit(courseId: id))
                    }
                )
                .gokeSheet(detents: Set([.large]))
            }
        }
    }

    private func defaultFocusWeek(for course: Course) -> Int? {
        if let sem = semester {
            let currentWeek = SemesterCalendar(semester: sem).currentWeek(today: .today())
            if course.weeks.contains(currentWeek) {
                return currentWeek
            }
        }
        return course.weeks.min()
    }

    private func detailList(course: Course) -> some View {
        let pair = theme.courseColor(index: course.colorIndex)
        let roomLocations = splitLocations(course.room)
        let periodSummary = periodRangeText(course: course, semester: semester)
        let weeksSummary = WeekSets.format(course.weeks)
        let activeWeek = semester.map { SemesterCalendar(semester: $0).currentWeek(today: .today()) }
        let parsedNotes = CourseNotes.parse(
            course.note,
            week: activeWeek,
            maxWeeks: semester?.totalWeeks ?? CourseNotes.defaultMaxWeeks
        )

        return Form {
            Section {
                VStack(alignment: .leading, spacing: GokeSpacing.sm) {
                    HStack(alignment: .firstTextBaseline, spacing: GokeSpacing.sm) {
                        Text(course.name)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(pair.foreground)

                        if course.isExam {
                            Text("考试")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.tertiary)
                        }
                    }

                    Text(
                        "\(TodayFormatters.weekdayLabel(course.dayOfWeek)) \(periodSummary)\(weeksSummary.isEmpty ? "" : " · \(weeksSummary)周")"
                    )
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(pair.foreground.opacity(0.86))

                    if !roomLocations.isEmpty {
                        if roomLocations.count > 2 {
                            Button {
                                withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                                    isRoomExpanded.toggle()
                                }
                            } label: {
                                Label(
                                    isRoomExpanded
                                        ? "收起全部 \(roomLocations.count) 处地点"
                                        : "\(roomLocations[0]) 等 \(roomLocations.count) 处",
                                    systemImage: isRoomExpanded ? "chevron.up" : "mappin.and.ellipse"
                                )
                                .monospacedDigit()
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                            .tint(pair.foreground)

                            if isRoomExpanded {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(Array(roomLocations.enumerated()), id: \.offset) { idx, place in
                                        Text("\(idx + 1). \(place)")
                                            .font(.footnote)
                                            .monospacedDigit()
                                            .foregroundStyle(pair.foreground.opacity(0.88))
                                    }
                                }
                                .padding(.top, 2)
                                .transition(simplifyMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                            }
                        } else {
                            Label(course.room, systemImage: "mappin.and.ellipse")
                                .font(.subheadline)
                                .monospacedDigit()
                                .foregroundStyle(pair.foreground.opacity(0.9))
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .listRowBackground(pair.background)

            Section("课程信息") {
                if !course.teacher.isEmpty {
                    LabeledContent("教师", value: course.teacher)
                }

                LabeledContent("时间") {
                    Text(periodTimeClockRange(course: course, semester: semester))
                        .monospacedDigit()
                }

                LabeledContent("周次", value: weeksSummary.isEmpty ? "未设置" : "第 \(weeksSummary) 周")
                    .monospacedDigit()

                LabeledContent("提醒", value: reminderDescription(course: course))

                if !course.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    courseNotesCard(parsed: parsedNotes, activeWeek: activeWeek)
                }
            }

            Section("单周调停课") {
                ForEach(exceptions) { ex in
                    HStack(spacing: GokeSpacing.md) {
                        Text(ex.type == .CANCEL ? "停课" : "调课")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ex.type == .CANCEL ? theme.error : .secondary)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("原第 \(ex.week) 周")
                                .font(.body.weight(.medium))
                                .monospacedDigit()

                            if ex.type == .RESCHEDULE {
                                Text(rescheduleSummary(ex: ex, course: course))
                                    .font(.footnote)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer(minLength: GokeSpacing.xs)

                        Button("恢复", role: .destructive) {
                            removeException(ex, courseName: course.name)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .accessibilityLabel("恢复第 \(ex.week) 周原安排")
                    }
                }

                Button {
                    router.startTimetableReschedulePicking(courseId: course.id)
                    dismiss()
                } label: {
                    Label("在课表上调课", systemImage: "calendar.day.timeline.left")
                }

                Button {
                    showExceptionSheet = true
                } label: {
                    Label("新增单周调停课", systemImage: "calendar.badge.clock")
                }
            }

            Section("关联待办") {
                ForEach(relatedTasks) { task in
                    HStack(alignment: .center, spacing: GokeSpacing.sm) {
                        GokeReminderCheck(
                            isDone: task.done,
                            tint: theme.accent,
                            label: task.title,
                            simplifyMotion: simplifyMotion
                        ) {
                            toggleTask(task)
                        }

                        Button {
                            router.present(.todoEdit(taskId: task.id))
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(task.title)
                                    .font(.body)
                                    .strikethrough(task.done)
                                    .foregroundStyle(task.done ? .secondary : .primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)

                                if task.dueBeforeNextClass {
                                    Text("下次上课前截止")
                                        .font(.footnote)
                                        .foregroundStyle(theme.accent)
                                } else if let due = task.due {
                                    Text(
                                        "截止 \(due.date.month)/\(due.date.day)\(task.dueHasTime ? " \(due.time.description)" : "")"
                                    )
                                    .font(.footnote)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                    .opacity(task.done ? 0.5 : 1.0)
                    .animation(GokeMotion.press(reduceMotion: simplifyMotion), value: task.done)
                    .contextMenu {
                        Button(
                            task.done ? "标为未完成" : "标为已完成",
                            systemImage: task.done ? "arrow.uturn.backward" : "checkmark.circle"
                        ) {
                            toggleTask(task)
                        }
                        Button("改期", systemImage: "calendar.badge.clock") {
                            router.present(.rescheduleTask(taskId: task.id))
                        }
                        Divider()
                        Button("删除", systemImage: "trash", role: .destructive) {
                            deleteTask(task)
                        }
                    }
                }

                Button {
                    router.present(.todoEdit(courseId: course.id))
                } label: {
                    Label("添加待办", systemImage: "plus.circle")
                }
            }

            Section {
                Button("删除课程", role: .destructive) {
                    showDeleteConfirm = true
                }
                .frame(maxWidth: .infinity)
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func splitLocations(_ raw: String) -> [String] {
        raw.split { $0 == "," || $0 == "，" || $0 == ";" || $0 == "；" || $0 == "/" || $0 == "、" }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func periodRangeText(course: Course, semester: Semester?) -> String {
        if course.startPeriod == course.endPeriod {
            return "第\(course.startPeriod)节"
        }
        return "第\(course.startPeriod)–\(course.endPeriod)节"
    }

    private func periodTimeClockRange(course: Course, semester: Semester?) -> String {
        let cal = semester.map { SemesterCalendar(semester: $0) }
        let startT = cal?.startTime(period: course.startPeriod)?.description
        let endT = cal?.endTime(period: course.endPeriod)?.description
        if let startT, let endT {
            return "\(startT)–\(endT)"
        }
        return periodRangeText(course: course, semester: semester)
    }

    @ViewBuilder
    private func courseNotesCard(parsed: CourseNotes.Parsed, activeWeek: Int?) -> some View {
        VStack(alignment: .leading, spacing: GokeSpacing.sm) {
            HStack(spacing: GokeSpacing.xs) {
                Text("课程备注")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                if !parsed.currentWeekNotes.isEmpty, let activeWeek {
                    Text("第 \(activeWeek) 周")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.accent)
                }
            }

            if !parsed.focusedNotes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(parsed.focusedNotes.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else if parsed.hasOtherWeeks {
                Text("本周无备注")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if parsed.hasOtherWeeks {
                Button {
                    withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                        isAllNotesExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(isAllNotesExpanded ? "收起全部备注" : "查看全部备注（\(parsed.otherWeekLines.count) 条其他周）")
                            .font(.footnote.weight(.medium))
                            .monospacedDigit()
                        notesDisclosureChevron(expanded: isAllNotesExpanded)
                    }
                    .foregroundStyle(theme.accent)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)

                if isAllNotesExpanded {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(parsed.otherWeekLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, 2)
                    .transition(simplifyMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func notesDisclosureChevron(expanded: Bool) -> some View {
        Image(systemName: "chevron.down")
            .font(.caption2.weight(.semibold))
            .rotationEffect(.degrees(expanded ? 180 : 0))
            .animation(GokeMotion.snappy(reduceMotion: simplifyMotion), value: expanded)
    }

    private func reminderDescription(course: Course) -> String {
        let offsets = course.effectiveRemindMinutes
        if offsets.isEmpty {
            return course.remindMinutes == 0 ? "不提醒" : "跟随全局"
        }
        return offsets.sorted().map { "课前 \($0) 分钟" }.joined(separator: "、")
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

    private func removeException(_ ex: CourseException, courseName: String) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let cs = ChangeSet(
            description: "恢复第 \(ex.week) 周「\(courseName)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.remove(before: .courseException(ex))]
        )
        Task { _ = await actions.commit(cs, label: "已恢复第 \(ex.week) 周安排") }
    }

    private func deleteCourse(_ course: Course) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var changes: [Change] = [.remove(before: .course(course))]
        for ex in container.liveSnapshot.exceptions where ex.courseId == course.id {
            changes.append(.remove(before: .courseException(ex)))
        }
        let cs = ChangeSet(
            description: "删除课程「\(course.name)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: "已删除「\(course.name)」")
            if ok { dismiss() }
        }
    }

    private func toggleTask(_ task: GokeTask) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        if task.done {
            let reopened = TaskLogic.reopen(task, nowMillis: nowMillis)
            let cs = ChangeSet(
                description: "恢复「\(task.title)」",
                source: .MANUAL,
                createdAt: nowMillis,
                changes: [.modify(before: .task(task), after: .task(reopened))]
            )
            Task { _ = await actions.commit(cs, label: "已恢复「\(task.title)」") }
        } else {
            let (finished, next) = TaskLogic.complete(task, nowMillis: nowMillis, now: .now())
            var changes: [Change] = [.modify(before: .task(task), after: .task(finished))]
            if let next { changes.append(.add(after: .task(next))) }
            let cs = ChangeSet(
                description: "完成「\(task.title)」",
                source: .MANUAL,
                createdAt: nowMillis,
                changes: changes
            )
            Task { _ = await actions.commit(cs, label: "已完成「\(task.title)」") }
        }
    }

    private func deleteTask(_ task: GokeTask) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let cs = ChangeSet(
            description: "删除待办「\(task.title)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.remove(before: .task(task))]
        )
        Task { _ = await actions.commit(cs, label: "已删除「\(task.title)」") }
    }
}

// MARK: - Single-Week Exception Editor Sheet

private struct CourseExceptionSheet: View {
    let course: Course
    let semester: Semester?

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var sourceWeek: Int = 1
    @State private var exceptionType: ExceptionType = .RESCHEDULE
    @State private var newWeek: Int = 1
    @State private var newDayOfWeek: Int = 1
    @State private var newStartPeriod: Int = 1
    @State private var newEndPeriod: Int = 2
    @State private var newRoom: String = ""
    @State private var didInit: Bool = false
    @State private var baselineSignature: String?

    private var totalWeeks: Int { max(1, semester?.totalWeeks ?? 20) }
    private var periods: [PeriodTime] { semester?.periods.sorted { $0.index < $1.index } ?? GdutPeriods.default }
    private var selectableSourceWeeks: [Int] {
        course.weeks.isEmpty ? Array(1...totalWeeks) : course.weeks.sorted()
    }

    private var signature: String {
        [
            "\(sourceWeek)",
            "\(exceptionType)",
            "\(newWeek)",
            "\(newDayOfWeek)",
            "\(newStartPeriod)",
            "\(newEndPeriod)",
            newRoom.trimmingCharacters(in: .whitespacesAndNewlines),
        ].joined(separator: "\u{1F}")
    }

    private var isDirty: Bool {
        didInit && baselineSignature != nil && baselineSignature != signature
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("原上课周次") {
                    Picker("原周次", selection: $sourceWeek) {
                        ForEach(selectableSourceWeeks, id: \.self) { w in
                            Text("第 \(w) 周").tag(w)
                        }
                    }
                    .tint(theme.accent)

                    Picker("调停课类型", selection: $exceptionType) {
                        Text("单周调课").tag(ExceptionType.RESCHEDULE)
                        Text("单周停课").tag(ExceptionType.CANCEL)
                    }
                    .tint(theme.accent)
                }

                if exceptionType == .RESCHEDULE {
                    Section("调课目标") {
                        Picker("新周次", selection: $newWeek) {
                            ForEach(1...totalWeeks, id: \.self) { w in
                                Text("第 \(w) 周").tag(w)
                            }
                        }
                        .tint(theme.accent)

                        Picker("星期", selection: $newDayOfWeek) {
                            ForEach(1...7, id: \.self) { d in
                                Text(TodayFormatters.weekdayLabel(d)).tag(d)
                            }
                        }
                        .tint(theme.accent)

                        Picker("开始节次", selection: $newStartPeriod) {
                            ForEach(periods) { p in
                                Text("第 \(p.index) 节 (\(p.start.description))").tag(p.index)
                            }
                        }
                        .monospacedDigit()
                        .tint(theme.accent)
                        .onChange(of: newStartPeriod) { _, nextStart in
                            if newEndPeriod < nextStart {
                                newEndPeriod = nextStart
                            }
                        }

                        Picker("结束节次", selection: $newEndPeriod) {
                            ForEach(periods.filter { $0.index >= newStartPeriod }) { p in
                                Text("第 \(p.index) 节 (\(p.end.description))").tag(p.index)
                            }
                        }
                        .monospacedDigit()
                        .tint(theme.accent)

                        TextField("新教室（留空则沿用原教室）", text: $newRoom)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .gokeKeyboardDoneToolbar()
            .gokeEditorToolbar(
                title: "单周调停课",
                canSave: true,
                isDirty: isDirty,
                onCancel: { dismiss() },
                onSave: { saveException() }
            )
            .onAppear {
                guard !didInit else { return }
                didInit = true
                let defaultWeek = semester.map { SemesterCalendar(semester: $0).currentWeek(today: .today()) } ?? 1
                let matchedWeek = course.weeks.contains(defaultWeek) ? defaultWeek : (course.weeks.sorted().first ?? 1)
                sourceWeek = matchedWeek
                newWeek = matchedWeek
                newDayOfWeek = course.dayOfWeek
                newStartPeriod = course.startPeriod
                newEndPeriod = course.endPeriod
                newRoom = ""
                baselineSignature = signature
            }
        }
    }

    private func saveException() {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let existing = container.liveSnapshot.exceptions.first {
            $0.courseId == course.id && $0.week == sourceWeek
        }
        let trimmedRoom = newRoom.trimmingCharacters(in: .whitespacesAndNewlines)
        let record = CourseException(
            id: existing?.id ?? UUID().uuidString.lowercased(),
            courseId: course.id,
            week: sourceWeek,
            type: exceptionType,
            newWeek: exceptionType == .RESCHEDULE ? newWeek : nil,
            newDayOfWeek: exceptionType == .RESCHEDULE ? newDayOfWeek : nil,
            newStartPeriod: exceptionType == .RESCHEDULE ? newStartPeriod : nil,
            newEndPeriod: exceptionType == .RESCHEDULE ? max(newStartPeriod, newEndPeriod) : nil,
            newRoom: exceptionType == .RESCHEDULE && !trimmedRoom.isEmpty ? trimmedRoom : nil,
            updatedAt: nowMillis
        )
        let change: Change =
            if let existing {
                .modify(before: .courseException(existing), after: .courseException(record))
            } else {
                .add(after: .courseException(record))
            }
        let cs = ChangeSet(
            description: exceptionType == .CANCEL
                ? "第 \(sourceWeek) 周停课「\(course.name)」"
                : "第 \(sourceWeek) 周调课「\(course.name)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [change]
        )
        Task {
            let ok = await actions.commit(cs, label: exceptionType == .CANCEL ? "已设置单周停课" : "已保存单周调课")
            if ok { dismiss() }
        }
    }
}

// MARK: - 2. CourseEditView

/// Native SwiftUI `Form` editor for creating and editing multi-slot `Course` records atomically
/// with live conflict clash detection, interactive week-grid picker, and 8 botanical colors.
struct CourseEditView: View {
    let courseId: String?
    let semesterId: String?
    let initialDayOfWeek: Int?
    let initialStartPeriod: Int?
    let initialEndPeriod: Int?
    let initialWeek: Int?
    let initialTitle: String?
    let initialRoom: String?
    let initialWeeks: Set<Int>?
    let initialKind: EventKind?
    let initialColorIndex: Int?
    let isSheet: Bool

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    private struct SlotDraft: Identifiable, Hashable {
        let id: String
        let base: Course?
        var dayOfWeek: Int
        var startPeriod: Int
        var endPeriod: Int
        var weeks: Set<Int>
        var room: String
        var remindMinutesList: [Int]
        var suppressReminder: Bool = false
        var startTime: String?
        var endTime: String?
    }

    private struct CourseClashItem: Identifiable, Hashable {
        let id: String
        let title: String
        let detail: String
    }

    @State private var didLoad: Bool = false
    @State private var name: String = ""
    @State private var teacher: String = ""
    @State private var colorIndex: Int = 1
    @State private var kind: EventKind = .NORMAL
    @State private var remindPersistent: Bool = false
    @State private var note: String = ""
    @State private var slots: [SlotDraft] = []
    @State private var activeSlotIndex: Int = 0
    @State private var originalSiblings: [Course] = []
    @State private var showDeleteConfirm: Bool = false
    @State private var showDiscardConfirm: Bool = false
    @State private var baselineDraft: DraftSnapshot?
    @FocusState private var isNameFocused: Bool

    init(
        courseId: String? = nil,
        semesterId: String? = nil,
        initialDayOfWeek: Int? = nil,
        initialStartPeriod: Int? = nil,
        initialEndPeriod: Int? = nil,
        initialWeek: Int? = nil,
        initialTitle: String? = nil,
        initialRoom: String? = nil,
        initialWeeks: Set<Int>? = nil,
        initialKind: EventKind? = nil,
        initialColorIndex: Int? = nil,
        isSheet: Bool = false
    ) {
        self.courseId = courseId
        self.semesterId = semesterId
        self.initialDayOfWeek = initialDayOfWeek
        self.initialStartPeriod = initialStartPeriod
        self.initialEndPeriod = initialEndPeriod
        self.initialWeek = initialWeek
        self.initialTitle = initialTitle
        self.initialRoom = initialRoom
        self.initialWeeks = initialWeeks
        self.initialKind = initialKind
        self.initialColorIndex = initialColorIndex
        self.isSheet = isSheet
    }

    private var existingCourse: Course? {
        guard let courseId else { return nil }
        return container.liveSnapshot.courses.first(where: { $0.id == courseId })
    }

    private var targetSemester: Semester? {
        if let existing = existingCourse {
            return container.liveSnapshot.semesters.first(where: { $0.id == existing.semesterId })
                ?? container.liveSnapshot.currentSemester
        }
        if let semesterId {
            return container.liveSnapshot.semesters.first(where: { $0.id == semesterId })
                ?? container.liveSnapshot.currentSemester
        }
        return container.liveSnapshot.currentSemester
    }

    private var periods: [PeriodTime] {
        (targetSemester?.periods ?? GdutPeriods.default).sorted { $0.index < $1.index }
    }

    private var totalWeeks: Int {
        max(1, targetSemester?.totalWeeks ?? 20)
    }

    private var safeActiveSlotIndex: Int {
        guard !slots.isEmpty else { return 0 }
        return min(max(0, activeSlotIndex), slots.count - 1)
    }

    private struct DraftSnapshot: Equatable {
        var name: String
        var teacher: String
        var colorIndex: Int
        var kind: EventKind
        var remindPersistent: Bool
        var note: String
        var slots: [SlotDraft]
    }

    private var currentDraft: DraftSnapshot {
        DraftSnapshot(
            name: name, teacher: teacher, colorIndex: colorIndex,
            kind: kind, remindPersistent: remindPersistent, note: note, slots: slots
        )
    }

    private var invalidWeekSlotNumbers: [Int] {
        slots.enumerated().compactMap { idx, slot in
            slot.weeks.isEmpty ? (idx + 1) : nil
        }
    }

    private var isDirty: Bool {
        guard let baseline = baselineDraft else { return false }
        return baseline != currentDraft
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !slots.isEmpty
            && slots.allSatisfy { !$0.weeks.isEmpty }
    }

    private var conflicts: [CourseClashItem] {
        guard let sem = targetSemester, !slots.isEmpty else { return [] }
        let excludedIds = Set(originalSiblings.map(\.id))
        let otherCourses = container.liveSnapshot.courses.filter {
            $0.semesterId == sem.id && !excludedIds.contains($0.id)
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var results: [CourseClashItem] = []

        for (idx, slot) in slots.enumerated() {
            let slotEnd = max(slot.startPeriod, slot.endPeriod)
            for other in otherCourses {
                guard other.dayOfWeek == slot.dayOfWeek,
                    other.startPeriod <= slotEnd,
                    other.endPeriod >= slot.startPeriod
                else { continue }
                let overlapWeeks = other.weeks.intersection(slot.weeks)
                guard !overlapWeeks.isEmpty else { continue }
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
                let weekText = WeekSets.format(overlapWeeks)
                results.append(
                    CourseClashItem(
                        id: "ext-\(idx)-\(other.id)",
                        title: other.name,
                        detail: "\(TodayFormatters.weekdayLabel(other.dayOfWeek)) \(spanText) · 第 \(weekText) 周"
                    )
                )
            }

            if idx + 1 < slots.count {
                for otherIdx in (idx + 1)..<slots.count {
                    let otherSlot = slots[otherIdx]
                    let otherEnd = max(otherSlot.startPeriod, otherSlot.endPeriod)
                    guard otherSlot.dayOfWeek == slot.dayOfWeek,
                        otherSlot.startPeriod <= slotEnd,
                        otherEnd >= slot.startPeriod
                    else { continue }
                    let overlapWeeks = otherSlot.weeks.intersection(slot.weeks)
                    guard !overlapWeeks.isEmpty else { continue }
                    let weekText = WeekSets.format(overlapWeeks)
                    results.append(
                        CourseClashItem(
                            id: "self-\(idx)-\(otherIdx)",
                            title: "本课程时段 \(idx + 1) 与时段 \(otherIdx + 1) 重叠",
                            detail: "\(TodayFormatters.weekdayLabel(slot.dayOfWeek)) · 第 \(weekText) 周"
                        )
                    )
                }
            }
        }
        return results
    }

    private var navTitle: String {
        existingCourse == nil ? "新建课程" : "编辑课程"
    }

    var body: some View {
        if isSheet {
            NavigationStack {
                editorForm
                    .gokeEditorToolbar(
                        title: navTitle,
                        canSave: canSave,
                        isDirty: isDirty,
                        onCancel: { dismiss() },
                        onSave: { saveCourse() }
                    )
            }
        } else {
            editorForm
                .gokeDetailScreen(title: navTitle)
                .navigationBarBackButtonHidden(isDirty)
                .confirmationDialog("放弃未保存的更改？", isPresented: $showDiscardConfirm, titleVisibility: .visible) {
                    Button("放弃更改", role: .destructive) {
                        dismiss()
                    }
                    Button("继续编辑", role: .cancel) {}
                }
        }
    }

    private var editorForm: some View {
        Form {
            if !invalidWeekSlotNumbers.isEmpty && slots.count > 1 {
                Section {
                    Label(
                        "时段 \(invalidWeekSlotNumbers.map(String.init).joined(separator: "、")) 未选择上课周次，请补充后再保存",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.footnote)
                    .foregroundStyle(theme.error)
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

            Section {
                TextField("课程名称", text: $name)
                    .font(.title3)
                    .focused($isNameFocused)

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
            } header: {
                Text("基本信息")
            } footer: {
                if slots.count > 1 {
                    Text("名称、教师与备注对全部时段生效")
                }
            }

            if !slots.isEmpty {
                let idx = safeActiveSlotIndex
                let currentSlot = slots[idx]

                if slots.count > 1 {
                    Section("上课时段（共 \(slots.count) 个）") {
                        ForEach(Array(slots.enumerated()), id: \.element.id) { sIdx, slot in
                            let isSelected = sIdx == idx
                            let span =
                                slot.startPeriod == slot.endPeriod
                                ? "第\(slot.startPeriod)节"
                                : "第\(slot.startPeriod)–\(slot.endPeriod)节"
                            let weekStr = slot.weeks.isEmpty ? "未选周次" : "第 \(WeekSets.format(slot.weeks)) 周"

                            HStack(spacing: 10) {
                                Button {
                                    activeSlotIndex = sIdx
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(isSelected ? theme.accent : .secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(
                                                "\(TodayFormatters.weekdayLabel(slot.dayOfWeek)) \(span)\(slot.room.isEmpty ? "" : " · \(slot.room)")"
                                            )
                                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                            .foregroundStyle(.primary)
                                            .monospacedDigit()
                                            Text(weekStr)
                                                .font(.caption)
                                                .foregroundStyle(slot.weeks.isEmpty ? theme.error : .secondary)
                                                .monospacedDigit()
                                        }
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button(role: .destructive) {
                                    removeSlot(at: sIdx)
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("删除第 \(sIdx + 1) 个时段")
                            }
                        }
                    }
                }

                Section(slots.count > 1 ? "编辑时段 \(idx + 1)" : "上课时间") {
                    TextField("教室（选填）", text: slotRoomBinding(at: idx))

                    Picker("星期", selection: slotDayBinding(at: idx)) {
                        ForEach(1...7, id: \.self) { dow in
                            Text(TodayFormatters.weekdayLabel(dow)).tag(dow)
                        }
                    }
                    .tint(theme.accent)

                    Picker("开始节次", selection: slotStartPeriodBinding(at: idx)) {
                        ForEach(periods) { p in
                            Text("第 \(p.index) 节 · \(p.start.description)").tag(p.index)
                        }
                    }
                    .monospacedDigit()
                    .tint(theme.accent)

                    Picker("结束节次", selection: slotEndPeriodBinding(at: idx)) {
                        ForEach(periods.filter { $0.index >= currentSlot.startPeriod }) { p in
                            Text("第 \(p.index) 节 · \(p.end.description)").tag(p.index)
                        }
                    }
                    .monospacedDigit()
                    .tint(theme.accent)

                    let currentReminders = slotReminderBinding(at: idx).wrappedValue
                    let isSuppressed = slots[idx].suppressReminder
                    let reminderSummary: String =
                        if isSuppressed {
                            "不提醒"
                        } else if currentReminders.isEmpty {
                            "跟随全局"
                        } else {
                            currentReminders.sorted().map { "课前 \($0) 分钟" }.joined(separator: "、")
                        }
                    LabeledContent("课前提醒") {
                        Menu {
                            Button {
                                guard slots.indices.contains(idx) else { return }
                                slots[idx].suppressReminder = false
                                slotReminderBinding(at: idx).wrappedValue = []
                            } label: {
                                if !isSuppressed && currentReminders.isEmpty {
                                    Label("跟随全局", systemImage: "checkmark")
                                } else {
                                    Text("跟随全局")
                                }
                            }
                            Button {
                                guard slots.indices.contains(idx) else { return }
                                slots[idx].suppressReminder = true
                                slotReminderBinding(at: idx).wrappedValue = []
                            } label: {
                                if isSuppressed {
                                    Label("不提醒", systemImage: "checkmark")
                                } else {
                                    Text("不提醒")
                                }
                            }
                            Divider()
                            ForEach([5, 10, 15, 30, 60], id: \.self) { mins in
                                let isOn = !isSuppressed && currentReminders.contains(mins)
                                Button {
                                    guard slots.indices.contains(idx) else { return }
                                    slots[idx].suppressReminder = false
                                    var next = currentReminders
                                    if isOn {
                                        next.removeAll { $0 == mins }
                                    } else {
                                        next.append(mins)
                                        next.sort()
                                    }
                                    slotReminderBinding(at: idx).wrappedValue = next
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

                    Button {
                        appendSlot()
                    } label: {
                        Label("添加时段", systemImage: "plus.circle")
                    }
                }

                Section {
                    WeekPresetStrip(
                        options: [
                            WeekPresetOption(title: "全选", weeks: WeekSets.all(totalWeeks)),
                            WeekPresetOption(title: "1–16周", weeks: WeekSets.range(1, min(16, totalWeeks))),
                            WeekPresetOption(title: "单周", weeks: WeekSets.odd(totalWeeks)),
                            WeekPresetOption(title: "双周", weeks: WeekSets.even(totalWeeks)),
                        ],
                        selectedWeeks: currentSlot.weeks,
                        onSelect: { next in
                            guard slots.indices.contains(idx) else { return }
                            slots[idx].weeks = next
                        }
                    )

                    WeekRangeTrack(
                        selectedWeeks: currentSlot.weeks,
                        totalWeeks: totalWeeks,
                        currentWeek: targetSemester.map { SemesterCalendar(semester: $0).currentWeek(today: .today()) },
                        onChange: { next in
                            guard slots.indices.contains(idx) else { return }
                            slots[idx].weeks = next
                        }
                    )

                    if !currentSlot.weeks.isEmpty {
                        Button("清空", role: .destructive) {
                            guard slots.indices.contains(idx) else { return }
                            slots[idx].weeks = []
                        }
                        .frame(maxWidth: .infinity)
                    }
                } header: {
                    Text(slots.count > 1 ? "时段 \(idx + 1) 上课周次" : "上课周次")
                } footer: {
                    Text(
                        currentSlot.weeks.isEmpty
                            ? "请至少选 1 周"
                            : "第 \(WeekSets.format(currentSlot.weeks)) 周 · 共 \(currentSlot.weeks.count) 周"
                    )
                    .monospacedDigit()
                    .foregroundStyle(currentSlot.weeks.isEmpty ? theme.error : .secondary)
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

            Section("备注") {
                TextField("备注（选填）", text: $note, axis: .vertical)
                    .lineLimit(3...6)
            }

            if existingCourse != nil {
                Section {
                    Button("删除课程", role: .destructive) {
                        showDeleteConfirm = true
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .gokeKeyboardDoneToolbar()
        .toolbar {
            if !isSheet {
                if isDirty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("取消") {
                            showDiscardConfirm = true
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        saveCourse()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                }
            }
        }
        .confirmationDialog(
            originalSiblings.count > 1
                ? "删除整门课程（共 \(originalSiblings.count) 个时段）？"
                : "删除此课程？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button(
                originalSiblings.count > 1 ? "删除全部 \(originalSiblings.count) 个时段" : "移入回收站",
                role: .destructive
            ) {
                deleteCourse()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(
                originalSiblings.count > 1
                    ? "将同时移除该课程的全部 \(originalSiblings.count) 个上课时段及调停课记录，可在回收站恢复。"
                    : "可在回收站恢复"
            )
        }
        .onAppear {
            loadInitialState()
        }
        .task {
            guard existingCourse == nil else { return }
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled {
                isNameFocused = true
            }
        }
    }

    private func slotRoomBinding(at index: Int) -> Binding<String> {
        Binding(
            get: { index < slots.count ? slots[index].room : "" },
            set: { if index < slots.count { slots[index].room = $0 } }
        )
    }

    private func slotDayBinding(at index: Int) -> Binding<Int> {
        Binding(
            get: { index < slots.count ? slots[index].dayOfWeek : 1 },
            set: { if index < slots.count { slots[index].dayOfWeek = $0 } }
        )
    }

    private func slotStartPeriodBinding(at index: Int) -> Binding<Int> {
        Binding(
            get: { index < slots.count ? slots[index].startPeriod : 1 },
            set: { nextStart in
                guard index < slots.count else { return }
                slots[index].startPeriod = nextStart
                if slots[index].endPeriod < nextStart {
                    slots[index].endPeriod = nextStart
                }
            }
        )
    }

    private func slotEndPeriodBinding(at index: Int) -> Binding<Int> {
        Binding(
            get: { index < slots.count ? slots[index].endPeriod : 2 },
            set: { if index < slots.count { slots[index].endPeriod = max(slots[index].startPeriod, $0) } }
        )
    }

    private func slotReminderBinding(at index: Int) -> Binding<[Int]> {
        Binding(
            get: { index < slots.count ? slots[index].remindMinutesList : [] },
            set: { if index < slots.count { slots[index].remindMinutesList = $0 } }
        )
    }

    private func appendSlot() {
        let maxP = periods.last?.index ?? 12
        let baseSlot = slots.indices.contains(safeActiveSlotIndex) ? slots[safeActiveSlotIndex] : nil
        let usedDays = Set(slots.map(\.dayOfWeek))
        let nextDay = (1...7).first(where: { !usedDays.contains($0) }) ?? (((baseSlot?.dayOfWeek ?? 1) % 7) + 1)
        let sp = min(maxP, max(1, baseSlot?.startPeriod ?? 1))
        let ep = min(maxP, max(sp, baseSlot?.endPeriod ?? min(sp + 1, maxP)))
        let newDraft = SlotDraft(
            id: UUID().uuidString.lowercased(),
            base: nil,
            dayOfWeek: nextDay,
            startPeriod: sp,
            endPeriod: ep,
            weeks: baseSlot?.weeks ?? WeekSets.range(1, min(16, totalWeeks)),
            room: baseSlot?.room ?? "",
            remindMinutesList: baseSlot?.remindMinutesList ?? [],
            startTime: nil,
            endTime: nil
        )
        slots.append(newDraft)
        activeSlotIndex = slots.count - 1
    }

    private func removeSlot(at index: Int) {
        guard slots.count > 1, slots.indices.contains(index) else { return }
        slots.remove(at: index)
        activeSlotIndex = min(activeSlotIndex, max(0, slots.count - 1))
    }

    private func loadInitialState() {
        guard !didLoad else { return }
        didLoad = true

        if let existing = existingCourse {
            let siblings = container.liveSnapshot.courses
                .filter { $0.semesterId == existing.semesterId && $0.name == existing.name }
                .sorted { lhs, rhs in
                    let lw = lhs.weeks.min() ?? 99
                    let rw = rhs.weeks.min() ?? 99
                    if lw != rw { return lw < rw }
                    if lhs.dayOfWeek != rhs.dayOfWeek { return lhs.dayOfWeek < rhs.dayOfWeek }
                    return lhs.startPeriod < rhs.startPeriod
                }
            let effectiveSiblings = siblings.isEmpty ? [existing] : siblings
            originalSiblings = effectiveSiblings
            name = existing.name
            teacher = existing.teacher
            colorIndex = existing.colorIndex
            kind = existing.kind
            remindPersistent = existing.remindPersistent
            note = existing.note
            slots = effectiveSiblings.map { c in
                SlotDraft(
                    id: c.id,
                    base: c,
                    dayOfWeek: c.dayOfWeek,
                    startPeriod: c.startPeriod,
                    endPeriod: c.endPeriod,
                    weeks: c.weeks,
                    room: c.room,
                    remindMinutesList: c.effectiveRemindMinutes,
                    suppressReminder: c.effectiveRemindMinutes.isEmpty && c.remindMinutes == 0,
                    startTime: c.startTime,
                    endTime: c.endTime
                )
            }
            activeSlotIndex = effectiveSiblings.firstIndex(where: { $0.id == existing.id }) ?? 0
        } else {
            let maxP = periods.last?.index ?? 12
            let dow = min(7, max(1, initialDayOfWeek ?? LocalDate.today().dayOfWeek))
            let sp = min(maxP, max(1, initialStartPeriod ?? 1))
            let ep = min(maxP, max(sp, initialEndPeriod ?? min(sp + 1, maxP)))
            var defaultWeeks = WeekSets.range(1, min(16, totalWeeks))
            if let initialWeek, initialWeek >= 1, initialWeek <= totalWeeks {
                defaultWeeks.insert(initialWeek)
            }
            let resolvedWeeks: Set<Int>
            if let initialWeeks {
                let filtered = Set(initialWeeks.filter { $0 >= 1 && $0 <= totalWeeks })
                resolvedWeeks = filtered.isEmpty ? defaultWeeks : filtered
            } else {
                resolvedWeeks = defaultWeeks
            }
            name = initialTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let resolvedKind = initialKind ?? .NORMAL
            kind = resolvedKind
            remindPersistent = resolvedKind == .EXAM
            let colorCount = max(1, theme.courseColors.count)
            if let initialColorIndex {
                colorIndex = ((initialColorIndex % colorCount) + colorCount) % colorCount
            } else {
                colorIndex = container.liveSnapshot.courses.count % colorCount
            }
            slots = [
                SlotDraft(
                    id: UUID().uuidString.lowercased(),
                    base: nil,
                    dayOfWeek: dow,
                    startPeriod: sp,
                    endPeriod: ep,
                    weeks: resolvedWeeks,
                    room: initialRoom?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                    remindMinutesList: [],
                    startTime: nil,
                    endTime: nil
                )
            ]
            activeSlotIndex = 0
        }
        baselineDraft = currentDraft
    }

    private func saveCourse() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !slots.isEmpty, slots.allSatisfy({ !$0.weeks.isEmpty }) else { return }

        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var changes: [Change] = []

        let resolvedSemesterId: String
        if let sem = targetSemester {
            resolvedSemesterId = sem.id
        } else {
            let createdSem = Semester(
                name: "默认学期",
                week1Monday: LocalDate.today().startOfWeekMonday,
                totalWeeks: 20,
                periods: GdutPeriods.default,
                isCurrent: true,
                updatedAt: nowMillis
            )
            changes.append(.add(after: .semester(createdSem)))
            resolvedSemesterId = createdSem.id
        }

        let trimmedTeacher = teacher.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectivePersistent = kind == .EXAM ? remindPersistent : false

        let retainedIds = Set(slots.compactMap { $0.base?.id })
        let removedIds = Set(originalSiblings.filter { !retainedIds.contains($0.id) }.map(\.id))
        for removed in originalSiblings where removedIds.contains(removed.id) {
            changes.append(.remove(before: .course(removed)))
        }
        for ex in container.liveSnapshot.exceptions where removedIds.contains(ex.courseId) {
            changes.append(.remove(before: .courseException(ex)))
        }

        for draft in slots {
            let trimmedRoom = draft.room.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedEnd = max(draft.startPeriod, draft.endPeriod)
            let normalizedReminds = draft.suppressReminder ? [] : Reminders.normalize(draft.remindMinutesList)
            let savedRemindMinutes: Int? = draft.suppressReminder ? 0 : normalizedReminds.first

            if let base = draft.base {
                var updated = base
                updated.name = trimmedName
                updated.teacher = trimmedTeacher
                updated.room = trimmedRoom
                updated.dayOfWeek = draft.dayOfWeek
                updated.startPeriod = draft.startPeriod
                updated.endPeriod = resolvedEnd
                updated.weeks = draft.weeks
                updated.colorIndex = colorIndex
                updated.remindMinutes = savedRemindMinutes
                updated.remindMinutesList = normalizedReminds
                updated.kind = kind
                updated.remindPersistent = effectivePersistent
                updated.startTime = draft.startTime
                updated.endTime = draft.endTime
                updated.note = trimmedNote
                if base.source == .IMPORT && JxfwSyncMapper.hasAcademicFieldDiff(before: base, after: updated) {
                    updated.userModified = true
                }
                updated.updatedAt = nowMillis
                changes.append(.modify(before: .course(base), after: .course(updated)))
            } else {
                let created = Course(
                    id: draft.id,
                    semesterId: resolvedSemesterId,
                    name: trimmedName,
                    teacher: trimmedTeacher,
                    room: trimmedRoom,
                    dayOfWeek: draft.dayOfWeek,
                    startPeriod: draft.startPeriod,
                    endPeriod: resolvedEnd,
                    weeks: draft.weeks,
                    colorIndex: colorIndex,
                    remindMinutes: savedRemindMinutes,
                    note: trimmedNote,
                    source: .MANUAL,
                    updatedAt: nowMillis,
                    remindMinutesList: normalizedReminds,
                    kind: kind,
                    remindPersistent: effectivePersistent,
                    startTime: draft.startTime,
                    endTime: draft.endTime
                )
                changes.append(.add(after: .course(created)))
            }
        }

        let toastLabel = existingCourse != nil ? "已更新「\(trimmedName)」" : "已添加「\(trimmedName)」"
        let cs = ChangeSet(
            description: toastLabel,
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: toastLabel)
            if ok { dismiss() }
        }
    }

    private func deleteCourse() {
        let targets = originalSiblings.isEmpty ? (existingCourse.map { [$0] } ?? []) : originalSiblings
        guard !targets.isEmpty else { return }
        let title = targets[0].name
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let targetIds = Set(targets.map(\.id))
        var changes: [Change] = targets.map { .remove(before: .course($0)) }
        for ex in container.liveSnapshot.exceptions where targetIds.contains(ex.courseId) {
            changes.append(.remove(before: .courseException(ex)))
        }
        let cs = ChangeSet(
            description: "删除课程「\(title)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: "已删除「\(title)」")
            if ok { dismiss() }
        }
    }
}

// MARK: - 3. EditTimetableView (Semester & Timetable Manager)

/// Native iOS HIG `List(.insetGrouped)` manager for semesters and courses with `.searchable`,
/// `NavigationLink` course navigation, swipe actions, and timetable tools.
struct EditTimetableView: View {
    let semesterId: String?

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    private enum EditTimetableActiveSheet: Identifiable {
        case createSemester
        case editSemester(Semester)
        case copySemester(Semester)

        var id: String {
            switch self {
            case .createSemester: "create"
            case .editSemester(let sem): "edit:\(sem.id)"
            case .copySemester(let sem): "copy:\(sem.id)"
            }
        }
    }

    @State private var searchText: String = ""
    @State private var activeSheet: EditTimetableActiveSheet?
    @State private var semesterToDelete: Semester?
    @State private var courseToDelete: Course?
    @State private var courseGroupToDelete: CourseGroup?
    @State private var jxfwAccount: String = ""
    @State private var expandedGroupIds: Set<String> = []

    private struct CourseGroup: Identifiable {
        var id: String { name }
        let name: String
        let courses: [Course]
        var primary: Course { courses[0] }
    }

    init(semesterId: String? = nil) {
        self.semesterId = semesterId
    }

    private var live: AppSnapshot { container.liveSnapshot }

    private var targetSemester: Semester? {
        if let semesterId {
            return live.semesters.first(where: { $0.id == semesterId && $0.deletedAt == nil })
        }
        return live.currentSemester
    }

    private var isEditingNonPrimary: Bool {
        guard let target = targetSemester else { return false }
        return target.isReference || target.id != live.currentSemester?.id
    }

    private var courseSectionTitle: String {
        if isEditingNonPrimary, let target = targetSemester {
            return "\(target.name) 课程（\(groupedCurrentSemesterCourses.count) 门）"
        }
        return "当前学期课程（\(groupedCurrentSemesterCourses.count) 门）"
    }

    private var semesters: [Semester] {
        live.semesters.sorted { lhs, rhs in
            if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
            return lhs.week1Monday > rhs.week1Monday
        }
    }

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredSemesters: [Semester] {
        guard !trimmedQuery.isEmpty else { return semesters }
        return semesters.filter { $0.name.localizedCaseInsensitiveContains(trimmedQuery) }
    }

    private var currentSemesterCourses: [Course] {
        guard let target = targetSemester else { return [] }
        let base = live.courses
            .filter { $0.semesterId == target.id }
            .sorted { lhs, rhs in
                if lhs.dayOfWeek != rhs.dayOfWeek { return lhs.dayOfWeek < rhs.dayOfWeek }
                if lhs.startPeriod != rhs.startPeriod { return lhs.startPeriod < rhs.startPeriod }
                return lhs.name < rhs.name
            }
        guard !trimmedQuery.isEmpty else { return base }
        return base.filter {
            $0.name.localizedCaseInsensitiveContains(trimmedQuery)
                || $0.room.localizedCaseInsensitiveContains(trimmedQuery)
                || $0.teacher.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private var groupedCurrentSemesterCourses: [CourseGroup] {
        var order: [String] = []
        var buckets: [String: [Course]] = [:]
        for course in currentSemesterCourses {
            if buckets[course.name] == nil {
                order.append(course.name)
            }
            buckets[course.name, default: []].append(course)
        }
        return order.compactMap { name in
            guard let list = buckets[name], !list.isEmpty else { return nil }
            return CourseGroup(name: name, courses: list)
        }
    }

    var body: some View {
        Form {
            Group {
                if isEditingNonPrimary, let target = targetSemester {
                    Section {
                        targetSemesterBanner(target)
                    }
                }

                if trimmedQuery.isEmpty {
                    Section {
                        jxfwSyncCard
                    }
                }

                if !semesters.isEmpty {
                    if !filteredSemesters.isEmpty {
                        Section("全部学期") {
                            ForEach(filteredSemesters) { sem in
                                semesterRow(sem)
                            }
                        }
                    }

                    if trimmedQuery.isEmpty, let target = targetSemester {
                        Section("作息与节次") {
                            NavigationLink(value: GokeRoute.periods(semesterId: target.id)) {
                                LabeledContent {
                                    Text("\(target.periods.count) 节")
                                        .monospacedDigit()
                                } label: {
                                    Label("节次时间", systemImage: "clock")
                                }
                            }
                        }
                    }

                    if !groupedCurrentSemesterCourses.isEmpty {
                        Section(courseSectionTitle) {
                            ForEach(groupedCurrentSemesterCourses) { group in
                                courseGroupRow(group)
                            }
                        }
                    } else if trimmedQuery.isEmpty, let target = targetSemester {
                        Section(isEditingNonPrimary ? "\(target.name) 课程" : "当前学期课程") {
                            Button {
                                router.present(.courseEdit(semesterId: target.id))
                            } label: {
                                Label("添加第一门课程", systemImage: "plus.circle")
                            }
                        }
                    }

                    if trimmedQuery.isEmpty, let target = targetSemester {
                        Section("工具") {
                            Button {
                                router.present(.timetableExport)
                            } label: {
                                Label("导出与分享", systemImage: "square.and.arrow.up")
                            }

                            Button {
                                router.push(.importFile())
                            } label: {
                                Label("导入文件", systemImage: "doc.badge.plus")
                            }

                            Button {
                                router.push(.shareImport())
                            } label: {
                                Label("通过分享链接/口令导入", systemImage: "link.badge.plus")
                            }

                            Button {
                                activeSheet = .copySemester(target)
                            } label: {
                                Label("复制到下学期", systemImage: "doc.on.doc")
                            }
                        }
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .searchable(text: $searchText, prompt: "搜索学期、课程、教室或教师")
        .overlay {
            if semesters.isEmpty {
                ContentUnavailableView {
                    Label("暂无学期课表", systemImage: "books.vertical")
                } description: {
                    Text("新建一个学期，或直接从广工教务导入")
                } actions: {
                    Button("新建学期") { activeSheet = .createSemester }
                        .buttonStyle(.borderedProminent)
                    Button("广工教务导入") { router.push(.jxfw()) }
                        .buttonStyle(.bordered)
                }
            } else if !trimmedQuery.isEmpty && filteredSemesters.isEmpty && groupedCurrentSemesterCourses.isEmpty {
                ContentUnavailableView(
                    "未找到「\(searchText)」",
                    systemImage: "magnifyingglass",
                    description: Text("试试搜索其他学期、课程、教室或教师")
                )
            }
        }
        .gokeDetailScreen(title: "课表与学期")
        .toolbar {
            GokeAddToolbarMenu(
                label: "添加",
                accessibilityLabel: "新建学期或添加课程"
            ) {
                Button("新建学期", systemImage: "calendar.badge.plus") {
                    activeSheet = .createSemester
                }
                if let target = targetSemester {
                    Button("添加课程", systemImage: "plus.square") {
                        router.present(.courseEdit(semesterId: target.id))
                    }
                }
            }
        }
        .onAppear {
            if semesterId != nil && targetSemester == nil {
                dismiss()
            }
        }
        .onChange(of: targetSemester == nil) { _, isMissing in
            if semesterId != nil && isMissing {
                dismiss()
            }
        }
        .task {
            if let acc = try? await KeychainStore.shared.get(.jxfwAccount) {
                jxfwAccount = acc
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .createSemester:
                SemesterFormSheet(semester: nil)
                    .gokeSheet(detents: Set([.medium, .large]))
            case .editSemester(let sem):
                SemesterFormSheet(semester: sem)
                    .gokeSheet(detents: Set([.medium, .large]))
            case .copySemester(let sem):
                CopySemesterSheet(
                    source: sem,
                    courses: live.courses.filter { $0.semesterId == sem.id }
                )
                .gokeSheet(detents: Set([.medium]))
            }
        }
        .confirmationDialog(
            "删除学期「\(semesterToDelete?.name ?? "")」？",
            isPresented: Binding(
                get: { semesterToDelete != nil },
                set: { if !$0 { semesterToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("移入回收站", role: .destructive) {
                if let target = semesterToDelete {
                    deleteSemester(target)
                }
                semesterToDelete = nil
            }
            Button("取消", role: .cancel) {
                semesterToDelete = nil
            }
        } message: {
            Text("该学期及其下所有课程与调课记录会一并移入回收站，可随时撤销或恢复。")
        }
        .confirmationDialog(
            "删除课程时段「\(courseToDelete?.name ?? "")」？",
            isPresented: Binding(
                get: { courseToDelete != nil },
                set: { if !$0 { courseToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("移入回收站", role: .destructive) {
                if let target = courseToDelete {
                    deleteCourse(target)
                }
                courseToDelete = nil
            }
            Button("取消", role: .cancel) {
                courseToDelete = nil
            }
        } message: {
            Text("将同时移除该时段关联的调停课记录，可在回收站恢复。")
        }
        .confirmationDialog(
            "删除整门课程「\(courseGroupToDelete?.name ?? "")」（共 \(courseGroupToDelete?.courses.count ?? 0) 个时段）？",
            isPresented: Binding(
                get: { courseGroupToDelete != nil },
                set: { if !$0 { courseGroupToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除全部时段", role: .destructive) {
                if let target = courseGroupToDelete {
                    deleteCourseGroup(target)
                }
                courseGroupToDelete = nil
            }
            Button("取消", role: .cancel) {
                courseGroupToDelete = nil
            }
        } message: {
            Text("将同时移除该课程所有时段及关联调停课记录，可在回收站恢复。")
        }
    }

    private func targetSemesterBanner(_ sem: Semester) -> some View {
        HStack(spacing: GokeSpacing.sm) {
            Text(sem.isReference ? "参考课表" : "往期课表")
                .font(.caption.weight(.semibold))
                .foregroundStyle(sem.isReference ? theme.accent : theme.muted)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    (sem.isReference ? theme.accent : theme.muted).opacity(0.14),
                    in: Capsule()
                )
            Text(sem.name)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }

    private var jxfwSyncCard: some View {
        Button {
            router.push(.jxfw())
        } label: {
            HStack(spacing: GokeSpacing.md) {
                Image(systemName: "graduationcap.circle.fill")
                    .font(.largeTitle)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(theme.accent)

                VStack(alignment: .leading, spacing: 2) {
                    Text("广工教务")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    if let current = live.currentSemester {
                        let curWeek = SemesterCalendar(semester: current).currentWeek(today: .today())
                        Text(
                            jxfwAccount.isEmpty
                                ? "\(current.name) · 第 \(curWeek) 周"
                                : "学号 \(jxfwAccount) · \(current.name)"
                        )
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    } else {
                        Text(jxfwAccount.isEmpty ? "导入课表与考试" : "学号 \(jxfwAccount)")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
        .tint(.primary)
    }

    private func semesterRow(_ sem: Semester) -> some View {
        let courseCount = Set(live.courses.filter { $0.semesterId == sem.id }.map(\.name)).count
        return HStack(spacing: GokeSpacing.sm) {
            Button {
                activeSheet = .editSemester(sem)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: GokeSpacing.xs) {
                        Text(sem.name)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if sem.isReference {
                            Text("参考")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.muted)
                        } else if sem.isCurrent {
                            Text("主课表")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.accent)
                        }
                    }

                    Text("第 1 周起 \(sem.week1Monday.description) · 共 \(sem.totalWeeks) 周 · \(courseCount) 门课")
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            if !sem.isCurrent && !sem.isReference {
                Button("设为主课表") {
                    setCurrentSemester(sem)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }

            Menu {
                if !sem.isCurrent && !sem.isReference {
                    Button("设为主课表", systemImage: "checkmark.circle") {
                        setCurrentSemester(sem)
                    }
                }
                if sem.isReference {
                    Button("转为个人课表", systemImage: "person.crop.circle") {
                        convertReferenceToPersonal(sem)
                    }
                }
                Button("编辑学期", systemImage: "pencil") {
                    activeSheet = .editSemester(sem)
                }
                Button("节次时间设置", systemImage: "clock") {
                    router.push(.periods(semesterId: sem.id))
                }
                if semesters.count > 1 {
                    Divider()
                    Button("删除学期", systemImage: "trash", role: .destructive) {
                        semesterToDelete = sem
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多学期操作")
        }
        .contextMenu {
            if !sem.isCurrent && !sem.isReference {
                Button("设为主课表", systemImage: "checkmark.circle") {
                    setCurrentSemester(sem)
                }
            }
            if sem.isReference {
                Button("转为个人课表", systemImage: "person.crop.circle") {
                    convertReferenceToPersonal(sem)
                }
            }
            Button("编辑学期", systemImage: "pencil") {
                activeSheet = .editSemester(sem)
            }
            Button("节次时间设置", systemImage: "clock") {
                router.push(.periods(semesterId: sem.id))
            }
            if semesters.count > 1 {
                Divider()
                Button("删除学期", systemImage: "trash", role: .destructive) {
                    semesterToDelete = sem
                }
            }
        }
    }

    @ViewBuilder
    private func courseGroupRow(_ group: CourseGroup) -> some View {
        if group.courses.count == 1, let single = group.courses.first {
            courseRow(single)
        } else {
            let primary = group.primary
            let pair = theme.courseColor(index: primary.colorIndex)
            let isExpanded = expandedGroupIds.contains(group.id)
            let slotSummaries = group.courses.map { c in
                let pText = c.startPeriod == c.endPeriod ? "第\(c.startPeriod)节" : "第\(c.startPeriod)–\(c.endPeriod)节"
                return "\(TodayFormatters.weekdayLabel(c.dayOfWeek)) \(pText)"
            }
            let teachers = Array(Set(group.courses.map(\.teacher).filter { !$0.isEmpty })).sorted()
            let subtitle = ([slotSummaries.joined(separator: "、")] + teachers).joined(separator: " · ")

            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                        if isExpanded {
                            expandedGroupIds.remove(group.id)
                        } else {
                            expandedGroupIds.insert(group.id)
                        }
                    }
                } label: {
                    HStack(spacing: GokeSpacing.sm) {
                        Image(systemName: "circle.fill")
                            .font(GokeTypography.caption)
                            .foregroundStyle(pair.foreground)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(group.name)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text("\(group.courses.count) 时段")
                                    .font(.caption.weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(pair.foreground)
                            }
                            Text(subtitle)
                                .font(.footnote)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: GokeSpacing.xs)

                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isExpanded ? 0 : -90))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("删除整门课程", systemImage: "trash", role: .destructive) {
                        courseGroupToDelete = group
                    }
                }

                if isExpanded {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(group.courses) { course in
                            courseRow(course)
                                .padding(.leading, 14)
                        }
                    }
                    .transition(simplifyMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                }
            }
            .clipped()
        }
    }

    private func courseRow(_ course: Course) -> some View {
        let pair = theme.courseColor(index: course.colorIndex)
        let periodText =
            course.startPeriod == course.endPeriod
            ? "第\(course.startPeriod)节"
            : "第\(course.startPeriod)–\(course.endPeriod)节"
        var metaParts = ["\(TodayFormatters.weekdayLabel(course.dayOfWeek)) \(periodText)"]
        let foldedRoom = TodayFormatters.smartFoldRoom(course.room)
        if !foldedRoom.isEmpty {
            metaParts.append(foldedRoom)
        }
        if !course.teacher.isEmpty {
            metaParts.append(course.teacher)
        }

        return NavigationLink(value: GokeRoute.courseDetail(courseId: course.id)) {
            HStack(spacing: GokeSpacing.sm) {
                Image(systemName: "circle.fill")
                    .font(GokeTypography.caption)
                    .foregroundStyle(pair.foreground)

                VStack(alignment: .leading, spacing: 2) {
                    Text(course.name)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(metaParts.joined(separator: " · "))
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .contextMenu {
            Button("编辑课程", systemImage: "pencil") {
                router.push(.courseEdit(courseId: course.id))
            }
            Divider()
            Button("删除", systemImage: "trash", role: .destructive) {
                courseToDelete = course
            }
        }
    }

    private func setCurrentSemester(_ target: Semester) {
        guard !target.isReference else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var changes: [Change] = []
        for sem in semesters {
            let shouldBeCurrent = sem.id == target.id
            if sem.isCurrent != shouldBeCurrent {
                var updated = sem
                updated.isCurrent = shouldBeCurrent
                updated.updatedAt = nowMillis
                changes.append(.modify(before: .semester(sem), after: .semester(updated)))
            }
        }
        guard !changes.isEmpty else { return }
        let cs = ChangeSet(
            description: "切换当前学期为「\(target.name)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task { _ = await actions.commit(cs, label: "已设「\(target.name)」为主课表") }
    }

    private func convertReferenceToPersonal(_ target: Semester) {
        guard target.isReference else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var updated = target
        updated.isReference = false
        updated.updatedAt = nowMillis
        let cs = ChangeSet(
            description: "将参考课表「\(target.name)」转为个人课表",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.modify(before: .semester(target), after: .semester(updated))]
        )
        Task { _ = await actions.commit(cs, label: "已将「\(target.name)」转为个人课表") }
    }

    private func deleteSemester(_ target: Semester) {
        Task { _ = await actions.deleteSemester(target) }
    }

    private func deleteCourse(_ course: Course) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var changes: [Change] = [.remove(before: .course(course))]
        for ex in container.liveSnapshot.exceptions where ex.courseId == course.id {
            changes.append(.remove(before: .courseException(ex)))
        }
        let cs = ChangeSet(
            description: "删除课程「\(course.name)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task { _ = await actions.commit(cs, label: "已删除「\(course.name)」") }
    }

    private func deleteCourseGroup(_ group: CourseGroup) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let targetIds = Set(group.courses.map(\.id))
        var changes: [Change] = group.courses.map { .remove(before: .course($0)) }
        for ex in container.liveSnapshot.exceptions where targetIds.contains(ex.courseId) {
            changes.append(.remove(before: .courseException(ex)))
        }
        let cs = ChangeSet(
            description: "删除课程「\(group.name)」共 \(group.courses.count) 个时段",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task { _ = await actions.commit(cs, label: "已删除「\(group.name)」") }
    }
}

private struct CopySemesterSheet: View {
    let source: Semester
    let courses: [Course]

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var week1Date: Date = Date()
    @State private var totalWeeks: Int = 20
    @State private var copyCourses: Bool = true
    @State private var didInit: Bool = false
    @State private var baselineSignature: String?

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var signature: String {
        let day = LocalDateTime.fromDate(week1Date).date
        return [
            name.trimmingCharacters(in: .whitespacesAndNewlines),
            "\(day.year)-\(day.month)-\(day.day)",
            "\(totalWeeks)",
            "\(copyCourses)",
        ].joined(separator: "\u{1F}")
    }

    private var isDirty: Bool {
        didInit && baselineSignature != nil && baselineSignature != signature
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("新学期信息") {
                    LabeledContent("名称") {
                        TextField("新学期名称", text: $name)
                            .multilineTextAlignment(.trailing)
                    }

                    DatePicker("第 1 周周一", selection: $week1Date, displayedComponents: [.date])
                        .tint(theme.accent)

                    Stepper(value: $totalWeeks, in: 1...30) {
                        LabeledContent("总周数") {
                            Text("\(totalWeeks) 周").monospacedDigit()
                        }
                    }
                }

                Section {
                    Toggle("同时复制 \(courses.count) 条排课记录", isOn: $copyCourses)
                        .monospacedDigit()
                        .tint(theme.accent)
                } footer: {
                    Text("保留原有作息时间并设为当前")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .gokeEditorToolbar(
                title: "复制到下学期",
                canSave: canSave,
                isDirty: isDirty,
                saveLabel: "创建",
                onCancel: { dismiss() },
                onSave: { performCopy() }
            )
            .onAppear {
                guard !didInit else { return }
                didInit = true
                name = "\(source.name)（下学期）"
                let suggestedMonday = source.week1Monday.addingWeeks(source.totalWeeks + 8)
                week1Date = suggestedMonday.atStartOfDay().toDate()
                totalWeeks = source.totalWeeks
                baselineSignature = signature
            }
        }
    }

    private func performCopy() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let monday = LocalDateTime.fromDate(week1Date).date.startOfWeekMonday

        var changes: [Change] = []
        for existing in container.liveSnapshot.semesters where existing.isCurrent {
            var demoted = existing
            demoted.isCurrent = false
            demoted.updatedAt = nowMillis
            changes.append(.modify(before: .semester(existing), after: .semester(demoted)))
        }

        let newSem = Semester(
            name: trimmed,
            week1Monday: monday,
            totalWeeks: totalWeeks,
            periods: source.periods,
            isCurrent: true,
            updatedAt: nowMillis
        )
        changes.append(.add(after: .semester(newSem)))

        if copyCourses {
            for c in courses where !c.isExam {
                var cloned = c
                cloned.id = UUID().uuidString.lowercased()
                cloned.semesterId = newSem.id
                cloned.source = .MANUAL
                cloned.updatedAt = nowMillis
                cloned.deletedAt = nil
                changes.append(.add(after: .course(cloned)))
            }
        }

        let label = "已复制到新学期「\(trimmed)」"
        let cs = ChangeSet(
            description: label,
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: label)
            if ok { dismiss() }
        }
    }
}

struct SemesterFormSheet: View {
    let semester: Semester?
    let defaultIsReference: Bool
    let onSaved: ((Semester) -> Void)?

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var week1Date: Date = GdutPeriods.week1Monday.atStartOfDay().toDate()
    @State private var totalWeeks: Int = 20
    @State private var makeCurrent: Bool = true
    @State private var isReference: Bool = false
    @State private var accentColorIndex: Int?
    @State private var showWeekendOverride: Bool?
    @State private var didInit: Bool = false
    @State private var baselineSignature: String?

    init(
        semester: Semester?,
        defaultIsReference: Bool = false,
        onSaved: ((Semester) -> Void)? = nil
    ) {
        self.semester = semester
        self.defaultIsReference = defaultIsReference
        self.onSaved = onSaved
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var signature: String {
        let day = LocalDateTime.fromDate(week1Date).date
        return [
            name.trimmingCharacters(in: .whitespacesAndNewlines),
            "\(day.year)-\(day.month)-\(day.day)",
            "\(totalWeeks)",
            "\(makeCurrent)",
            "\(isReference)",
            accentColorIndex.map(String.init) ?? "nil",
            showWeekendOverride.map(String.init) ?? "nil",
        ].joined(separator: "\u{1F}")
    }

    private var isDirty: Bool {
        didInit && baselineSignature != nil && baselineSignature != signature
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("课表信息") {
                    LabeledContent("名称") {
                        TextField("课表名称", text: $name)
                            .multilineTextAlignment(.trailing)
                    }

                    DatePicker("第 1 周周一", selection: $week1Date, displayedComponents: [.date])
                        .tint(theme.accent)

                    Stepper(value: $totalWeeks, in: 1...30) {
                        LabeledContent("总周数") {
                            Text("\(totalWeeks) 周").monospacedDigit()
                        }
                    }
                }

                Section {
                    Toggle("标记为参考课表", isOn: $isReference)
                        .tint(theme.accent)
                        .disabled(semester?.isCurrent == true && semester?.isReference == false)
                        .onChange(of: isReference) { _, newValue in
                            if newValue {
                                makeCurrent = false
                            }
                        }

                    if semester == nil && !isReference {
                        Toggle("创建后设为主课表", isOn: $makeCurrent)
                            .tint(theme.accent)
                    }
                } footer: {
                    if semester?.isCurrent == true && semester?.isReference == false {
                        Text("当前主课表不可直接标记为参考课表，请先将其他个人课表设为主课表。")
                    } else {
                        Text("参考课表（如室友、伴侣或备选方案）仅用于对照查看，不会影响今日课表、提醒、小组件或教务同步。")
                    }
                }

                Section("显示偏好") {
                    Picker(
                        "周末列显示",
                        selection: Binding(
                            get: {
                                switch showWeekendOverride {
                                case nil: 0
                                case true: 1
                                case false: 2
                                }
                            },
                            set: { value in
                                switch value {
                                case 1: showWeekendOverride = true
                                case 2: showWeekendOverride = false
                                default: showWeekendOverride = nil
                                }
                            }
                        )
                    ) {
                        Text("跟随全局设置").tag(0)
                        Text("始终显示周末").tag(1)
                        Text("隐藏周末列").tag(2)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("标识色")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            Button {
                                accentColorIndex = nil
                            } label: {
                                Circle()
                                    .strokeBorder(theme.outline, lineWidth: 1.5)
                                    .background(Circle().fill(theme.surfaceHigh))
                                    .overlay {
                                        if accentColorIndex == nil {
                                            Image(systemName: "checkmark")
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(theme.ink)
                                        }
                                    }
                                    .frame(width: 26, height: 26)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("默认标识色")

                            ForEach(0..<8, id: \.self) { idx in
                                let pair = theme.courseColor(index: idx)
                                Button {
                                    accentColorIndex = idx
                                } label: {
                                    Circle()
                                        .fill(pair.foreground)
                                        .overlay {
                                            if accentColorIndex == idx {
                                                Image(systemName: "checkmark")
                                                    .font(.caption2.weight(.bold))
                                                    .foregroundStyle(theme.onAccent)
                                            }
                                        }
                                        .frame(width: 26, height: 26)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("标识色 \(idx + 1)")
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .gokeKeyboardDoneToolbar()
            .gokeEditorToolbar(
                title: semester == nil ? (isReference ? "新建参考课表" : "新建课表") : "编辑课表",
                canSave: canSave,
                isDirty: isDirty,
                onCancel: { dismiss() },
                onSave: { save() }
            )
            .onAppear {
                guard !didInit else { return }
                didInit = true
                if let semester {
                    name = semester.name
                    week1Date = semester.week1Monday.atStartOfDay().toDate()
                    totalWeeks = semester.totalWeeks
                    makeCurrent = semester.isCurrent
                    isReference = semester.isReference
                    accentColorIndex = semester.accentColorIndex
                    showWeekendOverride = semester.showWeekendOverride
                } else {
                    let today = LocalDate.today()
                    isReference = defaultIsReference
                    name = defaultIsReference ? "参考课表" : "\(today.year) 学期"
                    week1Date = today.startOfWeekMonday.atStartOfDay().toDate()
                    totalWeeks = 20
                    makeCurrent = !defaultIsReference && container.liveSnapshot.currentSemester == nil
                    accentColorIndex = nil
                    showWeekendOverride = nil
                }
                baselineSignature = signature
            }
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let monday = LocalDateTime.fromDate(week1Date).date.startOfWeekMonday

        var changes: [Change] = []
        let label: String
        let savedSemester: Semester
        if let semester {
            var updated = semester
            updated.name = trimmed
            updated.week1Monday = monday
            updated.totalWeeks = totalWeeks
            updated.isReference = isReference
            if isReference {
                updated.isCurrent = false
            }
            updated.accentColorIndex = accentColorIndex
            updated.showWeekendOverride = showWeekendOverride
            updated.updatedAt = nowMillis
            changes.append(.modify(before: .semester(semester), after: .semester(updated)))
            label = "已更新课表「\(trimmed)」"
            savedSemester = updated
        } else {
            let shouldBeCurrent = !isReference && (makeCurrent || container.liveSnapshot.currentSemester == nil)
            if shouldBeCurrent {
                for existing in container.liveSnapshot.semesters where existing.isCurrent {
                    var demoted = existing
                    demoted.isCurrent = false
                    demoted.updatedAt = nowMillis
                    changes.append(.modify(before: .semester(existing), after: .semester(demoted)))
                }
            }
            let created = Semester(
                name: trimmed,
                week1Monday: monday,
                totalWeeks: totalWeeks,
                periods: GdutPeriods.default,
                isCurrent: shouldBeCurrent,
                isReference: isReference,
                accentColorIndex: accentColorIndex,
                showWeekendOverride: showWeekendOverride,
                updatedAt: nowMillis
            )
            changes.append(.add(after: .semester(created)))
            label = isReference ? "已创建参考课表「\(trimmed)」" : "已创建课表「\(trimmed)」"
            savedSemester = created
        }

        let cs = ChangeSet(
            description: label,
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: label)
            if ok {
                onSaved?(savedSemester)
                dismiss()
            }
        }
    }
}

// MARK: - 4. PeriodsEditView

/// Native iOS HIG `List(.insetGrouped)` editor for a semester's class period times (`[PeriodTime]`)
/// with compact `DatePicker` rows, swipe-to-delete, and one-tap GDUT 12-period reset.
struct PeriodsEditView: View {
    let semesterId: String?

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var periods: [EditablePeriod] = []
    @State private var baselinePeriods: [(LocalTime, LocalTime)] = []
    @State private var didLoad: Bool = false
    @State private var showResetConfirm: Bool = false
    @State private var showDiscardConfirm: Bool = false

    private var isDirty: Bool {
        guard didLoad else { return false }
        guard periods.count == baselinePeriods.count else { return true }
        return zip(periods, baselinePeriods).contains { $0.start != $1.0 || $0.end != $1.1 }
    }

    private var overlappingPeriodPairs: [(Int, Int)] {
        guard periods.count >= 2 else { return [] }
        var pairs: [(Int, Int)] = []
        for idx in 1..<periods.count where periods[idx].start < periods[idx - 1].end {
            pairs.append((idx, idx + 1))
        }
        return pairs
    }

    private struct EditablePeriod: Identifiable, Equatable {
        let id: UUID
        var start: LocalTime
        var end: LocalTime

        init(id: UUID = UUID(), start: LocalTime, end: LocalTime) {
            self.id = id
            self.start = start
            self.end = end
        }
    }

    init(semesterId: String? = nil) {
        self.semesterId = semesterId
    }

    private var targetSemester: Semester? {
        let live = container.liveSnapshot
        if let semesterId {
            return live.semesters.first(where: { $0.id == semesterId && $0.deletedAt == nil })
        }
        return live.currentSemester
    }

    private var isEditingNonPrimary: Bool {
        guard let sem = targetSemester else { return false }
        return sem.isReference || sem.id != container.liveSnapshot.currentSemester?.id
    }

    var body: some View {
        Group {
            if let sem = targetSemester {
                periodsList(semester: sem)
            } else {
                ContentUnavailableView {
                    Label("暂无可编辑的学期", systemImage: "clock")
                } actions: {
                    Button("返回") { dismiss() }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .gokeDetailScreen(title: "节次时间设置")
        .navigationBarBackButtonHidden(isDirty)
        .toolbar {
            if isDirty {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") {
                        showDiscardConfirm = true
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("保存") {
                    savePeriods()
                }
                .fontWeight(.semibold)
                .disabled(periods.isEmpty || targetSemester == nil)
            }
        }
        .confirmationDialog("恢复默认作息？", isPresented: $showResetConfirm, titleVisibility: .visible) {
            Button("恢复默认", role: .destructive) {
                periods = GdutPeriods.default.map { EditablePeriod(start: $0.start, end: $0.end) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将覆盖当前自定义节次时间，需点击「保存」才会生效。")
        }
        .confirmationDialog("放弃未保存的更改？", isPresented: $showDiscardConfirm, titleVisibility: .visible) {
            Button("放弃更改", role: .destructive) {
                dismiss()
            }
            Button("继续编辑", role: .cancel) {}
        }
        .onAppear {
            if semesterId != nil && targetSemester == nil {
                dismiss()
                return
            }
            loadInitialPeriods()
        }
        .onChange(of: targetSemester == nil) { _, isMissing in
            if semesterId != nil && isMissing {
                dismiss()
            }
        }
    }

    private static let maxPeriodCount = 16

    private func periodsList(semester: Semester) -> some View {
        let morningIndices = Array(0..<min(4, periods.count))
        let afternoonIndices = periods.count > 4 ? Array(4..<min(9, periods.count)) : []
        let eveningIndices = periods.count > 9 ? Array(9..<periods.count) : []

        return Form {
            if isEditingNonPrimary {
                Section {
                    HStack(spacing: GokeSpacing.sm) {
                        Text(semester.isReference ? "参考课表" : "往期课表")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(semester.isReference ? theme.accent : theme.muted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                (semester.isReference ? theme.accent : theme.muted).opacity(0.14),
                                in: Capsule()
                            )
                        Text(semester.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                }
            }

            if !overlappingPeriodPairs.isEmpty {
                Section {
                    Label(
                        "以下相邻节次时间存在重叠：" + overlappingPeriodPairs.map { "第\($0.0)–\($0.1)节" }.joined(separator: "、"),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.footnote)
                    .foregroundStyle(theme.error)
                }
            }

            if !morningIndices.isEmpty {
                Section("\(semester.name) · 上午（第 1–\(morningIndices.count) 节）") {
                    ForEach(morningIndices, id: \.self) { idx in
                        if periods.indices.contains(idx) {
                            periodRow(index: idx, item: periods[idx])
                        }
                    }
                }
            }

            if !afternoonIndices.isEmpty {
                Section("下午（第 5–\(4 + afternoonIndices.count) 节）") {
                    ForEach(afternoonIndices, id: \.self) { idx in
                        if periods.indices.contains(idx) {
                            periodRow(index: idx, item: periods[idx])
                        }
                    }
                }
            }

            if !eveningIndices.isEmpty {
                Section("晚上（第 10–\(periods.count) 节）") {
                    ForEach(eveningIndices, id: \.self) { idx in
                        if periods.indices.contains(idx) {
                            periodRow(index: idx, item: periods[idx])
                        }
                    }
                }
            }

            Section {
                Button {
                    appendPeriod()
                } label: {
                    Label(
                        periods.count >= Self.maxPeriodCount
                            ? "已达上限（最多 \(Self.maxPeriodCount) 节）"
                            : "添加第 \(periods.count + 1) 节",
                        systemImage: "plus.circle"
                    )
                    .monospacedDigit()
                }
                .disabled(periods.count >= Self.maxPeriodCount)

                if periods.count > 1 {
                    Button(role: .destructive) {
                        periods.removeLast()
                    } label: {
                        Label("删除最后一节（第 \(periods.count) 节）", systemImage: "minus.circle")
                            .monospacedDigit()
                    }
                }

                Button {
                    showResetConfirm = true
                } label: {
                    Label("恢复默认", systemImage: "arrow.counterclockwise")
                }
                .tint(.primary)
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func periodRow(index: Int, item: EditablePeriod) -> some View {
        let durationMins = max(0, item.end.totalMinutes - item.start.totalMinutes)
        return HStack(spacing: GokeSpacing.sm) {
            Image(systemName: "\(index + 1).circle.fill")
                .font(.title3)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(theme.accent)

            DatePicker(
                "",
                selection: timeBinding(for: index, isStart: true),
                displayedComponents: [.hourAndMinute]
            )
            .labelsHidden()
            .tint(theme.accent)

            Text("–")
                .foregroundStyle(theme.muted)

            DatePicker(
                "",
                selection: timeBinding(for: index, isStart: false),
                displayedComponents: [.hourAndMinute]
            )
            .labelsHidden()
            .tint(theme.accent)

            Spacer(minLength: 4)

            Text("\(durationMins)分")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(theme.muted)
        }
    }

    private func timeBinding(for index: Int, isStart: Bool) -> Binding<Date> {
        let anchorDay = LocalDate.today()
        return Binding(
            get: {
                guard index < periods.count else { return Date() }
                let t = isStart ? periods[index].start : periods[index].end
                return anchorDay.atTime(t).toDate()
            },
            set: { newDate in
                guard index < periods.count else { return }
                let raw = LocalDateTime.fromDate(newDate).time
                let clean = LocalTime(hour: raw.hour, minute: raw.minute)
                if isStart {
                    let startMins = min(clean.totalMinutes, 23 * 60 + 58)
                    let clampedStart = LocalTime(hour: startMins / 60, minute: startMins % 60)
                    periods[index].start = clampedStart
                    if periods[index].end <= clampedStart {
                        let endMins = min(23 * 60 + 59, startMins + 45)
                        periods[index].end = LocalTime(hour: endMins / 60, minute: endMins % 60)
                    }
                } else {
                    if clean <= periods[index].start {
                        actions.showToast(message: "结束时间必须晚于开始时间")
                        return
                    }
                    periods[index].end = clean
                }
            }
        )
    }

    private func loadInitialPeriods() {
        guard !didLoad else { return }
        didLoad = true
        let source = (targetSemester?.periods ?? GdutPeriods.default).sorted { $0.index < $1.index }
        periods = source.map { EditablePeriod(start: $0.start, end: $0.end) }
        baselinePeriods = source.map { ($0.start, $0.end) }
    }

    private func appendPeriod() {
        guard periods.count < Self.maxPeriodCount else {
            actions.showToast(message: "最多支持 \(Self.maxPeriodCount) 节作息")
            return
        }
        let lastEnd = periods.last?.end.totalMinutes ?? (8 * 60 + 25)
        let startMins = min(23 * 60, lastEnd + 5)
        let endMins = min(23 * 60 + 55, startMins + 45)
        periods.append(
            EditablePeriod(
                start: LocalTime(hour: startMins / 60, minute: startMins % 60),
                end: LocalTime(hour: endMins / 60, minute: endMins % 60)
            )
        )
    }

    private func savePeriods() {
        guard let sem = targetSemester, !periods.isEmpty else { return }
        if let invalidIdx = periods.firstIndex(where: { $0.end <= $0.start }) {
            actions.showToast(message: "第 \(invalidIdx + 1) 节结束时间必须晚于开始时间")
            return
        }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var updated = sem
        updated.periods = periods.enumerated().map { idx, item in
            PeriodTime(index: idx + 1, start: item.start, end: item.end)
        }
        updated.updatedAt = nowMillis

        let cs = ChangeSet(
            description: "更新「\(sem.name)」节次作息",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.modify(before: .semester(sem), after: .semester(updated))]
        )
        Task {
            let ok = await actions.commit(cs, label: "已保存 \(updated.periods.count) 节作息时间")
            if ok { dismiss() }
        }
    }
}

// MARK: - 5. TimetableExportSheet

/// Native SwiftUI `Form` sheet for Timetable Quick Share (`goke.xeed.ink` + QR) and local exports
/// (PNG, `.xlsx`, `.ics`, `.json`), separated into two focused modes to avoid vertical bloat.
struct TimetableExportSheet: View {
    private enum Mode: Int, CaseIterable, Identifiable {
        case quickShare = 0
        case localExport = 1

        var id: Int { rawValue }
        var title: String {
            switch self {
            case .quickShare: "课表快传"
            case .localExport: "导出文件"
            }
        }
    }

    let initialWeek: Int?

    @Environment(AppContainer.self) private var container
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    @State private var mode: Mode = .quickShare
    @State private var selectedWeek: Int = 1
    @State private var didInit: Bool = false
    @State private var showTeacher: Bool = true
    @State private var showPeriodTimes: Bool = true
    @State private var showWeekend: Bool = true
    @State private var useDarkScheme: Bool = false
    @State private var watermark: String = "Goke · 工课"
    @State private var showImageOptions: Bool = false
    @State private var exportedPNGURL: URL?
    @State private var exportedXLSXURL: URL?
    @State private var exportedICSURL: URL?
    @State private var exportedJSONURL: URL?
    @State private var imageExportError: String?
    @State private var documentExportErrors: [String] = []
    @State private var hasCompletedInitialImageExport: Bool = false

    // Quick Share (`goke.xeed.ink`) state
    @State private var shareDisplayName: String = ""
    @State private var shareStudentId: String = ""
    @State private var boundJxfwStudentId: String?
    @State private var shareServerURL: String = ""
    @State private var showCustomServer: Bool = false
    @State private var selectedExpiryKey: String = "semesterEnd"
    @State private var activeShare: TimetableShareRecord?
    @State private var shareBusy: Bool = false
    @State private var shareError: String?
    @State private var shareToast: String?
    @State private var showShareQR: Bool = false
    @State private var confirmDeleteShare: Bool = false

    #if canImport(UIKit)
        @State private var previewImage: UIImage?
    #endif

    private struct DocumentExportOutput: Sendable {
        let xlsxURL: URL?
        let icsURL: URL?
        let jsonURL: URL?
        let errors: [String]
    }

    private enum PNGWriteOutcome: Sendable {
        case success(URL)
        case failure(String)
    }

    private var exportError: String? {
        var errors: [String] = []
        if let imageExportError {
            errors.append(imageExportError)
        }
        errors.append(contentsOf: documentExportErrors)
        guard !errors.isEmpty else { return nil }
        if errors.count == 1 && imageExportError == "当前周次无法生成课表布局。" {
            return imageExportError
        }
        return "部分格式生成失败（\(errors.joined(separator: "；"))）"
    }

    init(initialWeek: Int? = nil) {
        self.initialWeek = initialWeek
        self._mode = State(initialValue: .localExport)
    }

    private var semester: Semester? {
        container.liveSnapshot.currentSemester
    }

    private var totalWeeks: Int {
        max(1, semester?.totalWeeks ?? 20)
    }

    private var effectiveExportScale: CGFloat {
        min(3.0, performance.maxExportScale)
    }

    private var exportOptions: TimetableExportOptions {
        TimetableExportOptions(
            canvasWidth: 420,
            scale: effectiveExportScale,
            showTeacher: showTeacher,
            showPeriodTimes: showPeriodTimes,
            showWeekend: showWeekend,
            colorScheme: useDarkScheme ? .dark : .light,
            watermark: watermark.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Goke · 工课" : watermark
        )
    }

    private var imageExportKey: TimetableImageExportKey<GokeTheme> {
        TimetableImageExportKey(
            isLocalExport: mode == .localExport,
            semesterId: semester?.id,
            week: selectedWeek,
            showTeacher: showTeacher,
            showPeriodTimes: showPeriodTimes,
            showWeekend: showWeekend,
            useDarkScheme: useDarkScheme,
            watermark: watermark,
            exportScale: Double(effectiveExportScale),
            theme: theme,
            defaultBlockMinutes: settingsStore.settings.defaultBlockMinutes,
            snapshotRevision: container.snapshotRevision
        )
    }

    private var documentExportKey: TimetableDocumentExportKey {
        TimetableDocumentExportKey(
            isLocalExport: mode == .localExport,
            semesterId: semester?.id,
            showTeacher: showTeacher,
            shareDisplayName: shareDisplayName,
            snapshotRevision: container.snapshotRevision
        )
    }

    private var expiryPresets: [ShareExpiryPreset] {
        guard let sem = semester else { return [] }
        return ShareExpiry.presets(sem, today: .today())
    }

    var body: some View {
        NavigationStack {
            Group {
                if let sem = semester {
                    VStack(spacing: 0) {
                        Picker("模式", selection: $mode) {
                            ForEach(Mode.allCases) { item in
                                Text(item.title).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, GokeSpacing.lg)
                        .padding(.vertical, GokeSpacing.sm)

                        if mode == .quickShare {
                            quickShareForm(semester: sem)
                        } else {
                            localExportForm(semester: sem)
                        }
                    }
                    .background(Color(.systemGroupedBackground).ignoresSafeArea())
                } else {
                    ContentUnavailableView("暂无可分享的课表", systemImage: "qrcode")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(mode.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .foregroundStyle(theme.ink)
                }
            }
            .task {
                if !didInit {
                    didInit = true
                    if let initialWeek {
                        selectedWeek = min(max(1, initialWeek), totalWeeks)
                    } else if let sem = semester {
                        selectedWeek = SemesterCalendar(semester: sem).currentWeek(today: .today())
                    }
                    showTeacher = settingsStore.settings.showTeacher
                    activeShare = TimetableShareStorage.loadRecord()
                    shareServerURL = TimetableShareStorage.loadCustomServerURL()
                    if let rec = activeShare {
                        shareDisplayName = rec.displayName
                        shareStudentId = rec.boundStudentId
                    }
                }
                if let jxfwAcc = try? await KeychainStore.shared.get(.jxfwAccount),
                    !jxfwAcc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    let trimmed = jxfwAcc.trimmingCharacters(in: .whitespacesAndNewlines)
                    boundJxfwStudentId = trimmed
                    if shareStudentId.isEmpty {
                        shareStudentId = trimmed
                    }
                }
                if activeShare != nil {
                    await refreshShareStatus()
                }
            }
            .task(id: imageExportKey) {
                guard mode == .localExport else { return }
                if hasCompletedInitialImageExport {
                    do {
                        try await Task.sleep(for: .milliseconds(200))
                    } catch {
                        return
                    }
                    guard !Task.isCancelled else { return }
                }
                await regenerateImageOutput()
            }
            .task(id: documentExportKey) {
                guard mode == .localExport else { return }
                await regenerateDocumentOutputs()
            }
            .confirmationDialog(
                "撤销在线分享链接？",
                isPresented: $confirmDeleteShare,
                titleVisibility: .visible
            ) {
                Button("撤销并删除云端课表", role: .destructive) {
                    Task { await deleteActiveShare() }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("撤销后当前短链与二维码将立即失效。")
            }
        }
        .tint(theme.accent)
    }

    // MARK: - Quick Share Mode

    private func quickShareForm(semester: Semester) -> some View {
        Form {
            if let rec = activeShare {
                Section {
                    Button {
                        if let url = URL(string: rec.shareUrl) {
                            openURL(url)
                        }
                    } label: {
                        HStack(spacing: GokeSpacing.sm) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rec.shareUrl)
                                    .font(.subheadline.monospaced())
                                    .foregroundStyle(theme.ink)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text("有效期至 \(formatShareTimestamp(rec.expiresAt))")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(theme.muted)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "arrow.up.right.square")
                                .font(.callout)
                                .foregroundStyle(theme.accent)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    HStack(spacing: GokeSpacing.sm) {
                        Button {
                            #if canImport(UIKit)
                                UIPasteboard.general.string = rec.shareUrl
                            #endif
                            GokeFeedback.play(.success)
                            shareToast = "已复制分享链接"
                        } label: {
                            Label("复制", systemImage: "doc.on.doc")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)

                        if let url = URL(string: rec.shareUrl) {
                            ShareLink(item: url) {
                                Label("分享", systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                        }

                        Button {
                            withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                                showShareQR.toggle()
                            }
                        } label: {
                            Label(showShareQR ? "收起" : "二维码", systemImage: "qrcode")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 2)

                    #if canImport(UIKit) && canImport(CoreImage)
                        if showShareQR, let qrImage = TimetableQRCodeGenerator.makeUIImage(from: rec.shareUrl) {
                            HStack {
                                Spacer()
                                Image(uiImage: qrImage)
                                    .interpolation(.none)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 168, height: 168)
                                    .padding(10)
                                    .background(
                                        Color.white,
                                        in: RoundedRectangle(cornerRadius: GokeRadius.sm, style: .continuous))
                                Spacer()
                            }
                            .padding(.vertical, 4)
                            .transition(simplifyMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                        }
                    #endif
                }
                .listRowBackground(theme.surface)
            }

            Section {
                LabeledContent("展示名称") {
                    TextField("选填", text: $shareDisplayName)
                        .foregroundStyle(theme.ink)
                        .multilineTextAlignment(.trailing)
                }

                if let boundId = boundJxfwStudentId {
                    LabeledContent("学号") {
                        Text(boundId)
                            .monospacedDigit()
                            .foregroundStyle(theme.muted)
                    }
                } else {
                    LabeledContent("学号") {
                        TextField("用于生成固定短链", text: $shareStudentId)
                            .monospacedDigit()
                            .foregroundStyle(theme.ink)
                            .multilineTextAlignment(.trailing)
                            .autocorrectionDisabled()
                    }
                }

                if !expiryPresets.isEmpty {
                    Picker("有效期", selection: $selectedExpiryKey) {
                        ForEach(expiryPresets) { preset in
                            Text("\(preset.label)（\(preset.date.description)）").tag(preset.key)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(theme.muted)
                }

                DisclosureGroup(isExpanded: $showCustomServer) {
                    TextField(TimetableShareClient.defaultServerURL, text: $shareServerURL)
                        .foregroundStyle(theme.ink)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                } label: {
                    LabeledContent("分享服务") {
                        Text(shareServerDisplayHost)
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }
                }
                .tint(theme.muted)
            } footer: {
                Text(shareError ?? shareToast ?? "仅上传课表数据，不公开学号")
                    .foregroundStyle(
                        shareError != nil ? theme.error : (shareToast != nil ? theme.accent : theme.muted)
                    )
            }
            .listRowBackground(theme.surface)

            Section {
                Button {
                    Task { await publishQuickShare(semester: semester) }
                } label: {
                    HStack(spacing: 8) {
                        if shareBusy {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: activeShare == nil ? "link.badge.plus" : "arrow.triangle.2.circlepath")
                        }
                        Text(activeShare == nil ? "生成分享链接" : "更新在线课表")
                            .font(.body.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(shareBusy)
            } footer: {
                if let shareError {
                    Text(shareError)
                        .foregroundStyle(theme.error)
                }
            }
            .listRowBackground(theme.surface)

            if activeShare != nil {
                Section {
                    Button("撤销在线分享", role: .destructive) {
                        confirmDeleteShare = true
                    }
                    .frame(maxWidth: .infinity)
                    .disabled(shareBusy)
                }
                .listRowBackground(theme.surface)
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var shareServerDisplayHost: String {
        let trimmed = shareServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || TimetableShareClient.normalizeServerURL(trimmed) == TimetableShareClient.defaultServerURL
        {
            return "默认"
        }
        return
            trimmed
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
    }

    // MARK: - Local Export Mode

    private func localExportForm(semester: Semester) -> some View {
        Form {
            Section {
                previewContainer
            }
            .listRowBackground(theme.surface)

            Section {
                if exportedPNGURL == nil && exportedXLSXURL == nil && exportedICSURL == nil && exportedJSONURL == nil
                    && exportError == nil
                {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在生成导出文件…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                if let pngURL = exportedPNGURL {
                    ShareLink(
                        item: pngURL,
                        subject: Text("\(semester.name) 第 \(selectedWeek) 周课表")
                    ) {
                        exportShareRow(icon: "photo", title: "导出图片 (PNG)")
                    }
                }
                if let xlsxURL = exportedXLSXURL {
                    ShareLink(
                        item: xlsxURL,
                        subject: Text("\(semester.name) 课表表格")
                    ) {
                        exportShareRow(icon: "tablecells", title: "导出 Excel (.xlsx)")
                    }
                }
                if let icsURL = exportedICSURL {
                    ShareLink(
                        item: icsURL,
                        subject: Text("\(semester.name) 纯课表日历")
                    ) {
                        exportShareRow(icon: "calendar.badge.plus", title: "导出日历 (.ics)")
                    }
                }
                if let jsonURL = exportedJSONURL {
                    ShareLink(
                        item: jsonURL,
                        subject: Text("\(semester.name) 课表数据 (JSON)")
                    ) {
                        exportShareRow(icon: "curlybraces", title: "导出数据 (.json)")
                    }
                }
            } footer: {
                if let exportError {
                    Text(exportError).foregroundStyle(theme.error)
                }
            }
            .listRowBackground(theme.surface)

            Section {
                DisclosureGroup("图片选项", isExpanded: $showImageOptions) {
                    Stepper("第 \(selectedWeek) 周", value: $selectedWeek, in: 1...totalWeeks)
                        .monospacedDigit()
                    Toggle("显示教师", isOn: $showTeacher)
                    Toggle("节次时间", isOn: $showPeriodTimes)
                    Toggle("显示周末", isOn: $showWeekend)
                    Toggle("深色样式", isOn: $useDarkScheme)
                    HStack(spacing: GokeSpacing.sm) {
                        Text("页脚水印")
                            .foregroundStyle(theme.ink)
                        TextField("Goke · 工课", text: $watermark)
                            .foregroundStyle(theme.ink)
                            .multilineTextAlignment(.trailing)
                    }
                }
                .tint(theme.muted)
            }
            .listRowBackground(theme.surface)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func exportShareRow(icon: String, title: String) -> some View {
        HStack(spacing: GokeSpacing.sm) {
            Image(systemName: icon)
                .font(.body)
                .foregroundStyle(theme.accent)
                .frame(width: 24)
            Text(title)
                .font(GokeTypography.bodyLarge)
                .monospacedDigit()
                .foregroundStyle(theme.ink)
            Spacer()
            Image(systemName: "square.and.arrow.up")
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.muted.opacity(0.6))
        }
        .contentShape(Rectangle())
    }

    private func publishQuickShare(semester: Semester) async {
        shareError = nil
        shareToast = nil
        let effectiveId = shareStudentId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !effectiveId.isEmpty else {
            shareError = "请先填写学号"
            return
        }
        let targetURL =
            shareServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? TimetableShareClient.defaultServerURL
            : shareServerURL.trimmingCharacters(in: .whitespacesAndNewlines)

        let chosenExpiry =
            expiryPresets.first(where: { $0.key == selectedExpiryKey })?.expiresAt
            ?? ShareExpiry.maxMillis(semester)

        shareBusy = true
        defer { shareBusy = false }

        do {
            let client = try TimetableShareClient(baseURL: targetURL)
            let payload = try SharedTimetable.fromSnapshot(
                container.liveSnapshot,
                displayName: shareDisplayName.trimmingCharacters(in: .whitespacesAndNewlines),
                expiresAt: chosenExpiry
            )
            let token = await TimetableShareStorage.loadManageToken()
            let res = try await client.putShare(
                PutShareRequest(
                    studentId: effectiveId,
                    manageToken: token,
                    name: payload.name,
                    expiresAt: chosenExpiry,
                    timetable: SharedTimetableBody(
                        semester: payload.semester,
                        courses: payload.courses,
                        exceptions: payload.exceptions
                    )
                )
            )
            TimetableShareStorage.saveCustomServerURL(targetURL)
            let record = TimetableShareRecord(
                serverUrl: targetURL,
                displayName: res.name,
                boundStudentId: effectiveId,
                code: res.code,
                shareUrl: res.shareUrl,
                semesterName: payload.semester.name,
                updatedAt: res.updatedAt,
                expiresAt: res.expiresAt
            )
            await TimetableShareStorage.saveRecord(record, manageToken: res.manageToken ?? token)
            activeShare = record
            GokeFeedback.play(.success)
            shareToast = "在线课表已同步（短码 \(res.code)）"
        } catch {
            shareError = error.localizedDescription
        }
    }

    private func refreshShareStatus() async {
        guard let rec = activeShare,
            let token = await TimetableShareStorage.loadManageToken(),
            !token.isEmpty
        else { return }
        let targetURL = rec.serverUrl.isEmpty ? TimetableShareClient.defaultServerURL : rec.serverUrl
        guard let client = try? TimetableShareClient(baseURL: targetURL) else { return }
        if let res = try? await client.status(ShareStatusRequest(studentId: rec.boundStudentId, manageToken: token)) {
            if !res.exists {
                await TimetableShareStorage.clearRecord()
                activeShare = nil
            } else if let code = res.code, let shareUrl = res.shareUrl {
                let updated = TimetableShareRecord(
                    serverUrl: targetURL,
                    displayName: res.name ?? rec.displayName,
                    boundStudentId: rec.boundStudentId,
                    code: code,
                    shareUrl: shareUrl,
                    semesterName: res.semesterName ?? rec.semesterName,
                    updatedAt: res.updatedAt ?? rec.updatedAt,
                    expiresAt: res.expiresAt ?? rec.expiresAt
                )
                await TimetableShareStorage.saveRecord(updated, manageToken: token)
                activeShare = updated
            }
        }
    }

    private func deleteActiveShare() async {
        guard let rec = activeShare else { return }
        shareBusy = true
        shareError = nil
        shareToast = nil
        defer { shareBusy = false }

        let targetURL = rec.serverUrl.isEmpty ? TimetableShareClient.defaultServerURL : rec.serverUrl
        if let token = await TimetableShareStorage.loadManageToken(),
            !token.isEmpty,
            let client = try? TimetableShareClient(baseURL: targetURL)
        {
            do {
                _ = try await client.delete(DeleteShareRequest(studentId: rec.boundStudentId, manageToken: token))
            } catch {
                shareError = error.localizedDescription
                return
            }
        }
        await TimetableShareStorage.clearRecord()
        activeShare = nil
        showShareQR = false
        GokeFeedback.play(.delete)
        shareToast = "已撤销在线分享"
    }

    private func formatShareTimestamp(_ millis: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(millis) / 1000.0)
        let dt = LocalDateTime.fromDate(date)
        return dt.date.description
    }

    private var previewContainer: some View {
        VStack(spacing: GokeSpacing.xs) {
            #if canImport(UIKit)
                if let image = previewImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(.rect(cornerRadius: GokeRadius.md))
                } else {
                    ProgressView("正在渲染高清课表…")
                        .frame(maxWidth: .infinity, minHeight: 220)
                }
            #else
                Text("课表图片预览仅在 iOS 设备可用")
                    .font(.subheadline)
                    .foregroundStyle(theme.muted)
                    .frame(maxWidth: .infinity, minHeight: 160)
            #endif
        }
        .frame(maxWidth: .infinity)
    }

    private func regenerateImageOutput() async {
        guard !Task.isCancelled, let sem = semester else { return }

        let live = container.liveSnapshot
        let week = selectedWeek
        let defaultBlockMinutes = settingsStore.settings.defaultBlockMinutes
        let opts = exportOptions
        let currentTheme = theme
        let currentPerformance = performance

        let layoutTask = Task.detached(priority: .userInitiated) { () -> TimetableWeekLayout? in
            guard !Task.isCancelled else { return nil }
            return TimetableLayout.buildWeek(
                snapshot: live,
                semester: sem,
                week: week,
                defaultBlockMinutes: defaultBlockMinutes,
                includeTimedEvents: true
            )
        }
        let layout = await withTaskCancellationHandler {
            await layoutTask.value
        } onCancel: {
            layoutTask.cancel()
        }

        guard !Task.isCancelled else { return }
        guard let layout else {
            #if canImport(UIKit)
                previewImage = nil
            #endif
            exportedPNGURL = nil
            imageExportError = "当前周次无法生成课表布局。"
            hasCompletedInitialImageExport = true
            return
        }

        #if canImport(UIKit)
            let renderedImage = TimetableImageExporter.renderUIImage(
                layout: layout,
                semesterName: sem.name,
                theme: currentTheme,
                options: opts,
                performance: currentPerformance
            )
            guard !Task.isCancelled else { return }
            previewImage = renderedImage

            guard let renderedImage else {
                exportedPNGURL = nil
                imageExportError = "PNG：\(TimetableExportError.renderingFailed.localizedDescription)"
                hasCompletedInitialImageExport = true
                return
            }

            let semesterName = sem.name
            let renderedWeek = layout.week
            let pngTask = Task.detached(priority: .userInitiated) { () -> PNGWriteOutcome? in
                guard !Task.isCancelled else { return nil }
                do {
                    let url = try TimetableImageExporter.writeTemporaryPNGFile(
                        from: renderedImage,
                        semesterName: semesterName,
                        week: renderedWeek
                    )
                    return .success(url)
                } catch {
                    return .failure(error.localizedDescription)
                }
            }
            let pngOutcome = await withTaskCancellationHandler {
                await pngTask.value
            } onCancel: {
                pngTask.cancel()
            }

            guard !Task.isCancelled, let pngOutcome else { return }
            switch pngOutcome {
            case .success(let url):
                exportedPNGURL = url
                imageExportError = nil
            case .failure(let message):
                exportedPNGURL = nil
                imageExportError = "PNG：\(message)"
            }
            hasCompletedInitialImageExport = true
        #else
            exportedPNGURL = nil
            imageExportError = "PNG：\(TimetableExportError.renderingFailed.localizedDescription)"
            hasCompletedInitialImageExport = true
        #endif
    }

    private func regenerateDocumentOutputs() async {
        guard !Task.isCancelled, let sem = semester else { return }

        let live = container.liveSnapshot
        let includeTeacher = showTeacher
        let displayName = shareDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)

        let docsTask = Task.detached(priority: .userInitiated) { () -> DocumentExportOutput? in
            guard !Task.isCancelled else { return nil }

            let tempDir = FileManager.default.temporaryDirectory
            let safeName = sem.name
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: " ", with: "_")

            var xlsxURL: URL?
            var icsURL: URL?
            var jsonURL: URL?
            var errors: [String] = []

            do {
                let xlsxData = try TimetableXlsxExporter.write(
                    snapshot: live,
                    includeTeacher: includeTeacher
                )
                guard !Task.isCancelled else { return nil }
                let targetURL = tempDir.appendingPathComponent("Goke_\(safeName).xlsx")
                try xlsxData.write(to: targetURL, options: .atomic)
                xlsxURL = targetURL
            } catch {
                errors.append("Excel：\(error.localizedDescription)")
            }

            guard !Task.isCancelled else { return nil }
            if let icsString = ICSCodec.writeTimetable(snapshot: live),
                let data = icsString.data(using: .utf8)
            {
                guard !Task.isCancelled else { return nil }
                let targetURL = tempDir.appendingPathComponent("Goke_\(safeName)_timetable.ics")
                do {
                    try data.write(to: targetURL, options: .atomic)
                    icsURL = targetURL
                } catch {
                    errors.append("ICS：\(error.localizedDescription)")
                }
            }

            guard !Task.isCancelled else { return nil }
            do {
                let payload = try SharedTimetable.fromSnapshot(
                    live,
                    displayName: displayName,
                    expiresAt: ShareExpiry.maxMillis(sem)
                )
                let jsonString = try SharedTimetable.toJSON(payload)
                if let data = jsonString.data(using: .utf8) {
                    guard !Task.isCancelled else { return nil }
                    let targetURL = tempDir.appendingPathComponent("Goke_\(safeName)_timetable.json")
                    try data.write(to: targetURL, options: .atomic)
                    jsonURL = targetURL
                }
            } catch {
                errors.append("JSON：\(error.localizedDescription)")
            }

            guard !Task.isCancelled else { return nil }
            return DocumentExportOutput(
                xlsxURL: xlsxURL,
                icsURL: icsURL,
                jsonURL: jsonURL,
                errors: errors
            )
        }

        let output = await withTaskCancellationHandler {
            await docsTask.value
        } onCancel: {
            docsTask.cancel()
        }

        guard !Task.isCancelled, let output else { return }
        exportedXLSXURL = output.xlsxURL
        exportedICSURL = output.icsURL
        exportedJSONURL = output.jsonURL
        documentExportErrors = output.errors
    }
}
