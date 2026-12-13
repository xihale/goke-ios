import Foundation
import Testing
@testable import GokeCoreModel

@Suite("TimetableDiff slotKey Deduplication")
struct TimetableDiffSlotDedupTests {
    private func makeSemester() -> Semester {
        Semester(
            id: "sem-1",
            name: "2026春",
            week1Monday: LocalDate(year: 2026, month: 3, day: 2),
            totalWeeks: 16,
            periods: GdutPeriods.default,
            updatedAt: 1
        )
    }

    @Test("In-place room or name edit renders single MODIFIED cell without REMOVED duplicate")
    func inPlaceEditDeduplicatesRemovedCell() {
        let sem = makeSemester()
        let beforeCourse = Course(
            id: "c1",
            semesterId: sem.id,
            name: "数据结构",
            teacher: "李老师",
            room: "教3-101",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1, 2],
            updatedAt: 1
        )
        var afterCourse = beforeCourse
        afterCourse.room = "教3-202"
        afterCourse.name = "数据结构与算法"

        let before = AppSnapshot(semesters: [sem], courses: [beforeCourse])
        let after = AppSnapshot(semesters: [sem], courses: [afterCourse])

        let cells = TimetableDiff.week(before: before, after: after, week: 1)
        #expect(cells.count == 1)
        #expect(cells.first?.kind == .modified)
        #expect(cells.first?.occ.room == "教3-202")
    }

    @Test("Moving course to another period emits both REMOVED and MODIFIED cells")
    func movedSlotKeepsRemovedAndModified() {
        let sem = makeSemester()
        let beforeCourse = Course(
            id: "c1",
            semesterId: sem.id,
            name: "操作系统",
            teacher: "王老师",
            room: "教1-301",
            dayOfWeek: 2,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1],
            updatedAt: 1
        )
        var afterCourse = beforeCourse
        afterCourse.startPeriod = 3
        afterCourse.endPeriod = 4

        let before = AppSnapshot(semesters: [sem], courses: [beforeCourse])
        let after = AppSnapshot(semesters: [sem], courses: [afterCourse])

        let cells = TimetableDiff.week(before: before, after: after, week: 1)
        #expect(cells.count == 2)
        #expect(cells.contains { $0.kind == .removed && $0.occ.startPeriod == 1 })
        #expect(cells.contains { $0.kind == .modified && $0.occ.startPeriod == 3 })
    }

    @Test("fromChangeSet tolerates duplicate course IDs in before snapshot without trapping")
    func fromChangeSetToleratesDuplicateCourseIds() {
        let sem = makeSemester()
        let older = Course(
            id: "dup-c1",
            semesterId: sem.id,
            name: "旧名称",
            room: "A101",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1],
            updatedAt: 1
        )
        let newer = Course(
            id: "dup-c1",
            semesterId: sem.id,
            name: "新名称",
            room: "B202",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1],
            updatedAt: 2
        )
        let ex = CourseException(id: "ex-1", courseId: "dup-c1", week: 1, type: .CANCEL, updatedAt: 3)
        let before = AppSnapshot(semesters: [sem], courses: [older, newer])
        let changeSet = ChangeSet(id: "cs-dup", changes: [.add(after: .courseException(ex))])

        let report = TimetableDiff.fromChangeSet(before: before, changeSet: changeSet)
        #expect(report.entries.count == 1)
        #expect(report.entries.first?.courseName == "新名称")
    }
}
