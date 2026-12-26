import Foundation
import GokeCoreModel
import Testing

@Suite("Widget Timeline Transitions")
struct WidgetTimelineTransitionsTests {
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let monday = LocalDate(year: 2026, month: 9, day: 14)

    private func makeSemester(periods: [PeriodTime] = GdutPeriods.default) -> Semester {
        Semester(
            id: "sem-1",
            name: "2026 Fall",
            week1Monday: monday,
            totalWeeks: 18,
            periods: periods,
            isCurrent: true
        )
    }

    @Test("Boundary-only scope [.weekLayout, .intraDayBoundaries] emits exact boundaries and midnight without ticks")
    func boundaryOnlyScopeEmitsExactBoundariesAndMidnight() {
        let sem = makeSemester()
        let morningCourse = Course(
            id: "c-1",
            semesterId: sem.id,
            name: "Algorithms",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1],
            startTime: "08:30",
            endTime: "10:05"
        )
        let afternoonCourse = Course(
            id: "c-2",
            semesterId: sem.id,
            name: "Operating Systems",
            dayOfWeek: 1,
            startPeriod: 5,
            endPeriod: 6,
            weeks: [1],
            startTime: "14:00",
            endTime: "15:35"
        )
        let snapshot = AppSnapshot(semesters: [sem], courses: [morningCourse, afternoonCourse])

        // 08:45 is 15 minutes into morningCourse (08:30–10:05).
        let nowLocal = monday.atTime(LocalTime(hour: 8, minute: 45))
        let now = nowLocal.toDate(in: utc)

        let transitions = WidgetTimelineTransitions.compute(
            now: now,
            liveSnapshot: snapshot,
            settings: .default,
            scope: [.weekLayout, .intraDayBoundaries],
            timeZone: utc
        )

        let expected: [Date] = [
            // Morning class end boundary
            monday.atTime(LocalTime(hour: 10, minute: 5)).toDate(in: utc),
            // Afternoon class start & end boundaries
            monday.atTime(LocalTime(hour: 14, minute: 0)).toDate(in: utc),
            monday.atTime(LocalTime(hour: 15, minute: 35)).toDate(in: utc),
            // Midnight rollover
            monday.addingDays(1).atStartOfDay().toDate(in: utc),
        ]

        #expect(transitions == expected)
    }

    @Test("Combined scope [.nextUp, .intraDayBoundaries, .ongoingProgressTicks] emits ticks, boundaries, and midnight")
    func combinedScopeEmitsBoundariesOngoingTicksAndMidnight() {
        let sem = makeSemester()
        let morningCourse = Course(
            id: "c-1",
            semesterId: sem.id,
            name: "Algorithms",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1],
            startTime: "08:30",
            endTime: "10:05"
        )
        let afternoonCourse = Course(
            id: "c-2",
            semesterId: sem.id,
            name: "Operating Systems",
            dayOfWeek: 1,
            startPeriod: 5,
            endPeriod: 6,
            weeks: [1],
            startTime: "14:00",
            endTime: "15:35"
        )
        let snapshot = AppSnapshot(semesters: [sem], courses: [morningCourse, afternoonCourse])

        // 08:45 is 15 minutes into morningCourse (08:30–10:05).
        let nowLocal = monday.atTime(LocalTime(hour: 8, minute: 45))
        let now = nowLocal.toDate(in: utc)

        let transitions = WidgetTimelineTransitions.compute(
            now: now,
            liveSnapshot: snapshot,
            settings: .default,
            scope: [.nextUp, .intraDayBoundaries, .ongoingProgressTicks],
            timeZone: utc
        )

        let expected: [Date] = [
            // 15-min ongoing ticks during 08:30–10:05 (capped at 4 ticks and < end - 60s)
            monday.atTime(LocalTime(hour: 9, minute: 0)).toDate(in: utc),
            monday.atTime(LocalTime(hour: 9, minute: 15)).toDate(in: utc),
            monday.atTime(LocalTime(hour: 9, minute: 30)).toDate(in: utc),
            monday.atTime(LocalTime(hour: 9, minute: 45)).toDate(in: utc),
            // Morning class end boundary
            monday.atTime(LocalTime(hour: 10, minute: 5)).toDate(in: utc),
            // Afternoon class start & end boundaries
            monday.atTime(LocalTime(hour: 14, minute: 0)).toDate(in: utc),
            monday.atTime(LocalTime(hour: 15, minute: 35)).toDate(in: utc),
            // Midnight rollover
            monday.addingDays(1).atStartOfDay().toDate(in: utc),
        ]

        #expect(transitions == expected)
        #expect(WidgetTimelineScope.all.contains(.intraDayBoundaries))
        #expect(WidgetTimelineScope.all.contains(.ongoingProgressTicks))

        // Verify CourseProgress.phase advances across ticks and flips to .finished at the class end boundary.
        let courseStart = monday.atTime(LocalTime(hour: 8, minute: 30))
        let courseEnd = monday.atTime(LocalTime(hour: 10, minute: 5))
        let phaseAtNow = CourseProgress.phase(start: courseStart, end: courseEnd, now: nowLocal)
        let phaseAtFirstTick = CourseProgress.phase(
            start: courseStart,
            end: courseEnd,
            now: LocalDateTime.fromDate(transitions[0], in: utc)
        )
        let phaseAtEnd = CourseProgress.phase(
            start: courseStart,
            end: courseEnd,
            now: LocalDateTime.fromDate(transitions[4], in: utc)
        )

        guard case .ongoing(let p0) = phaseAtNow, case .ongoing(let p1) = phaseAtFirstTick else {
            Issue.record("Expected ongoing phases at now and first 15-min tick")
            return
        }
        #expect(p1 > p0)
        #expect(phaseAtEnd.isFinished)
    }

    @Test("Standalone .ongoingProgressTicks without .intraDayBoundaries emits only ongoing ticks and midnight")
    func ongoingProgressTicksAloneEmitsTicksAndMidnightOnly() {
        let sem = makeSemester()
        let morningCourse = Course(
            id: "c-1",
            semesterId: sem.id,
            name: "Algorithms",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1],
            startTime: "08:30",
            endTime: "10:05"
        )
        let afternoonCourse = Course(
            id: "c-2",
            semesterId: sem.id,
            name: "Operating Systems",
            dayOfWeek: 1,
            startPeriod: 5,
            endPeriod: 6,
            weeks: [1],
            startTime: "14:00",
            endTime: "15:35"
        )
        let snapshot = AppSnapshot(semesters: [sem], courses: [morningCourse, afternoonCourse])
        let now = monday.atTime(LocalTime(hour: 8, minute: 45)).toDate(in: utc)

        let transitions = WidgetTimelineTransitions.compute(
            now: now,
            liveSnapshot: snapshot,
            settings: .default,
            scope: [.ongoingProgressTicks],
            timeZone: utc
        )

        let expected: [Date] = [
            monday.atTime(LocalTime(hour: 9, minute: 0)).toDate(in: utc),
            monday.atTime(LocalTime(hour: 9, minute: 15)).toDate(in: utc),
            monday.atTime(LocalTime(hour: 9, minute: 30)).toDate(in: utc),
            monday.atTime(LocalTime(hour: 9, minute: 45)).toDate(in: utc),
            monday.addingDays(1).atStartOfDay().toDate(in: utc),
        ]

        #expect(transitions == expected)
    }

    @Test("Scope without intraday boundaries or ticks short-circuits to midnight rollover only")
    func weekLayoutWithoutIntraDayTransitionsReturnsOnlyMidnight() {
        let sem = makeSemester()
        let course = Course(
            id: "c-1",
            semesterId: sem.id,
            name: "Algorithms",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1],
            startTime: "08:30",
            endTime: "10:05"
        )
        let snapshot = AppSnapshot(semesters: [sem], courses: [course])
        let now = monday.atTime(LocalTime(hour: 8, minute: 45)).toDate(in: utc)

        let transitions = WidgetTimelineTransitions.compute(
            now: now,
            liveSnapshot: snapshot,
            settings: .default,
            scope: [.weekLayout],
            timeZone: utc
        )

        #expect(transitions == [monday.addingDays(1).atStartOfDay().toDate(in: utc)])
    }

    @Test("24-entry intraday cap prioritizes exact boundaries over 15-minute ongoing ticks")
    func intraDayCapPrioritizesExactBoundariesOverOngoingTicks() {
        let sem = makeSemester()
        // Ongoing course from 08:00 to 10:00 produces 4 ongoing ticks (08:30, 08:45, 09:00, 09:15) + 1 end boundary (10:00).
        var courses: [Course] = [
            Course(
                id: "c-ongoing",
                semesterId: sem.id,
                name: "Ongoing",
                dayOfWeek: 1,
                startPeriod: 1,
                endPeriod: 2,
                weeks: [1],
                startTime: "08:00",
                endTime: "10:00"
            )
        ]
        // Add 12 distinct future courses => 24 exact start/end boundaries, exhausting the 24-entry intraday budget.
        for idx in 0..<12 {
            let startHour = 10 + idx
            let hourStr = String(format: "%02d", startHour)
            courses.append(
                Course(
                    id: "c-future-\(idx)",
                    semesterId: sem.id,
                    name: "Course \(idx)",
                    dayOfWeek: 1,
                    startPeriod: 1,
                    endPeriod: 1,
                    weeks: [1],
                    startTime: "\(hourStr):10",
                    endTime: "\(hourStr):50"
                )
            )
        }
        let snapshot = AppSnapshot(semesters: [sem], courses: courses)
        let now = monday.atTime(LocalTime(hour: 8, minute: 15)).toDate(in: utc)
        let midnight = monday.addingDays(1).atStartOfDay().toDate(in: utc)

        let transitions = WidgetTimelineTransitions.compute(
            now: now,
            liveSnapshot: snapshot,
            settings: .default,
            scope: [.nextUp, .intraDayBoundaries, .ongoingProgressTicks],
            timeZone: utc
        )

        // 24 intraday entries + 1 midnight rollover = 25 total entries.
        #expect(transitions.count == WidgetTimelineTransitions.maxIntraDayEntries + 1)
        #expect(transitions.last == midnight)
        // Ongoing 15-min tick (08:30) was evicted in favor of exact class boundaries.
        let evictedTick = monday.atTime(LocalTime(hour: 8, minute: 30)).toDate(in: utc)
        #expect(!transitions.contains(evictedTick))
        #expect(transitions.contains(monday.atTime(LocalTime(hour: 10, minute: 0)).toDate(in: utc)))
    }
}
