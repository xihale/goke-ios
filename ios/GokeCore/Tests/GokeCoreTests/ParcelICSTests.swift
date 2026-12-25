import Foundation
import Testing
@testable import GokeCore

@Suite("ICS Codec & Backup Codec")
struct ParcelICSTests {
    @Test("ICSCodec round-trips courses, events, and tasks cleanly")
    func icsRoundTrip() {
        let sem = Semester(id: "s1", name: "Fall", week1Monday: LocalDate(year: 2026, month: 8, day: 31))
        let course = Course(
            id: "c1",
            semesterId: "s1",
            name: "数据结构",
            teacher: "李教授",
            room: "教2-305",
            dayOfWeek: 2,
            startPeriod: 3,
            endPeriod: 4,
            weeks: [1, 2, 3, 5, 6]
        )
        let event = Event(
            id: "e1",
            title: "期中答辩",
            start: LocalDateTime(year: 2026, month: 10, day: 15, hour: 14, minute: 0),
            end: LocalDateTime(year: 2026, month: 10, day: 15, hour: 16, minute: 0),
            location: "报告厅",
            note: "带PPT\\n提前10分钟",
            remindMinutes: 15
        )
        let task = GokeTask(
            id: "t1",
            title: "提交实验报告",
            note: "PDF格式",
            priority: 3,
            due: LocalDateTime(year: 2026, month: 10, day: 20, hour: 23, minute: 0),
            dueHasTime: true,
            remindMinutes: 30
        )

        let snap = AppSnapshot(semesters: [sem], courses: [course], events: [event], tasks: [task])
        let icsText = ICSCodec.write(snapshot: snap, zone: ICSCodec.shanghaiTimeZone, nowMillis: 1_700_000_000_000)
        #expect(icsText.contains("BEGIN:VCALENDAR"))
        #expect(icsText.contains("BEGIN:VEVENT"))
        #expect(icsText.contains("BEGIN:VTODO"))

        let parsed = ICSCodec.parse(icsText, targetZone: ICSCodec.shanghaiTimeZone)
        #expect(parsed.isSuccess)
        let cal = parsed.value!
        #expect(cal.todos.count == 1)
        // 1 event + 2 course week runs ([1,2,3] and [5,6])
        #expect(cal.events.count == 3)

        let tasks = ICSCodec.toTasks(cal, now: 1000).value!
        #expect(tasks.count == 1)
        #expect(tasks[0].title == "提交实验报告")
        #expect(tasks[0].priority == 3)
        #expect(tasks[0].remindMinutes == 30)

        // Course-only ICS detection & import
        let courseSnap = AppSnapshot(semesters: [sem], courses: [course])
        let courseIcs = ICSCodec.write(
            snapshot: courseSnap, zone: ICSCodec.shanghaiTimeZone, nowMillis: 1_700_000_000_000)
        let courseCal = ICSCodec.parse(courseIcs, targetZone: ICSCodec.shanghaiTimeZone).value!
        #expect(ICSCodec.looksLikeTimetable(courseCal))
        let importedCourses = ICSCodec.toCourses(courseCal, semester: sem, now: 1000).value!
        #expect(importedCourses.courses.count == 1)
        #expect(importedCourses.courses[0].name == "数据结构")
        #expect(importedCourses.courses[0].weeks == [1, 2, 3, 5, 6])
    }

    @Test("BackupCodec round-trips ExportBundle and decodes legacy mintcal-web format")
    func backupCodecRoundTripAndLegacy() throws {
        let sem = Semester(id: "s1", name: "2026秋", week1Monday: GdutPeriods.week1Monday, updatedAt: 100)
        let task = GokeTask(id: "t1", title: "复习高数", updatedAt: 101)
        let bundle = ExportBundle(exportedAt: 1_730_000_000_000, snapshot: AppSnapshot(semesters: [sem], tasks: [task]))

        let encoded = try BackupCodec.encode(bundle, pretty: true)
        let decoded = try BackupCodec.decode(encoded)
        #expect(decoded == bundle)

        let legacyJson = """
            {
              "app": "mintcal-web",
              "exportedAt": "2026-10-01T08:00:00Z",
              "records": [
                {
                  "_t": "taskList",
                  "id": "list-1",
                  "name": "收件箱",
                  "colorIndex": 1,
                  "sort": 0,
                  "updatedAt": 50,
                  "deletedAt": null,
                  "userId": null
                },
                {
                  "_t": "task",
                  "id": "task-1",
                  "title": "旧版导入任务",
                  "updatedAt": 51,
                  "deletedAt": null,
                  "userId": null
                }
              ]
            }
            """
        let legacy = try BackupCodec.decode(legacyJson)
        #expect(legacy.app == "mintcal-web")
        #expect(legacy.exportedAt == 1_790_841_600_000)
        #expect(legacy.snapshot.lists.count == 1)
        #expect(legacy.snapshot.tasks.count == 1)
        #expect(legacy.snapshot.tasks[0].title == "旧版导入任务")

        // Fractional seconds ISO-8601 timestamp
        let fractionalJson = """
            {
              "app": "mintcal-web",
              "exportedAt": "2026-10-01T08:00:00.123Z",
              "records": []
            }
            """
        let fractional = try BackupCodec.decode(fractionalJson)
        #expect(fractional.exportedAt == 1_790_841_600_123)

        // Timezone offset ISO-8601 timestamps (whole seconds and fractional seconds)
        let offsetWholeJson = """
            {
              "app": "mintcal-web",
              "exportedAt": "2026-10-01T16:00:00+08:00",
              "records": []
            }
            """
        let offsetWhole = try BackupCodec.decode(offsetWholeJson)
        #expect(offsetWhole.exportedAt == 1_790_841_600_000)

        let offsetFractionalJson = """
            {
              "app": "mintcal-web",
              "exportedAt": "2026-10-01T16:00:00.500+08:00",
              "records": []
            }
            """
        let offsetFractional = try BackupCodec.decode(offsetFractionalJson)
        #expect(offsetFractional.exportedAt == 1_790_841_600_500)

        // Invalid ISO-8601 timestamp falls back to 0
        let invalidJson = """
            {
              "app": "mintcal-web",
              "exportedAt": "not-a-timestamp",
              "records": []
            }
            """
        let invalid = try BackupCodec.decode(invalidJson)
        #expect(invalid.exportedAt == 0)
    }

    @Test("ICSCodec.writeTimetable exports courses and semester metadata only (no events/todos)")
    func timetableOnlyIcsExport() throws {
        let sem = Semester(
            id: "s1", name: "2026秋", week1Monday: LocalDate(year: 2026, month: 8, day: 31), totalWeeks: 18)
        let course = Course(
            id: "c1",
            semesterId: "s1",
            name: "操作系统",
            teacher: "王老师",
            room: "教1-202",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1, 2, 3]
        )
        let event = Event(
            id: "e1",
            title: "私人日程",
            start: LocalDateTime(year: 2026, month: 9, day: 1, hour: 12, minute: 0),
            end: LocalDateTime(year: 2026, month: 9, day: 1, hour: 13, minute: 0)
        )
        let task = GokeTask(id: "t1", title: "私人待办")
        let snap = AppSnapshot(semesters: [sem], courses: [course], events: [event], tasks: [task])

        let ics = try #require(
            ICSCodec.writeTimetable(snapshot: snap, zone: ICSCodec.shanghaiTimeZone, nowMillis: 1_700_000_000_000))
        #expect(ics.contains("X-WR-CALNAME:2026秋"))
        #expect(ics.contains("X-GOKE-SEMESTER:2026秋"))
        #expect(ics.contains("X-GOKE-WEEK1-MONDAY:2026-08-31"))
        #expect(ics.contains("X-GOKE-TOTAL-WEEKS:18"))
        #expect(ics.contains("操作系统"))
        #expect(!ics.contains("私人日程"))
        #expect(!ics.contains("BEGIN:VTODO"))

        let parsed = try #require(ICSCodec.parse(ics, targetZone: ICSCodec.shanghaiTimeZone).value)
        #expect(parsed.todos.isEmpty)
        #expect(parsed.events.count == 1)
        #expect(ICSCodec.looksLikeTimetable(parsed))
    }

    @Test("ICSCodec honors custom startLocalTime and endLocalTime on exams and custom-timed courses")
    func icsCustomClockTimes() throws {
        let sem = Semester(
            id: "s1", name: "2026秋", week1Monday: LocalDate(year: 2026, month: 8, day: 31), totalWeeks: 18)
        let exam = Course(
            id: "exam1",
            semesterId: "s1",
            name: "数据结构期末考试",
            teacher: "李教授",
            room: "教2-101",
            dayOfWeek: 3,
            startPeriod: 5,
            endPeriod: 6,
            weeks: [16],
            remindMinutes: 30,
            kind: .EXAM,
            startTime: "14:30",
            endTime: "16:30"
        )
        let snap = AppSnapshot(semesters: [sem], courses: [exam])

        for ics in [
            ICSCodec.write(snapshot: snap, zone: ICSCodec.shanghaiTimeZone, nowMillis: 1_700_000_000_000),
            try #require(
                ICSCodec.writeTimetable(snapshot: snap, zone: ICSCodec.shanghaiTimeZone, nowMillis: 1_700_000_000_000)),
        ] {
            let cal = try #require(ICSCodec.parse(ics, targetZone: ICSCodec.shanghaiTimeZone).value)
            #expect(cal.events.count == 1)
            let ev = cal.events[0]
            #expect(ev.summary == "数据结构期末考试")
            #expect(ev.start?.time == LocalTime(hour: 14, minute: 30))
            #expect(ev.end?.time == LocalTime(hour: 16, minute: 30))
            #expect(ev.alarmMinutes == 30)
        }
    }

    @Test("ICSCodec skips cancelled single-week and fully excluded multi-week runs without orphan EXDATEs")
    func icsCancelledRunsSkipped() throws {
        let sem = Semester(
            id: "s1", name: "2026秋", week1Monday: LocalDate(year: 2026, month: 8, day: 31), totalWeeks: 18)
        let singleWeekCourse = Course(
            id: "c-single",
            semesterId: "s1",
            name: "单周实验",
            teacher: "张老师",
            room: "实验楼301",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [4]
        )
        let allCancelledMultiWeek = Course(
            id: "c-multi-all",
            semesterId: "s1",
            name: "全停课专题",
            teacher: "王老师",
            room: "教1-101",
            dayOfWeek: 2,
            startPeriod: 3,
            endPeriod: 4,
            weeks: [1, 2]
        )
        let partialCancelledMultiWeek = Course(
            id: "c-multi-partial",
            semesterId: "s1",
            name: "离散数学",
            teacher: "赵老师",
            room: "教3-201",
            dayOfWeek: 4,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1, 2, 3]
        )
        let exceptions = [
            CourseException(id: "ex-single", courseId: "c-single", week: 4, type: .CANCEL),
            CourseException(id: "ex-m1", courseId: "c-multi-all", week: 1, type: .CANCEL),
            CourseException(id: "ex-m2", courseId: "c-multi-all", week: 2, type: .CANCEL),
            CourseException(id: "ex-p2", courseId: "c-multi-partial", week: 2, type: .CANCEL),
        ]
        let snap = AppSnapshot(
            semesters: [sem],
            courses: [singleWeekCourse, allCancelledMultiWeek, partialCancelledMultiWeek],
            exceptions: exceptions
        )

        let ics = try #require(
            ICSCodec.writeTimetable(snapshot: snap, zone: ICSCodec.shanghaiTimeZone, nowMillis: 1_700_000_000_000))
        #expect(!ics.contains("单周实验"))
        #expect(!ics.contains("全停课专题"))

        let cal = try #require(ICSCodec.parse(ics, targetZone: ICSCodec.shanghaiTimeZone).value)
        #expect(cal.events.count == 1)
        let ev = cal.events[0]
        #expect(ev.summary == "离散数学")
        #expect(ev.rrule == "FREQ=WEEKLY;COUNT=3")
        #expect(ev.exDates.count == 1)

        let imported = try #require(ICSCodec.toCourses(cal, semester: sem, now: 1000).value)
        #expect(imported.courses.count == 1)
        #expect(imported.courses[0].weeks == [1, 3])
    }

    @Test("ICSCodec preserves metadata, reminders, and clock rules on rescheduled events")
    func icsRescheduledPreservesMetadataAndTimes() throws {
        let sem = Semester(
            id: "s1", name: "2026秋", week1Monday: LocalDate(year: 2026, month: 8, day: 31), totalWeeks: 18)
        let calHelper = SemesterCalendar(semester: sem)
        let customCourse = Course(
            id: "c-custom",
            semesterId: "s1",
            name: "英语口语测试",
            teacher: "刘老师",
            room: "外语楼201",
            dayOfWeek: 1,
            startPeriod: 5,
            endPeriod: 6,
            weeks: [2, 3],
            remindMinutes: 20,
            startTime: "14:15",
            endTime: "15:45"
        )
        // Week 2: rescheduled day & room only (no period override) -> keeps custom clock 14:15-15:45
        let exKeepCustom = CourseException(
            id: "ex-keep-custom",
            courseId: "c-custom",
            week: 2,
            type: .RESCHEDULE,
            newWeek: 2,
            newDayOfWeek: 5,
            newRoom: "外语楼305"
        )
        // Week 3: rescheduled with explicit period override -> uses period 7-8 slot times
        let exOverridePeriods = CourseException(
            id: "ex-override-periods",
            courseId: "c-custom",
            week: 3,
            type: .RESCHEDULE,
            newWeek: 4,
            newDayOfWeek: 2,
            newStartPeriod: 7,
            newEndPeriod: 8,
            newRoom: "外语楼401"
        )
        let snap = AppSnapshot(
            semesters: [sem],
            courses: [customCourse],
            exceptions: [exKeepCustom, exOverridePeriods]
        )

        let ics = try #require(
            ICSCodec.writeTimetable(snapshot: snap, zone: ICSCodec.shanghaiTimeZone, nowMillis: 1_700_000_000_000))
        // Both weeks [2, 3] are rescheduled, so the base recurring VEVENT must be omitted
        #expect(!ics.contains("RRULE:"))
        #expect(!ics.contains("EXDATE:"))

        let cal = try #require(ICSCodec.parse(ics, targetZone: ICSCodec.shanghaiTimeZone).value)
        #expect(cal.events.count == 2)
        #expect(ICSCodec.looksLikeTimetable(cal))

        let evKeep = try #require(cal.events.first { $0.uid == "ex-keep-custom@goke" })
        #expect(evKeep.summary == "英语口语测试")
        #expect(evKeep.location == "外语楼305 刘老师")
        #expect(evKeep.description == "第5 - 6节\n外语楼305\n刘老师")
        #expect(evKeep.alarmMinutes == 20)
        #expect(evKeep.start == calHelper.dateOf(week: 2, dayOfWeek: 5).atTime(LocalTime(hour: 14, minute: 15)))
        #expect(evKeep.end == calHelper.dateOf(week: 2, dayOfWeek: 5).atTime(LocalTime(hour: 15, minute: 45)))

        let evOverride = try #require(cal.events.first { $0.uid == "ex-override-periods@goke" })
        #expect(evOverride.summary == "英语口语测试")
        #expect(evOverride.location == "外语楼401 刘老师")
        #expect(evOverride.description == "第7 - 8节\n外语楼401\n刘老师")
        #expect(evOverride.alarmMinutes == 20)
        let p7Start = try #require(calHelper.startTime(period: 7))
        let p8End = try #require(calHelper.endTime(period: 8))
        #expect(evOverride.start == calHelper.dateOf(week: 4, dayOfWeek: 2).atTime(p7Start))
        #expect(evOverride.end == calHelper.dateOf(week: 4, dayOfWeek: 2).atTime(p8End))
    }

    @Test("TimetableXlsxExporter generates valid OOXML ZIP with merged cells and conflict styling")
    func timetableXlsxExport() throws {
        let sem = Semester(
            id: "s1", name: "2026秋", week1Monday: LocalDate(year: 2026, month: 8, day: 31), totalWeeks: 2)
        let c1 = Course(
            id: "c1",
            semesterId: "s1",
            name: "数据结构",
            teacher: "李教授",
            room: "教2-305",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1],
            colorIndex: 1
        )
        let c2 = Course(
            id: "c2",
            semesterId: "s1",
            name: "大学物理",
            teacher: "张教授",
            room: "教3-101",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 1,
            weeks: [1],
            colorIndex: 3
        )
        let c3 = Course(
            id: "c3",
            semesterId: "s1",
            name: "线性代数",
            teacher: "赵老师",
            room: "教1-105",
            dayOfWeek: 3,
            startPeriod: 3,
            endPeriod: 4,
            weeks: [1, 2],
            colorIndex: 0
        )
        let snap = AppSnapshot(semesters: [sem], courses: [c1, c2, c3])

        let xlsx = try TimetableXlsxExporter.write(snapshot: snap, includeTeacher: true)
        // ZIP local file header signature ("PK\x03\x04") & EOCD signature ("PK\x05\x06")
        #expect(xlsx.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04]))
        #expect(xlsx.range(of: Data([0x50, 0x4B, 0x05, 0x06])) != nil)

        // Since STORE method (0) is used, XML entries are directly inspectable inside the ZIP payload.
        let text = String(decoding: xlsx, as: UTF8.self)
        #expect(text.contains("[Content_Types].xml"))
        #expect(text.contains("xl/workbook.xml"))
        #expect(text.contains("xl/styles.xml"))
        #expect(text.contains("xl/sharedStrings.xml"))
        #expect(text.contains("xl/worksheets/sheet1.xml"))
        #expect(text.contains("xl/worksheets/sheet2.xml"))
        #expect(text.contains("第1周"))
        #expect(text.contains("第2周"))
        #expect(text.contains("数据结构"))
        #expect(text.contains("李教授"))
        // Conflict separator for overlapping c1 & c2 on Monday period 1
        #expect(text.contains("───"))
        // Merged cell for c3 (Wednesday = col D, periods 3-4 -> rows 4:5)
        #expect(text.contains("<mergeCell ref=\"D4:D5\"/>"))

        // Excluding teacher omits teacher name from shared strings
        let noTeacherData = try TimetableXlsxExporter.write(snapshot: snap, includeTeacher: false)
        let noTeacherText = String(decoding: noTeacherData, as: UTF8.self)
        #expect(!noTeacherText.contains("李教授"))
    }

    @Test("SharedTimetable payload round-trips JSON and ShareExpiry computes clamped presets")
    func sharedTimetableAndExpiry() throws {
        let sem = Semester(
            id: "s1", name: "2026秋", week1Monday: LocalDate(year: 2026, month: 8, day: 31), totalWeeks: 18)
        let c1 = Course(
            id: "c1",
            semesterId: "s1",
            name: "编译原理",
            teacher: "陈老师",
            room: "教4-201",
            dayOfWeek: 2,
            startPeriod: 5,
            endPeriod: 6,
            weeks: [1, 2, 3],
            colorIndex: 2
        )
        let ex1 = CourseException(id: "ex1", courseId: "c1", week: 2, type: .RESCHEDULE, newRoom: "教4-205")
        let snap = AppSnapshot(semesters: [sem], courses: [c1], exceptions: [ex1])

        let payload = try SharedTimetable.fromSnapshot(
            snap, displayName: "小明", updatedAt: 1_700_000_000_000, expiresAt: 1_710_000_000_000)
        #expect(payload.schema == SharedTimetablePayload.schemaV1)
        #expect(payload.courses.count == 1)
        #expect(payload.exceptions.count == 1)
        #expect(payload.exceptions[0].courseIndex == 0)
        #expect(payload.exceptions[0].newRoom == "教4-205")

        let json = try SharedTimetable.toJSON(payload)
        let decoded = try SharedTimetable.fromJSON(json)
        #expect(decoded == payload)

        let today = LocalDate(year: 2026, month: 9, day: 1)
        let presets = ShareExpiry.presets(sem, today: today, zone: ICSCodec.shanghaiTimeZone)
        #expect(presets.count >= 4)
        #expect(presets.contains(where: { $0.key == "semesterEnd" }))
        let maxD = ShareExpiry.maxDate(sem, today: today)
        for p in presets {
            #expect(p.date <= maxD)
            #expect(p.date >= today.addingDays(1))
        }
    }

    @Test("Exporters serialize explicit non-primary semester and exclude deleted courses and exceptions")
    func nonPrimarySemesterExport() throws {
        let primarySem = Semester(
            id: "sem-primary",
            name: "2026秋主课表",
            week1Monday: LocalDate(year: 2026, month: 8, day: 31),
            totalWeeks: 18,
            isCurrent: true,
            isReference: false
        )
        let refSem = Semester(
            id: "sem-ref",
            name: "同学参考课表",
            week1Monday: LocalDate(year: 2026, month: 9, day: 7),
            totalWeeks: 12,
            isCurrent: false,
            isReference: true
        )
        let primaryCourse = Course(
            id: "c-primary",
            semesterId: primarySem.id,
            name: "主学期高等数学",
            teacher: "主老师",
            room: "主楼101",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1, 2]
        )
        let refCourse = Course(
            id: "c-ref",
            semesterId: refSem.id,
            name: "参考课表计算机网络",
            teacher: "参考老师",
            room: "实验楼305",
            dayOfWeek: 3,
            startPeriod: 5,
            endPeriod: 6,
            weeks: [1, 2]
        )
        let deletedRefCourse = Course(
            id: "c-ref-del",
            semesterId: refSem.id,
            name: "已删除参考课",
            teacher: "删老师",
            room: "删楼404",
            dayOfWeek: 4,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1],
            deletedAt: 999
        )
        let activeRefEx = CourseException(
            id: "ex-ref-active",
            courseId: refCourse.id,
            week: 2,
            type: .RESCHEDULE,
            newRoom: "新教室502"
        )
        let deletedRefEx = CourseException(
            id: "ex-ref-del",
            courseId: refCourse.id,
            week: 1,
            type: .CANCEL,
            deletedAt: 999
        )
        let snap = AppSnapshot(
            semesters: [primarySem, refSem],
            courses: [primaryCourse, refCourse, deletedRefCourse],
            exceptions: [activeRefEx, deletedRefEx]
        )

        // 1. XLSX
        let xlsx = try TimetableXlsxExporter.write(snapshot: snap, includeTeacher: true, semesterId: refSem.id)
        let xlsxText = String(decoding: xlsx, as: UTF8.self)
        #expect(xlsxText.contains("参考课表计算机网络"))
        #expect(xlsxText.contains("新教室502"))
        #expect(!xlsxText.contains("主学期高等数学"))
        #expect(!xlsxText.contains("已删除参考课"))

        // 2. ICS
        let ics = try #require(
            ICSCodec.writeTimetable(
                snapshot: snap,
                semesterId: refSem.id,
                zone: ICSCodec.shanghaiTimeZone,
                nowMillis: 1_700_000_000_000
            )
        )
        #expect(ics.contains("X-GOKE-SEMESTER:同学参考课表"))
        #expect(ics.contains("X-GOKE-TOTAL-WEEKS:12"))
        #expect(ics.contains("参考课表计算机网络"))
        #expect(!ics.contains("主学期高等数学"))
        #expect(!ics.contains("已删除参考课"))

        // 3. SharedTimetable (JSON / Quick Share)
        let payload = try SharedTimetable.fromSnapshot(
            snap,
            displayName: "同学分享",
            updatedAt: 1_700_000_000_000,
            semesterId: refSem.id
        )
        #expect(payload.schema == SharedTimetablePayload.schemaV1)
        #expect(payload.semester.name == "同学参考课表")
        #expect(payload.semester.totalWeeks == 12)
        #expect(payload.courses.map(\.name) == ["参考课表计算机网络"])
        #expect(payload.exceptions.count == 1)
        #expect(payload.exceptions[0].newRoom == "新教室502")

        // Omitting semesterId falls back to currentSemester
        let defaultPayload = try SharedTimetable.fromSnapshot(snap, displayName: "默认", updatedAt: 1_700_000_000_000)
        #expect(defaultPayload.semester.name == "2026秋主课表")
        #expect(defaultPayload.courses.map(\.name) == ["主学期高等数学"])

        // Explicit missing semesterId returns nil instead of silently exporting currentSemester
        #expect(ICSCodec.writeTimetable(snapshot: snap, semesterId: "missing-id") == nil)
    }
}
