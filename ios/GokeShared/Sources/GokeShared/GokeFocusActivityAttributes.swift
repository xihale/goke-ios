import Foundation
import GokeCoreModel
#if canImport(ActivityKit)
    import ActivityKit
#endif

/// Mutable ActivityKit content state for an active Focus Timer session.
public struct GokeFocusActivityState: Codable, Hashable, Sendable {
    public var taskTitle: String
    public var courseName: String?
    public var mode: FocusMode
    public var isBreak: Bool
    public var isPaused: Bool
    public var startDate: Date
    public var endDate: Date
    public var pausedDisplayText: String

    public init(
        taskTitle: String,
        courseName: String? = nil,
        mode: FocusMode,
        isBreak: Bool = false,
        isPaused: Bool = false,
        startDate: Date,
        endDate: Date,
        pausedDisplayText: String = ""
    ) {
        self.taskTitle = taskTitle
        self.courseName = courseName
        self.mode = mode
        self.isBreak = isBreak
        self.isPaused = isPaused
        self.startDate = startDate
        self.endDate = endDate
        self.pausedDisplayText = pausedDisplayText
    }
}

#if canImport(ActivityKit)
    /// ActivityKit attributes for Goke's Pomodoro / Stopwatch focus timer Live Activity.
    public struct GokeFocusActivityAttributes: ActivityAttributes, Sendable, Hashable {
        public typealias ContentState = GokeFocusActivityState

        public let taskId: String

        public init(taskId: String) {
            self.taskId = taskId
        }
    }
#endif
