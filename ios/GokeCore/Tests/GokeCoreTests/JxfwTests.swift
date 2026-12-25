import Foundation
import Testing
@testable import GokeCore

@Suite("Campus Domain & SyncMapper")
struct JxfwTests {
    @Test("JxfwSyncMapper deterministic IDs, exam->Course mapping, tombstone & manual protection, weekly diff")
    func jxfwSyncMapperRules() throws {
        let sem = Semester(
            id: "sem-1",
            name: "2026-2027 第一学期",
            week1Monday: LocalDate(year: 2026, month: 9, day: 7)
        )
        let manualCourse = Course(
            id: "manual-1",
            semesterId: sem.id,
            name: "自习课",
            dayOfWeek: 5,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1, 2],
            source: .MANUAL
        )
        let deletedCourseId = JxfwSyncMapper.courseId(term: "202601", day: 2, periods: [3, 4], name: "已删课程")
        let deletedCourse = Course(
            id: deletedCourseId,
            semesterId: sem.id,
            name: "已删课程",
            dayOfWeek: 2,
            startPeriod: 3,
            endPeriod: 4,
            weeks: [1],
            source: .IMPORT,
            updatedAt: 100,
            deletedAt: 100
        )

        let snap0 = AppSnapshot(semesters: [sem], courses: [manualCourse, deletedCourse])

        let emptyPlan = JxfwSyncMapper.fullImport(snapshot: snap0, semester: sem, term: "202601", lessons: [])
        #expect(emptyPlan.isNoop)
        #expect(emptyPlan.skippedReason != nil)

        let lessons = [
            JxfwLesson(kcmc: "高等数学", jcdm2: "02,01", zcs: "1,2,3", xq: "1", jxcdmcs: "教3-101,教3-102", teaxms: "张三[主讲]"),
            JxfwLesson(kcmc: "已删课程", jcdm2: "03,04", zcs: "1", xq: "2", jxcdmcs: "教1-202", teaxms: "李四"),
        ]
        let exams = [
            JxfwExam(
                ksrcdm: "EX001",
                kcmc: "高等数学",
                ksrq: "2026-12-20",
                kssj: "14:00--16:00",
                kscdmc: "教3-201",
                xqmc: "大学城校区",
                ksaplxmc: "学院停课考",
                zwh: "18"
            )
        ]

        let plan1 = JxfwSyncMapper.fullImport(
            snapshot: snap0,
            semester: sem,
            term: "202601",
            lessons: lessons,
            exams: exams,
            week1Monday: LocalDate(year: 2026, month: 8, day: 31),
            now: 1000
        )
        let snap1 = snap0.applying(plan1.changeSet, at: 1000)

        #expect(snap1.semesters[0].week1Monday == LocalDate(year: 2026, month: 8, day: 31))
        #expect(snap1.courses.contains(where: { $0.id == "manual-1" && $0.deletedAt == nil }))
        #expect(snap1.courses.first(where: { $0.id == deletedCourseId })?.deletedAt != nil)

        let mathId = JxfwSyncMapper.courseId(term: "202601", day: 1, periods: [1, 2], name: "高等数学")
        let mathCourse = try #require(snap1.courses.first(where: { $0.id == mathId }))
        #expect(mathCourse.teacher == "张三")
        #expect(mathCourse.weeks == [1, 2, 3])

        let examCourse = try #require(snap1.courses.first(where: { $0.id == "jxfw-exam-course/202601/EX001" }))
        #expect(examCourse.isExam)
        #expect(examCourse.kind == .EXAM)
        #expect(examCourse.remindPersistent == true)
        #expect(examCourse.startTime == "14:00")
        #expect(examCourse.endTime == "16:00")
        #expect(examCourse.name == "考试：高等数学")
        #expect(examCourse.room == "教3-201")
        #expect(examCourse.colorIndex == JxfwSyncMapper.examColorIndex)
        #expect(examCourse.dayOfWeek == 7)
        #expect(examCourse.weeks == [16])
        #expect(JxfwSyncMapper.extractExamSeat(from: examCourse.note) == "18")

        let split = JxfwSyncMapper.splitExamDisplay("期中考试：高等数学（A）")
        #expect(split.badgeFull == "期中考试")
        #expect(split.badgeShort == "期中")
        #expect(split.title == "高等数学(A)")
        #expect(JxfwSyncMapper.tokenizeVerticalTitle("高数(3)A+") == ["高", "数", "(3)", "A+"])
        #expect(JxfwSyncMapper.formatVerticalText("高等数学", maxTokens: 3) == "高\n等\n…")
        #expect(JxfwSyncMapper.isSameCourseForExam("考试：高等数学（A）", "高等数学(A)"))

        let legacyTask = try #require(JxfwSyncMapper.examTask(term: "202601", exam: exams[0]))
        let legacySnap = AppSnapshot(semesters: [snap1.semesters[0]], tasks: [legacyTask])
        let migrateCS = try #require(JxfwSyncMapper.migrateExamTasksToCourses(snapshot: legacySnap, now: 1500))
        let migratedSnap = legacySnap.applying(migrateCS, at: 1500)
        #expect(migratedSnap.live().tasks.isEmpty)
        let migratedCourse = try #require(
            migratedSnap.live().courses.first(where: { $0.id == "jxfw-exam-course/202601/EX001" }))
        #expect(migratedCourse.isExam)
        #expect(migratedCourse.startTime == "14:00")
        #expect(migratedCourse.endTime == "16:00")

        let plan2 = JxfwSyncMapper.fullImport(
            snapshot: snap1,
            semester: snap1.semesters[0],
            term: "202601",
            lessons: lessons,
            exams: exams,
            week1Monday: LocalDate(year: 2026, month: 8, day: 31),
            now: 2000
        )
        #expect(plan2.isNoop)

        let subsetPlan = JxfwSyncMapper.weeklyUpdate(
            snapshot: snap1,
            semester: snap1.semesters[0],
            term: "202601",
            week: 1,
            instances: [JxfwInstance(kcmc: "高等数学", jcdm2: "01,02", xq: "1", jxcdmc: "教3-101", teaxms: "张三")],
            now: 3000
        )
        #expect(subsetPlan.isNoop)

        let movedPlan = JxfwSyncMapper.weeklyUpdate(
            snapshot: snap1,
            semester: snap1.semesters[0],
            term: "202601",
            week: 2,
            instances: [JxfwInstance(kcmc: "高等数学", jcdm2: "05,06", xq: "3", jxcdmc: "实验楼B301", teaxms: "张三")],
            now: 4000
        )
        let snap2 = snap1.applying(movedPlan.changeSet, at: 4000)
        let exId = JxfwSyncMapper.exceptionId(courseId: mathId, week: 2)
        let ex = try #require(snap2.exceptions.first(where: { $0.id == exId }))
        #expect(ex.type == .RESCHEDULE)
        #expect(ex.newDayOfWeek == 3)
        #expect(ex.newStartPeriod == 5)
        #expect(ex.newEndPeriod == 6)
        #expect(ex.newRoom == "实验楼B301")

        let emptyWeek = JxfwSyncMapper.weeklyUpdate(
            snapshot: snap1,
            semester: snap1.semesters[0],
            term: "202601",
            week: 1,
            instances: [],
            now: 5000
        )
        #expect(emptyWeek.isNoop)
        #expect(emptyWeek.skippedReason != nil)
    }

    @Test("JxfwParse pure helpers handle remarks, periods, weeks, terms, and grade summaries")
    func gradesDeferredUngradedAndSuperseded() {
        #expect(JxfwParse.mergeRemarks("  实验  ", "", "实验", "带电脑") == "实验 · 带电脑")
        #expect(JxfwParse.periods("02,01,02") == [1, 2])
        #expect(JxfwParse.weeks("1,3,2") == [1, 2, 3])
        #expect(JxfwParse.dayOfWeek("7") == 7)
        #expect(JxfwParse.dayOfWeek("9") == nil)
        #expect(JxfwParse.currentTerm(today: LocalDate(year: 2026, month: 9, day: 1)) == "202601")
        #expect(JxfwParse.currentTerm(today: LocalDate(year: 2026, month: 3, day: 1)) == "202502")
        #expect(JxfwParse.termLabel("202601") == "2026-2027 第一学期")
        #expect(JxfwParse.termLabel("202602") == "2026-2027 第二学期")

        let deferredZero = JxfwGrade(
            term: "202502",
            code: "EE201",
            name: "电路分析基础",
            credit: 2.5,
            score: "0",
            gpa: 0.0,
            examType: "正常考试"
        )
        let deferredPassed = JxfwGrade(
            term: "202601",
            code: "EE201",
            name: "电路分析基础",
            credit: 2.5,
            score: "64",
            gpa: 1.4,
            examType: "正常考试"
        )
        let explicitDeferred = JxfwGrade(
            term: "202601",
            code: "MA202",
            name: "复变函数",
            credit: 2.0,
            score: "0",
            gpa: 0.0,
            status: "缓考"
        )
        let ungraded = JxfwGrade(
            term: "202601",
            code: "MA203",
            name: "复变函数与积分变换",
            credit: 2.0,
            score: "",
            gpa: nil
        )

        #expect(JxfwParse.isDeferredGrade(explicitDeferred))
        #expect(!JxfwParse.isPassedGrade(explicitDeferred))
        #expect(JxfwParse.isUngradedGrade(ungraded))
        #expect(!JxfwParse.isPassedGrade(ungraded))

        let all = [deferredZero, deferredPassed, explicitDeferred, ungraded]
        let superseded = JxfwParse.supersededGradeKeys(all)
        #expect(superseded == [deferredZero.filterKey])

        let summary = JxfwParse.summarizeGrades(all)
        #expect(abs(summary.totalCredits - 2.5) < 1e-9)
        #expect(abs(summary.earnedCredits - 2.5) < 1e-9)
        #expect(abs(summary.gpaCredits - 2.5) < 1e-9)
        #expect(abs((summary.weightedGpa ?? 0) - 1.4) < 1e-9)
        #expect(summary.count == 4)

        let termOnly = JxfwParse.summarizeGrades([deferredZero], supersededKeys: superseded)
        #expect(termOnly.totalCredits == 0.0)
        #expect(termOnly.gpaCredits == 0.0)
        #expect(termOnly.weightedGpa == nil)
    }

    @Test("JxfwSyncMapper keeps remark-annotated lessons as normal courses and cleans up legacy remark-exam records")
    func examRemarkDoesNotAutoClassifyAndCleansLegacyRemarkExams() throws {
        let sem = Semester(id: "sem-ex", name: "Term", week1Monday: LocalDate(year: 2026, month: 8, day: 31))
        let legacyRemarkExam = Course(
            id: JxfwSyncMapper.remarkExamCourseId(
                term: "202601",
                week: 16,
                day: 4,
                periods: [3, 4],
                name: "数字逻辑"
            ),
            semesterId: sem.id,
            name: "期末考试：数字逻辑",
            room: "教1-201",
            dayOfWeek: 4,
            startPeriod: 3,
            endPeriod: 4,
            weeks: [16],
            colorIndex: JxfwSyncMapper.examColorIndex,
            note: "期末考试",
            source: .IMPORT,
            kind: .EXAM,
            remindPersistent: true
        )
        let initial = AppSnapshot(semesters: [sem], courses: [legacyRemarkExam])

        let lessons = [
            JxfwLesson(
                kcmc: "数字逻辑",
                jcdm2: "03,04",
                zcs: (1...16).map(String.init).joined(separator: ","),
                xq: "4",
                jxcdmcs: "教1-201"
            ),
            JxfwLesson(kcmc: "软件工程", jcdm2: "03,04", zcs: "1,2", xq: "2", sknrjj: "第七章 软件测试"),
        ]
        let weekInstances: [Int: [JxfwInstance]] = [
            16: [JxfwInstance(kcmc: "数字逻辑", jcdm2: "03,04", xq: "4", jxcdmc: "教1-201", sknrjj: "期末考试")]
        ]
        let plan = JxfwSyncMapper.fullImport(
            snapshot: initial,
            semester: sem,
            term: "202601",
            lessons: lessons,
            weekInstances: weekInstances,
            now: 100
        )
        let snap = initial.applying(plan.changeSet, at: 100)

        let logicRegular = try #require(
            snap.live().courses.first(where: { $0.id.hasPrefix(JxfwSyncMapper.coursePrefix) && $0.name == "数字逻辑" }))
        #expect(logicRegular.kind == .NORMAL)
        #expect(!logicRegular.isExam)
        #expect(logicRegular.weeks == Set(1...16))
        #expect(logicRegular.note.contains("第16周：期末考试"))

        // Legacy jxfw-remark-exam/ record must be cleaned up on sync.
        #expect(!snap.live().courses.contains(where: { $0.id.hasPrefix(JxfwSyncMapper.remarkExamCoursePrefix) }))

        let se = try #require(snap.live().courses.first(where: { $0.name == "软件工程" }))
        #expect(se.kind == .NORMAL)
        #expect(se.note == "第七章 软件测试")
    }

    @Test("Course Codable decodes legacy JSON without startTime/endTime/remindPersistent and round-trips new fields")
    func courseCodableBackwardCompatibility() throws {
        let legacyJSON = """
            {
              "id": "c-legacy",
              "semesterId": "sem-1",
              "name": "概率论",
              "dayOfWeek": 1,
              "startPeriod": 1,
              "endPeriod": 2,
              "weeks": [1, 2, 3]
            }
            """
        let decodedLegacy = try MintJSON.makeDecoder().decode(Course.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.startTime == nil)
        #expect(decodedLegacy.endTime == nil)
        #expect(decodedLegacy.remindPersistent == false)
        #expect(decodedLegacy.kind == .NORMAL)

        let exam = Course(
            id: "jxfw-exam-course/202601/EX1",
            semesterId: "sem-1",
            name: "考试：概率论",
            dayOfWeek: 5,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [16],
            kind: .EXAM,
            remindPersistent: true,
            startTime: "09:00",
            endTime: "11:00"
        )
        let encoded = try MintJSON.makeEncoder().encode(exam)
        let roundTripped = try MintJSON.makeDecoder().decode(Course.self, from: encoded)
        #expect(roundTripped == exam)
        #expect(roundTripped.startLocalTime == LocalTime(hour: 9, minute: 0))
        #expect(roundTripped.endLocalTime == LocalTime(hour: 11, minute: 0))
    }

    @Test("JxfwXkParse summarizes schedules, formats week ranges, and detects dual-source conflicts")
    func courseSelectionPureLogic() {
        #expect(JxfwXkParse.formatWeeksRange([1, 2, 3, 5, 7, 8]) == "1-3,5,7-8周")

        let localCourse = Course(
            id: "c1",
            semesterId: "sem-1",
            name: "线性代数",
            dayOfWeek: 2,
            startPeriod: 3,
            endPeriod: 4,
            weeks: [1, 2]
        )
        let localOccupied = JxfwXkParse.localCoursesToOccupiedSlots([localCourse])
        #expect(localOccupied.count == 4)

        let item = XkCourseItem(kcrwdm: "TASK1", name: "音乐鉴赏", capacity: 60, enrolledCount: 55)
        let slots = [
            XkSessionSlot(
                kcrwdm: "TASK1", week: 1, dayOfWeek: 2, periods: [3, 4], room: "教2-101(城)", roomCode: "0102",
                teacher: "王老师"),
            XkSessionSlot(
                kcrwdm: "TASK1", week: 2, dayOfWeek: 2, periods: [3, 4], room: "教2-101(城)", roomCode: "0102",
                teacher: "王老师"),
        ]
        let merged = JxfwXkParse.mergeCourseData(
            items: [item],
            enrolledIds: [],
            slotsByTask: ["TASK1": slots],
            jxfwOccupied: [],
            localOccupied: localOccupied
        )
        #expect(merged.count == 1)
        #expect(merged[0].teacher == "王老师")
        #expect(merged[0].campusHint == "大学城")
        #expect(merged[0].hasConflict)
        #expect(merged[0].conflicts.first?.courseName == "线性代数")
        #expect(merged[0].conflicts.first?.weeks == [1, 2])
    }

    @Test("TzcsParse filters gender-specific items, merges reports, and summarizes best score")
    func tzcsPureReportLogic() {
        let r2025 = TzcsYearReport(
            year: 2025,
            totalScore: "82.5",
            totalGrade: "良好",
            items: [
                TzcsItem(name: "1000米跑", rawValue: "3'50", itemScore: "80", grade: "良好"),
                TzcsItem(name: "800米跑", rawValue: "", itemScore: "", grade: ""),
                TzcsItem(name: "空项目"),
            ]
        )
        let r2026 = TzcsYearReport(year: 2026, totalScore: "88.0", totalGrade: "良好", items: [])

        let merged = TzcsParse.mergeReports(existing: [r2025], incoming: [r2026])
        #expect(merged.map(\.year) == [2026, 2025])

        let filtered = TzcsParse.filterApplicableItems(merged)
        let items2025 = filtered.first(where: { $0.year == 2025 })?.items ?? []
        #expect(items2025.map(\.name) == ["1000米跑"])

        let summary = TzcsParse.summarizeReports(filtered)
        #expect(summary.yearCount == 2)
        #expect(summary.recordedYearCount == 2)
        #expect(summary.bestYear == 2026)
        #expect(summary.bestScore == 88.0)
    }

    @Test(
        "Overwrite-by-default sync deletes removed courses/exams while preserving userModified items and produces structured TimetableDiff"
    )
    func overwriteSyncAndStructuredDiff() throws {
        let sem = Semester(
            id: "sem-1",
            name: "2026-2027 第一学期",
            week1Monday: LocalDate(year: 2026, month: 8, day: 31)
        )
        let normalId = JxfwSyncMapper.courseId(term: "202601", day: 1, periods: [1, 2], name: "高等数学")
        let editedId = JxfwSyncMapper.courseId(term: "202601", day: 2, periods: [3, 4], name: "大学英语")
        let staleId = JxfwSyncMapper.courseId(term: "202601", day: 4, periods: [1, 2], name: "已退选课")

        let normalCourse = Course(
            id: normalId,
            semesterId: sem.id,
            name: "高等数学",
            teacher: "张三",
            room: "旧教室",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1, 2],
            source: .IMPORT
        )
        let editedCourse = Course(
            id: editedId,
            semesterId: sem.id,
            name: "大学英语",
            teacher: "用户改过的老师",
            room: "用户改过的教室",
            dayOfWeek: 2,
            startPeriod: 3,
            endPeriod: 4,
            weeks: [1, 2],
            source: .IMPORT,
            userModified: true
        )
        let staleCourse = Course(
            id: staleId,
            semesterId: sem.id,
            name: "已退选课",
            dayOfWeek: 4,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1],
            source: .IMPORT
        )
        let examToDelete = Course(
            id: "jxfw-exam-course/202601/EX_DEL",
            semesterId: sem.id,
            name: "考试：已取消考试",
            dayOfWeek: 6,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [16],
            source: .IMPORT,
            kind: .EXAM
        )
        let editedExam = Course(
            id: "jxfw-exam-course/202601/EX_KEEP",
            semesterId: sem.id,
            name: "考试：用户调整过的考试",
            dayOfWeek: 7,
            startPeriod: 3,
            endPeriod: 4,
            weeks: [16],
            source: .IMPORT,
            kind: .EXAM,
            userModified: true
        )

        let snap0 = AppSnapshot(
            semesters: [sem],
            courses: [normalCourse, editedCourse, staleCourse, examToDelete, editedExam]
        )

        // Academic response: updates 高等数学 room, adds 线性代数, omits 已退选课 & 大学英语, returns empty exams [].
        let lessons = [
            JxfwLesson(kcmc: "高等数学", jcdm2: "01,02", zcs: "1,2", xq: "1", jxcdmcs: "新教室", teaxms: "张三"),
            JxfwLesson(kcmc: "线性代数", jcdm2: "05,06", zcs: "1,2", xq: "3", jxcdmcs: "教2-201", teaxms: "王五"),
        ]
        let plan = JxfwSyncMapper.fullImport(
            snapshot: snap0,
            semester: sem,
            term: "202601",
            lessons: lessons,
            exams: [],
            now: 2000
        )
        let snap1 = snap0.applying(plan.changeSet, at: 2000)

        // Normal course overwritten
        let updatedMath = try #require(snap1.live().courses.first(where: { $0.id == normalId }))
        #expect(updatedMath.room == "新教室")

        // User-modified course & exam preserved (neither overwritten nor deleted)
        let keptEdited = try #require(snap1.live().courses.first(where: { $0.id == editedId }))
        #expect(keptEdited.room == "用户改过的教室")
        #expect(keptEdited.userModified == true)
        #expect(snap1.live().courses.contains(where: { $0.id == editedExam.id }))

        // Stale course & removed exam deleted
        #expect(!snap1.live().courses.contains(where: { $0.id == staleId }))
        #expect(!snap1.live().courses.contains(where: { $0.id == examToDelete.id }))

        // Structured TimetableDiff report
        let report = TimetableDiff.fromChangeSet(before: snap0, changeSet: plan.changeSet)
        #expect(report.addedCount == 1)
        #expect(report.modifiedCount == 1)
        #expect(report.removedCount == 2)
        #expect(report.notificationSummary == "新增 1 项 · 修改 1 项 · 删除 2 项")
        let modEntry = try #require(report.entries.first(where: { $0.kind == .modified }))
        let hasRoomDiff = modEntry.fieldDiffs.contains { diff in
            diff.field == "教室" && diff.before == "旧教室" && diff.after == "新教室"
        }
        #expect(hasRoomDiff)

        // Codable backwards compatibility for Course.userModified
        let encoded = try MintJSON.makeEncoder().encode(keptEdited)
        let decoded = try MintJSON.makeDecoder().decode(Course.self, from: encoded)
        #expect(decoded.userModified == true)

        // hasAcademicFieldDiff ignores color-only edits
        var colorOnly = normalCourse
        colorOnly.colorIndex = 6
        #expect(!JxfwSyncMapper.hasAcademicFieldDiff(before: normalCourse, after: colorOnly))
        #expect(JxfwSyncMapper.hasAcademicFieldDiff(before: normalCourse, after: updatedMath))
    }

    @Test("JxfwSyncMapper.fullImport with nil semester atomically creates semester or stays noop when empty")
    func fullImportWithNilSemester() throws {
        let emptySnap = AppSnapshot()
        let fallbackMonday = LocalDate(year: 2026, month: 9, day: 7)

        // Empty lessons must never create an orphan semester.
        let noopPlan = JxfwSyncMapper.fullImport(
            snapshot: emptySnap,
            semester: nil,
            term: "202601",
            lessons: [],
            now: 1000,
            fallbackWeek1Monday: fallbackMonday
        )
        #expect(noopPlan.isNoop)
        #expect(noopPlan.skippedReason != nil)
        #expect(noopPlan.changeSet.changes.isEmpty)

        // Valid lessons with calibrated week1Monday create semester + courses in one ChangeSet.
        let calibratedMonday = LocalDate(year: 2026, month: 8, day: 31)
        let lessons = [
            JxfwLesson(kcmc: "高等数学", jcdm2: "01,02", zcs: "1,2,3", xq: "1", jxcdmcs: "教3-101", teaxms: "张三")
        ]
        let planWithMonday = JxfwSyncMapper.fullImport(
            snapshot: emptySnap,
            semester: nil,
            term: "202601",
            lessons: lessons,
            week1Monday: calibratedMonday,
            now: 2000,
            fallbackWeek1Monday: fallbackMonday
        )
        #expect(!planWithMonday.isNoop)
        #expect(planWithMonday.courseCount == 1)
        if case .add(after: .semester(let addedSem)) = planWithMonday.changeSet.changes.first {
            #expect(addedSem.name == "2026-2027 第一学期")
            #expect(addedSem.week1Monday == calibratedMonday)
            #expect(addedSem.totalWeeks == 20)
            #expect(addedSem.periods == GdutPeriods.default)
            #expect(addedSem.isCurrent == true)
        } else {
            Issue.record("Expected first change in ChangeSet to be .add(.semester)")
        }

        let appliedSnap = emptySnap.applying(planWithMonday.changeSet, at: 2000)
        let createdSem = try #require(appliedSnap.currentSemester)
        #expect(createdSem.name == "2026-2027 第一学期")
        #expect(createdSem.week1Monday == calibratedMonday)
        let importedCourse = try #require(appliedSnap.live().courses.first)
        #expect(importedCourse.semesterId == createdSem.id)
        #expect(importedCourse.name == "高等数学")

        // When week1Monday is nil, fallbackWeek1Monday is used.
        let planFallback = JxfwSyncMapper.fullImport(
            snapshot: emptySnap,
            semester: nil,
            term: "202602",
            lessons: lessons,
            week1Monday: nil,
            now: 3000,
            fallbackWeek1Monday: fallbackMonday
        )
        let fallbackSnap = emptySnap.applying(planFallback.changeSet, at: 3000)
        let fallbackSem = try #require(fallbackSnap.currentSemester)
        #expect(fallbackSem.name == "2026-2027 第二学期")
        #expect(fallbackSem.week1Monday == fallbackMonday)
        #expect(fallbackSem.totalWeeks == 20)
        #expect(fallbackSem.periods == GdutPeriods.default)
    }

    @Test("Clean zero-semester install evaluates isFirstRun true and routes imports to autoPrimary")
    func cleanInstallFirstRunAndAutoPrimaryRouting() async throws {
        let store = try SQLiteStore(path: ":memory:")
        let repo = RepositoryActor(store: store, clock: { 1000 })
        let snap = try await repo.load()
        let live = snap.live()

        #expect(live.semesters.isEmpty)
        #expect(live.currentSemester == nil)
        #expect(
            JxfwSyncMapper.isFirstRun(
                currentSemester: live.currentSemester,
                hasSavedCredentials: false
            )
        )
        #expect(
            !JxfwSyncMapper.isFirstRun(
                currentSemester: live.currentSemester,
                hasSavedCredentials: true
            )
        )

        let active = ImportDestinationPlanner.sortedActiveSemesters(from: live)
        #expect(
            ImportDestinationPlanner.defaultTargetMode(activeSemesters: active, isShareImport: false)
                == .autoPrimary
        )
        #expect(
            ImportDestinationPlanner.defaultTargetMode(activeSemesters: active, isShareImport: true)
                == .autoPrimary
        )

        try await repo.ensureDefaultSemester()
        let afterEnsure = await repo.snapshot.live()
        #expect(afterEnsure.currentSemester != nil)
        #expect(
            !JxfwSyncMapper.isFirstRun(
                currentSemester: afterEnsure.currentSemester,
                hasSavedCredentials: false
            )
        )
    }

    @Test("GpaScale converts numeric and five-level scores across all 4 scales and preserves non-GPA exclusion")
    func gpaScaleConversionsAndNonGpaExclusion() {
        #expect(abs((JxfwParse.deriveGpaFromScore("95", scale: .gdut5) ?? -1) - 4.5) < 1e-9)
        #expect(abs((JxfwParse.deriveGpaFromScore("95", scale: .standard4) ?? -1) - 4.0) < 1e-9)
        #expect(abs((JxfwParse.deriveGpaFromScore("85", scale: .standard4) ?? -1) - 3.0) < 1e-9)
        #expect(abs((JxfwParse.deriveGpaFromScore("85", scale: .wes4) ?? -1) - 4.0) < 1e-9)
        #expect(abs((JxfwParse.deriveGpaFromScore("75", scale: .wes4) ?? -1) - 3.0) < 1e-9)
        #expect(abs((JxfwParse.deriveGpaFromScore("59", scale: .wes4) ?? -1) - 0.0) < 1e-9)
        #expect(abs((JxfwParse.deriveGpaFromScore("88.5", scale: .percentage100) ?? -1) - 88.5) < 1e-9)

        #expect(abs((JxfwParse.deriveGpaFromScore("良好", scale: .wes4) ?? -1) - 3.5) < 1e-9)
        #expect(abs((JxfwParse.deriveGpaFromScore("优秀", scale: .percentage100) ?? -1) - 95.0) < 1e-9)
        #expect(JxfwParse.deriveGpaFromScore("无效", scale: .gdut5) == nil)

        let passFailOnly = JxfwGrade(
            term: "202401",
            code: "MIL101",
            name: "军事训练",
            credit: 2.0,
            score: "通过",
            gpa: nil
        )
        for scale in GpaScale.allCases {
            #expect(JxfwParse.gradeGpa(passFailOnly, scale: scale) == nil)
        }
    }

    @Test("Term GPA trend aggregation orders chronologically and tracks cumulative GPA")
    func termGpaTrendsChronological() {
        let grades = [
            JxfwGrade(term: "202501", code: "C2", name: "数据结构", credit: 4.0, score: "92", gpa: 4.2),
            JxfwGrade(term: "202401", code: "C1", name: "高等数学", credit: 4.0, score: "82", gpa: 3.2),
            JxfwGrade(term: "202402", code: "C3", name: "线性代数", credit: 2.0, score: "88", gpa: 3.8),
        ]
        let points = JxfwParse.summarizeTermTrends(grades, scale: .gdut5)
        #expect(points.map(\.term) == ["202401", "202402", "202501"])
        #expect(abs(points[0].termGpa - 3.2) < 1e-9)
        #expect(abs(points[0].cumulativeGpa - 3.2) < 1e-9)
        #expect(abs(points[1].termGpa - 3.8) < 1e-9)
        #expect(abs(points[1].cumulativeGpa - (4.0 * 3.2 + 2.0 * 3.8) / 6.0) < 1e-9)
        #expect(abs(points[2].termGpa - 4.2) < 1e-9)
        #expect(abs(points[2].cumulativeGpa - (4.0 * 3.2 + 2.0 * 3.8 + 4.0 * 4.2) / 10.0) < 1e-9)
    }

    @Test("Simulation overlays do not mutate original grades and target GPA solver handles boundaries")
    func simulationAndTargetGpaSolver() {
        let g1 = JxfwGrade(term: "202401", code: "CS101", name: "高数", credit: 4.0, score: "80", gpa: 3.0)
        let original = [g1]
        let hyp = JxfwHypotheticalGrade(id: "h1", name: "机器学习", credit: 4.0, score: "95")

        let simulated = JxfwParse.applySimulation(
            original,
            scoreOverrides: [g1.filterKey: "90"],
            hypotheticals: [hyp]
        )
        #expect(original[0].score == "80")
        #expect(original[0].gpa == 3.0)
        #expect(simulated.count == 2)
        #expect(simulated[0].score == "90")
        #expect(abs((simulated[0].gpa ?? 0) - 4.0) < 1e-9)
        #expect(abs((JxfwParse.summarizeGrades(simulated).weightedGpa ?? 0) - 4.25) < 1e-9)

        let achievable = JxfwParse.solveTargetGpa(
            currentGpaCredits: 40.0,
            currentGpa: 3.5,
            plannedCredits: 10.0,
            targetGpa: 3.7,
            scale: .gdut5
        )
        if case let .achievable(required) = achievable {
            #expect(abs(required - 4.5) < 1e-9)
        } else {
            Issue.record("Expected achievable target GPA, got \(achievable)")
        }

        let impossible = JxfwParse.solveTargetGpa(
            currentGpaCredits: 40.0,
            currentGpa: 3.0,
            plannedCredits: 5.0,
            targetGpa: 3.9,
            scale: .standard4
        )
        if case let .impossible(required, maxScale) = impossible {
            #expect(required > 4.0)
            #expect(maxScale == 4.0)
        } else {
            Issue.record("Expected impossible target GPA, got \(impossible)")
        }

        #expect(
            JxfwParse.solveTargetGpa(
                currentGpaCredits: 40.0,
                currentGpa: 4.0,
                plannedCredits: 10.0,
                targetGpa: 2.0,
                scale: .gdut5
            ) == .alreadyMet
        )
        #expect(
            JxfwParse.solveTargetGpa(
                currentGpaCredits: 40.0,
                currentGpa: 3.5,
                plannedCredits: 0.0,
                targetGpa: 3.8,
                scale: .gdut5
            ) == .invalidInput
        )
    }
}
