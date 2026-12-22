import Foundation

// MARK: - Live Class / Dynamic Island Pure State Machine

/// Active phases for the day-session class Live Activity (`nil` resolved state = `.idle`).
public enum LiveClassPhase: String, Codable, Hashable, Sendable {
    case upcoming
    case inProgress
    case breakBetweenClasses
    case dayCompleted
}

/// Configuration for `LiveClassStateMachine` lead, break, and grace windows.
public struct LiveClassPolicy: Sendable, Equatable, Hashable {
    public var leadWindowMinutes: Int
    public var examLeadWindowMinutes: Int
    public var maxBreakWindowMinutes: Int
    public var dayCompletedGraceMinutes: Int

    public static let `default` = LiveClassPolicy()

    public init(
        leadWindowMinutes: Int = 45,
        examLeadWindowMinutes: Int = 60,
        maxBreakWindowMinutes: Int = 40,
        dayCompletedGraceMinutes: Int = 5
    ) {
        self.leadWindowMinutes = leadWindowMinutes
        self.examLeadWindowMinutes = examLeadWindowMinutes
        self.maxBreakWindowMinutes = maxBreakWindowMinutes
        self.dayCompletedGraceMinutes = dayCompletedGraceMinutes
    }
}

/// Pure resolved state for the day-session Live Activity & Dynamic Island.
public struct LiveClassResolvedState: Equatable, Hashable, Sendable {
    public let sessionDate: LocalDate
    public let weekNumber: Int
    public let phase: LiveClassPhase

    /// Active (or next-up during `.upcoming` / `.breakBetweenClasses`) course metadata.
    public let courseId: String
    public let courseName: String
    public let teacher: String
    public let room: String
    public let colorIndex: Int
    public let periodRangeText: String
    public let isExam: Bool

    /// Primary countdown/progress interval:
    /// - `.upcoming`: `leadStart...occ.start`
    /// - `.inProgress`: `occ.start...occ.end`
    /// - `.breakBetweenClasses`: `prev.end...next.start`
    /// - `.dayCompleted`: `prev.start...prev.end`
    public let intervalStart: LocalDateTime
    public let intervalEnd: LocalDateTime

    /// Actual boundaries of the target class (enables client-side rollover without background wake).
    public let courseStart: LocalDateTime
    public let courseEnd: LocalDateTime

    /// Secondary preview & task badge.
    public let nextCourseName: String?
    public let nextCourseRoom: String?
    public let nextCourseStartTime: String?
    public let pendingTaskCount: Int

    /// ActivityKit scheduling hints.
    public let staleAt: LocalDateTime?
    public let dismissalAt: LocalDateTime?
    public let relevanceScore: Double

    /// Stable per-day/per-course key for dismissal suppression (auto-clears on next class or next day).
    public var dismissalKey: String {
        "\(sessionDate):\(courseId)"
    }

    public init(
        sessionDate: LocalDate,
        weekNumber: Int,
        phase: LiveClassPhase,
        courseId: String,
        courseName: String,
        teacher: String,
        room: String,
        colorIndex: Int,
        periodRangeText: String,
        isExam: Bool,
        intervalStart: LocalDateTime,
        intervalEnd: LocalDateTime,
        courseStart: LocalDateTime,
        courseEnd: LocalDateTime,
        nextCourseName: String?,
        nextCourseRoom: String?,
        nextCourseStartTime: String?,
        pendingTaskCount: Int,
        staleAt: LocalDateTime?,
        dismissalAt: LocalDateTime?,
        relevanceScore: Double
    ) {
        self.sessionDate = sessionDate
        self.weekNumber = weekNumber
        self.phase = phase
        self.courseId = courseId
        self.courseName = courseName
        self.teacher = teacher
        self.room = room
        self.colorIndex = colorIndex
        self.periodRangeText = periodRangeText
        self.isExam = isExam
        self.intervalStart = intervalStart
        self.intervalEnd = intervalEnd
        self.courseStart = courseStart
        self.courseEnd = courseEnd
        self.nextCourseName = nextCourseName
        self.nextCourseRoom = nextCourseRoom
        self.nextCourseStartTime = nextCourseStartTime
        self.pendingTaskCount = pendingTaskCount
        self.staleAt = staleAt
        self.dismissalAt = dismissalAt
        self.relevanceScore = relevanceScore
    }
}

/// Pure 5-state lifecycle resolver (`upcoming`, `inProgress`, `breakBetweenClasses`, `dayCompleted`, `nil` = `idle`).
public enum LiveClassStateMachine {
    public static func resolve(
        snapshot: AppSnapshot,
        now: LocalDateTime,
        policy: LiveClassPolicy = .default,
        dismissedCourseKey: String? = nil
    ) -> LiveClassResolvedState? {
        let live = snapshot.live()
        guard let sem = live.currentSemester else { return nil }

        let today = now.date
        let todayOccurrences = CourseExpander.occurrences(
            semester: sem,
            courses: live.courses,
            exceptions: live.exceptions,
            from: today,
            to: today
        ).sorted { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            if lhs.end != rhs.end { return lhs.end < rhs.end }
            if lhs.course.isExam != rhs.course.isExam { return lhs.course.isExam }
            return lhs.course.id < rhs.course.id
        }

        guard !todayOccurrences.isEmpty else { return nil }

        // 1. In-progress class (prefer exams if overlapping).
        let activeMatches = todayOccurrences.filter { $0.start <= now && now < $0.end }
        if let active = activeMatches.first(where: { $0.course.isExam }) ?? activeMatches.first {
            let following = todayOccurrences.first { $0.start >= active.end }
            let pendingCount = TaskLogic.forOccurrence(
                live.tasks,
                semester: sem,
                courses: live.courses,
                exceptions: live.exceptions,
                occurrence: active,
                now: now
            ).count
            let state = buildState(
                occurrence: active,
                phase: .inProgress,
                intervalStart: active.start,
                intervalEnd: active.end,
                following: following,
                pendingTaskCount: pendingCount,
                staleAt: active.end,
                dismissalAt: nil,
                relevanceScore: active.course.isExam ? 100.0 : 80.0
            )
            return isDismissed(state, dismissedCourseKey: dismissedCourseKey) ? nil : state
        }

        let previous = todayOccurrences.last { $0.end <= now }
        let next = todayOccurrences.first { $0.start > now }

        // 2. Break between classes: prev ended <= maxBreakWindowMinutes ago AND next starts within maxBreakWindowMinutes of prev.end.
        if let prev = previous, let next = next {
            let breakDurationSeconds = prev.end.secondsUntil(next.start)
            let maxBreakSeconds = Int64(policy.maxBreakWindowMinutes * 60)
            if breakDurationSeconds >= 0 && breakDurationSeconds <= maxBreakSeconds {
                let pendingCount = TaskLogic.forOccurrence(
                    live.tasks,
                    semester: sem,
                    courses: live.courses,
                    exceptions: live.exceptions,
                    occurrence: next,
                    now: now
                ).count
                let state = buildState(
                    occurrence: next,
                    phase: .breakBetweenClasses,
                    intervalStart: prev.end,
                    intervalEnd: next.start,
                    following: next,
                    pendingTaskCount: pendingCount,
                    staleAt: next.start,
                    dismissalAt: nil,
                    relevanceScore: next.course.isExam ? 85.0 : 60.0
                )
                return isDismissed(state, dismissedCourseKey: dismissedCourseKey) ? nil : state
            }
        }

        // 3. Upcoming class within lead window (45m normal, 60m exam).
        if let next = next {
            let effectiveLeadMinutes = next.course.isExam ? policy.examLeadWindowMinutes : policy.leadWindowMinutes
            let secondsUntilStart = now.secondsUntil(next.start)
            if secondsUntilStart > 0 && secondsUntilStart <= Int64(effectiveLeadMinutes * 60) {
                let following = todayOccurrences.first { $0.start >= next.end }
                let pendingCount = TaskLogic.forOccurrence(
                    live.tasks,
                    semester: sem,
                    courses: live.courses,
                    exceptions: live.exceptions,
                    occurrence: next,
                    now: now
                ).count
                let isImminent = secondsUntilStart <= 15 * 60
                let relevance: Double
                if next.course.isExam {
                    relevance = isImminent ? 95.0 : 75.0
                } else {
                    relevance = isImminent ? 70.0 : 50.0
                }
                let leadStart = next.start.addingMinutes(-effectiveLeadMinutes)
                let state = buildState(
                    occurrence: next,
                    phase: .upcoming,
                    intervalStart: leadStart,
                    intervalEnd: next.start,
                    following: following,
                    pendingTaskCount: pendingCount,
                    staleAt: next.start,
                    dismissalAt: nil,
                    relevanceScore: relevance
                )
                return isDismissed(state, dismissedCourseKey: dismissedCourseKey) ? nil : state
            }
        }

        // 4. Day completed: last class of today just ended within grace window (default 5m).
        if let prev = previous, next == nil {
            let secondsSinceEnd = prev.end.secondsUntil(now)
            let graceSeconds = Int64(policy.dayCompletedGraceMinutes * 60)
            if secondsSinceEnd >= 0 && secondsSinceEnd < graceSeconds {
                let dismissalAt = prev.end.addingMinutes(policy.dayCompletedGraceMinutes)
                let state = buildState(
                    occurrence: prev,
                    phase: .dayCompleted,
                    intervalStart: prev.start,
                    intervalEnd: prev.end,
                    following: nil,
                    pendingTaskCount: 0,
                    staleAt: nil,
                    dismissalAt: dismissalAt,
                    relevanceScore: prev.course.isExam ? 20.0 : 15.0
                )
                return isDismissed(state, dismissedCourseKey: dismissedCourseKey) ? nil : state
            }
        }

        // 5. Idle.
        return nil
    }

    public static func dismissalKey(sessionDate: LocalDate, courseId: String) -> String {
        "\(sessionDate):\(courseId)"
    }

    public static func formattedVenue(for occurrence: CourseOccurrence) -> String {
        let baseRoom = occurrence.room.trimmingCharacters(in: .whitespacesAndNewlines)
        let isExam = occurrence.course.isExam || ExamTextHelper.isExamRemark(occurrence.course.name)
        guard isExam else { return baseRoom }
        if ExamTextHelper.extractExamSeat(from: baseRoom) == nil,
            let seat = ExamTextHelper.extractExamSeat(from: occurrence.course.note),
            !seat.isEmpty
        {
            return baseRoom.isEmpty ? "座位 \(seat)" : "\(baseRoom) · 座位 \(seat)"
        }
        return baseRoom
    }

    private static func isDismissed(
        _ state: LiveClassResolvedState,
        dismissedCourseKey: String?
    ) -> Bool {
        guard let key = dismissedCourseKey, !key.isEmpty else { return false }
        return state.dismissalKey == key
    }

    private static func buildState(
        occurrence: CourseOccurrence,
        phase: LiveClassPhase,
        intervalStart: LocalDateTime,
        intervalEnd: LocalDateTime,
        following: CourseOccurrence?,
        pendingTaskCount: Int,
        staleAt: LocalDateTime?,
        dismissalAt: LocalDateTime?,
        relevanceScore: Double
    ) -> LiveClassResolvedState {
        let periodRangeText =
            occurrence.startPeriod == occurrence.endPeriod
            ? "第\(occurrence.startPeriod)节"
            : "第\(occurrence.startPeriod)-\(occurrence.endPeriod)节"
        let nextTimeText: String? = following.map { occ in
            String(format: "%02d:%02d", occ.start.hour, occ.start.minute)
        }
        return LiveClassResolvedState(
            sessionDate: occurrence.date,
            weekNumber: occurrence.week,
            phase: phase,
            courseId: occurrence.course.id,
            courseName: occurrence.course.name,
            teacher: occurrence.course.teacher,
            room: formattedVenue(for: occurrence),
            colorIndex: occurrence.course.colorIndex,
            periodRangeText: periodRangeText,
            isExam: occurrence.course.isExam,
            intervalStart: intervalStart,
            intervalEnd: intervalEnd,
            courseStart: occurrence.start,
            courseEnd: occurrence.end,
            nextCourseName: following?.course.name,
            nextCourseRoom: following.map(formattedVenue(for:)),
            nextCourseStartTime: nextTimeText,
            pendingTaskCount: pendingTaskCount,
            staleAt: staleAt,
            dismissalAt: dismissalAt,
            relevanceScore: relevanceScore
        )
    }
}
