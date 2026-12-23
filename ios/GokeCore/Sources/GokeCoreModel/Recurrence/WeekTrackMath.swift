import Foundation

/// Hit-test result for a multi-week segment endpoint handle on `WeekRangeTrack`.
public struct WeekSegmentHandle: Sendable, Equatable, Hashable {
    public let segment: ClosedRange<Int>
    public let isStart: Bool

    public init(segment: ClosedRange<Int>, isStart: Bool) {
        self.segment = segment
        self.isStart = isStart
    }
}

/// Pure, stateless math helpers for `WeekRangeTrack` and `WeekScrubberBar`.
/// Mirrors Android `WeekTrackMath` in `WeekTrack.kt` for cross-platform parity.
public enum WeekTrackMath {
    /// Converts a set of week numbers into sorted contiguous ranges (`lowerBound == upperBound` is a point,
    /// `lowerBound < upperBound` is a line segment).
    public static func weeksToSegments(_ weeks: Set<Int>) -> [ClosedRange<Int>] {
        guard !weeks.isEmpty else { return [] }
        let sorted = weeks.sorted()
        var result: [ClosedRange<Int>] = []
        var start = sorted[0]
        var end = start
        for cur in sorted.dropFirst() {
            if cur == end + 1 {
                end = cur
            } else {
                result.append(start...end)
                start = cur
                end = cur
            }
        }
        result.append(start...end)
        return result
    }

    /// Toggles a single week point on or off.
    public static func toggleWeekPoint(_ weeks: Set<Int>, week: Int) -> Set<Int> {
        var next = weeks
        if next.contains(week) {
            next.remove(week)
        } else {
            next.insert(week)
        }
        return next
    }

    /// Applies a horizontal drag range from `startWeek` to `endWeek`, either adding or removing weeks.
    public static func applyDragRange(
        baseWeeks: Set<Int>,
        startWeek: Int,
        endWeek: Int,
        adding: Bool
    ) -> Set<Int> {
        let lo = min(startWeek, endWeek)
        let hi = max(startWeek, endWeek)
        let range = Set(lo...hi)
        return adding ? baseWeeks.union(range) : baseWeeks.subtracting(range)
    }

    /// Moves either the start or end endpoint of `segment` to `targetWeek`.
    /// Allows shrinking down to 1 week (clamped at the opposite endpoint) or extending/merging with neighbors.
    public static func adjustSegmentEndpoint(
        weeks: Set<Int>,
        segment: ClosedRange<Int>,
        draggingStart: Bool,
        targetWeek: Int
    ) -> Set<Int> {
        let without = weeks.subtracting(segment)
        let adjusted: ClosedRange<Int>
        if draggingStart {
            let newStart = min(targetWeek, segment.upperBound)
            adjusted = newStart...segment.upperBound
        } else {
            let newEnd = max(targetWeek, segment.lowerBound)
            adjusted = segment.lowerBound...newEnd
        }
        return without.union(adjusted)
    }

    /// Returns all weeks `w` in `anchorWeek...totalWeeks` where `calendar.dateOf(week: w, dayOfWeek: dow)`
    /// falls in the same year and month as `anchorDate`, always including `anchorWeek`.
    public static func weeksUntilMonthEnd(
        calendar: SemesterCalendar,
        anchorDate: LocalDate,
        totalWeeks: Int
    ) -> Set<Int> {
        guard totalWeeks > 0 else { return [] }
        let anchorWeek = min(max(calendar.weekOf(anchorDate), 1), totalWeeks)
        let targetYear = anchorDate.year
        let targetMonth = anchorDate.month
        let dow = anchorDate.dayOfWeek
        var result: Set<Int> = [anchorWeek]
        for w in anchorWeek...totalWeeks {
            let d = calendar.dateOf(week: w, dayOfWeek: dow)
            if d.year == targetYear && d.month == targetMonth {
                result.insert(w)
            }
        }
        return result
    }

    /// Maps a continuous week value to an x-coordinate on `[trackStartX, trackEndX]`.
    public static func weekToXFloat(
        week: Double,
        trackStartX: Double,
        trackEndX: Double,
        minWeek: Double,
        maxWeek: Double
    ) -> Double {
        if minWeek >= maxWeek {
            return (trackStartX + trackEndX) * 0.5
        }
        let fraction = (week - minWeek) / (maxWeek - minWeek)
        return trackStartX + fraction * (trackEndX - trackStartX)
    }

    /// Maps an x-coordinate on `[trackStartX, trackEndX]` to a clamped continuous week value in `[minWeek, maxWeek]`.
    public static func xToWeekFloat(
        x: Double,
        trackStartX: Double,
        trackEndX: Double,
        minWeek: Int,
        maxWeek: Int
    ) -> Double {
        if minWeek >= maxWeek || trackEndX <= trackStartX {
            return Double(minWeek)
        }
        let rawFraction = (x - trackStartX) / (trackEndX - trackStartX)
        let fraction = min(max(rawFraction, 0.0), 1.0)
        return Double(minWeek) + fraction * Double(maxWeek - minWeek)
    }

    /// Smooth C-infinity magnetic pull toward integer week ticks.
    /// Slope at integer ticks is `1 - strength` (subtle cling); slope at half-week midpoints is
    /// `1 + strength` (crisp release over the crest). Strictly monotonic for `0 <= strength < 1`.
    public static func applyMagneticDetent(
        rawWeek: Double,
        minWeek: Int,
        maxWeek: Int,
        strength: Double = 0.28
    ) -> Double {
        if minWeek >= maxWeek {
            return Double(minWeek)
        }
        let clamped = min(max(rawWeek, Double(minWeek)), Double(maxWeek))
        let nearest = min(max(Int(clamped.rounded()), minWeek), maxWeek)
        let delta = clamped - Double(nearest)
        return Double(nearest) + delta - strength * (sin(2.0 * Double.pi * delta) / (2.0 * Double.pi))
    }

    /// Signed rubber-band overshoot offset outside `[minX, maxX]`, asymptotically bounded by
    /// `maxOvershoot`. Returns `0.0` inside `[minX, maxX]`.
    public static func rubberBandOffset(
        x: Double,
        minX: Double,
        maxX: Double,
        maxOvershoot: Double
    ) -> Double {
        guard maxOvershoot > 0.0 else { return 0.0 }
        let lo = min(minX, maxX)
        let hi = max(minX, maxX)
        if x < lo {
            let over = lo - x
            return -maxOvershoot * (1.0 - exp(-over / (maxOvershoot * 3.0)))
        } else if x > hi {
            let over = x - hi
            return maxOvershoot * (1.0 - exp(-over / (maxOvershoot * 3.0)))
        } else {
            return 0.0
        }
    }

    /// Maps an integer week number to an x-coordinate on `[trackStartX, trackEndX]`.
    public static func weekToX(
        week: Int,
        trackStartX: Double,
        trackEndX: Double,
        minWeek: Int,
        maxWeek: Int
    ) -> Double {
        if minWeek >= maxWeek {
            return (trackStartX + trackEndX) * 0.5
        }
        let fraction = Double(week - minWeek) / Double(maxWeek - minWeek)
        return trackStartX + fraction * (trackEndX - trackStartX)
    }

    /// Maps an x-coordinate on `[trackStartX, trackEndX]` to the nearest clamped integer week in `[minWeek, maxWeek]`.
    public static func xToWeek(
        x: Double,
        trackStartX: Double,
        trackEndX: Double,
        minWeek: Int,
        maxWeek: Int
    ) -> Int {
        if minWeek >= maxWeek || trackEndX <= trackStartX {
            return minWeek
        }
        let rawFraction = (x - trackStartX) / (trackEndX - trackStartX)
        let fraction = min(max(rawFraction, 0.0), 1.0)
        return minWeek + Int((fraction * Double(maxWeek - minWeek)).rounded())
    }

    /// Hit-tests the left/right endpoint handles of multi-week segments within `hitRadius`.
    /// Returns the closest matching handle, or `nil` if none match.
    public static func hitTestEndpoint(
        x: Double,
        segments: [ClosedRange<Int>],
        trackStartX: Double,
        trackEndX: Double,
        minWeek: Int,
        maxWeek: Int,
        hitRadius: Double
    ) -> WeekSegmentHandle? {
        var best: WeekSegmentHandle?
        var bestDist = hitRadius
        for seg in segments {
            if seg.lowerBound >= seg.upperBound { continue }
            if (minWeek...maxWeek).contains(seg.lowerBound) {
                let startX = weekToX(
                    week: seg.lowerBound,
                    trackStartX: trackStartX,
                    trackEndX: trackEndX,
                    minWeek: minWeek,
                    maxWeek: maxWeek
                )
                let dist = abs(x - startX)
                if dist <= bestDist {
                    bestDist = dist
                    best = WeekSegmentHandle(segment: seg, isStart: true)
                }
            }
            if (minWeek...maxWeek).contains(seg.upperBound) {
                let endX = weekToX(
                    week: seg.upperBound,
                    trackStartX: trackStartX,
                    trackEndX: trackEndX,
                    minWeek: minWeek,
                    maxWeek: maxWeek
                )
                let dist = abs(x - endX)
                if dist <= bestDist {
                    bestDist = dist
                    best = WeekSegmentHandle(segment: seg, isStart: false)
                }
            }
        }
        return best
    }
}
