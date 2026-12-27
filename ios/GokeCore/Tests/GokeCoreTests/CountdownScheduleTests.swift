import Foundation
import Testing
@testable import GokeCore

@Suite("CountdownSchedule Collector & Widget Projection")
struct CountdownScheduleTests {

    private let today = LocalDate(year: 2026, month: 10, day: 14)

    @Test("Collects active COUNTDOWN and EXAM events, ignores NORMAL and soft-deleted events")
    func collectsActiveCountdownsAndExams() {
        let events: [Event] = [
            Event(
                id: "cd-1",
                title: "考研初试",
                start: today.addingDays(68).atStartOfDay(),
                end: today.addingDays(68).atTime(.endOfDay),
                allDay: true,
                category: "考研",
                kind: .COUNTDOWN,
                important: true
            ),
            Event(
                id: "ex-1",
                title: "高等数学期末考试",
                start: today.addingDays(12).atTime(hour: 9, minute: 0),
                end: today.addingDays(12).atTime(hour: 11, minute: 0),
                kind: .EXAM
            ),
            Event(
                id: "ev-normal",
                title: "社团例会",
                start: today.addingDays(2).atTime(hour: 18, minute: 0),
                end: today.addingDays(2).atTime(hour: 19, minute: 0),
                kind: .NORMAL
            ),
            Event(
                id: "cd-deleted",
                title: "已删除倒数日",
                start: today.addingDays(5).atStartOfDay(),
                end: today.addingDays(5).atTime(.endOfDay),
                allDay: true,
                kind: .COUNTDOWN,
                deletedAt: 1000
            ),
            Event(
                id: "cd-past",
                title: "英语四级",
                start: today.addingDays(-10).atStartOfDay(),
                end: today.addingDays(-10).atTime(.endOfDay),
                allDay: true,
                kind: .COUNTDOWN
            ),
        ]
        let snap = AppSnapshot(events: events)
        let state = CountdownSchedule.build(snapshot: snap, today: today, filter: .all)

        #expect(state.pinned.map(\.id) == ["cd-1"])
        #expect(state.pinned.first?.daysRemaining == 68)
        #expect(state.upcoming.map(\.id) == ["ex-1"])
        #expect(state.upcoming.first?.daysRemaining == 12)
        #expect(state.completed.map(\.id) == ["cd-past"])
        #expect(state.completed.first?.daysRemaining == -10)
        #expect(state.completed.first?.isPast == true)
    }

    @Test("Filter modes separate custom countdowns and exams")
    func filtersCustomAndExams() {
        let snap = AppSnapshot(events: [
            Event(
                id: "cd-1",
                title: "蓝桥杯",
                start: today.addingDays(30).atStartOfDay(),
                end: today.addingDays(30).atTime(.endOfDay),
                allDay: true,
                kind: .COUNTDOWN
            ),
            Event(
                id: "ex-1",
                title: "线性代数",
                start: today.addingDays(15).atTime(hour: 14, minute: 0),
                end: today.addingDays(15).atTime(hour: 16, minute: 0),
                kind: .EXAM
            ),
        ])

        let customOnly = CountdownSchedule.build(snapshot: snap, today: today, filter: .custom)
        #expect(customOnly.all.map(\.id) == ["cd-1"])

        let examsOnly = CountdownSchedule.build(snapshot: snap, today: today, filter: .exams)
        #expect(examsOnly.all.map(\.id) == ["ex-1"])
    }

    @Test("Yearly recurring countdown advances to next upcoming occurrence")
    func recurringCountdownFindsNextOccurrence() {
        let birthday = Event(
            id: "cd-bday",
            title: "生日",
            start: LocalDate(year: 2025, month: 11, day: 1).atStartOfDay(),
            end: LocalDate(year: 2025, month: 11, day: 1).atTime(.endOfDay),
            allDay: true,
            recurrence: Recurrence(freq: .YEARLY, interval: 1),
            kind: .COUNTDOWN
        )
        let state = CountdownSchedule.build(snapshot: AppSnapshot(events: [birthday]), today: today)
        #expect(state.upcoming.count == 1)
        #expect(state.upcoming.first?.targetDate == LocalDate(year: 2026, month: 11, day: 1))
        #expect(state.upcoming.first?.daysRemaining == 18)
    }

    @Test("Widget resolution honors pinned event, auto-follows when nil, and flags missing pinned event")
    func widgetResolutionBehavior() {
        let pinned = Event(
            id: "cd-pinned",
            title: "考研",
            start: today.addingDays(90).atStartOfDay(),
            end: today.addingDays(90).atTime(.endOfDay),
            allDay: true,
            kind: .COUNTDOWN,
            important: true
        )
        let soonest = Event(
            id: "cd-soon",
            title: "开题报告",
            start: today.addingDays(7).atStartOfDay(),
            end: today.addingDays(7).atTime(.endOfDay),
            allDay: true,
            kind: .COUNTDOWN
        )
        let snap = AppSnapshot(events: [pinned, soonest])

        // Auto-follow prioritizes pinned active milestone
        let autoRes = CountdownSchedule.resolveForWidget(snapshot: snap, today: today, pinnedEventId: nil)
        #expect(autoRes.entry?.id == "cd-pinned")
        #expect(autoRes.pinnedMissing == false)

        // Explicit pinned id selects that exact event
        let explicitRes = CountdownSchedule.resolveForWidget(snapshot: snap, today: today, pinnedEventId: "cd-soon")
        #expect(explicitRes.entry?.id == "cd-soon")
        #expect(explicitRes.pinnedMissing == false)

        // Missing/deleted pinned id falls back with pinnedMissing = true
        let missingRes = CountdownSchedule.resolveForWidget(snapshot: snap, today: today, pinnedEventId: "deleted-id")
        #expect(missingRes.entry?.id == "cd-pinned")
        #expect(missingRes.pinnedMissing == true)
    }

    @Test("AppSnapshot.widgetProjected preserves far-future COUNTDOWN and EXAM events while pruning NORMAL")
    func widgetProjectedPreservesLongRangeMilestones() {
        let utc = TimeZone(secondsFromGMT: 0)!
        let nowDate = today.atTime(hour: 10, minute: 0).toDate(in: utc)
        let snap = AppSnapshot(events: [
            Event(
                id: "cd-far",
                title: "明年考研",
                start: today.addingDays(200).atStartOfDay(),
                end: today.addingDays(200).atTime(.endOfDay),
                allDay: true,
                kind: .COUNTDOWN
            ),
            Event(
                id: "ex-far",
                title: "期末大考",
                start: today.addingDays(60).atTime(hour: 9, minute: 0),
                end: today.addingDays(60).atTime(hour: 11, minute: 0),
                kind: .EXAM
            ),
            Event(
                id: "normal-far",
                title: "普通远期日程",
                start: today.addingDays(90).atTime(hour: 9, minute: 0),
                end: today.addingDays(90).atTime(hour: 11, minute: 0),
                kind: .NORMAL
            ),
        ])

        let projected = snap.widgetProjected(now: nowDate, timeZone: utc)
        let ids = Set(projected.events.map(\.id))
        #expect(ids.contains("cd-far"))
        #expect(ids.contains("ex-far"))
        #expect(!ids.contains("normal-far"))
    }
}
