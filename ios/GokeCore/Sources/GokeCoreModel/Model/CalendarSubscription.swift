import Foundation

/// Auto-refresh cadence for an ICS URL calendar subscription.
public enum SubscriptionRefreshInterval: String, Codable, Sendable, Hashable, CaseIterable {
    case HOURS_6
    case HOURS_12
    case HOURS_24
    case MANUAL

    public var intervalMillis: Int64? {
        switch self {
        case .HOURS_6: return 6 * 60 * 60 * 1000
        case .HOURS_12: return 12 * 60 * 60 * 1000
        case .HOURS_24: return 24 * 60 * 60 * 1000
        case .MANUAL: return nil
        }
    }

    public var isAutomatic: Bool {
        intervalMillis != nil
    }

    public var displayLabel: String {
        switch self {
        case .HOURS_6: return "每 6 小时"
        case .HOURS_12: return "每 12 小时"
        case .HOURS_24: return "每 24 小时"
        case .MANUAL: return "仅手动"
        }
    }
}

/// Pure, deterministic exponential failure backoff and Low Power Mode interval scaling
/// helpers for ICS calendar subscription refreshes.
public enum CalendarSubscriptionBackoff: Sendable {
    public static let baseFailureBackoffMillis: Int64 = 15 * 60 * 1000
    public static let maxFailureBackoffMillis: Int64 = 24 * 60 * 60 * 1000
    public static let lowPowerMaxFailureBackoffMillis: Int64 = 48 * 60 * 60 * 1000

    /// Returns the effective polling interval in milliseconds (1x normal, 2x in Low Power Mode).
    public static func effectiveIntervalMillis(
        baseIntervalMillis: Int64,
        isLowPowerMode: Bool
    ) -> Int64 {
        guard isLowPowerMode else { return baseIntervalMillis }
        let doubled = baseIntervalMillis.multipliedReportingOverflow(by: 2)
        return doubled.overflow ? Int64.max : doubled.partialValue
    }

    /// Computes bounded exponential backoff duration in milliseconds:
    /// - Normal mode: 15m -> 30m -> 1h -> 2h -> 4h -> 8h -> 16h -> 24h cap
    /// - Low Power Mode: 15m -> 30m -> 1h -> 2h -> 4h -> 8h -> 16h -> 32h -> 48h cap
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

    /// Computes the epoch millisecond timestamp until which automatic refreshes should wait after a failure.
    public static func nextFailureRetryAtMillis(
        nowMillis: Int64,
        consecutiveFailures: Int,
        isLowPowerMode: Bool = false
    ) -> Int64 {
        let backoff = failureBackoffMillis(
            consecutiveFailures: consecutiveFailures,
            isLowPowerMode: isLowPowerMode
        )
        let sum = nowMillis.addingReportingOverflow(backoff)
        return sum.overflow ? Int64.max : sum.partialValue
    }

    /// Returns `true` when an automatic refresh should be skipped due to an active failure backoff window.
    public static func isInFailureBackoff(
        nowMillis: Int64,
        retryAfterMillis: Int64?,
        bypass: Bool = false
    ) -> Bool {
        guard !bypass, let retryAfterMillis, retryAfterMillis > 0 else { return false }
        return nowMillis < retryAfterMillis
    }
}

/// Persisted metadata for a remote read-only ICS calendar subscription.
/// Stored in a dedicated local JSON store separate from editable `AppSnapshot.events`.
public struct CalendarSubscription: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var url: String
    public var title: String
    public var colorIndex: Int
    public var enabled: Bool
    public var refreshInterval: SubscriptionRefreshInterval
    public var allowInsecureHttp: Bool
    public var etag: String?
    public var lastModified: String?
    public var lastSyncedAt: Int64?
    public var lastCheckedAt: Int64?
    public var lastError: String?
    public var eventCount: Int
    public var consecutiveFailures: Int
    public var retryAfterMillis: Int64?

    private enum CodingKeys: String, CodingKey {
        case id
        case url
        case title
        case colorIndex
        case enabled
        case refreshInterval
        case allowInsecureHttp
        case etag
        case lastModified
        case lastSyncedAt
        case lastCheckedAt
        case lastError
        case eventCount
        case consecutiveFailures
        case retryAfterMillis
    }

    public init(
        id: String,
        url: String,
        title: String,
        colorIndex: Int = 4,
        enabled: Bool = true,
        refreshInterval: SubscriptionRefreshInterval = .HOURS_12,
        allowInsecureHttp: Bool = false,
        etag: String? = nil,
        lastModified: String? = nil,
        lastSyncedAt: Int64? = nil,
        lastCheckedAt: Int64? = nil,
        lastError: String? = nil,
        eventCount: Int = 0,
        consecutiveFailures: Int = 0,
        retryAfterMillis: Int64? = nil
    ) {
        self.id = id
        self.url = url
        self.title = title
        self.colorIndex = colorIndex
        self.enabled = enabled
        self.refreshInterval = refreshInterval
        self.allowInsecureHttp = allowInsecureHttp
        self.etag = etag
        self.lastModified = lastModified
        self.lastSyncedAt = lastSyncedAt
        self.lastCheckedAt = lastCheckedAt
        self.lastError = lastError
        self.eventCount = eventCount
        self.consecutiveFailures = consecutiveFailures
        self.retryAfterMillis = retryAfterMillis
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.url = try container.decode(String.self, forKey: .url)
        self.title = try container.decode(String.self, forKey: .title)
        self.colorIndex = try container.decode(Int.self, forKey: .colorIndex)
        self.enabled = try container.decode(Bool.self, forKey: .enabled)
        self.refreshInterval = try container.decode(SubscriptionRefreshInterval.self, forKey: .refreshInterval)
        self.allowInsecureHttp = try container.decode(Bool.self, forKey: .allowInsecureHttp)
        self.etag = try container.decodeIfPresent(String.self, forKey: .etag)
        self.lastModified = try container.decodeIfPresent(String.self, forKey: .lastModified)
        self.lastSyncedAt = try container.decodeIfPresent(Int64.self, forKey: .lastSyncedAt)
        self.lastCheckedAt = try container.decodeIfPresent(Int64.self, forKey: .lastCheckedAt)
        self.lastError = try container.decodeIfPresent(String.self, forKey: .lastError)
        self.eventCount = try container.decode(Int.self, forKey: .eventCount)
        self.consecutiveFailures = try container.decodeIfPresent(Int.self, forKey: .consecutiveFailures) ?? 0
        self.retryAfterMillis = try container.decodeIfPresent(Int64.self, forKey: .retryAfterMillis)
    }

    public func isDue(nowMillis: Int64, isLowPowerMode: Bool = false) -> Bool {
        guard enabled, let baseInterval = refreshInterval.intervalMillis else { return false }
        if CalendarSubscriptionBackoff.isInFailureBackoff(
            nowMillis: nowMillis,
            retryAfterMillis: retryAfterMillis
        ) {
            return false
        }
        guard let checked = lastCheckedAt ?? lastSyncedAt else { return true }
        let effectiveInterval = CalendarSubscriptionBackoff.effectiveIntervalMillis(
            baseIntervalMillis: baseInterval,
            isLowPowerMode: isLowPowerMode
        )
        return nowMillis - checked >= effectiveInterval
    }
}

/// Read-only overlay event belonging to an enabled ICS calendar subscription.
public struct SubscribedEvent: Sendable, Hashable {
    public let subscriptionId: String
    public let subscriptionTitle: String
    public let event: Event

    public init(subscriptionId: String, subscriptionTitle: String, event: Event) {
        self.subscriptionId = subscriptionId
        self.subscriptionTitle = subscriptionTitle
        self.event = event
    }
}

public enum SubscriptionUrlInvalidReason: Sendable, Hashable {
    case blank
    case unsupportedScheme
    case malformed
    case insecureHttpRequiresConfirmation
}

public enum SubscriptionUrlValidationResult: Sendable, Hashable {
    case valid(normalizedUrl: String, isInsecureHttp: Bool, suggestedTitle: String)
    case invalid(SubscriptionUrlInvalidReason)
}

public enum SubscriptionUrlValidator {
    public static func validate(
        _ rawInput: String,
        allowInsecureHttp: Bool = false
    ) -> SubscriptionUrlValidationResult {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .invalid(.blank) }

        let normalized: String
        let lower = trimmed.lowercased()
        if lower.hasPrefix("webcal://") {
            normalized = "https://" + trimmed.dropFirst("webcal://".count)
        } else if lower.hasPrefix("webcals://") {
            normalized = "https://" + trimmed.dropFirst("webcals://".count)
        } else {
            normalized = trimmed
        }

        guard let components = URLComponents(string: normalized),
            let rawScheme = components.scheme?.lowercased()
        else {
            return .invalid(.malformed)
        }

        guard rawScheme == "https" || rawScheme == "http" else {
            return .invalid(.unsupportedScheme)
        }

        guard let host = components.host, !host.isEmpty else {
            return .invalid(.malformed)
        }

        let isHttp = rawScheme == "http"
        if isHttp && !allowInsecureHttp {
            return .invalid(.insecureHttpRequiresConfirmation)
        }

        let suggestedTitle = deriveSuggestedTitle(host: host, path: components.path)
        return .valid(normalizedUrl: normalized, isInsecureHttp: isHttp, suggestedTitle: suggestedTitle)
    }

    public static func deriveSuggestedTitle(host: String, path: String) -> String {
        let segments = path.split(separator: "/").filter { !$0.isEmpty }
        if let last = segments.last {
            let decoded = String(last).removingPercentEncoding ?? String(last)
            let stripped: String
            if decoded.lowercased().hasSuffix(".ics") {
                stripped = String(decoded.dropLast(4))
            } else if decoded.lowercased().hasSuffix(".ical") {
                stripped = String(decoded.dropLast(5))
            } else {
                stripped = decoded
            }
            let cleaned =
                stripped
                .replacingOccurrences(of: "-", with: " ")
                .replacingOccurrences(of: "_", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty && cleaned.lowercased() != "basic" && cleaned.lowercased() != "calendar" {
                return cleaned
            }
        }
        return host
    }
}
