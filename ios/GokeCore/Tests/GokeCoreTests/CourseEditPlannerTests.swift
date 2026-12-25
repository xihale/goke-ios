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
        syncOther: Bool = false,
        weeks: Set<Int>? = nil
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
            syncNameColorToOtherSlots: syncOther,
            weeks: weeks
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

    @Test("Editing allSimilar updates week set atomically and migrates tasks and exceptions")
    func editAllSimilarUpdatesWeekSetAtomicallyAndMigratesTasksAndExceptions() throws {
        let seg1 = baseCourse(id: "c1", room: "教1-101", weeks: Set(1...8), source: .IMPORT)
        let seg2 = baseCourse(id: "c2", room: "教2-202", weeks: Set(9...16), source: .MANUAL)
        let exKept = CourseException(id: "ex-kept", courseId: seg2.id, week: 10, type: .CANCEL)
        let exDropped = CourseException(id: "ex-drop", courseId: seg2.id, week: 15, type: .CANCEL)
        let taskKept = GokeTask(id: "t-kept", title: "第10周作业").withCourseLink(courseId: seg2.id, courseWeek: 10)
        let taskGeneral = GokeTask(id: "t-gen", title: "课程总作业").withCourseLink(courseId: seg2.id, courseWeek: nil)
        let snap = AppSnapshot(
            semesters: [sem],
            courses: [seg1, seg2],
            exceptions: [exKept, exDropped],
            tasks: [taskKept, taskGeneral]
        )

        let desiredWeeks = Set(1...12).union([18])
        let changes = CourseEditPlanner.planSave(
            snapshot: snap,
            targetId: seg1.id,
            focusWeek: 4,
            scope: .allSimilar,
            patch: patchOf(seg1, room: "教3-303", weeks: desiredWeeks),
            idGenerator: makeSeqIds(prefix: "wk")
        )
        let after = snap.applying(ChangeSet(id: "cs-wk", changes: changes), at: 1000)

        let liveCourses = after.courses.filter { $0.deletedAt == nil }
        #expect(liveCourses.count == 1)
        let merged = try #require(liveCourses.first)
        #expect(merged.id == seg1.id)
        #expect(merged.room == "教3-303")
        #expect(merged.weeks == desiredWeeks)
        #expect(merged.userModified)

        let liveExceptions = after.exceptions.filter { $0.deletedAt == nil }
        #expect(liveExceptions.count == 1)
        #expect(liveExceptions[0].id == "ex-kept")
        #expect(liveExceptions[0].courseId == seg1.id)

        let tKept = try #require(after.tasks.first(where: { $0.id == "t-kept" }))
        let tGen = try #require(after.tasks.first(where: { $0.id == "t-gen" }))
        #expect(tKept.courseId == seg1.id)
        #expect(tKept.courseWeek == 10)
        #expect(tGen.courseId == seg1.id)
    }

    @Test("Custom weeks are ignored on splitting scopes and allowed on single-week courses")
    func customWeeksIgnoredOnSplittingScopesAndAllowedOnSingleWeekCourse() throws {
        let multi = baseCourse(id: "c1", weeks: Set(1...8))
        let snapMulti = AppSnapshot(semesters: [sem], courses: [multi])

        let splitChanges = CourseEditPlanner.planSave(
            snapshot: snapMulti,
            targetId: multi.id,
            focusWeek: 3,
            scope: .thisWeek,
            patch: patchOf(multi, room: "教9-901", weeks: Set(1...16)),
            idGenerator: makeSeqIds(prefix: "sp")
        )
        let afterSplit = snapMulti.applying(ChangeSet(id: "cs-sp", changes: splitChanges), at: 1000)
        let liveMulti = afterSplit.courses.filter { $0.deletedAt == nil }
        #expect(liveMulti.count == 2)
        #expect(liveMulti.first(where: { $0.id == multi.id })?.weeks == Set(1...8).subtracting([3]))
        #expect(liveMulti.first(where: { $0.id == "sp-1" })?.weeks == [3])

        let emptyChanges = CourseEditPlanner.planSave(
            snapshot: snapMulti,
            targetId: multi.id,
            focusWeek: 3,
            scope: .allSimilar,
            patch: patchOf(multi, weeks: [])
        )
        #expect(emptyChanges.isEmpty)

        let single = baseCourse(id: "s1", weeks: [5])
        let snapSingle = AppSnapshot(semesters: [sem], courses: [single])
        let expandChanges = CourseEditPlanner.planSave(
            snapshot: snapSingle,
            targetId: single.id,
            focusWeek: 5,
            scope: .thisWeek,
            patch: patchOf(single, weeks: [5, 6, 7])
        )
        let afterExpand = snapSingle.applying(ChangeSet(id: "cs-exp", changes: expandChanges), at: 2000)
        let liveSingle = afterExpand.courses.filter { $0.deletedAt == nil }
        #expect(liveSingle.count == 1)
        #expect(liveSingle[0].id == single.id)
        #expect(liveSingle[0].weeks == [5, 6, 7])
    }

    @Test("Custom weeks under allSimilar auto-coalesces with identical non-overlapping course")
    func editAllSimilarCustomWeeksCoalescesWithIdenticalNonOverlappingCourse() throws {
        let c1 = baseCourse(id: "c1", room: "教1-101", dow: 1, weeks: [1, 2], source: .IMPORT)
        let c2 = baseCourse(id: "c2", room: "教1-101", dow: 2, weeks: [5, 6], source: .MANUAL)
        let taskC2 = GokeTask(id: "t5", title: "第5周作业").withCourseLink(courseId: c2.id, courseWeek: 5)
        let exC2 = CourseException(id: "ex5", courseId: c2.id, week: 5, type: .CANCEL)
        let snap = AppSnapshot(semesters: [sem], courses: [c1, c2], exceptions: [exC2], tasks: [taskC2])

        let changes = CourseEditPlanner.planSave(
            snapshot: snap,
            targetId: c2.id,
            focusWeek: 5,
            scope: .allSimilar,
            patch: patchOf(c2, dow: 1, weeks: [3, 4, 5])
        )
        let after = snap.applying(ChangeSet(id: "cs-coal", changes: changes), at: 1000)
        let live = after.courses.filter { $0.deletedAt == nil }
        #expect(live.count == 1)
        #expect(live[0].id == c1.id)
        #expect(live[0].weeks == [1, 2, 3, 4, 5])
        #expect(after.exceptions.first(where: { $0.deletedAt == nil })?.courseId == c1.id)
        #expect(after.tasks.first(where: { $0.id == "t5" })?.courseId == c1.id)
    }

    @Test("initialSlotForScope resolves RESCHEDULE on thisWeek and falls back on other scopes")
    func initialSlotForScopeResolvesRescheduleOnThisWeekAndFallsBackOnOtherScopes() {
        let math = baseCourse(room: "教1-101", dow: 2, sp: 3, ep: 4, weeks: Set(1...8))
        let ex5 = CourseException(
            id: "ex5",
            courseId: math.id,
            week: 5,
            type: .RESCHEDULE,
            newWeek: 5,
            newDayOfWeek: 5,
            newStartPeriod: 7,
            newEndPeriod: 8,
            newRoom: "实验楼-302"
        )
        let snap = AppSnapshot(semesters: [sem], courses: [math], exceptions: [ex5])

        #expect(
            CourseEditPlanner.initialSlotForScope(
                snapshot: snap,
                target: math,
                focusWeek: 5,
                scope: .thisWeek,
                periodCount: 12
            ) == ScopeInitialSlot(dayOfWeek: 5, startPeriod: 7, endPeriod: 8, room: "实验楼-302")
        )
        #expect(
            CourseEditPlanner.initialSlotForScope(
                snapshot: snap,
                target: math,
                focusWeek: 5,
                scope: .allSimilar,
                periodCount: 12
            ) == ScopeInitialSlot(dayOfWeek: 2, startPeriod: 3, endPeriod: 4, room: "教1-101")
        )
        #expect(
            CourseEditPlanner.initialSlotForScope(
                snapshot: snap,
                target: math,
                focusWeek: 5,
                scope: .thisAndFollowing,
                periodCount: 12
            ) == ScopeInitialSlot(dayOfWeek: 2, startPeriod: 3, endPeriod: 4, room: "教1-101")
        )
        #expect(
            CourseEditPlanner.initialSlotForScope(
                snapshot: snap,
                target: math,
                focusWeek: 5,
                scope: .thisWeek,
                periodCount: 6
            ) == ScopeInitialSlot(dayOfWeek: 5, startPeriod: 6, endPeriod: 6, room: "实验楼-302")
        )
    }

    @Test("resolveSlotOnScopeSwitch preserves user-edited fields and refreshes unedited fields")
    func resolveSlotOnScopeSwitchPreservesUserEditedFieldsAndRefreshesUneditedFields() {
        let current = ScopeInitialSlot(dayOfWeek: 2, startPeriod: 9, endPeriod: 10, room: "教1-101")
        let rescheduled = ScopeInitialSlot(dayOfWeek: 5, startPeriod: 5, endPeriod: 6, room: "实验楼-302")

        let resolved = CourseEditPlanner.resolveSlotOnScopeSwitch(
            current: current,
            nextScopeInitial: rescheduled,
            dayOfWeekEdited: false,
            startPeriodEdited: true,
            endPeriodEdited: true,
            roomEdited: false
        )
        #expect(resolved == ScopeInitialSlot(dayOfWeek: 5, startPeriod: 9, endPeriod: 10, room: "实验楼-302"))

        let back = CourseEditPlanner.resolveSlotOnScopeSwitch(
            current: ScopeInitialSlot(dayOfWeek: 5, startPeriod: 5, endPeriod: 6, room: "自习室-201"),
            nextScopeInitial: ScopeInitialSlot(dayOfWeek: 2, startPeriod: 3, endPeriod: 4, room: "教1-101"),
            dayOfWeekEdited: false,
            startPeriodEdited: false,
            endPeriodEdited: false,
            roomEdited: true
        )
        #expect(back == ScopeInitialSlot(dayOfWeek: 2, startPeriod: 3, endPeriod: 4, room: "自习室-201"))
    }

    @Test("Editing thisWeek with cross-week reschedule places split course in newWeek and consumes exception")
    func editThisWeekWithCrossWeekReschedulePlacesSplitCourseInNewWeekAndConsumesException() throws {
        let math = baseCourse(room: "教1-101", dow: 2, sp: 3, ep: 4, weeks: Set(1...8))
        let crossWeekEx = CourseException(
            id: "ex5to6",
            courseId: math.id,
            week: 5,
            type: .RESCHEDULE,
            newWeek: 6,
            newDayOfWeek: 5,
            newStartPeriod: 5,
            newEndPeriod: 6,
            newRoom: "教5-501"
        )
        let snap = AppSnapshot(semesters: [sem], courses: [math], exceptions: [crossWeekEx])

        let changes = CourseEditPlanner.planSave(
            snapshot: snap,
            targetId: math.id,
            focusWeek: 5,
            scope: .thisWeek,
            patch: patchOf(math, room: "教6-601", dow: 5, sp: 5, ep: 6),
            idGenerator: makeSeqIds(prefix: "cw")
        )
        let after = snap.applying(ChangeSet(id: "cs-cw", changes: changes), at: 1000)

        #expect(after.exceptions.allSatisfy { $0.deletedAt != nil })
        let live = after.courses.filter { $0.deletedAt == nil }
        #expect(live.count == 2)
        let remaining = try #require(live.first(where: { $0.id == math.id }))
        let split = try #require(live.first(where: { $0.id == "cw-1" }))
        #expect(remaining.weeks == Set(1...8).subtracting([5]))
        #expect(split.weeks == [6])
        #expect(split.dayOfWeek == 5)
        #expect(split.startPeriod == 5)
        #expect(split.endPeriod == 6)
        #expect(split.room == "教6-601")
    }
}
