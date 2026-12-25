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
        eventCount: Int = 0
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
    }

    public func isDue(nowMillis: Int64) -> Bool {
        guard enabled, let interval = refreshInterval.intervalMillis else { return false }
        guard let checked = lastCheckedAt ?? lastSyncedAt else { return true }
        return nowMillis - checked >= interval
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
