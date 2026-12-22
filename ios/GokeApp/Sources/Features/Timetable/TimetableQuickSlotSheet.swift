import Foundation
import GokeCore
import GokeShared
import SwiftUI

// MARK: - Unified Quick Slot & Course Drag Models

enum QuickSlotKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case todo
    case shift
    case course
    case exam

    var id: String { rawValue }

    var label: String {
        switch self {
        case .todo: "日程"
        case .shift: "排班"
        case .course: "课程"
        case .exam: "考试"
        }
    }
}

enum QuickWeekScope: String, CaseIterable, Identifiable, Hashable, Sendable {
    case thisWeek
    case allWeeks
    case oddWeeks
    case evenWeeks

    var id: String { rawValue }

    func label(currentWeek: Int) -> String {
        switch self {
        case .thisWeek: "仅本周（第\(currentWeek)周）"
        case .allWeeks: "全学期"
        case .oddWeeks: "单周"
        case .evenWeeks: "双周"
        }
    }

    func resolveWeeks(currentWeek: Int, totalWeeks: Int) -> Set<Int> {
        let maxW = max(1, totalWeeks)
        let clamped = min(max(1, currentWeek), maxW)
        switch self {
        case .thisWeek:
            return [clamped]
        case .allWeeks:
            return Set(1...maxW)
        case .oddWeeks:
            let set = Set((1...maxW).filter { $0 % 2 == 1 })
            return set.isEmpty ? [clamped] : set
        case .evenWeeks:
            let set = Set((1...maxW).filter { $0 % 2 == 0 })
            return set.isEmpty ? [clamped] : set
        }
    }
}

struct QuickSlotDraft: Identifiable, Hashable {
    var id: String {
        "\(week):\(days.map(String.init).joined(separator: ",")):\(startPeriod)-\(endPeriod):\(fromDrag)"
    }
    let week: Int
    let days: [Int]
    let dates: [LocalDate]
    let startPeriod: Int
    let endPeriod: Int
    let periods: [PeriodTime]
    let fromDrag: Bool
}

struct QuickShiftBrush: Equatable, Hashable, Sendable {
    let title: String
    let room: String
    let weekScope: QuickWeekScope
    let colorIndex: Int
}

struct CourseDragPending: Identifiable, Hashable {
    var id: String {
        "\(occurrence.course.id):\(occurrence.originalWeek)->\(targetWeek):\(targetDayOfWeek):\(targetStartPeriod)-\(targetEndPeriod)"
    }
    let occurrence: CourseOccurrence
    let targetWeek: Int
    let targetDayOfWeek: Int
    let targetStartPeriod: Int
    let targetEndPeriod: Int
}

// MARK: - Unified Quick Slot Creator Sheet (Todo / Shift / Course / Exam)

struct TimetableQuickSlotSheet: View {
    let draft: QuickSlotDraft
    let semester: Semester
    let initialKind: QuickSlotKind
    let defaultShiftTitle: String
    let onKindChanged: (QuickSlotKind) -> Void
    let onOpenFullCourseEditor: (Int, Int, Int, Int) -> Void
    let onOpenFullTodoEditor: () -> Void
    let onStartBrush: (QuickShiftBrush) -> Void

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.dismiss) private var dismiss

    @State private var kind: QuickSlotKind
    @State private var startPeriod: Int
    @State private var endPeriod: Int
    @State private var title: String
    @State private var roomOrNote: String
    @State private var weekScope: QuickWeekScope
    @State private var shiftColorIndex: Int

    init(
        draft: QuickSlotDraft,
        semester: Semester,
        initialKind: QuickSlotKind,
        defaultShiftTitle: String,
        recentShift: Course?,
        defaultColorIndex: Int,
        onKindChanged: @escaping (QuickSlotKind) -> Void,
        onOpenFullCourseEditor: @escaping (Int, Int, Int, Int) -> Void,
        onOpenFullTodoEditor: @escaping () -> Void,
        onStartBrush: @escaping (QuickShiftBrush) -> Void
    ) {
        self.draft = draft
        self.semester = semester
        self.initialKind = initialKind
        self.defaultShiftTitle = defaultShiftTitle
        self.onKindChanged = onKindChanged
        self.onOpenFullCourseEditor = onOpenFullCourseEditor
        self.onOpenFullTodoEditor = onOpenFullTodoEditor
        self.onStartBrush = onStartBrush

        let maxP = max(1, draft.periods.last?.index ?? semester.periods.count)
        let sp = min(max(1, draft.startPeriod), maxP)
        let ep = min(max(sp, draft.endPeriod), maxP)
        let fallbackShift = recentShift?.name ?? defaultShiftTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        _kind = State(initialValue: initialKind)
        _startPeriod = State(initialValue: sp)
        _endPeriod = State(initialValue: ep)
        _title = State(initialValue: initialKind == .shift ? fallbackShift : "")
        _roomOrNote = State(initialValue: initialKind == .shift ? (recentShift?.room ?? "") : "")
        _weekScope = State(initialValue: initialKind == .course ? .allWeeks : .thisWeek)
        _shiftColorIndex = State(initialValue: recentShift?.colorIndex ?? defaultColorIndex)
    }

    private var maxPeriod: Int {
        max(1, draft.periods.last?.index ?? semester.periods.count)
    }

    private var recentShifts: [Course] {
        var seen: Set<String> = []
        return container.liveSnapshot.courses
            .filter { $0.semesterId == semester.id && $0.isShift && !$0.name.isEmpty }
            .sorted { $0.updatedAt > $1.updatedAt }
            .filter { seen.insert($0.name).inserted }
            .prefix(4)
            .map { $0 }
    }

    private var fallbackShiftTitle: String {
        recentShifts.first?.name ?? defaultShiftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var startTime: LocalTime {
        draft.periods.first(where: { $0.index == startPeriod })?.start ?? LocalTime(hour: 8, minute: 30)
    }

    private var endTime: LocalTime {
        draft.periods.first(where: { $0.index == endPeriod })?.end
            ?? LocalTime(hour: min(23, startTime.hour + 1), minute: startTime.minute)
    }

    private var durationMinutes: Int {
        max(15, min(720, (endTime.totalSeconds - startTime.totalSeconds) / 60))
    }

    private var daySummary: String {
        guard let first = draft.days.first else { return "" }
        if draft.days.count == 1 {
            return TodayFormatters.weekdayLabel(first)
        }
        let last = draft.days.last ?? first
        return "\(TodayFormatters.weekdayLabel(first))–\(TodayFormatters.weekdayLabel(last))（共 \(draft.days.count) 天）"
    }

    private var periodSummary: String {
        startPeriod == endPeriod ? "第 \(startPeriod) 节" : "第 \(startPeriod)–\(endPeriod) 节"
    }

    private var titlePlaceholder: String {
        switch kind {
        case .todo: "日程或待办标题"
        case .shift: "岗位或排班名称"
        case .course: "课程名称"
        case .exam: "考试科目名称"
        }
    }

    private var secondaryPlaceholder: String {
        switch kind {
        case .todo: "备注 / 地点（可选）"
        case .shift: "地点 / 岗位位置（可选）"
        case .course: "教室（可选）"
        case .exam: "考场 / 座位（可选）"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("类型", selection: $kind) {
                        ForEach(QuickSlotKind.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: kind) { prev, next in
                        onKindChanged(next)
                        if next == .shift, title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                            !fallbackShiftTitle.isEmpty
                        {
                            title = fallbackShiftTitle
                            if roomOrNote.isEmpty, let recentRoom = recentShifts.first?.room {
                                roomOrNote = recentRoom
                            }
                        } else if prev == .shift, title == fallbackShiftTitle {
                            title = ""
                            if roomOrNote == (recentShifts.first?.room ?? "") {
                                roomOrNote = ""
                            }
                        }
                        weekScope = next == .course ? .allWeeks : .thisWeek
                    }

                    TextField(titlePlaceholder, text: $title)
                    TextField(secondaryPlaceholder, text: $roomOrNote)
                }

                if kind == .shift && !recentShifts.isEmpty {
                    Section("常用岗位") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(recentShifts, id: \.id) { preset in
                                    Button {
                                        title = preset.name
                                        if !preset.room.isEmpty { roomOrNote = preset.room }
                                        shiftColorIndex = preset.colorIndex
                                    } label: {
                                        Text(preset.name)
                                            .font(.subheadline.weight(.medium))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(
                                                Capsule().fill(
                                                    title.trimmingCharacters(in: .whitespacesAndNewlines) == preset.name
                                                        ? Color.accentColor.opacity(0.18)
                                                        : Color(.secondarySystemFill)
                                                )
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section("时间") {
                    LabeledContent("安排") {
                        Text("第 \(draft.week) 周 · \(daySummary)")
                            .monospacedDigit()
                    }
                    LabeledContent("时段") {
                        Text("\(periodSummary) · \(startTime.description)–\(endTime.description)")
                            .monospacedDigit()
                    }
                    Stepper("开始节次：第 \(startPeriod) 节", value: $startPeriod, in: 1...maxPeriod)
                        .onChange(of: startPeriod) { _, next in
                            if endPeriod < next { endPeriod = next }
                        }
                    Stepper("结束节次：第 \(endPeriod) 节", value: $endPeriod, in: startPeriod...maxPeriod)

                    if kind == .shift || kind == .course {
                        Picker("周次范围", selection: $weekScope) {
                            ForEach(QuickWeekScope.allCases) { sc in
                                Text(sc.label(currentWeek: draft.week)).tag(sc)
                            }
                        }
                    }
                }

                if kind == .shift {
                    Section {
                        Button {
                            let brushTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                            let resolved =
                                brushTitle.isEmpty
                                ? (fallbackShiftTitle.isEmpty ? "排班" : fallbackShiftTitle) : brushTitle
                            onStartBrush(
                                QuickShiftBrush(
                                    title: resolved,
                                    room: roomOrNote.trimmingCharacters(in: .whitespacesAndNewlines),
                                    weekScope: weekScope,
                                    colorIndex: shiftColorIndex
                                )
                            )
                            dismiss()
                        } label: {
                            Label("进入连续排班模式（拖动即落班）", systemImage: "paintbrush")
                        }
                    }
                }

                Section {
                    Button {
                        let firstDow = draft.days.first ?? 1
                        dismiss()
                        if kind == .todo {
                            onOpenFullTodoEditor()
                        } else {
                            onOpenFullCourseEditor(firstDow, startPeriod, endPeriod, draft.week)
                        }
                    } label: {
                        Label("更多设置（完整编辑页）", systemImage: "slider.horizontal.3")
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .gokeKeyboardDoneToolbar()
            .navigationTitle("新建\(kind.label)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(draft.days.count > 1 ? "保存 \(draft.days.count) 条" : "保存") {
                        save()
                    }
                    .fontWeight(.semibold)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func save() {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }
        let trimmedExtra = roomOrNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)

        var changes: [Change] = []
        switch kind {
        case .todo:
            for date in draft.dates {
                let startDt = LocalDateTime(date: date, time: startTime)
                let task = GokeTask(
                    title: trimmedTitle,
                    note: trimmedExtra,
                    blockStart: startDt,
                    blockMinutes: durationMinutes,
                    updatedAt: nowMillis
                )
                changes.append(.add(after: .task(task)))
            }

        case .shift, .course, .exam:
            let eventKind: EventKind =
                switch kind {
                case .shift: .SHIFT
                case .exam: .EXAM
                default: .NORMAL
                }
            let weeks: Set<Int> =
                kind == .exam
                ? [min(max(1, draft.week), max(1, semester.totalWeeks))]
                : weekScope.resolveWeeks(currentWeek: draft.week, totalWeeks: semester.totalWeeks)
            let colorIdx = kind == .shift ? shiftColorIndex : ((container.liveSnapshot.courses.count + 1) % 8)
            for dow in draft.days {
                let course = Course(
                    id: UUID().uuidString.lowercased(),
                    semesterId: semester.id,
                    name: trimmedTitle,
                    room: trimmedExtra,
                    dayOfWeek: min(max(1, dow), 7),
                    startPeriod: startPeriod,
                    endPeriod: endPeriod,
                    weeks: weeks,
                    colorIndex: colorIdx,
                    source: .MANUAL,
                    updatedAt: nowMillis,
                    kind: eventKind,
                    remindPersistent: eventKind == .EXAM,
                    userModified: true
                )
                changes.append(.add(after: .course(course)))
            }
        }

        let label =
            changes.count > 1
            ? "已添加 \(changes.count) 条「\(trimmedTitle)」"
            : "已添加「\(trimmedTitle)」"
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

// MARK: - Multi-Week Course Drag Confirm Sheet

struct CourseDragConfirmSheet: View {
    let pending: CourseDragPending
    let onOnlyThisWeek: (CourseDragPending) -> Void
    let onAllWeeks: (CourseDragPending) -> Void

    @Environment(\.dismiss) private var dismiss

    private var periodSummary: String {
        pending.targetStartPeriod == pending.targetEndPeriod
            ? "第 \(pending.targetStartPeriod) 节"
            : "第 \(pending.targetStartPeriod)–\(pending.targetEndPeriod) 节"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("调整「\(pending.occurrence.course.name)」")
                            .font(.headline)
                        Text(
                            "目标时间：第 \(pending.targetWeek) 周 · \(TodayFormatters.weekdayLabel(pending.targetDayOfWeek)) \(periodSummary)"
                        )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    Button {
                        onOnlyThisWeek(pending)
                        dismiss()
                    } label: {
                        Label("仅调本周（第 \(pending.targetWeek) 周）", systemImage: "calendar.badge.clock")
                            .fontWeight(.semibold)
                    }

                    Button {
                        onAllWeeks(pending)
                        dismiss()
                    } label: {
                        Label("修改全部周次", systemImage: "repeat")
                    }
                }
            }
            .navigationTitle("选择调整范围")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}
