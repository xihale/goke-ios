import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
import Testing
@testable import GokeCore

@Suite("Calendar Subscriptions")
struct CalendarSubscriptionTests {

    @Test("SubscriptionUrlValidator normalizes webcal:// and suggests title")
    func webcalNormalizationAndTitle() {
        let res = SubscriptionUrlValidator.validate("webcal://calendar.example.edu/feeds/school-holidays.ics")
        guard case .valid(let normalized, let isHttp, let suggested) = res else {
            Issue.record("Expected valid URL")
            return
        }
        #expect(normalized == "https://calendar.example.edu/feeds/school-holidays.ics")
        #expect(!isHttp)
        #expect(suggested == "school holidays")
    }

    @Test("SubscriptionUrlValidator blocks http:// unless confirmed and rejects unsupported schemes")
    func httpAndUnsupportedSchemes() {
        let blocked = SubscriptionUrlValidator.validate("http://example.edu/cal.ics", allowInsecureHttp: false)
        #expect(blocked == .invalid(.insecureHttpRequiresConfirmation))

        let allowed = SubscriptionUrlValidator.validate("http://example.edu/cal.ics", allowInsecureHttp: true)
        if case .valid(let normalized, let isHttp, _) = allowed {
            #expect(normalized == "http://example.edu/cal.ics")
            #expect(isHttp)
        } else {
            Issue.record("Expected confirmed http:// to be valid")
        }

        #expect(SubscriptionUrlValidator.validate("   ") == .invalid(.blank))
        #expect(SubscriptionUrlValidator.validate("ftp://example.edu/a.ics") == .invalid(.unsupportedScheme))
        #expect(SubscriptionUrlValidator.validate("file:///etc/passwd") == .invalid(.unsupportedScheme))
    }

    @Test("IcsSubscriptionParser parses VEVENTs, X-WR-CALNAME, and merges read-only overlay into AgendaEngine")
    func parseAndMergeIntoAgenda() {
        let ics = """
            BEGIN:VCALENDAR
            VERSION:2.0
            PRODID:-//Goke Test//EN
            X-WR-CALNAME:School Holidays
            BEGIN:VEVENT
            UID:holiday-1@test
            SUMMARY:National Day
            DTSTART;VALUE=DATE:20261001
            DTEND;VALUE=DATE:20261002
            END:VEVENT
            BEGIN:VEVENT
            UID:seminar-1@test
            SUMMARY:Weekly Seminar
            DTSTART:20261005T090000
            DTEND:20261005T103000
            LOCATION:Room 301
            RRULE:FREQ=WEEKLY;COUNT=3
            END:VEVENT
            END:VCALENDAR
            """

        let parsed = IcsSubscriptionParser.parse(
            icsText: ics,
            subscriptionId: "sub-1",
            colorIndex: 2,
            nowMillis: 1_760_000_000_000,
            zone: ICSCodec.shanghaiTimeZone
        )
        #expect(parsed.isSuccess)
        guard let feed = parsed.value else { return }
        #expect(feed.calName == "School Holidays")
        #expect(feed.events.count == 2)

        let overlays = feed.events.map {
            SubscribedEvent(subscriptionId: "sub-1", subscriptionTitle: "School Holidays", event: $0)
        }
        let emptySnap = AppSnapshot()
        let oct12 = AgendaEngine.forDay(
            snapshot: emptySnap,
            date: LocalDate(year: 2026, month: 10, day: 12),
            subscribedEvents: overlays
        )
        #expect(oct12.count == 1)
        if case .subscribedEvent(let ev, _, _, let allDay, let subId, let subTitle) = oct12[0] {
            #expect(ev.title == "Weekly Seminar")
            #expect(!allDay)
            #expect(subId == "sub-1")
            #expect(subTitle == "School Holidays")
            #expect(ev.colorIndex == 2)
        } else {
            Issue.record("Expected .subscribedEvent item")
        }
        #expect(emptySnap.events.isEmpty)
    }

    @Test("CalendarSubscriptionStore persists and reloads payload atomically")
    func storeRoundTrip() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-sub-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = CalendarSubscriptionStore(fileURL: tmp)
        #expect(store.load().subscriptions.isEmpty)

        let sub = CalendarSubscription(
            id: "sub-1",
            url: "https://example.edu/cal.ics",
            title: "Academic Calendar",
            colorIndex: 3,
            enabled: true,
            refreshInterval: .HOURS_12,
            etag: "\"v1\"",
            eventCount: 1
        )
        let ev = Event(
            id: "sub:sub-1:uid-1",
            title: "Term Start",
            start: LocalDate(year: 2026, month: 9, day: 1).atStartOfDay(),
            end: LocalDate(year: 2026, month: 9, day: 1).atStartOfDay(),
            allDay: true,
            colorIndex: 3,
            source: .IMPORT
        )
        try store.save(CalendarSubscriptionPayload(subscriptions: [sub], eventsBySubscription: ["sub-1": [ev]]))

        let reloaded = store.load()
        #expect(reloaded.subscriptions == [sub])
        #expect(reloaded.eventsBySubscription["sub-1"]?.count == 1)
    }

    // MARK: - Parallel Refresh, Session Pool Lifecycle, and Persistence Coalescing

    private static let sampleIcsBody = """
        BEGIN:VCALENDAR
        VERSION:2.0
        PRODID:-//Goke Test//EN
        BEGIN:VEVENT
        UID:evt-1@test
        SUMMARY:Campus Lecture
        DTSTART:20261005T090000
        DTEND:20261005T100000
        END:VEVENT
        END:VCALENDAR
        """

    private final class AtomicCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var current = 0
        private var peak = 0
        private var total = 0
        private var firstStart: ContinuousClock.Instant?
        private var lastEnd: ContinuousClock.Instant?

        func enter() {
            let now = ContinuousClock.now
            lock.lock()
            if firstStart == nil {
                firstStart = now
            }
            current += 1
            total += 1
            if current > peak {
                peak = current
            }
            lock.unlock()
        }

        func leave() {
            let now = ContinuousClock.now
            lock.lock()
            current -= 1
            lastEnd = now
            lock.unlock()
        }

        func increment() {
            lock.lock()
            total += 1
            lock.unlock()
        }

        func reset() {
            lock.lock()
            current = 0
            peak = 0
            total = 0
            firstStart = nil
            lastEnd = nil
            lock.unlock()
        }

        var maxConcurrent: Int {
            lock.lock()
            defer { lock.unlock() }
            return peak
        }

        var totalCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return total
        }

        var elapsedMilliseconds: Double {
            lock.lock()
            defer { lock.unlock() }
            guard let firstStart, let lastEnd else { return 0 }
            let elapsed = lastEnd - firstStart
            return Double(elapsed.components.seconds) * 1000.0
                + Double(elapsed.components.attoseconds) / 1e15
        }
    }

    private final class MockIcsFeedFetcher: IcsFeedFetching, @unchecked Sendable {
        let counter = AtomicCounter()
        private let handler: @Sendable (String, String?, String?, Bool) async -> IcsFetchOutcome

        init(handler: @escaping @Sendable (String, String?, String?, Bool) async -> IcsFetchOutcome) {
            self.handler = handler
        }

        func fetch(
            url: String,
            etag: String?,
            lastModified: String?,
            allowInsecureHttp: Bool
        ) async -> IcsFetchOutcome {
            counter.enter()
            defer { counter.leave() }
            return await handler(url, etag, lastModified, allowInsecureHttp)
        }
    }

    private static func makeSubscription(index: Int, enabled: Bool = true) -> CalendarSubscription {
        CalendarSubscription(
            id: "sub-\(index)",
            url: "https://calendar.example.edu/feed-\(index).ics",
            title: "Feed \(index)",
            colorIndex: index % 8,
            enabled: enabled,
            refreshInterval: .HOURS_12
        )
    }

    @Test("refreshAll fetches 6 feeds with bounded concurrency 4 under 550ms")
    @MainActor
    func refreshAllBoundedConcurrencyBenchmark() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-sub-bench-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = CalendarSubscriptionStore(fileURL: tmp)
        let subs = (1...6).map { Self.makeSubscription(index: $0) }
        try store.save(CalendarSubscriptionPayload(subscriptions: subs, eventsBySubscription: [:]))

        let ics = Self.sampleIcsBody
        let fetcher = MockIcsFeedFetcher { url, _, _, _ in
            try? await Task.sleep(nanoseconds: 200_000_000)
            return .updated(body: ics, etag: "\"etag-\(url)\"", lastModified: nil)
        }

        let manager = CalendarSubscriptionManager(store: store, fetcher: fetcher, clock: { 1_760_000_000_000 })
        manager.ensureLoaded()

        let summary = await manager.refreshAll(dueOnly: false)
        let elapsedMs = fetcher.counter.elapsedMilliseconds

        #expect(summary == SubscriptionRefreshSummary(refreshedCount: 6, notModifiedCount: 0, failedCount: 0))
        #expect(fetcher.counter.totalCount == 6)
        #expect(fetcher.counter.maxConcurrent <= 4)
        #expect(fetcher.counter.maxConcurrent == 4)
        #expect(elapsedMs < 550.0)
        #expect(!manager.isRefreshingAll)
        #expect(manager.refreshingIds.isEmpty)
    }

    @Test("refreshAll executes concurrently rather than sequentially for 4+ targets")
    @MainActor
    func refreshAllRegressionAgainstSequentialExecution() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-sub-seq-reg-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = CalendarSubscriptionStore(fileURL: tmp)
        let subs = (1...5).map { Self.makeSubscription(index: $0) }
        try store.save(CalendarSubscriptionPayload(subscriptions: subs, eventsBySubscription: [:]))

        let fetcher = MockIcsFeedFetcher { _, _, _, _ in
            try? await Task.sleep(nanoseconds: 120_000_000)
            return .notModified(etag: nil, lastModified: nil)
        }

        let manager = CalendarSubscriptionManager(store: store, fetcher: fetcher, clock: { 1_760_000_000_000 })
        manager.ensureLoaded()

        let summary = await manager.refreshAll(dueOnly: false)
        #expect(summary == SubscriptionRefreshSummary(refreshedCount: 0, notModifiedCount: 5, failedCount: 0))
        // Fails if refreshAll reverts to sequential execution (maxConcurrent == 1).
        #expect(fetcher.counter.maxConcurrent > 1)
        #expect(fetcher.counter.maxConcurrent <= 4)
    }

    @Test("deleting a subscription while refreshAll is in flight does not re-insert it or crash")
    @MainActor
    func deletingSubscriptionDuringRefreshAllIsSafe() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-sub-delete-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = CalendarSubscriptionStore(fileURL: tmp)
        let subs = (1...4).map { Self.makeSubscription(index: $0) }
        try store.save(CalendarSubscriptionPayload(subscriptions: subs, eventsBySubscription: [:]))

        let ics = Self.sampleIcsBody
        let fetcher = MockIcsFeedFetcher { url, _, _, _ in
            try? await Task.sleep(nanoseconds: 150_000_000)
            return .updated(body: ics, etag: "\"\(url)\"", lastModified: nil)
        }

        let manager = CalendarSubscriptionManager(store: store, fetcher: fetcher, clock: { 1_760_000_000_000 })
        manager.ensureLoaded()

        let refreshTask = Task { @MainActor in
            await manager.refreshAll(dueOnly: false)
        }

        // Wait briefly so all 4 fetches are in flight, then delete sub-2.
        try await Task.sleep(nanoseconds: 40_000_000)
        manager.deleteSubscription(id: "sub-2")

        let summary = await refreshTask.value
        #expect(summary == SubscriptionRefreshSummary(refreshedCount: 3, notModifiedCount: 0, failedCount: 0))
        #expect(!manager.subscriptions.contains(where: { $0.id == "sub-2" }))
        #expect(manager.subscriptions.count == 3)
        #expect(manager.eventsBySubscription["sub-2"] == nil)
        #expect(manager.refreshingIds.isEmpty)
        #expect(!manager.isRefreshingAll)
    }

    @Test("URLSessionIcsFeedFetcher.invalidate() is idempotent and releases both delegates after deinit")
    func fetcherInvalidateAndDeinitReleaseDelegatesWithoutRetainCycles() async throws {
        weak var weakFetcher: URLSessionIcsFeedFetcher?
        weak var weakHttpsDelegate: AnyObject?
        weak var weakHttpDelegate: AnyObject?

        do {
            let fetcher = URLSessionIcsFeedFetcher()
            weakFetcher = fetcher
            weakHttpsDelegate = fetcher.debugHttpsOnlyDelegate
            weakHttpDelegate = fetcher.debugHttpAllowedDelegate

            #expect(
                ObjectIdentifier(fetcher.debugHttpsOnlySession) != ObjectIdentifier(fetcher.debugHttpAllowedSession)
            )
            #expect(
                ObjectIdentifier(fetcher.debugHttpsOnlyDelegate) != ObjectIdentifier(fetcher.debugHttpAllowedDelegate)
            )
            #expect(!fetcher.isInvalidated)

            fetcher.invalidate()
            #expect(fetcher.isInvalidated)
            // Idempotent second call
            fetcher.invalidate()
            #expect(fetcher.isInvalidated)
        }

        #expect(weakFetcher == nil)

        let deadline = Date().addingTimeInterval(2.0)
        while (weakHttpsDelegate != nil || weakHttpDelegate != nil) && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(weakHttpsDelegate == nil)
        #expect(weakHttpDelegate == nil)
    }

    @Test("URLSessionIcsFeedFetcher deinit invalidates both sessions and releases delegates automatically")
    func fetcherDeinitInvalidatesBothSessionsAutomatically() async throws {
        weak var weakFetcher: URLSessionIcsFeedFetcher?
        weak var weakHttpsDelegate: AnyObject?
        weak var weakHttpDelegate: AnyObject?

        do {
            let fetcher = URLSessionIcsFeedFetcher()
            weakFetcher = fetcher
            weakHttpsDelegate = fetcher.debugHttpsOnlyDelegate
            weakHttpDelegate = fetcher.debugHttpAllowedDelegate
            #expect(!fetcher.isInvalidated)
        }

        #expect(weakFetcher == nil)

        let deadline = Date().addingTimeInterval(2.0)
        while (weakHttpsDelegate != nil || weakHttpDelegate != nil) && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(weakHttpsDelegate == nil)
        #expect(weakHttpDelegate == nil)
    }

    @Test("refreshAll coalesces CalendarSubscriptionStore.save to one write and one revision bump per batch")
    @MainActor
    func refreshAllCoalescesPersistenceWrites() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-sub-persist-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let saveCounter = AtomicCounter()
        let store = CalendarSubscriptionStore(fileURL: tmp) {
            saveCounter.increment()
        }
        let subs = (1...4).map { Self.makeSubscription(index: $0) }
        try store.save(CalendarSubscriptionPayload(subscriptions: subs, eventsBySubscription: [:]))
        saveCounter.reset()

        let ics = Self.sampleIcsBody
        let fetcher = MockIcsFeedFetcher { url, _, _, _ in
            if url.hasSuffix("feed-1.ics") || url.hasSuffix("feed-2.ics") {
                return .updated(body: ics, etag: "\"v2\"", lastModified: nil)
            }
            if url.hasSuffix("feed-3.ics") {
                return .notModified(etag: "\"v1\"", lastModified: nil)
            }
            return .failed(message: "服务器返回 HTTP 500")
        }

        let manager = CalendarSubscriptionManager(store: store, fetcher: fetcher, clock: { 1_760_000_000_000 })
        manager.ensureLoaded()
        let revisionBefore = manager.revision

        let summary = await manager.refreshAll(dueOnly: false)

        #expect(summary == SubscriptionRefreshSummary(refreshedCount: 2, notModifiedCount: 1, failedCount: 1))
        #expect(saveCounter.totalCount == 1)
        #expect(manager.revision == revisionBefore + 1)

        let reloaded = store.load()
        #expect(reloaded.subscriptions.count == 4)
        #expect(reloaded.eventsBySubscription["sub-1"]?.count == 1)
        #expect(reloaded.eventsBySubscription["sub-2"]?.count == 1)
        #expect(reloaded.subscriptions.first(where: { $0.id == "sub-4" })?.lastError == "服务器返回 HTTP 500")
    }
}

private struct StubIcsResponse: Sendable {
    let statusCode: Int
    let headers: [String: String]
    let chunks: [Data]
}

private final class StubIcsRegistry: @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) -> StubIcsResponse

    private let lock = NSLock()
    private var handlers: [String: Handler] = [:]

    func register(host: String, handler: @escaping Handler) {
        lock.withLock {
            handlers[host.lowercased()] = handler
        }
    }

    func unregister(host: String) {
        _ = lock.withLock {
            handlers.removeValue(forKey: host.lowercased())
        }
    }

    func handler(for host: String?) -> Handler? {
        guard let host = host?.lowercased() else { return nil }
        return lock.withLock {
            handlers[host]
        }
    }
}

private final class StubIcsFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func mark() {
        lock.withLock { flag = true }
    }

    var isMarked: Bool {
        lock.withLock { flag }
    }
}

private final class StubIcsURLProtocol: URLProtocol {
    private static let registry = StubIcsRegistry()
    private let stopLock = NSLock()
    private var stopped = false

    static func register(host: String, handler: @escaping StubIcsRegistry.Handler) {
        registry.register(host: host, handler: handler)
    }

    static func unregister(host: String) {
        registry.unregister(host: host)
    }

    override static func canInit(with request: URLRequest) -> Bool {
        registry.handler(for: request.url?.host) != nil
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url, let handler = Self.registry.handler(for: url.host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let stub = handler(request)
        guard
            let httpResponse = HTTPURLResponse(
                url: url,
                statusCode: stub.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: stub.headers
            )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: httpResponse, cacheStoragePolicy: .notAllowed)
        for chunk in stub.chunks {
            if isStopped() {
                return
            }
            client?.urlProtocol(self, didLoad: chunk)
        }
        if !isStopped() {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        stopLock.withLock {
            stopped = true
        }
    }

    private func isStopped() -> Bool {
        stopLock.withLock { stopped }
    }
}

@Suite("URLSessionIcsFeedFetcher")
struct URLSessionIcsFeedFetcherTests {

    private func makeFetcher(
        maxBytes: Int = URLSessionIcsFeedFetcher.maxResponseBytes,
        maxRedirects: Int = URLSessionIcsFeedFetcher.defaultMaxRedirects
    ) -> URLSessionIcsFeedFetcher {
        URLSessionIcsFeedFetcher(
            maxBytes: maxBytes,
            maxRedirects: maxRedirects,
            makeConfiguration: {
                let config = URLSessionConfiguration.ephemeral
                config.protocolClasses = [StubIcsURLProtocol.self]
                return config
            }
        )
    }

    @Test("Chunked response without Content-Length exceeding maxBytes aborts mid-stream")
    func chunkedResponseExceedingMaxBytesAborts() async {
        let host = "chunked-\(UUID().uuidString.lowercased()).test"
        let chunks = Array(repeating: Data(repeating: 0x41, count: 400), count: 4)
        StubIcsURLProtocol.register(host: host) { _ in
            StubIcsResponse(
                statusCode: 200,
                headers: ["Transfer-Encoding": "chunked"],
                chunks: chunks
            )
        }
        defer { StubIcsURLProtocol.unregister(host: host) }

        let fetcher = makeFetcher(maxBytes: 1024)
        let outcome = await fetcher.fetch(
            url: "https://\(host)/feed.ics",
            etag: nil,
            lastModified: nil,
            allowInsecureHttp: false
        )
        #expect(outcome == .failed(message: "订阅文件超过 5 MB 上限"))
    }

    @Test("Response with Content-Length exceeding maxBytes aborts on headers")
    func contentLengthExceedingMaxBytesAborts() async {
        let host = "content-length-\(UUID().uuidString.lowercased()).test"
        StubIcsURLProtocol.register(host: host) { _ in
            StubIcsResponse(
                statusCode: 200,
                headers: ["Content-Length": "4096"],
                chunks: [Data(repeating: 0x42, count: 4096)]
            )
        }
        defer { StubIcsURLProtocol.unregister(host: host) }

        let fetcher = makeFetcher(maxBytes: 1024)
        let outcome = await fetcher.fetch(
            url: "https://\(host)/large.ics",
            etag: nil,
            lastModified: nil,
            allowInsecureHttp: false
        )
        #expect(outcome == .failed(message: "订阅文件超过 5 MB 上限"))
    }

    private func simulateRedirectChain(
        hops: [(from: String, to: String)],
        allowInsecureHttp: Bool,
        maxRedirects: Int = URLSessionIcsFeedFetcher.defaultMaxRedirects,
        finalHeaders: [String: String] = [:],
        finalBody: String = ""
    ) async -> (outcome: IcsFetchOutcome, allowedHops: Int) {
        let delegate = SafeRedirectDelegate(
            allowInsecureHttp: allowInsecureHttp,
            maxRedirects: maxRedirects
        )
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let startURL = URL(string: hops.first?.from ?? "https://example.test/start")!
        let task = session.dataTask(with: URLRequest(url: startURL))
        var allowedHops = 0

        let outcome = await withCheckedContinuation { continuation in
            delegate.attach(task: task, continuation: continuation)

            var blocked = false
            for hop in hops {
                let fromURL = URL(string: hop.from)!
                let toURL = URL(string: hop.to)!
                let redirectResponse = HTTPURLResponse(
                    url: fromURL,
                    statusCode: 302,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Location": hop.to]
                )!
                var accepted: URLRequest?
                delegate.urlSession(
                    session,
                    task: task,
                    willPerformHTTPRedirection: redirectResponse,
                    newRequest: URLRequest(url: toURL)
                ) { next in
                    accepted = next
                }
                if accepted == nil {
                    blocked = true
                    delegate.urlSession(session, task: task, didCompleteWithError: URLError(.cancelled))
                    break
                }
                allowedHops += 1
            }

            if !blocked {
                let finalURL = URL(string: hops.last?.to ?? startURL.absoluteString)!
                let finalResponse = HTTPURLResponse(
                    url: finalURL,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: finalHeaders
                )!
                var disposition: URLSession.ResponseDisposition = .cancel
                delegate.urlSession(session, dataTask: task, didReceive: finalResponse) { disp in
                    disposition = disp
                }
                if disposition == .allow {
                    delegate.urlSession(session, dataTask: task, didReceive: Data(finalBody.utf8))
                    delegate.urlSession(session, task: task, didCompleteWithError: nil)
                } else {
                    delegate.urlSession(session, task: task, didCompleteWithError: URLError(.cancelled))
                }
            }
        }
        return (outcome, allowedHops)
    }

    @Test("Redirect chain of 5 hops is allowed")
    func redirectChainOfFiveHopsAllowed() async {
        let host = "redirect-5-\(UUID().uuidString.lowercased()).test"
        let icsBody = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nEND:VCALENDAR\r\n"
        let hops = (0..<5).map { step in
            (from: "https://\(host)/hop-\(step)", to: "https://\(host)/hop-\(step + 1)")
        }

        let result = await simulateRedirectChain(
            hops: hops,
            allowInsecureHttp: false,
            maxRedirects: 5,
            finalHeaders: ["ETag": "\"v5\""],
            finalBody: icsBody
        )
        #expect(result.allowedHops == 5)
        #expect(result.outcome == .updated(body: icsBody, etag: "\"v5\"", lastModified: nil))
    }

    @Test("Redirect chain of 6 hops is rejected")
    func redirectChainOfSixHopsRejected() async {
        let host = "redirect-6-\(UUID().uuidString.lowercased()).test"
        let hops = (0..<6).map { step in
            (from: "https://\(host)/hop-\(step)", to: "https://\(host)/hop-\(step + 1)")
        }

        let result = await simulateRedirectChain(
            hops: hops,
            allowInsecureHttp: false,
            maxRedirects: 5,
            finalBody: "OK"
        )
        #expect(result.allowedHops == 5)
        #expect(result.outcome == .failed(message: "链接重定向次数过多（超过 5 次）"))
    }

    @Test("HTTPS to HTTP redirect downgrade is rejected when insecure HTTP is disallowed")
    func httpsToHttpRedirectDowngradeRejected() async {
        let host = "downgrade-\(UUID().uuidString.lowercased()).test"
        let hops = [
            (from: "https://\(host)/start.ics", to: "http://\(host)/insecure.ics")
        ]

        let result = await simulateRedirectChain(
            hops: hops,
            allowInsecureHttp: false,
            finalBody: "INSECURE"
        )
        #expect(result.allowedHops == 0)
        #expect(result.outcome == .failed(message: "链接被重定向至不安全的 http://，已拦截"))
    }

    @Test("304 Not Modified and conditional headers remain intact")
    func notModifiedAndConditionalHeaders() async {
        let host = "not-modified-\(UUID().uuidString.lowercased()).test"
        let sawConditionalHeaders = StubIcsFlag()
        StubIcsURLProtocol.register(host: host) { request in
            if request.value(forHTTPHeaderField: "If-None-Match") == "\"etag-1\"",
                request.value(forHTTPHeaderField: "If-Modified-Since") == "Wed, 21 Oct 2026 07:28:00 GMT"
            {
                sawConditionalHeaders.mark()
            }
            return StubIcsResponse(
                statusCode: 304,
                headers: [
                    "ETag": "\"etag-1\"",
                    "Last-Modified": "Wed, 21 Oct 2026 07:28:00 GMT",
                ],
                chunks: []
            )
        }
        defer { StubIcsURLProtocol.unregister(host: host) }

        let fetcher = makeFetcher()
        let outcome = await fetcher.fetch(
            url: "https://\(host)/cal.ics",
            etag: "\"etag-1\"",
            lastModified: "Wed, 21 Oct 2026 07:28:00 GMT",
            allowInsecureHttp: false
        )
        #expect(sawConditionalHeaders.isMarked)
        let expected = IcsFetchOutcome.notModified(
            etag: "\"etag-1\"",
            lastModified: "Wed, 21 Oct 2026 07:28:00 GMT"
        )
        #expect(outcome == expected)
    }

    @Test("ISO-Latin-1 fallback decoding works for responses within maxBytes")
    func isoLatin1FallbackDecoding() async {
        let host = "latin1-\(UUID().uuidString.lowercased()).test"
        // "Café" encoded in ISO-Latin-1 (0xE9 is invalid standalone UTF-8)
        let latin1Data = Data([0x43, 0x61, 0x66, 0xE9])
        StubIcsURLProtocol.register(host: host) { _ in
            StubIcsResponse(
                statusCode: 200,
                headers: ["Content-Length": "\(latin1Data.count)"],
                chunks: [latin1Data]
            )
        }
        defer { StubIcsURLProtocol.unregister(host: host) }

        let fetcher = makeFetcher(maxBytes: 1024)
        let outcome = await fetcher.fetch(
            url: "https://\(host)/latin1.ics",
            etag: nil,
            lastModified: nil,
            allowInsecureHttp: false
        )
        #expect(outcome == .updated(body: "Café", etag: nil, lastModified: nil))
    }
}
