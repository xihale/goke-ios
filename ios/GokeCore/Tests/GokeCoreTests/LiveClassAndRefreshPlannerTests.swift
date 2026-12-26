import Foundation
import Testing
@testable import GokeCoreModel

@Suite("LiveClassStateMachine & BackgroundRefreshPlanner")
struct LiveClassAndRefreshPlannerTests {
    private let tz = TimeZone(secondsFromGMT: 8 * 3600)!

    private func makeSnapshot(
        courses: [Course] = [],
        events: [Event] = [],
        tasks: [GokeTask] = []
    ) -> AppSnapshot {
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
            events: events,
            tasks: tasks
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

    @Test("BackgroundRefreshPlanner returns nil when all capabilities are inactive")
    func refreshPlannerReturnsNilWhenInactive() {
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
        let timedEvent = Event(
            id: "ev-1",
            title: "勤工助学值班",
            start: LocalDateTime(year: 2026, month: 3, day: 2, hour: 11, minute: 0),
            end: LocalDateTime(year: 2026, month: 3, day: 2, hour: 13, minute: 0),
            kind: .SHIFT,
            updatedAt: 1
        )
        let taskBlock = GokeTask(
            id: "t-1",
            title: "写实验报告",
            blockStart: LocalDateTime(year: 2026, month: 3, day: 2, hour: 14, minute: 0),
            blockMinutes: 60,
            updatedAt: 1
        )
        let snap = makeSnapshot(courses: [c1], events: [timedEvent], tasks: [taskBlock])
        let t0700 = LocalDateTime(year: 2026, month: 3, day: 2, hour: 7, minute: 0).toDate(in: tz)

        #expect(
            BackgroundRefreshPlanner.nextRefreshDate(
                snapshot: snap,
                now: t0700,
                capabilities: .none,
                timeZone: tz
            ) == nil
        )

        // Even with consecutive failures, inactive capabilities must still yield nil.
        #expect(
            BackgroundRefreshPlanner.nextRefreshDate(
                snapshot: snap,
                now: t0700,
                capabilities: .none,
                timeZone: tz,
                consecutiveFailures: 3
            ) == nil
        )
    }

    @Test("BackgroundRefreshPlanner without active Live Activity skips class, event, and block wakeups")
    func refreshPlannerWithoutLiveActivityOnlySchedulesMidnightOrGradeCheck() {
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
        let exam = Course(
            id: "c2",
            semesterId: "sem-1",
            name: "线性代数",
            teacher: "陈老师",
            room: "教2-105",
            dayOfWeek: 1,
            startPeriod: 3,
            endPeriod: 4,  // 10:25 - 12:00
            weeks: [1],
            updatedAt: 1,
            kind: .EXAM
        )
        let timedEvent = Event(
            id: "ev-1",
            title: "勤工助学值班",
            start: LocalDateTime(year: 2026, month: 3, day: 2, hour: 14, minute: 0),
            end: LocalDateTime(year: 2026, month: 3, day: 2, hour: 16, minute: 0),
            kind: .SHIFT,
            updatedAt: 1
        )
        let taskBlock = GokeTask(
            id: "t-1",
            title: "复习高数",
            blockStart: LocalDateTime(year: 2026, month: 3, day: 2, hour: 16, minute: 30),
            blockMinutes: 60,
            updatedAt: 1
        )
        let snap = makeSnapshot(courses: [c1, exam], events: [timedEvent], tasks: [taskBlock])
        let t0700 = LocalDateTime(year: 2026, month: 3, day: 2, hour: 7, minute: 0).toDate(in: tz)
        let expectedMidnight = LocalDateTime(year: 2026, month: 3, day: 3, hour: 0, minute: 2).toDate(in: tz)

        // Reminders enabled only -> midnightRollover (no preClassLeadWindow / class / exam / shift / block wakeups).
        let planReminders = BackgroundRefreshPlanner.nextRefreshDate(
            snapshot: snap,
            now: t0700,
            capabilities: BackgroundRefreshCapabilities(remindersEnabled: true),
            timeZone: tz
        )
        #expect(planReminders?.reason == .midnightRollover)
        #expect(planReminders?.earliestBeginDate == expectedMidnight)

        // Widget rollover only -> midnightRollover.
        let planWidget = BackgroundRefreshPlanner.nextRefreshDate(
            snapshot: snap,
            now: t0700,
            capabilities: BackgroundRefreshCapabilities(needsWidgetMidnightRollover: true),
            timeZone: tz
        )
        #expect(planWidget?.reason == .midnightRollover)
        #expect(planWidget?.earliestBeginDate == expectedMidnight)

        // Grade check only -> +12h normal, +24h in Low Power Mode.
        let t1400 = LocalDateTime(year: 2026, month: 3, day: 2, hour: 14, minute: 0).toDate(in: tz)
        let planGradeNormal = BackgroundRefreshPlanner.nextRefreshDate(
            snapshot: snap,
            now: t1400,
            capabilities: BackgroundRefreshCapabilities(needsGradeCheck: true),
            timeZone: tz
        )
        #expect(planGradeNormal?.reason == .gradeCheck)
        #expect(planGradeNormal?.earliestBeginDate == t1400.addingTimeInterval(12 * 3600))

        let planGradeLowPower = BackgroundRefreshPlanner.nextRefreshDate(
            snapshot: snap,
            now: t1400,
            capabilities: BackgroundRefreshCapabilities(needsGradeCheck: true),
            timeZone: tz,
            isLowPowerOrThrottled: true
        )
        #expect(planGradeLowPower?.reason == .gradeCheck)
        #expect(planGradeLowPower?.earliestBeginDate == t1400.addingTimeInterval(24 * 3600))

        // Combined reminders + grade check: at 14:00, midnight (10h2m) is earlier than grade check (12h).
        let planCombinedAfternoon = BackgroundRefreshPlanner.nextRefreshDate(
            snapshot: snap,
            now: t1400,
            capabilities: BackgroundRefreshCapabilities(remindersEnabled: true, needsGradeCheck: true),
            timeZone: tz
        )
        #expect(planCombinedAfternoon?.reason == .midnightRollover)
        #expect(planCombinedAfternoon?.earliestBeginDate == expectedMidnight)

        // Combined reminders + grade check: at 07:00, grade check (19:00, +12h) is earlier than midnight (00:02).
        let planCombinedMorning = BackgroundRefreshPlanner.nextRefreshDate(
            snapshot: snap,
            now: t0700,
            capabilities: BackgroundRefreshCapabilities(remindersEnabled: true, needsGradeCheck: true),
            timeZone: tz
        )
        #expect(planCombinedMorning?.reason == .gradeCheck)
        #expect(planCombinedMorning?.earliestBeginDate == t0700.addingTimeInterval(12 * 3600))
    }

    @Test("BackgroundRefreshPlanner with active Live Activity aligns to class boundaries, low-power, and backoff")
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
        let timedEvent = Event(
            id: "ev-1",
            title: "社团例会",
            start: LocalDateTime(year: 2026, month: 3, day: 2, hour: 15, minute: 0),
            end: LocalDateTime(year: 2026, month: 3, day: 2, hour: 16, minute: 0),
            updatedAt: 1
        )
        let taskBlock = GokeTask(
            id: "t-1",
            title: "自习时间块",
            blockStart: LocalDateTime(year: 2026, month: 3, day: 2, hour: 16, minute: 30),
            blockMinutes: 60,
            updatedAt: 1
        )
        let snap = makeSnapshot(courses: [c1], events: [timedEvent], tasks: [taskBlock])
        let liveCaps = BackgroundRefreshCapabilities(hasActiveLiveActivity: true)

        // 1. Before lead window (07:00) with active Live Activity -> preClassLeadWindow at 07:45
        let t0700 = LocalDateTime(year: 2026, month: 3, day: 2, hour: 7, minute: 0).toDate(in: tz)
        let planLead = BackgroundRefreshPlanner.nextRefreshDate(
            snapshot: snap,
            now: t0700,
            capabilities: liveCaps,
            timeZone: tz
        )
        #expect(planLead?.reason == .preClassLeadWindow)
        #expect(
            planLead?.earliestBeginDate
                == LocalDateTime(year: 2026, month: 3, day: 2, hour: 7, minute: 45).toDate(in: tz)
        )

        // 2. In progress (09:00) -> classEndTransition at 10:05
        let t0900 = LocalDateTime(year: 2026, month: 3, day: 2, hour: 9, minute: 0).toDate(in: tz)
        let planEnd = BackgroundRefreshPlanner.nextRefreshDate(
            snapshot: snap,
            now: t0900,
            capabilities: liveCaps,
            timeZone: tz
        )
        #expect(planEnd?.reason == .classEndTransition)
        #expect(
            planEnd?.earliestBeginDate
                == LocalDateTime(year: 2026, month: 3, day: 2, hour: 10, minute: 5).toDate(in: tz)
        )

        // 3. Low Power Mode enforces 30m minimum interval on near transitions (09:50 -> 10:20 instead of 10:05)
        let t0950 = LocalDateTime(year: 2026, month: 3, day: 2, hour: 9, minute: 50).toDate(in: tz)
        let planLowPowerMin = BackgroundRefreshPlanner.nextRefreshDate(
            snapshot: snap,
            now: t0950,
            capabilities: liveCaps,
            timeZone: tz,
            isLowPowerOrThrottled: true
        )
        #expect(planLowPowerMin?.reason == .classEndTransition)
        #expect(planLowPowerMin?.earliestBeginDate == t0950.addingTimeInterval(30 * 60))

        // 4. After all classes finish (14:00), timed events & task blocks do NOT emit candidates -> nil
        let t1400 = LocalDateTime(year: 2026, month: 3, day: 2, hour: 14, minute: 0).toDate(in: tz)
        #expect(
            BackgroundRefreshPlanner.nextRefreshDate(
                snapshot: snap,
                now: t1400,
                capabilities: liveCaps,
                timeZone: tz
            ) == nil
        )

        // 5. Exponential backoff overrides closer class boundary
        let planBackoff = BackgroundRefreshPlanner.nextRefreshDate(
            snapshot: snap,
            now: t0900,
            capabilities: liveCaps,
            timeZone: tz,
            consecutiveFailures: 4  // 15m * 2^3 = 120m > 65m until class end
        )
        #expect(planBackoff?.reason == .failureBackoff)
        #expect(planBackoff?.earliestBeginDate == t0900.addingTimeInterval(120 * 60))

        // 6. Backoff caps at maxBackoffSeconds (6h)
        let planMaxBackoff = BackgroundRefreshPlanner.nextRefreshDate(
            snapshot: snap,
            now: t0900,
            capabilities: liveCaps,
            timeZone: tz,
            consecutiveFailures: 10
        )
        #expect(planMaxBackoff?.reason == .failureBackoff)
        #expect(planMaxBackoff?.earliestBeginDate == t0900.addingTimeInterval(6 * 3600))
    }

    @Test("AppSettings.hasAnyReminderEnabled reflects all reminder flags")
    func appSettingsReminderFlagAggregation() {
        let allDisabled = AppSettings(
            remindCourse: false,
            remindExam: false,
            remindTask: false,
            remindEvent: false,
            dailyDigest: false
        )
        #expect(!allDisabled.hasAnyReminderEnabled)

        var withCourse = allDisabled
        withCourse.remindCourse = true
        #expect(withCourse.hasAnyReminderEnabled)

        var withDigest = allDisabled
        withDigest.dailyDigest = true
        #expect(withDigest.hasAnyReminderEnabled)

        var withEveningDigest = allDisabled
        withEveningDigest.eveningDigest = true
        #expect(withEveningDigest.hasAnyReminderEnabled)
    }

    @Test("BackgroundRefreshPlanner.nextMaintenanceDate gates on active capabilities, 20h throttle, and force")
    func maintenancePlannerGatingAndThrottle() {
        let t0100 = LocalDateTime(year: 2026, month: 3, day: 2, hour: 1, minute: 0).toDate(in: tz)
        let t0300 = LocalDateTime(year: 2026, month: 3, day: 2, hour: 3, minute: 0).toDate(in: tz)
        let t1000 = LocalDateTime(year: 2026, month: 3, day: 2, hour: 10, minute: 0).toDate(in: tz)
        let nextDay0300 = LocalDateTime(year: 2026, month: 3, day: 3, hour: 3, minute: 0).toDate(in: tz)

        // 1. Inactive capabilities always return nil (even with force: true).
        #expect(!BackgroundMaintenanceCapabilities.none.hasAnyActive)
        #expect(
            BackgroundRefreshPlanner.nextMaintenanceDate(
                now: t1000,
                capabilities: .none,
                timeZone: tz
            ) == nil
        )
        #expect(
            BackgroundRefreshPlanner.nextMaintenanceDate(
                now: t1000,
                capabilities: .none,
                timeZone: tz,
                force: true
            ) == nil
        )

        // 2. Auto-backup enabled -> returns next 03:00 (same day when before 03:00, next day at/after 03:00).
        let backupOnly = BackgroundMaintenanceCapabilities(autoBackupEnabled: true)
        #expect(backupOnly.hasAnyActive)
        #expect(
            BackgroundRefreshPlanner.nextMaintenanceDate(
                now: t0100,
                capabilities: backupOnly,
                timeZone: tz
            ) == t0300
        )
        #expect(
            BackgroundRefreshPlanner.nextMaintenanceDate(
                now: t0300,
                capabilities: backupOnly,
                timeZone: tz
            ) == nextDay0300
        )
        #expect(
            BackgroundRefreshPlanner.nextMaintenanceDate(
                now: t1000,
                capabilities: backupOnly,
                timeZone: tz
            ) == nextDay0300
        )

        // 3. EventKit course sync enabled -> returns next 03:00.
        let calendarOnly = BackgroundMaintenanceCapabilities(eventKitCourseSyncEnabled: true)
        #expect(calendarOnly.hasAnyActive)
        #expect(
            BackgroundRefreshPlanner.nextMaintenanceDate(
                now: t1000,
                capabilities: calendarOnly,
                timeZone: tz
            ) == nextDay0300
        )

        // 4. 20-hour throttle suppresses rescheduling when force is false.
        let tenHoursAgo = t1000.addingTimeInterval(-10 * 3600)
        #expect(
            BackgroundRefreshPlanner.nextMaintenanceDate(
                now: t1000,
                lastMaintenanceAt: tenHoursAgo,
                capabilities: backupOnly,
                timeZone: tz
            ) == nil
        )

        // 5. Exactly 20 hours elapsed allows scheduling again.
        let twentyHoursAgo = t1000.addingTimeInterval(-20 * 3600)
        #expect(
            BackgroundRefreshPlanner.nextMaintenanceDate(
                now: t1000,
                lastMaintenanceAt: twentyHoursAgo,
                capabilities: backupOnly,
                timeZone: tz
            ) == nextDay0300
        )

        // 6. force: true overrides the 20-hour throttle when a capability is active.
        #expect(
            BackgroundRefreshPlanner.nextMaintenanceDate(
                now: t1000,
                lastMaintenanceAt: tenHoursAgo,
                capabilities: calendarOnly,
                timeZone: tz,
                force: true
            ) == nextDay0300
        )
    }
}
