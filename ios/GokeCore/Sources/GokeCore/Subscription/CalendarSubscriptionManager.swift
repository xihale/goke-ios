import Foundation
import GokeCoreModel
import Observation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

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
        allowInsecureHttp: Bool,
        allowsConstrainedNetworkAccess: Bool
    ) async -> IcsFetchOutcome
}

extension IcsFeedFetching {
    public func fetch(
        url: String,
        etag: String?,
        lastModified: String?,
        allowInsecureHttp: Bool
    ) async -> IcsFetchOutcome {
        await fetch(
            url: url,
            etag: etag,
            lastModified: lastModified,
            allowInsecureHttp: allowInsecureHttp,
            allowsConstrainedNetworkAccess: true
        )
    }
}

public struct SubscriptionRefreshSummary: Sendable, Hashable {
    public let refreshedCount: Int
    public let notModifiedCount: Int
    public let failedCount: Int

    public var hasFailures: Bool {
        failedCount > 0
    }

    public var shouldPlaySuccessFeedback: Bool {
        failedCount == 0 && (refreshedCount > 0 || notModifiedCount > 0)
    }

    public var toastMessage: String {
        if failedCount > 0 {
            return "已更新 \(refreshedCount) 个，\(failedCount) 个失败"
        }
        return "已更新 \(refreshedCount) 个，\(notModifiedCount) 个无变更"
    }

    public init(refreshedCount: Int, notModifiedCount: Int, failedCount: Int) {
        self.refreshedCount = refreshedCount
        self.notModifiedCount = notModifiedCount
        self.failedCount = failedCount
    }
}

public enum SubscriptionRefreshOutcome: Sendable, Equatable {
    case updated(CalendarSubscription)
    case notModified(CalendarSubscription)
    case failed(subscription: CalendarSubscription, message: String)
    case missing

    public var subscription: CalendarSubscription? {
        switch self {
        case .updated(let sub), .notModified(let sub), .failed(let sub, _):
            return sub
        case .missing:
            return nil
        }
    }
}

public struct SubscriptionSaveOutcome: Sendable, Equatable {
    public let subscription: CalendarSubscription
    public let refreshOutcome: SubscriptionRefreshOutcome?

    public var refreshError: String? {
        if case .failed(_, let message) = refreshOutcome {
            return message
        }
        return nil
    }

    public init(
        subscription: CalendarSubscription,
        refreshOutcome: SubscriptionRefreshOutcome? = nil
    ) {
        self.subscription = subscription
        self.refreshOutcome = refreshOutcome
    }
}

private final class SafeRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let allowInsecureHttp: Bool
    let maxRedirects: Int
    private let lock = NSLock()
    private var redirectCounts: [Int: Int] = [:]

    init(allowInsecureHttp: Bool, maxRedirects: Int = 5) {
        self.allowInsecureHttp = allowInsecureHttp
        self.maxRedirects = maxRedirects
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let exceeded = lock.withLock {
            let next = (redirectCounts[task.taskIdentifier] ?? 0) + 1
            redirectCounts[task.taskIdentifier] = next
            return next > maxRedirects
        }
        if exceeded {
            completionHandler(nil)
            return
        }
        guard let nextURL = request.url, let nextScheme = nextURL.scheme?.lowercased() else {
            completionHandler(nil)
            return
        }
        guard nextScheme == "https" || (nextScheme == "http" && allowInsecureHttp) else {
            completionHandler(nil)
            return
        }
        if let prevScheme = response.url?.scheme?.lowercased(),
            prevScheme == "https",
            nextScheme == "http",
            !allowInsecureHttp
        {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        lock.withLock {
            redirectCounts.removeValue(forKey: task.taskIdentifier)
        }
    }
}

/// Default `URLSession` ICS feed fetcher with 15s timeout, 5 MB cap, conditional headers,
/// 304 Not Modified handling, reusable dual-session connection pooling, and safe redirect protection.
public final class URLSessionIcsFeedFetcher: IcsFeedFetching, @unchecked Sendable {
    public static let defaultTimeoutSeconds: TimeInterval = 15
    public static let maxResponseBytes: Int = 5 * 1024 * 1024

    public let timeoutSeconds: TimeInterval
    public let maxBytes: Int

    private let httpsOnlySession: URLSession
    private let httpAllowedSession: URLSession
    private let httpsOnlyDelegate: SafeRedirectDelegate
    private let httpAllowedDelegate: SafeRedirectDelegate
    private let lifecycleLock = NSLock()
    private var invalidated = false

    public init(
        timeoutSeconds: TimeInterval = defaultTimeoutSeconds,
        maxBytes: Int = maxResponseBytes
    ) {
        self.timeoutSeconds = timeoutSeconds
        self.maxBytes = maxBytes
        let httpsConfig = URLSessionConfiguration.ephemeral
        httpsConfig.timeoutIntervalForRequest = timeoutSeconds
        httpsConfig.timeoutIntervalForResource = timeoutSeconds
        httpsConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        let httpsDel = SafeRedirectDelegate(allowInsecureHttp: false)
        self.httpsOnlyDelegate = httpsDel
        self.httpsOnlySession = URLSession(configuration: httpsConfig, delegate: httpsDel, delegateQueue: nil)

        let httpConfig = URLSessionConfiguration.ephemeral
        httpConfig.timeoutIntervalForRequest = timeoutSeconds
        httpConfig.timeoutIntervalForResource = timeoutSeconds
        httpConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        let httpDel = SafeRedirectDelegate(allowInsecureHttp: true)
        self.httpAllowedDelegate = httpDel
        self.httpAllowedSession = URLSession(configuration: httpConfig, delegate: httpDel, delegateQueue: nil)
    }

    deinit {
        invalidate()
    }

    /// Invalidates both internal `URLSession` instances, allowing in-flight tasks to finish
    /// while breaking session-to-delegate retention so resources are released deterministically.
    public func invalidate() {
        lifecycleLock.lock()
        let shouldInvalidate = !invalidated
        invalidated = true
        lifecycleLock.unlock()

        guard shouldInvalidate else { return }
        httpsOnlySession.finishTasksAndInvalidate()
        httpAllowedSession.finishTasksAndInvalidate()
    }

    internal var isInvalidated: Bool {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        return invalidated
    }

    internal var debugHttpsOnlySession: URLSession { httpsOnlySession }
    internal var debugHttpAllowedSession: URLSession { httpAllowedSession }
    internal var debugHttpsOnlyDelegate: AnyObject { httpsOnlyDelegate }
    internal var debugHttpAllowedDelegate: AnyObject { httpAllowedDelegate }

    public func fetch(
        url: String,
        etag: String?,
        lastModified: String?,
        allowInsecureHttp: Bool,
        allowsConstrainedNetworkAccess: Bool
    ) async -> IcsFetchOutcome {
        guard let targetURL = URL(string: url) else {
            return .failed(message: "订阅链接格式无效")
        }
        let session = allowInsecureHttp ? httpAllowedSession : httpsOnlySession

        var request = URLRequest(url: targetURL, timeoutInterval: timeoutSeconds)
        request.httpMethod = "GET"
        #if !os(Linux)
            request.allowsConstrainedNetworkAccess = allowsConstrainedNetworkAccess
        #endif
        request.setValue("text/calendar, text/plain;q=0.9, */*;q=0.5", forHTTPHeaderField: "Accept")
        request.setValue("Goke-iOS/1.0", forHTTPHeaderField: "User-Agent")
        if let etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let lastModified, !lastModified.isEmpty {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }

        do {
            let (data, response) = try await performDataRequest(request, on: session)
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
            #if !os(Linux)
                if err.networkUnavailableReason == .constrained {
                    return .failed(message: "省数据模式下已跳过自动刷新")
                }
            #endif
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

    private func performDataRequest(_ request: URLRequest, on session: URLSession) async throws -> (Data, URLResponse) {
        #if canImport(FoundationNetworking)
            final class TaskBox: @unchecked Sendable {
                private let lock = NSLock()
                private var task: URLSessionDataTask?
                private var cancelled = false

                func store(_ task: URLSessionDataTask) {
                    lock.lock()
                    let shouldCancel = cancelled
                    self.task = task
                    lock.unlock()
                    if shouldCancel {
                        task.cancel()
                    }
                }

                func cancel() {
                    lock.lock()
                    cancelled = true
                    let current = task
                    lock.unlock()
                    current?.cancel()
                }
            }

            let box = TaskBox()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let task = session.dataTask(with: request) { data, response, error in
                        if let error {
                            continuation.resume(throwing: error)
                            return
                        }
                        guard let response else {
                            continuation.resume(throwing: URLError(.badServerResponse))
                            return
                        }
                        continuation.resume(returning: (data ?? Data(), response))
                    }
                    box.store(task)
                    task.resume()
                }
            } onCancel: {
                box.cancel()
            }
        #else
            return try await session.data(for: request)
        #endif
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
    @ObservationIgnored private var activeRefreshBatchId: UUID?
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var pendingToggleBeforeLoad: [String: Bool] = [:]
    @ObservationIgnored private var pendingDeletedIdsBeforeLoad: Set<String> = []
    @ObservationIgnored private let overlayCache = CalendarSubscriptionOverlayCache()
    @ObservationIgnored private var overlayRevision: UInt64 = 0

    internal var overlayRebuildCount: Int {
        overlayCache.rebuildCount
    }

    internal var hasCachedOverlayEvents: Bool {
        overlayCache.hasCachedEvents
    }

    public var enabledOverlayEvents: [SubscribedEvent] {
        overlayCache.events(
            revision: overlayRevision,
            subscriptions: subscriptions,
            eventsBySubscription: eventsBySubscription
        )
    }

    private func invalidateOverlayCache() {
        overlayRevision &+= 1
        overlayCache.clear()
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
        invalidateOverlayCache()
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
    ) async -> Result<SubscriptionSaveOutcome, SubscriptionError> {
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
        invalidateOverlayCache()
        persist()
        let outcome = await refreshOneWithOutcome(
            id: newSub.id,
            adoptFeedTitleIfEmpty: trimmedTitle.isEmpty,
            allowsConstrainedNetworkAccess: true,
            isLowPowerMode: false
        )
        let latest = outcome.subscription ?? subscriptions.first { $0.id == newSub.id } ?? newSub
        return .success(SubscriptionSaveOutcome(subscription: latest, refreshOutcome: outcome))
    }

    public func updateSubscription(
        id: String,
        rawUrl: String,
        title: String,
        colorIndex: Int,
        refreshInterval: SubscriptionRefreshInterval,
        allowInsecureHttp: Bool
    ) async -> Result<SubscriptionSaveOutcome, SubscriptionError> {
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
            updated.consecutiveFailures = 0
            updated.retryAfterMillis = nil
        }
        subscriptions[idx] = updated
        if var existingEvents = eventsBySubscription[id] {
            for i in existingEvents.indices {
                existingEvents[i].colorIndex = safeColor
            }
            eventsBySubscription[id] = existingEvents
        }
        invalidateOverlayCache()
        persist()
        if urlChanged {
            let outcome = await refreshOneWithOutcome(
                id: id,
                adoptFeedTitleIfEmpty: false,
                allowsConstrainedNetworkAccess: true,
                isLowPowerMode: false
            )
            let latest = outcome.subscription ?? subscriptions.first { $0.id == id } ?? updated
            return .success(SubscriptionSaveOutcome(subscription: latest, refreshOutcome: outcome))
        }
        return .success(SubscriptionSaveOutcome(subscription: updated, refreshOutcome: nil))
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
        invalidateOverlayCache()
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
        invalidateOverlayCache()
        persist()
    }

    @discardableResult
    public func refreshOne(id: String) async -> SubscriptionRefreshOutcome {
        await loadIfNeeded()
        return await refreshOneWithOutcome(
            id: id,
            adoptFeedTitleIfEmpty: false,
            allowsConstrainedNetworkAccess: true,
            isLowPowerMode: false
        )
    }

    private static let maxConcurrentFetches = 4

    private struct FeedFetchTarget: Sendable {
        let id: String
        let url: String
        let etag: String?
        let lastModified: String?
        let allowInsecureHttp: Bool
        let allowsConstrainedNetworkAccess: Bool
    }

    private struct FeedFetchResult: Sendable {
        let id: String
        let outcome: IcsFetchOutcome
    }

    @discardableResult
    public func refreshAll(
        dueOnly: Bool = false,
        isLowPowerMode: Bool = false
    ) async -> SubscriptionRefreshSummary {
        await loadIfNeeded()
        let now = clock()
        let targets = subscriptions.filter { sub in
            dueOnly ? sub.isDue(nowMillis: now, isLowPowerMode: isLowPowerMode) : sub.enabled
        }
        guard !targets.isEmpty else {
            return SubscriptionRefreshSummary(refreshedCount: 0, notModifiedCount: 0, failedCount: 0)
        }
        let allowsConstrainedNetworkAccess = !dueOnly
        let fetchTargets = targets.map { sub in
            FeedFetchTarget(
                id: sub.id,
                url: sub.url,
                etag: sub.etag,
                lastModified: sub.lastModified,
                allowInsecureHttp: sub.allowInsecureHttp,
                allowsConstrainedNetworkAccess: allowsConstrainedNetworkAccess
            )
        }
        let fetcher = self.fetcher
        let targetIds = fetchTargets.map(\.id)
        let batchId = UUID()

        activeRefreshBatchId = batchId
        isRefreshingAll = true
        for id in targetIds {
            refreshingIds.insert(id)
        }
        defer {
            if activeRefreshBatchId == batchId {
                activeRefreshBatchId = nil
            }
            isRefreshingAll = false
            for id in targetIds {
                refreshingIds.remove(id)
            }
        }

        let results = await Self.fetchFeedsBounded(
            targets: fetchTargets,
            fetcher: fetcher,
            maxConcurrent: Self.maxConcurrentFetches,
            onFeedCompleted: { [weak self] completedId in
                Task { @MainActor [weak self] in
                    guard let self, self.activeRefreshBatchId == batchId else { return }
                    self.refreshingIds.remove(completedId)
                }
            }
        )

        var refreshed = 0
        var notModified = 0
        var failed = 0
        var mutatedAny = false

        for result in results {
            refreshingIds.remove(result.id)
            let outcome = await applyFetchResult(
                id: result.id,
                result: result.outcome,
                adoptFeedTitleIfEmpty: false,
                shouldPersist: false,
                isLowPowerMode: isLowPowerMode
            )
            switch outcome {
            case .updated:
                refreshed += 1
                mutatedAny = true
            case .notModified:
                notModified += 1
                mutatedAny = true
            case .failed:
                failed += 1
                mutatedAny = true
            case .missing:
                break
            }
        }
        if mutatedAny {
            persist()
        }
        return SubscriptionRefreshSummary(
            refreshedCount: refreshed,
            notModifiedCount: notModified,
            failedCount: failed
        )
    }

    private nonisolated static func fetchFeedsBounded(
        targets: [FeedFetchTarget],
        fetcher: any IcsFeedFetching,
        maxConcurrent: Int,
        onFeedCompleted: @escaping @Sendable (String) -> Void
    ) async -> [FeedFetchResult] {
        await withTaskGroup(of: FeedFetchResult.self) { group in
            var nextIndex = 0
            let initialCount = min(maxConcurrent, targets.count)
            while nextIndex < initialCount {
                let target = targets[nextIndex]
                nextIndex += 1
                group.addTask {
                    let outcome = await fetcher.fetch(
                        url: target.url,
                        etag: target.etag,
                        lastModified: target.lastModified,
                        allowInsecureHttp: target.allowInsecureHttp,
                        allowsConstrainedNetworkAccess: target.allowsConstrainedNetworkAccess
                    )
                    return FeedFetchResult(id: target.id, outcome: outcome)
                }
            }

            var results: [FeedFetchResult] = []
            results.reserveCapacity(targets.count)
            while let result = await group.next() {
                results.append(result)
                onFeedCompleted(result.id)

                if nextIndex < targets.count {
                    let target = targets[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        let outcome = await fetcher.fetch(
                            url: target.url,
                            etag: target.etag,
                            lastModified: target.lastModified,
                            allowInsecureHttp: target.allowInsecureHttp,
                            allowsConstrainedNetworkAccess: target.allowsConstrainedNetworkAccess
                        )
                        return FeedFetchResult(id: target.id, outcome: outcome)
                    }
                }
            }
            return results
        }
    }

    private func refreshOneWithOutcome(
        id: String,
        adoptFeedTitleIfEmpty: Bool,
        allowsConstrainedNetworkAccess: Bool,
        isLowPowerMode: Bool,
        shouldPersist: Bool = true
    ) async -> SubscriptionRefreshOutcome {
        guard let target = subscriptions.first(where: { $0.id == id }) else { return .missing }
        refreshingIds.insert(id)
        defer { refreshingIds.remove(id) }

        let result = await fetcher.fetch(
            url: target.url,
            etag: target.etag,
            lastModified: target.lastModified,
            allowInsecureHttp: target.allowInsecureHttp,
            allowsConstrainedNetworkAccess: allowsConstrainedNetworkAccess
        )
        return await applyFetchResult(
            id: id,
            result: result,
            adoptFeedTitleIfEmpty: adoptFeedTitleIfEmpty,
            shouldPersist: shouldPersist,
            isLowPowerMode: isLowPowerMode
        )
    }

    private func applyFetchResult(
        id: String,
        result: IcsFetchOutcome,
        adoptFeedTitleIfEmpty: Bool,
        shouldPersist: Bool,
        isLowPowerMode: Bool = false
    ) async -> SubscriptionRefreshOutcome {
        let now = clock()
        guard let idx = subscriptions.firstIndex(where: { $0.id == id }) else { return .missing }

        switch result {
        case .notModified(let etag, let lastModified):
            var updated = subscriptions[idx]
            updated.etag = etag ?? updated.etag
            updated.lastModified = lastModified ?? updated.lastModified
            updated.lastCheckedAt = now
            updated.lastError = nil
            updated.consecutiveFailures = 0
            updated.retryAfterMillis = nil
            subscriptions[idx] = updated
            if shouldPersist {
                persist()
            }
            return .notModified(updated)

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
                let errorMessage = "文件不是有效的 ICS 日历格式"
                var failedSub = subscriptions[currentIdx]
                let nextFailures = failedSub.consecutiveFailures + 1
                failedSub.lastCheckedAt = now
                failedSub.lastError = errorMessage
                failedSub.consecutiveFailures = nextFailures
                failedSub.retryAfterMillis = CalendarSubscriptionBackoff.nextFailureRetryAtMillis(
                    nowMillis: now,
                    consecutiveFailures: nextFailures,
                    isLowPowerMode: isLowPowerMode
                )
                subscriptions[currentIdx] = failedSub
                if shouldPersist {
                    persist()
                }
                return .failed(subscription: failedSub, message: errorMessage)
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
            updated.consecutiveFailures = 0
            updated.retryAfterMillis = nil
            updated.eventCount = feed.events.count
            subscriptions[currentIdx] = updated
            eventsBySubscription[id] = feed.events
            invalidateOverlayCache()
            if shouldPersist {
                persist()
            }
            return .updated(updated)

        case .failed(let message):
            // Retain previously cached events and record non-blocking error.
            var failedSub = subscriptions[idx]
            let nextFailures = failedSub.consecutiveFailures + 1
            failedSub.lastCheckedAt = now
            failedSub.lastError = message
            failedSub.consecutiveFailures = nextFailures
            failedSub.retryAfterMillis = CalendarSubscriptionBackoff.nextFailureRetryAtMillis(
                nowMillis: now,
                consecutiveFailures: nextFailures,
                isLowPowerMode: isLowPowerMode
            )
            subscriptions[idx] = failedSub
            if shouldPersist {
                persist()
            }
            return .failed(subscription: failedSub, message: message)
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
