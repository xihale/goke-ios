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
}
