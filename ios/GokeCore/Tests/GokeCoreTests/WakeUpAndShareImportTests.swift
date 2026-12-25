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

    // MARK: - TimetableShareLinkParser & ImportDestinationPlanner

    @Test("Parses goke://share?url=... deep links and bounds recursion depth to 2")
    func parsesGokeShareDeepLinkWithEmbeddedURLAndCapsDepth() throws {
        let plain = try #require(
            TimetableShareLinkParser.parseShareInput("goke://share?url=https://goke.xeed.ink/s/12345678")
        )
        #expect(plain.code == "12345678")
        #expect(plain.serverURL == "https://goke.xeed.ink")

        let encoded = try #require(
            TimetableShareLinkParser.parseShareInput(
                "goke://share?url=https%3A%2F%2Fgoke.xeed.ink%2Fs%2F12345678"
            )
        )
        #expect(encoded.code == "12345678")
        #expect(encoded.serverURL == "https://goke.xeed.ink")

        let depthTwo = try #require(
            TimetableShareLinkParser.parseShareInput(
                "goke://share?url=goke%3A%2F%2Fshare%3Furl%3Dhttps%253A%252F%252Fgoke.xeed.ink%252Fs%252F12345678"
            )
        )
        #expect(depthTwo.code == "12345678")
        #expect(depthTwo.serverURL == "https://goke.xeed.ink")

        let depthThree = TimetableShareLinkParser.parseShareInput(
            "goke://share?url=goke%3A%2F%2Fshare%3Furl%3Dgoke%253A%252F%252Fshare"
                + "%253Furl%253Dhttps%25253A%25252F%25252Fgoke.xeed.ink%25252Fs%25252F12345678"
        )
        #expect(depthThree == nil)
    }

    @Test("Computes unified default target modes and respects targetSemesterId pre-selection")
    func destinationDefaultsAndPreselection() {
        let primary = Self.makeSemester()
        let reference = Semester(
            id: "sem-ref",
            name: "参考课表",
            week1Monday: LocalDate(year: 2026, month: 8, day: 31),
            totalWeeks: 18,
            periods: GdutPeriods.default,
            isCurrent: false,
            isReference: true,
            updatedAt: 1000
        )

        #expect(
            ImportDestinationPlanner.defaultTargetMode(
                activeSemesters: [primary, reference],
                isShareImport: true
            ) == .newReference
        )
        #expect(
            ImportDestinationPlanner.defaultTargetMode(
                activeSemesters: [primary, reference],
                isShareImport: false
            ) == .existingSemester
        )
        #expect(
            ImportDestinationPlanner.defaultTargetMode(
                activeSemesters: [primary, reference],
                isShareImport: true,
                targetSemesterId: reference.id
            ) == .existingSemester
        )
        #expect(
            ImportDestinationPlanner.initialSelectedSemesterId(
                activeSemesters: [primary, reference],
                currentSemester: primary,
                targetSemesterId: reference.id
            ) == reference.id
        )
        #expect(
            ImportDestinationPlanner.defaultTargetMode(
                activeSemesters: [],
                isShareImport: true
            ) == .autoPrimary
        )
        #expect(
            ImportDestinationPlanner.defaultTargetMode(
                activeSemesters: [],
                isShareImport: false
            ) == .autoPrimary
        )
    }

    @Test("Share import planner isolates new references, supports first-run auto-primary, and respects merge/replace")
    func shareImportNewReferenceFirstRunAndConflictModes() throws {
        let primary = Self.makeSemester()
        let existingCourse = Course(
            id: "existing-import",
            semesterId: primary.id,
            name: "旧导入课程",
            dayOfWeek: 4,
            startPeriod: 3,
            endPeriod: 4,
            weeks: Set(1...16),
            source: .IMPORT,
            updatedAt: 1000
        )
        let incomingCourse = Course(
            id: "incoming-1",
            semesterId: "placeholder",
            name: "操作系统",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: Set(1...16),
            source: .IMPORT,
            updatedAt: 2000
        )
        let imported = SharedTimetableImport(
            name: "好友课表",
            semesterName: "2026秋",
            week1Monday: LocalDate(year: 2026, month: 9, day: 7),
            totalWeeks: 20,
            periods: GdutPeriods.default,
            courses: [incomingCourse],
            exceptions: [],
            maxWeek: 16
        )

        // New reference semester leaves primary untouched
        let existingSnap = AppSnapshot(semesters: [primary], courses: [existingCourse])
        let refPlan = ImportDestinationPlanner.planShareImport(
            snapshot: existingSnap,
            mode: .newReference,
            existingSemester: primary,
            baseFallbackSemester: primary,
            imported: imported,
            now: 3000,
            newSemesterId: "ref-new",
            referenceName: "好友课表"
        )
        let addedRefSem = try #require(
            refPlan.changes.compactMap { change -> Semester? in
                if case .add(after: .semester(let sem)) = change { return sem }
                return nil
            }.first
        )
        #expect(addedRefSem.id == "ref-new")
        #expect(addedRefSem.isReference == true)
        #expect(addedRefSem.isCurrent == false)
        #expect(refPlan.modifyCount == 0)
        let addedRefCourse = try #require(
            refPlan.changes.compactMap { change -> Course? in
                if case .add(after: .course(let c)) = change { return c }
                return nil
            }.first
        )
        #expect(addedRefCourse.semesterId == "ref-new")

        // First-run auto-primary creates primary semester with imported metadata
        let firstRunPlan = ImportDestinationPlanner.planShareImport(
            snapshot: AppSnapshot(),
            mode: .autoPrimary,
            existingSemester: nil,
            baseFallbackSemester: nil,
            imported: imported,
            now: 3000,
            newSemesterId: "primary-new",
            referenceName: "好友课表",
            autoPrimaryName: "2026秋"
        )
        let autoSem = try #require(
            firstRunPlan.changes.compactMap { change -> Semester? in
                if case .add(after: .semester(let sem)) = change { return sem }
                return nil
            }.first
        )
        #expect(autoSem.id == "primary-new")
        #expect(autoSem.isReference == false)
        #expect(autoSem.isCurrent == true)
        #expect(autoSem.totalWeeks == 20)
        #expect(autoSem.week1Monday == LocalDate(year: 2026, month: 9, day: 7))

        // Existing semester merge vs replace
        let mergePlan = ImportDestinationPlanner.planShareImport(
            snapshot: existingSnap,
            mode: .existingSemester,
            existingSemester: primary,
            baseFallbackSemester: primary,
            imported: imported,
            now: 3000,
            referenceName: "好友课表",
            replaceImported: false
        )
        #expect(mergePlan.removeCount == 0)

        let replacePlan = ImportDestinationPlanner.planShareImport(
            snapshot: existingSnap,
            mode: .existingSemester,
            existingSemester: primary,
            baseFallbackSemester: primary,
            imported: imported,
            now: 3000,
            referenceName: "好友课表",
            replaceImported: true
        )
        #expect(replacePlan.removeCount == 1)
    }

    @Test("WakeUp import as reference with metadata creates isolated reference semester")
    func wakeUpImportAsReferenceWithMetadataCreatesIsolatedSemester() throws {
        let primary = Self.makeSemester()
        let sample = """
            {"courseLen":45,"id":1,"name":"默认时间表","sameBreakLen":false,"sameLen":true,"theBreakLen":10}
            [{"endTime":"09:15","node":1,"startTime":"08:30","timeTable":1},{"endTime":"10:05","node":2,"startTime":"09:20","timeTable":1},{"endTime":"11:10","node":3,"startTime":"10:25","timeTable":1},{"endTime":"12:00","node":4,"startTime":"11:15","timeTable":1}]
            {"background":"","courseTextColor":-1,"id":1,"itemAlpha":60,"itemHeight":64,"itemTextSize":12,"maxWeek":20,"nodes":12,"showOtherWeekCourse":true,"showSat":true,"showSun":true,"showTime":false,"startDate":"2026-9-2","strokeColor":-2130706433,"sundayFirst":false,"tableName":"2026秋课表","textColor":-16777216,"timeTable":1,"type":0,"widgetCourseTextColor":-1,"widgetItemAlpha":60,"widgetItemHeight":64,"widgetItemTextSize":12,"widgetStrokeColor":-2130706433,"widgetTextColor":-16777216}
            [{"color":"#ff2196f3","courseName":"高等数学","credit":4.0,"id":1,"note":"","tableId":1}]
            [{"day":1,"endTime":"","endWeek":16,"id":1,"level":0,"ownTime":false,"room":"教3-201","startNode":1,"startTime":"","startWeek":1,"step":2,"tableId":1,"teacher":"张老师","type":0}]
            """
        let imported = try #require(WakeUpImporter.import(text: sample, semester: primary, now: 2000).value)
        let cs = ImportDestinationPlanner.planWakeUpImport(
            snapshot: AppSnapshot(semesters: [primary]),
            mode: .newReference,
            existingSemester: primary,
            baseFallbackSemester: primary,
            imported: imported,
            now: 3000,
            newSemesterId: "wakeup-ref",
            referenceName: "2026秋课表",
            applySemesterMetadata: true
        )

        let addedSem = try #require(
            cs.changes.compactMap { change -> Semester? in
                if case .add(after: .semester(let sem)) = change { return sem }
                return nil
            }.first
        )
        #expect(addedSem.id == "wakeup-ref")
        #expect(addedSem.isReference == true)
        #expect(addedSem.isCurrent == false)
        #expect(addedSem.totalWeeks == 20)
        #expect(addedSem.periods.count == 4)
        #expect(cs.modifyCount == 0)

        let addedCourses = cs.changes.compactMap { change -> Course? in
            if case .add(after: .course(let c)) = change { return c }
            return nil
        }
        #expect(addedCourses.count == 1)
        #expect(addedCourses.allSatisfy { $0.semesterId == "wakeup-ref" })
    }

    // MARK: - JsonFileImportDecoder (goke.timetable.v1 file import)

    @Test("JsonFileImportDecoder decodes Android-exported and iOS-exported goke.timetable.v1 JSON files")
    func jsonFileImportDecoderDecodesAndroidAndIosTimetables() throws {
        let sem = Self.makeSemester()

        // Android SharedTimetable.toJson emits null for optional fields (code, expiresAt, startTime, endTime)
        let androidJson = """
            {
              "schema": "goke.timetable.v1",
              "code": null,
              "name": "Android导出课表",
              "updatedAt": 1700000000000,
              "expiresAt": null,
              "semester": {
                "name": "2026秋季学期",
                "week1Monday": "2026-08-31",
                "totalWeeks": 18,
                "periods": [
                  {"index": 1, "start": "08:30", "end": "09:15"},
                  {"index": 2, "start": "09:20", "end": "10:05"}
                ]
              },
              "courses": [
                {
                  "name": "编译原理",
                  "teacher": "周老师",
                  "room": "教1-202",
                  "dayOfWeek": 1,
                  "startPeriod": 1,
                  "endPeriod": 2,
                  "weeks": [1, 2, 3, 4],
                  "colorIndex": 3,
                  "kind": "NORMAL",
                  "note": "带课本",
                  "startTime": null,
                  "endTime": null
                }
              ],
              "exceptions": [
                {
                  "courseIndex": 0,
                  "week": 2,
                  "type": "CANCEL",
                  "newWeek": null,
                  "newDayOfWeek": null,
                  "newStartPeriod": null,
                  "newEndPeriod": null,
                  "newRoom": null
                }
              ]
            }
            """

        let androidResult = JsonFileImportDecoder.decode(text: androidJson, semester: sem, now: 2000)
        guard case .success(.sharedTimetable(let imported, _)) = androidResult else {
            Issue.record("Expected sharedTimetable payload for Android JSON")
            return
        }
        #expect(imported.name == "Android导出课表")
        #expect(imported.semesterName == "2026秋季学期")
        #expect(imported.courses.count == 1)
        #expect(imported.courses[0].name == "编译原理")
        #expect(imported.exceptions.count == 1)
        #expect(imported.exceptions[0].type == .CANCEL)
        #expect(imported.exceptions[0].courseId == imported.courses[0].id)

        // Plan through ImportDestinationPlanner for existing, reference, and auto-primary modes
        let refPlan = ImportDestinationPlanner.planShareImport(
            snapshot: AppSnapshot(semesters: [sem]),
            mode: .newReference,
            existingSemester: sem,
            baseFallbackSemester: sem,
            imported: imported,
            now: 3000,
            newSemesterId: "sem-ref-json",
            referenceName: imported.name
        )
        #expect(refPlan.addCount == 3)  // 1 reference semester + 1 course + 1 exception
        #expect(refPlan.modifyCount == 0)

        let autoPrimaryPlan = ImportDestinationPlanner.planShareImport(
            snapshot: AppSnapshot(),
            mode: .autoPrimary,
            existingSemester: nil,
            baseFallbackSemester: nil,
            imported: imported,
            now: 3000,
            newSemesterId: "sem-auto-json",
            referenceName: imported.name,
            autoPrimaryName: imported.semesterName
        )
        #expect(autoPrimaryPlan.addCount == 3)

        // iOS-exported goke.timetable.v1 JSON round-trip
        let iosPayload = try SharedTimetable.fromSnapshot(
            AppSnapshot(semesters: [sem], courses: imported.courses, exceptions: imported.exceptions),
            displayName: "iOS导出课表",
            updatedAt: 3000
        )
        let iosJson = try SharedTimetable.toJSON(iosPayload)
        let iosResult = JsonFileImportDecoder.decode(text: iosJson, semester: sem, now: 4000)
        guard case .success(.sharedTimetable(let iosImported, _)) = iosResult else {
            Issue.record("Expected sharedTimetable payload for iOS JSON")
            return
        }
        #expect(iosImported.name == "iOS导出课表")
        #expect(iosImported.courses.count == 1)
        #expect(iosImported.exceptions.count == 1)
    }

    @Test("JsonFileImportDecoder preserves ExportBundle and legacy mintcal-web JSON backups")
    func jsonFileImportDecoderPreservesBackups() throws {
        let sem = Self.makeSemester()
        let bundle = ExportBundle(
            exportedAt: 1_700_000_000_000,
            snapshot: AppSnapshot(semesters: [sem])
        )
        let backupJson = try BackupCodec.encode(bundle)
        let backupResult = JsonFileImportDecoder.decode(text: backupJson, semester: sem, now: 2000)
        guard case .success(.backup(let decoded)) = backupResult else {
            Issue.record("Expected backup payload for ExportBundle JSON")
            return
        }
        #expect(decoded.snapshot.semesters.count == 1)

        let legacyJson = #"{"app":"mintcal-web","exportedAt":1700000000000,"records":[]}"#
        let legacyResult = JsonFileImportDecoder.decode(text: legacyJson, semester: sem, now: 2000)
        guard case .success(.backup(let legacyBundle)) = legacyResult else {
            Issue.record("Expected backup payload for legacy mintcal-web JSON")
            return
        }
        #expect(legacyBundle.app == "mintcal-web")
    }

    @Test("JsonFileImportDecoder rejects empty courses, unsupported schemas, and malformed JSON")
    func jsonFileImportDecoderHandlesInvalidInputsWithLocalizedErrors() {
        let sem = Self.makeSemester()

        let emptyCoursesJson = """
            {"schema":"goke.timetable.v1","name":"空课表","updatedAt":1,"semester":{"name":"2026秋","week1Monday":"2026-08-31","totalWeeks":18,"periods":[]},"courses":[],"exceptions":[]}
            """
        let emptyResult = JsonFileImportDecoder.decode(text: emptyCoursesJson, semester: sem, now: 2000)
        #expect(emptyResult == .failure(.emptyCourses))
        let emptyMsg = JsonFileImportError.emptyCourses.localizedDescription
        #expect(emptyMsg.contains("没有可导入的课程"))
        #expect(!emptyMsg.contains("DecodingError"))

        let v2Json = """
            {"schema":"goke.timetable.v2","name":"Future","updatedAt":1,"semester":{"name":"2027","week1Monday":"2027-03-01","totalWeeks":16,"periods":[]},"courses":[],"exceptions":[]}
            """
        let v2Result = JsonFileImportDecoder.decode(text: v2Json, semester: sem, now: 2000)
        #expect(v2Result == .failure(.unsupportedFormat))

        let randomJsonResult = JsonFileImportDecoder.decode(text: #"{"hello":"world"}"#, semester: sem, now: 2000)
        #expect(randomJsonResult == .failure(.unsupportedFormat))

        let malformedResult = JsonFileImportDecoder.decode(text: "{not valid json", semester: sem, now: 2000)
        #expect(malformedResult == .failure(.unsupportedFormat))

        let unsupportedMsg = JsonFileImportError.unsupportedFormat.localizedDescription
        #expect(unsupportedMsg.contains("JSON 课表"))
        #expect(unsupportedMsg.contains("JSON 备份"))
        #expect(!unsupportedMsg.contains("DecodingError"))
        #expect(!unsupportedMsg.contains("couldn't be read"))
    }
}
