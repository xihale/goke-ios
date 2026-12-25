import Foundation
import GokeCore
import SwiftUI
import GokeShared

/// Native SwiftUI `Form` editor for creating and updating `Event` records (normal events, exams, countdowns).
///
/// Zero ViewModels: reads existing records from `AppContainer` and persists all changes atomically
/// through `ActionDispatcher.commit(_:)`.
public struct EventEditView: View {
    public let eventId: String?
    public let initialDate: LocalDate?
    public let initialKind: EventKind
    public let draft: EventEditDraft?
    public let isSheet: Bool

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var didLoadInitialState: Bool = false
    @State private var title: String = ""
    @State private var kind: EventKind = .NORMAL
    @State private var allDay: Bool = false
    @State private var startDate: Date = Date()
    @State private var endDate: Date = Date().addingTimeInterval(3600)
    @State private var location: String = ""
    @State private var category: String = ""
    @State private var colorIndex: Int = 4
    @State private var remindMinutesList: [Int] = [15]
    @State private var note: String = ""

    // Recurrence state
    @State private var repeatEnabled: Bool = false
    @State private var repeatFreq: Freq = .WEEKLY
    @State private var repeatInterval: Int = 1
    @State private var repeatWeekdays: Set<Int> = []
    @State private var repeatEndMode: RepeatEndMode = .never
    @State private var repeatUntilDate: Date = Date().addingTimeInterval(86_400 * 30)
    @State private var repeatCount: Int = 10

    @State private var showDeleteConfirm: Bool = false
    @State private var showDiscardConfirm: Bool = false
    @State private var baseline: String?
    @FocusState private var isTitleFocused: Bool

    private enum RepeatEndMode: String, CaseIterable, Identifiable {
        case never = "永不"
        case until = "指定日期"
        case count = "按次数"
        var id: String { rawValue }
    }

    private static let categoryPresets = ["学习", "考试", "会议", "社团", "生活"]
    private static let weekdayLabels = ["一", "二", "三", "四", "五", "六", "日"]

    public init(
        eventId: String? = nil,
        initialDate: LocalDate? = nil,
        initialKind: EventKind = .NORMAL,
        draft: EventEditDraft? = nil,
        isSheet: Bool = false
    ) {
        self.eventId = eventId
        self.initialDate = initialDate
        self.initialKind = draft?.kind ?? initialKind
        self.draft = draft
        self.isSheet = isSheet
        self._kind = State(initialValue: draft?.kind ?? initialKind)
    }

    private var existingEvent: Event? {
        guard let eventId else { return nil }
        return container.liveSnapshot.events.first(where: { $0.id == eventId })
    }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var navTitle: String {
        if existingEvent != nil { return "编辑日程" }
        return kind == .EXAM ? "新建考试" : "新建日程"
    }

    private var signature: String {
        [
            title, "\(kind)", "\(allDay)", "\(startDate.timeIntervalSince1970)", "\(endDate.timeIntervalSince1970)",
            location, category, "\(colorIndex)", "\(remindMinutesList)", note, "\(repeatEnabled)", "\(repeatFreq)",
            "\(repeatInterval)", "\(repeatWeekdays.sorted())", repeatEndMode.rawValue,
            "\(repeatUntilDate.timeIntervalSince1970)", "\(repeatCount)",
        ].joined(separator: "\u{1F}")
    }

    private var isDirty: Bool { didLoadInitialState && baseline != nil && baseline != signature }

    public var body: some View {
        if isSheet {
            NavigationStack {
                editorForm
                    .navigationTitle(navTitle)
                    .navigationBarTitleDisplayMode(.inline)
                    .gokeEditorToolbar(
                        title: navTitle,
                        canSave: canSave,
                        isDirty: isDirty,
                        onCancel: { dismiss() },
                        onSave: { saveEvent() }
                    )
            }
        } else {
            editorForm
                .gokeDetailScreen(title: navTitle)
                .navigationBarBackButtonHidden(isDirty)
                .toolbar {
                    if isDirty {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("取消") {
                                showDiscardConfirm = true
                            }
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") { saveEvent() }
                            .fontWeight(.semibold)
                            .disabled(!canSave)
                    }
                }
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
            Section {
                TextField("日程标题", text: $title)
                    .font(.title3)
                    .focused($isTitleFocused)
                    .submitLabel(.next)

                TextField(kind == .EXAM ? "考场 / 座位号" : "地点", text: $location)
            }

            Section {
                Picker("类型", selection: $kind) {
                    Text("日程").tag(EventKind.NORMAL)
                    Text("考试").tag(EventKind.EXAM)
                    Text("倒数日").tag(EventKind.COUNTDOWN)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(.init())
                .listRowSeparator(.hidden)
                .onChange(of: kind) { _, newKind in
                    if newKind == .COUNTDOWN {
                        allDay = true
                    }
                }
            }

            Section {
                if kind != .COUNTDOWN {
                    Toggle("全天", isOn: $allDay)
                }

                DatePicker(
                    kind == .COUNTDOWN ? "目标日期" : "开始",
                    selection: $startDate,
                    displayedComponents: (allDay || kind == .COUNTDOWN) ? [.date] : [.date, .hourAndMinute]
                )
                .onChange(of: startDate) { _, newStart in
                    if endDate < newStart {
                        endDate = (allDay || kind == .COUNTDOWN) ? newStart : newStart.addingTimeInterval(3600)
                    }
                }

                if kind != .COUNTDOWN {
                    DatePicker(
                        "结束",
                        selection: $endDate,
                        in: startDate...,
                        displayedComponents: allDay ? [.date] : [.date, .hourAndMinute]
                    )
                }

                if !allDay && kind != .COUNTDOWN {
                    LabeledContent("时长") {
                        durationMenu
                    }
                }
            }

            Section {
                Picker("重复", selection: repeatChoice) {
                    Text("永不").tag(0)
                    Text("每天").tag(1)
                    Text("每周").tag(2)
                    Text("每月").tag(3)
                    Text("每年").tag(4)
                }

                if repeatEnabled {
                    Stepper(value: $repeatInterval, in: 1...30) {
                        LabeledContent("间隔", value: "每 \(repeatInterval) \(freqUnit(repeatFreq))")
                            .monospacedDigit()
                    }

                    if repeatFreq == .WEEKLY {
                        weekdayPicker
                    }

                    Picker("结束重复", selection: $repeatEndMode) {
                        ForEach(RepeatEndMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }

                    switch repeatEndMode {
                    case .never:
                        EmptyView()
                    case .until:
                        DatePicker("截止日期", selection: $repeatUntilDate, displayedComponents: [.date])
                    case .count:
                        Stepper(value: $repeatCount, in: 1...200) {
                            LabeledContent("次数", value: "共 \(repeatCount) 次")
                                .monospacedDigit()
                        }
                    }
                }

                reminderPickerLink
            }

            Section {
                colorPicker

                HStack(spacing: 8) {
                    TextField("分类", text: $category)

                    Menu {
                        ForEach(Self.categoryPresets, id: \.self) { preset in
                            Button {
                                category = preset
                            } label: {
                                if category == preset {
                                    Label(preset, systemImage: "checkmark")
                                } else {
                                    Text(preset)
                                }
                            }
                        }
                        if !category.isEmpty {
                            Divider()
                            Button("清除分类", role: .destructive) {
                                category = ""
                            }
                        }
                    } label: {
                        Image(systemName: "tag")
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("选择常用分类")
                }
            }

            Section("备注") {
                TextField("备注", text: $note, axis: .vertical)
                    .lineLimit(3...8)
            }

            if existingEvent != nil {
                Section {
                    Button("删除日程", role: .destructive) {
                        showDeleteConfirm = true
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .gokeKeyboardDoneToolbar()
        .confirmationDialog("删除此日程？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("移入回收站", role: .destructive) {
                deleteEvent()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("可在回收站恢复")
        }
        .onAppear {
            loadIfNeeded()
        }
    }

    /// Single-select Repeat row (Apple Calendar parity) mapped onto `repeatEnabled` + `repeatFreq`.
    private var repeatChoice: Binding<Int> {
        Binding(
            get: {
                guard repeatEnabled else { return 0 }
                switch repeatFreq {
                case .DAILY: return 1
                case .WEEKLY: return 2
                case .MONTHLY: return 3
                case .YEARLY: return 4
                }
            },
            set: { choice in
                switch choice {
                case 1: repeatFreq = .DAILY
                case 2:
                    repeatFreq = .WEEKLY
                    if repeatWeekdays.isEmpty {
                        repeatWeekdays = [LocalDateTime.fromDate(startDate).dayOfWeek]
                    }
                case 3: repeatFreq = .MONTHLY
                case 4: repeatFreq = .YEARLY
                default: break
                }
                repeatEnabled = choice != 0
            }
        )
    }

    private var durationMenu: some View {
        let mins = Int(round(endDate.timeIntervalSince(startDate) / 60))
        return Menu {
            ForEach([30, 60, 90, 120], id: \.self) { minutes in
                Button {
                    endDate = startDate.addingTimeInterval(TimeInterval(minutes * 60))
                } label: {
                    if mins == minutes {
                        Label(durationLabel(minutes), systemImage: "checkmark")
                    } else {
                        Text(durationLabel(minutes))
                    }
                }
            }
        } label: {
            Text(durationLabel(mins))
                .monospacedDigit()
        }
    }

    private func durationLabel(_ minutes: Int) -> String {
        if minutes < 60 { return "\(max(0, minutes)) 分钟" }
        let h = minutes / 60
        let m = minutes % 60
        return m == 0 ? "\(h) 小时" : "\(h) 小时 \(m) 分钟"
    }

    private static let reminderPresets: [Int] = [0, 5, 10, 15, 30, 60, 1440]

    private var normalizedReminders: [Int] {
        Array(Set(remindMinutesList.filter { $0 >= 0 })).sorted()
    }

    private var allReminderOptions: [Int] {
        Array(Set(Self.reminderPresets + normalizedReminders)).sorted()
    }

    private var reminderSummary: String {
        let active = normalizedReminders
        guard !active.isEmpty else { return "不提醒" }
        return active.map(Self.formatReminderOffset).joined(separator: "、")
    }

    private static func formatReminderOffset(_ minutes: Int) -> String {
        if minutes <= 0 { return "准时" }
        if minutes < 60 { return "提前 \(minutes) 分钟" }
        if minutes % 1440 == 0 { return "提前 \(minutes / 1440) 天" }
        if minutes % 60 == 0 { return "提前 \(minutes / 60) 小时" }
        return "提前 \(minutes / 60) 小时 \(minutes % 60) 分钟"
    }

    private func toggleReminder(_ offset: Int) {
        var next = Set(remindMinutesList.filter { $0 >= 0 })
        if next.contains(offset) {
            next.remove(offset)
        } else {
            next.insert(offset)
        }
        remindMinutesList = next.sorted()
    }

    private var reminderPickerLink: some View {
        NavigationLink {
            List {
                Section {
                    ForEach(allReminderOptions, id: \.self) { offset in
                        let isSelected = normalizedReminders.contains(offset)
                        Button {
                            toggleReminder(offset)
                        } label: {
                            HStack {
                                Text(Self.formatReminderOffset(offset))
                                    .foregroundStyle(.primary)
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                        .fontWeight(.semibold)
                                }
                            }
                        }
                    }
                }
                if !normalizedReminders.isEmpty {
                    Section {
                        Button("不提醒", role: .destructive) {
                            remindMinutesList = []
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("提醒")
            .navigationBarTitleDisplayMode(.inline)
        } label: {
            LabeledContent("提醒", value: reminderSummary)
        }
    }

    private var weekdayPicker: some View {
        HStack(spacing: 4) {
            ForEach(1...7, id: \.self) { dow in
                Toggle(
                    Self.weekdayLabels[dow - 1],
                    isOn: Binding(
                        get: { repeatWeekdays.contains(dow) },
                        set: { isOn in
                            if isOn {
                                repeatWeekdays.insert(dow)
                            } else if repeatWeekdays.count > 1 {
                                repeatWeekdays.remove(dow)
                            }
                        }
                    )
                )
                .toggleStyle(.button)
                .buttonBorderShape(.circle)
                .controlSize(.small)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
        }
        .accessibilityLabel("星期")
    }

    private var selectedColorPair: CourseColorPair {
        theme.courseColors.first(where: { $0.index == colorIndex })
            ?? theme.courseColors.first
            ?? CourseColorPair.botanical[0]
    }

    private static func localizedColorName(for pair: CourseColorPair) -> String {
        switch pair.name {
        case "Sky": "天蓝"
        case "Mint": "薄荷"
        case "Iris": "鸢尾"
        case "Wheat": "麦穗"
        case "Peach": "蜜桃"
        case "Sage": "鼠尾草"
        case "Rose": "玫瑰"
        case "Mist": "雾蓝"
        default: pair.name
        }
    }

    private var colorPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("配色")
                Spacer()
                HStack(spacing: 6) {
                    Circle()
                        .fill(selectedColorPair.foreground)
                        .frame(width: 10, height: 10)
                    Text(Self.localizedColorName(for: selectedColorPair))
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 8), spacing: 6) {
                ForEach(theme.courseColors, id: \.index) { pair in
                    let selected = colorIndex == pair.index
                    Button {
                        colorIndex = pair.index
                    } label: {
                        ZStack {
                            Circle()
                                .fill(pair.background)
                                .frame(width: 30, height: 30)
                                .overlay(
                                    Circle()
                                        .strokeBorder(
                                            selected ? pair.foreground : pair.foreground.opacity(0.35),
                                            lineWidth: selected ? 2.5 : 1
                                        )
                                )
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(GokeTypography.caption.weight(.bold))
                                    .foregroundStyle(pair.foreground)
                            }
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("配色 \(Self.localizedColorName(for: pair))")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Persistence

    private func loadIfNeeded() {
        guard !didLoadInitialState else { return }
        didLoadInitialState = true

        if let existing = existingEvent {
            title = existing.title
            kind = existing.kind
            allDay = existing.allDay
            startDate = existing.start.toDate()
            endDate = existing.end.toDate()
            location = existing.location
            category = existing.category
            colorIndex = existing.colorIndex
            remindMinutesList = existing.effectiveRemindMinutes
            note = existing.note
            if let rule = existing.recurrence {
                repeatEnabled = true
                repeatFreq = rule.freq
                repeatInterval = max(1, rule.interval)
                repeatWeekdays = rule.byDays
                if let until = rule.until {
                    repeatEndMode = .until
                    repeatUntilDate = until.atStartOfDay().toDate()
                } else if let count = rule.count {
                    repeatEndMode = .count
                    repeatCount = max(1, count)
                } else {
                    repeatEndMode = .never
                }
            }
        } else if let draft {
            title = draft.title
            note = draft.note
            kind = draft.kind
            allDay = draft.allDay || draft.kind == .COUNTDOWN
            if let draftStart = draft.start {
                startDate = draftStart.toDate()
                if allDay {
                    let draftEnd = draft.end ?? draftStart.date.atTime(.endOfDay)
                    endDate = draftEnd.toDate()
                } else {
                    let draftEnd = draft.end ?? draftStart.addingHours(1)
                    endDate = draftEnd.toDate()
                }
                repeatWeekdays = [draftStart.date.dayOfWeek]
            } else {
                let baseDate = initialDate ?? LocalDate.today()
                let nowTime = LocalDateTime.now().time
                let nextHour = min(22, max(8, nowTime.hour + 1))
                let startLDT = baseDate.atTime(hour: nextHour, minute: 0)
                let endLDT = startLDT.addingHours(1)
                startDate = startLDT.toDate()
                endDate = endLDT.toDate()
                repeatWeekdays = [baseDate.dayOfWeek]
            }
            if !draft.remindMinutesList.isEmpty {
                remindMinutesList = Reminders.normalize(draft.remindMinutesList)
            }
            if let rule = draft.recurrence {
                repeatEnabled = true
                repeatFreq = rule.freq
                repeatInterval = max(1, rule.interval)
                if !rule.byDays.isEmpty {
                    repeatWeekdays = rule.byDays
                }
                if let until = rule.until {
                    repeatEndMode = .until
                    repeatUntilDate = until.atStartOfDay().toDate()
                } else if let count = rule.count {
                    repeatEndMode = .count
                    repeatCount = max(1, count)
                } else {
                    repeatEndMode = .never
                }
            }
            if draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                isTitleFocused = true
            }
        } else {
            kind = initialKind
            if initialKind == .COUNTDOWN {
                allDay = true
            }
            let baseDate = initialDate ?? LocalDate.today()
            let nowTime = LocalDateTime.now().time
            let nextHour = min(22, max(8, nowTime.hour + 1))
            let startLDT = baseDate.atTime(hour: nextHour, minute: 0)
            let endLDT = startLDT.addingHours(1)
            startDate = startLDT.toDate()
            endDate = endLDT.toDate()
            repeatWeekdays = [baseDate.dayOfWeek]
            isTitleFocused = true
        }
        baseline = signature
    }

    private func saveEvent() {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }

        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let rawStart = LocalDateTime.fromDate(startDate)
        let rawEnd = LocalDateTime.fromDate(endDate)

        let finalStart: LocalDateTime
        let finalEnd: LocalDateTime
        if allDay || kind == .COUNTDOWN {
            finalStart = rawStart.date.atStartOfDay()
            let endDay = kind == .COUNTDOWN ? rawStart.date : max(rawStart.date, rawEnd.date)
            finalEnd = endDay.atTime(.endOfDay)
        } else {
            finalStart = LocalDateTime(
                date: rawStart.date,
                time: LocalTime(hour: rawStart.hour, minute: rawStart.minute)
            )
            let candidateEnd = LocalDateTime(
                date: rawEnd.date,
                time: LocalTime(hour: rawEnd.hour, minute: rawEnd.minute)
            )
            finalEnd = candidateEnd > finalStart ? candidateEnd : finalStart.addingMinutes(30)
        }

        let recurrence: Recurrence?
        if repeatEnabled {
            let until: LocalDate? = repeatEndMode == .until ? LocalDateTime.fromDate(repeatUntilDate).date : nil
            let count: Int? = repeatEndMode == .count ? max(1, repeatCount) : nil
            let byDays: Set<Int> =
                repeatFreq == .WEEKLY
                ? (repeatWeekdays.isEmpty ? [finalStart.dayOfWeek] : repeatWeekdays)
                : []
            recurrence = Recurrence(
                freq: repeatFreq,
                interval: max(1, repeatInterval),
                byDays: byDays,
                until: until,
                count: count,
                exDates: existingEvent?.recurrence?.exDates ?? [],
                byMonths: existingEvent?.recurrence?.byMonths ?? []
            )
        } else {
            recurrence = nil
        }

        let trimmedLocation = location.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCategory = category.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedReminds = Reminders.normalize(remindMinutesList)

        let changeSet: ChangeSet
        let toastLabel: String
        if let existing = existingEvent {
            var updated = existing
            updated.title = trimmedTitle
            updated.start = finalStart
            updated.end = finalEnd
            updated.allDay = allDay || kind == .COUNTDOWN
            updated.location = trimmedLocation
            updated.note = trimmedNote
            updated.colorIndex = colorIndex
            updated.category = trimmedCategory
            updated.remindMinutes = normalizedReminds.first
            updated.remindMinutesList = normalizedReminds
            updated.recurrence = recurrence
            updated.kind = kind
            updated.updatedAt = nowMillis
            changeSet = ChangeSet(
                description: "更新日程「\(trimmedTitle)」",
                source: .MANUAL,
                createdAt: nowMillis,
                changes: [.modify(before: .event(existing), after: .event(updated))]
            )
            toastLabel = "已更新「\(trimmedTitle)」"
        } else {
            let created = Event(
                title: trimmedTitle,
                start: finalStart,
                end: finalEnd,
                allDay: allDay || kind == .COUNTDOWN,
                location: trimmedLocation,
                note: trimmedNote,
                colorIndex: colorIndex,
                category: trimmedCategory,
                remindMinutes: normalizedReminds.first,
                recurrence: recurrence,
                kind: kind,
                source: .MANUAL,
                updatedAt: nowMillis,
                remindMinutesList: normalizedReminds
            )
            changeSet = ChangeSet(
                description: "添加日程「\(trimmedTitle)」",
                source: .MANUAL,
                createdAt: nowMillis,
                changes: [.add(after: .event(created))]
            )
            toastLabel = "已添加「\(trimmedTitle)」"
        }

        Task {
            let ok = await actions.commit(changeSet, label: toastLabel)
            if ok {
                dismiss()
            }
        }
    }

    private func deleteEvent() {
        guard let existing = existingEvent else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let cs = ChangeSet(
            description: "删除日程「\(existing.title)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.remove(before: .event(existing))]
        )
        Task {
            let ok = await actions.commit(cs, label: "已删除「\(existing.title)」")
            if ok {
                dismiss()
            }
        }
    }

    private func freqUnit(_ freq: Freq) -> String {
        switch freq {
        case .DAILY: "天"
        case .WEEKLY: "周"
        case .MONTHLY: "月"
        case .YEARLY: "年"
        }
    }
}
