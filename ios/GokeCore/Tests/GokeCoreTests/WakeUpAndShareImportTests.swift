import Foundation
import Testing
@testable import GokeCore

@Suite("WakeUpImporter & SharedTimetable Import")
struct WakeUpAndShareImportTests {
    private static func makeSemester() -> Semester {
        Semester(
            id: "sem-test",
            name: "2026秋季学期",
            week1Monday: LocalDate(year: 2026, month: 8, day: 31),
            totalWeeks: 18,
            periods: GdutPeriods.default,
            isCurrent: true,
            updatedAt: 1000
        )
    }

    // MARK: - WakeUpImporter

    @Test(
        "Parses WakeUp 5-line schedule with all/odd/even weeks, multi-period blocks, merged slots, and non-Monday startDate"
    )
    func parsesWakeUpSchedule() throws {
        let sample = """
            {"courseLen":45,"id":1,"name":"默认时间表","sameBreakLen":false,"sameLen":true,"theBreakLen":10}
            [{"endTime":"09:15","node":1,"startTime":"08:30","timeTable":1},{"endTime":"10:05","node":2,"startTime":"09:20","timeTable":1},{"endTime":"11:10","node":3,"startTime":"10:25","timeTable":1},{"endTime":"12:00","node":4,"startTime":"11:15","timeTable":1}]
            {"background":"","courseTextColor":-1,"id":1,"itemAlpha":60,"itemHeight":64,"itemTextSize":12,"maxWeek":20,"nodes":12,"showOtherWeekCourse":true,"showSat":true,"showSun":true,"showTime":false,"startDate":"2026-9-2","strokeColor":-2130706433,"sundayFirst":false,"tableName":"2026秋课表","textColor":-16777216,"timeTable":1,"type":0,"widgetCourseTextColor":-1,"widgetItemAlpha":60,"widgetItemHeight":64,"widgetItemTextSize":12,"widgetStrokeColor":-2130706433,"widgetTextColor":-16777216}
            [{"color":"#ff2196f3","courseName":"高等数学","credit":4.0,"id":1,"note":"闭卷考试","tableId":1},{"color":"#ff4caf50","courseName":"大学物理实验","credit":1.5,"id":2,"note":"","tableId":1},{"color":"#ffff9800","courseName":"体育","credit":1.0,"id":3,"note":"","tableId":1}]
            [{"day":1,"endTime":"","endWeek":8,"id":1,"level":0,"ownTime":false,"room":"教3-201","startNode":1,"startTime":"","startWeek":1,"step":2,"tableId":1,"teacher":"张老师","type":0},{"day":1,"endTime":"","endWeek":16,"id":1,"level":0,"ownTime":false,"room":"教3-201","startNode":1,"startTime":"","startWeek":10,"step":2,"tableId":1,"teacher":"张老师","type":0},{"day":3,"endTime":"11:45","endWeek":15,"id":2,"level":0,"ownTime":true,"room":"实验楼B302","startNode":3,"startTime":"10:15","startWeek":1,"step":2,"tableId":1,"teacher":"李老师","type":1},{"day":5,"endTime":"","endWeek":16,"id":3,"level":0,"ownTime":false,"room":"田径场","startNode":3,"startTime":"","startWeek":2,"step":2,"tableId":1,"teacher":"王老师","type":2}]
            """

        #expect(WakeUpImporter.looksLikeWakeUp(sample) == true)

        let sem = Self.makeSemester()
        let result = WakeUpImporter.import(text: sample, semester: sem, now: 2000)
        #expect(result.error == nil)
        let imported = try #require(result.value)

        #expect(imported.tableName == "2026秋课表")
        // 2026-09-02 is Wednesday -> normalized to Monday 2026-08-31
        #expect(imported.week1Monday == LocalDate(year: 2026, month: 8, day: 31))
        #expect(imported.totalWeeks == 20)
        #expect(imported.periods.count == 4)
        #expect(imported.periods.first?.start == LocalTime(hour: 8, minute: 30))

        // Merged duplicate slots for 高等数学 (1-8 and 10-16) => 3 courses total
        #expect(imported.timetable.courses.count == 3)

        let math = try #require(imported.timetable.courses.first { $0.name == "高等数学" })
        #expect(math.dayOfWeek == 1)
        #expect(math.startPeriod == 1)
        #expect(math.endPeriod == 2)
        #expect(math.room == "教3-201")
        #expect(math.teacher == "张老师")
        #expect(math.note == "闭卷考试")
        #expect(math.source == .IMPORT)
        #expect(math.weeks == Set((1...8)).union(Set(10...16)))

        let lab = try #require(imported.timetable.courses.first { $0.name == "大学物理实验" })
        #expect(lab.weeks == Set(stride(from: 1, through: 15, by: 2)))
        #expect(lab.startTime == "10:15")
        #expect(lab.endTime == "11:45")

        let pe = try #require(imported.timetable.courses.first { $0.name == "体育" })
        #expect(pe.weeks == Set(stride(from: 2, through: 16, by: 2)))
    }

    @Test("Rejects malformed WakeUp input cleanly")
    func rejectsMalformedWakeUp() {
        #expect(WakeUpImporter.looksLikeWakeUp("{\"not\":\"wakeup\"}") == false)
        let sem = Self.makeSemester()
        let res = WakeUpImporter.import(text: "not valid", semester: sem, now: 1000)
        #expect(res.value == nil)
        #expect(res.error == "not_wakeup_schedule")
    }

    // MARK: - SharedTimetable.toImport & planImport

    @Test("Round-trips SharedTimetablePayload courses and exceptions through toImport and planImport")
    func sharedTimetableRoundTripImport() throws {
        let sem = Self.makeSemester()
        let c1 = Course(
            id: "c1",
            semesterId: sem.id,
            name: "数据结构",
            teacher: "陈老师",
            room: "教1-305",
            dayOfWeek: 2,
            startPeriod: 1,
            endPeriod: 2,
            weeks: Set(1...16),
            colorIndex: 1,
            note: "带笔记本",
            source: .IMPORT,
            updatedAt: 1000
        )
        let ex1 = CourseException(
            id: "ex1",
            courseId: c1.id,
            week: 5,
            type: .RESCHEDULE,
            newWeek: 6,
            newDayOfWeek: 4,
            newStartPeriod: 3,
            newEndPeriod: 4,
            newRoom: "教2-101",
            updatedAt: 1000
        )

        let sourceSnap = AppSnapshot(
            semesters: [sem],
            courses: [c1],
            exceptions: [ex1]
        )
        let payload = try SharedTimetable.fromSnapshot(sourceSnap, displayName: "测试分享", updatedAt: 2000)
        let json = try SharedTimetable.toJSON(payload)
        let decoded = try SharedTimetable.fromJSON(json)

        let targetSem = Semester(
            id: "sem-target",
            name: "目标学期",
            week1Monday: LocalDate(year: 2026, month: 9, day: 7),
            totalWeeks: 16,
            periods: GdutPeriods.default,
            isCurrent: true,
            updatedAt: 1000
        )
        let targetSnap = AppSnapshot(semesters: [targetSem])

        let importResult = SharedTimetable.toImport(payload: decoded, semester: targetSem, now: 3000)
        #expect(importResult.error == nil)
        let imported = try #require(importResult.value)
        #expect(imported.courses.count == 1)
        #expect(imported.exceptions.count == 1)
        #expect(imported.courses[0].source == .IMPORT)
        #expect(imported.exceptions[0].courseId == imported.courses[0].id)

        let cs = SharedTimetable.planImport(
            snapshot: targetSnap,
            semester: targetSem,
            imported: imported,
            now: 3000,
            applySemesterMetadata: true
        )
        #expect(cs.source == .IMPORT)
        // 1 semester metadata update + 1 course add + 1 exception add
        #expect(cs.changes.count == 3)
        #expect(cs.addCount == 2)
        #expect(cs.modifyCount == 1)
    }
}
