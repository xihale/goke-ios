import Foundation
import Testing
@testable import GokeCore

@Suite("Calendar Timeline Layout")
struct TimelineLayoutTests {
    private let date = LocalDate(year: 2026, month: 12, day: 22)

    private func courseItem(
        id: String,
        startHour: Int,
        startMin: Int,
        endHour: Int,
        endMin: Int,
        onDate: LocalDate? = nil
    ) -> AgendaItem {
        let d = onDate ?? date
        let course = Course(
            id: id,
            semesterId: "s1",
            name: "Course \(id)",
            dayOfWeek: d.dayOfWeek,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1]
        )
        let occ = CourseOccurrence(
            course: course,
            week: 1,
            date: d,
            startPeriod: 1,
            endPeriod: 2,
            start: LocalDateTime(date: d, time: LocalTime(hour: startHour, minute: startMin)),
            end: LocalDateTime(date: d, time: LocalTime(hour: endHour, minute: endMin)),
            room: "A101",
            rescheduled: false
        )
        return .course(occ)
    }

    private func blockItem(
        id: String,
        startHour: Int,
        startMin: Int,
        minutes: Int
    ) -> AgendaItem {
        let start = LocalDateTime(date: date, time: LocalTime(hour: startHour, minute: startMin))
        let task = GokeTask(id: id, title: "Task \(id)", blockStart: start, blockMinutes: minutes)
        return .block(task: task, start: start, end: start.addingMinutes(minutes))
    }

    @Test("Overlapping items receive distinct sub-columns in the same cluster")
    func overlappingSubColumns() {
        let c1 = courseItem(id: "c1", startHour: 9, startMin: 0, endHour: 10, endMin: 30)
        let b1 = blockItem(id: "b1", startHour: 9, startMin: 30, minutes: 60)
        let b2 = blockItem(id: "b2", startHour: 10, startMin: 0, minutes: 60)
        let later = blockItem(id: "b3", startHour: 14, startMin: 0, minutes: 60)

        let layout = TimelineLayout.layoutDay(date: date, items: [c1, b1, b2, later])
        #expect(layout.allDayItems.isEmpty)
        #expect(layout.timedItems.count == 4)

        var byId: [String: TimelinePositionedItem] = [:]
        for pos in layout.timedItems {
            switch pos.item {
            case .course(let occ): byId[occ.course.id] = pos
            case .block(let task, _, _): byId[task.id] = pos
            default: break
            }
        }
        #expect(byId["c1"]?.columnCount == 3)
        #expect(byId["b1"]?.columnCount == 3)
        #expect(byId["b2"]?.columnCount == 3)
        let cols = Set([byId["c1"]?.columnIndex, byId["b1"]?.columnIndex, byId["b2"]?.columnIndex].compactMap { $0 })
        #expect(cols == Set([0, 1, 2]))

        #expect(byId["b3"]?.columnCount == 1)
        #expect(byId["b3"]?.columnIndex == 0)
    }

    @Test("All-day events and untimed tasks partition into allDayItems")
    func allDayPartitioning() {
        let allDayEvent = AgendaItem.event(
            event: Event(
                id: "e1", title: "Holiday", start: date.atStartOfDay(), end: date.atStartOfDay(), allDay: true),
            start: date.atStartOfDay(),
            end: date.atStartOfDay(),
            allDay: true
        )
        let untimedTask = AgendaItem.task(
            task: GokeTask(id: "t1", title: "Read chapter"),
            due: date.atTime(.endOfDay),
            hasTime: false
        )
        let timedEvent = AgendaItem.event(
            event: Event(
                id: "e2",
                title: "Lab",
                start: LocalDateTime(date: date, time: LocalTime(hour: 14, minute: 0)),
                end: LocalDateTime(date: date, time: LocalTime(hour: 15, minute: 30)),
                allDay: false
            ),
            start: LocalDateTime(date: date, time: LocalTime(hour: 14, minute: 0)),
            end: LocalDateTime(date: date, time: LocalTime(hour: 15, minute: 30)),
            allDay: false
        )

        let layout = TimelineLayout.layoutDay(date: date, items: [allDayEvent, untimedTask, timedEvent])
        #expect(layout.allDayItems.count == 2)
        #expect(layout.timedItems.count == 1)
        #expect(layout.timedItems.first?.startMinute == 14 * 60)
        #expect(layout.timedItems.first?.endMinute == 15 * 60 + 30)
    }

    @Test("Unscheduled tasks filter excludes done, subtasks, and already-blocked tasks")
    func unscheduledTaskFiltering() {
        let now = LocalDateTime(date: date, time: LocalTime(hour: 10, minute: 0))
        let tasks = [
            GokeTask(
                id: "today-due", title: "Due today",
                due: LocalDateTime(date: date, time: LocalTime(hour: 18, minute: 0)), dueHasTime: true),
            GokeTask(id: "overdue", title: "Overdue", due: date.addingDays(-1).atStartOfDay()),
            GokeTask(id: "inbox", title: "Inbox item"),
            GokeTask(
                id: "scheduled", title: "Already blocked",
                blockStart: LocalDateTime(date: date, time: LocalTime(hour: 14, minute: 0)), blockMinutes: 45),
            GokeTask(id: "done", title: "Completed", done: true),
            GokeTask(id: "sub", title: "Subtask", parentId: "inbox"),
            GokeTask(id: "future", title: "Next week", due: date.addingDays(5).atStartOfDay()),
        ]

        let todayList = TimelineLayout.unscheduledTasks(tasks, filter: .today, now: now)
        #expect(todayList.map(\.id) == ["overdue", "today-due"])

        let inboxList = TimelineLayout.unscheduledTasks(tasks, filter: .inbox, now: now)
        #expect(inboxList.map(\.id) == ["inbox"])

        let allList = TimelineLayout.unscheduledTasks(tasks, filter: .all, now: now)
        #expect(allList.map(\.id) == ["overdue", "today-due", "future", "inbox"])
    }

    @Test("Snapping and duration bounds clamp cleanly to 15-minute increments")
    func snappingAndDurationBounds() {
        #expect(TimelineLayout.snapMinutes(14 * 60 + 23) == 14 * 60 + 30)
        #expect(TimelineLayout.snapMinutes(14 * 60 + 22) == 14 * 60 + 15)
        #expect(TimelineLayout.snapStartForDuration(23 * 60 + 45, durationMinutes: 60) == 23 * 60)
        #expect(TimelineLayout.snapDuration(5) == 15)
        #expect(TimelineLayout.snapDuration(84) == 90)
        #expect(
            TimelineLayout.defaultBlockDuration(
                task: GokeTask(id: "t", title: "T", estimateMinutes: 45), defaultBlockMinutes: 30) == 45)
        #expect(TimelineLayout.defaultBlockDuration(task: GokeTask(id: "t", title: "T"), defaultBlockMinutes: 30) == 30)
    }

    @Test("Initial scroll minute uses current hour when today is visible and first course otherwise")
    func initialScrollHour() {
        let now = LocalDateTime(date: date, time: LocalTime(hour: 11, minute: 20))
        let todayLayout = TimelineLayout.layoutDay(
            date: date, items: [courseItem(id: "c1", startHour: 8, startMin: 0, endHour: 9, endMin: 30)])
        #expect(TimelineLayout.initialScrollMinute(layouts: [todayLayout], today: date, now: now) == 10 * 60)

        let tomorrow = date.addingDays(1)
        let tomorrowLayout = TimelineLayout.layoutDay(
            date: tomorrow,
            items: [courseItem(id: "c2", startHour: 9, startMin: 0, endHour: 10, endMin: 30, onDate: tomorrow)])
        #expect(TimelineLayout.initialScrollMinute(layouts: [tomorrowLayout], today: date, now: now) == 8 * 60 + 30)

        let emptyTomorrow = TimelineLayout.layoutDay(date: tomorrow, items: [])
        #expect(
            TimelineLayout.initialScrollMinute(layouts: [emptyTomorrow], today: date, now: now)
                == TimelineLayout.defaultScrollMinute)
    }
}
