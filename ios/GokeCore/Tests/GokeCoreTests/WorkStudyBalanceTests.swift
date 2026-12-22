import Foundation
import GokeCore
import GokeCoreModel
import Testing

@Suite("WorkStudyBalancePlanner")
struct WorkStudyBalanceTests {
    private func makeShift(
        year: Int = 2026,
        month: Int = 9,
        day: Int,
        startHour: Int,
        startMinute: Int = 0,
        endHour: Int,
        endMinute: Int = 0,
        week: Int = 1
    ) -> LocalShiftOccurrence {
        let date = LocalDate(year: year, month: month, day: day)
        let start = LocalTime(hour: startHour, minute: startMinute)
        let end = LocalTime(hour: endHour, minute: endMinute)
        let hours = Double(end.totalMinutes - start.totalMinutes) / 60.0
        return LocalShiftOccurrence(
            courseId: "shift-\(day)",
            week: week,
            date: date,
            startPeriod: 1,
            endPeriod: 2,
            startTime: start,
            endTime: end,
            hours: hours,
            worked: true
        )
    }

    @Test("Carryover encode/decode/upsert/remove round-trip and malformed safety")
    func carryoverPersistenceRoundTrip() {
        #expect(WorkStudyBalancePlanner.decodeCarryovers("").isEmpty)
        #expect(WorkStudyBalancePlanner.decodeCarryovers("not-json").isEmpty)

        let r1 = WorkStudyCarryoverRecord(
            sourceMonth: "2026-09", targetMonth: "2026-10", minutes: 120, source: .submitted)
        let r2 = WorkStudyCarryoverRecord(sourceMonth: "2026-08", targetMonth: "2026-09", minutes: 60, source: .manual)
        var list = WorkStudyBalancePlanner.upsertCarryover(existing: [], record: r1)
        list = WorkStudyBalancePlanner.upsertCarryover(existing: list, record: r2)
        #expect(list.map(\.sourceMonth) == ["2026-08", "2026-09"])

        let encoded = WorkStudyBalancePlanner.encodeCarryovers(list)
        let decoded = WorkStudyBalancePlanner.decodeCarryovers(encoded)
        #expect(decoded == list)

        let updated = WorkStudyCarryoverRecord(
            sourceMonth: "2026-09", targetMonth: "2026-10", minutes: 90, source: .manual)
        list = WorkStudyBalancePlanner.upsertCarryover(existing: list, record: updated)
        #expect(list.count == 2)
        #expect(list.last?.minutes == 90)

        let removed = WorkStudyBalancePlanner.removeCarryover(existing: list, sourceMonth: "2026-08")
        #expect(removed.map(\.sourceMonth) == ["2026-09"])
        #expect(WorkStudyBalancePlanner.encodeCarryovers([]).isEmpty)
    }

    @Test("planMonth shaves weekly overflow and fills into quieter week within month")
    func weeklyShaveAndFill() {
        let month = YearMonth(year: 2026, month: 9)
        // Week 1 (2026-09-01..06): 10h (> 8h cap)
        let shifts = [
            makeShift(day: 1, startHour: 9, endHour: 14),  // 5h
            makeShift(day: 2, startHour: 9, endHour: 14),  // 5h
        ]
        let summary = WorkStudyMonthSummary(
            month: month,
            shifts: shifts,
            workedHours: 10,
            workedWage: 237,
            totalHours: 10,
            hourlyWage: 23.7,
            estimatedWage: 237
        )
        let plan = WorkStudyBalancePlanner.planMonth(
            snapshot: nil,
            summary: summary,
            policy: WorkStudyPolicy(weeklyCapHours: 8, monthlyCapHours: 32, enabled: true)
        )
        #expect(plan.actualMinutes == 600)
        #expect(plan.plannedSubmitMinutes == 600)
        #expect(plan.carryOutMinutes == 0)
        #expect(plan.adjustments.contains { $0.kind == .shavedInMonth && $0.minutes == 120 })
        #expect(plan.adjustments.contains { $0.kind == .filledFromWeek && $0.minutes == 120 })
        #expect(plan.weeks.first?.overCap == true)
        #expect((plan.weeks.first?.plannedMinutes ?? 999) <= 480)
    }

    @Test("planMonth carries monthly overflow to next month")
    func monthlyOverflowCarryOut() {
        let month = YearMonth(year: 2026, month: 9)
        // 5 shifts x 7h = 35h > 32h monthly cap
        let shifts = [
            makeShift(day: 1, startHour: 9, endHour: 16),
            makeShift(day: 7, startHour: 9, endHour: 16),
            makeShift(day: 14, startHour: 9, endHour: 16),
            makeShift(day: 21, startHour: 9, endHour: 16),
            makeShift(day: 28, startHour: 9, endHour: 16),
        ]
        let summary = WorkStudyMonthSummary(
            month: month,
            shifts: shifts,
            workedHours: 35,
            workedWage: 0,
            totalHours: 35,
            hourlyWage: 23.7,
            estimatedWage: 0
        )
        let plan = WorkStudyBalancePlanner.planMonth(
            snapshot: nil,
            summary: summary,
            policy: WorkStudyPolicy(weeklyCapHours: 8, monthlyCapHours: 32, enabled: true)
        )
        #expect(plan.actualMinutes == 35 * 60)
        #expect(plan.totalReportableMinutes == 32 * 60)
        #expect(plan.carryOutMinutes == 3 * 60)
        #expect(plan.carryOutTargetMonth == YearMonth(year: 2026, month: 10))
        #expect(plan.suggestedCarryoverRecord?.minutes == 180)
    }

    @Test("isSafeForSilentSync rejects carry-in or over-cap months")
    func silentSyncSafetyGuard() {
        let month = YearMonth(year: 2026, month: 9)
        let shifts = [makeShift(day: 1, startHour: 9, endHour: 14), makeShift(day: 2, startHour: 9, endHour: 14)]
        let summary = WorkStudyMonthSummary(
            month: month,
            shifts: shifts,
            workedHours: 10,
            workedWage: 0,
            totalHours: 10,
            hourlyWage: 23.7,
            estimatedWage: 0
        )
        let policy = WorkStudyPolicy(weeklyCapHours: 8, monthlyCapHours: 32, enabled: true)
        let today = LocalDate(year: 2026, month: 9, day: 10)
        #expect(
            !WorkStudyBalancePlanner.isSafeForSilentSync(
                summary: summary, remoteItems: [], carryInMinutes: 0, onePeriodOneHour: false, policy: policy,
                today: today
            ))
        #expect(
            WorkStudyBalancePlanner.isSafeForSilentSync(
                summary: summary, remoteItems: [], carryInMinutes: 60, onePeriodOneHour: false, policy: policy,
                today: today
            ) == false)
        let disabled = WorkStudyPolicy(enabled: false)
        #expect(
            WorkStudyBalancePlanner.isSafeForSilentSync(
                summary: summary, remoteItems: [], carryInMinutes: 60, onePeriodOneHour: false, policy: disabled,
                today: today
            ))
    }

    @Test("resolveCarryIn prefers explicit recorded carryover over chain calculation")
    func resolveCarryInPrefersRecorded() {
        let record = WorkStudyCarryoverRecord(
            sourceMonth: "2026-08", targetMonth: "2026-09", minutes: 90, source: .manual)
        let resolved = WorkStudyBalancePlanner.resolveCarryIn(
            snapshot: AppSnapshot(),
            targetMonth: YearMonth(year: 2026, month: 9),
            recordedCarryovers: [record],
            hourlyWage: 23.7
        )
        #expect(resolved.count == 1)
        #expect(resolved.first?.minutes == 90)
        #expect(resolved.first?.isRecorded == true)
        #expect(resolved.first?.sourceKind == .manual)

        let zeroRecord = WorkStudyCarryoverRecord(
            sourceMonth: "2026-08", targetMonth: "2026-09", minutes: 0, source: .manual)
        let cleared = WorkStudyBalancePlanner.resolveCarryIn(
            snapshot: AppSnapshot(),
            targetMonth: YearMonth(year: 2026, month: 9),
            recordedCarryovers: [zeroRecord],
            hourlyWage: 23.7
        )
        #expect(cleared.isEmpty)
    }
}
