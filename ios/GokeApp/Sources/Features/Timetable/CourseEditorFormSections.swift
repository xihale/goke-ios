import Foundation
import GokeCore
import GokeShared
import SwiftUI

struct CourseConflictItem: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let detail: String
}

struct CourseConflictWarningSection: View {
    let conflicts: [CourseConflictItem]

    @Environment(\.gokeTheme) private var theme

    var body: some View {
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
    }
}

struct CourseBasicInfoSection<TrailingContent: View>: View {
    @Binding var name: String
    @Binding var teacher: String
    @Binding var kind: EventKind
    @Binding var remindPersistent: Bool
    var isNameFocused: FocusState<Bool>.Binding?
    var footer: String?
    private let trailingContent: TrailingContent

    @Environment(\.gokeTheme) private var theme

    init(
        name: Binding<String>, teacher: Binding<String>, kind: Binding<EventKind>,
        remindPersistent: Binding<Bool>, isNameFocused: FocusState<Bool>.Binding? = nil,
        footer: String? = nil, @ViewBuilder trailingContent: () -> TrailingContent
    ) {
        self._name = name
        self._teacher = teacher
        self._kind = kind
        self._remindPersistent = remindPersistent
        self.isNameFocused = isNameFocused
        self.footer = footer
        self.trailingContent = trailingContent()
    }

    var body: some View {
        Section {
            if let isNameFocused {
                TextField("课程名称", text: $name)
                    .font(.title3)
                    .focused(isNameFocused)
            } else {
                TextField("课程名称", text: $name)
                    .font(.title3)
            }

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

            trailingContent
        } header: {
            Text("基本信息")
        } footer: {
            if let footer {
                Text(footer)
            }
        }
    }
}

extension CourseBasicInfoSection where TrailingContent == EmptyView {
    init(
        name: Binding<String>, teacher: Binding<String>, kind: Binding<EventKind>,
        remindPersistent: Binding<Bool>, isNameFocused: FocusState<Bool>.Binding? = nil,
        footer: String? = nil
    ) {
        self.init(
            name: name, teacher: teacher, kind: kind, remindPersistent: remindPersistent,
            isNameFocused: isNameFocused, footer: footer, trailingContent: { EmptyView() }
        )
    }
}

struct CourseScheduleSection<TrailingContent: View>: View {
    let header: String
    @Binding var room: String
    @Binding var dayOfWeek: Int
    @Binding var startPeriod: Int
    @Binding var endPeriod: Int
    let periods: [PeriodTime]
    @Binding var remindMinutesList: [Int]
    @Binding var suppressReminder: Bool
    private let trailingContent: TrailingContent

    @Environment(\.gokeTheme) private var theme

    init(
        header: String, room: Binding<String>, dayOfWeek: Binding<Int>,
        startPeriod: Binding<Int>, endPeriod: Binding<Int>, periods: [PeriodTime],
        remindMinutesList: Binding<[Int]>, suppressReminder: Binding<Bool>,
        @ViewBuilder trailingContent: () -> TrailingContent
    ) {
        self.header = header
        self._room = room
        self._dayOfWeek = dayOfWeek
        self._startPeriod = startPeriod
        self._endPeriod = endPeriod
        self.periods = periods
        self._remindMinutesList = remindMinutesList
        self._suppressReminder = suppressReminder
        self.trailingContent = trailingContent()
    }

    private var normalizedReminders: [Int] { Reminders.normalize(remindMinutesList) }

    private var reminderSummary: String {
        if suppressReminder { return "不提醒" }
        let normalized = normalizedReminders
        if normalized.isEmpty { return "跟随全局" }
        return normalized.map { "课前 \($0) 分钟" }.joined(separator: "、")
    }

    var body: some View {
        Section(header) {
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
                        if !suppressReminder && normalizedReminders.isEmpty {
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
                        let isOn = !suppressReminder && normalizedReminders.contains(mins)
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

            trailingContent
        }
    }
}

extension CourseScheduleSection where TrailingContent == EmptyView {
    init(
        header: String, room: Binding<String>, dayOfWeek: Binding<Int>,
        startPeriod: Binding<Int>, endPeriod: Binding<Int>, periods: [PeriodTime],
        remindMinutesList: Binding<[Int]>, suppressReminder: Binding<Bool>
    ) {
        self.init(
            header: header, room: room, dayOfWeek: dayOfWeek, startPeriod: startPeriod,
            endPeriod: endPeriod, periods: periods, remindMinutesList: remindMinutesList,
            suppressReminder: suppressReminder, trailingContent: { EmptyView() }
        )
    }
}

struct CourseWeeksSection: View {
    var header: String = "上课周次"
    @Binding var selectedWeeks: Set<Int>
    let totalWeeks: Int
    var currentWeek: Int?

    @Environment(\.gokeTheme) private var theme

    var body: some View {
        Section {
            WeekPresetStrip(
                options: [
                    WeekPresetOption(title: "全选", weeks: WeekSets.all(totalWeeks)),
                    WeekPresetOption(title: "1–16周", weeks: WeekSets.range(1, min(16, totalWeeks))),
                    WeekPresetOption(title: "单周", weeks: WeekSets.odd(totalWeeks)),
                    WeekPresetOption(title: "双周", weeks: WeekSets.even(totalWeeks)),
                ],
                selectedWeeks: selectedWeeks,
                onSelect: { selectedWeeks = $0 }
            )

            WeekRangeTrack(
                selectedWeeks: selectedWeeks,
                totalWeeks: totalWeeks,
                currentWeek: currentWeek,
                onChange: { selectedWeeks = $0 }
            )

            if !selectedWeeks.isEmpty {
                Button("清空", role: .destructive) {
                    selectedWeeks = []
                }
                .frame(maxWidth: .infinity)
            }
        } header: {
            Text(header)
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
}

struct CourseColorPaletteSection: View {
    @Binding var colorIndex: Int

    @Environment(\.gokeTheme) private var theme

    var body: some View {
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
    }
}
