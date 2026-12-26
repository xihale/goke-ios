import Foundation
import GokeCore
import GokeShared
import SwiftUI

// MARK: - AgendaItem Helpers

extension AgendaItem {
    var extractedTask: GokeTask? {
        switch self {
        case .task(let task, _, _), .block(let task, _, _):
            return task
        default:
            return nil
        }
    }
}

// MARK: - Shared Task Toggle Logic (Android Rows.kt / TodayScreen.kt Parity)

enum GokeTaskToggle {
    /// Mirrors Android `isClearingTodayTasks(snap, setOf(task.id), now)`:
    /// returns `true` if completing `completingIds` finishes the last remaining open task for today (including overdue).
    static func isClearingTodayTasks(
        snapshot: AppSnapshot,
        completingIds: Set<String>,
        now: LocalDateTime,
        defaultBlockMinutes: Int = 30
    ) -> Bool {
        let live = snapshot.live()
        let today = now.date
        let items = AgendaEngine.forDay(
            snapshot: live,
            date: today,
            defaultBlockMinutes: defaultBlockMinutes
        )
        var openIds = Set<String>()
        for item in items {
            switch item {
            case .task(let t, _, _) where !t.done:
                openIds.insert(t.id)
            case .block(let t, _, _) where !t.done:
                openIds.insert(t.id)
            default:
                break
            }
        }
        for t in TaskLogic.filter(live.tasks, smartList: .OVERDUE, now: now) where !t.done {
            openIds.insert(t.id)
        }
        return !openIds.isEmpty && openIds.isSubset(of: completingIds)
    }

    @MainActor
    static func toggle(
        task: GokeTask,
        done: Bool,
        snapshot: AppSnapshot,
        now: LocalDateTime,
        defaultBlockMinutes: Int,
        actions: ActionDispatcher
    ) async {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        if done {
            let clearedToday = isClearingTodayTasks(
                snapshot: snapshot,
                completingIds: [task.id],
                now: now,
                defaultBlockMinutes: defaultBlockMinutes
            )
            let result = TaskLogic.complete(task, nowMillis: nowMillis, now: now)
            var changes: [Change] = [.modify(before: .task(task), after: .task(result.finished))]
            if let next = result.next {
                changes.append(.add(after: .task(next)))
            }
            let desc = clearedToday ? "今日待办已全部完成！" : "已完成「\(task.title)」"
            let cs = ChangeSet(
                description: desc,
                source: .MANUAL,
                createdAt: nowMillis,
                changes: changes
            )
            _ = await actions.commit(cs, label: desc)
        } else {
            var updated = task
            updated.done = false
            updated.doneAt = nil
            updated.updatedAt = nowMillis
            let desc = "恢复待办「\(task.title)」"
            let cs = ChangeSet(
                description: desc,
                source: .MANUAL,
                createdAt: nowMillis,
                changes: [.modify(before: .task(task), after: .task(updated))]
            )
            _ = await actions.commit(cs, label: desc)
        }
    }
}

// MARK: - Shared Agenda Mutation Actions

@MainActor
enum GokeAgendaActions {
    static func toggleTask(
        _ task: GokeTask,
        done: Bool,
        now: LocalDateTime,
        snapshot: AppSnapshot,
        defaultBlockMinutes: Int,
        actions: ActionDispatcher
    ) {
        Task {
            await GokeTaskToggle.toggle(
                task: task,
                done: done,
                snapshot: snapshot,
                now: now,
                defaultBlockMinutes: defaultBlockMinutes,
                actions: actions
            )
        }
    }

    static func deleteTask(_ task: GokeTask, snapshot: AppSnapshot, actions: ActionDispatcher) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let subtasks = TaskLogic.subtasks(snapshot.tasks, parentId: task.id)
        var changes: [Change] = [.remove(before: .task(task))]
        for sub in subtasks {
            changes.append(.remove(before: .task(sub)))
        }
        let cs = ChangeSet(
            description: "删除「\(task.title)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            await actions.commit(cs, label: "已移入回收站")
        }
    }

    static func deleteEvent(_ event: Event, actions: ActionDispatcher) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let desc = "删除「\(event.title)」"
        let cs = ChangeSet(
            description: desc,
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.remove(before: .event(event))]
        )
        Task {
            await actions.commit(cs, label: desc)
        }
    }
}

// MARK: - Shared Agenda Swipe Action Builders & Modifiers

@MainActor
enum GokeAgendaSwipeButtons {
    static func taskComplete(_ task: GokeTask, onToggle: @escaping () -> Void) -> some View {
        Button(action: onToggle) {
            Label(
                task.done ? "未完成" : "完成",
                systemImage: task.done ? "arrow.uturn.backward.circle" : "checkmark.circle.fill"
            )
        }
        .tint(task.done ? GokeTheme.native.muted : GokeTheme.native.success)
    }

    static func taskReschedule(onReschedule: @escaping () -> Void) -> some View {
        Button(action: onReschedule) {
            Label("改期", systemImage: "calendar.badge.clock")
        }
        .tint(GokeTheme.native.secondary)
    }

    static func taskDelete(onDelete: @escaping () -> Void) -> some View {
        Button(role: .destructive, action: onDelete) {
            Label("删除", systemImage: "trash")
        }
    }

    static func eventDelete(onDelete: @escaping () -> Void) -> some View {
        Button(role: .destructive, action: onDelete) {
            Label("删除", systemImage: "trash")
        }
    }
}

private struct GokeTaskSwipeActionsModifier: ViewModifier {
    let task: GokeTask
    let now: LocalDateTime

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(AppSettingsStore.self) private var settingsStore

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                GokeAgendaSwipeButtons.taskComplete(task) {
                    GokeAgendaActions.toggleTask(
                        task,
                        done: !task.done,
                        now: now,
                        snapshot: container.liveSnapshot,
                        defaultBlockMinutes: settingsStore.settings.defaultBlockMinutes,
                        actions: actions
                    )
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                GokeAgendaSwipeButtons.taskDelete {
                    GokeAgendaActions.deleteTask(task, snapshot: container.liveSnapshot, actions: actions)
                }
                GokeAgendaSwipeButtons.taskReschedule {
                    router.present(.rescheduleTask(taskId: task.id))
                }
            }
    }
}

private struct GokeAgendaItemSwipeActionsModifier: ViewModifier {
    let item: AgendaItem
    let now: LocalDateTime

    @Environment(ActionDispatcher.self) private var actions

    func body(content: Content) -> some View {
        if let task = item.extractedTask {
            content.gokeTaskSwipeActions(task: task, now: now)
        } else if case .event(let event, _, _, _) = item {
            content.swipeActions(edge: .trailing, allowsFullSwipe: false) {
                GokeAgendaSwipeButtons.eventDelete {
                    GokeAgendaActions.deleteEvent(event, actions: actions)
                }
            }
        } else {
            content
        }
    }
}

@MainActor
extension View {
    func gokeTaskSwipeActions(task: GokeTask, now: LocalDateTime) -> some View {
        modifier(GokeTaskSwipeActionsModifier(task: task, now: now))
    }

    func gokeAgendaItemSwipeActions(item: AgendaItem, now: LocalDateTime) -> some View {
        modifier(GokeAgendaItemSwipeActionsModifier(item: item, now: now))
    }
}

// MARK: - Shared Minute Ticker

@MainActor
enum GokeMinuteTicker {
    nonisolated static func currentMinuteBucket(now: Date = Date()) -> Int64 {
        Int64(now.timeIntervalSince1970 / 60)
    }

    static func run(onTick: @MainActor (Int64) -> Void) async {
        while !Task.isCancelled {
            let nowEpoch = Date().timeIntervalSince1970
            let nextMinuteDelay = max(1.0, 60.0 - nowEpoch.truncatingRemainder(dividingBy: 60.0) + 0.1)
            try? await Task.sleep(for: .seconds(nextMinuteDelay))
            guard !Task.isCancelled else { break }
            onTick(currentMinuteBucket())
        }
    }
}

struct GokeForegroundClockKey: Equatable, Sendable {
    let isVisible: Bool
    let shouldTick: Bool

    init(isVisible: Bool, shouldTick: Bool) {
        self.isVisible = isVisible
        self.shouldTick = isVisible && shouldTick
    }

    init(isVisible: Bool, performance: GokePerformancePolicy) {
        self.init(isVisible: isVisible, shouldTick: !performance.shouldPauseCosmeticTimers)
    }
}

/// Policy-aware foreground minute clock driver for leaf views.
///
/// Refreshes `now` immediately whenever `key.isVisible` becomes `true`, then runs the 60-second
/// `GokeMinuteTicker` loop only while `key.shouldTick` is `true` (i.e. cosmetic timers are not paused).
@MainActor
enum GokeForegroundMinuteClock {
    nonisolated static func minuteQuantizedNow(_ raw: LocalDateTime = .now()) -> LocalDateTime {
        LocalDateTime(
            date: raw.date,
            time: LocalTime(hour: raw.time.hour, minute: raw.time.minute, second: 0)
        )
    }

    static func run(
        key: GokeForegroundClockKey,
        onUpdate: @MainActor (LocalDateTime) -> Void
    ) async {
        guard key.isVisible else { return }
        onUpdate(minuteQuantizedNow())
        guard key.shouldTick else { return }
        await GokeMinuteTicker.run { _ in
            onUpdate(minuteQuantizedNow())
        }
    }

    static func run(
        isVisible: Bool,
        performance: GokePerformancePolicy,
        onUpdate: @MainActor (LocalDateTime) -> Void
    ) async {
        await run(
            key: GokeForegroundClockKey(isVisible: isVisible, performance: performance),
            onUpdate: onUpdate
        )
    }
}

/// Scoped foreground minute-clock wrapper that isolates 60-second `currentNow` updates to its leaf
/// content view, synchronizes external `refreshNow` updates, and notifies `onDayChanged` on
/// midnight rollover.
struct GokeForegroundMinuteClockHost<Content: View>: View {
    let isVisible: Bool
    let shouldTick: Bool
    let refreshNow: LocalDateTime
    let today: LocalDate
    let onDayChanged: (LocalDate) -> Void
    let content: @MainActor (LocalDateTime) -> Content

    @State private var currentNow: LocalDateTime

    init(
        isVisible: Bool,
        shouldTick: Bool,
        refreshNow: LocalDateTime,
        today: LocalDate,
        onDayChanged: @escaping (LocalDate) -> Void,
        @ViewBuilder content: @escaping @MainActor (LocalDateTime) -> Content
    ) {
        self.isVisible = isVisible
        self.shouldTick = shouldTick
        self.refreshNow = refreshNow
        self.today = today
        self.onDayChanged = onDayChanged
        self.content = content
        self._currentNow = State(initialValue: refreshNow)
    }

    private var clockKey: GokeForegroundClockKey {
        GokeForegroundClockKey(isVisible: isVisible, shouldTick: shouldTick)
    }

    var body: some View {
        content(currentNow)
            .task(id: clockKey) {
                await GokeForegroundMinuteClock.run(key: clockKey) { freshNow in
                    if freshNow != currentNow {
                        currentNow = freshNow
                    }
                    if freshNow.date != today {
                        onDayChanged(freshNow.date)
                    }
                }
            }
            .onChange(of: refreshNow) { _, newNow in
                if newNow != currentNow {
                    currentNow = newNow
                }
            }
    }
}

// MARK: - Shared Agenda Detail Sheet

enum AgendaDetailSheet: Identifiable {
    case eventDetail(Event)
    case subscribedEventDetail(Event, subscriptionTitle: String)
    case coursePreview(CourseOccurrence)

    var id: String {
        switch self {
        case .eventDetail(let event): "eventDetail:\(event.id)"
        case .subscribedEventDetail(let event, _): "subscribedEventDetail:\(event.id)"
        case .coursePreview(let occ): "coursePreview:\(occ.id)"
        }
    }
}

struct AgendaDetailSheetContent: View {
    let sheet: AgendaDetailSheet
    let onDismiss: () -> Void
    let onQueueSheet: (GokeSheet) -> Void
    var onManageSubscriptions: (() -> Void)?

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions

    var body: some View {
        Group {
            switch sheet {
            case .eventDetail(let event):
                GokeEventDetailSheet(
                    event: event,
                    snapshot: container.liveSnapshot,
                    onDismiss: onDismiss,
                    onEdit: {
                        onQueueSheet(.eventEdit(eventId: event.id))
                    },
                    onOpenConvertedTask: { taskId in
                        onQueueSheet(.todoEdit(taskId: taskId))
                    }
                )

            case .subscribedEventDetail(let event, let subscriptionTitle):
                GokeEventDetailSheet(
                    event: event,
                    snapshot: container.liveSnapshot,
                    onDismiss: onDismiss,
                    onEdit: nil,
                    onOpenConvertedTask: { _ in },
                    readOnly: true,
                    subscriptionTitle: subscriptionTitle,
                    onManageSubscriptions: onManageSubscriptions
                )

            case .coursePreview(let occ):
                CourseQuickPreviewSheet(
                    occurrence: occ,
                    semester: CourseOccurrenceActions.semester(for: occ, in: container.liveSnapshot),
                    onCancelWeek: { targetOcc in
                        onDismiss()
                        CourseOccurrenceActions.cancelSingleWeek(
                            targetOcc,
                            snapshot: container.liveSnapshot,
                            actions: actions
                        )
                    },
                    onStartReschedule: { targetOcc in
                        onDismiss()
                        router.startTimetableReschedulePicking(
                            courseId: targetOcc.course.id,
                            preferredSourceWeek: targetOcc.originalWeek
                        )
                    },
                    onRestoreOriginal: { targetOcc in
                        onDismiss()
                        CourseOccurrenceActions.restoreOriginalOccurrence(
                            targetOcc,
                            snapshot: container.liveSnapshot,
                            actions: actions
                        )
                    },
                    onOpenTask: { taskId in
                        onQueueSheet(.todoEdit(taskId: taskId))
                        onDismiss()
                    }
                )
            }
        }
        .gokeSheet(detents: [.medium, .large])
    }
}
