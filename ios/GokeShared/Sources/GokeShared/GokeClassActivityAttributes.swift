import Foundation
import GokeCoreModel
#if canImport(ActivityKit)
    import ActivityKit
#endif

/// Lifecycle phase of a Live Activity tracking the day's class session.
public enum ClassActivityPhase: String, Codable, Hashable, Sendable {
    case upcoming
    case inProgress
    case breakBetweenClasses
    case ended

    public init(livePhase: LiveClassPhase) {
        switch livePhase {
        case .upcoming:
            self = .upcoming
        case .inProgress:
            self = .inProgress
        case .breakBetweenClasses:
            self = .breakBetweenClasses
        case .dayCompleted:
            self = .ended
        }
    }
}

/// Shared mutable Live Activity state payload rendered in Dynamic Island & Lock Screen.
/// All per-class metadata lives in `ContentState` so a single day-session Activity can transition
/// seamlessly across `upcoming -> inProgress -> breakBetweenClasses -> nextClass -> ended` via
/// background `activity.update()` without ever calling `Activity.request()` in the background.
public struct GokeClassActivityState: Codable, Hashable, Sendable {
    public var phase: ClassActivityPhase
    public var courseId: String
    public var courseName: String
    public var teacher: String
    public var room: String
    public var colorIndex: Int
    public var periodRangeText: String
    public var isExam: Bool

    /// Primary countdown/progress interval:
    /// - `.upcoming`: `leadStartDate...courseStartDate`
    /// - `.inProgress`: `courseStartDate...courseEndDate`
    /// - `.breakBetweenClasses`: `previousEndDate...courseStartDate`
    /// - `.ended`: `courseStartDate...courseEndDate`
    public var startDate: Date
    public var endDate: Date

    /// Actual boundaries of the target class, enabling client-side `effectivePhase` rollover
    /// from `.upcoming`/`.breakBetweenClasses` -> `.inProgress` -> `.ended` even if background wake is delayed.
    public var courseStartDate: Date
    public var courseEndDate: Date

    public var nextCourseName: String?
    public var nextCourseRoom: String?
    public var nextCourseTimeText: String?
    public var pendingTaskCount: Int

    public init(
        phase: ClassActivityPhase,
        courseId: String,
        courseName: String,
        teacher: String = "",
        room: String,
        colorIndex: Int = 0,
        periodRangeText: String = "",
        isExam: Bool = false,
        startDate: Date,
        endDate: Date,
        courseStartDate: Date? = nil,
        courseEndDate: Date? = nil,
        nextCourseName: String? = nil,
        nextCourseRoom: String? = nil,
        nextCourseTimeText: String? = nil,
        pendingTaskCount: Int = 0
    ) {
        self.phase = phase
        self.courseId = courseId
        self.courseName = courseName
        self.teacher = teacher
        self.room = room
        self.colorIndex = colorIndex
        self.periodRangeText = periodRangeText
        self.isExam = isExam
        self.startDate = startDate
        self.endDate = endDate
        self.courseStartDate = courseStartDate ?? startDate
        self.courseEndDate = courseEndDate ?? endDate
        self.nextCourseName = nextCourseName
        self.nextCourseRoom = nextCourseRoom
        self.nextCourseTimeText = nextCourseTimeText
        self.pendingTaskCount = pendingTaskCount
    }

    public init(resolved: LiveClassResolvedState, timeZone: TimeZone = .current) {
        self.phase = ClassActivityPhase(livePhase: resolved.phase)
        self.courseId = resolved.courseId
        self.courseName = resolved.courseName
        self.teacher = resolved.teacher
        self.room = resolved.room
        self.colorIndex = resolved.colorIndex
        self.periodRangeText = resolved.periodRangeText
        self.isExam = resolved.isExam
        self.startDate = resolved.intervalStart.toDate(in: timeZone)
        self.endDate = resolved.intervalEnd.toDate(in: timeZone)
        self.courseStartDate = resolved.courseStart.toDate(in: timeZone)
        self.courseEndDate = resolved.courseEnd.toDate(in: timeZone)
        self.nextCourseName = resolved.nextCourseName
        self.nextCourseRoom = resolved.nextCourseRoom
        self.nextCourseTimeText = resolved.nextCourseStartTime
        self.pendingTaskCount = resolved.pendingTaskCount
    }
}

#if canImport(ActivityKit)
    /// Day-session ActivityKit attributes for Goke's class Live Activity.
    /// Immutable fields are intentionally limited to day-session identity so background updates
    /// can transition across every class and inter-class break of the day in place.
    @available(iOS 16.2, *)
    public struct GokeClassActivityAttributes: ActivityAttributes, Sendable, Hashable {
        public typealias ContentState = GokeClassActivityState

        /// ISO date (`YYYY-MM-DD`) of this day-session Activity.
        public let sessionDate: String
        public let weekNumber: Int

        public init(
            sessionDate: String,
            weekNumber: Int
        ) {
            self.sessionDate = sessionDate
            self.weekNumber = weekNumber
        }
    }
#else
    /// Non-ActivityKit fallback definition so shared models parse cleanly on platforms without ActivityKit.
    public struct GokeClassActivityAttributes: Codable, Hashable, Sendable {
        public typealias ContentState = GokeClassActivityState

        /// ISO date (`YYYY-MM-DD`) of this day-session Activity.
        public let sessionDate: String
        public let weekNumber: Int

        public init(
            sessionDate: String,
            weekNumber: Int
        ) {
            self.sessionDate = sessionDate
            self.weekNumber = weekNumber
        }
    }
#endif
