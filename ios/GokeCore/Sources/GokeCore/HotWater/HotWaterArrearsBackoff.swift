import Foundation

/// Pure, deterministic failure backoff and polling interval helpers for hot-water arrears checks.
public enum HotWaterArrearsBackoff: Sendable {
    public static let checkIntervalSeconds: TimeInterval = 6 * 60 * 60
    public static let lowPowerCheckIntervalSeconds: TimeInterval = 12 * 60 * 60
    public static let baseFailureBackoffMillis: Int64 = 15 * 60 * 1000
    public static let maxFailureBackoffMillis: Int64 = 6 * 60 * 60 * 1000
    public static let lowPowerMaxFailureBackoffMillis: Int64 = 12 * 60 * 60 * 1000

    /// Returns the normal polling interval in seconds (6h normal, 12h in Low Power Mode).
    public static func effectiveIntervalSeconds(isLowPowerMode: Bool) -> TimeInterval {
        isLowPowerMode ? lowPowerCheckIntervalSeconds : checkIntervalSeconds
    }

    /// Returns the normal polling interval in milliseconds (6h normal, 12h in Low Power Mode).
    public static func effectiveIntervalMillis(isLowPowerMode: Bool) -> Int64 {
        Int64(effectiveIntervalSeconds(isLowPowerMode: isLowPowerMode) * 1000)
    }

    /// Whether a `HotWaterErrorCode` is a retryable failure that should advance exponential backoff
    /// rather than applying full-interval suppression.
    public static func isRetryableFailure(_ code: HotWaterErrorCode) -> Bool {
        switch code {
        case .networkError:
            return true
        case .none, .notBound, .noMeterInfo, .noBlePermission, .bluetoothDisabled,
            .deviceNotFound, .deviceDisabled, .insufficientBalance, .authFailed,
            .bleError, .busy, .unsupported:
            return false
        }
    }

    /// Computes bounded exponential backoff duration in milliseconds:
    /// - Normal mode: 15m -> 30m -> 1h -> 2h -> 4h -> 6h cap
    /// - Low Power Mode: 15m -> 30m -> 1h -> 2h -> 4h -> 8h -> 12h cap
    public static func failureBackoffMillis(
        consecutiveFailures: Int,
        isLowPowerMode: Bool = false
    ) -> Int64 {
        guard consecutiveFailures > 0 else { return 0 }
        let capMillis = isLowPowerMode ? lowPowerMaxFailureBackoffMillis : maxFailureBackoffMillis
        let shift = min(consecutiveFailures - 1, 20)
        let scaled = baseFailureBackoffMillis.multipliedReportingOverflow(by: Int64(1) << shift)
        if scaled.overflow {
            return capMillis
        }
        return min(scaled.partialValue, capMillis)
    }

    /// Computes the epoch millisecond timestamp until which automatic checks should wait after a retryable failure.
    public static func nextFailureRetryAtMillis(
        nowMillis: Int64,
        consecutiveFailures: Int,
        isLowPowerMode: Bool = false
    ) -> Int64 {
        nowMillis
            + failureBackoffMillis(
                consecutiveFailures: consecutiveFailures,
                isLowPowerMode: isLowPowerMode
            )
    }

    /// Computes the epoch millisecond timestamp until which automatic checks should wait after a non-retryable error
    /// (suppresses automatic retries for a full polling interval without overwriting `lastCheckAt`).
    public static func nextNonRetryableRetryAtMillis(
        nowMillis: Int64,
        isLowPowerMode: Bool = false
    ) -> Int64 {
        nowMillis + effectiveIntervalMillis(isLowPowerMode: isLowPowerMode)
    }

    /// Returns `true` when an automatic arrears check should be skipped due to an active failure backoff window.
    public static func isInFailureBackoff(
        nowMillis: Int64,
        retryAfterMillis: Int64?,
        bypass: Bool = false
    ) -> Bool {
        guard !bypass, let retryAfterMillis, retryAfterMillis > 0 else { return false }
        return nowMillis < retryAfterMillis
    }

    /// Returns `true` when an automatic foreground check is due (not in failure backoff and normal interval elapsed).
    public static func shouldRunAutomaticCheck(
        nowMillis: Int64,
        lastCheckAtMillis: Int64,
        retryAfterMillis: Int64?,
        isLowPowerMode: Bool = false
    ) -> Bool {
        if isInFailureBackoff(nowMillis: nowMillis, retryAfterMillis: retryAfterMillis, bypass: false) {
            return false
        }
        let intervalMs = effectiveIntervalMillis(isLowPowerMode: isLowPowerMode)
        if lastCheckAtMillis > 0, (nowMillis - lastCheckAtMillis) < intervalMs {
            return false
        }
        return true
    }

    /// Computes the next `BGAppRefreshTaskRequest` delay in seconds.
    /// - When `consecutiveFailures == 0`: uses the normal 6h (or 12h Low Power Mode) interval,
    ///   or any remaining active `retryAfterMillis` if larger.
    /// - When `consecutiveFailures > 0`: extends the normal interval by the bounded exponential failure backoff
    ///   (up to 12h normal / 24h Low Power Mode), ensuring consecutive background failures delay `earliestBeginDate`.
    public static func nextBackgroundRefreshDelaySeconds(
        nowMillis: Int64,
        consecutiveFailures: Int,
        retryAfterMillis: Int64? = nil,
        isLowPowerMode: Bool = false
    ) -> TimeInterval {
        let baseInterval = effectiveIntervalSeconds(isLowPowerMode: isLowPowerMode)
        let backoffSeconds =
            TimeInterval(
                failureBackoffMillis(
                    consecutiveFailures: consecutiveFailures,
                    isLowPowerMode: isLowPowerMode
                )
            ) / 1000.0
        let extendedDelay = baseInterval + backoffSeconds
        let remainingRetrySeconds: TimeInterval
        if let retryAfterMillis, retryAfterMillis > nowMillis {
            remainingRetrySeconds = TimeInterval(retryAfterMillis - nowMillis) / 1000.0
        } else {
            remainingRetrySeconds = 0
        }
        return max(extendedDelay, remainingRetrySeconds)
    }
}
