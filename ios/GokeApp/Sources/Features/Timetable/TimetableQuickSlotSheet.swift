import Foundation
import GokeCore
import GokeShared
import SwiftUI

// MARK: - Unified Quick Slot & Course Drag Models

extension QuickSlotKind {
    var label: String {
        switch self {
        case .todo: "日程"
        case .shift: "排班"
        case .course: "课程"
        case .exam: "考试"
        }
    }
}

extension QuickWeekScope {
    func label(currentWeek: Int) -> String {
        switch self {
        case .thisWeek: "仅本周（第\(currentWeek)周）"
        case .allWeeks: "全学期"
        case .oddWeeks: "单周"
        case .evenWeeks: "双周"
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
    let onOpenFullCourseEditor: (QuickSlotCourseHandoff) -> Void
    let onOpenFullTodoEditor: (TodoEditDraft) -> Void
    let onStartBrush: (QuickShiftBrush) -> Void

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var kind: QuickSlotKind
    @State private var startPeriod: Int
    @State private var endPeriod: Int
    @State private var title: String
    @State private var roomOrNote: String
    @State private var weekScope: QuickWeekScope
    @State private var shiftColorIndex: Int
    private let initialSignature: String

    init(
        draft: QuickSlotDraft,
        semester: Semester,
        initialKind: QuickSlotKind,
        defaultShiftTitle: String,
        recentShift: Course?,
        defaultColorIndex: Int,
        onKindChanged: @escaping (QuickSlotKind) -> Void,
        onOpenFullCourseEditor: @escaping (QuickSlotCourseHandoff) -> Void,
        onOpenFullTodoEditor: @escaping (TodoEditDraft) -> Void,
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
        let clamped = QuickSlotHandoffMapper.clampPeriodRange(
            startPeriod: draft.startPeriod,
            endPeriod: draft.endPeriod,
            maxPeriod: maxP
        )
        let fallbackShift = recentShift?.name ?? defaultShiftTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        let initTitle = initialKind == .shift ? fallbackShift : ""
        let initRoom = initialKind == .shift ? (recentShift?.room ?? "") : ""
        let initScope: QuickWeekScope = initialKind == .course ? .allWeeks : .thisWeek
        let initColor = recentShift?.colorIndex ?? defaultColorIndex

        _kind = State(initialValue: initialKind)
        _startPeriod = State(initialValue: clamped.startPeriod)
        _endPeriod = State(initialValue: clamped.endPeriod)
        _title = State(initialValue: initTitle)
        _roomOrNote = State(initialValue: initRoom)
        _weekScope = State(initialValue: initScope)
        _shiftColorIndex = State(initialValue: initColor)
        initialSignature = Self.makeSignature(
            kind: initialKind,
            startPeriod: clamped.startPeriod,
            endPeriod: clamped.endPeriod,
            title: initTitle,
            roomOrNote: initRoom,
            weekScope: initScope,
            shiftColorIndex: initColor
        )
    }

    private static func makeSignature(
        kind: QuickSlotKind,
        startPeriod: Int,
        endPeriod: Int,
        title: String,
        roomOrNote: String,
        weekScope: QuickWeekScope,
        shiftColorIndex: Int
    ) -> String {
        [
            "\(kind)",
            "\(startPeriod)",
            "\(endPeriod)",
            title.trimmingCharacters(in: .whitespacesAndNewlines),
            roomOrNote.trimmingCharacters(in: .whitespacesAndNewlines),
            "\(weekScope)",
            "\(shiftColorIndex)",
        ].joined(separator: "\u{1F}")
    }

    private var isDirty: Bool {
        Self.makeSignature(
            kind: kind,
            startPeriod: startPeriod,
            endPeriod: endPeriod,
            title: title,
            roomOrNote: roomOrNote,
            weekScope: weekScope,
            shiftColorIndex: shiftColorIndex
        ) != initialSignature
    }

    private var availablePeriods: [PeriodTime] {
        let source = draft.periods.isEmpty ? semester.periods : draft.periods
        let resolved = source.isEmpty ? GdutPeriods.default : source
        return resolved.sorted { $0.index < $1.index }
    }

    private var maxPeriod: Int {
        max(1, availablePeriods.last?.index ?? semester.periods.count)
    }

    private var startPeriodBinding: Binding<Int> {
        Binding(
            get: { startPeriod },
            set: { next in
                let clamped = QuickSlotHandoffMapper.clampPeriodRange(
                    startPeriod: next,
                    endPeriod: endPeriod,
                    maxPeriod: maxPeriod
                )
                startPeriod = clamped.startPeriod
                endPeriod = clamped.endPeriod
            }
        )
    }

    private var endPeriodBinding: Binding<Int> {
        Binding(
            get: { endPeriod },
            set: { next in
                let clamped = QuickSlotHandoffMapper.clampPeriodRange(
                    startPeriod: startPeriod,
                    endPeriod: next,
                    maxPeriod: maxPeriod
                )
                startPeriod = clamped.startPeriod
                endPeriod = clamped.endPeriod
            }
        )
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
        availablePeriods.first(where: { $0.index == startPeriod })?.start ?? LocalTime(hour: 8, minute: 30)
    }

    private var endTime: LocalTime {
        availablePeriods.first(where: { $0.index == endPeriod })?.end
            ?? LocalTime(hour: min(23, startTime.hour + 1), minute: startTime.minute)
    }

    private var durationMinutes: Int {
        QuickSlotHandoffMapper.durationMinutes(startTime: startTime, endTime: endTime)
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
                    Picker("开始节次", selection: startPeriodBinding) {
                        ForEach(availablePeriods) { p in
                            Text("第 \(p.index) 节 · \(p.start.description)").tag(p.index)
                        }
                    }
                    .pickerStyle(.menu)
                    .monospacedDigit()
                    .tint(theme.accent)

                    Picker("结束节次", selection: endPeriodBinding) {
                        ForEach(availablePeriods.filter { $0.index >= startPeriod }) { p in
                            Text("第 \(p.index) 节 · \(p.end.description)").tag(p.index)
                        }
                    }
                    .pickerStyle(.menu)
                    .monospacedDigit()
                    .tint(theme.accent)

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
                        if kind == .todo {
                            let mapped = QuickSlotHandoffMapper.makeTodoHandoff(
                                title: title,
                                roomOrNote: roomOrNote,
                                dates: draft.dates,
                                startTime: startTime,
                                endTime: endTime
                            )
                            onOpenFullTodoEditor(
                                TodoEditDraft(
                                    title: mapped.title,
                                    note: mapped.note,
                                    blockStart: mapped.blockStart,
                                    blockMinutes: mapped.blockMinutes
                                )
                            )
                        } else {
                            let colorIdx =
                                kind == .shift
                                ? shiftColorIndex
                                : ((container.liveSnapshot.courses.count + 1) % 8)
                            let handoff = QuickSlotHandoffMapper.makeCourseHandoff(
                                title: title,
                                roomOrNote: roomOrNote,
                                weekScope: weekScope,
                                days: draft.days,
                                startPeriod: startPeriod,
                                endPeriod: endPeriod,
                                maxPeriod: maxPeriod,
                                week: draft.week,
                                kind: kind,
                                colorIndex: colorIdx
                            )
                            onOpenFullCourseEditor(handoff)
                        }
                    } label: {
                        Label("更多设置（完整编辑页）", systemImage: "slider.horizontal.3")
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .gokeKeyboardDoneToolbar()
            .gokeEditorToolbar(
                title: "新建\(kind.label)",
                canSave: !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                isDirty: isDirty,
                saveLabel: draft.days.count > 1 ? "保存 \(draft.days.count) 条" : "保存",
                onCancel: { dismiss() },
                onSave: { save() }
            )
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
