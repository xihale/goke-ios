import Foundation
import Testing
@testable import GokeCoreModel

@Suite("LiveClassStateMachine & BackgroundRefreshPlanner")
struct LiveClassAndRefreshPlannerTests {
    private let tz = TimeZone(secondsFromGMT: 8 * 3600)!

    private func makeSnapshot(courses: [Course] = [], events: [Event] = []) -> AppSnapshot {
        let sem = Semester(
            id: "sem-1",
            name: "2026春",
            week1Monday: LocalDate(year: 2026, month: 3, day: 2),
            totalWeeks: 16,
            periods: GdutPeriods.default,
            updatedAt: 1
        )
        return AppSnapshot(
            semesters: [sem],
            courses: courses,
            events: events
        )
    }

    @Test("LiveClassStateMachine transitions across all 5 states with relevance & exam seat")
    func liveClassFullLifecycle() {
        // Period 1-2: 08:30-10:05; Period 3-4: 10:25-12:00 (20m break between them)
        let c1 = Course(
            id: "c1",
            semesterId: "sem-1",
            name: "高等数学",
            teacher: "张老师",
            room: "教1-201",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1],
            updatedAt: 1
        )
        let c2Exam = Course(
            id: "c2",
            semesterId: "sem-1",
            name: "线性代数",
            teacher: "陈老师",
            room: "教2-105",
            dayOfWeek: 1,
            startPeriod: 3,
            endPeriod: 4,
            weeks: [1],
            note: "期末考试 · 座位号 18",
            updatedAt: 1,
            kind: .EXAM
        )
        let snap = makeSnapshot(courses: [c1, c2Exam])

        // 1. Idle before 45m lead window (07:30)
        let idleBefore = LiveClassStateMachine.resolve(
            snapshot: snap,
            now: LocalDateTime(year: 2026, month: 3, day: 2, hour: 7, minute: 30)
        )
        #expect(idleBefore == nil)

        // 2. Upcoming (>15m before start: 08:00 -> relevance 50)
        let upcomingFar = LiveClassStateMachine.resolve(
            snapshot: snap,
            now: LocalDateTime(year: 2026, month: 3, day: 2, hour: 8, minute: 0)
        )
        #expect(upcomingFar?.phase == .upcoming)
        #expect(upcomingFar?.courseId == "c1")
        #expect(upcomingFar?.relevanceScore == 50.0)
        #expect(upcomingFar?.nextCourseName == "线性代数")

        // 3. Upcoming (<=15m before start: 08:20 -> relevance 70)
        let upcomingNear = LiveClassStateMachine.resolve(
            snapshot: snap,
            now: LocalDateTime(year: 2026, month: 3, day: 2, hour: 8, minute: 20)
        )
        #expect(upcomingNear?.phase == .upcoming)
        #expect(upcomingNear?.relevanceScore == 70.0)

        // 4. In progress (09:00 -> relevance 80)
        let inProg = LiveClassStateMachine.resolve(
            snapshot: snap,
            now: LocalDateTime(year: 2026, month: 3, day: 2, hour: 9, minute: 0)
        )
        #expect(inProg?.phase == .inProgress)
        #expect(inProg?.courseId == "c1")
        #expect(inProg?.relevanceScore == 80.0)

        // 5. Dismissal suppression hides c1, does not suppress c2 during break
        let dismissedC1 = LiveClassStateMachine.resolve(
            snapshot: snap,
            now: LocalDateTime(year: 2026, month: 3, day: 2, hour: 9, minute: 0),
            dismissedCourseKey: inProg?.dismissalKey
        )
        #expect(dismissedC1 == nil)

        // 6. Break between classes (10:10 -> next is c2Exam, relevance 85, exam seat formatted)
        let breakState = LiveClassStateMachine.resolve(
            snapshot: snap,
            now: LocalDateTime(year: 2026, month: 3, day: 2, hour: 10, minute: 10),
            dismissedCourseKey: inProg?.dismissalKey
        )
        #expect(breakState?.phase == .breakBetweenClasses)
        #expect(breakState?.courseId == "c2")
        #expect(breakState?.relevanceScore == 85.0)
        #expect(breakState?.room == "教2-105 · 座位 18")

        // 7. Exam in progress (11:00 -> relevance 100)
        let examInProg = LiveClassStateMachine.resolve(
            snapshot: snap,
            now: LocalDateTime(year: 2026, month: 3, day: 2, hour: 11, minute: 0)
        )
        #expect(examInProg?.phase == .inProgress)
        #expect(examInProg?.isExam == true)
        #expect(examInProg?.relevanceScore == 100.0)

        // 8. Day completed within 5m grace (12:03 -> dayCompleted, dismissalAt 12:05)
        let completed = LiveClassStateMachine.resolve(
            snapshot: snap,
            now: LocalDateTime(year: 2026, month: 3, day: 2, hour: 12, minute: 3)
        )
        #expect(completed?.phase == .dayCompleted)
        #expect(completed?.dismissalAt == LocalDateTime(year: 2026, month: 3, day: 2, hour: 12, minute: 5))
        #expect(completed?.relevanceScore == 20.0)

        // 9. Idle at/after 5m grace (12:05)
        let idleAfter = LiveClassStateMachine.resolve(
            snapshot: snap,
            now: LocalDateTime(year: 2026, month: 3, day: 2, hour: 12, minute: 5)
        )
        #expect(idleAfter == nil)
    }

    @Test("BackgroundRefreshPlanner aligns to class boundaries, midnight, low-power, and backoff")
    func refreshPlannerScheduling() {
        let c1 = Course(
            id: "c1",
            semesterId: "sem-1",
            name: "大学物理",
            teacher: "赵老师",
            room: "教4-102",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,  // 08:30 - 10:05
            weeks: [1],
            updatedAt: 1
        )
        let snap = makeSnapshot(courses: [c1])

        // 1. Before lead window (07:00) -> preClassLeadWindow at 07:45
        let t0700 = LocalDateTime(year: 2026, month: 3, day: 2, hour: 7, minute: 0).toDate(in: tz)
        let planLead = BackgroundRefreshPlanner.nextRefreshDate(snapshot: snap, now: t0700, timeZone: tz)
        #expect(planLead.reason == .preClassLeadWindow)
        #expect(
            planLead.earliestBeginDate
                == LocalDateTime(year: 2026, month: 3, day: 2, hour: 7, minute: 45).toDate(in: tz))

        // 2. In progress (09:00) -> classEndTransition at 10:05
        let t0900 = LocalDateTime(year: 2026, month: 3, day: 2, hour: 9, minute: 0).toDate(in: tz)
        let planEnd = BackgroundRefreshPlanner.nextRefreshDate(snapshot: snap, now: t0900, timeZone: tz)
        #expect(planEnd.reason == .classEndTransition)
        #expect(
            planEnd.earliestBeginDate == LocalDateTime(year: 2026, month: 3, day: 2, hour: 10, minute: 5).toDate(in: tz)
        )

        // 3. Late night (22:30) -> midnightRollover at 00:02 next day
        let t2230 = LocalDateTime(year: 2026, month: 3, day: 2, hour: 22, minute: 30).toDate(in: tz)
        let planMidnight = BackgroundRefreshPlanner.nextRefreshDate(snapshot: snap, now: t2230, timeZone: tz)
        #expect(planMidnight.reason == .midnightRollover)
        #expect(
            planMidnight.earliestBeginDate
                == LocalDateTime(year: 2026, month: 3, day: 3, hour: 0, minute: 2).toDate(in: tz))

        // 4. Empty afternoon (14:00) -> periodicFallback (+4h normal, +8h low power)
        let t1400 = LocalDateTime(year: 2026, month: 3, day: 2, hour: 14, minute: 0).toDate(in: tz)
        let planIdle = BackgroundRefreshPlanner.nextRefreshDate(snapshot: snap, now: t1400, timeZone: tz)
        #expect(planIdle.reason == .periodicFallback)
        #expect(planIdle.earliestBeginDate == t1400.addingTimeInterval(4 * 3600))

        let planLowPower = BackgroundRefreshPlanner.nextRefreshDate(
            snapshot: snap,
            now: t1400,
            timeZone: tz,
            isLowPowerOrThrottled: true
        )
        #expect(planLowPower.reason == .periodicFallback)
        #expect(planLowPower.earliestBeginDate == t1400.addingTimeInterval(8 * 3600))

        // 5. Exponential backoff overrides closer class boundary
        let planBackoff = BackgroundRefreshPlanner.nextRefreshDate(
            snapshot: snap,
            now: t0900,
            timeZone: tz,
            consecutiveFailures: 4  // 15m * 2^3 = 120m > 65m until class end
        )
        #expect(planBackoff.reason == .failureBackoff)
        #expect(planBackoff.earliestBeginDate == t0900.addingTimeInterval(120 * 60))

        // 6. Backoff caps at maxBackoffSeconds (6h)
        let planMaxBackoff = BackgroundRefreshPlanner.nextRefreshDate(
            snapshot: snap,
            now: t0900,
            timeZone: tz,
            consecutiveFailures: 10
        )
        #expect(planMaxBackoff.reason == .failureBackoff)
        #expect(planMaxBackoff.earliestBeginDate == t0900.addingTimeInterval(6 * 3600))
    }
}
