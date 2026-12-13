import GokeCoreModel
import SwiftUI
import WidgetKit
import GokeShared

/// Minimalist Mint Paper Today Overview Widget (Small / Medium / Large):
/// Unified vertical timeline on clean paper combining remaining today courses/blocks and
/// interactive overdue/today tasks (parity with Android `widget_today.xml`).
struct TodayOverviewWidget: Widget {
    static let kind = "app.goke.widget.today"

    var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: Self.kind,
            provider: WidgetSnapshotProvider(scope: [.nextUp, .todayAgenda, .intraDayTicks])
        ) { entry in
            TodayOverviewWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    entry.theme.paper
                }
                .widgetPreferredColorScheme(entry.settings.darkMode)
        }
        .contentMarginsDisabled()
        .configurationDisplayName("今日概览")
        .description("一屏查看今日课程、日程与待办进度。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - Root Adaptive View

private struct TodayOverviewWidgetView: View {
    let entry: GokeWidgetEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var theme: GokeTheme { entry.theme }
    private var isAccented: Bool { WidgetFormat.isAccentedMode(renderingMode) }

    var body: some View {
        Group {
            switch family {
            case .systemSmall:
                smallLayout
            case .systemMedium:
                mediumLayout
            case .systemLarge:
                largeLayout
            default:
                mediumLayout
            }
        }
        .dynamicTypeSize(.small ... .xLarge)
        .widgetURL(WidgetDeepLink.today)
    }

    // MARK: - Small (2×2 Quiet Agenda Preview — adapts 141pt SE to 170pt Pro Max)

    private var smallLayout: some View {
        let hasCourse = entry.nextUp != nil
        let hasTask = !entry.todayTasks.isEmpty

        return GeometryReader { geo in
            let pad = WidgetMetrics.editorialPadding(for: geo.size)
            let innerWidth = max(0, geo.size.width - pad * 2)
            let isCompact = innerWidth < 124

            VStack(alignment: .leading, spacing: 0) {
                // Plain typographic header (week hidden automatically during vacation)
                HStack(alignment: .firstTextBaseline, spacing: isCompact ? 3 : 4) {
                    Text(WidgetFormat.shortDate(entry.localNow.date))
                        .font(.system(size: isCompact ? 12.5 : 13, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(isAccented ? Color.primary : theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    if !isCompact || entry.currentWeekNumber == nil {
                        Text(WidgetFormat.weekdayLabel(entry.localNow.date.dayOfWeek))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    if let week = entry.currentWeekNumber {
                        Text("第\(week)周")
                            .font(.system(size: isCompact ? 10.5 : 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(isAccented ? Color.primary : theme.accent)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
                            .widgetAccentable()
                    }
                }

                Spacer().frame(height: isCompact ? 6 : 8)

                if !hasCourse && !hasTask {
                    Spacer(minLength: 0)
                    Text(entry.hasFinishedAllTodayCourses ? "今日课程已结束" : "今日无安排")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.bottom, 10)
                    Spacer(minLength: 0)
                } else {
                    // Primary slot: next/ongoing course strip (concentric r=10, zero overflow at 2-line title)
                    if let nextUp = entry.nextUp {
                        let occ = nextUp.occurrence
                        let pair = theme.courseColor(index: occ.course.colorIndex)
                        let inProgress = entry.isInProgress(occ)
                        let isExam = occ.course.isExam
                        let examDisplay = isExam ? WidgetFormat.splitExamDisplay(occ.course.name) : nil
                        let venueLine = isExam
                            ? WidgetFormat.examLocationLine(room: occ.room, note: occ.course.note)
                            : occ.room

                        VStack(alignment: .leading, spacing: 2.5) {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(isAccented ? Color.primary : (isExam ? theme.tertiary : pair.barColor))
                                    .frame(width: 6, height: 6)
                                    .widgetAccentable()
                                Text(inProgress
                                    ? (isExam ? "考试中" : "上课中")
                                    : (occ.date == entry.localNow.date
                                        ? WidgetFormat.hhmm(occ.start.time)
                                        : WidgetFormat.relativeDayLabel(from: entry.localNow.date, to: occ.date)))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(isAccented ? Color.primary : (isExam ? theme.tertiary : pair.foreground))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }

                            Text(examDisplay?.title ?? occ.course.name)
                                .font(.system(size: isCompact ? 13 : 13.5, weight: .semibold))
                                .foregroundStyle(isAccented ? Color.primary : theme.ink)
                                .lineLimit(2)
                                .minimumScaleFactor(0.85)

                            if !venueLine.isEmpty {
                                Text(venueLine)
                                    .font(.system(size: 10.5))
                                    .monospacedDigit()
                                    .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                        }
                        .padding(.horizontal, isCompact ? 8 : 9)
                        .padding(.vertical, isCompact ? 6 : 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: WidgetMetrics.cardRadius, style: .continuous)
                                .fill(isAccented ? Color.primary.opacity(0.08) : pair.background.opacity(0.55))
                        )
                    } else {
                        Text(entry.hasFinishedAllTodayCourses ? "今日 \(entry.todayCourses.count) 堂课已结束" : "今日无课")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .padding(.top, 2)
                    }

                    Spacer(minLength: 4)

                    // Bottom quiet agenda line: top today task or calm count text
                    if let topTask = entry.todayTasks.first {
                        let overdue = entry.isOverdue(topTask)
                        let boxColor = isAccented
                            ? (overdue ? Color.primary : Color.secondary)
                            : (overdue ? theme.error : (theme.priorityColor(topTask.priority) ?? theme.outline))
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(boxColor, lineWidth: 1.4)
                                .frame(width: 12, height: 12)
                                .widgetAccentable(overdue)
                            Text(topTask.title)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(isAccented ? Color.primary : theme.ink)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Spacer(minLength: 4)
                            if entry.todayTasks.count > 1 {
                                Text("+\(entry.todayTasks.count - 1)")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .layoutPriority(1)
                            }
                        }
                    } else {
                        Text("今日无待办")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                            .lineLimit(1)
                    }
                }
            }
            .padding(pad)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    // MARK: - Medium (4×2 Full-Width Unified Vertical Timeline — adapts 292pt SE to 364pt Pro Max)

    private var mediumLayout: some View {
        GeometryReader { geo in
            let pad = WidgetMetrics.editorialPadding(for: geo.size)
            let innerHeight = max(0, geo.size.height - pad * 2)
            let headerGap: CGFloat = innerHeight < 124 ? 6 : 8
            let hasBoth = !entry.remainingTodaySchedule.isEmpty && !entry.todayTasks.isEmpty
            let dividerCost: CGFloat = hasBoth ? 9 : 0
            let listAvailable = max(0, innerHeight - WidgetMetrics.quickAddSize - headerGap - dividerCost)
            let rowUnit: CGFloat = 28 // ~24pt row + 4pt spacing
            let maxRows = max(2, min(4, Int(floor((listAvailable + 4) / rowUnit))))
            let maxScheduleRows = entry.todayTasks.isEmpty ? maxRows : max(1, maxRows - 1)
            let scheduleSlice = Array(entry.remainingTodaySchedule.prefix(maxScheduleRows))
            let taskAllowance = max(0, maxRows - scheduleSlice.count)
            let taskSlice = Array(entry.todayTasks.prefix(taskAllowance))
            let isEmpty = scheduleSlice.isEmpty && taskSlice.isEmpty

            VStack(alignment: .leading, spacing: 0) {
                unifiedHeader
                Spacer().frame(height: headerGap)

                if isEmpty {
                    Spacer(minLength: 0)
                    Text(entry.hasFinishedAllTodayCourses ? "今日安排已全部完成" : "今日无安排")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.bottom, 12)
                    Spacer(minLength: 0)
                } else {
                    if !scheduleSlice.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(scheduleSlice) { slot in
                                unifiedScheduleRow(slot)
                            }
                        }
                    }

                    if !scheduleSlice.isEmpty && !taskSlice.isEmpty {
                        Rectangle()
                            .fill(isAccented ? Color.primary.opacity(0.18) : theme.outlineVariant.opacity(0.6))
                            .frame(height: 0.5)
                            .padding(.vertical, 4)
                    }

                    if !taskSlice.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(taskSlice) { task in
                                interactiveTodayTaskRow(task)
                            }
                        }
                    }

                    Spacer(minLength: 0)
                }
            }
            .padding(pad)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    // MARK: - Large (4×4 Unified Timeline with Quiet Sections — adapts 305pt iPad / 311pt SE to 382pt Pro Max)

    private var largeLayout: some View {
        GeometryReader { geo in
            let pad = WidgetMetrics.editorialPadding(for: geo.size)
            let innerHeight = max(0, geo.size.height - pad * 2)
            let hasSchedule = !entry.remainingTodaySchedule.isEmpty
            let hasTasks = !entry.todayTasks.isEmpty
            let showSectionHeaders = hasSchedule && hasTasks
            let sectionOverhead: CGFloat = showSectionHeaders ? 42 : 0 // 2 headers + 10pt gap
            let listAvailable = max(0, innerHeight - WidgetMetrics.quickAddSize - 8 - sectionOverhead)
            let rawMaxTotal = max(4, min(10, Int(floor((listAvailable + 5) / 29))))
            let totalAvailable = entry.remainingTodaySchedule.count + entry.todayTasks.count
            let needsFooter = totalAvailable > rawMaxTotal
            let maxTotal = needsFooter ? max(3, rawMaxTotal - 1) : rawMaxTotal

            let (scheduleSlice, taskSlice): ([WidgetScheduleSlot], [GokeTask]) = {
                if !hasSchedule {
                    return ([], Array(entry.todayTasks.prefix(maxTotal)))
                }
                if !hasTasks {
                    return (Array(entry.remainingTodaySchedule.prefix(maxTotal)), [])
                }
                let maxSchedule = min(max(2, maxTotal / 2 + 1), entry.remainingTodaySchedule.count)
                let sched = Array(entry.remainingTodaySchedule.prefix(maxSchedule))
                let remainingSlots = max(1, maxTotal - sched.count)
                let tasks = Array(entry.todayTasks.prefix(remainingSlots))
                return (sched, tasks)
            }()

            let hiddenCount = max(0, totalAvailable - (scheduleSlice.count + taskSlice.count))
            let isEmpty = scheduleSlice.isEmpty && taskSlice.isEmpty

            VStack(alignment: .leading, spacing: 0) {
                unifiedHeader
                Spacer().frame(height: 8)

                if isEmpty {
                    Spacer(minLength: 0)
                    Text(entry.hasFinishedAllTodayCourses ? "今日安排已全部完成" : "今日无安排")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.bottom, 12)
                    Spacer(minLength: 0)
                } else {
                    if !scheduleSlice.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            if showSectionHeaders {
                                Text("日程")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                            }
                            ForEach(scheduleSlice) { slot in
                                unifiedScheduleRow(slot)
                            }
                        }
                    }

                    if showSectionHeaders {
                        Spacer().frame(height: 10)
                    }

                    if !taskSlice.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            if showSectionHeaders {
                                Text("待办")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                            }
                            ForEach(taskSlice) { task in
                                interactiveTodayTaskRow(task)
                            }
                        }
                    }

                    if hiddenCount > 0 {
                        Text("+\(hiddenCount) 项未显示")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                            .lineLimit(1)
                            .padding(.top, 6)
                    }

                    Spacer(minLength: 0)
                }
            }
            .padding(pad)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    // MARK: - Subcomponents

    private var unifiedHeader: some View {
        HStack(alignment: .center, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(WidgetFormat.shortDate(entry.localNow.date))
                    .font(.system(size: 15, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(isAccented ? Color.primary : theme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(WidgetFormat.weekdayLabel(entry.localNow.date.dayOfWeek))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                    .lineLimit(1)
                if let week = entry.currentWeekNumber {
                    Text("· 第\(week)周")
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(isAccented ? Color.primary : theme.accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .widgetAccentable()
                }
            }
            Spacer(minLength: 4)
            if !entry.todayTasks.isEmpty {
                let overdueCount = entry.todayTasks.filter { entry.isOverdue($0) }.count
                Text(overdueCount > 0 ? "\(overdueCount) 逾期" : "\(entry.todayTasks.count) 待办")
                    .font(.system(size: 10.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(
                        isAccented
                            ? Color.primary
                            : (overdueCount > 0 ? theme.error : theme.accent)
                    )
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        (isAccented
                            ? Color.primary.opacity(0.14)
                            : (overdueCount > 0 ? theme.error.opacity(0.14) : theme.accentContainer)),
                        in: Capsule()
                    )
            }
            WidgetQuickAddButton(theme: theme, isAccented: isAccented)
        }
    }

    @ViewBuilder
    private func unifiedScheduleRow(_ slot: WidgetScheduleSlot) -> some View {
        switch slot {
        case .course(let occ):
            let pair = theme.courseColor(index: occ.course.colorIndex)
            let isOngoing = entry.isInProgress(occ)
            let isExam = occ.course.isExam
            let examDisplay = isExam ? WidgetFormat.splitExamDisplay(occ.course.name) : nil
            let venueLine = isExam
                ? WidgetFormat.examLocationLine(room: occ.room, note: occ.course.note)
                : occ.room
            let barColor = isAccented ? Color.primary : (isExam ? theme.tertiary : pair.barColor)

            Link(destination: WidgetDeepLink.course(occ.course.id)) {
                HStack(alignment: .center, spacing: 8) {
                    Text(WidgetFormat.hhmm(occ.start.time))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(isAccented ? Color.secondary : (isOngoing ? pair.foreground : theme.muted))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(width: WidgetMetrics.timeColumnWidth, alignment: .leading)

                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(barColor)
                        .frame(width: 3, height: 18)
                        .widgetAccentable()

                    HStack(spacing: 4) {
                        if let examDisplay {
                            Text(examDisplay.badgeShort)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(isAccented ? Color.primary : theme.tertiary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .layoutPriority(2)
                                .widgetAccentable()
                        }
                        Text(examDisplay?.title ?? occ.course.name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(isAccented ? Color.primary : theme.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .layoutPriority(1)

                    Spacer(minLength: 4)

                    if !venueLine.isEmpty {
                        Text(venueLine)
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, isOngoing ? 4 : 2)
                .background {
                    if isOngoing {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isAccented ? Color.primary.opacity(0.08) : pair.background.opacity(0.45))
                            .padding(.horizontal, -6)
                    }
                }
            }

        case .block(let block):
            let pair = theme.courseColor(index: block.colorIndex)
            let isOngoing = block.start <= entry.localNow && block.end > entry.localNow
            let isExam = block.task.isExam
            let examDisplay = isExam ? WidgetFormat.splitExamDisplay(block.task.title) : nil
            let meta = WidgetFormat.blockMetadata(for: block.task)
            let barColor = isAccented ? Color.primary : (isExam ? theme.tertiary : pair.barColor)

            Link(destination: WidgetDeepLink.todoItem(block.task.id)) {
                HStack(alignment: .center, spacing: 8) {
                    Text(WidgetFormat.hhmm(block.start.time))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(isAccented ? Color.secondary : (isOngoing ? pair.foreground : theme.muted))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(width: WidgetMetrics.timeColumnWidth, alignment: .leading)

                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(barColor)
                        .frame(width: 3, height: 18)
                        .widgetAccentable()

                    Text(examDisplay?.title ?? block.task.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isAccented ? Color.primary : theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .layoutPriority(1)

                    Spacer(minLength: 4)

                    Text(meta)
                        .font(.system(size: 11))
                        .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                        .lineLimit(1)
                }
                .padding(.vertical, isOngoing ? 4 : 2)
                .background {
                    if isOngoing {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isAccented ? Color.primary.opacity(0.08) : pair.background.opacity(0.45))
                            .padding(.horizontal, -6)
                    }
                }
            }

        case .event(let timedEvent):
            let ev = timedEvent.event
            let pair = theme.courseColor(index: ev.colorIndex)
            let isOngoing = timedEvent.start <= entry.localNow && timedEvent.end > entry.localNow
            let isExam = ev.isExam
            let barColor = isAccented ? Color.primary : (isExam ? theme.tertiary : pair.barColor)
            let meta = ev.location.trimmingCharacters(in: .whitespacesAndNewlines)

            Link(destination: WidgetDeepLink.event(ev.id)) {
                HStack(alignment: .center, spacing: 8) {
                    Text(WidgetFormat.hhmm(timedEvent.start.time))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(isAccented ? Color.secondary : (isOngoing ? pair.foreground : theme.muted))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(width: WidgetMetrics.timeColumnWidth, alignment: .leading)

                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(barColor)
                        .frame(width: 3, height: 18)
                        .widgetAccentable()

                    Text(ev.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isAccented ? Color.primary : theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .layoutPriority(1)

                    Spacer(minLength: 4)

                    if !meta.isEmpty {
                        Text(meta)
                            .font(.system(size: 11))
                            .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, isOngoing ? 4 : 2)
                .background {
                    if isOngoing {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isAccented ? Color.primary.opacity(0.08) : pair.background.opacity(0.45))
                            .padding(.horizontal, -6)
                    }
                }
            }
        }
    }

    private func interactiveTodayTaskRow(_ task: GokeTask) -> some View {
        let overdue = entry.isOverdue(task)
        let resolvedDue = entry.effectiveDue(for: task)

        return HStack(spacing: 4) {
            WidgetMintCheckButton(
                task: task,
                overdue: overdue,
                theme: theme,
                isAccented: isAccented
            )
            .padding(.leading, WidgetMetrics.checkOpticalLeading)

            Link(destination: WidgetDeepLink.todoItem(task.id)) {
                HStack(spacing: 6) {
                    Text(task.title)
                        .font(.system(size: WidgetMetrics.taskTitleSize, weight: .medium))
                        .foregroundStyle(isAccented ? Color.primary : theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 4)
                    if let due = resolvedDue {
                        let hasTime = task.dueHasTime || task.dueBeforeNextClass
                        let label = hasTime && due.date == entry.localNow.date
                            ? WidgetFormat.hhmm(due.time)
                            : WidgetFormat.relativeDayLabel(from: entry.localNow.date, to: due.date)
                        Text(label)
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(
                                isAccented
                                    ? (overdue ? Color.primary : Color.secondary)
                                    : (overdue ? theme.error : theme.muted)
                            )
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
                            .widgetAccentable(overdue)
                    }
                }
                .frame(minHeight: WidgetMetrics.checkButtonHitSize)
                .contentShape(Rectangle())
            }
        }
    }
}
