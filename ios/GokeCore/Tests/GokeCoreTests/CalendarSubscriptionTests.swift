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
}

private enum StubIcsAction: Sendable {
    case response(statusCode: Int, headers: [String: String], chunks: [Data])
    case redirect(statusCode: Int, location: String)
}

private final class StubIcsRegistry: @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) -> StubIcsAction

    private let lock = NSLock()
    private var handlers: [String: Handler] = [:]

    func register(host: String, handler: @escaping Handler) {
        lock.withLock {
            handlers[host.lowercased()] = handler
        }
    }

    func unregister(host: String) {
        lock.withLock {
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

private final class StubIcsURLProtocol: URLProtocol, @unchecked Sendable {
    private static let registry = StubIcsRegistry()
    private let stopLock = NSLock()
    private var stopped = false

    static func register(host: String, handler: @escaping StubIcsRegistry.Handler) {
        registry.register(host: host, handler: handler)
    }

    static func unregister(host: String) {
        registry.unregister(host: host)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        registry.handler(for: request.url?.host) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url, let handler = Self.registry.handler(for: url.host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        switch handler(request) {
        case .redirect(let statusCode, let location):
            guard let nextURL = URL(string: location, relativeTo: url)?.absoluteURL,
                let httpResponse = HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Location": location]
                )
            else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            var nextRequest = URLRequest(url: nextURL)
            nextRequest.httpMethod = request.httpMethod
            client?.urlProtocol(self, wasRedirectedTo: nextRequest, redirectResponse: httpResponse)

        case .response(let statusCode, let headers, let chunks):
            guard
                let httpResponse = HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: headers
                )
            else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: httpResponse, cacheStoragePolicy: .notAllowed)
            for chunk in chunks {
                if isStopped() {
                    return
                }
                client?.urlProtocol(self, didLoad: chunk)
            }
            if !isStopped() {
                client?.urlProtocolDidFinishLoading(self)
            }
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
            .response(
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
            .response(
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

    @Test("Redirect chain of 5 hops is allowed")
    func redirectChainOfFiveHopsAllowed() async {
        let host = "redirect-5-\(UUID().uuidString.lowercased()).test"
        let icsBody = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nEND:VCALENDAR\r\n"
        StubIcsURLProtocol.register(host: host) { request in
            let path = request.url?.path ?? ""
            if path.hasPrefix("/hop-"), let step = Int(path.dropFirst("/hop-".count)), step < 5 {
                return .redirect(statusCode: 302, location: "https://\(host)/hop-\(step + 1)")
            }
            return .response(
                statusCode: 200,
                headers: ["ETag": "\"v5\""],
                chunks: [Data(icsBody.utf8)]
            )
        }
        defer { StubIcsURLProtocol.unregister(host: host) }

        let fetcher = makeFetcher(maxRedirects: 5)
        let outcome = await fetcher.fetch(
            url: "https://\(host)/hop-0",
            etag: nil,
            lastModified: nil,
            allowInsecureHttp: false
        )
        #expect(outcome == .updated(body: icsBody, etag: "\"v5\"", lastModified: nil))
    }

    @Test("Redirect chain of 6 hops is rejected")
    func redirectChainOfSixHopsRejected() async {
        let host = "redirect-6-\(UUID().uuidString.lowercased()).test"
        let reachedFinal = StubIcsFlag()
        StubIcsURLProtocol.register(host: host) { request in
            let path = request.url?.path ?? ""
            if path.hasPrefix("/hop-"), let step = Int(path.dropFirst("/hop-".count)), step < 6 {
                return .redirect(statusCode: 302, location: "https://\(host)/hop-\(step + 1)")
            }
            reachedFinal.mark()
            return .response(statusCode: 200, headers: [:], chunks: [Data("OK".utf8)])
        }
        defer { StubIcsURLProtocol.unregister(host: host) }

        let fetcher = makeFetcher(maxRedirects: 5)
        let outcome = await fetcher.fetch(
            url: "https://\(host)/hop-0",
            etag: nil,
            lastModified: nil,
            allowInsecureHttp: false
        )
        #expect(outcome == .failed(message: "链接重定向次数过多（超过 5 次）"))
        #expect(!reachedFinal.isMarked)
    }

    @Test("HTTPS to HTTP redirect downgrade is rejected when insecure HTTP is disallowed")
    func httpsToHttpRedirectDowngradeRejected() async {
        let host = "downgrade-\(UUID().uuidString.lowercased()).test"
        let reachedInsecure = StubIcsFlag()
        StubIcsURLProtocol.register(host: host) { request in
            if request.url?.scheme?.lowercased() == "https" {
                return .redirect(statusCode: 302, location: "http://\(host)/insecure.ics")
            }
            reachedInsecure.mark()
            return .response(statusCode: 200, headers: [:], chunks: [Data("INSECURE".utf8)])
        }
        defer { StubIcsURLProtocol.unregister(host: host) }

        let fetcher = makeFetcher()
        let outcome = await fetcher.fetch(
            url: "https://\(host)/start.ics",
            etag: nil,
            lastModified: nil,
            allowInsecureHttp: false
        )
        #expect(outcome == .failed(message: "链接被重定向至不安全的 http://，已拦截"))
        #expect(!reachedInsecure.isMarked)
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
            return .response(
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
            .response(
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
