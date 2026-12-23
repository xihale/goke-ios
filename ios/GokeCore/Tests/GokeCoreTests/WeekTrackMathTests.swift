import Foundation
import Testing
@testable import GokeCore

@Suite("WeekTrackMath Deterministic Geometry & Segment Operations")
struct WeekTrackMathTests {

    @Test("weeksToSegments merges contiguous weeks and preserves disjoint points")
    func weeksToSegments() {
        #expect(WeekTrackMath.weeksToSegments([]).isEmpty)
        #expect(WeekTrackMath.weeksToSegments([5]) == [5...5])
        #expect(WeekTrackMath.weeksToSegments([3, 1, 2, 7, 9, 8, 12]) == [1...3, 7...9, 12...12])
        #expect(WeekTrackMath.weeksToSegments(WeekSets.all(16)) == [1...16])
    }

    @Test("toggleWeekPoint adds absent weeks and removes present weeks")
    func toggleWeekPoint() {
        let initial: Set<Int> = [1, 2, 5]
        #expect(WeekTrackMath.toggleWeekPoint(initial, week: 3) == [1, 2, 3, 5])
        #expect(WeekTrackMath.toggleWeekPoint(initial, week: 2) == [1, 5])
    }

    @Test("applyDragRange adds or removes ranges regardless of drag direction")
    func applyDragRange() {
        let base: Set<Int> = [1, 2, 8, 9]
        #expect(
            WeekTrackMath.applyDragRange(baseWeeks: base, startWeek: 4, endWeek: 6, adding: true)
                == [1, 2, 4, 5, 6, 8, 9]
        )
        #expect(
            WeekTrackMath.applyDragRange(baseWeeks: base, startWeek: 6, endWeek: 4, adding: true)
                == [1, 2, 4, 5, 6, 8, 9]
        )
        #expect(
            WeekTrackMath.applyDragRange(baseWeeks: Set(1...10), startWeek: 7, endWeek: 4, adding: false)
                == [1, 2, 3, 8, 9, 10]
        )
    }

    @Test("adjustSegmentEndpoint shrinks, clamps, extends, and merges with neighbors")
    func adjustSegmentEndpoint() {
        let weeks: Set<Int> = [2, 3, 4, 5, 9, 10]
        // Shrink start of 2...5 to 4
        #expect(
            WeekTrackMath.adjustSegmentEndpoint(weeks: weeks, segment: 2...5, draggingStart: true, targetWeek: 4)
                == [4, 5, 9, 10]
        )
        // Clamp start at opposite endpoint when dragged past end
        #expect(
            WeekTrackMath.adjustSegmentEndpoint(weeks: weeks, segment: 2...5, draggingStart: true, targetWeek: 8)
                == [5, 9, 10]
        )
        // Clamp end at opposite endpoint when dragged past start
        #expect(
            WeekTrackMath.adjustSegmentEndpoint(weeks: weeks, segment: 2...5, draggingStart: false, targetWeek: 1)
                == [2, 9, 10]
        )
        // Extend end of 2...5 to 8 so it merges with 9...10
        let extended = WeekTrackMath.adjustSegmentEndpoint(
            weeks: weeks,
            segment: 2...5,
            draggingStart: false,
            targetWeek: 8
        )
        #expect(extended == Set(2...10))
        #expect(WeekTrackMath.weeksToSegments(extended) == [2...10])
    }

    @Test("weeksUntilMonthEnd includes only same-month weeks from anchor onward")
    func weeksUntilMonthEnd() {
        let sem = Semester(
            id: "sem-1",
            name: "2026秋",
            week1Monday: LocalDate(year: 2026, month: 9, day: 7),
            totalWeeks: 20,
            updatedAt: 1
        )
        let cal = SemesterCalendar(semester: sem)
        // Anchor is Monday Sep 7 (week 1): Sep 7 (w1), Sep 14 (w2), Sep 21 (w3), Sep 28 (w4)
        let weeks = WeekTrackMath.weeksUntilMonthEnd(
            calendar: cal,
            anchorDate: LocalDate(year: 2026, month: 9, day: 7),
            totalWeeks: 20
        )
        #expect(weeks == [1, 2, 3, 4])
        #expect(
            WeekTrackMath.weeksUntilMonthEnd(
                calendar: cal,
                anchorDate: LocalDate(year: 2026, month: 9, day: 7),
                totalWeeks: 0
            ).isEmpty
        )
    }

    @Test("weekToX and xToWeek round-trip and clamp boundaries")
    func coordinateMapping() {
        let startX = 20.0
        let endX = 210.0
        for w in 1...20 {
            let x = WeekTrackMath.weekToX(week: w, trackStartX: startX, trackEndX: endX, minWeek: 1, maxWeek: 20)
            let back = WeekTrackMath.xToWeek(x: x, trackStartX: startX, trackEndX: endX, minWeek: 1, maxWeek: 20)
            #expect(back == w)
        }
        // Clamping outside track bounds
        #expect(WeekTrackMath.xToWeek(x: -50.0, trackStartX: startX, trackEndX: endX, minWeek: 1, maxWeek: 20) == 1)
        #expect(WeekTrackMath.xToWeek(x: 999.0, trackStartX: startX, trackEndX: endX, minWeek: 1, maxWeek: 20) == 20)
        // Single-week degenerate track centers at midpoint
        #expect(WeekTrackMath.weekToX(week: 1, trackStartX: 10.0, trackEndX: 90.0, minWeek: 1, maxWeek: 1) == 50.0)
        #expect(
            WeekTrackMath.weekToXFloat(week: 1.0, trackStartX: 10.0, trackEndX: 90.0, minWeek: 1.0, maxWeek: 1.0)
                == 50.0
        )
        #expect(WeekTrackMath.xToWeekFloat(x: 50.0, trackStartX: 10.0, trackEndX: 90.0, minWeek: 1, maxWeek: 1) == 1.0)
    }

    @Test("applyMagneticDetent fixes integers, pulls nearby values, and is strictly monotonic")
    func magneticDetent() {
        for w in 1...10 {
            let d = WeekTrackMath.applyMagneticDetent(rawWeek: Double(w), minWeek: 1, maxWeek: 10, strength: 0.28)
            #expect(abs(d - Double(w)) < 1e-9)
        }
        // Slightly above integer 3 should be pulled closer to 3 than raw value
        let pulled = WeekTrackMath.applyMagneticDetent(rawWeek: 3.15, minWeek: 1, maxWeek: 10, strength: 0.28)
        #expect(pulled > 3.0 && pulled < 3.15)
        // Strictly monotonic across [1, 10]
        var prev = 0.0
        for step in 0...900 {
            let raw = 1.0 + Double(step) * 0.01
            let val = WeekTrackMath.applyMagneticDetent(rawWeek: raw, minWeek: 1, maxWeek: 10, strength: 0.35)
            #expect(val > prev)
            prev = val
        }
    }

    @Test("rubberBandOffset is zero inside bounds and asymptotically bounded outside")
    func rubberBandOffset() {
        #expect(WeekTrackMath.rubberBandOffset(x: 50.0, minX: 10.0, maxX: 100.0, maxOvershoot: 12.0) == 0.0)
        let left = WeekTrackMath.rubberBandOffset(x: -40.0, minX: 10.0, maxX: 100.0, maxOvershoot: 12.0)
        let right = WeekTrackMath.rubberBandOffset(x: 200.0, minX: 10.0, maxX: 100.0, maxOvershoot: 12.0)
        #expect(left < 0.0 && left > -12.0)
        #expect(right > 0.0 && right < 12.0)
        #expect(WeekTrackMath.rubberBandOffset(x: -50.0, minX: 10.0, maxX: 100.0, maxOvershoot: 0.0) == 0.0)
    }

    @Test("hitTestEndpoint ignores single-week points and selects closest multi-week handle")
    func hitTestEndpoint() {
        let segments: [ClosedRange<Int>] = [2...2, 5...10, 14...18]
        let startX = 0.0
        let endX = 190.0  // 10pt per week for 1...20
        // Single-week point at week 2 (x = 10) must not match
        let singleHit = WeekTrackMath.hitTestEndpoint(
            x: 10.0,
            segments: segments,
            trackStartX: startX,
            trackEndX: endX,
            minWeek: 1,
            maxWeek: 20,
            hitRadius: 15.0
        )
        #expect(singleHit == nil)

        // Start handle of 5...10 is at x = 40
        let startHit = WeekTrackMath.hitTestEndpoint(
            x: 42.0,
            segments: segments,
            trackStartX: startX,
            trackEndX: endX,
            minWeek: 1,
            maxWeek: 20,
            hitRadius: 15.0
        )
        #expect(startHit == WeekSegmentHandle(segment: 5...10, isStart: true))

        // End handle of 14...18 is at x = 170
        let endHit = WeekTrackMath.hitTestEndpoint(
            x: 165.0,
            segments: segments,
            trackStartX: startX,
            trackEndX: endX,
            minWeek: 1,
            maxWeek: 20,
            hitRadius: 15.0
        )
        #expect(endHit == WeekSegmentHandle(segment: 14...18, isStart: false))

        // Far from all handles
        let miss = WeekTrackMath.hitTestEndpoint(
            x: 110.0,
            segments: segments,
            trackStartX: startX,
            trackEndX: endX,
            minWeek: 1,
            maxWeek: 20,
            hitRadius: 10.0
        )
        #expect(miss == nil)
    }
}
