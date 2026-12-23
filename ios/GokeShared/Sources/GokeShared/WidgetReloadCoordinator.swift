import Foundation
import GokeCoreModel
#if canImport(WidgetKit)
    import WidgetKit
#endif

public typealias GokeWidgetKind = GokeCoreModel.GokeWidgetKind
public typealias WidgetReloadSource = GokeCoreModel.WidgetReloadSource

/// Coordinates atomic widget snapshot persistence, FNV-1a content-hash deduplication,
/// selective per-kind WidgetKit reloading, and a 24-hour background reload budget guard.
public final class WidgetReloadCoordinator: Sendable {
    public static let shared = WidgetReloadCoordinator()

    public static let maxBackgroundReloadsPer24Hours = WidgetReloadBudget.defaultMaxPer24Hours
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

    /// Reloads the specified set of widget kinds, enforcing the per-kind 36/24h background budget guard
    /// when `source == .background` and trimming partial-budget batches in deterministic priority order.
    @discardableResult
    public func reload(
        kinds: Set<GokeWidgetKind>,
        source: WidgetReloadSource,
        container: AppGroupContainer = .shared,
        now: Date = Date()
    ) -> Bool {
        guard !kinds.isEmpty else { return false }

        let allowedKinds: [GokeWidgetKind]
        if source == .background {
            allowedKinds = consumeBackgroundBudget(for: kinds, container: container, now: now)
        } else {
            allowedKinds = GokeWidgetKind.prioritized(kinds)
        }

        guard !allowedKinds.isEmpty else {
            return false
        }

        #if canImport(WidgetKit)
            for kind in allowedKinds {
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

    /// Returns the number of individual background widget reloads recorded in the trailing 24 hours.
    public func backgroundReloadCountLast24Hours(
        container: AppGroupContainer = .shared,
        now: Date = Date()
    ) -> Int {
        lock.withLock {
            let existing = Self.readBackgroundTimestamps(from: container.userDefaults)
            return WidgetReloadBudget.activeTimestamps(from: existing, now: now).count
        }
    }

    private func consumeBackgroundBudget(
        for kinds: Set<GokeWidgetKind>,
        container: AppGroupContainer,
        now: Date
    ) -> [GokeWidgetKind] {
        lock.withLock {
            let existing = Self.readBackgroundTimestamps(from: container.userDefaults)
            let decision = WidgetReloadBudget.evaluate(
                requestedKinds: kinds,
                source: .background,
                existingTimestamps: existing,
                now: now,
                maxPer24Hours: Self.maxBackgroundReloadsPer24Hours
            )
            container.userDefaults.set(decision.updatedTimestamps, forKey: Self.bgReloadTimestampsKey)
            return decision.allowedKinds
        }
    }

    private static func readBackgroundTimestamps(from defaults: UserDefaults) -> [Int64] {
        let rawArray = defaults.array(forKey: Self.bgReloadTimestampsKey) ?? []
        return rawArray.compactMap { element in
            if let value = element as? Int64 { return value }
            if let value = element as? Int { return Int64(value) }
            if let number = element as? NSNumber { return number.int64Value }
            return nil
        }
    }
}
