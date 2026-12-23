import Foundation
import Testing
@testable import GokeCore
@testable import GokeCoreModel

@Suite("CourseOccurrenceIndex & Bounded Expansion")
struct CourseOccurrenceIndexTests {
    private let sem = Semester(
        id: "sem1",
        name: "2026秋",
        week1Monday: LocalDate(year: 2026, month: 8, day: 31),
        totalWeeks: 20
    )
    private let otherSem = Semester(
        id: "sem2",
        name: "2027春",
        week1Monday: LocalDate(year: 2027, month: 3, day: 1),
        totalWeeks: 20
    )

    private func measureExpansions(_ body: () -> Void) -> Int {
        let counter = CourseExpander.ExpansionCounter()
        CourseExpander.$testExpansionCounter.withValue(counter) {
            body()
        }
        return counter.count
    }

    @Test(
        "CourseOccurrenceIndex matches uncached CourseExpander for regular, multi-slot, cancelled, rescheduled, custom-time and exam-promoted courses"
    )
    func indexParityWithUncachedCourseExpander() {
        let mon = Course(
            id: "c-mon",
            semesterId: sem.id,
            name: "高等数学",
            room: "教1-101",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: Set(1...16)
        )
        let wed = Course(
            id: "c-wed",
            semesterId: sem.id,
            name: " 高等数学 ",
            room: "教1-202",
            dayOfWeek: 3,
            startPeriod: 3,
            endPeriod: 4,
            weeks: Set(1...16)
        )
        let examSameName = Course(
            id: "c-exam",
            semesterId: sem.id,
            name: "高等数学",
            room: "",
            dayOfWeek: 3,
            startPeriod: 3,
            endPeriod: 4,
            weeks: [8],
            kind: .EXAM
        )
        let customClock = Course(
            id: "c-custom",
            semesterId: sem.id,
            name: "实验课",
            room: "实验楼-401",
            dayOfWeek: 5,
            startPeriod: 5,
            endPeriod: 6,
            weeks: [1, 2, 3, 4],
            startTime: "14:15",
            endTime: "16:45"
        )
        let deletedCourse = Course(
            id: "c-del",
            semesterId: sem.id,
            name: "高等数学",
            dayOfWeek: 2,
            startPeriod: 1,
            endPeriod: 2,
            weeks: Set(1...16),
            deletedAt: 100
        )
        let otherSemCourse = Course(
            id: "c-other",
            semesterId: otherSem.id,
            name: "高等数学",
            dayOfWeek: 2,
            startPeriod: 1,
            endPeriod: 2,
            weeks: Set(1...16)
        )

        let exceptions = [
            CourseException(id: "ex-cancel", courseId: mon.id, week: 2, type: .CANCEL),
            CourseException(
                id: "ex-move-in",
                courseId: wed.id,
                week: 5,
                type: .RESCHEDULE,
                newWeek: 2,
                newDayOfWeek: 4,
                newStartPeriod: 7,
                newEndPeriod: 8,
                newRoom: "教3-301"
            ),
            CourseException(
                id: "ex-move-out",
                courseId: customClock.id,
                week: 4,
                type: .RESCHEDULE,
                newWeek: 21,
                newDayOfWeek: 1,
                newRoom: "补课室"
            ),
            CourseException(id: "ex-deleted", courseId: mon.id, week: 3, type: .CANCEL, deletedAt: 200),
        ]

        let courses = [mon, wed, examSameName, customClock, deletedCourse, otherSemCourse]
        let index = CourseOccurrenceIndex(semester: sem, courses: courses, exceptions: exceptions)

        for c in courses {
            for w in [1, 2, 3, 4, 5, 8, 16, 20] {
                let expected = CourseExpander.occurrence(
                    semester: sem,
                    courses: courses,
                    exceptions: exceptions,
                    courseId: c.id,
                    originalWeek: w
                )
                let actual = index.occurrence(courseId: c.id, originalWeek: w)
                #expect(actual == expected)
            }
        }

        let timestamps = [
            LocalDateTime(year: 2026, month: 8, day: 30, hour: 12, minute: 0),
            LocalDateTime(year: 2026, month: 9, day: 1, hour: 10, minute: 0),
            LocalDateTime(year: 2026, month: 9, day: 7, hour: 8, minute: 0),
            LocalDateTime(year: 2026, month: 9, day: 10, hour: 8, minute: 0),
            LocalDateTime(year: 2026, month: 10, day: 21, hour: 9, minute: 0),
            LocalDateTime(year: 2026, month: 9, day: 18, hour: 15, minute: 0),
            LocalDateTime(year: 2026, month: 9, day: 25, hour: 17, minute: 0),
            LocalDateTime(year: 2027, month: 2, day: 1, hour: 0, minute: 0),
        ]

        for cid in [mon.id, wed.id, examSameName.id, customClock.id, deletedCourse.id, otherSemCourse.id, "missing"] {
            for ts in timestamps {
                let expected = CourseExpander.nextOccurrence(
                    semester: sem,
                    courses: courses,
                    exceptions: exceptions,
                    courseId: cid,
                    after: ts
                )
                let actual = index.nextOccurrence(courseId: cid, after: ts)
                #expect(actual == expected)
            }
        }

        // Exam promotion inherits room from suppressed regular occurrence
        let examOcc = index.nextOccurrence(
            courseId: mon.id,
            after: LocalDateTime(year: 2026, month: 10, day: 21, hour: 9, minute: 0)
        )
        #expect(examOcc?.course.id == examSameName.id)
        #expect(examOcc?.room == "教1-202")

        // Out-of-semester rescheduled session is returned by occurrence() but excluded by nextOccurrence()
        #expect(index.occurrence(courseId: customClock.id, originalWeek: 4) != nil)
        #expect(
            index.nextOccurrence(
                courseId: customClock.id,
                after: LocalDateTime(year: 2026, month: 9, day: 25, hour: 17, minute: 0)
            ) == nil
        )
    }

    @Test("Bounded expansion count for 40 courses and 40 linked tasks in one scheduling pass")
    func boundedExpansionCount() {
        let weeks = Set(1...16)
        let courses = (0..<40).map { i in
            let dow = (i % 5) + 1
            let sp = ((i / 5) % 4) * 2 + 1
            return Course(
                id: "c-\(i)",
                semesterId: sem.id,
                name: "Course \(i % 20)",
                room: "R-\(i)",
                dayOfWeek: dow,
                startPeriod: sp,
                endPeriod: sp + 1,
                weeks: weeks
            )
        }
        let tasks = (0..<40).map { i in
            GokeTask(
                id: "t-\(i)",
                title: "HW \(i)",
                courseId: "c-\(i)",
                dueBeforeNextClass: true,
                sortOrder: i
            )
        }
        let snap = AppSnapshot(semesters: [sem], courses: courses, tasks: tasks)
        let from = LocalDate(year: 2026, month: 9, day: 7)
        let to = from.addingDays(7)
        let now = LocalDateTime(year: 2026, month: 9, day: 7, hour: 8, minute: 0)

        // 1. Single indexed pass
        let indexedExpansions = measureExpansions {
            let index = CourseOccurrenceIndex(semester: sem, courses: courses, exceptions: [])
            let dues = tasks.map { TaskLogic.effectiveDue(task: $0, index: index, now: now) }
            #expect(dues.allSatisfy { $0 != nil })
            let grouped = TaskLogic.tasksByOccurrence(tasks, index: index, now: now)
            #expect(!grouped.isEmpty)
            let sampleOcc = index.nextOccurrence(courseId: "c-0", after: now)!
            let rel = TaskLogic.forOccurrence(tasks, index: index, occurrence: sampleOcc, now: now)
            #expect(!rel.isEmpty)
        }
        #expect(indexedExpansions == 40 * 16)

        // 2. Unindexed TaskLogic.forOccurrence still builds at most 1 index per call
        let sampleOcc = CourseExpander.nextOccurrence(
            semester: sem,
            courses: courses,
            exceptions: [],
            courseId: "c-0",
            after: now
        )!
        let forOccExpansions = measureExpansions {
            let rel = TaskLogic.forOccurrence(
                tasks,
                semester: sem,
                courses: courses,
                exceptions: [],
                occurrence: sampleOcc,
                now: now
            )
            #expect(!rel.isEmpty)
        }
        #expect(forOccExpansions == 40 * 16)

        // 3. TaskLogic.filter builds at most 1 index per call
        let filterExpansions = measureExpansions {
            let filtered = TaskLogic.filter(
                tasks,
                smartList: .TODAY,
                semester: sem,
                courses: courses,
                exceptions: [],
                now: now
            )
            #expect(!filtered.isEmpty)
        }
        #expect(filterExpansions == 40 * 16)

        // 4. AgendaEngine.range expands clamped [from, to] + at most 1 full-semester index
        let agendaExpansions = measureExpansions {
            let range = AgendaEngine.range(snapshot: snap, from: from, to: to, includeDoneTasks: false)
            #expect(!range.isEmpty)
        }
        #expect(agendaExpansions <= 40 * 16 + 40 * 2)
    }

    private func makeBenchmarkFixture() -> (courses: [Course], tasks: [GokeTask], now: LocalDateTime) {
        let weeks = Set(1...16)
        let courses = (0..<40).map { i in
            let dow = (i % 5) + 1
            let sp = ((i / 5) % 4) * 2 + 1
            return Course(
                id: "c-\(i)",
                semesterId: sem.id,
                name: "Course \(i % 20)",
                room: "R-\(i)",
                dayOfWeek: dow,
                startPeriod: sp,
                endPeriod: sp + 1,
                weeks: weeks
            )
        }
        let now = LocalDateTime(year: 2026, month: 9, day: 14, hour: 7, minute: 30)
        let tasks = (0..<100).map { i in
            let courseId = "c-\(i % 40)"
            let hasExplicitWeek = (i % 3 == 0)
            let courseWeek: Int? = hasExplicitWeek ? ((i % 2 == 0) ? 1 : 3) : nil
            let dueBeforeNext = (i % 5 != 0)
            let fallbackDue: LocalDateTime? =
                (i % 4 == 0 && i != 40) ? LocalDateTime(year: 2026, month: 9, day: 10, hour: 18, minute: 0) : nil
            return GokeTask(
                id: "t-\(i)",
                title: "Task \(i)",
                note: (i % 2 == 0) ? "quiz prep" : "reading",
                priority: i % 4,
                due: fallbackDue,
                dueHasTime: fallbackDue != nil,
                sortOrder: 100 - i
            ).withCourseLink(
                courseId: courseId,
                courseWeek: courseWeek,
                dueBeforeNextClass: dueBeforeNext
            )
        }
        return (courses, tasks, now)
    }

    @Test(
        "CourseQuickPreviewSheet indexed binding search and occurrenceTodos match unindexed results with O(C*W) expansions"
    )
    func courseQuickPreviewIndexedParityAndBounds() {
        let (courses, tasks, now) = makeBenchmarkFixture()
        let targetOcc = CourseExpander.nextOccurrence(
            semester: sem,
            courses: courses,
            exceptions: [],
            courseId: "c-0",
            after: now
        )!

        // Indexed pass (single CourseOccurrenceIndex shared by bindableTasks and occurrenceTodos)
        var indexedBindable: [GokeTask] = []
        var indexedBoundIds: Set<String> = []
        var indexedOccurrenceTodos: [GokeTask] = []
        let indexedExpansions = measureExpansions {
            let index = CourseOccurrenceIndex(semester: sem, courses: courses, exceptions: [])
            let all = TaskLogic.topLevel(tasks).filter { !$0.done && $0.source != .PARCEL }
            var boundIds: Set<String> = []
            boundIds.reserveCapacity(all.count)
            for task in all
            where TaskLogic.matchesOccurrence(task: task, occurrence: targetOcc, index: index, now: now) {
                boundIds.insert(task.id)
            }
            indexedBoundIds = boundIds
            indexedBindable = all.sorted { lhs, rhs in
                let lBound = boundIds.contains(lhs.id)
                let rBound = boundIds.contains(rhs.id)
                if lBound != rBound { return lBound }
                return lhs.sortOrder < rhs.sortOrder
            }
            indexedOccurrenceTodos = TaskLogic.forOccurrence(
                tasks,
                index: index,
                occurrence: targetOcc,
                now: now,
                includeDone: false
            )
            .sorted { lhs, rhs in
                if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
                return lhs.sortOrder < rhs.sortOrder
            }
        }

        // Unindexed baseline (matchesOccurrence inside sorted comparator + per-row check)
        var baselineBindable: [GokeTask] = []
        var baselineBoundIds: Set<String> = []
        var baselineOccurrenceTodos: [GokeTask] = []
        let unindexedExpansions = measureExpansions {
            let all = TaskLogic.topLevel(tasks).filter { !$0.done && $0.source != .PARCEL }
            baselineBindable = all.sorted { lhs, rhs in
                let lBound = TaskLogic.matchesOccurrence(
                    task: lhs,
                    occurrence: targetOcc,
                    semester: sem,
                    courses: courses,
                    exceptions: [],
                    now: now
                )
                let rBound = TaskLogic.matchesOccurrence(
                    task: rhs,
                    occurrence: targetOcc,
                    semester: sem,
                    courses: courses,
                    exceptions: [],
                    now: now
                )
                if lBound != rBound { return lBound }
                return lhs.sortOrder < rhs.sortOrder
            }
            baselineBoundIds = Set(
                baselineBindable.filter {
                    TaskLogic.matchesOccurrence(
                        task: $0,
                        occurrence: targetOcc,
                        semester: sem,
                        courses: courses,
                        exceptions: [],
                        now: now
                    )
                }.map(\.id)
            )
            baselineOccurrenceTodos = TaskLogic.forOccurrence(
                tasks,
                semester: sem,
                courses: courses,
                exceptions: [],
                occurrence: targetOcc,
                now: now,
                includeDone: false
            )
            .sorted { lhs, rhs in
                if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
                return lhs.sortOrder < rhs.sortOrder
            }
        }

        #expect(indexedBindable.map(\.id) == baselineBindable.map(\.id))
        #expect(indexedBoundIds == baselineBoundIds)
        #expect(indexedOccurrenceTodos.map(\.id) == baselineOccurrenceTodos.map(\.id))
        #expect(!indexedBoundIds.isEmpty)
        #expect(indexedExpansions == 40 * 16)
        #expect(unindexedExpansions > indexedExpansions * 5)
    }

    @Test("ReminderScheduler lazy single-index effectiveDue matches unindexed results with O(C*W) or zero expansions")
    func reminderSchedulerLazyIndexParityAndBounds() {
        let (courses, tasks, now) = makeBenchmarkFixture()

        // Indexed lazy pass
        var indexedDues: [String: LocalDateTime] = [:]
        let indexedExpansions = measureExpansions {
            var courseIndex: CourseOccurrenceIndex?
            for task in TaskLogic.topLevel(tasks) where !task.done && !task.dropped {
                let effDue: LocalDateTime?
                if task.dueBeforeNextClass, task.courseId != nil {
                    let idx: CourseOccurrenceIndex
                    if let existing = courseIndex {
                        idx = existing
                    } else {
                        let built = CourseOccurrenceIndex(semester: sem, courses: courses, exceptions: [])
                        courseIndex = built
                        idx = built
                    }
                    effDue = TaskLogic.effectiveDue(task: task, index: idx, now: now)
                } else {
                    effDue = task.due
                }
                if let effDue {
                    indexedDues[task.id] = effDue
                }
            }
        }

        // Unindexed baseline
        var baselineDues: [String: LocalDateTime] = [:]
        let unindexedExpansions = measureExpansions {
            for task in TaskLogic.topLevel(tasks) where !task.done && !task.dropped {
                if let effDue = TaskLogic.effectiveDue(
                    task: task,
                    semester: sem,
                    courses: courses,
                    exceptions: [],
                    now: now
                ) {
                    baselineDues[task.id] = effDue
                }
            }
        }

        #expect(indexedDues == baselineDues)
        #expect(!indexedDues.isEmpty)
        #expect(indexedExpansions == 40 * 16)
        #expect(unindexedExpansions > indexedExpansions * 2)

        // Lazy initialization performs zero expansions when no active task needs course due resolution
        let plainTasks = tasks.map { task in
            task.withCourseLink(
                courseId: task.courseId,
                courseWeek: task.courseWeek,
                dueBeforeNextClass: false
            )
        }
        let zeroExpansions = measureExpansions {
            var courseIndex: CourseOccurrenceIndex?
            for task in TaskLogic.topLevel(plainTasks) where !task.done && !task.dropped {
                let effDue: LocalDateTime?
                if task.dueBeforeNextClass, task.courseId != nil {
                    let idx = courseIndex ?? CourseOccurrenceIndex(semester: sem, courses: courses, exceptions: [])
                    courseIndex = idx
                    effDue = TaskLogic.effectiveDue(task: task, index: idx, now: now)
                } else {
                    effDue = task.due
                }
                #expect(effDue == task.due)
            }
        }
        #expect(zeroExpansions == 0)
    }

    @Test(
        "MorningTidySheet single-index overdue timeline and row due lookup match unindexed results with O(C*W) expansions"
    )
    func morningTidyIndexedParityAndBounds() {
        let (courses, tasks, now) = makeBenchmarkFixture()

        // Indexed pass: single CourseOccurrenceIndex -> effectiveDueByTaskId -> timeline + row lookup
        var indexedOverdue: [GokeTask] = []
        var indexedRowDues: [LocalDateTime?] = []
        let indexedExpansions = measureExpansions {
            let topLevelTasks = TaskLogic.topLevel(tasks)
            let courseIndex = CourseOccurrenceIndex(semester: sem, courses: courses, exceptions: [])
            var effectiveDueByTaskId: [String: LocalDateTime] = [:]
            effectiveDueByTaskId.reserveCapacity(topLevelTasks.count)
            for task in topLevelTasks {
                if let due = TaskLogic.effectiveDue(task: task, index: courseIndex, now: now) {
                    effectiveDueByTaskId[task.id] = due
                }
            }
            let sections = TaskLogic.timeline(tasks, now: now) { effectiveDueByTaskId[$0.id] }
            indexedOverdue = sections.first(where: { $0.bucket == .OVERDUE })?.tasks ?? []
            indexedRowDues = indexedOverdue.map { effectiveDueByTaskId[$0.id] }
        }

        // Unindexed baseline: unindexed effectiveDue inside timeline + unindexed effectiveDue per row
        var baselineOverdue: [GokeTask] = []
        var baselineRowDues: [LocalDateTime?] = []
        let unindexedExpansions = measureExpansions {
            let sections = TaskLogic.timeline(tasks, now: now) { task in
                TaskLogic.effectiveDue(
                    task: task,
                    semester: sem,
                    courses: courses,
                    exceptions: [],
                    now: now
                )
            }
            baselineOverdue = sections.first(where: { $0.bucket == .OVERDUE })?.tasks ?? []
            baselineRowDues = baselineOverdue.map { task in
                TaskLogic.effectiveDue(
                    task: task,
                    semester: sem,
                    courses: courses,
                    exceptions: [],
                    now: now
                )
            }
        }

        #expect(indexedOverdue.map(\.id) == baselineOverdue.map(\.id))
        #expect(indexedRowDues == baselineRowDues)
        #expect(!indexedOverdue.isEmpty)
        #expect(indexedExpansions == 40 * 16)
        #expect(unindexedExpansions > indexedExpansions * 2)
    }

    @Test("Benchmark: 40 courses x 16 weeks x 100 course-linked tasks before-and-after indexed lookups")
    func benchmarkHotLoopsBeforeAndAfter() {
        let (courses, tasks, now) = makeBenchmarkFixture()
        let targetOcc = CourseExpander.nextOccurrence(
            semester: sem,
            courses: courses,
            exceptions: [],
            courseId: "c-0",
            after: now
        )!
        let clock = ContinuousClock()
        let bindIterations = 2
        let loopIterations = 5

        var bindUnindexedExpansions = 0
        let bindUnindexedTime = clock.measure {
            for _ in 0..<bindIterations {
                bindUnindexedExpansions = measureExpansions {
                    let all = TaskLogic.topLevel(tasks).filter { !$0.done && $0.source != .PARCEL }
                    let sorted = all.sorted { lhs, rhs in
                        let lBound = TaskLogic.matchesOccurrence(
                            task: lhs,
                            occurrence: targetOcc,
                            semester: sem,
                            courses: courses,
                            exceptions: [],
                            now: now
                        )
                        let rBound = TaskLogic.matchesOccurrence(
                            task: rhs,
                            occurrence: targetOcc,
                            semester: sem,
                            courses: courses,
                            exceptions: [],
                            now: now
                        )
                        if lBound != rBound { return lBound }
                        return lhs.sortOrder < rhs.sortOrder
                    }
                    _ = sorted.filter {
                        TaskLogic.matchesOccurrence(
                            task: $0,
                            occurrence: targetOcc,
                            semester: sem,
                            courses: courses,
                            exceptions: [],
                            now: now
                        )
                    }
                }
            }
        }

        var bindIndexedExpansions = 0
        let bindIndexedTime = clock.measure {
            for _ in 0..<bindIterations {
                bindIndexedExpansions = measureExpansions {
                    let index = CourseOccurrenceIndex(semester: sem, courses: courses, exceptions: [])
                    let all = TaskLogic.topLevel(tasks).filter { !$0.done && $0.source != .PARCEL }
                    var boundIds: Set<String> = []
                    boundIds.reserveCapacity(all.count)
                    for task in all
                    where TaskLogic.matchesOccurrence(task: task, occurrence: targetOcc, index: index, now: now) {
                        boundIds.insert(task.id)
                    }
                    let sorted = all.sorted { lhs, rhs in
                        let lBound = boundIds.contains(lhs.id)
                        let rBound = boundIds.contains(rhs.id)
                        if lBound != rBound { return lBound }
                        return lhs.sortOrder < rhs.sortOrder
                    }
                    _ = sorted.filter { boundIds.contains($0.id) }
                }
            }
        }

        var reminderUnindexedExpansions = 0
        let reminderUnindexedTime = clock.measure {
            for _ in 0..<loopIterations {
                reminderUnindexedExpansions = measureExpansions {
                    for task in TaskLogic.topLevel(tasks) where !task.done && !task.dropped {
                        _ = TaskLogic.effectiveDue(
                            task: task,
                            semester: sem,
                            courses: courses,
                            exceptions: [],
                            now: now
                        )
                    }
                }
            }
        }

        var reminderIndexedExpansions = 0
        let reminderIndexedTime = clock.measure {
            for _ in 0..<loopIterations {
                reminderIndexedExpansions = measureExpansions {
                    var courseIndex: CourseOccurrenceIndex?
                    for task in TaskLogic.topLevel(tasks) where !task.done && !task.dropped {
                        if task.dueBeforeNextClass, task.courseId != nil {
                            let idx =
                                courseIndex ?? CourseOccurrenceIndex(semester: sem, courses: courses, exceptions: [])
                            courseIndex = idx
                            _ = TaskLogic.effectiveDue(task: task, index: idx, now: now)
                        }
                    }
                }
            }
        }

        var tidyUnindexedExpansions = 0
        let tidyUnindexedTime = clock.measure {
            for _ in 0..<loopIterations {
                tidyUnindexedExpansions = measureExpansions {
                    let sections = TaskLogic.timeline(tasks, now: now) { task in
                        TaskLogic.effectiveDue(
                            task: task,
                            semester: sem,
                            courses: courses,
                            exceptions: [],
                            now: now
                        )
                    }
                    let overdue = sections.first(where: { $0.bucket == .OVERDUE })?.tasks ?? []
                    for task in overdue {
                        _ = TaskLogic.effectiveDue(
                            task: task,
                            semester: sem,
                            courses: courses,
                            exceptions: [],
                            now: now
                        )
                    }
                }
            }
        }

        var tidyIndexedExpansions = 0
        let tidyIndexedTime = clock.measure {
            for _ in 0..<loopIterations {
                tidyIndexedExpansions = measureExpansions {
                    let topLevel = TaskLogic.topLevel(tasks)
                    let courseIndex = CourseOccurrenceIndex(semester: sem, courses: courses, exceptions: [])
                    var effectiveDueByTaskId: [String: LocalDateTime] = [:]
                    effectiveDueByTaskId.reserveCapacity(topLevel.count)
                    for task in topLevel {
                        if let due = TaskLogic.effectiveDue(task: task, index: courseIndex, now: now) {
                            effectiveDueByTaskId[task.id] = due
                        }
                    }
                    let sections = TaskLogic.timeline(tasks, now: now) { effectiveDueByTaskId[$0.id] }
                    let overdue = sections.first(where: { $0.bucket == .OVERDUE })?.tasks ?? []
                    for task in overdue {
                        _ = effectiveDueByTaskId[task.id]
                    }
                }
            }
        }

        print(
            """
            [Benchmark 40 courses x 16 weeks x 100 course-linked tasks]
              CourseQuickPreviewSheet (\(bindIterations)x): unindexed=\(bindUnindexedTime) (\(bindUnindexedExpansions) exp/pass) vs indexed=\(bindIndexedTime) (\(bindIndexedExpansions) exp/pass)
              ReminderScheduler (\(loopIterations)x):       unindexed=\(reminderUnindexedTime) (\(reminderUnindexedExpansions) exp/pass) vs indexed=\(reminderIndexedTime) (\(reminderIndexedExpansions) exp/pass)
              MorningTidySheet (\(loopIterations)x):        unindexed=\(tidyUnindexedTime) (\(tidyUnindexedExpansions) exp/pass) vs indexed=\(tidyIndexedTime) (\(tidyIndexedExpansions) exp/pass)
            """
        )

        #expect(bindIndexedExpansions == 40 * 16)
        #expect(reminderIndexedExpansions == 40 * 16)
        #expect(tidyIndexedExpansions == 40 * 16)
        #expect(bindIndexedTime < bindUnindexedTime)
        #expect(reminderIndexedTime < reminderUnindexedTime)
        #expect(tidyIndexedTime < tidyUnindexedTime)
    }
}
