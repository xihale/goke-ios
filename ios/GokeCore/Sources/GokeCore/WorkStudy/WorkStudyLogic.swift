import Foundation
import GokeCoreModel

/// Year + Month value (`YYYY-MM`) mirroring `java.time.YearMonth`.
public struct YearMonth: Sendable, Hashable, Comparable, Codable, CustomStringConvertible {
    public let year: Int
    public let month: Int

    public init(year: Int, month: Int) {
        self.year = year
        self.month = max(1, min(12, month))
    }

    public static func current(in timeZone: TimeZone = .current) -> YearMonth {
        let today = LocalDate.today(in: timeZone)
        return YearMonth(year: today.year, month: today.month)
    }

    public static func from(_ date: LocalDate) -> YearMonth {
        YearMonth(year: date.year, month: date.month)
    }

    public static func parse(_ raw: String) -> YearMonth? {
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "-")
        guard parts.count == 2,
              let y = Int(parts[0]),
              let m = Int(parts[1]),
              (1...12).contains(m)
        else { return nil }
        return YearMonth(year: y, month: m)
    }

    public var firstDay: LocalDate {
        LocalDate(year: year, month: month, day: 1)
    }

    public var lastDay: LocalDate {
        LocalDate(year: year, month: month, day: LocalDate.daysInMonth(year: year, month: month))
    }

    public func addingMonths(_ delta: Int) -> YearMonth {
        let total = year * 12 + (month - 1) + delta
        let newYear = total >= 0 ? total / 12 : ((total + 1) / 12 - 1)
        let newMonth = total - newYear * 12 + 1
        return YearMonth(year: newYear, month: newMonth)
    }

    public var description: String {
        String(format: "%04d-%02d", year, month)
    }

    public var displayChinese: String {
        "\(year) 年 \(month) 月"
    }

    public static func < (lhs: YearMonth, rhs: YearMonth) -> Bool {
        lhs.year != rhs.year ? lhs.year < rhs.year : lhs.month < rhs.month
    }
}

/// Single expanded local shift occurrence within a month.
public struct LocalShiftOccurrence: Sendable, Hashable, Identifiable {
    public var id: String { "\(courseId)#\(week)#\(date)#\(startPeriod)-\(endPeriod)" }
    public let courseId: String
    public let week: Int
    public let date: LocalDate
    public let startPeriod: Int
    public let endPeriod: Int
    public let startTime: LocalTime
    public let endTime: LocalTime
    public let hours: Double
    public let worked: Bool

    public init(
        courseId: String,
        week: Int,
        date: LocalDate,
        startPeriod: Int,
        endPeriod: Int,
        startTime: LocalTime,
        endTime: LocalTime,
        hours: Double,
        worked: Bool = false
    ) {
        self.courseId = courseId
        self.week = week
        self.date = date
        self.startPeriod = startPeriod
        self.endPeriod = endPeriod
        self.startTime = startTime
        self.endTime = endTime
        self.hours = hours
        self.worked = worked
    }
}

/// Monthly summary of local shift hours & wages (distinguishing worked vs estimated total).
public struct WorkStudyMonthSummary: Sendable, Hashable {
    public let month: YearMonth
    public let shifts: [LocalShiftOccurrence]
    public let workedHours: Double
    public let workedWage: Double
    public let totalHours: Double
    public let hourlyWage: Double
    public let estimatedWage: Double

    public init(
        month: YearMonth,
        shifts: [LocalShiftOccurrence],
        workedHours: Double,
        workedWage: Double,
        totalHours: Double,
        hourlyWage: Double,
        estimatedWage: Double
    ) {
        self.month = month
        self.shifts = shifts
        self.workedHours = workedHours
        self.workedWage = workedWage
        self.totalHours = totalHours
        self.hourlyWage = hourlyWage
        self.estimatedWage = estimatedWage
    }
}

/// Daily planned timesheet entry ready for submission to the work-study system.
public struct PlannedTimesheetEntry: Sendable, Hashable, Codable, Identifiable {
    public var id: String { workDate }
    public let workDate: String
    public let timeSequence: [String]
    public let hours: Double
    public let evaluation: String

    public init(
        workDate: String,
        timeSequence: [String],
        hours: Double,
        evaluation: String = WorkStudyLogic.defaultEvaluation
    ) {
        self.workDate = workDate
        self.timeSequence = timeSequence
        self.hours = hours
        self.evaluation = evaluation
    }
}

/// Comparison between remote cloud hours and local shift summary.
public struct WorkStudyHoursDiff: Sendable, Hashable {
    public let remoteHours: Double
    public let localHours: Double
    public let isMatched: Bool

    public init(remoteHours: Double, localHours: Double, isMatched: Bool) {
        self.remoteHours = remoteHours
        self.localHours = localHours
        self.isMatched = isMatched
    }
}

/// Pure Work-Study domain logic: monthly shift aggregation (worked vs estimated),
/// monotonic push guard, and daily timesheet entry planning with optional symmetric
/// `1 period = 1 hour` expansion.
public enum WorkStudyLogic {
    public static let defaultCourseTitle: String = "排班"
    public static let defaultEvaluation: String = "well"
    public static let hoursEpsilon: Double = 1e-4

    /// Recognizes shift courses: prefers `course.isShift` (`EventKind.SHIFT`),
    /// with fallback compatibility for legacy courses containing `"排班"`.
    public static func isShiftCourse(
        _ course: Course,
        fallbackKeyword: String = defaultCourseTitle
    ) -> Bool {
        if course.isShift { return true }
        let kw = fallbackKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return false }
        return course.name.localizedCaseInsensitiveContains(kw)
    }

    /// Strict monotonic push guard: only allow pushing when local hours strictly exceed cloud hours.
    public static func canPush(
        localHours: Double,
        cloudHours: Double
    ) -> Bool {
        localHours > cloudHours + hoursEpsilon
    }

    /// Alias matching Android's `canPushToCloud`.
    public static func canPushToCloud(
        localHours: Double,
        remoteHours: Double
    ) -> Bool {
        canPush(localHours: localHours, cloudHours: remoteHours)
    }

    /// Aggregates local shifts in `month` for the active semester.
    public static func summarizeMonth(
        snapshot: AppSnapshot,
        month: YearMonth,
        hourlyWage: Double,
        courseTitle: String = defaultCourseTitle,
        onePeriodOneHour: Bool = false,
        now: LocalDateTime = .now()
    ) -> WorkStudyMonthSummary {
        let live = snapshot.live()
        guard let semester = live.currentSemester else {
            return WorkStudyMonthSummary(
                month: month,
                shifts: [],
                workedHours: 0,
                workedWage: 0,
                totalHours: 0,
                hourlyWage: hourlyWage,
                estimatedWage: 0
            )
        }
        let keyword = courseTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchingCourses = live.courses.filter { c in
            c.semesterId == semester.id && isShiftCourse(c, fallbackKeyword: keyword)
        }
        guard !matchingCourses.isEmpty else {
            return WorkStudyMonthSummary(
                month: month,
                shifts: [],
                workedHours: 0,
                workedWage: 0,
                totalHours: 0,
                hourlyWage: hourlyWage,
                estimatedWage: 0
            )
        }

        let occurrences = CourseExpander.occurrences(
            semester: semester,
            courses: matchingCourses,
            exceptions: live.exceptions,
            from: month.firstDay,
            to: month.lastDay
        )

        var workedHours = 0.0
        var totalHours = 0.0
        var shifts: [LocalShiftOccurrence] = []
        shifts.reserveCapacity(occurrences.count)

        for occ in occurrences {
            let startTime = occ.start.time
            let endTime = occ.end.time
            let literalMinutes = endTime.totalMinutes - startTime.totalMinutes
            guard literalMinutes > 0 else { continue }
            let hours: Double
            if onePeriodOneHour {
                hours = Double(max(0, occ.endPeriod - occ.startPeriod + 1))
            } else {
                hours = Double(literalMinutes) / 60.0
            }
            guard hours > 0 else { continue }
            let isWorked = occ.date.atTime(endTime) <= now
            totalHours += hours
            if isWorked { workedHours += hours }
            shifts.append(
                LocalShiftOccurrence(
                    courseId: occ.course.id,
                    week: occ.originalWeek,
                    date: occ.date,
                    startPeriod: occ.startPeriod,
                    endPeriod: occ.endPeriod,
                    startTime: startTime,
                    endTime: endTime,
                    hours: hours,
                    worked: isWorked
                )
            )
        }

        return WorkStudyMonthSummary(
            month: month,
            shifts: shifts,
            workedHours: workedHours,
            workedWage: workedHours * hourlyWage,
            totalHours: totalHours,
            hourlyWage: hourlyWage,
            estimatedWage: totalHours * hourlyWage
        )
    }

    /// Groups monthly shifts by date into daily timesheet entries, skipping dates already in `existingDates`.
    /// When `onePeriodOneHour` is true, symmetrically pads each shift before & after to `(endPeriod - startPeriod + 1) * 60` minutes
    /// without overlapping previous shifts on the same day and clamped to `00:00–23:59`.
    public static func planFromLocalShifts(
        summary: WorkStudyMonthSummary,
        existingDates: Set<String> = [],
        evaluation: String = defaultEvaluation,
        onePeriodOneHour: Bool = false,
        onlyWorked: Bool = false,
        maxDate: LocalDate? = nil
    ) -> [PlannedTimesheetEntry] {
        let skippedDates = Set(existingDates.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        let filtered = summary.shifts.filter { shift in
            (maxDate == nil || shift.date <= maxDate!) && (!onlyWorked || shift.worked)
        }
        let grouped = Dictionary(grouping: filtered, by: { $0.date.description })
        let sortedKeys = grouped.keys.filter { !skippedDates.contains($0) }.sorted()

        return sortedKeys.map { workDate in
            let dayShifts = (grouped[workDate] ?? []).sorted { lhs, rhs in
                if lhs.startTime != rhs.startTime { return lhs.startTime < rhs.startTime }
                return lhs.startPeriod < rhs.startPeriod
            }
            if !onePeriodOneHour {
                let minutes = dayShifts.reduce(0) { $0 + max(0, $1.endTime.totalMinutes - $1.startTime.totalMinutes) }
                let sequence = dayShifts.map { "\(formatHHMM($0.startTime)) - \(formatHHMM($0.endTime))" }
                return PlannedTimesheetEntry(
                    workDate: workDate,
                    timeSequence: sequence,
                    hours: Double(minutes) / 60.0,
                    evaluation: evaluation
                )
            } else {
                var prevEndMin = 0
                var totalMinutes = 0
                let maxMin = 23 * 60 + 59
                let sequence = dayShifts.map { shift -> String in
                    let startMin = shift.startTime.totalMinutes
                    let endMin = shift.endTime.totalMinutes
                    let actualMin = max(0, endMin - startMin)
                    let targetMin = max(actualMin, (shift.endPeriod - shift.startPeriod + 1) * 60)
                    let deficit = max(0, targetMin - actualMin)
                    let padBefore = deficit / 2
                    var expandedStart = max(prevEndMin, startMin - padBefore)
                    if expandedStart + targetMin > maxMin {
                        expandedStart = max(prevEndMin, maxMin - targetMin)
                    }
                    let expandedEnd = min(maxMin, expandedStart + targetMin)
                    prevEndMin = expandedEnd
                    totalMinutes += max(0, expandedEnd - expandedStart)
                    let s = LocalTime(hour: expandedStart / 60, minute: expandedStart % 60)
                    let e = LocalTime(hour: expandedEnd / 60, minute: expandedEnd % 60)
                    return "\(formatHHMM(s)) - \(formatHHMM(e))"
                }
                return PlannedTimesheetEntry(
                    workDate: workDate,
                    timeSequence: sequence,
                    hours: Double(totalMinutes) / 60.0,
                    evaluation: evaluation
                )
            }
        }
    }

    /// Compares remote monthly hours against local worked/total hours.
    public static func compareWithRemote(
        summary: WorkStudyMonthSummary,
        remoteHours: Double
    ) -> WorkStudyHoursDiff {
        let matchesWorked = abs(remoteHours - summary.workedHours) < 0.05
        let matchesTotal = abs(remoteHours - summary.totalHours) < 0.05
        let matched = matchesWorked || matchesTotal
        let localRef: Double
        if matchesTotal {
            localRef = summary.totalHours
        } else if matchesWorked {
            localRef = summary.workedHours
        } else if summary.workedHours > 0.0 || summary.totalHours == 0.0 {
            localRef = summary.workedHours
        } else {
            localRef = summary.totalHours
        }
        return WorkStudyHoursDiff(
            remoteHours: remoteHours,
            localHours: localRef,
            isMatched: matched
        )
    }

    private static func formatHHMM(_ time: LocalTime) -> String {
        String(format: "%02d:%02d", time.hour, time.minute)
    }
}
