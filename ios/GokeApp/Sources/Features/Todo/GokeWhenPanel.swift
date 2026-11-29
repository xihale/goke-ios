import Foundation
import GokeCore
import GokeShared
import SwiftUI

// MARK: - Unified WhenPick & WhenPanelResult (Android EventTimeSheet.kt Parity)

/// Unified date / deadline / calendar time-block selection shared by `QuickAddSheet` and `TodoEditView`.
/// - `start == nil`: date-only deadline (`due = date 23:59`, `dueHasTime = false`)
/// - `start != nil && minutes == nil`: timed deadline (`due = date + start`, `dueHasTime = true`, `blockStart = nil`)
/// - `start != nil && minutes != nil`: calendar time block (`blockStart = date + start`, `blockMinutes = minutes`, `due = blockStart + minutes`, `dueHasTime = true`)
struct WhenPick: Equatable, Hashable, Sendable {
    var date: LocalDate
    var start: LocalTime?
    var minutes: Int?

    init(date: LocalDate, start: LocalTime? = nil, minutes: Int? = nil) {
        self.date = date
        self.start = start
        self.minutes = start == nil ? nil : minutes
    }

    /// Resolved due timestamp matching Android `QuickAddBar.kt:1393` & `TodoEditScreen.kt:501`.
    var resolvedDue: LocalDateTime {
        if let start {
            let startDT = date.atTime(start)
            if let minutes, minutes > 0 {
                return startDT.addingMinutes(minutes)
            }
            return startDT
        }
        return date.atTime(.endOfDay)
    }

    var resolvedDueHasTime: Bool {
        start != nil
    }

    var resolvedBlockStart: LocalDateTime? {
        guard let start, let minutes, minutes > 0 else { return nil }
        return date.atTime(start)
    }

    var resolvedBlockMinutes: Int? {
        guard start != nil, let minutes, minutes > 0 else { return nil }
        return minutes
    }
}

/// Complete output of `GokeWhenPanel`.
// MARK: - Formatting Helpers

enum GokeWhenFormatter {
    static let weekdayShorts = ["一", "二", "三", "四", "五", "六", "日"]

    static func weekdayChar(_ dow: Int) -> String {
        guard (1...7).contains(dow) else { return "" }
        return weekdayShorts[dow - 1]
    }

    static func nextMonday(after date: LocalDate) -> LocalDate {
        date.startOfWeekMonday.addingWeeks(1)
    }

    static func semesterEndDate(_ semester: Semester?) -> LocalDate? {
        guard let semester else { return nil }
        return semester.week1Monday.addingWeeks(max(1, semester.totalWeeks)).addingDays(-1)
    }

    static func formatDuration(_ minutes: Int) -> String {
        if minutes <= 0 { return "无" }
        let h = minutes / 60
        let m = minutes % 60
        if h > 0 && m > 0 {
            return "\(h) 小时 \(m) 分"
        } else if h > 0 {
            return "\(h) 小时"
        } else {
            return "\(m) 分钟"
        }
    }

    static func formatShortDuration(_ minutes: Int) -> String {
        if minutes <= 0 { return "无" }
        let h = minutes / 60
        let m = minutes % 60
        if h > 0 && m > 0 {
            return "\(h)h\(m)m"
        } else if h > 0 {
            return "\(h)小时"
        } else {
            return "\(m)分"
        }
    }

    static func formatWhenPick(_ pick: WhenPick, today: LocalDate) -> String {
        let dayPart: String
        let diff = today.daysUntil(pick.date)
        switch diff {
        case 0: dayPart = "今天"
        case 1: dayPart = "明天"
        case 2: dayPart = "后天"
        default:
            dayPart = pick.date.year == today.year
                ? "\(pick.date.month)月\(pick.date.day)日"
                : "\(pick.date.year)/\(pick.date.month)/\(pick.date.day)"
        }
        guard let start = pick.start else {
            return dayPart
        }
        let startStr = TodoDateFormatter.hhmm(start)
        if let mins = pick.minutes, mins > 0 {
            let endDT = pick.date.atTime(start).addingMinutes(mins)
            let endStr = TodoDateFormatter.hhmm(endDT.time)
            return "\(dayPart) \(startStr)–\(endStr)"
        }
        return "\(dayPart) \(startStr)"
    }

    static func formatRemindOffset(_ minutes: Int, hasTime: Bool) -> String {
        if !hasTime {
            switch minutes {
            case 0: return "当天 09:00"
            case 780: return "前一天 20:00"
            case 1440: return "提前 1 天"
            case 2880: return "提前 2 天"
            case 4320: return "提前 3 天"
            case 10080: return "提前 1 周"
            default: break
            }
        }
        if minutes == 0 { return "准时" }
        if minutes % 10080 == 0 { return "提前 \(minutes / 10080) 周" }
        if minutes % 1440 == 0 { return "提前 \(minutes / 1440) 天" }
        if minutes % 60 == 0 { return "提前 \(minutes / 60) 小时" }
        return "提前 \(minutes) 分钟"
    }

    static func formatRemindSummary(list: [Int], persistent: Bool, hasTime: Bool) -> String {
        let normalized = Reminders.normalize(list)
        guard !normalized.isEmpty else { return "无" }
        let suffix = persistent ? "（持续）" : ""
        if normalized.count == 1 {
            return formatRemindOffset(normalized[0], hasTime: hasTime) + suffix
        }
        let first = formatRemindOffset(normalized[0], hasTime: hasTime)
        if normalized.count == 2 {
            let second = formatRemindOffset(normalized[1], hasTime: hasTime)
            return "\(first)、\(second)\(suffix)"
        }
        return "\(first) 等 \(normalized.count) 次\(suffix)"
    }

    static func formatRecurrence(
        freq: Freq?,
        interval: Int,
        byDays: Set<Int>,
        byMonths: Set<Int>,
        until: LocalDate? = nil,
        anchor: LocalDate,
        semesterEnd: LocalDate? = nil
    ) -> String {
        guard let freq else { return "不重复" }
        let step = max(1, interval)
        let base: String
        switch freq {
        case .DAILY:
            base = step == 1 ? "每天" : "每 \(step) 天"
        case .WEEKLY:
            let days = byDays.isEmpty ? [anchor.dayOfWeek] : byDays.sorted()
            if step == 1 && days == [1, 2, 3, 4, 5] {
                base = "工作日"
            } else if step == 1 && days.count == 1 {
                if let semEnd = semesterEnd, until == semEnd {
                    return "本学期每周\(weekdayChar(days[0]))"
                }
                base = "每周\(weekdayChar(days[0]))"
            } else {
                let dayLabels = days.map { "周\(weekdayChar($0))" }.joined(separator: "、")
                base = step == 1 ? "每周 \(dayLabels)" : "每 \(step) 周 \(dayLabels)"
            }
        case .MONTHLY:
            let days = byDays.isEmpty ? [anchor.day] : byDays.sorted()
            let dayText = days.prefix(4).map { "\($0)" }.joined(separator: "、")
                + (days.count > 4 ? "…" : "")
            base = step == 1 ? "每月 \(dayText) 日" : "每 \(step) 月 \(dayText) 日"
        case .YEARLY:
            let months = byMonths.isEmpty ? [anchor.month] : byMonths.sorted()
            let days = byDays.isEmpty ? [anchor.day] : byDays.sorted()
            if step == 1 && months.count == 1 && days.count == 1 {
                base = "每年 \(months[0])月\(days[0])日"
            } else {
                let mText = months.prefix(3).map { "\($0)月" }.joined(separator: "、")
                    + (months.count > 3 ? "…" : "")
                let dText = days.prefix(3).map { "\($0)日" }.joined(separator: "、")
                    + (days.count > 3 ? "…" : "")
                base = step == 1 ? "每年 \(mText) \(dText)" : "每 \(step) 年 \(mText) \(dText)"
            }
        }
        if let until {
            if let semEnd = semesterEnd, until == semEnd {
                return "\(base) · 至学期末"
            }
            return "\(base) · 至\(until.month)/\(until.day)"
        }
        return base
    }
}

// MARK: - Compact Month Calendar Grid (Fixed 6×7 Height + Interactive Swipe)

struct GokeCompactMonthGrid: View {
    private struct GridDayCell: Identifiable {
        let date: LocalDate
        let isCurrentMonth: Bool
        var id: Int64 { date.epochDays }
    }

    @Binding var displayedMonthStart: LocalDate
    let selectedDate: LocalDate?
    let today: LocalDate
    var showCardBackground: Bool = true
    let onSelectDate: (LocalDate) -> Void

    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @State private var swipeOffsetX: CGFloat = 0

    /// Always generates exactly 42 cells (6 rows × 7 columns) so month switches never cause vertical layout jumps.
    private var gridCells: [GridDayCell] {
        let firstOfMonth = displayedMonthStart.withDayOfMonth(1)
        let leadingCount = firstOfMonth.dayOfWeek - 1 // Monday = 1 -> 0 leading days
        let startDate = firstOfMonth.addingDays(-leadingCount)
        return (0..<42).map { offset in
            let d = startDate.addingDays(offset)
            return GridDayCell(
                date: d,
                isCurrentMonth: d.year == firstOfMonth.year && d.month == firstOfMonth.month
            )
        }
    }

    var body: some View {
        let cells = gridCells
        let isCurrentMonth = displayedMonthStart.year == today.year && displayedMonthStart.month == today.month

        VStack(spacing: GokeSpacing.sm) {
            // Month header with prev / title / today / next
            HStack(spacing: GokeSpacing.xs) {
                Button {
                    withAnimation(GokeMotion.snappy(policy: performance)) {
                        displayedMonthStart = displayedMonthStart.addingMonths(-1).withDayOfMonth(1)
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(theme.ink)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.mintCompact)
                .accessibilityLabel("上个月")

                Text("\(displayedMonthStart.year)年\(displayedMonthStart.month)月")
                    .font(GokeTypography.titleMedium.weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .accessibilityAddTraits(.isHeader)
                    .foregroundStyle(theme.ink)

                if !isCurrentMonth {
                    Button {
                        withAnimation(GokeMotion.snappy(policy: performance)) {
                            displayedMonthStart = today.withDayOfMonth(1)
                        }
                    } label: {
                        Text("今")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.onAccentContainer)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(theme.accentContainer))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.mintCompact)
                    .accessibilityLabel("回到本月")
                }

                Spacer(minLength: 0)

                Button {
                    withAnimation(GokeMotion.snappy(policy: performance)) {
                        displayedMonthStart = displayedMonthStart.addingMonths(1).withDayOfMonth(1)
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(theme.ink)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.mintCompact)
                .accessibilityLabel("下个月")
            }

            // Weekday header
            HStack(spacing: 0) {
                ForEach(GokeWhenFormatter.weekdayShorts, id: \.self) { label in
                    Text(label)
                        .font(GokeTypography.labelSmall.weight(.semibold))
                        .foregroundStyle(theme.muted)
                        .frame(maxWidth: .infinity)
                }
            }

            // Fixed 6×7 day cells with live horizontal swipe feedback
            let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
            LazyVGrid(columns: columns, spacing: 0) {
                ForEach(cells) { cell in
                    let dayDate = cell.date
                    let isSelected = selectedDate == dayDate
                    let isToday = dayDate == today
                    Button {
                        onSelectDate(dayDate)
                    } label: {
                        Text("\(dayDate.day)")
                            .font(GokeTypography.bodyMedium.weight(isSelected || isToday ? .semibold : .regular))
                            .monospacedDigit()
                            .foregroundStyle(
                                isSelected
                                    ? theme.onAccent
                                    : (isToday ? theme.accent : (cell.isCurrentMonth ? theme.ink : theme.muted.opacity(0.38)))
                            )
                            .frame(width: 34, height: 34)
                            .background {
                                if isSelected {
                                    Circle().fill(theme.accent)
                                } else if isToday {
                                    Circle().stroke(theme.accent, lineWidth: 1.5)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.mintCompact)
                    .accessibilityLabel("\(dayDate.month)月\(dayDate.day)日")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .offset(x: swipeOffsetX)
            .clipped()
        }
        .padding(.horizontal, showCardBackground ? GokeSpacing.md : 0)
        .padding(.vertical, showCardBackground ? GokeSpacing.md : GokeSpacing.xs)
        .background {
            if showCardBackground {
                RoundedRectangle(cornerRadius: GokeRadius.lg, style: .continuous)
                    .fill(theme.groupedSurface)
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onChanged { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard abs(dx) > abs(dy) * 1.3 else { return }
                    swipeOffsetX = max(-72, min(72, dx * 0.45))
                }
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    let isHorizontal = abs(dx) > abs(dy) * 1.3
                    let shouldSwitch = isHorizontal && (abs(dx) > 48 || abs(value.predictedEndTranslation.width) > 110)
                    if shouldSwitch {
                        let delta = dx < 0 ? 1 : -1
                        withAnimation(GokeMotion.snappy(policy: performance)) {
                            displayedMonthStart = displayedMonthStart.addingMonths(delta).withDayOfMonth(1)
                            swipeOffsetX = 0
                        }
                    } else {
                        withAnimation(GokeMotion.interactiveDrag(policy: performance)) {
                            swipeOffsetX = 0
                        }
                    }
                }
        )
    }
}

