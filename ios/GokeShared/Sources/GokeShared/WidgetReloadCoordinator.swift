import Foundation
import GokeCoreModel
#if canImport(WidgetKit)
    import WidgetKit
#endif

/// Registered WidgetKit widget kinds in `GokeWidgetExtension`.
public enum GokeWidgetKind: String, CaseIterable, Sendable, Hashable {
    case today = "app.goke.widget.today"
    case nextClass = "app.goke.widget.nextClass"
    case weeklyTimetable = "app.goke.widget.weeklyTimetable"
    case todoChecklist = "app.goke.widget.todoChecklist"
    case examCountdown = "app.goke.widget.examCountdown"
    case hotWater = "app.goke.widget.hotWater"

    /// All schedule/task widgets backed by `widget-snapshot.json`.
    public static let allScheduleKinds: Set<GokeWidgetKind> = [
        .today,
        .nextClass,
        .weeklyTimetable,
        .todoChecklist,
        .examCountdown,
    ]

    /// Widgets affected by non-course-linked task mutations.
    public static let taskKinds: Set<GokeWidgetKind> = [
        .today,
        .todoChecklist,
        .examCountdown,
    ]

    /// Widgets affected by course-linked task mutations.
    public static let courseTaskKinds: Set<GokeWidgetKind> = [
        .today,
        .todoChecklist,
        .nextClass,
        .examCountdown,
    ]
}

/// Origin of a WidgetKit reload request, used for background budget enforcement.
public enum WidgetReloadSource: Sendable, Hashable {
    /// Foreground edit or interactive AppIntent — always reloads affected kinds.
    case userMutation
    /// Theme / darkMode / display setting change — reloads all affected kinds.
    case settingsChanged
    /// Background refresh or background flush — subject to the 36/24h budget guard.
    case background
}

/// Coordinates atomic widget snapshot persistence, FNV-1a content-hash deduplication,
/// selective per-kind WidgetKit reloading, and a 24-hour background reload budget guard.
public final class WidgetReloadCoordinator: Sendable {
    public static let shared = WidgetReloadCoordinator()

    public static let maxBackgroundReloadsPer24Hours = 36
    public static let snapshotHashKey = "goke.widget.lastSnapshotHash.v1"
    public static let hotWaterHashKey = "goke.widget.lastHotWaterHash.v1"
    public static let bgReloadTimestampsKey = "goke.widget.bgReloadTimestamps.v1"

    private let lock = NSLock()

    public init() {}

    // MARK: - Deterministic FNV-1a 64-bit Content Hashing

    /// Computes a deterministic 64-bit FNV-1a hash over raw bytes.
    public static func fnv1a64(_ data: Data) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        for byte in data {
            hash ^= UInt64(byte)
            hash &*= prime
        }
        return hash
    }

    /// Computes a deterministic content hash over the windowed `WidgetSnapshotPayload` excluding `generatedAtMillis`.
    public static func contentHash(
        snapshot: AppSnapshot,
        settings: AppSettings,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> UInt64 {
        let normalized = WidgetSnapshotPayload(
            schemaVersion: WidgetSnapshotPayload.currentSchemaVersion,
            generatedAtMillis: 0,
            snapshot: snapshot.widgetProjected(now: now, timeZone: timeZone),
            settings: settings
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(normalized) else {
            return 0
        }
        return fnv1a64(data)
    }

    /// Computes a deterministic content hash over `HotWaterWidgetSnapshot` excluding volatile poll timestamps.
    public static func contentHash(hotWater: HotWaterWidgetSnapshot) -> UInt64 {
        let canonical =
            "\(hotWater.isBound)|\(hotWater.dormLabel)|\(hotWater.canUseAmount)|\(hotWater.isArrearage)|\(hotWater.phase.rawValue)"
        return fnv1a64(Data(canonical.utf8))
    }

    // MARK: - Deduplicated Snapshot Sync

    private static let generatedAtZeroToken = Data(#""generatedAtMillis":0"#.utf8)

    private static func replacingGeneratedAtMillis(in data: Data, millis: Int64) -> Data {
        guard let range = data.range(of: generatedAtZeroToken) else {
            return data
        }
        var output = Data()
        output.reserveCapacity(data.count + 16)
        output.append(data[..<range.lowerBound])
        output.append(contentsOf: #""generatedAtMillis":"#.utf8)
        output.append(contentsOf: String(millis).utf8)
        output.append(data[range.upperBound...])
        return output
    }

    /// Writes `widget-snapshot.json` and reloads `kinds` only when content hash changed (or file is missing).
    /// Returns `true` if a disk write was performed, `false` if skipped as unchanged.
    @discardableResult
    public func syncIfChanged(
        snapshot: AppSnapshot,
        settings: AppSettings,
        kinds: Set<GokeWidgetKind> = GokeWidgetKind.allScheduleKinds,
        source: WidgetReloadSource = .userMutation,
        forceWrite: Bool = false,
        container: AppGroupContainer = .shared,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) throws -> Bool {
        let projected = snapshot.widgetProjected(now: now, timeZone: timeZone)
        let normalized = WidgetSnapshotPayload(
            schemaVersion: WidgetSnapshotPayload.currentSchemaVersion,
            generatedAtMillis: 0,
            snapshot: projected,
            settings: settings
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let normalizedData = try encoder.encode(normalized)
        let hash = Self.fnv1a64(normalizedData)
        let hashString = String(hash)
        let fileExists = FileManager.default.fileExists(atPath: container.widgetSnapshotURL.path)

        let shouldSkip = lock.withLock { () -> Bool in
            guard !forceWrite, fileExists else { return false }
            let previous = container.userDefaults.string(forKey: Self.snapshotHashKey)
            return previous == hashString && hash != 0
        }

        if shouldSkip {
            return false
        }

        let millis = Int64(now.timeIntervalSince1970 * 1000)
        let outputData = Self.replacingGeneratedAtMillis(in: normalizedData, millis: millis)
        try container.writeWidgetPayloadData(outputData, reloadTimelines: false)

        lock.withLock {
            container.userDefaults.set(hashString, forKey: Self.snapshotHashKey)
        }

        _ = reload(kinds: kinds, source: source, container: container, now: now)
        return true
    }

    /// Writes `hotwater-widget.json` + `userDefaults` and reloads only `.hotWater` when visual state changed.
    /// Returns `true` if a write/reload was performed.
    @discardableResult
    public func syncHotWaterIfChanged(
        _ snapshot: HotWaterWidgetSnapshot,
        source: WidgetReloadSource = .userMutation,
        forceWrite: Bool = false,
        container: AppGroupContainer = .shared,
        now: Date = Date()
    ) -> Bool {
        let hash = Self.contentHash(hotWater: snapshot)
        let hashString = String(hash)
        let fileExists = FileManager.default.fileExists(atPath: container.hotWaterWidgetSnapshotURL.path)

        let shouldSkip = lock.withLock { () -> Bool in
            guard !forceWrite, fileExists else { return false }
            let previous = container.userDefaults.string(forKey: Self.hotWaterHashKey)
            return previous == hashString && hash != 0
        }

        if shouldSkip {
            return false
        }

        container.writeHotWaterWidgetSnapshot(snapshot, reloadTimelines: false)

        lock.withLock {
            container.userDefaults.set(hashString, forKey: Self.hotWaterHashKey)
        }

        _ = reload(kinds: [.hotWater], source: source, container: container, now: now)
        return true
    }

    // MARK: - Selective Per-Kind Reload & 24h Budget Guard

    /// Reloads a single widget kind with budget enforcement.
    @discardableResult
    public func reload(
        _ kind: GokeWidgetKind,
        source: WidgetReloadSource = .userMutation,
        container: AppGroupContainer = .shared,
        now: Date = Date()
    ) -> Bool {
        reload(kinds: [kind], source: source, container: container, now: now)
    }

    /// Reloads the specified set of widget kinds, enforcing the 36/24h background budget guard
    /// when `source == .background`.
    @discardableResult
    public func reload(
        kinds: Set<GokeWidgetKind>,
        source: WidgetReloadSource,
        container: AppGroupContainer = .shared,
        now: Date = Date()
    ) -> Bool {
        guard !kinds.isEmpty else { return false }

        if source == .background {
            let allowed = consumeBackgroundBudgetIfAvailable(container: container, now: now)
            guard allowed else {
                return false
            }
        }

        #if canImport(WidgetKit)
            for kind in kinds {
                WidgetCenter.shared.reloadTimelines(ofKind: kind.rawValue)
            }
        #endif
        return true
    }

    /// Returns whether the user currently has at least one schedule widget configured on Home/Lock Screen.
    public func hasActiveScheduleWidgets() async -> Bool {
        #if canImport(WidgetKit)
            let scheduleKinds = Set(GokeWidgetKind.allScheduleKinds.map(\.rawValue))
            return await withCheckedContinuation { continuation in
                WidgetCenter.shared.getCurrentConfigurations { result in
                    switch result {
                    case .success(let infos):
                        let hasScheduleWidget = infos.contains { scheduleKinds.contains($0.kind) }
                        continuation.resume(returning: hasScheduleWidget)
                    case .failure:
                        continuation.resume(returning: false)
                    }
                }
            }
        #else
            return false
        #endif
    }

    /// Returns the number of background reloads recorded in the trailing 24 hours.
    public func backgroundReloadCountLast24Hours(
        container: AppGroupContainer = .shared,
        now: Date = Date()
    ) -> Int {
        lock.withLock {
            let cutoff = Int64(now.timeIntervalSince1970) - 86_400
            let raw = container.userDefaults.array(forKey: Self.bgReloadTimestampsKey) as? [Int64] ?? []
            return raw.filter { $0 >= cutoff }.count
        }
    }

    private func consumeBackgroundBudgetIfAvailable(
        container: AppGroupContainer,
        now: Date
    ) -> Bool {
        lock.withLock {
            let nowSec = Int64(now.timeIntervalSince1970)
            let cutoff = nowSec - 86_400
            let existing = (container.userDefaults.array(forKey: Self.bgReloadTimestampsKey) as? [NSNumber] ?? [])
                .map { $0.int64Value }
                .filter { $0 >= cutoff }

            guard existing.count < Self.maxBackgroundReloadsPer24Hours else {
                container.userDefaults.set(existing, forKey: Self.bgReloadTimestampsKey)
                return false
            }

            var updated = existing
            updated.append(nowSec)
            container.userDefaults.set(updated, forKey: Self.bgReloadTimestampsKey)
            return true
        }
    }
}
