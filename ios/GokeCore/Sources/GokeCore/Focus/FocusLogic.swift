import Foundation
import GokeCoreModel

public enum FocusPhase: String, Sendable, Hashable, Codable {
    case work
    case breakTime
}

/// Wall-clock-driven active focus timer state.
/// Elapsed/remaining time is always computed from wall-clock timestamps so backgrounding,
/// screen lock, and process suspension never cause drift.
public struct FocusTimerState: Sendable, Hashable, Codable {
    public static let defaultWorkMinutes = 25
    public static let defaultBreakMinutes = 5
    public static let minWorkMinutes = 1
    public static let maxWorkMinutes = 180
    public static let minBreakMinutes = 1
    public static let maxBreakMinutes = 60
    public static let minPersistableMs: Int64 = 60_000

    public var taskId: String
    public var courseId: String?
    public var mode: FocusMode
    public var phase: FocusPhase
    public var workMinutes: Int
    public var breakMinutes: Int
    public var startedAtMs: Int64
    public var pausedAtMs: Int64?
    public var accumulatedPausedMs: Int64

    public init(
        taskId: String,
        courseId: String? = nil,
        mode: FocusMode = .POMODORO,
        phase: FocusPhase = .work,
        workMinutes: Int = FocusTimerState.defaultWorkMinutes,
        breakMinutes: Int = FocusTimerState.defaultBreakMinutes,
        startedAtMs: Int64,
        pausedAtMs: Int64? = nil,
        accumulatedPausedMs: Int64 = 0
    ) {
        self.taskId = taskId
        self.courseId = courseId
        self.mode = mode
        self.phase = phase
        self.workMinutes = min(max(workMinutes, Self.minWorkMinutes), Self.maxWorkMinutes)
        self.breakMinutes = min(max(breakMinutes, Self.minBreakMinutes), Self.maxBreakMinutes)
        self.startedAtMs = startedAtMs
        self.pausedAtMs = pausedAtMs
        self.accumulatedPausedMs = max(0, accumulatedPausedMs)
    }

    public var isPaused: Bool { pausedAtMs != nil }
    public var isRunning: Bool { pausedAtMs == nil }

    public var targetDurationMs: Int64 {
        switch mode {
        case .POMODORO:
            let minutes = phase == .work ? workMinutes : breakMinutes
            return Int64(max(1, minutes)) * 60_000
        case .STOPWATCH:
            return 0
        }
    }

    public func elapsedMs(nowMs: Int64) -> Int64 {
        let ref = pausedAtMs ?? nowMs
        return max(0, ref - startedAtMs - accumulatedPausedMs)
    }

    public func remainingMs(nowMs: Int64) -> Int64 {
        guard mode == .POMODORO else { return 0 }
        return max(0, targetDurationMs - elapsedMs(nowMs: nowMs))
    }

    public func isFinished(nowMs: Int64) -> Bool {
        mode == .POMODORO && remainingMs(nowMs: nowMs) == 0
    }

    public func focusedMinutes(nowMs: Int64) -> Int {
        Int(elapsedMs(nowMs: nowMs) / 60_000)
    }

    public func paused(at nowMs: Int64) -> FocusTimerState {
        guard pausedAtMs == nil else { return self }
        var copy = self
        copy.pausedAtMs = nowMs
        return copy
    }

    public func resumed(at nowMs: Int64) -> FocusTimerState {
        guard let pausedAt = pausedAtMs else { return self }
        var copy = self
        copy.pausedAtMs = nil
        copy.accumulatedPausedMs += max(0, nowMs - pausedAt)
        return copy
    }

    /// Converts a WORK timer into a `FocusSession` record.
    /// Sessions shorter than 1 minute return `nil` (or `.CANCELLED` when `includeCancelled == true`).
    public func toFocusSession(
        nowMs: Int64,
        id: String = UUID().uuidString.lowercased(),
        includeCancelled: Bool = false
    ) -> FocusSession? {
        guard phase == .work else { return nil }
        let elapsed = elapsedMs(nowMs: nowMs)
        let mins = Int(elapsed / 60_000)
        if elapsed < Self.minPersistableMs || mins < 1 {
            guard includeCancelled else { return nil }
            return FocusSession(
                id: id,
                taskId: taskId,
                courseId: courseId,
                mode: mode,
                startedAt: startedAtMs,
                endedAt: max(startedAtMs, nowMs),
                focusedMinutes: 0,
                status: .CANCELLED,
                updatedAt: nowMs
            )
        }
        return FocusSession(
            id: id,
            taskId: taskId,
            courseId: courseId,
            mode: mode,
            startedAt: startedAtMs,
            endedAt: max(startedAtMs, nowMs),
            focusedMinutes: mins,
            status: .COMPLETED,
            updatedAt: nowMs
        )
    }
}

public struct TaskFocusStat: Sendable, Hashable, Identifiable {
    public var id: String { taskId }
    public let taskId: String
    public let taskTitle: String
    public let courseId: String?
    public let estimateMinutes: Int?
    public let focusedMinutes: Int
    public let sessionCount: Int
}

public struct CourseFocusStat: Sendable, Hashable, Identifiable {
    public var id: String { courseId ?? "__none__" }
    public let courseId: String?
    public let courseName: String
    public let focusedMinutes: Int
    public let sessionCount: Int
}

public struct DailyFocusPoint: Sendable, Hashable, Identifiable {
    public var id: LocalDate { date }
    public let date: LocalDate
    public let focusedMinutes: Int
}

public struct FocusSummary: Sendable, Hashable {
    public let totalMinutes: Int
    public let totalSessions: Int
    public let weekMinutes: Int
    public let taskStats: [TaskFocusStat]
    public let courseStats: [CourseFocusStat]
    public let dailyTrend: [DailyFocusPoint]
    public let timeline: [FocusSession]
}

public enum FocusAnalytics {
    public static func focusedMinutesByTask(in snapshot: AppSnapshot) -> [String: Int] {
        var totals: [String: Int] = [:]
        for session in snapshot.focusSessions
        where session.deletedAt == nil && session.status == .COMPLETED && session.focusedMinutes >= 1 {
            totals[session.taskId, default: 0] += session.focusedMinutes
        }
        return totals
    }

    public static func summarize(
        snapshot: AppSnapshot,
        today: LocalDate,
        days: Int = 7,
        timeZone: TimeZone = .current
    ) -> FocusSummary {
        let live = snapshot.live()
        let taskById = Dictionary(uniqueKeysWithValues: live.tasks.map { ($0.id, $0) })
        let courseById = Dictionary(uniqueKeysWithValues: live.courses.map { ($0.id, $0) })
        let completed = live.focusSessions
            .filter { $0.status == .COMPLETED && $0.focusedMinutes >= 1 }
            .sorted { $0.startedAt > $1.startedAt }

        let totalMinutes = completed.reduce(0) { $0 + $1.focusedMinutes }

        var byTask: [String: (minutes: Int, count: Int)] = [:]
        var byCourse: [String?: (minutes: Int, count: Int)] = [:]
        var byDay: [LocalDate: Int] = [:]

        for s in completed {
            let prevTask = byTask[s.taskId] ?? (0, 0)
            byTask[s.taskId] = (prevTask.minutes + s.focusedMinutes, prevTask.count + 1)

            let resolvedCourseId = s.courseId ?? taskById[s.taskId]?.courseId
            let prevCourse = byCourse[resolvedCourseId] ?? (0, 0)
            byCourse[resolvedCourseId] = (prevCourse.minutes + s.focusedMinutes, prevCourse.count + 1)

            let date = LocalDateTime.fromDate(
                Date(timeIntervalSince1970: Double(s.startedAt) / 1000.0),
                in: timeZone
            ).date
            byDay[date, default: 0] += s.focusedMinutes
        }

        let trendCount = max(1, days)
        let dailyTrend: [DailyFocusPoint] = (0..<trendCount).map { idx in
            let offset = -(trendCount - 1 - idx)
            let d = today.addingDays(offset)
            return DailyFocusPoint(date: d, focusedMinutes: byDay[d] ?? 0)
        }
        let weekMinutes = dailyTrend.reduce(0) { $0 + $1.focusedMinutes }

        let taskStats = byTask.map { taskId, agg in
            let task = taskById[taskId]
            return TaskFocusStat(
                taskId: taskId,
                taskTitle: task?.title ?? "已删除任务",
                courseId: task?.courseId,
                estimateMinutes: task?.estimateMinutes,
                focusedMinutes: agg.minutes,
                sessionCount: agg.count
            )
        }.sorted { lhs, rhs in
            if lhs.focusedMinutes != rhs.focusedMinutes {
                return lhs.focusedMinutes > rhs.focusedMinutes
            }
            return lhs.taskTitle < rhs.taskTitle
        }

        let courseStats = byCourse.map { courseId, agg in
            let name = courseId.flatMap { courseById[$0]?.name } ?? "未关联课程"
            return CourseFocusStat(
                courseId: courseId,
                courseName: name,
                focusedMinutes: agg.minutes,
                sessionCount: agg.count
            )
        }.sorted { lhs, rhs in
            if lhs.focusedMinutes != rhs.focusedMinutes {
                return lhs.focusedMinutes > rhs.focusedMinutes
            }
            return lhs.courseName < rhs.courseName
        }

        return FocusSummary(
            totalMinutes: totalMinutes,
            totalSessions: completed.count,
            weekMinutes: weekMinutes,
            taskStats: taskStats,
            courseStats: courseStats,
            dailyTrend: dailyTrend,
            timeline: completed
        )
    }
}
