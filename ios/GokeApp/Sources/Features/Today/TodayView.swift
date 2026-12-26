import Foundation
import GokeCore
import GokeShared
import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

// MARK: - Native List Helpers & Shared Controls

/// Reminders-style circular completion control (44pt hit target, 24pt glyph).
struct GokeReminderCheck: View {
    let isDone: Bool
    let tint: Color
    let label: String
    let simplifyMotion: Bool
    let onToggle: () -> Void

    @ScaledMetric(relativeTo: .title2) private var glyph: CGFloat = 24

    var body: some View {
        Button(action: onToggle) {
            Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                .font(.system(size: glyph, weight: .light))
                .foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: simplifyMotion ? false : isDone)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isDone ? "已完成" : "未完成")
        .accessibilityAddTraits(isDone ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Shared Agenda & Task Row Views

/// Unified agenda row: Apple Calendar style event rows (time column, 3pt colour bar, title + location)
/// for courses/events/time blocks, and Apple Reminders style rows (circle check) for due tasks.
struct GokeAgendaRow: View {
    let item: AgendaItem
    let now: LocalDateTime
    let showTeacher: Bool
    let listColors: [String: Int]
    let onOpenCourse: (CourseOccurrence) -> Void
    let onOpenEvent: (String) -> Void
    var onEditEvent: ((String) -> Void)?
    let onOpenTask: (String) -> Void
    let onToggleTask: (GokeTask, Bool) -> Void
    var onRescheduleTask: ((String) -> Void)?

    @Environment(\.gokeTheme) private var theme

    var body: some View {
        switch item {
        case .course(let occ):
            let phase = CourseProgress.phase(start: occ.start, end: occ.end, now: now)
            let rawRoom = TodayFormatters.smartFoldRoom(occ.room)
            let roomText: String =
                if occ.course.isExam {
                    JxfwSyncMapper.formatExamLocation(
                        location: rawRoom,
                        note: occ.course.note,
                        seatSuffix: "号"
                    ) ?? rawRoom
                } else {
                    rawRoom
                }
            let examDisplay: JxfwSyncMapper.ExamDisplay? =
                occ.course.isExam
                ? JxfwSyncMapper.splitExamDisplay(occ.course.name, fallbackBadge: "考试")
                : nil
            let tag: String? = {
                switch (examDisplay, occ.rescheduled) {
                case (let ed?, true): return "\(ed.badgeFull) · 调课"
                case (let ed?, false): return ed.badgeFull
                case (nil, true): return "调课"
                case (nil, false): return nil
                }
            }()
            let subtitle = [roomText, showTeacher ? occ.course.teacher : ""]
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .joined(separator: " · ")
            let pair = theme.courseColor(index: occ.course.colorIndex)

            GokeAgendaRowShell(
                time: occ.start.time.description,
                endTime: occ.end.time.description,
                barColor: pair.barColor,
                progressPair: pair,
                title: examDisplay?.title ?? occ.course.name,
                subtitle: subtitle,
                phase: phase,
                tag: tag,
                onTap: { onOpenCourse(occ) }
            )

        case .event(let event, let start, let end, let allDay):
            let phase: TimePhase =
                allDay
                ? .upcoming
                : CourseProgress.phase(start: start, end: end, now: now)
            let timeLabel = allDay ? "全天" : start.time.description
            let endLabel = (!allDay && end > start) ? end.time.description : nil
            let examDisplay: JxfwSyncMapper.ExamDisplay? =
                event.kind == .EXAM
                ? JxfwSyncMapper.splitExamDisplay(event.title, fallbackBadge: "考试")
                : nil
            let kindTag: String? =
                switch event.kind {
                case .EXAM: examDisplay?.badgeFull ?? "考试"
                case .COUNTDOWN: "倒数日"
                case .SHIFT: "排班"
                case .NORMAL: nil
                }
            let pair = theme.courseColor(index: event.colorIndex)

            GokeAgendaRowShell(
                time: timeLabel,
                endTime: endLabel,
                barColor: pair.barColor,
                progressPair: pair,
                title: examDisplay?.title ?? event.title,
                subtitle: TodayFormatters.smartFoldRoom(event.location),
                phase: phase,
                tag: kindTag,
                onTap: { onOpenEvent(event.id) }
            )
            .gokeZoomSource(id: "event-\(event.id)")
            .contextMenu {
                Button {
                    (onEditEvent ?? onOpenEvent)(event.id)
                } label: {
                    Label("编辑", systemImage: "pencil")
                }
            }

        case .subscribedEvent(let event, let start, let end, let allDay, _, let subscriptionTitle):
            let phase: TimePhase =
                allDay
                ? .upcoming
                : CourseProgress.phase(start: start, end: end, now: now)
            let timeLabel = allDay ? "全天" : start.time.description
            let endLabel = (!allDay && end > start) ? end.time.description : nil
            let pair = theme.courseColor(index: event.colorIndex)
            let trimmedSource = subscriptionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let sourceTag = trimmedSource.isEmpty ? "只读" : "\(trimmedSource) · 只读"

            GokeAgendaRowShell(
                time: timeLabel,
                endTime: endLabel,
                barColor: pair.barColor,
                progressPair: pair,
                title: event.title,
                subtitle: TodayFormatters.smartFoldRoom(event.location),
                phase: phase,
                tag: sourceTag,
                onTap: { onOpenEvent(event.id) }
            )

        case .task(let task, let due, let hasTime):
            let listColor: Color? = task.listId
                .flatMap { listColors[$0] }
                .map { theme.courseColor(index: $0).barColor }
            GokeTaskRow(
                task: task,
                subtitle: hasTime ? due.time.description : nil,
                listColor: listColor,
                onToggle: { onToggleTask(task, !task.done) },
                onOpen: { onOpenTask(task.id) }
            )
            .gokeZoomSource(id: "todo-\(task.id)")
            .contextMenu {
                Button {
                    onToggleTask(task, !task.done)
                } label: {
                    Label(
                        task.done ? "取消完成" : "完成",
                        systemImage: task.done ? "arrow.uturn.backward.circle" : "checkmark.circle"
                    )
                }
                if let onRescheduleTask {
                    Button {
                        onRescheduleTask(task.id)
                    } label: {
                        Label("改期", systemImage: "calendar.badge.clock")
                    }
                }
                Button {
                    onOpenTask(task.id)
                } label: {
                    Label("编辑", systemImage: "pencil")
                }
            }

        case .block(let task, let start, let end):
            let colorIndex = task.listId.flatMap { listColors[$0] } ?? 1
            let pair = theme.courseColor(index: colorIndex)
            let phase: TimePhase =
                task.done
                ? .finished
                : CourseProgress.phase(start: start, end: end, now: now)
            let isExamBlock = task.extra["kind"] == EventKind.EXAM.rawValue
            let examDisplay: JxfwSyncMapper.ExamDisplay? =
                isExamBlock
                ? JxfwSyncMapper.splitExamDisplay(task.title, fallbackBadge: "考试")
                : nil
            let kindTag: String? =
                switch task.extra["kind"] {
                case EventKind.EXAM.rawValue: examDisplay?.badgeFull ?? "考试"
                case EventKind.COUNTDOWN.rawValue: "倒数日"
                case EventKind.SHIFT.rawValue: "排班"
                default: nil
                }
            let rawLocation = task.extra["location"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let location = TodayFormatters.smartFoldRoom(rawLocation)

            GokeAgendaRowShell(
                time: start.time.description,
                endTime: end > start ? end.time.description : nil,
                barColor: pair.barColor,
                progressPair: pair,
                title: examDisplay?.title ?? task.title,
                subtitle: location,
                phase: phase,
                tag: kindTag,
                onTap: { onOpenTask(task.id) }
            )
            .gokeZoomSource(id: "todo-\(task.id)")
            .contextMenu {
                Button {
                    onToggleTask(task, !task.done)
                } label: {
                    Label(
                        task.done ? "取消完成" : "完成",
                        systemImage: task.done ? "arrow.uturn.backward.circle" : "checkmark.circle"
                    )
                }
                if let onRescheduleTask {
                    Button {
                        onRescheduleTask(task.id)
                    } label: {
                        Label("改期", systemImage: "calendar.badge.clock")
                    }
                }
                Button {
                    onOpenTask(task.id)
                } label: {
                    Label("编辑", systemImage: "pencil")
                }
            }
        }
    }
}

/// Apple Calendar style event row: start/end time column, crisp 3pt vertical colour bar,
/// `.body` title with `.subheadline` secondary location, optional plain secondary kind tag.
/// Finished items fade; the ongoing item tints its start time with the accent colour.
struct GokeAgendaRowShell: View {
    let time: String
    let endTime: String?
    let barColor: Color
    var progressPair: CourseColorPair?
    let title: String
    let subtitle: String
    let phase: TimePhase
    let tag: String?
    let onTap: () -> Void

    @ScaledMetric(relativeTo: .subheadline) private var timeColumnWidth: CGFloat = 46

    var body: some View {
        let finished = phase == .finished
        let ongoing = phase.isOngoing
        Button(action: onTap) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(time)
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(ongoing ? Color.accentColor : (finished ? Color.secondary : Color.primary))
                        .lineLimit(1)
                    if let endTime {
                        Text(endTime)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(width: timeColumnWidth, alignment: .leading)

                Capsule()
                    .fill(finished ? barColor.opacity(0.45) : barColor)
                    .frame(width: 3)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(finished ? Color.secondary : Color.primary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let tag, !tag.isEmpty {
                    Text(tag)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .background {
                if case .ongoing(let progress) = phase, let progressPair {
                    RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous)
                        .fill(progressPair.horizontalProgressWipeGradient(progress: progress))
                        .padding(.horizontal, -6)
                        .padding(.vertical, -2)
                }
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
    }
}

/// Apple Reminders style row: circle check, `.body` title, `.subheadline` secondary metadata.
struct GokeTaskRow: View {
    let task: GokeTask
    let subtitle: String?
    var subtitleColor: Color?
    var listColor: Color?
    let onToggle: () -> Void
    let onOpen: () -> Void

    @Environment(\.gokeTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.gokePerformance) private var performance

    var body: some View {
        let simplify = reduceMotion || performance.shouldSimplifyMotion
        let tint: Color =
            task.done
            ? (listColor ?? Color.accentColor)
            : (theme.priorityColor(task.priority) ?? listColor ?? Color.secondary)

        HStack(alignment: .center, spacing: 8) {
            GokeReminderCheck(
                isDone: task.done,
                tint: tint,
                label: task.done ? "标为未完成：\(task.title)" : "完成：\(task.title)",
                simplifyMotion: simplify,
                onToggle: onToggle
            )

            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 2) {
                    let examDisplay: JxfwSyncMapper.ExamDisplay? =
                        task.isExam
                        ? JxfwSyncMapper.splitExamDisplay(task.title, fallbackBadge: "考试")
                        : nil
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(examDisplay?.title ?? task.title)
                            .font(.body)
                            .foregroundStyle(task.done ? Color.secondary : Color.primary)
                            .strikethrough(task.done, color: .secondary)
                            .lineLimit(2)
                            .truncationMode(.tail)
                        if let examDisplay {
                            Text(examDisplay.badgeFull)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(theme.secondary)
                                .lineLimit(1)
                        }
                    }

                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(task.done ? Color.secondary : (subtitleColor ?? Color.secondary))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 16))
        .animation(GokeMotion.press(reduceMotion: simplify), value: task.done)
    }
}

/// Legacy Event detail sheet matching Android `Rows.kt:EventDetailSheet` with `"转为待办"` & `"删除"`.
struct GokeEventDetailSheet: View {
    let event: Event
    let snapshot: AppSnapshot
    let onDismiss: () -> Void
    var onEdit: (() -> Void)?
    let onOpenConvertedTask: (String) -> Void
    var readOnly: Bool = false
    var subscriptionTitle: String?
    var onManageSubscriptions: (() -> Void)?

    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @State private var isWorking: Bool = false
    @State private var showConvertConfirm: Bool = false
    @State private var showDeleteConfirm: Bool = false

    private var timeText: String {
        let startDay = event.start.date
        let endDay = event.end.date
        let startLabel = "\(startDay.month)月\(startDay.day)日 \(TodayFormatters.weekdayLabel(startDay.dayOfWeek))"
        let endLabel = "\(endDay.month)月\(endDay.day)日 \(TodayFormatters.weekdayLabel(endDay.dayOfWeek))"
        if event.allDay {
            let range = startDay == endDay ? startLabel : "\(startLabel) – \(endLabel)"
            return "\(range) · 全天"
        } else if startDay == endDay {
            return "\(startLabel) \(event.start.time.description)–\(event.end.time.description)"
        } else {
            return "\(startLabel) \(event.start.time.description) – \(endLabel) \(event.end.time.description)"
        }
    }

    private var kindLabel: String? {
        switch event.kind {
        case .EXAM: "考试"
        case .COUNTDOWN: "倒数日"
        case .SHIFT: "排班"
        case .NORMAL: nil
        }
    }

    private var recurrenceLabel: String? {
        guard let r = event.recurrence else { return nil }
        let unit: String =
            switch r.freq {
            case .DAILY: "天"
            case .WEEKLY: "周"
            case .MONTHLY: "月"
            case .YEARLY: "年"
            }
        let base = r.interval <= 1 ? "每\(unit)" : "每 \(r.interval) \(unit)"
        if let until = r.until {
            return
                "\(base) · 截止 \(until.year)-\(String(format: "%02d", until.month))-\(String(format: "%02d", until.day))"
        }
        return base
    }

    var body: some View {
        let pair = theme.courseColor(index: event.colorIndex)
        let trimmedLocation = event.location.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNote = event.note.trimmingCharacters(in: .whitespacesAndNewlines)

        NavigationStack {
            List {
                Section {
                    HStack(alignment: .center, spacing: 10) {
                        Capsule()
                            .fill(pair.foreground)
                            .frame(width: 3, height: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(event.title)
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text(timeText)
                                .font(.subheadline)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }

                    if readOnly {
                        let sourceLabel = subscriptionTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        LabeledContent("订阅来源", value: sourceLabel.isEmpty ? "URL 订阅" : sourceLabel)
                        LabeledContent("状态", value: "只读")
                    }
                    if let kindLabel {
                        LabeledContent("类型", value: kindLabel)
                    }
                    if !trimmedLocation.isEmpty {
                        LabeledContent("地点", value: trimmedLocation)
                    }
                    if let recurrenceLabel {
                        LabeledContent("重复", value: recurrenceLabel)
                    }
                }

                if !trimmedNote.isEmpty {
                    Section("备注") {
                        Text(trimmedNote)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                if readOnly {
                    Section {
                        Text("此日程来自外部 ICS 订阅，为只读展示，将在下次刷新时自动同步更新。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if let onManageSubscriptions {
                            Button {
                                onManageSubscriptions()
                            } label: {
                                Label("管理日历订阅", systemImage: "arrow.triangle.2.circlepath")
                            }
                        }
                    }
                } else {
                    Section {
                        Button {
                            showConvertConfirm = true
                        } label: {
                            Label("转为待办", systemImage: "checklist")
                        }
                        .disabled(isWorking)

                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Label("删除日程", systemImage: "trash")
                        }
                        .disabled(isWorking)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("日程详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if #available(iOS 26.0, *) {
                        Button(role: .close, action: onDismiss)
                    } else {
                        Button("关闭", action: onDismiss)
                    }
                }
                if !readOnly, let onEdit {
                    ToolbarItem(placement: .primaryAction) {
                        Button("编辑") {
                            onEdit()
                            onDismiss()
                        }
                        .fontWeight(.semibold)
                    }
                }
            }
            .confirmationDialog("将此日程转为待办？", isPresented: $showConvertConfirm, titleVisibility: .visible) {
                Button("转为待办") {
                    guard !isWorking else { return }
                    isWorking = true
                    Task {
                        let newId = UUID().uuidString.lowercased()
                        let nextOrder = (snapshot.tasks.map(\.sortOrder).max() ?? 0) + 1
                        let converted = Self.convertEventToTask(event, id: newId, sortOrder: nextOrder)
                        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
                        let cs = ChangeSet(
                            description: "转为待办",
                            source: .MANUAL,
                            createdAt: nowMillis,
                            changes: [
                                .add(after: .task(converted)),
                                .remove(before: .event(event)),
                            ]
                        )
                        let ok = await actions.commit(cs, label: "已转为待办", undoable: true)
                        if ok {
                            onOpenConvertedTask(newId)
                            onDismiss()
                        } else {
                            isWorking = false
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("原日程将移入回收站并创建一条待办，可通过撤销恢复。")
            }
            .confirmationDialog("删除此日程？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("移入回收站", role: .destructive) {
                    guard !isWorking else { return }
                    isWorking = true
                    Task {
                        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
                        let desc = "删除「\(event.title)」"
                        let cs = ChangeSet(
                            description: desc,
                            source: .MANUAL,
                            createdAt: nowMillis,
                            changes: [.remove(before: .event(event))]
                        )
                        let ok = await actions.commit(cs, label: desc)
                        if ok {
                            onDismiss()
                        } else {
                            isWorking = false
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("可在回收站恢复")
            }
        }
    }

    /// Mirrors Android `Unify.eventToTask(e, id, sortOrder)`.
    private static func convertEventToTask(_ e: Event, id: String, sortOrder: Int) -> GokeTask {
        let timed = !e.allDay
        let location = e.location.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawMinutes = Int(e.start.secondsUntil(e.end) / 60)
        let minutes = min(24 * 60, max(15, rawMinutes))

        var tags: [String] = []
        switch e.kind {
        case .EXAM: tags.append("考试")
        case .COUNTDOWN: tags.append("倒数日")
        case .SHIFT: tags.append("排班")
        case .NORMAL: break
        }
        let cat = e.category.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cat.isEmpty && !tags.contains(cat) {
            tags.append(cat)
        }

        var extra: [String: String] = [:]
        if e.kind == .EXAM || e.kind == .COUNTDOWN {
            extra["kind"] = e.kind.rawValue
            extra["checkable"] = "false"
        }
        if !location.isEmpty {
            extra["location"] = location
        }

        let reminders = e.effectiveRemindMinutes
        return GokeTask(
            id: id,
            title: e.title,
            note: e.note.trimmingCharacters(in: .whitespacesAndNewlines),
            listId: nil,
            tags: tags,
            priority: 0,
            startDate: nil,
            due: timed ? e.end : e.start.date.atTime(LocalTime(hour: 23, minute: 59)),
            dueHasTime: timed,
            estimateMinutes: nil,
            done: false,
            doneAt: nil,
            dropped: false,
            parentId: nil,
            repeat: e.recurrence,
            remindMinutes: reminders.first,
            remindPersistent: false,
            courseId: nil,
            dueBeforeNextClass: false,
            blockStart: timed ? e.start : nil,
            blockMinutes: timed ? minutes : nil,
            sortOrder: sortOrder,
            source: e.source,
            extra: extra,
            attachments: [],
            updatedAt: Int64(Date().timeIntervalSince1970 * 1000),
            deletedAt: nil,
            userId: e.userId,
            remindMinutesList: reminders
        )
    }
}

// MARK: - Today Precomputed Snapshot (Zero ViewModels)

private struct TodayDisplaySnapshot: Equatable, Sendable {
    let date: LocalDate
    let actualToday: LocalDate
    let dayOffset: Int
    let now: LocalDateTime
    let currentWeekLabel: String
    let relativeLabel: String?
    let courseCount: Int
    let eventCount: Int
    let taskTotal: Int
    let taskDone: Int
    let taskProgress: Double
    let allDone: Bool
    let dayQuiet: Bool
    let dayEmpty: Bool
    let nextToday: AgendaItem?
    let nextUp: NextUp?
    let overdue: [GokeTask]
    let overdueEffectiveDues: [String: LocalDateTime]
    let pendingItems: [AgendaItem]
    let doneItems: [AgendaItem]
    let listColors: [String: Int]

    var isToday: Bool { date == actualToday }

    var headerTitle: String {
        let wd = TodayFormatters.weekdayLabel(date.dayOfWeek)
        if date.year != actualToday.year {
            return "\(date.year)年\(date.month)月\(date.day)日 \(wd)"
        }
        return "\(date.month)月\(date.day)日 \(wd)"
    }

    var headerSubtitle: String {
        [relativeLabel, currentWeekLabel.isEmpty ? nil : currentWeekLabel]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    var summaryText: String {
        if allDone {
            return "都做完了"
        }
        let classPart: String =
            if courseCount == 0 {
                isToday ? "今日无课" : "当日无课"
            } else {
                "\(courseCount) 节课"
            }
        let remaining = max(0, taskTotal - taskDone)
        if remaining > 0 {
            return "\(classPart) · 还剩 \(remaining) 项"
        }
        return classPart
    }

    var nextLine: String? {
        guard isToday else { return nil }
        if let nextToday {
            switch nextToday {
            case .course(let occ):
                let kindPrefix = (occ.course.isExam && !occ.course.name.contains("考试")) ? "考试 · " : ""
                let room = TodayFormatters.smartFoldRoom(occ.room)
                let roomSuffix = room.isEmpty ? "" : " · \(room)"
                return
                    "\(kindPrefix)下一节 · \(occ.start.time.description)–\(occ.end.time.description) \(occ.course.name)\(roomSuffix)"

            case .event(let event, let start, let end, let allDay):
                let kindPrefix = event.kind == .EXAM ? "考试 · " : ""
                let loc = TodayFormatters.smartFoldRoom(event.location)
                let locSuffix = loc.isEmpty ? "" : " · \(loc)"
                let timeText: String =
                    if !allDay && end > start {
                        "\(start.time.description)–\(end.time.description)"
                    } else if allDay {
                        "全天"
                    } else {
                        start.time.description
                    }
                return "下一项 · \(kindPrefix)\(timeText) \(event.title)\(locSuffix)"

            case .subscribedEvent(let event, let start, let end, let allDay, _, _):
                let loc = TodayFormatters.smartFoldRoom(event.location)
                let locSuffix = loc.isEmpty ? "" : " · \(loc)"
                let timeText: String =
                    if !allDay && end > start {
                        "\(start.time.description)–\(end.time.description)"
                    } else if allDay {
                        "全天"
                    } else {
                        start.time.description
                    }
                return "下一项 · \(timeText) \(event.title)\(locSuffix)"

            case .block(let task, let start, let end):
                let isExam = task.extra["kind"] == EventKind.EXAM.rawValue
                let kindPrefix = (isExam && !task.title.contains("考试")) ? "考试 · " : ""
                let rawLoc = task.extra["location"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let loc = TodayFormatters.smartFoldRoom(rawLoc)
                let locSuffix = loc.isEmpty ? "" : " · \(loc)"
                let timeText =
                    end > start
                    ? "\(start.time.description)–\(end.time.description)"
                    : start.time.description
                return "下一项 · \(kindPrefix)\(timeText) \(task.title)\(locSuffix)"

            case .task:
                break
            }
        }
        if let occ = nextUp?.occurrence {
            let kindPrefix = (occ.course.isExam && !occ.course.name.contains("考试")) ? "考试 · " : ""
            let dayText = TodayFormatters.shortRelativeDay(from: actualToday, to: occ.date)
            let room = TodayFormatters.smartFoldRoom(occ.room)
            let roomSuffix = room.isEmpty ? "" : " · \(room)"
            return
                "\(kindPrefix)下一节 · \(dayText) \(occ.start.time.description)–\(occ.end.time.description) \(occ.course.name)\(roomSuffix)"
        }
        return nil
    }

    var dueBeforeClassLine: String? {
        guard isToday, let up = nextUp, !up.tasks.isEmpty else { return nil }
        let matchesNext: Bool = {
            guard let nextToday else { return true }
            if case .course(let occ) = nextToday,
                occ.course.id == up.occurrence.course.id,
                occ.date == up.occurrence.date
            {
                return true
            }
            return up.occurrence.date == actualToday
        }()
        guard matchesNext else { return nil }
        let joined = up.tasks.map(\.title).joined(separator: "、")
        return "课前要交：\(joined)"
    }

    static func build(
        liveSnapshot live: AppSnapshot,
        defaultBlockMinutes: Int,
        now: LocalDateTime,
        dayOffset: Int,
        subscribedEvents: [SubscribedEvent] = []
    ) -> TodayDisplaySnapshot {
        let actualToday = now.date
        let targetDate = actualToday.addingDays(dayOffset)
        let isToday = targetDate == actualToday

        let semester = live.currentSemester
        let weekLabel: String = {
            guard let semester else { return "" }
            let w = SemesterCalendar(semester: semester).weekOf(targetDate)
            if w < 1 { return "未开学" }
            if w > semester.totalWeeks { return "已结课" }
            return "第\(w)周"
        }()

        let relLabel: String? =
            switch dayOffset {
            case 0: nil
            case -1: "昨天"
            case 1: "明天"
            case ..<(-1): "\(-dayOffset) 天前"
            default: "\(dayOffset) 天后"
            }

        let listColors = Dictionary(uniqueKeysWithValues: live.lists.map { ($0.id, $0.colorIndex) })
        let items = AgendaEngine.forDay(
            snapshot: live,
            date: targetDate,
            defaultBlockMinutes: defaultBlockMinutes,
            subscribedEvents: subscribedEvents
        )

        var overdueEffectiveDues: [String: LocalDateTime] = [:]
        let overdue: [GokeTask]
        if isToday {
            let courseIndex = semester.map {
                CourseOccurrenceIndex(semester: $0, courses: live.courses, exceptions: live.exceptions)
            }
            var overdueCandidates: [GokeTask] = []
            for task in TaskLogic.topLevel(live.tasks) {
                let resolvedDue = TaskLogic.effectiveDue(task: task, index: courseIndex, now: now)
                if TaskLogic.isOverdue(task, due: resolvedDue, now: now) {
                    overdueCandidates.append(task)
                    if let resolvedDue {
                        overdueEffectiveDues[task.id] = resolvedDue
                    }
                }
            }
            overdue = overdueCandidates.sorted { lhs, rhs in
                let ld = overdueEffectiveDues[lhs.id]
                let rd = overdueEffectiveDues[rhs.id]
                if (ld == nil) != (rd == nil) { return ld != nil }
                if let ld, let rd, ld != rd { return ld < rd }
                if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
                return lhs.sortOrder < rhs.sortOrder
            }
        } else {
            overdue = []
        }
        let overdueIds = Set(overdue.map(\.id))

        let timeline = items.filter { item in
            switch item {
            case .task(let t, _, _):
                return !overdueIds.contains(t.id)
            default:
                return true
            }
        }

        func isDoneItem(_ item: AgendaItem) -> Bool {
            switch item {
            case .task(let t, _, _): return t.done
            case .block(let t, _, _): return t.done
            default: return false
            }
        }

        let pendingItems = timeline.filter { !isDoneItem($0) }
        let doneItems = timeline.filter { isDoneItem($0) }

        var dayTaskIds = Set<String>()
        var doneTaskIds = Set<String>()
        var courseCount = 0
        var eventCount = 0
        var doneCount = 0

        for item in items {
            switch item {
            case .course(let occ):
                courseCount += 1
                if occ.end < now { doneCount += 1 }
            case .event(_, _, let end, let allDay):
                eventCount += 1
                if !allDay && end < now { doneCount += 1 }
            case .subscribedEvent(_, _, let end, let allDay, _, _):
                eventCount += 1
                if !allDay && end < now { doneCount += 1 }
            case .task(let t, _, _):
                dayTaskIds.insert(t.id)
                if t.done {
                    doneTaskIds.insert(t.id)
                    doneCount += 1
                }
            case .block(let t, _, let end):
                dayTaskIds.insert(t.id)
                if t.done { doneTaskIds.insert(t.id) }
                if t.done || end < now { doneCount += 1 }
            }
        }

        let taskTotal = dayTaskIds.union(overdueIds).count
        let taskDone = doneTaskIds.count
        let taskProgress = taskTotal == 0 ? 0.0 : Double(taskDone) / Double(taskTotal)

        let nextToday: AgendaItem? =
            if !isToday {
                nil
            } else {
                items.first { item in
                    switch item {
                    case .course(let occ): return occ.end > now
                    case .event(_, _, let end, let allDay): return !allDay && end > now
                    case .subscribedEvent(_, _, let end, let allDay, _, _): return !allDay && end > now
                    case .block(let t, _, let end): return !t.done && end > now
                    case .task: return false
                    }
                }
            }

        let nextUp = isToday ? NextUps.find(snapshot: live, now: now) : nil
        let allDone = !items.isEmpty && doneCount == items.count && overdue.isEmpty
        let dayEmpty = timeline.isEmpty && overdue.isEmpty
        let dayQuiet = courseCount == 0 && eventCount == 0 && taskTotal == 0

        return TodayDisplaySnapshot(
            date: targetDate,
            actualToday: actualToday,
            dayOffset: dayOffset,
            now: now,
            currentWeekLabel: weekLabel,
            relativeLabel: relLabel,
            courseCount: courseCount,
            eventCount: eventCount,
            taskTotal: taskTotal,
            taskDone: taskDone,
            taskProgress: taskProgress,
            allDone: allDone,
            dayQuiet: dayQuiet,
            dayEmpty: dayEmpty,
            nextToday: nextToday,
            nextUp: nextUp,
            overdue: overdue,
            overdueEffectiveDues: overdueEffectiveDues,
            pendingItems: pendingItems,
            doneItems: doneItems,
            listColors: listColors
        )
    }
}

private struct TodayRecomputeBaseKey: Equatable {
    let snapshotRevision: UInt64
    let subscriptionRevision: UInt64
    let defaultBlockMinutes: Int
    let today: LocalDate
    let pageAnchorDate: LocalDate
}

private struct TodayRecomputeKey: Equatable {
    let base: TodayRecomputeBaseKey
    let pageOffset: Int
}

private struct TodayPagerReloadToken: Equatable {
    let base: TodayRecomputeBaseKey
    let isLiveTodayVisible: Bool
    let shouldTickLiveToday: Bool
    let expandedDoneDates: Set<LocalDate>
    let scrollToTopToken: Int
    let scrollToTopTargetOffset: Int
    let showTeacher: Bool
    let deferredExamKeys: Set<String>
    let dismissedAutoDeferredExamKeys: Set<String>
}

@MainActor
private final class TodayPageCacheBox {
    private var baseKey: TodayRecomputeBaseKey?
    private var pages: [Int: TodayDisplaySnapshot] = [:]

    func clear() {
        baseKey = nil
        pages.removeAll(keepingCapacity: true)
    }

    func display(
        for pageOffset: Int,
        actualDayOffset: Int,
        key: TodayRecomputeBaseKey,
        liveSnapshot: AppSnapshot,
        subscribedEvents: [SubscribedEvent],
        now: LocalDateTime
    ) -> TodayDisplaySnapshot {
        if baseKey != key {
            baseKey = key
            pages.removeAll(keepingCapacity: true)
        }
        if let cached = pages[pageOffset] {
            return cached
        }
        let built = TodayDisplaySnapshot.build(
            liveSnapshot: liveSnapshot,
            defaultBlockMinutes: key.defaultBlockMinutes,
            now: now,
            dayOffset: actualDayOffset,
            subscribedEvents: subscribedEvents
        )
        pages[pageOffset] = built
        return built
    }

    func prewarm(
        offsets: [Int],
        anchorDeltaFromToday: Int,
        key: TodayRecomputeBaseKey,
        liveSnapshot: AppSnapshot,
        subscribedEvents: [SubscribedEvent],
        now: LocalDateTime
    ) {
        if baseKey != key {
            baseKey = key
            pages.removeAll(keepingCapacity: true)
        }
        for offset in offsets where pages[offset] == nil {
            pages[offset] = TodayDisplaySnapshot.build(
                liveSnapshot: liveSnapshot,
                defaultBlockMinutes: key.defaultBlockMinutes,
                now: now,
                dayOffset: anchorDeltaFromToday + offset,
                subscribedEvents: subscribedEvents
            )
        }
        let keep = Set(offsets)
        if pages.count > keep.count + 4 {
            pages = pages.filter { keep.contains($0.key) }
        }
    }
}

// MARK: - TodayView (Android TodayScreen.kt 1:1 Parity)

/// Title-free "素纸 Goke" Today screen matching Android `TodayScreen.kt`.
/// Supports native paged horizontal day swipe (`TabView(.page)`), midnight rollover, flat summary card +
/// pulsing progress ring, overdue 1-row vs >=2 tidy banner, unified timeline,
/// and collapsible done section.
struct TodayView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var lastRefreshNow: LocalDateTime = GokeForegroundMinuteClock.minuteQuantizedNow()
    @State private var lastKnownToday: LocalDate = .today()
    @State private var pageAnchorDate: LocalDate = .today()
    @State private var pageOffset: Int = 0
    @State private var pageCache = TodayPageCacheBox()
    @State private var expandedDoneDates: Set<LocalDate> = []
    private enum TodayActiveSheet: Identifiable {
        case eventDetail(Event)
        case subscribedEventDetail(Event, subscriptionTitle: String)
        case coursePreview(CourseOccurrence)

        var id: String {
            switch self {
            case .eventDetail(let event): "eventDetail:\(event.id)"
            case .subscribedEventDetail(let event, _): "subscribedEventDetail:\(event.id)"
            case .coursePreview(let occ): "coursePreview:\(occ.id)"
            }
        }
    }

    @State private var activeSheet: TodayActiveSheet?
    @State private var pendingSheetAfterDismiss: GokeSheet?
    @State private var scrollToTopToken: Int = 0
    @State private var scrollToTopTargetOffset: Int = 0

    init() {}

    private var baseKey: TodayRecomputeBaseKey {
        TodayRecomputeBaseKey(
            snapshotRevision: container.snapshotRevision,
            subscriptionRevision: container.calendarSubscriptions.revision,
            defaultBlockMinutes: settingsStore.settings.defaultBlockMinutes,
            today: lastKnownToday,
            pageAnchorDate: pageAnchorDate
        )
    }

    private var recomputeKey: TodayRecomputeKey {
        TodayRecomputeKey(base: baseKey, pageOffset: pageOffset)
    }

    private var isLiveTodayVisible: Bool {
        scenePhase == .active
            && router.selectedTab == .today
            && pageAnchorDate.addingDays(pageOffset) == lastKnownToday
    }

    private var shouldTickLiveToday: Bool {
        !performance.shouldPauseCosmeticTimers
    }

    private func resolvedDisplay(for offset: Int, now: LocalDateTime) -> TodayDisplaySnapshot {
        let actualDayOffset = lastKnownToday.daysUntil(pageAnchorDate) + offset
        return pageCache.display(
            for: offset,
            actualDayOffset: actualDayOffset,
            key: baseKey,
            liveSnapshot: container.liveSnapshot,
            subscribedEvents: container.calendarSubscriptions.enabledOverlayEvents,
            now: now
        )
    }

    private var simplifyMotion: Bool {
        reduceMotion || performance.shouldSimplifyMotion
    }

    var body: some View {
        let now = lastRefreshNow
        let data = resolvedDisplay(for: pageOffset, now: now)
        let liveVisible = isLiveTodayVisible
        let liveShouldTick = shouldTickLiveToday

        GokeHorizontalPager(
            selection: $pageOffset,
            bounds: nil,
            preloadNeighbors: true,
            isScrollEnabled: true,
            reloadToken: TodayPagerReloadToken(
                base: baseKey,
                isLiveTodayVisible: liveVisible,
                shouldTickLiveToday: liveShouldTick,
                expandedDoneDates: expandedDoneDates,
                scrollToTopToken: scrollToTopToken,
                scrollToTopTargetOffset: scrollToTopTargetOffset,
                showTeacher: settingsStore.settings.showTeacher,
                deferredExamKeys: settingsStore.settings.deferredExamKeys,
                dismissedAutoDeferredExamKeys: settingsStore.settings.dismissedAutoDeferredExamKeys
            )
        ) { offset in
            let pageDate = pageAnchorDate.addingDays(offset)
            if pageDate == lastKnownToday {
                TodayLivePageHost(
                    isVisible: liveVisible,
                    shouldTick: liveShouldTick,
                    refreshNow: now,
                    pageDate: pageDate,
                    today: lastKnownToday,
                    liveSnapshot: container.liveSnapshot,
                    subscribedEvents: container.calendarSubscriptions.enabledOverlayEvents,
                    defaultBlockMinutes: settingsStore.settings.defaultBlockMinutes,
                    onDayChanged: { nextDay in
                        handleDayRolloverIfNeeded(currentToday: nextDay)
                    }
                ) { liveData in
                    todayPageView(offset: offset, data: liveData)
                }
            } else {
                todayPageView(
                    offset: offset,
                    data: resolvedDisplay(for: offset, now: now)
                )
            }
        }
        .gokeRootScreen()
        .navigationTitle(data.headerTitle)
        .navigationBarTitleDisplayMode(.inline)
        .gokeNavigationSubtitle(data.headerSubtitle)
        .toolbarTitleMenu { todayTitleMenu(data: data) }
        .toolbar { todayToolbar(data: data) }
        .task(id: recomputeKey) {
            recomputeDisplayWindow()
        }
        .onAppear {
            container.calendarSubscriptions.ensureLoaded()
            refreshClockAndCheckRollover()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                refreshClockAndCheckRollover()
            }
        }
        .onChange(of: router.selectedTab) { _, newTab in
            if newTab == .today {
                refreshClockAndCheckRollover()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            refreshClockAndCheckRollover()
        }
        .onChange(of: router.reselectCount(for: .today)) { _, _ in
            jumpToToday()
            scrollToTopTargetOffset = pageOffset
            scrollToTopToken += 1
        }
        .sheet(
            item: $activeSheet,
            onDismiss: {
                if let pending = pendingSheetAfterDismiss {
                    pendingSheetAfterDismiss = nil
                    router.present(pending)
                }
            }
        ) { sheet in
            switch sheet {
            case .eventDetail(let event):
                GokeEventDetailSheet(
                    event: event,
                    snapshot: container.liveSnapshot,
                    onDismiss: { activeSheet = nil },
                    onEdit: {
                        pendingSheetAfterDismiss = .eventEdit(eventId: event.id)
                    },
                    onOpenConvertedTask: { taskId in
                        pendingSheetAfterDismiss = .todoEdit(taskId: taskId)
                    }
                )
                .gokeSheet(detents: [.medium, .large])

            case .subscribedEventDetail(let event, let subscriptionTitle):
                GokeEventDetailSheet(
                    event: event,
                    snapshot: container.liveSnapshot,
                    onDismiss: { activeSheet = nil },
                    onEdit: nil,
                    onOpenConvertedTask: { _ in },
                    readOnly: true,
                    subscriptionTitle: subscriptionTitle
                )
                .gokeSheet(detents: [.medium, .large])

            case .coursePreview(let occ):
                CourseQuickPreviewSheet(
                    occurrence: occ,
                    semester: CourseOccurrenceActions.semester(for: occ, in: container.liveSnapshot),
                    onCancelWeek: { targetOcc in
                        activeSheet = nil
                        CourseOccurrenceActions.cancelSingleWeek(
                            targetOcc,
                            snapshot: container.liveSnapshot,
                            actions: actions
                        )
                    },
                    onStartReschedule: { targetOcc in
                        activeSheet = nil
                        router.startTimetableReschedulePicking(
                            courseId: targetOcc.course.id,
                            preferredSourceWeek: targetOcc.originalWeek
                        )
                    },
                    onRestoreOriginal: { targetOcc in
                        activeSheet = nil
                        CourseOccurrenceActions.restoreOriginalOccurrence(
                            targetOcc,
                            snapshot: container.liveSnapshot,
                            actions: actions
                        )
                    },
                    onOpenTask: { taskId in
                        pendingSheetAfterDismiss = .todoEdit(taskId: taskId)
                        activeSheet = nil
                    }
                )
                .gokeSheet(detents: [.medium, .large])
            }
        }
    }

    private func nextUpcomingExam(now: LocalDateTime) -> ExamEntry? {
        let settings = settingsStore.settings
        return container.examSchedule(
            now: now,
            manualDeferredKeys: settings.deferredExamKeys,
            dismissedAutoDeferredKeys: settings.dismissedAutoDeferredExamKeys
        ).nextExam
    }

    @ViewBuilder
    private func todayPageView(offset: Int, data: TodayDisplaySnapshot) -> some View {
        let nextExam = nextUpcomingExam(now: data.now)
        if data.dayEmpty {
            if let nextExam {
                VStack(spacing: 0) {
                    upcomingExamStandaloneBanner(exam: nextExam, now: data.now)
                        .padding(.horizontal, GokeSpacing.lg)
                        .padding(.top, GokeSpacing.md)
                    emptyDayView(data: data)
                }
            } else {
                emptyDayView(data: data)
            }
        } else {
            ScrollViewReader { proxy in
                List {
                    if !data.dayQuiet {
                        Section {
                            summaryRow(data: data)
                                .id("today-top")
                        } footer: {
                            if #unavailable(iOS 26.0), !data.headerSubtitle.isEmpty {
                                Text(data.headerSubtitle)
                                    .monospacedDigit()
                            }
                        }
                    }

                    if let nextExam {
                        upcomingExamBannerSection(exam: nextExam, now: data.now)
                            .id(data.dayQuiet ? "today-top" : "today-exam-banner")
                    }

                    if data.overdue.count == 1, let single = data.overdue.first {
                        singleOverdueSection(task: single, data: data)
                            .id((data.dayQuiet && nextExam == nil) ? "today-top" : "today-overdue")
                    } else if data.overdue.count >= 2 {
                        overdueTidySection(count: data.overdue.count)
                            .id((data.dayQuiet && nextExam == nil) ? "today-top" : "today-overdue")
                    }

                    if !data.pendingItems.isEmpty {
                        timelineSection(data: data)
                    }

                    if !data.doneItems.isEmpty {
                        doneSection(data: data)
                    }
                }
                .listStyle(.insetGrouped)
                .contentMargins(.top, 8, for: .scrollContent)
                .onChange(of: scrollToTopToken) { _, _ in
                    guard offset == scrollToTopTargetOffset else { return }
                    withAnimation(GokeMotion.standard(reduceMotion: simplifyMotion)) {
                        proxy.scrollTo("today-top", anchor: .top)
                    }
                }
            }
        }
    }

    // MARK: - Native Toolbar & Title Menu

    @ViewBuilder
    private func todayTitleMenu(data: TodayDisplaySnapshot) -> some View {
        if !data.headerSubtitle.isEmpty {
            Text(data.headerSubtitle)
        }
        if !data.isToday {
            Button {
                jumpToToday()
            } label: {
                Label("回到今天", systemImage: "calendar.circle")
            }
        }
        Button {
            stepDay(by: -1)
        } label: {
            Label("前一天", systemImage: "chevron.left")
        }
        Button {
            stepDay(by: 1)
        } label: {
            Label("后一天", systemImage: "chevron.right")
        }
    }

    @ToolbarContentBuilder
    private func todayToolbar(data: TodayDisplaySnapshot) -> some ToolbarContent {
        if !data.isToday {
            ToolbarItem(placement: .topBarLeading) {
                Button("回今天") { jumpToToday() }
            }
        }
        GokeAddToolbarItem(
            label: "快速添加",
            accessibilityLabel: "快速添加待办"
        ) {
            router.presentQuickAdd(
                anchorDate: data.date,
                defaultStartDate: data.date,
                defaultBucket: data.isToday ? .TODAY : nil
            )
        }
    }

    // MARK: - Summary (inset-grouped)

    private func summaryRow(data: TodayDisplaySnapshot) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(data.summaryText)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .contentTransition(simplifyMotion ? .identity : .numericText())

                if let nextLine = data.nextLine {
                    Text(nextLine)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if let dueBeforeClass = data.dueBeforeClassLine {
                    Text(dueBeforeClass)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if data.taskTotal > 0 {
                TodayProgressGauge(
                    done: data.taskDone,
                    total: data.taskTotal,
                    progress: data.taskProgress,
                    simplifyMotion: simplifyMotion
                )
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    private struct TodayProgressGauge: View {
        let done: Int
        let total: Int
        let progress: Double
        let simplifyMotion: Bool

        @Environment(\.gokeTheme) private var theme
        @State private var isPulsing: Bool = false

        private var clamped: Double { min(max(progress, 0.0), 1.0) }
        private var complete: Bool { clamped >= 1.0 }

        var body: some View {
            let strokeColor: Color = complete ? theme.success : theme.accent
            ZStack {
                Circle()
                    .stroke(Color.secondary.opacity(0.18), lineWidth: 3.5)

                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(
                        strokeColor,
                        style: StrokeStyle(lineWidth: 3.5, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))

                Text("\(done)/\(total)")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(complete ? theme.success : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 4)
                    .contentTransition(simplifyMotion ? .identity : .numericText())
            }
            .frame(width: 44, height: 44)
            .scaleEffect(isPulsing ? 1.08 : 1.0)
            .animation(
                simplifyMotion ? nil : .spring(response: 0.32, dampingFraction: 0.52),
                value: isPulsing
            )
            .animation(
                simplifyMotion ? nil : GokeMotion.standard(reduceMotion: false),
                value: clamped
            )
            .accessibilityLabel("今日待办进度 \(done) / \(total)")
            .onChange(of: complete) { oldComplete, newComplete in
                guard !oldComplete && newComplete && !simplifyMotion else { return }
                isPulsing = true
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(260))
                    isPulsing = false
                }
            }
        }
    }

    // MARK: - Upcoming Exam Banner

    private func upcomingExamBannerSection(exam: ExamEntry, now: LocalDateTime) -> some View {
        Section {
            Button {
                router.push(.exams)
            } label: {
                upcomingExamBannerContent(exam: exam, now: now)
            }
            .buttonStyle(.plain)
        }
    }

    private func upcomingExamStandaloneBanner(exam: ExamEntry, now: LocalDateTime) -> some View {
        Button {
            router.push(.exams)
        } label: {
            upcomingExamBannerContent(exam: exam, now: now)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: GokeRadius.card, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func upcomingExamBannerContent(exam: ExamEntry, now: LocalDateTime) -> some View {
        let days = ExamSchedule.daysUntil(now: now, start: exam.start)
        let countdownText: String = {
            if exam.status == .inProgress { return "进行中" }
            if days <= 0 { return "今天" }
            if days == 1 { return "明天" }
            return "还有 \(days) 天"
        }()
        let isUrgent = exam.status == .inProgress || days <= 0
        let accentColor: Color = isUrgent ? theme.error : theme.accent
        let location =
            JxfwSyncMapper.formatExamLocation(
                location: exam.room,
                note: exam.note,
                seatSuffix: "号"
            ) ?? exam.room
        let timeStr = String(
            format: "%d月%d日 %02d:%02d",
            exam.start.date.month,
            exam.start.date.day,
            exam.start.time.hour,
            exam.start.time.minute
        )
        let detailLine = location.isEmpty ? timeStr : "\(timeStr) · \(location)"

        return HStack(spacing: 10) {
            Image(systemName: "calendar.badge.clock")
                .font(.body.weight(.semibold))
                .foregroundStyle(accentColor)
                .frame(width: 28, height: 28)
                .background(
                    (isUrgent ? theme.errorContainer : theme.accentContainer).opacity(0.8),
                    in: RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(exam.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(detailLine)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(countdownText)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(accentColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    (isUrgent ? theme.errorContainer : theme.accentContainer).opacity(0.75),
                    in: Capsule()
                )

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("下一场考试 \(exam.title)，\(countdownText)，\(detailLine)")
    }

    // MARK: - Sections

    private func singleOverdueSection(task: GokeTask, data: TodayDisplaySnapshot) -> some View {
        let resolvedDue = data.overdueEffectiveDues[task.id] ?? task.due
        let overdueSub: String? = resolvedDue.map {
            "\(String(format: "%02d-%02d", $0.date.month, $0.date.day)) 起逾期"
        }
        return Section {
            GokeTaskRow(
                task: task,
                subtitle: overdueSub,
                subtitleColor: theme.error,
                listColor: task.listId.flatMap { data.listColors[$0] }.map { theme.courseColor(index: $0).barColor },
                onToggle: {
                    GokeAgendaActions.toggleTask(
                        task,
                        done: !task.done,
                        now: data.now,
                        snapshot: container.liveSnapshot,
                        defaultBlockMinutes: settingsStore.settings.defaultBlockMinutes,
                        actions: actions
                    )
                },
                onOpen: { router.present(.todoEdit(taskId: task.id)) }
            )
            .gokeTaskSwipeActions(task: task, now: data.now)
        } header: {
            HStack {
                Text("已逾期")
                Spacer()
                Text("1").monospacedDigit()
            }
            .foregroundStyle(theme.error)
        }
    }

    private func overdueTidySection(count: Int) -> some View {
        Section {
            Button {
                router.present(.morningTidy)
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(theme.error)
                    Text("已逾期 · \(count)")
                        .font(.body)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("去整理")
                        .font(.body)
                        .foregroundStyle(Color.accentColor)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .accessibilityLabel("已逾期 \(count) 项")
            .accessibilityHint("去整理")
        }
    }

    private func timelineSection(data: TodayDisplaySnapshot) -> some View {
        Section {
            ForEach(data.pendingItems) { item in
                GokeAgendaRow(
                    item: item,
                    now: data.now,
                    showTeacher: settingsStore.settings.showTeacher,
                    listColors: data.listColors,
                    onOpenCourse: { occ in
                        activeSheet = .coursePreview(occ)
                    },
                    onOpenEvent: { eventId in
                        if let event = container.liveSnapshot.events.first(where: { $0.id == eventId }) {
                            activeSheet = .eventDetail(event)
                        } else if let sub = container.calendarSubscriptions.enabledOverlayEvents.first(where: {
                            $0.event.id == eventId
                        }) {
                            activeSheet = .subscribedEventDetail(sub.event, subscriptionTitle: sub.subscriptionTitle)
                        }
                    },
                    onEditEvent: { eventId in
                        router.present(.eventEdit(eventId: eventId))
                    },
                    onOpenTask: { taskId in
                        router.present(.todoEdit(taskId: taskId))
                    },
                    onToggleTask: { task, done in
                        GokeAgendaActions.toggleTask(
                            task,
                            done: done,
                            now: data.now,
                            snapshot: container.liveSnapshot,
                            defaultBlockMinutes: settingsStore.settings.defaultBlockMinutes,
                            actions: actions
                        )
                    },
                    onRescheduleTask: { taskId in
                        router.present(.rescheduleTask(taskId: taskId))
                    }
                )
                .gokeAgendaItemSwipeActions(item: item, now: data.now)
            }
        } header: {
            HStack {
                Text(data.isToday ? "今日安排" : "当日安排")
                Spacer()
                Text("\(data.pendingItems.count)").monospacedDigit()
            }
        }
    }

    private func doneSection(data: TodayDisplaySnapshot) -> some View {
        let doneTasks = data.doneItems.compactMap(\.extractedTask)
        let isExpandedBinding = Binding<Bool>(
            get: { expandedDoneDates.contains(data.date) },
            set: { expanded in
                withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                    if expanded {
                        expandedDoneDates.insert(data.date)
                    } else {
                        expandedDoneDates.remove(data.date)
                    }
                }
            }
        )
        return Section {
            DisclosureGroup(isExpanded: isExpandedBinding) {
                ForEach(doneTasks) { task in
                    GokeTaskRow(
                        task: task,
                        subtitle: nil,
                        listColor: task.listId.flatMap { data.listColors[$0] }.map {
                            theme.courseColor(index: $0).barColor
                        },
                        onToggle: {
                            GokeAgendaActions.toggleTask(
                                task,
                                done: !task.done,
                                now: data.now,
                                snapshot: container.liveSnapshot,
                                defaultBlockMinutes: settingsStore.settings.defaultBlockMinutes,
                                actions: actions
                            )
                        },
                        onOpen: { router.present(.todoEdit(taskId: task.id)) }
                    )
                    .gokeTaskSwipeActions(task: task, now: data.now)
                }
            } label: {
                HStack {
                    Text("已完成")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(data.doneItems.count)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func emptyDayView(data: TodayDisplaySnapshot) -> some View {
        ContentUnavailableView {
            Label(
                EmptyPoetry.pick(kind: data.isToday ? .today : .day, tier: .wide, date: data.date, multiline: true),
                systemImage: "sun.max.fill"
            )
        } description: {
            if #unavailable(iOS 26.0), !data.headerSubtitle.isEmpty {
                Text(data.headerSubtitle)
                    .monospacedDigit()
            }
        } actions: {
            Button("添加待办") {
                router.presentQuickAdd(
                    anchorDate: data.date,
                    defaultStartDate: data.date,
                    defaultBucket: data.isToday ? .TODAY : nil
                )
            }
            .buttonStyle(.borderedProminent)
            Button("新建日程") {
                router.present(.eventEdit(initialDate: data.date))
            }
            .buttonStyle(.bordered)
            if container.liveSnapshot.currentSemester == nil || container.liveSnapshot.courses.isEmpty {
                Button("导入教务课表") {
                    router.push(.jxfw())
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Lifecycle Helpers

    private func stepDay(by delta: Int) {
        withAnimation(GokeMotion.standard(reduceMotion: simplifyMotion)) {
            pageOffset += delta
        }
    }

    private func jumpToToday() {
        let currentToday = LocalDate.today()
        let targetOffset = pageAnchorDate.daysUntil(currentToday)
        if pageOffset != targetOffset {
            withAnimation(GokeMotion.standard(reduceMotion: simplifyMotion)) {
                pageOffset = targetOffset
            }
        }
    }

    private func refreshClockAndCheckRollover() {
        let freshNow = GokeForegroundMinuteClock.minuteQuantizedNow()
        if lastRefreshNow != freshNow {
            lastRefreshNow = freshNow
        }
        handleDayRolloverIfNeeded(currentToday: freshNow.date)
    }

    private func handleDayRolloverIfNeeded(currentToday: LocalDate) {
        guard currentToday != lastKnownToday else { return }
        let wasOnOldToday = pageAnchorDate.addingDays(pageOffset) == lastKnownToday
        lastKnownToday = currentToday
        let freshNow = GokeForegroundMinuteClock.minuteQuantizedNow()
        if lastRefreshNow != freshNow {
            lastRefreshNow = freshNow
        }
        if wasOnOldToday {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                pageAnchorDate = currentToday
                pageOffset = 0
                pageCache.clear()
            }
        }
    }

    private func recomputeDisplayWindow() {
        let now = GokeForegroundMinuteClock.minuteQuantizedNow()
        let currentToday = now.date
        handleDayRolloverIfNeeded(currentToday: currentToday)

        let key = baseKey
        let targetOffsets = [pageOffset - 2, pageOffset - 1, pageOffset, pageOffset + 1, pageOffset + 2]
        pageCache.prewarm(
            offsets: targetOffsets,
            anchorDeltaFromToday: lastKnownToday.daysUntil(pageAnchorDate),
            key: key,
            liveSnapshot: container.liveSnapshot,
            subscribedEvents: container.calendarSubscriptions.enabledOverlayEvents,
            now: now
        )
    }
}

// MARK: - Scoped Today Live Clock Host

/// Scopes the 60-second live `now` tick exclusively to today's page so `TodayView.body` and
/// neighboring preloaded pages in `TodayPageCacheBox` never rebuild or evict on minute ticks,
/// and pauses completely whenever the tab is inactive, another day is focused, or cosmetic timers
/// are paused by `GokePerformancePolicy`.
private struct TodayLivePageHost<Content: View>: View {
    let isVisible: Bool
    let shouldTick: Bool
    let refreshNow: LocalDateTime
    let pageDate: LocalDate
    let today: LocalDate
    let liveSnapshot: AppSnapshot
    let subscribedEvents: [SubscribedEvent]
    let defaultBlockMinutes: Int
    let onDayChanged: (LocalDate) -> Void
    @ViewBuilder let content: (TodayDisplaySnapshot) -> Content

    @State private var currentNow: LocalDateTime

    init(
        isVisible: Bool,
        shouldTick: Bool,
        refreshNow: LocalDateTime,
        pageDate: LocalDate,
        today: LocalDate,
        liveSnapshot: AppSnapshot,
        subscribedEvents: [SubscribedEvent],
        defaultBlockMinutes: Int,
        onDayChanged: @escaping (LocalDate) -> Void,
        @ViewBuilder content: @escaping (TodayDisplaySnapshot) -> Content
    ) {
        self.isVisible = isVisible
        self.shouldTick = shouldTick
        self.refreshNow = refreshNow
        self.pageDate = pageDate
        self.today = today
        self.liveSnapshot = liveSnapshot
        self.subscribedEvents = subscribedEvents
        self.defaultBlockMinutes = defaultBlockMinutes
        self.onDayChanged = onDayChanged
        self.content = content
        self._currentNow = State(initialValue: refreshNow)
    }

    private var clockKey: GokeForegroundClockKey {
        GokeForegroundClockKey(isVisible: isVisible, shouldTick: shouldTick)
    }

    var body: some View {
        let liveData = TodayDisplaySnapshot.build(
            liveSnapshot: liveSnapshot,
            defaultBlockMinutes: defaultBlockMinutes,
            now: currentNow,
            dayOffset: currentNow.date.daysUntil(pageDate),
            subscribedEvents: subscribedEvents
        )
        content(liveData)
            .task(id: clockKey) {
                await GokeForegroundMinuteClock.run(key: clockKey) { freshNow in
                    if freshNow != currentNow {
                        currentNow = freshNow
                    }
                    if freshNow.date != today {
                        onDayChanged(freshNow.date)
                    }
                }
            }
            .onChange(of: refreshNow) { _, newNow in
                if newNow != currentNow {
                    currentNow = newNow
                }
            }
    }
}

// MARK: - Formatting Helpers (Preserves TimetableView / CourseDetailAndEditViews API)

enum TodayFormatters {
    static let weekdays = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    static func weekdayLabel(_ dayOfWeek: Int) -> String {
        weekdays[max(0, min(6, dayOfWeek - 1))]
    }

    static func smartFoldRoom(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let parts =
            trimmed
            .split { $0 == "," || $0 == "，" || $0 == ";" || $0 == "；" || $0 == "/" || $0 == "、" }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if parts.count > 2, let first = parts.first {
            return "\(first) 等 \(parts.count) 处"
        }
        return trimmed
    }

    static func shortRelativeDay(from today: LocalDate, to target: LocalDate) -> String {
        let diff = today.daysUntil(target)
        switch diff {
        case 0: return "今天"
        case 1: return "明天"
        case 2: return "后天"
        case -1: return "昨天"
        default: return "\(target.month)/\(target.day) \(weekdayLabel(target.dayOfWeek))"
        }
    }

    static func dueLabel(due: LocalDateTime, hasTime: Bool, today: LocalDate) -> String {
        let diff = today.daysUntil(due.date)
        let dayPart: String =
            switch diff {
            case 0: "今天"
            case 1: "明天"
            case -1: "昨天"
            default: "\(due.date.month)月\(due.date.day)日"
            }
        return hasTime ? "\(dayPart) \(due.time.description)" : dayPart
    }
}
