import Foundation
import GokeCore
import GokeCoreModel
import Testing

@Suite("QuickSlotHandoffMapper")
struct QuickSlotHandoffTests {
    @Test("Course handoff preserves trimmed title, room, weekScope, colorIndex, and first multi-day slot")
    func courseHandoffPreservesFieldsAndFirstSelectedDay() {
        let handoff = QuickSlotHandoffMapper.makeCourseHandoff(
            title: "  数据结构与算法 \n",
            roomOrNote: " 教3-204 ",
            weekScope: .oddWeeks,
            days: [2, 3, 4],
            startPeriod: 3,
            endPeriod: 4,
            maxPeriod: 12,
            week: 5,
            kind: .course,
            colorIndex: 3
        )

        #expect(handoff.title == "数据结构与算法")
        #expect(handoff.roomOrNote == "教3-204")
        #expect(handoff.weekScope == .oddWeeks)
        #expect(handoff.dow == 2)
        #expect(handoff.startPeriod == 3)
        #expect(handoff.endPeriod == 4)
        #expect(handoff.week == 5)
        #expect(handoff.kind == .course)
        #expect(handoff.colorIndex == 3)

        let resolved = QuickSlotHandoffMapper.resolveCourseDraft(
            handoff,
            totalWeeks: 16,
            maxPeriod: 12
        )
        #expect(resolved.title == "数据结构与算法")
        #expect(resolved.room == "教3-204")
        #expect(resolved.dayOfWeek == 2)
        #expect(resolved.startPeriod == 3)
        #expect(resolved.endPeriod == 4)
        #expect(resolved.week == 5)
        #expect(resolved.weeks == Set([1, 3, 5, 7, 9, 11, 13, 15]))
        #expect(resolved.eventKind == .NORMAL)
        #expect(resolved.remindPersistent == false)
        #expect(resolved.colorIndex == 3)
    }

    @Test("Shift handoff resolves SHIFT event kind, preserves colorIndex, and respects weekScope")
    func shiftHandoffResolvesShiftKindAndWeekScope() {
        let handoff = QuickSlotHandoffMapper.makeCourseHandoff(
            title: "图书馆值班",
            roomOrNote: "东馆二楼",
            weekScope: .evenWeeks,
            days: [5],
            startPeriod: 6,
            endPeriod: 7,
            maxPeriod: 12,
            week: 4,
            kind: .shift,
            colorIndex: 6
        )
        let resolved = QuickSlotHandoffMapper.resolveCourseDraft(
            handoff,
            totalWeeks: 8,
            maxPeriod: 12
        )

        #expect(resolved.eventKind == .SHIFT)
        #expect(resolved.remindPersistent == false)
        #expect(resolved.weeks == Set([2, 4, 6, 8]))
        #expect(resolved.colorIndex == 6)
        #expect(resolved.room == "东馆二楼")
    }

    @Test("Exam handoff forces single-week selection and enables remindPersistent")
    func examHandoffForcesCurrentWeekAndPersistentReminder() {
        let handoff = QuickSlotHandoffMapper.makeCourseHandoff(
            title: "高等数学期末考试",
            roomOrNote: "教1-301 · 18号",
            weekScope: .allWeeks,
            days: [3, 4],
            startPeriod: 1,
            endPeriod: 2,
            maxPeriod: 12,
            week: 18,
            kind: .exam,
            colorIndex: 2
        )
        let resolved = QuickSlotHandoffMapper.resolveCourseDraft(
            handoff,
            totalWeeks: 20,
            maxPeriod: 12
        )

        #expect(resolved.eventKind == .EXAM)
        #expect(resolved.remindPersistent == true)
        #expect(resolved.weeks == Set([18]))
        #expect(resolved.dayOfWeek == 3)
        #expect(resolved.title == "高等数学期末考试")
        #expect(resolved.room == "教1-301 · 18号")
    }

    @Test("Empty title and single-period selection remain valid")
    func emptyTitleAndSinglePeriodSelection() {
        let handoff = QuickSlotHandoffMapper.makeCourseHandoff(
            title: "   ",
            roomOrNote: "",
            weekScope: .thisWeek,
            days: [],
            startPeriod: 5,
            endPeriod: 5,
            maxPeriod: 12,
            week: 3,
            kind: .course,
            colorIndex: 0
        )
        let resolved = QuickSlotHandoffMapper.resolveCourseDraft(
            handoff,
            totalWeeks: 16,
            maxPeriod: 12
        )

        #expect(resolved.title.isEmpty)
        #expect(resolved.room.isEmpty)
        #expect(resolved.dayOfWeek == 1)
        #expect(resolved.startPeriod == 5)
        #expect(resolved.endPeriod == 5)
        #expect(resolved.weeks == Set([3]))
    }

    @Test("QuickWeekScope resolves all modes including single-week semester fallback")
    func weekScopeResolution() {
        #expect(QuickWeekScope.thisWeek.resolveWeeks(currentWeek: 6, totalWeeks: 16) == Set([6]))
        #expect(QuickWeekScope.allWeeks.resolveWeeks(currentWeek: 6, totalWeeks: 4) == Set([1, 2, 3, 4]))
        #expect(QuickWeekScope.oddWeeks.resolveWeeks(currentWeek: 2, totalWeeks: 5) == Set([1, 3, 5]))
        #expect(QuickWeekScope.evenWeeks.resolveWeeks(currentWeek: 2, totalWeeks: 5) == Set([2, 4]))
        // Even weeks in a 1-week semester falls back to clamped current week.
        #expect(QuickWeekScope.evenWeeks.resolveWeeks(currentWeek: 1, totalWeeks: 1) == Set([1]))
    }

    @Test("Todo handoff preserves trimmed title and note and populates blockStart and blockMinutes from first date")
    func todoHandoffPopulatesBlockStartAndDuration() {
        let day1 = LocalDate(year: 2026, month: 9, day: 14)
        let day2 = LocalDate(year: 2026, month: 9, day: 15)
        let start = LocalTime(hour: 8, minute: 30)
        let end = LocalTime(hour: 10, minute: 5)

        let todo = QuickSlotHandoffMapper.makeTodoHandoff(
            title: "  准备实验报告  ",
            roomOrNote: "  带 U 盘和实验指导书 \n",
            dates: [day1, day2],
            startTime: start,
            endTime: end
        )

        #expect(todo.title == "准备实验报告")
        #expect(todo.note == "带 U 盘和实验指导书")
        #expect(todo.blockStart == LocalDateTime(date: day1, time: start))
        #expect(todo.blockMinutes == 95)
    }

    @Test("Todo handoff clamps blockMinutes to 15...720 and handles empty dates")
    func todoHandoffDurationClampingAndEmptyDates() {
        let short = QuickSlotHandoffMapper.makeTodoHandoff(
            title: "快记",
            roomOrNote: "",
            dates: [],
            startTime: LocalTime(hour: 10, minute: 0),
            endTime: LocalTime(hour: 10, minute: 5)
        )
        #expect(short.blockStart == nil)
        #expect(short.blockMinutes == 15)

        let long = QuickSlotHandoffMapper.makeTodoHandoff(
            title: "全天竞赛",
            roomOrNote: "",
            dates: [LocalDate(year: 2026, month: 9, day: 20)],
            startTime: LocalTime(hour: 8, minute: 0),
            endTime: LocalTime(hour: 23, minute: 0)
        )
        #expect(long.blockMinutes == 720)
    }

    @Test("Period clamping enforces 1...maxPeriod and endPeriod >= startPeriod")
    func periodClamping() {
        let raisedStart = QuickSlotHandoffMapper.clampPeriodRange(
            startPeriod: 7,
            endPeriod: 4,
            maxPeriod: 12
        )
        #expect(raisedStart == QuickSlotPeriodRange(startPeriod: 7, endPeriod: 7))

        let outOfBounds = QuickSlotHandoffMapper.clampPeriodRange(
            startPeriod: 0,
            endPeriod: 20,
            maxPeriod: 12
        )
        #expect(outOfBounds == QuickSlotPeriodRange(startPeriod: 1, endPeriod: 12))

        let startAboveMax = QuickSlotHandoffMapper.clampPeriodRange(
            startPeriod: 15,
            endPeriod: 16,
            maxPeriod: 12
        )
        #expect(startAboveMax == QuickSlotPeriodRange(startPeriod: 12, endPeriod: 12))
    }
}
