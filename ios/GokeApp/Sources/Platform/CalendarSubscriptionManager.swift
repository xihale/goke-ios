import Foundation
import GokeCore
import Observation

public struct SubscriptionRefreshSummary: Sendable, Hashable {
    public let refreshedCount: Int
    public let notModifiedCount: Int
    public let failedCount: Int

    public init(refreshedCount: Int, notModifiedCount: Int, failedCount: Int) {
        self.refreshedCount = refreshedCount
        self.notModifiedCount = notModifiedCount
        self.failedCount = failedCount
    }
}

/// Manages native in-app ICS URL calendar subscriptions independently of EventKit permissions
/// and editable `AppSnapshot.events`.
@MainActor
@Observable
public final class CalendarSubscriptionManager {
    public private(set) var subscriptions: [CalendarSubscription] = []
    public private(set) var eventsBySubscription: [String: [Event]] = [:]
    public private(set) var refreshingIds: Set<String> = []
    public private(set) var isRefreshingAll: Bool = false
    /// Monotonic revision incremented on any subscription or cached-event mutation so Calendar/Today caches invalidate cleanly.
    public private(set) var revision: UInt64 = 0

    @ObservationIgnored private let store: CalendarSubscriptionStore?
    @ObservationIgnored private let fetcher: any IcsFeedFetching
    @ObservationIgnored private let clock: @Sendable () -> Int64
    @ObservationIgnored private var loaded = false

    public var enabledOverlayEvents: [SubscribedEvent] {
        var result: [SubscribedEvent] = []
        for sub in subscriptions where sub.enabled {
            let events = eventsBySubscription[sub.id] ?? []
            for ev in events {
                var tinted = ev
                tinted.colorIndex = sub.colorIndex
                result.append(
                    SubscribedEvent(
                        subscriptionId: sub.id,
                        subscriptionTitle: sub.title,
                        event: tinted
                    )
                )
            }
        }
        return result
    }

    public var hasAutomaticSchedule: Bool {
        subscriptions.contains { $0.enabled && $0.refreshInterval.isAutomatic }
    }

    public init(
        store: CalendarSubscriptionStore?,
        fetcher: any IcsFeedFetching = URLSessionIcsFeedFetcher(),
        clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.store = store
        self.fetcher = fetcher
        self.clock = clock
    }

    public func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        guard let store else { return }
        let payload = store.load()
        self.subscriptions = payload.subscriptions
        self.eventsBySubscription = payload.eventsBySubscription
        self.revision &+= 1
    }

    public func addSubscription(
        rawUrl: String,
        title: String,
        colorIndex: Int,
        refreshInterval: SubscriptionRefreshInterval,
        allowInsecureHttp: Bool
    ) async -> Result<CalendarSubscription, SubscriptionError> {
        ensureLoaded()
        let validation = SubscriptionUrlValidator.validate(rawUrl, allowInsecureHttp: allowInsecureHttp)
        let normalizedUrl: String
        let isHttp: Bool
        let suggestedTitle: String
        switch validation {
        case .valid(let url, let http, let suggested):
            normalizedUrl = url
            isHttp = http
            suggestedTitle = suggested
        case .invalid(let reason):
            return .failure(SubscriptionError(message: Self.validationMessage(reason)))
        }

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let newSub = CalendarSubscription(
            id: UUID().uuidString.lowercased(),
            url: normalizedUrl,
            title: trimmedTitle.isEmpty ? suggestedTitle : trimmedTitle,
            colorIndex: ((colorIndex % 8) + 8) % 8,
            enabled: true,
            refreshInterval: refreshInterval,
            allowInsecureHttp: isHttp
        )
        subscriptions.append(newSub)
        persist()
        let refreshed = await refreshOneInternal(id: newSub.id, adoptFeedTitleIfEmpty: trimmedTitle.isEmpty)
        return .success(refreshed ?? newSub)
    }

    public func updateSubscription(
        id: String,
        rawUrl: String,
        title: String,
        colorIndex: Int,
        refreshInterval: SubscriptionRefreshInterval,
        allowInsecureHttp: Bool
    ) async -> Result<CalendarSubscription, SubscriptionError> {
        ensureLoaded()
        let validation = SubscriptionUrlValidator.validate(rawUrl, allowInsecureHttp: allowInsecureHttp)
        let normalizedUrl: String
        let isHttp: Bool
        let suggestedTitle: String
        switch validation {
        case .valid(let url, let http, let suggested):
            normalizedUrl = url
            isHttp = http
            suggestedTitle = suggested
        case .invalid(let reason):
            return .failure(SubscriptionError(message: Self.validationMessage(reason)))
        }

        guard let idx = subscriptions.firstIndex(where: { $0.id == id }) else {
            return .failure(SubscriptionError(message: "未找到该订阅"))
        }
        let existing = subscriptions[idx]
        let urlChanged = existing.url != normalizedUrl
        let safeColor = ((colorIndex % 8) + 8) % 8
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var updated = existing
        updated.url = normalizedUrl
        updated.title = trimmedTitle.isEmpty ? suggestedTitle : trimmedTitle
        updated.colorIndex = safeColor
        updated.refreshInterval = refreshInterval
        updated.allowInsecureHttp = isHttp
        if urlChanged {
            updated.etag = nil
            updated.lastModified = nil
            updated.lastError = nil
        }
        subscriptions[idx] = updated
        if var existingEvents = eventsBySubscription[id] {
            for i in existingEvents.indices {
                existingEvents[i].colorIndex = safeColor
            }
            eventsBySubscription[id] = existingEvents
        }
        persist()
        if urlChanged {
            let refreshed = await refreshOneInternal(id: id, adoptFeedTitleIfEmpty: false)
            return .success(refreshed ?? updated)
        }
        return .success(updated)
    }

    public func toggleEnabled(id: String, enabled: Bool) {
        ensureLoaded()
        guard let idx = subscriptions.firstIndex(where: { $0.id == id }) else { return }
        subscriptions[idx].enabled = enabled
        persist()
    }

    public func deleteSubscription(id: String) {
        ensureLoaded()
        subscriptions.removeAll { $0.id == id }
        eventsBySubscription.removeValue(forKey: id)
        persist()
    }

    @discardableResult
    public func refreshOne(id: String) async -> CalendarSubscription? {
        ensureLoaded()
        return await refreshOneInternal(id: id, adoptFeedTitleIfEmpty: false)
    }

    @discardableResult
    public func refreshAll(dueOnly: Bool = false) async -> SubscriptionRefreshSummary {
        ensureLoaded()
        let now = clock()
        let targets = subscriptions.filter { sub in
            dueOnly ? sub.isDue(nowMillis: now) : sub.enabled
        }
        guard !targets.isEmpty else {
            return SubscriptionRefreshSummary(refreshedCount: 0, notModifiedCount: 0, failedCount: 0)
        }
        isRefreshingAll = true
        defer { isRefreshingAll = false }
        var refreshed = 0
        var notModified = 0
        var failed = 0
        for sub in targets {
            let outcome = await refreshOneWithOutcome(id: sub.id, adoptFeedTitleIfEmpty: false)
            switch outcome {
            case .updated: refreshed += 1
            case .notModified: notModified += 1
            case .failed: failed += 1
            case .missing: break
            }
        }
        return SubscriptionRefreshSummary(
            refreshedCount: refreshed,
            notModifiedCount: notModified,
            failedCount: failed
        )
    }

    private enum InternalRefreshOutcome {
        case updated
        case notModified
        case failed
        case missing
    }

    private func refreshOneInternal(id: String, adoptFeedTitleIfEmpty: Bool) async -> CalendarSubscription? {
        _ = await refreshOneWithOutcome(id: id, adoptFeedTitleIfEmpty: adoptFeedTitleIfEmpty)
        return subscriptions.first { $0.id == id }
    }

    private func refreshOneWithOutcome(id: String, adoptFeedTitleIfEmpty: Bool) async -> InternalRefreshOutcome {
        guard let target = subscriptions.first(where: { $0.id == id }) else { return .missing }
        refreshingIds.insert(id)
        defer { refreshingIds.remove(id) }

        let result = await fetcher.fetch(
            url: target.url,
            etag: target.etag,
            lastModified: target.lastModified,
            allowInsecureHttp: target.allowInsecureHttp
        )
        let now = clock()
        guard let idx = subscriptions.firstIndex(where: { $0.id == id }) else { return .missing }

        switch result {
        case .notModified(let etag, let lastModified):
            var updated = subscriptions[idx]
            updated.etag = etag ?? updated.etag
            updated.lastModified = lastModified ?? updated.lastModified
            updated.lastCheckedAt = now
            updated.lastError = nil
            subscriptions[idx] = updated
            persist()
            return .notModified

        case .updated(let body, let etag, let lastModified):
            let parsed = IcsSubscriptionParser.parse(
                icsText: body,
                subscriptionId: id,
                colorIndex: subscriptions[idx].colorIndex,
                nowMillis: now,
                zone: .current
            )
            guard let feed = parsed.value else {
                var failedSub = subscriptions[idx]
                failedSub.lastCheckedAt = now
                failedSub.lastError = "文件不是有效的 ICS 日历格式"
                subscriptions[idx] = failedSub
                persist()
                return .failed
            }
            var updated = subscriptions[idx]
            if adoptFeedTitleIfEmpty, let calName = feed.calName, !calName.isEmpty {
                updated.title = calName
            }
            updated.etag = etag ?? updated.etag
            updated.lastModified = lastModified ?? updated.lastModified
            updated.lastSyncedAt = now
            updated.lastCheckedAt = now
            updated.lastError = nil
            updated.eventCount = feed.events.count
            subscriptions[idx] = updated
            eventsBySubscription[id] = feed.events
            persist()
            return .updated

        case .failed(let message):
            // Retain previously cached events and record non-blocking error.
            var failedSub = subscriptions[idx]
            failedSub.lastCheckedAt = now
            failedSub.lastError = message
            subscriptions[idx] = failedSub
            persist()
            return .failed
        }
    }

    private func persist() {
        revision &+= 1
        guard let store else { return }
        let payload = CalendarSubscriptionPayload(
            subscriptions: subscriptions,
            eventsBySubscription: eventsBySubscription
        )
        try? store.save(payload)
    }

    public static func validationMessage(_ reason: SubscriptionUrlInvalidReason) -> String {
        switch reason {
        case .blank: return "请输入订阅链接"
        case .unsupportedScheme: return "仅支持 https://、webcal:// 或已确认的 http:// 链接"
        case .malformed: return "链接格式无效，请检查后重试"
        case .insecureHttpRequiresConfirmation: return "明文 http:// 链接需勾选安全确认后才能添加"
        }
    }
}

public struct SubscriptionError: LocalizedError, Sendable {
    public let message: String

    public init(message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}
