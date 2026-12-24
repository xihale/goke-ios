import Foundation
import GokeCore
import Observation
import SwiftUI
import GokeShared

/// `@MainActor @Observable` store for non-secret user preferences (`AppSettings`),
/// persisted to `AppGroupContainer.userDefaults` as JSON so widgets and intents read the same settings.
@MainActor
@Observable
public final class AppSettingsStore {
    nonisolated static let storageKey = "app.goke.ios.settings.v1"
    public nonisolated static let liveActivityEnabledKey = "app.goke.ios.liveActivityEnabled.v1"
    public nonisolated static let gradeCheckLastCheckAtKey = "app.goke.ios.jxfw.gradeCheckLastAt.v1"
    public nonisolated static let gradeCheckKnownKeysKey = "app.goke.ios.jxfw.gradeCheckKnownKeys.v1"
    public nonisolated static let gradeCheckHasBaselineKey = "app.goke.ios.jxfw.gradeCheckHasBaseline.v1"
    public nonisolated static let gradeCheckFailureRetryAfterKey = "app.goke.ios.jxfw.gradeCheckFailureRetryAfter.v1"
    public nonisolated static let gradeCheckConsecutiveFailuresKey =
        "app.goke.ios.jxfw.gradeCheckConsecutiveFailures.v1"

    /// Whether Goke automatically starts and updates class Live Activities on Dynamic Island & Lock Screen.
    /// Defaults to `true`. Disabling immediately ends any active Live Activities.
    public var liveActivityEnabled: Bool {
        didSet {
            guard liveActivityEnabled != oldValue else { return }
            defaults.set(liveActivityEnabled, forKey: Self.liveActivityEnabledKey)
            if !liveActivityEnabled {
                Task {
                    await LiveActivityManager.shared.endAll()
                }
            }
        }
    }

    var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            if Self.themeInputsChanged(from: oldValue, to: settings) {
                resolvedTheme = Self.resolveTheme(from: settings)
            }
            if oldValue.darkMode != settings.darkMode {
                preferredColorScheme = Self.resolveColorScheme(from: settings.darkMode)
            }
            persist(settings)
            if WidgetReloadPolicy.shouldReloadHotWaterForSettingsChange(from: oldValue, to: settings),
                let container
            {
                WidgetReloadCoordinator.shared.reload(
                    .hotWater,
                    source: .settingsChanged,
                    container: container
                )
            }
        }
    }

    /// Cached active `GokeTheme` resolved from `settings.themeSource`, `preset`, and `seedColorARGB`.
    private(set) var resolvedTheme: GokeTheme

    /// Cached SwiftUI `preferredColorScheme` mapped from `settings.darkMode`.
    private(set) var preferredColorScheme: ColorScheme?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let container: AppGroupContainer?
    @ObservationIgnored private let key: String
    @ObservationIgnored private let encoder = MintJSON.makeEncoder()

    init(
        container: AppGroupContainer = .shared,
        storageKey: String = AppSettingsStore.storageKey
    ) {
        let suite = container.userDefaults
        self.defaults = suite
        self.container = container
        self.key = storageKey
        let loaded = Self.load(from: suite, key: storageKey)
        self.liveActivityEnabled = Self.isLiveActivityEnabled(in: suite)
        self.settings = loaded
        self.resolvedTheme = Self.resolveTheme(from: loaded)
        self.preferredColorScheme = Self.resolveColorScheme(from: loaded.darkMode)
    }

    init(
        userDefaults: UserDefaults,
        storageKey: String = AppSettingsStore.storageKey
    ) {
        self.defaults = userDefaults
        self.container = nil
        self.key = storageKey
        let loaded = Self.load(from: userDefaults, key: storageKey)
        self.liveActivityEnabled = Self.isLiveActivityEnabled(in: userDefaults)
        self.settings = loaded
        self.resolvedTheme = Self.resolveTheme(from: loaded)
        self.preferredColorScheme = Self.resolveColorScheme(from: loaded.darkMode)
    }

    /// Mutates `settings` atomically and persists only if the value actually changed.
    func update(_ mutate: (inout AppSettings) -> Void) {
        var next = settings
        mutate(&next)
        guard next != settings else { return }
        settings = next
    }

    /// Reloads persisted settings from storage (e.g., after an AppIntent or extension update).
    func reloadFromDisk() {
        let loaded = Self.load(from: defaults, key: key)
        if loaded != settings {
            settings = loaded
        }
        let loadedLiveActivity = Self.isLiveActivityEnabled(in: defaults)
        if loadedLiveActivity != liveActivityEnabled {
            liveActivityEnabled = loadedLiveActivity
        }
    }

    /// Resets all preferences back to `AppSettings.default`.
    func reset() {
        settings = .default
        liveActivityEnabled = true
    }

    /// Reads whether automatic Live Activity updates are enabled (defaults to `true`).
    public nonisolated static func isLiveActivityEnabled(
        in defaults: UserDefaults = AppGroupContainer.shared.userDefaults
    ) -> Bool {
        defaults.object(forKey: liveActivityEnabledKey) as? Bool ?? true
    }

    // MARK: - Post-Exam Automatic Grade Check Persistence

    /// Last timestamp (epoch milliseconds) when automatic post-exam grade check completed.
    public nonisolated static func gradeCheckLastCheckAtMillis(
        in defaults: UserDefaults = AppGroupContainer.shared.userDefaults
    ) -> Int64? {
        defaults.object(forKey: gradeCheckLastCheckAtKey) as? Int64
    }

    public nonisolated static func setGradeCheckLastCheckAtMillis(
        _ millis: Int64,
        in defaults: UserDefaults = AppGroupContainer.shared.userDefaults
    ) {
        defaults.set(millis, forKey: gradeCheckLastCheckAtKey)
    }

    /// Known effective `JxfwGrade.filterKey`s already observed by automatic grade check.
    public nonisolated static func gradeCheckKnownEffectiveKeys(
        in defaults: UserDefaults = AppGroupContainer.shared.userDefaults
    ) -> Set<String> {
        Set(defaults.stringArray(forKey: gradeCheckKnownKeysKey) ?? [])
    }

    public nonisolated static func setGradeCheckKnownEffectiveKeys(
        _ keys: Set<String>,
        in defaults: UserDefaults = AppGroupContainer.shared.userDefaults
    ) {
        defaults.set(Array(keys).sorted(), forKey: gradeCheckKnownKeysKey)
    }

    /// Whether automatic grade check has recorded an initial baseline (prevents first-run alert spam).
    public nonisolated static func gradeCheckHasBaseline(
        in defaults: UserDefaults = AppGroupContainer.shared.userDefaults
    ) -> Bool {
        defaults.bool(forKey: gradeCheckHasBaselineKey)
    }

    public nonisolated static func setGradeCheckHasBaseline(
        _ hasBaseline: Bool,
        in defaults: UserDefaults = AppGroupContainer.shared.userDefaults
    ) {
        defaults.set(hasBaseline, forKey: gradeCheckHasBaselineKey)
    }

    /// Epoch millisecond timestamp until which automatic grade checks should wait after a retryable failure.
    public nonisolated static func gradeCheckFailureRetryAfterMillis(
        in defaults: UserDefaults = AppGroupContainer.shared.userDefaults
    ) -> Int64? {
        defaults.object(forKey: gradeCheckFailureRetryAfterKey) as? Int64
    }

    public nonisolated static func setGradeCheckFailureRetryAfterMillis(
        _ millis: Int64,
        in defaults: UserDefaults = AppGroupContainer.shared.userDefaults
    ) {
        defaults.set(millis, forKey: gradeCheckFailureRetryAfterKey)
    }

    /// Consecutive retryable failure count for automatic post-exam grade checks.
    public nonisolated static func gradeCheckConsecutiveFailures(
        in defaults: UserDefaults = AppGroupContainer.shared.userDefaults
    ) -> Int {
        max(0, defaults.integer(forKey: gradeCheckConsecutiveFailuresKey))
    }

    public nonisolated static func setGradeCheckConsecutiveFailures(
        _ count: Int,
        in defaults: UserDefaults = AppGroupContainer.shared.userDefaults
    ) {
        defaults.set(max(0, count), forKey: gradeCheckConsecutiveFailuresKey)
    }

    /// Clears persisted failure backoff state after a successful grade fetch.
    public nonisolated static func clearGradeCheckFailureBackoff(
        in defaults: UserDefaults = AppGroupContainer.shared.userDefaults
    ) {
        defaults.removeObject(forKey: gradeCheckFailureRetryAfterKey)
        defaults.removeObject(forKey: gradeCheckConsecutiveFailuresKey)
    }

    /// Clears grade-check baseline and throttle timestamps (e.g. after logging out of academic portal).
    public nonisolated static func clearGradeCheckState(
        in defaults: UserDefaults = AppGroupContainer.shared.userDefaults
    ) {
        defaults.removeObject(forKey: gradeCheckLastCheckAtKey)
        defaults.removeObject(forKey: gradeCheckKnownKeysKey)
        defaults.removeObject(forKey: gradeCheckHasBaselineKey)
        clearGradeCheckFailureBackoff(in: defaults)
    }

    private func persist(_ value: AppSettings) {
        guard let data = try? encoder.encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    private static func themeInputsChanged(from old: AppSettings, to new: AppSettings) -> Bool {
        old.themeSource != new.themeSource
            || old.preset != new.preset
            || old.seedColorARGB != new.seedColorARGB
    }

    private static func resolveTheme(from settings: AppSettings) -> GokeTheme {
        switch settings.themeSource {
        case .CUSTOM:
            return GokeTheme.custom(seedHex: settings.seedColorARGB & 0x00FF_FFFF)
        case .PRESET, .DYNAMIC:
            return GokeTheme.forPreset(GokeThemePreset.from(key: settings.preset))
        }
    }

    private static func resolveColorScheme(from darkMode: DarkMode) -> ColorScheme? {
        switch darkMode {
        case .SYSTEM: nil
        case .LIGHT: .light
        case .DARK: .dark
        }
    }

    private static func load(from defaults: UserDefaults, key: String) -> AppSettings {
        guard let data = defaults.data(forKey: key),
            let decoded = try? MintJSON.makeDecoder().decode(AppSettings.self, from: data)
        else {
            return .default
        }
        return decoded
    }
}
