import Foundation
import GokeCoreModel

/// 勤工俭学削峰填谷与跨月结转策略。
public struct WorkStudyPolicy: Sendable, Hashable, Codable {
    public static let defaultWeeklyCapHours: Double = 8.0
    public static let defaultMonthlyCapHours: Double = 32.0
    public static let defaultDailySoftCapHours: Double = 4.0
    public static let defaultDailyHardCapHours: Double = 8.0

    public var weeklyCapHours: Double
    public var monthlyCapHours: Double
    public var dailySoftCapHours: Double
    public var dailyHardCapHours: Double
    public var enabled: Bool

    public init(
        weeklyCapHours: Double = WorkStudyPolicy.defaultWeeklyCapHours,
        monthlyCapHours: Double = WorkStudyPolicy.defaultMonthlyCapHours,
        dailySoftCapHours: Double = WorkStudyPolicy.defaultDailySoftCapHours,
        dailyHardCapHours: Double = WorkStudyPolicy.defaultDailyHardCapHours,
        enabled: Bool = true
    ) {
        self.weeklyCapHours = weeklyCapHours
        self.monthlyCapHours = monthlyCapHours
        self.dailySoftCapHours = dailySoftCapHours
        self.dailyHardCapHours = dailyHardCapHours
        self.enabled = enabled
    }

    public var weeklyCapMinutes: Int { Int((max(1.0, weeklyCapHours) * 60.0).rounded()) }
    public var monthlyCapMinutes: Int { Int((max(1.0, monthlyCapHours) * 60.0).rounded()) }
    public var dailySoftCapMinutes: Int { Int((max(1.0, dailySoftCapHours) * 60.0).rounded()) }
    public var dailyHardCapMinutes: Int {
        Int((max(max(1.0, dailySoftCapHours), dailyHardCapHours) * 60.0).rounded())
    }
}

/// 结转记录来源：报送后自动锁定记录，或用户手动录入/修正。
public enum WorkStudyCarryoverSource: String, Sendable, Hashable, Codable {
    case submitted = "SUBMITTED"
    case manual = "MANUAL"
}

/// 跨月结转台账条目（以源月份 `sourceMonth` 唯一标识，避免重复累计）。
public struct WorkStudyCarryoverRecord: Sendable, Hashable, Codable, Identifiable {
    public var id: String { sourceMonth }
    public var sourceMonth: String
    public var targetMonth: String
    public var minutes: Int
    public var sourceActualMinutes: Int
    public var sourceReportedMinutes: Int
    public var source: WorkStudyCarryoverSource
    public var updatedAt: Int64

    public init(
        sourceMonth: String,
        targetMonth: String,
        minutes: Int,
        sourceActualMinutes: Int = 0,
        sourceReportedMinutes: Int = 0,
        source: WorkStudyCarryoverSource = .submitted,
        updatedAt: Int64 = 0
    ) {
        self.sourceMonth = sourceMonth
        self.targetMonth = targetMonth
        self.minutes = minutes
        self.sourceActualMinutes = sourceActualMinutes
        self.sourceReportedMinutes = sourceReportedMinutes
        self.source = source
        self.updatedAt = updatedAt
    }

    public var hours: Double { Double(minutes) / 60.0 }
}

/// 当月某自然周片段（周一至周日，裁切到当月范围内）的工时分解。
public struct WorkStudyWeekBreakdown: Sendable, Hashable, Identifiable {
    public var id: String { "\(weekStart.description)_\(weekEnd.description)" }
    public let weekStart: LocalDate
    public let weekEnd: LocalDate
    public let rawMinutes: Int
    public let lockedMinutes: Int
    public let plannedMinutes: Int
    public let overCap: Bool
    public let lockedOverCap: Bool

    public var rawHours: Double { Double(rawMinutes) / 60.0 }
    public var lockedHours: Double { Double(lockedMinutes) / 60.0 }
    public var plannedHours: Double { Double(plannedMinutes) / 60.0 }
}

/// 单条削峰填谷或结转调剂记录类型。
public enum WorkStudyAdjustmentKind: String, Sendable, Hashable, Codable {
    case shavedInMonth
    case filledFromWeek
    case filledFromCarryIn
    case carriedOutNext
    case pendingInMonth
}

/// 调剂明细（用于在页面和报送确认抽屉中透明说明每一笔工时挪动）。
public struct WorkStudyAdjustment: Sendable, Hashable {
    public let kind: WorkStudyAdjustmentKind
    public let date: LocalDate?
    public let sourceDate: LocalDate?
    public let sourceMonth: YearMonth?
    public let targetMonth: YearMonth?
    public let minutes: Int
    public let timeRange: String?

    public init(
        kind: WorkStudyAdjustmentKind,
        date: LocalDate? = nil,
        sourceDate: LocalDate? = nil,
        sourceMonth: YearMonth? = nil,
        targetMonth: YearMonth? = nil,
        minutes: Int,
        timeRange: String? = nil
    ) {
        self.kind = kind
        self.date = date
        self.sourceDate = sourceDate
        self.sourceMonth = sourceMonth
        self.targetMonth = targetMonth
        self.minutes = minutes
        self.timeRange = timeRange
    }

    public var hours: Double { Double(minutes) / 60.0 }
}

/// 结转进入目标月份的工时来源信息。
public struct WorkStudyCarryInInfo: Sendable, Hashable {
    public let sourceMonth: YearMonth
    public let minutes: Int
    public let isRecorded: Bool
    public let sourceKind: WorkStudyCarryoverSource?

    public init(
        sourceMonth: YearMonth,
        minutes: Int,
        isRecorded: Bool,
        sourceKind: WorkStudyCarryoverSource? = nil
    ) {
        self.sourceMonth = sourceMonth
        self.minutes = minutes
        self.isRecorded = isRecorded
        self.sourceKind = sourceKind
    }

    public var hours: Double { Double(minutes) / 60.0 }
}

/// 报送条目的调剂元数据（供确认抽屉显示「含调剂 / 含结转」标签）。
public struct WorkStudyEntryMeta: Sendable, Hashable {
    public let originalMinutes: Int
    public let shavedMinutes: Int
    public let filledFromWeekMinutes: Int
    public let filledFromCarryInMinutes: Int

    public init(
        originalMinutes: Int,
        shavedMinutes: Int = 0,
        filledFromWeekMinutes: Int = 0,
        filledFromCarryInMinutes: Int = 0
    ) {
        self.originalMinutes = originalMinutes
        self.shavedMinutes = shavedMinutes
        self.filledFromWeekMinutes = filledFromWeekMinutes
        self.filledFromCarryInMinutes = filledFromCarryInMinutes
    }

    public var isAdjusted: Bool {
        shavedMinutes > 0 || filledFromWeekMinutes > 0 || filledFromCarryInMinutes > 0
    }
}

/// 单月削峰填谷与跨月结转规划结果。
public struct WorkStudyBalancePlan: Sendable, Hashable {
    public let month: YearMonth
    public let policy: WorkStudyPolicy
    public let actualMinutes: Int
    public let inScopeActualMinutes: Int
    public let carryInMinutes: Int
    public let carryInSources: [WorkStudyCarryInInfo]
    public let lockedRemoteMinutes: Int
    public let plannedEntries: [PlannedTimesheetEntry]
    public let entryMetaByDate: [String: WorkStudyEntryMeta]
    public let plannedSubmitMinutes: Int
    public let totalReportableMinutes: Int
    public let unplacedInMonthMinutes: Int
    public let carryOutMinutes: Int
    public let carryOutTargetMonth: YearMonth
    public let weeks: [WorkStudyWeekBreakdown]
    public let adjustments: [WorkStudyAdjustment]
    public let lockedOverCapWeeks: Int
    public let suggestedCarryoverRecord: WorkStudyCarryoverRecord?

    public var actualHours: Double { Double(actualMinutes) / 60.0 }
    public var inScopeActualHours: Double { Double(inScopeActualMinutes) / 60.0 }
    public var carryInHours: Double { Double(carryInMinutes) / 60.0 }
    public var lockedRemoteHours: Double { Double(lockedRemoteMinutes) / 60.0 }
    public var plannedSubmitHours: Double { Double(plannedSubmitMinutes) / 60.0 }
    public var totalReportableHours: Double { Double(totalReportableMinutes) / 60.0 }
    public var unplacedInMonthHours: Double { Double(unplacedInMonthMinutes) / 60.0 }
    public var carryOutHours: Double { Double(carryOutMinutes) / 60.0 }

    public var hasBalancedChanges: Bool {
        !adjustments.isEmpty
            || carryInMinutes > 0
            || carryOutMinutes > 0
            || unplacedInMonthMinutes > 0
            || lockedOverCapWeeks > 0
    }
}

/// 勤工俭学「削峰填谷 + 跨月结转」纯领域规划器。
///
/// 原则：
/// 1. 绝不修改本地排班课表，只在报送计划与结转台账层进行调剂；
/// 2. 内部全程使用整数分钟计算，杜绝浮点舍入漂移；
/// 3. 云端已报记录严格锁定（不覆写、不删除），计入对应自然周与月度已用额度；
/// 4. 周超额优先在当月其他空闲且未满额的自然周填补；月超额先记录并结转至下月填报。
public enum WorkStudyBalancePlanner {
    private static let dayMaxMin = 23 * 60 + 59
    private static let minFillChunkMin = 15
    private static let fallbackDayStartMin = 8 * 60
    private static let fallbackDayEndMin = 22 * 60

    private static let preferredWindows: [(Int, Int)] = [
        (14 * 60, 18 * 60),
        (8 * 60 + 30, 12 * 60),
        (18 * 60 + 30, 21 * 60 + 30),
    ]

    private struct MinuteRange: Hashable {
        var start: Int
        var end: Int
        var length: Int { max(0, end - start) }
        func format() -> String { "\(formatMin(start)) - \(formatMin(end))" }
    }

    private final class MutableDay {
        let date: LocalDate
        let originalMinutes: Int
        var ranges: [MinuteRange]
        var shavedMinutes: Int = 0
        var filledFromWeekMinutes: Int = 0
        var filledFromCarryInMinutes: Int = 0

        init(date: LocalDate, originalMinutes: Int, ranges: [MinuteRange]) {
            self.date = date
            self.originalMinutes = originalMinutes
            self.ranges = ranges
        }

        var totalMinutes: Int { ranges.reduce(0) { $0 + $1.length } }
    }

    private struct OverflowToken {
        let minutes: Int
        let sourceDate: LocalDate?
        let sourceMonth: YearMonth?
    }

    private struct CandidateSlot {
        let date: LocalDate
        let weekTotal: Int
        let isBlankDay: Bool
        let isWeekday: Bool
        let range: MinuteRange
    }

    // MARK: - Carryover Persistence Helpers

    public static func encodeCarryovers(_ records: [WorkStudyCarryoverRecord]) -> String {
        guard !records.isEmpty else { return "" }
        guard let data = try? JSONEncoder().encode(records),
            let string = String(data: data, encoding: .utf8)
        else {
            return ""
        }
        return string
    }

    public static func decodeCarryovers(_ raw: String) -> [WorkStudyCarryoverRecord] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            let data = trimmed.data(using: .utf8),
            let decoded = try? JSONDecoder().decode([WorkStudyCarryoverRecord].self, from: data)
        else {
            return []
        }
        return
            decoded
            .filter {
                YearMonth.parse($0.sourceMonth) != nil && YearMonth.parse($0.targetMonth) != nil && $0.minutes >= 0
            }
            .sorted { $0.sourceMonth < $1.sourceMonth }
    }

    public static func upsertCarryover(
        existing: [WorkStudyCarryoverRecord],
        record: WorkStudyCarryoverRecord
    ) -> [WorkStudyCarryoverRecord] {
        (existing.filter { $0.sourceMonth != record.sourceMonth } + [record])
            .sorted { $0.sourceMonth < $1.sourceMonth }
    }

    public static func removeCarryover(
        existing: [WorkStudyCarryoverRecord],
        sourceMonth: String
    ) -> [WorkStudyCarryoverRecord] {
        existing.filter { $0.sourceMonth != sourceMonth }
    }

    // MARK: - Carry-in Resolution

    public static func resolveCarryIn(
        snapshot: AppSnapshot,
        targetMonth: YearMonth,
        recordedCarryovers: [WorkStudyCarryoverRecord],
        hourlyWage: Double,
        courseTitle: String = WorkStudyLogic.defaultCourseTitle,
        onePeriodOneHour: Bool = false,
        policy: WorkStudyPolicy = WorkStudyPolicy()
    ) -> [WorkStudyCarryInInfo] {
        guard policy.enabled else { return [] }

        let recordedBySource = Dictionary(
            recordedCarryovers.map { ($0.sourceMonth, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let prevMonth = targetMonth.addingMonths(-1)
        let live = snapshot.live()
        let semester = live.currentSemester

        if let rec = recordedBySource[prevMonth.description] {
            return rec.minutes > 0
                ? [
                    WorkStudyCarryInInfo(
                        sourceMonth: prevMonth, minutes: rec.minutes, isRecorded: true, sourceKind: rec.source)
                ]
                : []
        }

        let semStartMonth = semester.map { YearMonth.from($0.week1Monday) }
        let earliestRecordedMonth = recordedCarryovers.compactMap { YearMonth.parse($0.sourceMonth) }.min()
        let candidates = [semStartMonth, earliestRecordedMonth].compactMap { $0 }
        guard let earliestMonth = candidates.min(), earliestMonth <= prevMonth else {
            return []
        }

        let monthlyCapMin = policy.monthlyCapMinutes
        var cur = earliestMonth
        var carryMin = 0
        while cur <= prevMonth {
            if let recorded = recordedBySource[cur.description] {
                carryMin = max(0, recorded.minutes)
            } else {
                let monthSummary = WorkStudyLogic.summarizeMonth(
                    snapshot: snapshot,
                    month: cur,
                    hourlyWage: hourlyWage,
                    courseTitle: courseTitle,
                    onePeriodOneHour: onePeriodOneHour
                )
                let actualMin = summaryTotalMinutes(monthSummary.shifts, onePeriodOneHour: onePeriodOneHour)
                let demand = actualMin + carryMin
                carryMin = max(0, demand - monthlyCapMin)
            }
            cur = cur.addingMonths(1)
        }

        return carryMin > 0
            ? [WorkStudyCarryInInfo(sourceMonth: prevMonth, minutes: carryMin, isRecorded: false, sourceKind: nil)]
            : []
    }

    // MARK: - Silent Sync Guard

    public static func isSafeForSilentSync(
        summary: WorkStudyMonthSummary,
        remoteItems: [WorkStudyTimesheetItem],
        carryInMinutes: Int,
        onePeriodOneHour: Bool,
        policy: WorkStudyPolicy,
        today: LocalDate
    ) -> Bool {
        guard policy.enabled else { return true }
        if carryInMinutes > 0 { return false }
        let month = summary.month
        let lockedByDate = parseLockedMinutesByDate(remoteItems: remoteItems, month: month)
        let rawByDate = buildRawRangesByDate(
            shifts: summary.shifts,
            onePeriodOneHour: onePeriodOneHour,
            excludedDates: Set(lockedByDate.keys),
            maxDate: today
        )
        let lockedSum = lockedByDate.values.reduce(0, +)
        let rawSum = rawByDate.values.reduce(0) { acc, list in acc + list.reduce(0) { $0 + $1.length } }
        if lockedSum + rawSum > policy.monthlyCapMinutes { return false }

        let weeks = monthWeekSegments(month)
        let weeklyCapMin = policy.weeklyCapMinutes
        for (wStart, wEnd) in weeks {
            var weekMin = 0
            var d = wStart
            while d <= wEnd {
                weekMin += lockedByDate[d] ?? 0
                weekMin += (rawByDate[d] ?? []).reduce(0) { $0 + $1.length }
                d = d.addingDays(1)
            }
            if weekMin > weeklyCapMin { return false }
        }
        return true
    }

    // MARK: - Plan Month

    public static func planMonth(
        snapshot: AppSnapshot?,
        summary: WorkStudyMonthSummary,
        remoteItems: [WorkStudyTimesheetItem] = [],
        carryIn: [WorkStudyCarryInInfo] = [],
        policy: WorkStudyPolicy = WorkStudyPolicy(),
        onePeriodOneHour: Bool = false,
        maxDate: LocalDate? = nil,
        evaluation: String = WorkStudyLogic.defaultEvaluation,
        courseTitle: String = WorkStudyLogic.defaultCourseTitle
    ) -> WorkStudyBalancePlan {
        let month = summary.month
        let lockedByDate = parseLockedMinutesByDate(remoteItems: remoteItems, month: month)
        let lockedTotalMin = lockedByDate.values.reduce(0, +)
        let carryInTotalMin = policy.enabled ? carryIn.reduce(0) { $0 + max(0, $1.minutes) } : 0

        let allRawByDate = buildRawRangesByDate(
            shifts: summary.shifts,
            onePeriodOneHour: onePeriodOneHour,
            excludedDates: [],
            maxDate: nil
        )
        let actualMinutes = allRawByDate.values.reduce(0) { acc, list in acc + list.reduce(0) { $0 + $1.length } }
        let inScopeAllByDate = buildRawRangesByDate(
            shifts: summary.shifts,
            onePeriodOneHour: onePeriodOneHour,
            excludedDates: [],
            maxDate: maxDate
        )
        let inScopeActualMinutes = inScopeAllByDate.values.reduce(0) { acc, list in
            acc + list.reduce(0) { $0 + $1.length }
        }
        let weeks = monthWeekSegments(month)

        if !policy.enabled {
            let entries = WorkStudyLogic.planFromLocalShifts(
                summary: summary,
                existingDates: Set(lockedByDate.keys.map(\.description)),
                evaluation: evaluation,
                onePeriodOneHour: onePeriodOneHour,
                maxDate: maxDate
            )
            var plannedByDate: [LocalDate: Int] = [:]
            var meta: [String: WorkStudyEntryMeta] = [:]
            for entry in entries {
                let mins = Int((entry.hours * 60.0).rounded())
                if let d = LocalDate.parse(entry.workDate) {
                    plannedByDate[d] = mins
                }
                meta[entry.workDate] = WorkStudyEntryMeta(originalMinutes: mins)
            }
            let plannedSubmitMin = plannedByDate.values.reduce(0, +)
            let weekBreakdowns = weeks.map { wStart, wEnd in
                var rawM = 0
                var lockM = 0
                var planM = 0
                var d = wStart
                while d <= wEnd {
                    rawM += (allRawByDate[d] ?? []).reduce(0) { $0 + $1.length }
                    lockM += lockedByDate[d] ?? 0
                    planM += (lockedByDate[d] ?? 0) + (plannedByDate[d] ?? 0)
                    d = d.addingDays(1)
                }
                return WorkStudyWeekBreakdown(
                    weekStart: wStart,
                    weekEnd: wEnd,
                    rawMinutes: rawM,
                    lockedMinutes: lockM,
                    plannedMinutes: planM,
                    overCap: false,
                    lockedOverCap: false
                )
            }
            return WorkStudyBalancePlan(
                month: month,
                policy: policy,
                actualMinutes: actualMinutes,
                inScopeActualMinutes: inScopeActualMinutes,
                carryInMinutes: 0,
                carryInSources: [],
                lockedRemoteMinutes: lockedTotalMin,
                plannedEntries: entries,
                entryMetaByDate: meta,
                plannedSubmitMinutes: plannedSubmitMin,
                totalReportableMinutes: lockedTotalMin + plannedSubmitMin,
                unplacedInMonthMinutes: 0,
                carryOutMinutes: 0,
                carryOutTargetMonth: month.addingMonths(1),
                weeks: weekBreakdowns,
                adjustments: [],
                lockedOverCapWeeks: 0,
                suggestedCarryoverRecord: nil
            )
        }

        let weeklyCapMin = policy.weeklyCapMinutes
        let monthlyCapMin = policy.monthlyCapMinutes
        let dailySoftMin = min(policy.dailySoftCapMinutes, weeklyCapMin)
        let dailyHardMin = min(policy.dailyHardCapMinutes, weeklyCapMin)

        let fullMutableMin = allRawByDate.reduce(0) { acc, pair in
            lockedByDate[pair.key] != nil ? acc : acc + pair.value.reduce(0) { $0 + $1.length }
        }
        let fullDemandMin = lockedTotalMin + fullMutableMin + carryInTotalMin
        let projectedCarryOutMin = max(0, fullDemandMin - max(monthlyCapMin, lockedTotalMin))

        var mutableByDate: [LocalDate: MutableDay] = [:]
        for (date, ranges) in inScopeAllByDate where lockedByDate[date] == nil {
            let origMin = ranges.reduce(0) { $0 + $1.length }
            if origMin > 0 {
                mutableByDate[date] = MutableDay(date: date, originalMinutes: origMin, ranges: ranges)
            }
        }

        var adjustments: [WorkStudyAdjustment] = []
        var weeklyOverflowTokens: [OverflowToken] = []
        var lockedOverCapWeeks = 0

        // 1. Weekly shaving
        for (wStart, wEnd) in weeks {
            let weekDates = datesBetween(wStart, wEnd)
            let weekLocked = weekDates.reduce(0) { $0 + (lockedByDate[$1] ?? 0) }
            if weekLocked > weeklyCapMin { lockedOverCapWeeks += 1 }
            let weekMutableDays = weekDates.compactMap { mutableByDate[$0] }
            let weekMutableMin = weekMutableDays.reduce(0) { $0 + $1.totalMinutes }
            let excess = (weekLocked + weekMutableMin) - weeklyCapMin
            if excess <= 0 || weekMutableMin <= 0 { continue }

            var remainingToShave = min(excess, weekMutableMin)
            let candidates = weekMutableDays.sorted {
                if $0.totalMinutes != $1.totalMinutes { return $0.totalMinutes > $1.totalMinutes }
                return $0.date > $1.date
            }
            for day in candidates {
                if remainingToShave <= 0 { break }
                let shaved = trimDayFromEnd(day, maxTrimMinutes: remainingToShave)
                if shaved > 0 {
                    day.shavedMinutes += shaved
                    remainingToShave -= shaved
                    weeklyOverflowTokens.append(OverflowToken(minutes: shaved, sourceDate: day.date, sourceMonth: nil))
                    adjustments.append(
                        WorkStudyAdjustment(kind: .shavedInMonth, date: day.date, minutes: shaved)
                    )
                }
            }
        }

        // 2. Monthly cap shaving
        var monthKeptMin = lockedTotalMin + mutableByDate.values.reduce(0) { $0 + $1.totalMinutes }
        var carryOutFromDirectShave = 0
        if monthKeptMin > monthlyCapMin {
            var monthExcess = monthKeptMin - max(monthlyCapMin, lockedTotalMin)
            let daysLatestFirst = mutableByDate.values
                .filter { $0.totalMinutes > 0 }
                .sorted { $0.date > $1.date }
            for day in daysLatestFirst {
                if monthExcess <= 0 { break }
                let shaved = trimDayFromEnd(day, maxTrimMinutes: monthExcess)
                if shaved > 0 {
                    day.shavedMinutes += shaved
                    monthExcess -= shaved
                    monthKeptMin -= shaved
                    carryOutFromDirectShave += shaved
                    adjustments.append(
                        WorkStudyAdjustment(kind: .shavedInMonth, date: day.date, minutes: shaved)
                    )
                }
            }
        }

        // 3. Split pool into fill budget and carry-out
        let carryInTokens =
            carryIn
            .filter { $0.minutes > 0 }
            .map { OverflowToken(minutes: $0.minutes, sourceDate: nil, sourceMonth: $0.sourceMonth) }
        let totalPoolMin = carryInTotalMin + weeklyOverflowTokens.reduce(0) { $0 + $1.minutes }
        let roomInMonthMin = max(0, monthlyCapMin - monthKeptMin)
        let effectiveFillBudgetMin = min(totalPoolMin, roomInMonthMin)

        var actualCarryOutMin: Int
        if maxDate == nil {
            actualCarryOutMin = carryOutFromDirectShave + max(0, totalPoolMin - effectiveFillBudgetMin)
        } else {
            actualCarryOutMin = projectedCarryOutMin
        }

        // 4. Fill overflow back into eligible open slots within the month
        let classBusyByDate = extractClassBusyRanges(snapshot: snapshot, month: month, courseTitle: courseTitle)
        let eligibleEnd = maxDate.map { min($0, month.lastDay) } ?? month.lastDay
        let monthDates = datesBetween(month.firstDay, eligibleEnd).filter { lockedByDate[$0] == nil }

        var remainingFillBudget = effectiveFillBudgetMin
        var unplacedInMonthMin = 0

        let orderedTokens = carryInTokens + weeklyOverflowTokens
        for token in orderedTokens {
            if token.minutes <= 0 { continue }
            let allocatable = min(token.minutes, remainingFillBudget)
            let overflowFromToken = token.minutes - allocatable
            if allocatable > 0 {
                let placed = fillTokenIntoMonth(
                    amount: allocatable,
                    token: token,
                    monthDates: monthDates,
                    weeks: weeks,
                    lockedByDate: lockedByDate,
                    mutableByDate: &mutableByDate,
                    classBusyByDate: classBusyByDate,
                    weeklyCapMin: weeklyCapMin,
                    dailySoftMin: dailySoftMin,
                    dailyHardMin: dailyHardMin,
                    adjustments: &adjustments
                )
                remainingFillBudget -= placed
                let unplaced = allocatable - placed
                if unplaced > 0 {
                    if maxDate == nil {
                        actualCarryOutMin += unplaced
                    } else {
                        unplacedInMonthMin += unplaced
                    }
                }
            }
            if overflowFromToken > 0 && maxDate != nil {
                let remainingCarryRoom = max(0, actualCarryOutMin - carryOutFromDirectShave)
                if remainingCarryRoom == 0 {
                    unplacedInMonthMin += overflowFromToken
                }
            }
        }

        let targetNextMonth = month.addingMonths(1)
        if actualCarryOutMin > 0 {
            adjustments.append(
                WorkStudyAdjustment(kind: .carriedOutNext, targetMonth: targetNextMonth, minutes: actualCarryOutMin)
            )
        }
        if unplacedInMonthMin > 0 {
            adjustments.append(
                WorkStudyAdjustment(kind: .pendingInMonth, minutes: unplacedInMonthMin)
            )
        }

        // 5. Build ordered merged PlannedTimesheetEntry list & metadata
        var entries: [PlannedTimesheetEntry] = []
        var metaMap: [String: WorkStudyEntryMeta] = [:]
        var plannedByDate: [LocalDate: Int] = [:]

        for date in mutableByDate.keys.sorted() {
            guard let day = mutableByDate[date] else { continue }
            let merged = mergeRanges(day.ranges)
            let totalMin = merged.reduce(0) { $0 + $1.length }
            if totalMin <= 0 { continue }
            let workDate = date.description
            entries.append(
                PlannedTimesheetEntry(
                    workDate: workDate,
                    timeSequence: merged.map { $0.format() },
                    hours: Double(totalMin) / 60.0,
                    evaluation: evaluation
                )
            )
            plannedByDate[date] = totalMin
            metaMap[workDate] = WorkStudyEntryMeta(
                originalMinutes: day.originalMinutes,
                shavedMinutes: day.shavedMinutes,
                filledFromWeekMinutes: day.filledFromWeekMinutes,
                filledFromCarryInMinutes: day.filledFromCarryInMinutes
            )
        }

        let plannedSubmitMin = plannedByDate.values.reduce(0, +)
        let totalReportableMin = lockedTotalMin + plannedSubmitMin

        let weekBreakdowns = weeks.map { wStart, wEnd in
            let days = datesBetween(wStart, wEnd)
            let rawM = days.reduce(0) { $0 + (allRawByDate[$1] ?? []).reduce(0) { $0 + $1.length } }
            let lockM = days.reduce(0) { $0 + (lockedByDate[$1] ?? 0) }
            let planM = days.reduce(0) { $0 + (lockedByDate[$1] ?? 0) + (plannedByDate[$1] ?? 0) }
            let unlockedRaw = days.reduce(0) { acc, d in
                lockedByDate[d] != nil ? acc : acc + (allRawByDate[d] ?? []).reduce(0) { $0 + $1.length }
            }
            return WorkStudyWeekBreakdown(
                weekStart: wStart,
                weekEnd: wEnd,
                rawMinutes: rawM,
                lockedMinutes: lockM,
                plannedMinutes: planM,
                overCap: unlockedRaw + lockM > weeklyCapMin,
                lockedOverCap: lockM > weeklyCapMin
            )
        }

        let suggestedRecord: WorkStudyCarryoverRecord? =
            actualCarryOutMin > 0
            ? WorkStudyCarryoverRecord(
                sourceMonth: month.description,
                targetMonth: targetNextMonth.description,
                minutes: actualCarryOutMin,
                sourceActualMinutes: actualMinutes,
                sourceReportedMinutes: totalReportableMin,
                source: .submitted
            )
            : nil

        return WorkStudyBalancePlan(
            month: month,
            policy: policy,
            actualMinutes: actualMinutes,
            inScopeActualMinutes: inScopeActualMinutes,
            carryInMinutes: carryInTotalMin,
            carryInSources: carryIn.filter { $0.minutes > 0 },
            lockedRemoteMinutes: lockedTotalMin,
            plannedEntries: entries,
            entryMetaByDate: metaMap,
            plannedSubmitMinutes: plannedSubmitMin,
            totalReportableMinutes: totalReportableMin,
            unplacedInMonthMinutes: unplacedInMonthMin,
            carryOutMinutes: actualCarryOutMin,
            carryOutTargetMonth: targetNextMonth,
            weeks: weekBreakdowns,
            adjustments: adjustments,
            lockedOverCapWeeks: lockedOverCapWeeks,
            suggestedCarryoverRecord: suggestedRecord
        )
    }

    // MARK: - Private Helpers

    private static func fillTokenIntoMonth(
        amount: Int,
        token: OverflowToken,
        monthDates: [LocalDate],
        weeks: [(LocalDate, LocalDate)],
        lockedByDate: [LocalDate: Int],
        mutableByDate: inout [LocalDate: MutableDay],
        classBusyByDate: [LocalDate: [MinuteRange]],
        weeklyCapMin: Int,
        dailySoftMin: Int,
        dailyHardMin: Int,
        adjustments: inout [WorkStudyAdjustment]
    ) -> Int {
        var remaining = amount
        let passes = dailySoftMin < dailyHardMin ? [dailySoftMin, dailyHardMin] : [dailyHardMin]
        for dayCap in passes {
            if remaining <= 0 { break }
            while remaining > 0 {
                let weekTotals: [(LocalDate, LocalDate, Int)] = weeks.map { wStart, wEnd in
                    let total = datesBetween(wStart, wEnd).reduce(0) {
                        $0 + (lockedByDate[$1] ?? 0) + (mutableByDate[$1]?.totalMinutes ?? 0)
                    }
                    return (wStart, wEnd, total)
                }

                var bestCandidate: CandidateSlot?
                for date in monthDates {
                    guard let week = weekTotals.first(where: { date >= $0.0 && date <= $0.1 }) else { continue }
                    let weekRoom = max(0, weeklyCapMin - week.2)
                    if weekRoom <= 0 { continue }
                    let curDayMin = mutableByDate[date]?.totalMinutes ?? 0
                    let dayRoom = max(0, dayCap - curDayMin)
                    if dayRoom <= 0 { continue }
                    let existingRanges = mutableByDate[date]?.ranges ?? []
                    guard
                        let freeSlot = findFreeSlot(
                            desiredMinutes: min(remaining, min(weekRoom, dayRoom)),
                            existingShifts: existingRanges,
                            classBusy: classBusyByDate[date] ?? []
                        )
                    else { continue }
                    let slotLen = freeSlot.length
                    if slotLen <= 0 { continue }
                    if slotLen < minFillChunkMin && remaining >= minFillChunkMin { continue }
                    let cand = CandidateSlot(
                        date: date,
                        weekTotal: week.2,
                        isBlankDay: curDayMin == 0,
                        isWeekday: date.dayOfWeek != 6 && date.dayOfWeek != 7,
                        range: freeSlot
                    )
                    if let curBest = bestCandidate {
                        if isBetterCandidate(cand, than: curBest) {
                            bestCandidate = cand
                        }
                    } else {
                        bestCandidate = cand
                    }
                }

                guard let candidate = bestCandidate else { break }
                let day: MutableDay
                if let existing = mutableByDate[candidate.date] {
                    day = existing
                } else {
                    day = MutableDay(date: candidate.date, originalMinutes: 0, ranges: [])
                    mutableByDate[candidate.date] = day
                }
                day.ranges.append(candidate.range)
                day.ranges.sort {
                    if $0.start != $1.start { return $0.start < $1.start }
                    return $0.end < $1.end
                }
                let placed = candidate.range.length
                remaining -= placed

                if let srcMonth = token.sourceMonth {
                    day.filledFromCarryInMinutes += placed
                    adjustments.append(
                        WorkStudyAdjustment(
                            kind: .filledFromCarryIn,
                            date: candidate.date,
                            sourceMonth: srcMonth,
                            minutes: placed,
                            timeRange: candidate.range.format()
                        )
                    )
                } else {
                    day.filledFromWeekMinutes += placed
                    adjustments.append(
                        WorkStudyAdjustment(
                            kind: .filledFromWeek,
                            date: candidate.date,
                            sourceDate: token.sourceDate,
                            minutes: placed,
                            timeRange: candidate.range.format()
                        )
                    )
                }
            }
        }
        return amount - remaining
    }

    private static func isBetterCandidate(_ lhs: CandidateSlot, than rhs: CandidateSlot) -> Bool {
        if lhs.weekTotal != rhs.weekTotal { return lhs.weekTotal < rhs.weekTotal }
        if lhs.isBlankDay != rhs.isBlankDay { return lhs.isBlankDay }
        if lhs.isWeekday != rhs.isWeekday { return lhs.isWeekday }
        return lhs.date < rhs.date
    }

    private static func findFreeSlot(
        desiredMinutes: Int,
        existingShifts: [MinuteRange],
        classBusy: [MinuteRange]
    ) -> MinuteRange? {
        guard desiredMinutes > 0 else { return nil }
        let shiftBusy = mergeRanges(existingShifts)
        let combinedBusy = mergeRanges(existingShifts + classBusy)

        for (wStart, wEnd) in preferredWindows {
            if let slot = firstGapInWindow(wStart, wEnd, busy: combinedBusy, desiredMinutes: desiredMinutes) {
                return slot
            }
        }
        if let slot = firstGapInWindow(
            fallbackDayStartMin, fallbackDayEndMin, busy: combinedBusy, desiredMinutes: desiredMinutes)
        {
            return slot
        }
        for (wStart, wEnd) in preferredWindows {
            if let slot = firstGapInWindow(wStart, wEnd, busy: shiftBusy, desiredMinutes: desiredMinutes) {
                return slot
            }
        }
        if let slot = firstGapInWindow(
            fallbackDayStartMin, fallbackDayEndMin, busy: shiftBusy, desiredMinutes: desiredMinutes)
        {
            return slot
        }
        return firstGapInWindow(0, dayMaxMin, busy: shiftBusy, desiredMinutes: desiredMinutes)
    }

    private static func firstGapInWindow(
        _ windowStart: Int,
        _ windowEnd: Int,
        busy: [MinuteRange],
        desiredMinutes: Int
    ) -> MinuteRange? {
        var cursor = windowStart
        var best: MinuteRange?
        for b in busy {
            if b.end <= cursor { continue }
            if b.start >= windowEnd { break }
            if b.start > cursor {
                let gapEnd = min(b.start, windowEnd)
                let gapLen = gapEnd - cursor
                if gapLen >= desiredMinutes {
                    return MinuteRange(start: cursor, end: cursor + desiredMinutes)
                }
                if best == nil || gapLen > best!.length {
                    best = MinuteRange(start: cursor, end: gapEnd)
                }
            }
            cursor = max(cursor, b.end)
            if cursor >= windowEnd { break }
        }
        if cursor < windowEnd {
            let gapLen = windowEnd - cursor
            if gapLen >= desiredMinutes {
                return MinuteRange(start: cursor, end: cursor + desiredMinutes)
            }
            if best == nil || gapLen > best!.length {
                best = MinuteRange(start: cursor, end: windowEnd)
            }
        }
        if let best, best.length >= min(desiredMinutes, minFillChunkMin) {
            return best
        }
        return nil
    }

    private static func trimDayFromEnd(_ day: MutableDay, maxTrimMinutes: Int) -> Int {
        var remaining = maxTrimMinutes
        var shaved = 0
        while remaining > 0 && !day.ranges.isEmpty {
            let lastIdx = day.ranges.count - 1
            let last = day.ranges[lastIdx]
            if last.length <= remaining {
                shaved += last.length
                remaining -= last.length
                day.ranges.removeLast()
            } else {
                day.ranges[lastIdx] = MinuteRange(start: last.start, end: last.end - remaining)
                shaved += remaining
                remaining = 0
            }
        }
        return shaved
    }

    private static func buildRawRangesByDate(
        shifts: [LocalShiftOccurrence],
        onePeriodOneHour: Bool,
        excludedDates: Set<LocalDate>,
        maxDate: LocalDate?
    ) -> [LocalDate: [MinuteRange]] {
        var result: [LocalDate: [MinuteRange]] = [:]
        let filtered = shifts.filter { shift in
            !excludedDates.contains(shift.date) && (maxDate == nil || shift.date <= maxDate!)
        }
        let grouped = Dictionary(grouping: filtered, by: \.date)
        for date in grouped.keys.sorted() {
            let sorted = (grouped[date] ?? []).sorted {
                if $0.startTime != $1.startTime { return $0.startTime < $1.startTime }
                return $0.startPeriod < $1.startPeriod
            }
            let ranges: [MinuteRange]
            if !onePeriodOneHour {
                ranges = sorted.compactMap { s in
                    let startMin = s.startTime.totalMinutes
                    let endMin = s.endTime.totalMinutes
                    return endMin > startMin ? MinuteRange(start: startMin, end: endMin) : nil
                }
            } else {
                var prevEndMin = 0
                ranges = sorted.compactMap { s in
                    let startMin = s.startTime.totalMinutes
                    let endMin = s.endTime.totalMinutes
                    let actualMin = max(0, endMin - startMin)
                    let targetMin = max(actualMin, (s.endPeriod - s.startPeriod + 1) * 60)
                    let deficit = max(0, targetMin - actualMin)
                    let padBefore = deficit / 2
                    var expandedStart = max(prevEndMin, startMin - padBefore)
                    if expandedStart + targetMin > dayMaxMin {
                        expandedStart = max(prevEndMin, dayMaxMin - targetMin)
                    }
                    let expandedEnd = min(dayMaxMin, expandedStart + targetMin)
                    prevEndMin = expandedEnd
                    return expandedEnd > expandedStart ? MinuteRange(start: expandedStart, end: expandedEnd) : nil
                }
            }
            if !ranges.isEmpty {
                result[date] = ranges
            }
        }
        return result
    }

    private static func summaryTotalMinutes(
        _ shifts: [LocalShiftOccurrence],
        onePeriodOneHour: Bool
    ) -> Int {
        buildRawRangesByDate(shifts: shifts, onePeriodOneHour: onePeriodOneHour, excludedDates: [], maxDate: nil)
            .values
            .reduce(0) { acc, list in acc + list.reduce(0) { $0 + $1.length } }
    }

    private static func parseLockedMinutesByDate(
        remoteItems: [WorkStudyTimesheetItem],
        month: YearMonth
    ) -> [LocalDate: Int] {
        var out: [LocalDate: Int] = [:]
        for item in remoteItems {
            guard let date = LocalDate.parse(item.workDate.trimmingCharacters(in: .whitespacesAndNewlines)),
                YearMonth.from(date) == month
            else { continue }
            let mins: Int
            if item.workingHours > 0.0 {
                mins = Int((item.workingHours * 60.0).rounded())
            } else {
                mins = parseTimeSequenceMinutes(item.timeSequence)
            }
            out[date] = (out[date] ?? 0) + max(0, mins)
        }
        return out
    }

    private static func parseTimeSequenceMinutes(_ timeSequence: [String]) -> Int {
        var total = 0
        for raw in timeSequence {
            let parts = raw.split(whereSeparator: { $0 == "-" || $0 == "–" || $0 == "—" })
            guard parts.count == 2,
                let s = LocalTime.parse(parts[0].trimmingCharacters(in: .whitespacesAndNewlines)),
                let e = LocalTime.parse(parts[1].trimmingCharacters(in: .whitespacesAndNewlines))
            else { continue }
            let diff = e.totalMinutes - s.totalMinutes
            if diff > 0 { total += diff }
        }
        return total
    }

    private static func extractClassBusyRanges(
        snapshot: AppSnapshot?,
        month: YearMonth,
        courseTitle: String
    ) -> [LocalDate: [MinuteRange]] {
        guard let live = snapshot?.live(), let semester = live.currentSemester else { return [:] }
        let keyword = courseTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonShiftCourses = live.courses.filter { c in
            c.semesterId == semester.id && !WorkStudyLogic.isShiftCourse(c, fallbackKeyword: keyword)
        }
        guard !nonShiftCourses.isEmpty else { return [:] }
        let occs = CourseExpander.occurrences(
            semester: semester,
            courses: nonShiftCourses,
            exceptions: live.exceptions,
            from: month.firstDay,
            to: month.lastDay
        )
        var out: [LocalDate: [MinuteRange]] = [:]
        for occ in occs {
            let s = occ.start.time.totalMinutes
            let e = occ.end.time.totalMinutes
            if e > s {
                out[occ.date, default: []].append(MinuteRange(start: s, end: e))
            }
        }
        return out
    }

    private static func monthWeekSegments(_ month: YearMonth) -> [(LocalDate, LocalDate)] {
        let start = month.firstDay
        let end = month.lastDay
        var segments: [(LocalDate, LocalDate)] = []
        var cur = start
        while cur <= end {
            let segEnd = min(cur.endOfWeekSunday, end)
            segments.append((cur, segEnd))
            cur = segEnd.addingDays(1)
        }
        return segments
    }

    private static func datesBetween(_ start: LocalDate, _ end: LocalDate) -> [LocalDate] {
        guard start <= end else { return [] }
        var out: [LocalDate] = []
        var d = start
        while d <= end {
            out.append(d)
            d = d.addingDays(1)
        }
        return out
    }

    private static func mergeRanges(_ ranges: [MinuteRange]) -> [MinuteRange] {
        let filtered = ranges.filter { $0.length > 0 }
        guard filtered.count > 1 else { return filtered }
        let sorted = filtered.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            return $0.end < $1.end
        }
        var out = [sorted[0]]
        for cur in sorted.dropFirst() {
            let lastIdx = out.count - 1
            if cur.start <= out[lastIdx].end {
                out[lastIdx].end = max(out[lastIdx].end, cur.end)
            } else {
                out.append(cur)
            }
        }
        return out
    }

    private static func formatMin(_ totalMinutes: Int) -> String {
        let clamped = max(0, min(dayMaxMin, totalMinutes))
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }
}
