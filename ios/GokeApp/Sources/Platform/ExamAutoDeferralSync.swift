import Foundation
import GokeCore
import GokeShared

/// Computes and persists effective grade-auto-deferred exam keys to `AppGroupContainer` so
/// `GokeWidgetExtension` (`ExamCountdownWidget`) hides every grade-deferred exam without importing `GokeCore`.
enum ExamAutoDeferralSync {
    /// Computes effective grade-auto-deferred exam keys via `ExamSchedule.build`, writes them to
    /// `container`, and reloads `.examCountdown` via `WidgetReloadCoordinator` when the set changes.
    @discardableResult
    static func sync(
        snapshot: AppSnapshot,
        settings: AppSettings,
        grades: [JxfwGrade]? = nil,
        now: LocalDateTime = LocalDateTime.now(),
        source: WidgetReloadSource = .userMutation,
        container: AppGroupContainer = .shared,
        reloadIfChanged: Bool = true
    ) -> Bool {
        let resolvedGrades = grades ?? loadCachedGrades(from: container.userDefaults)
        let schedule = ExamSchedule.build(
            snapshot: snapshot,
            now: now,
            grades: resolvedGrades,
            manualDeferredKeys: settings.deferredExamKeys,
            dismissedAutoDeferredKeys: settings.dismissedAutoDeferredExamKeys
        )
        let autoDeferredKeys = Set(schedule.deferred.filter(\.deferredByGrade).map(\.key))
        let changed = container.writeAutoDeferredExamKeys(autoDeferredKeys)
        if changed && reloadIfChanged {
            _ = WidgetReloadCoordinator.shared.reload(
                .examCountdown,
                source: source,
                container: container
            )
        }
        return changed
    }

    private static func loadCachedGrades(from defaults: UserDefaults) -> [JxfwGrade] {
        guard let data = defaults.data(forKey: CampusStorageKeys.gradesCache),
            let decoded = try? MintJSON.makeDecoder().decode([JxfwGrade].self, from: data)
        else {
            return []
        }
        return decoded
    }
}
