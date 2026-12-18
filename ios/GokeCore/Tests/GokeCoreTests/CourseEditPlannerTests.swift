import Foundation
import GokeCore
import GokeCoreModel
import Testing

@Suite("CourseEditPlanner & CourseNotes Split/Merge")
struct CourseEditPlannerTests {
    private let sem = Semester(
        id: "sem1",
        name: "2026秋",
        week1Monday: LocalDate(year: 2026, month: 8, day: 31)
    )

    private func makeSeqIds(prefix: String = "gen") -> () -> String {
        var n = 0
        return {
            n += 1
            return "\(prefix)-\(n)"
        }
    }

    private func baseCourse(
        id: String = "c1",
        name: String = "高等数学",
        teacher: String = "张三",
        room: String = "教1-101",
        dow: Int = 2,
        sp: Int = 3,
        ep: Int = 4,
        weeks: Set<Int> = Set(1...16),
        note: String = "",
        source: Source = .IMPORT
    ) -> Course {
        Course(
            id: id,
            semesterId: sem.id,
            name: name,
            teacher: teacher,
            room: room,
            dayOfWeek: dow,
            startPeriod: sp,
            endPeriod: ep,
            weeks: weeks,
            colorIndex: 1,
            note: note,
            source: source
        )
    }

    private func patchOf(
        _ c: Course,
        name: String? = nil,
        teacher: String? = nil,
        room: String? = nil,
        dow: Int? = nil,
        sp: Int? = nil,
        ep: Int? = nil,
        colorIndex: Int? = nil,
        kind: EventKind? = nil,
        note: String? = nil,
        syncOther: Bool = false
    ) -> SingleCoursePatch {
        SingleCoursePatch(
            name: name ?? c.name,
            teacher: teacher ?? c.teacher,
            room: room ?? c.room,
            dayOfWeek: dow ?? c.dayOfWeek,
            startPeriod: sp ?? c.startPeriod,
            endPeriod: ep ?? c.endPeriod,
            colorIndex: colorIndex ?? c.colorIndex,
            kind: kind ?? c.kind,
            remindMinutesList: c.effectiveRemindMinutes,
            suppressReminder: c.effectiveRemindMinutes.isEmpty && c.remindMinutes == 0,
            remindPersistent: c.remindPersistent,
            note: note ?? c.note,
            startTime: c.startTime,
            endTime: c.endTime,
            syncNameColorToOtherSlots: syncOther
        )
    }

    @Test("Editing this week splits course, splits week-scoped note, and migrates pinned task")
    func editThisWeekSplitsCourseAndMigratesTaskAndNote() throws {
        let math = baseCourse(note: "第1-7周：微积分\n第8周：随堂讨论\n第9-16周：级数")
        let hw8 = GokeTask(id: "t8", title: "第8周作业").withCourseLink(courseId: math.id, courseWeek: 8)
        let hw9 = GokeTask(id: "t9", title: "第9周作业").withCourseLink(courseId: math.id, courseWeek: 9)
        let snap = AppSnapshot(semesters: [sem], courses: [math], tasks: [hw8, hw9])

        let changes = CourseEditPlanner.planSave(
            snapshot: snap,
            targetId: math.id,
            focusWeek: 8,
            scope: .thisWeek,
            patch: patchOf(math, room: "教2-202", note: "带实验报告"),
            idGenerator: makeSeqIds(prefix: "split")
        )
        let after = snap.applying(ChangeSet(id: "cs1", changes: changes), at: 1000)

        let live = after.courses.filter { $0.deletedAt == nil }
        #expect(live.count == 2)
        let main = try #require(live.first(where: { $0.id == math.id }))
        let specialized = try #require(live.first(where: { $0.id == "split-1" }))

        #expect(main.weeks == Set(1...16).subtracting([8]))
        #expect(main.userModified)
        #expect(main.note == "第1-7周：微积分\n第9-16周：级数")

        #expect(specialized.weeks == [8])
        #expect(specialized.room == "教2-202")
        #expect(specialized.note == "带实验报告")
        #expect(specialized.userModified)

        let t8 = try #require(after.tasks.first(where: { $0.id == "t8" }))
        let t9 = try #require(after.tasks.first(where: { $0.id == "t9" }))
        #expect(t8.courseId == "split-1")
        #expect(t8.courseWeek == 8)
        #expect(t9.courseId == math.id)
    }

    @Test("Editing split course back to original attributes auto-coalesces and preserves IMPORT id")
    func editingSplitCourseBackToSameAttributesAutoMergesAndPreservesImportId() throws {
        let math = baseCourse(weeks: Set(1...16))
        let hw8 = GokeTask(id: "t8", title: "作业").withCourseLink(courseId: math.id, courseWeek: 8)
        let snap0 = AppSnapshot(semesters: [sem], courses: [math], tasks: [hw8])

        let c1 = CourseEditPlanner.planSave(
            snapshot: snap0,
            targetId: math.id,
            focusWeek: 8,
            scope: .thisWeek,
            patch: patchOf(math, room: "教2-202"),
            idGenerator: makeSeqIds(prefix: "split")
        )
        let snap1 = snap0.applying(ChangeSet(id: "cs1", changes: c1), at: 1000)
        #expect(snap1.courses.filter { $0.deletedAt == nil }.count == 2)

        let specialized = try #require(snap1.courses.first(where: { $0.deletedAt == nil && $0.id == "split-1" }))
        let c2 = CourseEditPlanner.planSave(
            snapshot: snap1,
            targetId: specialized.id,
            focusWeek: 8,
            scope: .thisWeek,
            patch: patchOf(specialized, room: "教1-101"),
            idGenerator: makeSeqIds(prefix: "split2")
        )
        let snap2 = snap1.applying(ChangeSet(id: "cs2", changes: c2), at: 2000)

        let live = snap2.courses.filter { $0.deletedAt == nil }
        #expect(live.count == 1)
        let merged = try #require(live.first)
        #expect(merged.id == math.id)
        #expect(merged.weeks == Set(1...16))
        #expect(snap2.tasks.first(where: { $0.id == "t8" })?.courseId == math.id)
    }

    @Test("Editing thisAndFollowing and allSimilar merges cleanly across prior splits")
    func editThisAndFollowingAndAllSimilarMergeAcrossPriorSplits() throws {
        let seg1 = baseCourse(id: "c1", room: "教1-101", weeks: Set(1...7))
        let seg2 = baseCourse(id: "c2", room: "教2-202", weeks: [8], source: .MANUAL)
        let seg3 = baseCourse(id: "c3", room: "教1-101", weeks: Set(9...16), source: .MANUAL)
        let snap = AppSnapshot(semesters: [sem], courses: [seg1, seg2, seg3])

        #expect(
            CourseEditPlanner.availableScopes(snapshot: snap, target: seg2, focusWeek: 8)
                == [.thisWeek, .thisAndFollowing, .allSimilar]
        )

        let c1 = CourseEditPlanner.planSave(
            snapshot: snap,
            targetId: seg2.id,
            focusWeek: 8,
            scope: .thisAndFollowing,
            patch: patchOf(seg2, room: "教3-303"),
            idGenerator: makeSeqIds(prefix: "f")
        )
        let afterFollowing = snap.applying(ChangeSet(id: "cs1", changes: c1), at: 1000)
        let liveFollowing = afterFollowing.courses
            .filter { $0.deletedAt == nil }
            .sorted { ($0.weeks.min() ?? 0) < ($1.weeks.min() ?? 0) }
        #expect(liveFollowing.count == 2)
        #expect(liveFollowing[0].weeks == Set(1...7))
        #expect(liveFollowing[0].room == "教1-101")
        #expect(liveFollowing[1].weeks == Set(8...16))
        #expect(liveFollowing[1].room == "教3-303")

        let c2 = CourseEditPlanner.planSave(
            snapshot: afterFollowing,
            targetId: liveFollowing[1].id,
            focusWeek: 8,
            scope: .allSimilar,
            patch: patchOf(liveFollowing[1], room: "教4-404"),
            idGenerator: makeSeqIds(prefix: "a")
        )
        let afterAll = afterFollowing.applying(ChangeSet(id: "cs2", changes: c2), at: 2000)
        let liveAll = afterAll.courses.filter { $0.deletedAt == nil }
        #expect(liveAll.count == 1)
        #expect(liveAll[0].weeks == Set(1...16))
        #expect(liveAll[0].room == "教4-404")
    }

    @Test("Editing thisWeek consumes reschedule exception and planDelete respects scope")
    func editThisWeekConsumesRescheduleExceptionAndPlanDeleteRespectsScope() throws {
        let math = baseCourse(weeks: Set(1...4))
        let ex2 = CourseException(
            id: "ex2",
            courseId: math.id,
            week: 2,
            type: .RESCHEDULE,
            newWeek: 2,
            newDayOfWeek: 5,
            newStartPeriod: 5,
            newEndPeriod: 6,
            newRoom: "教5-501"
        )
        let snap = AppSnapshot(semesters: [sem], courses: [math], exceptions: [ex2])

        let c1 = CourseEditPlanner.planSave(
            snapshot: snap,
            targetId: math.id,
            focusWeek: 2,
            scope: .thisWeek,
            patch: patchOf(math, room: "教5-501", dow: 5, sp: 5, ep: 6),
            idGenerator: makeSeqIds(prefix: "sp")
        )
        let afterEdit = snap.applying(ChangeSet(id: "cs1", changes: c1), at: 1000)
        #expect(afterEdit.exceptions.allSatisfy { $0.deletedAt != nil })
        let week2 = try #require(afterEdit.courses.first(where: { $0.deletedAt == nil && $0.id == "sp-1" }))
        #expect(week2.dayOfWeek == 5)
        #expect(week2.room == "教5-501")

        let cDel = CourseEditPlanner.planDelete(
            snapshot: afterEdit,
            targetId: math.id,
            focusWeek: 3,
            scope: .thisWeek
        )
        let afterDel = afterEdit.applying(ChangeSet(id: "cs2", changes: cDel), at: 2000)
        let remaining = try #require(afterDel.courses.first(where: { $0.deletedAt == nil && $0.id == math.id }))
        #expect(remaining.weeks == [1, 4])
    }

    @Test("CourseNotes splitForWeeks and mergeNotes handle general and week-scoped lines")
    func courseNotesSplitAndMerge() {
        let note = "带计算器\n第1-3周：导论\n第4周：实验"
        let split = CourseNotes.splitForWeeks(note, keptWeeks: [1, 2, 3], splitWeeks: [4])
        #expect(split.kept == "带计算器\n第1-3周：导论")
        #expect(split.split == "带计算器\n实验")

        let merged = CourseNotes.mergeNotes([
            (weeks: [1, 2, 3], note: split.kept),
            (weeks: [4], note: split.split),
        ])
        #expect(merged == "带计算器\n第1-3周：导论\n第4周：实验")
        #expect(CourseNotes.isWeekLine("第4周：实验"))
        #expect(!CourseNotes.isWeekLine("带计算器"))
        #expect(CourseNotes.isCurrentWeekLine("第1-3周：导论", week: 2))
        #expect(!CourseNotes.isCurrentWeekLine("第1-3周：导论", week: 4))
    }
}
