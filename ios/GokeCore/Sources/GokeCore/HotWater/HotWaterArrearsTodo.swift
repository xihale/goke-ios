import Foundation
import GokeCoreModel

/// Plans creation and Inbox->Today reconciliation for hot-water low-balance reminder tasks.
public enum HotWaterArrearsTodo {
    public static let extraKindKey = "hotwater_kind"
    public static let extraKindArrears = "arrears"
    public static let extraBalanceKey = "balance_yuan"

    /// Returns `true` when `task` is an active (not deleted/done/dropped) hot-water balance reminder.
    public static func isPendingArrearsTask(_ task: GokeTask) -> Bool {
        task.deletedAt == nil
            && !task.done
            && !task.dropped
            && task.extra[extraKindKey] == extraKindArrears
    }

    /// Returns `true` when `task` has no scheduled date/time and therefore falls into Inbox.
    public static func isUnscheduled(_ task: GokeTask) -> Bool {
        task.due == nil
            && task.startDate == nil
            && task.blockStart == nil
            && !task.dueBeforeNextClass
    }

    /// Builds a `ChangeSet` to ensure an active hot-water balance reminder is scheduled for Today:
    /// - If no active reminder exists, creates one with `due = today 23:59`, `dueHasTime = false`.
    /// - If active reminder(s) exist in Inbox (unscheduled), updates them in-place to Today without duplicating.
    /// - If all active reminders are already scheduled, returns `nil` (preserves dedup & user rescheduling).
    public static func plan(
        tasks: [GokeTask],
        balanceYuan: Double,
        nowMillis: Int64,
        timeZone: TimeZone = .current,
        idGenerator: () -> String = { UUID().uuidString.lowercased() }
    ) -> ChangeSet? {
        let today = LocalDateTime.fromDate(
            Date(timeIntervalSince1970: TimeInterval(nowMillis) / 1000.0),
            in: timeZone
        ).date
        let todayDue = today.atTime(hour: 23, minute: 59)

        let pending = tasks.filter(isPendingArrearsTask)
        if !pending.isEmpty {
            let unscheduled = pending.filter(isUnscheduled)
            guard !unscheduled.isEmpty else { return nil }
            let changes: [Change] = unscheduled.map { existing in
                var updated = existing
                updated.due = todayDue
                updated.dueHasTime = false
                updated.updatedAt = nowMillis
                return .modify(before: .task(existing), after: .task(updated))
            }
            return ChangeSet(
                description: "更新热水充值待办至今日",
                source: .MANUAL,
                createdAt: nowMillis,
                changes: changes
            )
        }

        let formatted = String(format: "%.2f", balanceYuan)
        let task = GokeTask(
            id: idGenerator(),
            title: "热水余额不足，请及时充值",
            note: "当前智慧热水可用余额 ¥\(formatted)，已低于提醒阈值。",
            priority: 2,
            due: todayDue,
            dueHasTime: false,
            source: .MANUAL,
            extra: [
                extraKindKey: extraKindArrears,
                extraBalanceKey: formatted,
            ],
            updatedAt: nowMillis
        )
        return ChangeSet(
            description: "自动创建热水充值待办",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.add(after: .task(task))]
        )
    }
}
