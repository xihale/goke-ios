import Foundation

/// Trigger source for a WebDAV sync attempt.
public enum WebDavSyncTrigger: Sendable, Equatable, Hashable {
    /// Explicit user-initiated sync (always bypasses cooldown, power/thermal gating, and failure backoff).
    case manual
    /// Debounced sync triggered by a local data edit (honors power/thermal gating and failure backoff,
    /// but bypasses the periodic cooldown so edits sync promptly).
    case debouncedLocalEdit
    /// Automatic sync triggered on app launch or foreground resume.
    case automaticForeground
    /// Automatic sync triggered by `BGAppRefreshTask`.
    case automaticBackground
}

/// Policy parameters governing automatic WebDAV sync cooldown and exponential failure backoff.
public struct WebDavSyncGatePolicy: Sendable, Equatable, Hashable {
    public var foregroundCooldownMillis: Int64
    public var backgroundCooldownMillis: Int64
    public var baseBackoffMillis: Int64
    public var maxBackoffMillis: Int64

    public static let `default` = WebDavSyncGatePolicy()

    public init(
        foregroundCooldownMillis: Int64 = 5 * 60 * 1000,
        backgroundCooldownMillis: Int64 = 15 * 60 * 1000,
        baseBackoffMillis: Int64 = 2 * 60 * 1000,
        maxBackoffMillis: Int64 = 6 * 60 * 60 * 1000
    ) {
        self.foregroundCooldownMillis = foregroundCooldownMillis
        self.backgroundCooldownMillis = backgroundCooldownMillis
        self.baseBackoffMillis = baseBackoffMillis
        self.maxBackoffMillis = maxBackoffMillis
    }
}

/// Evaluation outcome of `WebDavSyncGate.evaluate(...)`.
public enum WebDavSyncGateDecision: Sendable, Equatable, Hashable {
    case allow
    case deferLowPower
    case deferThermal
    case deferBackoff(retryAfterMillis: Int64)
    case deferCooldown(remainingMillis: Int64)

    public var isAllowed: Bool {
        self == .allow
    }
}

/// Pure gating and exponential backoff helper for automatic WebDAV sync.
public enum WebDavSyncGate {
    /// Evaluates whether a WebDAV sync should run now or be deferred.
    public static func evaluate(
        trigger: WebDavSyncTrigger,
        lastSyncedAtMillis: Int64,
        nextRetryAfterMillis: Int64,
        nowMillis: Int64,
        isLowPowerModeEnabled: Bool,
        isThermallyThrottled: Bool,
        policy: WebDavSyncGatePolicy = .default
    ) -> WebDavSyncGateDecision {
        if trigger == .manual {
            return .allow
        }
        if isLowPowerModeEnabled {
            return .deferLowPower
        }
        if isThermallyThrottled {
            return .deferThermal
        }
        if nextRetryAfterMillis > nowMillis {
            return .deferBackoff(retryAfterMillis: nextRetryAfterMillis)
        }

        let cooldownMillis: Int64 =
            switch trigger {
            case .manual, .debouncedLocalEdit:
                0
            case .automaticForeground:
                policy.foregroundCooldownMillis
            case .automaticBackground:
                policy.backgroundCooldownMillis
            }

        if cooldownMillis > 0, lastSyncedAtMillis > 0, nowMillis >= lastSyncedAtMillis {
            let elapsed = nowMillis - lastSyncedAtMillis
            if elapsed < cooldownMillis {
                return .deferCooldown(remainingMillis: cooldownMillis - elapsed)
            }
        }

        return .allow
    }

    /// Computes capped exponential backoff duration in milliseconds for `consecutiveFailures` (>= 1).
    public static func backoffMillis(
        consecutiveFailures: Int,
        policy: WebDavSyncGatePolicy = .default
    ) -> Int64 {
        guard consecutiveFailures > 0, policy.baseBackoffMillis > 0, policy.maxBackoffMillis > 0 else {
            return 0
        }
        let exponent = min(consecutiveFailures - 1, 20)
        let multiplier = Int64(1) << exponent
        let (raw, overflow) = policy.baseBackoffMillis.multipliedReportingOverflow(by: multiplier)
        if overflow || raw > policy.maxBackoffMillis {
            return policy.maxBackoffMillis
        }
        return raw
    }

    /// Computes the next failure count and retry-after timestamp after an automatic sync error.
    public static func nextFailureState(
        consecutiveFailures: Int,
        nowMillis: Int64,
        policy: WebDavSyncGatePolicy = .default
    ) -> (consecutiveFailures: Int, nextRetryAfterMillis: Int64) {
        let nextFailures = max(0, consecutiveFailures) + 1
        let delay = backoffMillis(consecutiveFailures: nextFailures, policy: policy)
        return (nextFailures, nowMillis + delay)
    }
}
