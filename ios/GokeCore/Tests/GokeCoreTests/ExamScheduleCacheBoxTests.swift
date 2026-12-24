import Foundation
import Testing
@testable import GokeCore
@testable import GokeCoreModel

@Suite("Exam Schedule Cache Box")
struct ExamScheduleCacheBoxTests {
    private func makeMultiSemesterSnapshot(
        semesterCount: Int = 6,
        examCoursesPerSemester: Int = 10,
        examEventCount: Int = 12,
        examTaskCount: Int = 8
    ) -> AppSnapshot {
        var semesters: [Semester] = []
        var courses: [Course] = []
        var events: [Event] = []
        var tasks: [GokeTask] = []

        for semIdx in 0..<semesterCount {
            let startYear = 2024 + (semIdx / 2)
            let isFall = semIdx % 2 == 0
            let week1 = LocalDate(year: startYear, month: isFall ? 9 : 3, day: 1)
            let semId = "sem-\(semIdx)"
            semesters.append(
                Semester(
                    id: semId,
                    name: "\(startYear) \(isFall ? "Fall" : "Spring")",
                    week1Monday: week1,
                    totalWeeks: 18,
                    isCurrent: semIdx == semesterCount - 1,
                    updatedAt: 1
                )
            )

            for courseIdx in 0..<examCoursesPerSemester {
                courses.append(
                    Course(
                        id: "exam-c-\(semIdx)-\(courseIdx)",
                        semesterId: semId,
                        name: "期末考试：科目\(semIdx)-\(courseIdx)",
                        teacher: "教师\(courseIdx)",
                        room: "教\(semIdx + 1)-\(100 + courseIdx)",
                        dayOfWeek: (courseIdx % 5) + 1,
                        startPeriod: ((courseIdx % 4) * 2) + 1,
                        endPeriod: ((courseIdx % 4) * 2) + 2,
                        weeks: [17 + (courseIdx % 2)],
                        note: "座位号 \(courseIdx + 1)",
                        updatedAt: 1,
                        kind: .EXAM
                    )
                )
                // Add a regular non-exam course alongside each exam course
                courses.append(
                    Course(
                        id: "reg-c-\(semIdx)-\(courseIdx)",
                        semesterId: semId,
                        name: "常规课程\(semIdx)-\(courseIdx)",
                        room: "B\(200 + courseIdx)",
                        dayOfWeek: (courseIdx % 5) + 1,
                        startPeriod: 1,
                        endPeriod: 2,
                        weeks: Set(1...16),
                        updatedAt: 1,
                        kind: .NORMAL
                    )
                )
            }
        }

        let baseExamDate = LocalDate(year: 2027, month: 1, day: 10)
        for idx in 0..<examEventCount {
            let day = baseExamDate.addingDays(idx - 4)
            events.append(
                Event(
                    id: "jxfw-exam/202601/\(1000 + idx)",
                    title: "考试：日程科目\(idx)",
                    start: LocalDateTime(date: day, time: LocalTime(hour: 9, minute: 0)),
                    end: LocalDateTime(date: day, time: LocalTime(hour: 11, minute: 0)),
                    location: "东区\(100 + idx)",
                    note: "座位号 \(idx + 10)",
                    kind: .EXAM,
                    updatedAt: 1
                )
            )
        }

        for idx in 0..<examTaskCount {
            let day = baseExamDate.addingDays(idx + 2)
            tasks.append(
                GokeTask(
                    id: "jxfw-exam/202601/task-\(idx)",
                    title: "考试：待办科目\(idx)",
                    due: LocalDateTime(date: day, time: LocalTime(hour: 14, minute: 0)),
                    dueHasTime: true,
                    extra: ["kind": EventKind.EXAM.rawValue, "location": "西区\(200 + idx)"],
                    updatedAt: 1
                )
            )
        }

        // Unrelated normal todo
        tasks.append(
            GokeTask(
                id: "todo-normal-1",
                title: "买牛奶",
                due: LocalDateTime(date: baseExamDate, time: LocalTime(hour: 18, minute: 0)),
                dueHasTime: true,
                updatedAt: 1
            )
        )

        return AppSnapshot(
            semesters: semesters,
            courses: courses,
            events: events,
            tasks: tasks
        )
    }

    @Test("ExamScheduleCacheBox matches ExamSchedule.build across all filters and reuses Stage 1 and Stage 2 caches")
    @MainActor
    func cacheParityAndSharedReuseAcrossViews() {
        let snapshot = makeMultiSemesterSnapshot(semesterCount: 4, examCoursesPerSemester: 4)
        let now = LocalDateTime(
            date: LocalDate(year: 2027, month: 1, day: 10),
            time: LocalTime(hour: 8, minute: 30)
        )
        let grades = [
            JxfwGrade(
                term: "202601",
                code: "E1",
                name: "日程科目0",
                credit: 2.0,
                score: "0",
                gpa: 0.0,
                status: "缓考"
            ),
            JxfwGrade(
                term: "202601",
                code: "E2",
                name: "日程科目1",
                credit: 3.0,
                score: "92",
                gpa: 4.2
            ),
        ]
        let manualDeferred: Set<String> = ["event:jxfw-exam/202601/1005"]
        let dismissedAutoDeferred: Set<String> = []
        let cache = ExamScheduleCacheBox()

        let expectedGlobalNoGrades = ExamSchedule.build(
            snapshot: snapshot,
            now: now,
            grades: [],
            manualDeferredKeys: manualDeferred,
            dismissedAutoDeferredKeys: dismissedAutoDeferred
        )
        let expectedGlobalWithGrades = ExamSchedule.build(
            snapshot: snapshot,
            now: now,
            grades: grades,
            manualDeferredKeys: manualDeferred,
            dismissedAutoDeferredKeys: dismissedAutoDeferred
        )
        let expectedSemesterFiltered = ExamSchedule.build(
            snapshot: snapshot,
            now: now,
            grades: grades,
            manualDeferredKeys: manualDeferred,
            dismissedAutoDeferredKeys: dismissedAutoDeferred,
            semesterId: "sem-3"
        )

        // Simulate TodayView pager swipes (3 pages) + 25 minute ticks before 09:00 exam start
        for minuteOffset in 0..<25 {
            let tickNow = now.addingMinutes(minuteOffset)
            for _ in 0..<3 {
                let todayState = cache.schedule(
                    snapshot: snapshot,
                    examRevision: 1,
                    now: tickNow,
                    manualDeferredKeys: manualDeferred,
                    dismissedAutoDeferredKeys: dismissedAutoDeferred
                )
                #expect(todayState == expectedGlobalNoGrades)
            }
        }
        // Simulate MeView reading upcomingExamCount on the same shared cache
        let meState = cache.schedule(
            snapshot: snapshot,
            examRevision: 1,
            now: now.addingMinutes(10),
            manualDeferredKeys: manualDeferred,
            dismissedAutoDeferredKeys: dismissedAutoDeferred
        )
        #expect(meState == expectedGlobalNoGrades)
        #expect(cache.rawComputeCount == 1)
        #expect(cache.stateComputeCount == 1)

        // Simulate ExamsView opening with grades for all semesters: Stage 1 hits, Stage 2 computes once
        let examsAllState = cache.schedule(
            snapshot: snapshot,
            examRevision: 1,
            now: now.addingMinutes(12),
            grades: grades,
            manualDeferredKeys: manualDeferred,
            dismissedAutoDeferredKeys: dismissedAutoDeferred
        )
        #expect(examsAllState == expectedGlobalWithGrades)
        #expect(cache.rawComputeCount == 1)
        #expect(cache.stateComputeCount == 2)

        // Re-evaluating ExamsView body (e.g., expanding finished list or opening detail sheet) hits Stage 2
        let examsAllRepeat = cache.schedule(
            snapshot: snapshot,
            examRevision: 1,
            now: now.addingMinutes(15),
            grades: grades,
            manualDeferredKeys: manualDeferred,
            dismissedAutoDeferredKeys: dismissedAutoDeferred
        )
        #expect(examsAllRepeat == expectedGlobalWithGrades)
        #expect(cache.rawComputeCount == 1)
        #expect(cache.stateComputeCount == 2)

        // Switching to a specific semester computes Stage 1 & Stage 2 once for that semester
        let examsSemState = cache.schedule(
            snapshot: snapshot,
            examRevision: 1,
            now: now.addingMinutes(15),
            grades: grades,
            manualDeferredKeys: manualDeferred,
            dismissedAutoDeferredKeys: dismissedAutoDeferred,
            semesterId: "sem-3"
        )
        #expect(examsSemState == expectedSemesterFiltered)
        #expect(cache.rawComputeCount == 2)
        #expect(cache.stateComputeCount == 3)
    }

    @Test("ExamScheduleCacheBox invalidates on examRevision, deferral keys, grades, and start/end boundaries")
    @MainActor
    func invalidationStagesAndBoundaries() {
        let start = LocalDateTime(
            date: LocalDate(year: 2027, month: 1, day: 15),
            time: LocalTime(hour: 9, minute: 0)
        )
        let end = LocalDateTime(
            date: LocalDate(year: 2027, month: 1, day: 15),
            time: LocalTime(hour: 11, minute: 0)
        )
        let snapshot = AppSnapshot(
            events: [
                Event(
                    id: "ev-boundary",
                    title: "考试：操作系统",
                    start: start,
                    end: end,
                    kind: .EXAM,
                    updatedAt: 1
                )
            ]
        )
        let cache = ExamScheduleCacheBox()

        // 08:30 -> upcoming
        let beforeStart = LocalDateTime(
            date: LocalDate(year: 2027, month: 1, day: 15),
            time: LocalTime(hour: 8, minute: 30)
        )
        let stateBefore = cache.schedule(snapshot: snapshot, examRevision: 1, now: beforeStart)
        #expect(stateBefore.upcoming.first?.status == .upcoming)
        #expect(cache.rawComputeCount == 1)
        #expect(cache.stateComputeCount == 1)

        // 08:59 -> still before start boundary -> Stage 2 hit
        let justBeforeStart = LocalDateTime(
            date: LocalDate(year: 2027, month: 1, day: 15),
            time: LocalTime(hour: 8, minute: 59)
        )
        let stateJustBefore = cache.schedule(snapshot: snapshot, examRevision: 1, now: justBeforeStart)
        #expect(stateJustBefore.upcoming.first?.status == .upcoming)
        #expect(cache.rawComputeCount == 1)
        #expect(cache.stateComputeCount == 1)

        // 09:00 -> exact start boundary -> Stage 1 hit, Stage 2 recomputes (.inProgress)
        let stateAtStart = cache.schedule(snapshot: snapshot, examRevision: 1, now: start)
        #expect(stateAtStart.upcoming.first?.status == .inProgress)
        #expect(cache.rawComputeCount == 1)
        #expect(cache.stateComputeCount == 2)

        // 10:30 -> inside [09:00, 11:00) -> Stage 2 hit
        let midExam = LocalDateTime(
            date: LocalDate(year: 2027, month: 1, day: 15),
            time: LocalTime(hour: 10, minute: 30)
        )
        let stateMid = cache.schedule(snapshot: snapshot, examRevision: 1, now: midExam)
        #expect(stateMid.upcoming.first?.status == .inProgress)
        #expect(cache.rawComputeCount == 1)
        #expect(cache.stateComputeCount == 2)

        // 11:00 -> exact end boundary -> Stage 1 hit, Stage 2 recomputes (.finished)
        let stateAtEnd = cache.schedule(snapshot: snapshot, examRevision: 1, now: end)
        #expect(stateAtEnd.upcoming.isEmpty)
        #expect(stateAtEnd.finished.first?.status == .finished)
        #expect(cache.rawComputeCount == 1)
        #expect(cache.stateComputeCount == 3)

        // Backward clock jump before end boundary -> Stage 1 hit, Stage 2 recomputes (.inProgress)
        let stateBackInExam = cache.schedule(snapshot: snapshot, examRevision: 1, now: midExam)
        #expect(stateBackInExam.upcoming.first?.status == .inProgress)
        #expect(cache.rawComputeCount == 1)
        #expect(cache.stateComputeCount == 4)

        // Manual deferral key update -> Stage 1 hit, Stage 2 recomputes (.deferred)
        let stateManualDefer = cache.schedule(
            snapshot: snapshot,
            examRevision: 1,
            now: beforeStart,
            manualDeferredKeys: ["event:ev-boundary"]
        )
        #expect(stateManualDefer.deferred.count == 1)
        #expect(cache.rawComputeCount == 1)
        #expect(cache.stateComputeCount == 5)

        // Grade update marking course deferred -> Stage 1 hit, Stage 2 recomputes (.deferred)
        let deferredGrade = [
            JxfwGrade(
                term: "202601",
                code: "OS1",
                name: "操作系统",
                credit: 3.0,
                score: "0",
                gpa: 0.0,
                status: "缓考"
            )
        ]
        let stateGradeDefer = cache.schedule(
            snapshot: snapshot,
            examRevision: 1,
            now: beforeStart,
            grades: deferredGrade
        )
        #expect(stateGradeDefer.deferred.first?.deferredByGrade == true)
        #expect(cache.rawComputeCount == 1)
        #expect(cache.stateComputeCount == 6)

        // Dismissed auto-deferral key update -> Stage 1 hit, Stage 2 recomputes (.upcoming)
        let stateDismissed = cache.schedule(
            snapshot: snapshot,
            examRevision: 1,
            now: beforeStart,
            grades: deferredGrade,
            dismissedAutoDeferredKeys: ["event:ev-boundary"]
        )
        #expect(stateDismissed.upcoming.count == 1)
        #expect(stateDismissed.deferred.isEmpty)
        #expect(cache.rawComputeCount == 1)
        #expect(cache.stateComputeCount == 7)

        // examRevision increment -> Stage 1 & Stage 2 both recompute
        _ = cache.schedule(snapshot: snapshot, examRevision: 2, now: beforeStart)
        #expect(cache.rawComputeCount == 2)
        #expect(cache.stateComputeCount == 8)

        // clear() evicts both stages
        cache.clear()
        _ = cache.schedule(snapshot: snapshot, examRevision: 2, now: beforeStart)
        #expect(cache.rawComputeCount == 3)
        #expect(cache.stateComputeCount == 9)
    }

    @Test("ExamSchedule.hasExamRelevantChange ignores unrelated mutations and detects all exam-relevant edits")
    func examRelevantChangeDetection() {
        let base = makeMultiSemesterSnapshot(
            semesterCount: 2,
            examCoursesPerSemester: 2,
            examEventCount: 2,
            examTaskCount: 1
        )

        // Unrelated todo edit -> false
        var withExtraTodo = base
        withExtraTodo.tasks.append(GokeTask(id: "todo-unrelated", title: "取快递", updatedAt: 2))
        #expect(!ExamSchedule.hasExamRelevantChange(from: base, to: withExtraTodo))

        // Unrelated normal event edit -> false
        var withNormalEvent = base
        withNormalEvent.events.append(
            Event(
                id: "ev-normal",
                title: "班会",
                start: LocalDateTime(
                    date: LocalDate(year: 2027, month: 1, day: 12),
                    time: LocalTime(hour: 19, minute: 0)
                ),
                end: LocalDateTime(
                    date: LocalDate(year: 2027, month: 1, day: 12),
                    time: LocalTime(hour: 20, minute: 0)
                ),
                kind: .NORMAL,
                updatedAt: 2
            )
        )
        #expect(!ExamSchedule.hasExamRelevantChange(from: base, to: withNormalEvent))

        // Unrelated non-exam course edit -> false
        var withNormalCourse = base
        withNormalCourse.courses.append(
            Course(
                id: "reg-extra",
                semesterId: "sem-0",
                name: "选修课",
                dayOfWeek: 5,
                startPeriod: 7,
                endPeriod: 8,
                weeks: [1, 2, 3],
                updatedAt: 2,
                kind: .NORMAL
            )
        )
        #expect(!ExamSchedule.hasExamRelevantChange(from: base, to: withNormalCourse))

        // Unrelated task list edit -> false
        var withList = base
        withList.lists.append(TaskList(id: "list-1", name: "学习", updatedAt: 2))
        #expect(!ExamSchedule.hasExamRelevantChange(from: base, to: withList))

        // Semester change -> true
        var withSemester = base
        withSemester.semesters.append(
            Semester(
                id: "sem-new",
                name: "2027 Spring",
                week1Monday: LocalDate(year: 2027, month: 3, day: 1),
                totalWeeks: 18,
                updatedAt: 2
            )
        )
        #expect(ExamSchedule.hasExamRelevantChange(from: base, to: withSemester))

        // Exam course change -> true
        var withExamCourse = base
        withExamCourse.courses.append(
            Course(
                id: "exam-new",
                semesterId: "sem-0",
                name: "期末考试：编译原理",
                dayOfWeek: 2,
                startPeriod: 1,
                endPeriod: 2,
                weeks: [18],
                updatedAt: 2,
                kind: .EXAM
            )
        )
        #expect(ExamSchedule.hasExamRelevantChange(from: base, to: withExamCourse))

        // Course exception change -> true
        var withException = base
        withException.exceptions.append(
            CourseException(id: "exc-1", courseId: "exam-c-0-0", week: 17, type: .CANCEL, updatedAt: 2)
        )
        #expect(ExamSchedule.hasExamRelevantChange(from: base, to: withException))

        // Exam event change -> true
        var withExamEvent = base
        withExamEvent.events.append(
            Event(
                id: "ev-exam-new",
                title: "考试：数据库",
                start: LocalDateTime(
                    date: LocalDate(year: 2027, month: 1, day: 14),
                    time: LocalTime(hour: 9, minute: 0)
                ),
                end: LocalDateTime(
                    date: LocalDate(year: 2027, month: 1, day: 14),
                    time: LocalTime(hour: 11, minute: 0)
                ),
                kind: .EXAM,
                updatedAt: 2
            )
        )
        #expect(ExamSchedule.hasExamRelevantChange(from: base, to: withExamEvent))

        // Exam task change -> true
        var withExamTask = base
        withExamTask.tasks.append(
            GokeTask(
                id: "task-exam-new",
                title: "考试：软件工程",
                due: LocalDateTime(date: LocalDate(year: 2027, month: 1, day: 16), time: LocalTime(hour: 9, minute: 0)),
                dueHasTime: true,
                extra: ["kind": EventKind.EXAM.rawValue],
                updatedAt: 2
            )
        )
        #expect(ExamSchedule.hasExamRelevantChange(from: base, to: withExamTask))
    }

    @Test("pendingExamsForGradeCheck(finishedExams:) matches snapshot overload without re-running collectRaw")
    @MainActor
    func pendingExamsFinishedOverloadMatchesSnapshotOverload() {
        let now = LocalDateTime(
            date: LocalDate(year: 2027, month: 1, day: 25),
            time: LocalTime(hour: 10, minute: 0)
        )
        let snapshot = makeMultiSemesterSnapshot(semesterCount: 2, examCoursesPerSemester: 2)
        let grades = [
            JxfwGrade(term: "202601", code: "C0", name: "日程科目0", credit: 2.0, score: "90", gpa: 4.0)
        ]

        let expected = JxfwGradeCheck.pendingExamsForGradeCheck(
            snapshot: snapshot,
            now: now,
            grades: grades
        )

        let cache = ExamScheduleCacheBox()
        let schedule = cache.schedule(snapshot: snapshot, examRevision: 1, now: now, grades: grades)
        let fromFinished = JxfwGradeCheck.pendingExamsForGradeCheck(
            finishedExams: schedule.finished,
            now: now,
            grades: grades
        )
        #expect(fromFinished == expected)
        #expect(cache.rawComputeCount == 1)
        #expect(cache.stateComputeCount == 1)
    }

    @Test("Benchmark: repeated multi-semester reads with ExamScheduleCacheBox outperform uncached ExamSchedule.build")
    @MainActor
    func multiSemesterRepeatedReadsBenchmark() {
        let snapshot = makeMultiSemesterSnapshot(
            semesterCount: 8,
            examCoursesPerSemester: 12,
            examEventCount: 24,
            examTaskCount: 12
        )
        let now = LocalDateTime(
            date: LocalDate(year: 2027, month: 1, day: 10),
            time: LocalTime(hour: 8, minute: 0)
        )
        let iterations = 120
        let clock = ContinuousClock()

        var uncachedChecksum = 0
        let uncachedDuration = clock.measure {
            for idx in 0..<iterations {
                let tickNow = now.addingMinutes(idx % 30)
                let state = ExamSchedule.build(snapshot: snapshot, now: tickNow)
                uncachedChecksum &+= state.upcoming.count + state.finished.count + (state.nextExam?.key.count ?? 0)
            }
        }

        let cache = ExamScheduleCacheBox()
        var cachedChecksum = 0
        let cachedDuration = clock.measure {
            for idx in 0..<iterations {
                let tickNow = now.addingMinutes(idx % 30)
                let state = cache.schedule(snapshot: snapshot, examRevision: 1, now: tickNow)
                cachedChecksum &+= state.upcoming.count + state.finished.count + (state.nextExam?.key.count ?? 0)
            }
        }

        #expect(cachedChecksum == uncachedChecksum)
        #expect(cache.rawComputeCount == 1)
        #expect(cache.stateComputeCount == 1)
        #expect(cachedDuration < uncachedDuration)
    }

    @Test("Regression: TodayView, MeView, and ExamsView use shared container exam cache instead of ExamSchedule.build")
    func targetViewsDoNotBypassSharedExamScheduleCache() throws {
        let iosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // GokeCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // GokeCore
            .deletingLastPathComponent()  // ios

        let viewPaths = [
            "GokeApp/Sources/Features/Today/TodayView.swift",
            "GokeApp/Sources/Features/Me/MeView.swift",
            "GokeApp/Sources/Features/Campus/ExamsView.swift",
        ]

        for relativePath in viewPaths {
            let fileURL = iosRoot.appendingPathComponent(relativePath)
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            #expect(
                !source.contains("ExamSchedule.build("),
                "\(relativePath) must read from container.examSchedule instead of calling ExamSchedule.build directly"
            )
            #expect(
                source.contains("container.examSchedule("),
                "\(relativePath) must use container.examSchedule"
            )
        }

        let examsViewURL = iosRoot.appendingPathComponent("GokeApp/Sources/Features/Campus/ExamsView.swift")
        let examsViewSource = try String(contentsOf: examsViewURL, encoding: .utf8)
        #expect(
            examsViewSource.contains("pendingExamsForGradeCheck(\n                finishedExams:")
                || examsViewSource.contains("finishedExams: finishedExams"),
            "ExamsView must compute pendingGradeExamKeys from prebuilt finished exams"
        )
    }
}
