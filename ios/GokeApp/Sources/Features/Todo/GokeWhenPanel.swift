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
            dayPart =
                pick.date.year == today.year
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
            let dayText =
                days.prefix(4).map { "\($0)" }.joined(separator: "、")
                + (days.count > 4 ? "…" : "")
            base = step == 1 ? "每月 \(dayText) 日" : "每 \(step) 月 \(dayText) 日"
        case .YEARLY:
            let months = byMonths.isEmpty ? [anchor.month] : byMonths.sorted()
            let days = byDays.isEmpty ? [anchor.day] : byDays.sorted()
            if step == 1 && months.count == 1 && days.count == 1 {
                base = "每年 \(months[0])月\(days[0])日"
            } else {
                let mText =
                    months.prefix(3).map { "\($0)月" }.joined(separator: "、")
                    + (months.count > 3 ? "…" : "")
                let dText =
                    days.prefix(3).map { "\($0)日" }.joined(separator: "、")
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
