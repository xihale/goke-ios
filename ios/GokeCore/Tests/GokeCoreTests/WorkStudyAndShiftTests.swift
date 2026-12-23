import Foundation
import GokeCore
import GokeCoreModel
import Testing

@Suite("WorkStudy & ShiftScheduleImporter")
struct WorkStudyAndShiftTests {
    private func sampleSemester() -> Semester {
        Semester(
            id: "sem-1",
            name: "2026秋",
            week1Monday: LocalDate(year: 2026, month: 9, day: 7),
            totalWeeks: 18,
            periods: GdutPeriods.default
        )
    }

    // MARK: - ShiftScheduleImporter (CSV/TSV)

    @Test("Parses multi-week CSV shift schedule and merges consecutive periods")
    func parsesMultiWeekCsvAndMergesConsecutive() throws {
        let sem = sampleSemester()
        let csv = """
            节次,9月7日 周一,9月8日 周二
            1,张三,李四
            2,张三,
            3-4,张三/王五,李四
            节次,9月14日 周一,9月15日 周二
            5,张三,王五
            """
        #expect(ShiftScheduleImporter.looksLikeShiftCsv(csv))
        let parsed = try #require(ShiftScheduleImporter.parse(text: csv, semester: sem))
        #expect(parsed.people.first == "张三")
        #expect(parsed.shiftCounts["张三"] == 2)  // 9/7 (1-4 merged) + 9/14 (5)

        let zhangEntries = parsed.entries.filter { $0.person == "张三" }
        #expect(zhangEntries.count == 2)
        #expect(zhangEntries[0].date == LocalDate(year: 2026, month: 9, day: 7))
        #expect(zhangEntries[0].startPeriod == 1)
        #expect(zhangEntries[0].endPeriod == 4)
        #expect(zhangEntries[1].date == LocalDate(year: 2026, month: 9, day: 14))
        #expect(zhangEntries[1].startPeriod == 5)
        #expect(zhangEntries[1].endPeriod == 5)
    }

    @Test("Parses XLSX sheets with Excel serial dates and merged cells")
    func parsesXlsxSheetsWithMergedCellsAndSerialDates() throws {
        let sem = sampleSemester()
        // 2026-09-07 is Excel serial 46272 (days from 1899-12-30)
        let serialMon = String(
            LocalDate(year: 1899, month: 12, day: 30).daysUntil(LocalDate(year: 2026, month: 9, day: 7)))
        let serialTue = String(
            LocalDate(year: 1899, month: 12, day: 30).daysUntil(LocalDate(year: 2026, month: 9, day: 8)))

        let sheet = XlsxSheet(
            name: "第1周",
            cells: [
                XlsxCellCoord(row: 1, col: 2): serialMon,
                XlsxCellCoord(row: 1, col: 3): serialTue,
                XlsxCellCoord(row: 2, col: 1): "1-2节",
                XlsxCellCoord(row: 2, col: 2): "小明",
                XlsxCellCoord(row: 4, col: 1): "3",
                XlsxCellCoord(row: 4, col: 3): "小红",
            ],
            merges: [
                XlsxCellRange(r1: 2, c1: 1, r2: 3, c2: 1),
                XlsxCellRange(r1: 2, c1: 2, r2: 3, c2: 2),
            ]
        )

        let parsed = try #require(ShiftScheduleImporter.parseXlsxSheets([sheet], semester: sem))
        let ming = parsed.entries.filter { $0.person == "小明" }
        #expect(ming.count == 1)
        #expect(ming[0].date == LocalDate(year: 2026, month: 9, day: 7))
        #expect(ming[0].startPeriod == 1)
        #expect(ming[0].endPeriod == 2)
    }

    @Test("ShiftScheduleImporter ignores extreme coordinates and merge ranges without hanging")
    func shiftImporterIgnoresExtremeCoordinatesAndMerges() {
        let sem = sampleSemester()
        let extremeSheet = XlsxSheet(
            name: "Extreme",
            cells: [
                XlsxCellCoord(row: 1_048_576, col: 16_384): "canary",
                XlsxCellCoord(row: 20_000_000, col: 1): "canary",
            ],
            merges: [
                XlsxCellRange(r1: 1, c1: 1, r2: 1_048_576, c2: 16_384)
            ]
        )
        #expect(ShiftScheduleImporter.parseXlsxSheets([extremeSheet], semester: sem) == nil)
    }

    @Test("Person matching respects remembered > shareName > onlyOne and title resolution priority")
    func personMatchingAndTitleResolution() {
        let people = ["张三", "李四", "王五"]
        #expect(
            ShiftScheduleImporter.matchPerson(people: people, remembered: "李四", shareDisplayName: "张三")?.source
                == .remembered)
        #expect(
            ShiftScheduleImporter.matchPerson(people: people, remembered: "", shareDisplayName: "王五同学")?.name == "王五")
        #expect(
            ShiftScheduleImporter.matchPerson(people: ["唯一"], remembered: "", shareDisplayName: "")?.source == .onlyOne)
        #expect(ShiftScheduleImporter.matchPerson(people: people, remembered: "", shareDisplayName: "") == nil)

        #expect(ShiftScheduleImporter.resolveShiftTitle(jobName: "图书馆助理", fileName: "9月排班.xlsx") == "图书馆助理")
        #expect(ShiftScheduleImporter.resolveShiftTitle(jobName: "", fileName: "/tmp/9月排班.xlsx") == "勤工俭学")
        #expect(ShiftScheduleImporter.resolveShiftTitle(jobName: "", fileName: "") == "勤工俭学")
    }

    @Test("planForPerson creates EventKind.SHIFT courses non-destructively and detects preview conflicts")
    func planForPersonAndPreviewConflicts() throws {
        let sem = sampleSemester()
        let existingCourse = Course(
            id: "course-math",
            semesterId: sem.id,
            name: "高等数学",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1, 2],
            source: .MANUAL
        )
        let snapshot = AppSnapshot(semesters: [sem], courses: [existingCourse])
        let csv = """
            节次,9月7日,9月8日
            1-2,张三,
            3-4,,张三
            """
        let schedule = try #require(ShiftScheduleImporter.parse(text: csv, semester: sem))
        let plan = ShiftScheduleImporter.planForPerson(
            schedule: schedule,
            person: "张三",
            snapshot: snapshot,
            semester: sem,
            now: 1000,
            courseTitle: "图书馆助理",
            description: "导入排班"
        )
        #expect(plan.shiftCount == 2)
        #expect(plan.changeSet.addCount == 2)
        #expect(plan.changeSet.removeCount == 0)

        let after = snapshot.applying(plan.changeSet, at: 1000).live()
        let addedShifts = after.courses.filter { $0.isShift }
        #expect(addedShifts.count == 2)
        #expect(addedShifts.allSatisfy { $0.kind == .SHIFT && $0.name == "图书馆助理" })

        let conflicts = TimetableDiff.previewConflicts(before: snapshot, after: after)
        #expect(conflicts.count == 1)
        #expect(conflicts[0].week == 1)
        #expect(conflicts[0].existingName == "高等数学")
    }

    // MARK: - WorkStudyLogic

    @Test("summarizeMonth distinguishes worked vs estimated hours & wages")
    func summarizeMonthWorkedVsEstimated() {
        let sem = sampleSemester()
        // Week 1 Monday (2026-09-07) and Week 2 Monday (2026-09-14), periods 5-7 (13:45-16:05 = 140 min)
        let shiftCourse = Course(
            id: "shift-1",
            semesterId: sem.id,
            name: "图书馆助理",
            dayOfWeek: 1,
            startPeriod: 5,
            endPeriod: 7,
            weeks: [1, 2],
            source: .IMPORT,
            kind: .SHIFT
        )
        let snapshot = AppSnapshot(semesters: [sem], courses: [shiftCourse])
        let now = LocalDate(year: 2026, month: 9, day: 10).atTime(hour: 12, minute: 0)
        let month = YearMonth(year: 2026, month: 9)

        let literal = WorkStudyLogic.summarizeMonth(
            snapshot: snapshot,
            month: month,
            hourlyWage: 23.7,
            onePeriodOneHour: false,
            now: now
        )
        #expect(literal.shifts.count == 2)
        #expect(literal.shifts[0].worked == true)
        #expect(literal.shifts[1].worked == false)
        // GdutPeriods.default periods 5-7: 13:50 - 16:15 (145 min)
        #expect(abs(literal.workedHours - (145.0 / 60.0)) < 1e-4)
        #expect(abs(literal.totalHours - (290.0 / 60.0)) < 1e-4)
        #expect(abs(literal.workedWage - literal.workedHours * 23.7) < 1e-4)

        let expanded = WorkStudyLogic.summarizeMonth(
            snapshot: snapshot,
            month: month,
            hourlyWage: 23.7,
            onePeriodOneHour: true,
            now: now
        )
        #expect(abs(expanded.workedHours - 3.0) < 1e-4)
        #expect(abs(expanded.totalHours - 6.0) < 1e-4)
    }

    @Test("planFromLocalShifts supports symmetric onePeriodOneHour expansion and skips existing dates")
    func planFromLocalShiftsSymmetricExpansion() {
        let sem = sampleSemester()
        // Periods 5-7 in GdutPeriods: 13:45 - 16:05 (140 min). Target = 180 min -> pad 20 min before/after -> 13:25 - 16:25
        let shiftCourse = Course(
            id: "shift-1",
            semesterId: sem.id,
            name: "图书馆助理",
            dayOfWeek: 1,
            startPeriod: 5,
            endPeriod: 7,
            weeks: [1, 2],
            source: .IMPORT,
            kind: .SHIFT
        )
        let snapshot = AppSnapshot(semesters: [sem], courses: [shiftCourse])
        let summary = WorkStudyLogic.summarizeMonth(
            snapshot: snapshot,
            month: YearMonth(year: 2026, month: 9),
            hourlyWage: 23.7,
            onePeriodOneHour: true
        )

        let entries = WorkStudyLogic.planFromLocalShifts(
            summary: summary,
            existingDates: ["2026-09-07"],
            onePeriodOneHour: true
        )
        #expect(entries.count == 1)
        #expect(entries[0].workDate == "2026-09-14")
        // 13:50-16:15 (145 min) -> deficit 35 min -> padBefore 17 min -> 13:33 - 16:33 (180 min)
        #expect(entries[0].timeSequence == ["13:33 - 16:33"])
        #expect(abs(entries[0].hours - 3.0) < 1e-4)
    }

    @Test("canPush enforces strict monotonic localHours > cloudHours + 1e-4 guard")
    func canPushMonotonicGuard() {
        #expect(WorkStudyLogic.canPush(localHours: 5.0, cloudHours: 4.9) == true)
        #expect(WorkStudyLogic.canPush(localHours: 5.0, cloudHours: 5.0) == false)
        #expect(WorkStudyLogic.canPush(localHours: 5.0, cloudHours: 5.00005) == false)
        #expect(WorkStudyLogic.canPush(localHours: 4.0, cloudHours: 6.0) == false)
    }

    @Test("AppSettings persists new WorkStudy fields with defaults")
    func appSettingsRoundTrip() throws {
        var settings = AppSettings.default
        #expect(settings.workStudyHourlyWage == 23.7)
        #expect(settings.workStudyOnePeriodOneHour == false)
        #expect(settings.shiftPersonName == "")
        #expect(settings.workStudyJobId == "")

        settings.shiftPersonName = "张三"
        settings.workStudyHourlyWage = 25.0
        settings.workStudyJobId = "hash123"
        settings.workStudyOnePeriodOneHour = true

        let encoded = try MintJSON.encodeToString(settings)
        let decoded = try MintJSON.decodeFromString(AppSettings.self, from: encoded)
        #expect(decoded == settings)
    }
}
