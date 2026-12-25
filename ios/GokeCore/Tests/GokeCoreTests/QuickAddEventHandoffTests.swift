import Foundation
import GokeCore
import GokeCoreModel
import Testing

@Suite("QuickAddEventHandoff")
struct QuickAddEventHandoffTests {
    @Test("Timed exam handoff maps title, note, kind, 1h time range, reminders, and recurrence")
    func timedExamHandoffMapsAllFields() {
        let start = LocalDate(year: 2026, month: 5, day: 15).atTime(hour: 14, minute: 0)
        let rule = Recurrence(freq: .WEEKLY, interval: 1, byDays: [5])

        let draft = QuickAddEventHandoffMapper.makeEventDraft(
            title: "  高数期中考试 \n",
            note: " 带计算器 ",
            kind: .EXAM,
            due: start,
            dueHasTime: true,
            startDate: nil,
            blockStart: nil,
            blockMinutes: nil,
            anchorDate: LocalDate(year: 2026, month: 5, day: 10),
            remindMinutesList: [30, 10, 30],
            recurrence: rule,
            nowTime: LocalTime(hour: 9, minute: 15)
        )

        #expect(draft.title == "高数期中考试")
        #expect(draft.note == "带计算器")
        #expect(draft.kind == .EXAM)
        #expect(draft.allDay == false)
        #expect(draft.start == start)
        #expect(draft.end == LocalDate(year: 2026, month: 5, day: 15).atTime(hour: 15, minute: 0))
        #expect(draft.remindMinutesList == [10, 30])
        #expect(draft.recurrence == rule)
    }

    @Test("All-day event handoff maps date-only due to full-day bounds")
    func allDayEventHandoffMapsDateOnlyDue() {
        let day = LocalDate(year: 2026, month: 6, day: 1)
        let draft = QuickAddEventHandoffMapper.makeEventDraft(
            title: "学院运动会",
            note: "南操场集合",
            kind: .NORMAL,
            due: day.atTime(.endOfDay),
            dueHasTime: false,
            startDate: nil,
            blockStart: nil,
            blockMinutes: nil,
            anchorDate: nil,
            remindMinutesList: [60],
            recurrence: nil,
            nowTime: LocalTime(hour: 10, minute: 0)
        )

        #expect(draft.title == "学院运动会")
        #expect(draft.note == "南操场集合")
        #expect(draft.kind == .NORMAL)
        #expect(draft.allDay == true)
        #expect(draft.start == day.atStartOfDay())
        #expect(draft.end == day.atTime(.endOfDay))
        #expect(draft.remindMinutesList == [60])
        #expect(draft.recurrence == nil)
    }

    @Test("Time-block handoff preserves exact block start and duration")
    func timeBlockHandoffPreservesExactDuration() {
        let blockStart = LocalDate(year: 2026, month: 5, day: 18).atTime(hour: 19, minute: 30)
        let draft = QuickAddEventHandoffMapper.makeEventDraft(
            title: "小组讨论",
            note: "",
            kind: .NORMAL,
            due: blockStart.addingMinutes(90),
            dueHasTime: true,
            startDate: nil,
            blockStart: blockStart,
            blockMinutes: 90,
            anchorDate: nil,
            remindMinutesList: [],
            recurrence: nil,
            nowTime: LocalTime(hour: 10, minute: 0)
        )

        #expect(draft.allDay == false)
        #expect(draft.start == blockStart)
        #expect(draft.end == LocalDate(year: 2026, month: 5, day: 18).atTime(hour: 21, minute: 0))
        #expect(draft.remindMinutesList.isEmpty)
    }

    @Test("Anchor date fallback schedules next hour timed slot when no explicit due exists")
    func anchorDateFallbackSchedulesNextHourSlot() {
        let anchor = LocalDate(year: 2026, month: 5, day: 20)
        let draft = QuickAddEventHandoffMapper.makeEventDraft(
            title: "导师面谈",
            note: "带开题报告",
            kind: .NORMAL,
            due: nil,
            dueHasTime: false,
            startDate: nil,
            blockStart: nil,
            blockMinutes: nil,
            anchorDate: anchor,
            remindMinutesList: [],
            recurrence: nil,
            nowTime: LocalTime(hour: 13, minute: 40)
        )

        #expect(draft.allDay == false)
        #expect(draft.start == anchor.atTime(hour: 14, minute: 0))
        #expect(draft.end == anchor.atTime(hour: 15, minute: 0))
    }

    @Test("Missing due and anchor date leaves start and end nil")
    func missingDatesLeaveStartAndEndNil() {
        let draft = QuickAddEventHandoffMapper.makeEventDraft(
            title: "临时会议",
            note: "",
            kind: .NORMAL,
            due: nil,
            dueHasTime: false,
            startDate: nil,
            blockStart: nil,
            blockMinutes: nil,
            anchorDate: nil,
            remindMinutesList: [],
            recurrence: nil
        )

        #expect(draft.title == "临时会议")
        #expect(draft.allDay == false)
        #expect(draft.start == nil)
        #expect(draft.end == nil)
    }

    @Test("Countdown handoff forces all-day bounds even when timed due is provided")
    func countdownHandoffForcesAllDay() {
        let due = LocalDate(year: 2026, month: 6, day: 15).atTime(hour: 9, minute: 0)
        let draft = QuickAddEventHandoffMapper.makeEventDraft(
            title: "英语六级",
            note: "",
            kind: .COUNTDOWN,
            due: due,
            dueHasTime: true,
            startDate: nil,
            blockStart: nil,
            blockMinutes: nil,
            anchorDate: nil,
            remindMinutesList: [],
            recurrence: nil
        )

        #expect(draft.kind == .COUNTDOWN)
        #expect(draft.allDay == true)
        #expect(draft.start == due.date.atStartOfDay())
        #expect(draft.end == due.date.atTime(.endOfDay))
    }
}

@Suite("QuickAddDraftGuard")
struct QuickAddDraftGuardTests {
    @Test("Empty or whitespace-only inputs without overrides report no draft")
    func emptyOrWhitespaceInputsHaveNoDraft() {
        #expect(
            QuickAddDraftGuard.hasDraft(
                title: "   \n\t ",
                note: "  ",
                hasManualDateTimeOverride: false,
                tags: [],
                remindMinutesList: [],
                hasRecurrence: false
            ) == false
        )
    }

    @Test("Non-empty title, note, manual date/time, tags, reminders, or recurrence report draft")
    func individualDraftSignalsTriggerGuard() {
        #expect(
            QuickAddDraftGuard.hasDraft(
                title: "写实验报告",
                note: "",
                hasManualDateTimeOverride: false,
                tags: [],
                remindMinutesList: [],
                hasRecurrence: false
            ) == true
        )
        #expect(
            QuickAddDraftGuard.hasDraft(
                title: "",
                note: "附数据表格",
                hasManualDateTimeOverride: false,
                tags: [],
                remindMinutesList: [],
                hasRecurrence: false
            ) == true
        )
        #expect(
            QuickAddDraftGuard.hasDraft(
                title: "",
                note: "",
                hasManualDateTimeOverride: true,
                tags: [],
                remindMinutesList: [],
                hasRecurrence: false
            ) == true
        )
        #expect(
            QuickAddDraftGuard.hasDraft(
                title: "",
                note: "",
                hasManualDateTimeOverride: false,
                tags: ["重要"],
                remindMinutesList: [],
                hasRecurrence: false
            ) == true
        )
        #expect(
            QuickAddDraftGuard.hasDraft(
                title: "",
                note: "",
                hasManualDateTimeOverride: false,
                tags: [],
                remindMinutesList: [15],
                hasRecurrence: false
            ) == true
        )
        #expect(
            QuickAddDraftGuard.hasDraft(
                title: "",
                note: "",
                hasManualDateTimeOverride: false,
                tags: [],
                remindMinutesList: [],
                hasRecurrence: true
            ) == true
        )
    }

    @Test("Bypass flag disables guard during intentional handoff or submit")
    func bypassFlagDisablesGuard() {
        #expect(
            QuickAddDraftGuard.hasDraft(
                title: "高数期中考试",
                note: "教学楼 A101",
                hasManualDateTimeOverride: true,
                tags: ["考试"],
                remindMinutesList: [30],
                hasRecurrence: true,
                bypassGuard: true
            ) == false
        )
    }
}
