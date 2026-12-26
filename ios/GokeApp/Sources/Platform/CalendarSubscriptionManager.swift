import Foundation
import GokeCore
import Observation

public enum IcsFetchOutcome: Sendable {
    case updated(body: String, etag: String?, lastModified: String?)
    case notModified(etag: String?, lastModified: String?)
    case failed(message: String)
}

public protocol IcsFeedFetching: Sendable {
    func fetch(
        url: String,
        etag: String?,
        lastModified: String?,
        allowInsecureHttp: Bool
    ) async -> IcsFetchOutcome
}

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

private final class SafeRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    let allowInsecureHttp: Bool
    let maxRedirects: Int

    init(allowInsecureHttp: Bool, maxRedirects: Int = 5) {
        self.allowInsecureHttp = allowInsecureHttp
        self.maxRedirects = maxRedirects
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let nextURL = request.url, let nextScheme = nextURL.scheme?.lowercased() else {
            return nil
        }
        guard nextScheme == "https" || (nextScheme == "http" && allowInsecureHttp) else {
            return nil
        }
        if let prevScheme = response.url?.scheme?.lowercased(),
            prevScheme == "https",
            nextScheme == "http",
            !allowInsecureHttp
        {
            return nil
        }
        return request
    }
}

/// Default `URLSession` ICS feed fetcher with 15s timeout, 5 MB cap, conditional headers,
/// 304 Not Modified handling, and safe redirect protection.
public struct URLSessionIcsFeedFetcher: IcsFeedFetching {
    public static let defaultTimeoutSeconds: TimeInterval = 15
    public static let maxResponseBytes: Int = 5 * 1024 * 1024

    public let timeoutSeconds: TimeInterval
    public let maxBytes: Int

    public init(
        timeoutSeconds: TimeInterval = defaultTimeoutSeconds,
        maxBytes: Int = maxResponseBytes
    ) {
        self.timeoutSeconds = timeoutSeconds
        self.maxBytes = maxBytes
    }

    public func fetch(
        url: String,
        etag: String?,
        lastModified: String?,
        allowInsecureHttp: Bool
    ) async -> IcsFetchOutcome {
        guard let targetURL = URL(string: url) else {
            return .failed(message: "订阅链接格式无效")
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let delegate = SafeRedirectDelegate(allowInsecureHttp: allowInsecureHttp)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: targetURL, timeoutInterval: timeoutSeconds)
        request.httpMethod = "GET"
        request.setValue("text/calendar, text/plain;q=0.9, */*;q=0.5", forHTTPHeaderField: "Accept")
        request.setValue("Goke-iOS/1.0", forHTTPHeaderField: "User-Agent")
        if let etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let lastModified, !lastModified.isEmpty {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failed(message: "无法解析服务器响应")
            }
            if let finalScheme = http.url?.scheme?.lowercased(),
                finalScheme == "http",
                !allowInsecureHttp
            {
                return .failed(message: "链接被重定向至不安全的 http://，已拦截")
            }
            let respEtag = http.value(forHTTPHeaderField: "ETag")
            let respLastModified = http.value(forHTTPHeaderField: "Last-Modified")

            if http.statusCode == 304 {
                return .notModified(etag: respEtag, lastModified: respLastModified)
            }
            if (300..<400).contains(http.statusCode) {
                return .failed(message: "链接重定向被安全策略拦截")
            }
            guard (200..<300).contains(http.statusCode) else {
                return .failed(message: "服务器返回 HTTP \(http.statusCode)")
            }
            if http.expectedContentLength > Int64(maxBytes) || data.count > maxBytes {
                return .failed(message: "订阅文件超过 5 MB 上限")
            }
            guard
                let body = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1)
            else {
                return .failed(message: "无法解码 ICS 文本内容")
            }
            return .updated(body: body, etag: respEtag, lastModified: respLastModified)
        } catch let err as URLError {
            if err.code == .timedOut {
                return .failed(message: "请求超时（超过 15 秒）")
            }
            if err.code == .notConnectedToInternet || err.code == .networkConnectionLost {
                return .failed(message: "网络不可用，已保留上次缓存")
            }
            return .failed(message: "网络请求失败，请稍后重试")
        } catch {
            return .failed(message: "刷新失败，请稍后重试")
        }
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

    @ObservationIgnored private let persistenceQueue: CalendarSubscriptionPersistenceQueue?
    @ObservationIgnored private let fetcher: any IcsFeedFetching
    @ObservationIgnored private let clock: @Sendable () -> Int64
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var pendingToggleBeforeLoad: [String: Bool] = [:]
    @ObservationIgnored private var pendingDeletedIdsBeforeLoad: Set<String> = []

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

    public convenience init(
        store: CalendarSubscriptionStore?,
        fetcher: any IcsFeedFetching = URLSessionIcsFeedFetcher(),
        clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.init(storage: store, fetcher: fetcher, clock: clock)
    }

    public init(
        storage: (any CalendarSubscriptionStoring)?,
        fetcher: any IcsFeedFetching = URLSessionIcsFeedFetcher(),
        clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.persistenceQueue = storage.map(CalendarSubscriptionPersistenceQueue.init(store:))
        self.fetcher = fetcher
        self.clock = clock
    }

    /// Non-blocking entry point for `.onAppear` / `.task` callers that starts a deduplicated
    /// background load off `@MainActor` if not yet loaded.
    public func ensureLoaded() {
        guard !isLoaded, loadTask == nil else { return }
        guard let queue = persistenceQueue else {
            isLoaded = true
            return
        }
        loadTask = Task { @MainActor [weak self] in
            let payload = await queue.loadAsync()
            guard let self else { return }
            self.applyLoadedPayload(payload)
            self.isLoaded = true
            self.loadTask = nil
        }
    }

    /// Awaits the deduplicated off-main-actor load before reading or mutating subscription state.
    public func loadIfNeeded() async {
        guard !isLoaded else { return }
        ensureLoaded()
        if let task = loadTask {
            await task.value
        }
    }

    /// Awaits completion of any in-flight load and all pending serialized background disk writes.
    public func flushPendingPersist() async {
        if let task = loadTask {
            await task.value
        }
        await persistenceQueue?.flush()
    }

    private func applyLoadedPayload(_ payload: CalendarSubscriptionPayload) {
        var loadedSubs = payload.subscriptions
        var loadedEvents = payload.eventsBySubscription
        var appliedPreLoadMutation = false

        if !pendingDeletedIdsBeforeLoad.isEmpty {
            let beforeCount = loadedSubs.count
            loadedSubs.removeAll { pendingDeletedIdsBeforeLoad.contains($0.id) }
            if loadedSubs.count != beforeCount {
                appliedPreLoadMutation = true
            }
            for id in pendingDeletedIdsBeforeLoad where loadedEvents.removeValue(forKey: id) != nil {
                appliedPreLoadMutation = true
            }
            pendingDeletedIdsBeforeLoad.removeAll()
        }

        if !pendingToggleBeforeLoad.isEmpty {
            for (id, enabled) in pendingToggleBeforeLoad {
                if let idx = loadedSubs.firstIndex(where: { $0.id == id }) {
                    loadedSubs[idx].enabled = enabled
                    appliedPreLoadMutation = true
                }
            }
            pendingToggleBeforeLoad.removeAll()
        }

        self.subscriptions = loadedSubs
        self.eventsBySubscription = loadedEvents
        if appliedPreLoadMutation {
            persist()
        } else {
            self.revision &+= 1
        }
    }

    public func addSubscription(
        rawUrl: String,
        title: String,
        colorIndex: Int,
        refreshInterval: SubscriptionRefreshInterval,
        allowInsecureHttp: Bool
    ) async -> Result<CalendarSubscription, SubscriptionError> {
        await loadIfNeeded()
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
        await loadIfNeeded()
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
        guard isLoaded else {
            if !pendingDeletedIdsBeforeLoad.contains(id) {
                pendingToggleBeforeLoad[id] = enabled
            }
            return
        }
        guard let idx = subscriptions.firstIndex(where: { $0.id == id }) else { return }
        subscriptions[idx].enabled = enabled
        persist()
    }

    public func deleteSubscription(id: String) {
        ensureLoaded()
        guard isLoaded else {
            pendingDeletedIdsBeforeLoad.insert(id)
            pendingToggleBeforeLoad.removeValue(forKey: id)
            return
        }
        subscriptions.removeAll { $0.id == id }
        eventsBySubscription.removeValue(forKey: id)
        persist()
    }

    @discardableResult
    public func refreshOne(id: String) async -> CalendarSubscription? {
        await loadIfNeeded()
        return await refreshOneInternal(id: id, adoptFeedTitleIfEmpty: false)
    }

    @discardableResult
    public func refreshAll(dueOnly: Bool = false) async -> SubscriptionRefreshSummary {
        await loadIfNeeded()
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
            let outcome = await refreshOneWithOutcome(
                id: sub.id,
                adoptFeedTitleIfEmpty: false,
                shouldPersist: false
            )
            switch outcome {
            case .updated: refreshed += 1
            case .notModified: notModified += 1
            case .failed: failed += 1
            case .missing: break
            }
        }
        if refreshed + notModified + failed > 0 {
            persist()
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

    private func refreshOneWithOutcome(
        id: String,
        adoptFeedTitleIfEmpty: Bool,
        shouldPersist: Bool = true
    ) async -> InternalRefreshOutcome {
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
            if shouldPersist {
                persist()
            }
            return .notModified

        case .updated(let body, let etag, let lastModified):
            let colorIndex = subscriptions[idx].colorIndex
            let zone = TimeZone.current
            let parsed = await Task.detached(priority: .utility) {
                IcsSubscriptionParser.parse(
                    icsText: body,
                    subscriptionId: id,
                    colorIndex: colorIndex,
                    nowMillis: now,
                    zone: zone
                )
            }.value
            guard let currentIdx = subscriptions.firstIndex(where: { $0.id == id }) else { return .missing }
            guard let feed = parsed.value else {
                var failedSub = subscriptions[currentIdx]
                failedSub.lastCheckedAt = now
                failedSub.lastError = "文件不是有效的 ICS 日历格式"
                subscriptions[currentIdx] = failedSub
                if shouldPersist {
                    persist()
                }
                return .failed
            }
            var updated = subscriptions[currentIdx]
            if adoptFeedTitleIfEmpty, let calName = feed.calName, !calName.isEmpty {
                updated.title = calName
            }
            updated.etag = etag ?? updated.etag
            updated.lastModified = lastModified ?? updated.lastModified
            updated.lastSyncedAt = now
            updated.lastCheckedAt = now
            updated.lastError = nil
            updated.eventCount = feed.events.count
            subscriptions[currentIdx] = updated
            eventsBySubscription[id] = feed.events
            if shouldPersist {
                persist()
            }
            return .updated

        case .failed(let message):
            // Retain previously cached events and record non-blocking error.
            var failedSub = subscriptions[idx]
            failedSub.lastCheckedAt = now
            failedSub.lastError = message
            subscriptions[idx] = failedSub
            if shouldPersist {
                persist()
            }
            return .failed
        }
    }

    private func persist() {
        revision &+= 1
        guard let persistenceQueue else { return }
        let payload = CalendarSubscriptionPayload(
            subscriptions: subscriptions,
            eventsBySubscription: eventsBySubscription
        )
        persistenceQueue.enqueue(payload)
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
