import Foundation
import GokeCore
import GokeCoreModel
import GokeShared
import Observation
#if canImport(ActivityKit)
    import ActivityKit
#endif
#if canImport(UserNotifications)
    import UserNotifications
#endif

struct CompletedFocusBanner: Equatable, Sendable {
    let taskId: String
    let taskTitle: String
    let focusedMinutes: Int
    let breakMinutes: Int
    let fromBreak: Bool
}

/// Device-wide single active focus timer manager on iOS.
/// Computes elapsed/remaining time strictly from wall-clock timestamps and coordinates
/// ActivityKit Live Activity updates and local completion notifications.
@MainActor
@Observable
final class FocusTimerManager {
    private static let completionNotificationId = "goke.focus.timer.completed"

    private(set) var active: FocusTimerState?
    private(set) var taskTitle: String = ""
    private(set) var courseName: String?
    private(set) var nowMs: Int64 = FocusTimerManager.currentEpochMs()
    private(set) var completedBanner: CompletedFocusBanner?

    @ObservationIgnored private weak var actions: ActionDispatcher?
    @ObservationIgnored private var tickTask: Task<Void, Never>?

    #if canImport(ActivityKit)
        @ObservationIgnored private var liveActivity: Activity<GokeFocusActivityAttributes>?
    #endif

    init(actions: ActionDispatcher? = nil) {
        self.actions = actions
    }

    func attach(actions: ActionDispatcher) {
        self.actions = actions
    }

    var activeTaskId: String? {
        active?.taskId
    }

    func hasActiveTimerForOtherTask(_ taskId: String) -> Bool {
        guard let active else { return false }
        return active.taskId != taskId
    }

    func start(
        taskId: String,
        taskTitle: String,
        courseId: String?,
        courseName: String?,
        mode: FocusMode,
        workMinutes: Int = FocusTimerState.defaultWorkMinutes,
        breakMinutes: Int = FocusTimerState.defaultBreakMinutes,
        phase: FocusPhase = .work
    ) {
        let now = Self.currentEpochMs()
        let timer = FocusTimerState(
            taskId: taskId,
            courseId: courseId,
            mode: mode,
            phase: phase,
            workMinutes: workMinutes,
            breakMinutes: breakMinutes,
            startedAtMs: now
        )
        self.active = timer
        self.taskTitle = taskTitle
        self.courseName = courseName
        self.nowMs = now
        self.completedBanner = nil

        ensureTicker()
        startOrUpdateLiveActivity(timer: timer, nowMs: now)
        scheduleCompletionAlertIfNeeded(timer: timer, nowMs: now)
    }

    func togglePauseResume() {
        guard let cur = active else { return }
        let now = Self.currentEpochMs()
        let next = cur.isRunning ? cur.paused(at: now) : cur.resumed(at: now)
        self.active = next
        self.nowMs = now
        if next.isRunning {
            ensureTicker()
            scheduleCompletionAlertIfNeeded(timer: next, nowMs: now)
        } else {
            tickTask?.cancel()
            tickTask = nil
            cancelCompletionAlert()
        }
        startOrUpdateLiveActivity(timer: next, nowMs: now)
    }

    func startBreakFromBanner(in snapshot: AppSnapshot) {
        guard let banner = completedBanner else { return }
        let live = snapshot.live()
        let task = live.tasks.first(where: { $0.id == banner.taskId })
        let course = task?.courseId.flatMap { cid in live.courses.first(where: { $0.id == cid }) }
        start(
            taskId: banner.taskId,
            taskTitle: task?.title ?? banner.taskTitle,
            courseId: task?.courseId,
            courseName: course?.name,
            mode: .POMODORO,
            workMinutes: FocusTimerState.defaultWorkMinutes,
            breakMinutes: banner.breakMinutes,
            phase: .breakTime
        )
    }

    func dismissBanner() {
        completedBanner = nil
    }

    /// Stops the active timer and persists a `FocusSession` if it was a WORK session >= 1 minute.
    @discardableResult
    func stopAndSave() async -> FocusSession? {
        guard let cur = active else { return nil }
        let now = Self.currentEpochMs()
        let title = taskTitle
        let session = cur.toFocusSession(nowMs: now, includeCancelled: false)
        clearActive(banner: nil, nowMs: now)
        if let session {
            await persist(session: session, taskTitle: title, nowMs: now)
        }
        return session
    }

    func cancelActive() {
        clearActive(banner: nil, nowMs: Self.currentEpochMs())
    }

    /// Recomputes wall-clock elapsed/remaining time (e.g., on foreground resume).
    func refreshNow() {
        guard let cur = active else { return }
        let now = Self.currentEpochMs()
        if cur.isRunning && cur.isFinished(nowMs: now) {
            Task { await handlePomodoroFinished(timer: cur, nowMs: now) }
        } else {
            self.nowMs = now
        }
    }

    static func formatClock(ms: Int64) -> String {
        let totalSeconds = max(0, Int(ms / 1000))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    // MARK: - Private

    private static func currentEpochMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000.0)
    }

    private func ensureTicker() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, let cur = self.active, cur.isRunning else {
                    break
                }
                let now = Self.currentEpochMs()
                if cur.isFinished(nowMs: now) {
                    await self.handlePomodoroFinished(timer: cur, nowMs: now)
                    break
                } else {
                    self.nowMs = now
                }
            }
        }
    }

    private func handlePomodoroFinished(timer: FocusTimerState, nowMs: Int64) async {
        let title = taskTitle
        if timer.phase == .work {
            let session = timer.toFocusSession(nowMs: nowMs, includeCancelled: false)
            let minutes = session?.focusedMinutes ?? timer.workMinutes
            let banner = CompletedFocusBanner(
                taskId: timer.taskId,
                taskTitle: title,
                focusedMinutes: minutes,
                breakMinutes: timer.breakMinutes,
                fromBreak: false
            )
            clearActive(banner: banner, nowMs: nowMs)
            if let session {
                await persist(session: session, taskTitle: title, nowMs: nowMs)
            }
        } else {
            let banner = CompletedFocusBanner(
                taskId: timer.taskId,
                taskTitle: title,
                focusedMinutes: 0,
                breakMinutes: timer.breakMinutes,
                fromBreak: true
            )
            clearActive(banner: banner, nowMs: nowMs)
        }
    }

    private func persist(session: FocusSession, taskTitle: String, nowMs: Int64) async {
        guard let actions else { return }
        let changeSet = ChangeSet(
            description: "完成「\(taskTitle)」专注 \(session.focusedMinutes) 分钟",
            source: .MANUAL,
            createdAt: nowMs,
            changes: [.add(after: .focusSession(session))]
        )
        await actions.commit(
            changeSet,
            label: "已保存专注记录（\(session.focusedMinutes) 分钟）",
            record: false,
            undoable: false,
            showToast: true
        )
    }

    private func clearActive(banner: CompletedFocusBanner?, nowMs: Int64) {
        tickTask?.cancel()
        tickTask = nil
        cancelCompletionAlert()
        endLiveActivity()
        self.active = nil
        self.taskTitle = ""
        self.courseName = nil
        self.nowMs = nowMs
        self.completedBanner = banner
    }

    private func startOrUpdateLiveActivity(timer: FocusTimerState, nowMs: Int64) {
        #if canImport(ActivityKit)
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            let elapsedSec = Double(timer.elapsedMs(nowMs: nowMs)) / 1000.0
            let remainingSec = Double(timer.remainingMs(nowMs: nowMs)) / 1000.0
            let nowDate = Date(timeIntervalSince1970: Double(nowMs) / 1000.0)
            let effectiveStart = nowDate.addingTimeInterval(-elapsedSec)
            let effectiveEnd = timer.mode == .POMODORO ? nowDate.addingTimeInterval(remainingSec) : effectiveStart
            let displayMs = timer.mode == .POMODORO ? timer.remainingMs(nowMs: nowMs) : timer.elapsedMs(nowMs: nowMs)

            let state = GokeFocusActivityState(
                taskTitle: taskTitle,
                courseName: courseName,
                mode: timer.mode,
                isBreak: timer.phase == .breakTime,
                isPaused: timer.isPaused,
                startDate: effectiveStart,
                endDate: effectiveEnd,
                pausedDisplayText: Self.formatClock(ms: displayMs)
            )
            let content = ActivityContent(state: state, staleDate: nil)

            if let existing = liveActivity, existing.attributes.taskId == timer.taskId {
                let targetId = existing.id
                Task.detached {
                    await Activity<GokeFocusActivityAttributes>.activities
                        .first(where: { $0.id == targetId })?
                        .update(content)
                }
            } else {
                endLiveActivity()
                let attributes = GokeFocusActivityAttributes(taskId: timer.taskId)
                liveActivity = try? Activity.request(
                    attributes: attributes,
                    content: content,
                    pushType: nil
                )
            }
        #endif
    }

    private func endLiveActivity() {
        #if canImport(ActivityKit)
            guard let existing = liveActivity else { return }
            let targetId = existing.id
            liveActivity = nil
            Task.detached {
                await Activity<GokeFocusActivityAttributes>.activities
                    .first(where: { $0.id == targetId })?
                    .end(nil, dismissalPolicy: .immediate)
            }
        #endif
    }

    private func scheduleCompletionAlertIfNeeded(timer: FocusTimerState, nowMs: Int64) {
        #if canImport(UserNotifications)
            cancelCompletionAlert()
            guard timer.mode == .POMODORO, timer.isRunning else { return }
            let remainingSec = Double(timer.remainingMs(nowMs: nowMs)) / 1000.0
            guard remainingSec >= 1 else { return }
            let content = UNMutableNotificationContent()
            if timer.phase == .work {
                content.title = "专注完成"
                content.body = "已完成「\(taskTitle)」的专注计时，休息一下吧"
            } else {
                content.title = "休息结束"
                content.body = "准备好继续下一轮专注了吗？"
            }
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: remainingSec, repeats: false)
            let request = UNNotificationRequest(
                identifier: Self.completionNotificationId,
                content: content,
                trigger: trigger
            )
            UNUserNotificationCenter.current().add(request)
        #endif
    }

    private func cancelCompletionAlert() {
        #if canImport(UserNotifications)
            UNUserNotificationCenter.current().removePendingNotificationRequests(
                withIdentifiers: [Self.completionNotificationId]
            )
        #endif
    }
}
