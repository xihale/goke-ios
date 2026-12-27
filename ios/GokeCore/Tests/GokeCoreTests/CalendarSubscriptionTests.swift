import Foundation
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
            allowInsecureHttp: Bool,
            allowsConstrainedNetworkAccess: Bool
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

    @Test("CalendarSubscriptionPersistenceQueue loads and saves off MainActor without blocking")
    @MainActor
    func persistenceQueueOffloadsLoadAndSave() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-sub-queue-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let backing = CalendarSubscriptionStore(fileURL: tmp)
        let sub = Self.makeSubscription(id: "sub-1", title: "Initial", enabled: true)
        let ev = Self.makeEvent(subscriptionId: "sub-1", index: 0)
        try backing.save(CalendarSubscriptionPayload(subscriptions: [sub], eventsBySubscription: ["sub-1": [ev]]))

        let counting = CountingSubscriptionStore(wrapping: backing, loadDelayMillis: 15, saveDelayMillis: 15)
        let queue = CalendarSubscriptionPersistenceQueue(store: counting)

        let loaded = await queue.loadAsync()
        #expect(loaded.subscriptions == [sub])
        #expect(counting.loadCount == 1)
        #expect(counting.loadCalledOnMainThread == false)

        let updatedSub = Self.makeSubscription(id: "sub-1", title: "Updated", enabled: false)
        let start = ContinuousClock.now
        queue.enqueue(CalendarSubscriptionPayload(subscriptions: [updatedSub], eventsBySubscription: ["sub-1": [ev]]))
        let enqueueElapsed = ContinuousClock.now - start

        #expect(enqueueElapsed < .milliseconds(5))
        await queue.flush()
        #expect(counting.saveCount == 1)
        #expect(counting.saveCalledOnMainThread == false)
        #expect(backing.load().subscriptions == [updatedSub])
    }

    @Test("CalendarSubscriptionPersistenceQueue coalesces rapid sequential saves in order")
    @MainActor
    func persistenceQueueCoalescesAndPreservesOrder() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-sub-coalesce-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let backing = CalendarSubscriptionStore(fileURL: tmp)
        let counting = CountingSubscriptionStore(wrapping: backing, saveDelayMillis: 10)
        let queue = CalendarSubscriptionPersistenceQueue(store: counting)

        for step in 1...12 {
            let sub = Self.makeSubscription(id: "sub-1", title: "Step \(step)", enabled: step % 2 == 0)
            queue.enqueue(CalendarSubscriptionPayload(subscriptions: [sub], eventsBySubscription: [:]))
        }

        await queue.flush()

        #expect(counting.saveCount >= 1)
        #expect(counting.saveCount < 12)
        #expect(counting.maxConcurrentSaves == 1)
        let persisted = backing.load()
        #expect(persisted.subscriptions.count == 1)
        #expect(persisted.subscriptions.first?.title == "Step 12")
        #expect(persisted.subscriptions.first?.enabled == true)
    }

    @Test("Off-MainActor parsing of 5 MB synthetic ICS feed matches synchronous output")
    @MainActor
    func offMainActorFiveMegabyteParseMatchesSync() async {
        let syntheticIcs = Self.makeSyntheticIcs(targetBytes: 5 * 1024 * 1024)
        #expect(syntheticIcs.utf8.count >= 5 * 1024 * 1024)

        let nowMillis: Int64 = 1_760_000_000_000
        let zone = ICSCodec.shanghaiTimeZone
        let syncResult = IcsSubscriptionParser.parse(
            icsText: syntheticIcs,
            subscriptionId: "sub-5mb",
            colorIndex: 4,
            nowMillis: nowMillis,
            zone: zone
        )

        let detachedResult = await Task.detached(priority: .utility) {
            (
                isMainThread: Thread.isMainThread,
                parsed: IcsSubscriptionParser.parse(
                    icsText: syntheticIcs,
                    subscriptionId: "sub-5mb",
                    colorIndex: 4,
                    nowMillis: nowMillis,
                    zone: zone
                )
            )
        }.value

        #expect(detachedResult.isMainThread == false)
        #expect(syncResult.isSuccess)
        #expect(detachedResult.parsed.value == syncResult.value)
        #expect((detachedResult.parsed.value?.events.count ?? 0) > 1000)
    }

    @Test("Benchmark: offloaded ICS parsing and batched persistence reduce MainActor blocking and write count")
    @MainActor
    func benchmarkOffloadedVsSynchronousBatchRefresh() async throws {
        let tmpSync = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-sub-bench-sync-\(UUID().uuidString).json")
        let tmpAsync = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-sub-bench-async-\(UUID().uuidString).json")
        defer {
            try? FileManager.default.removeItem(at: tmpSync)
            try? FileManager.default.removeItem(at: tmpAsync)
        }

        let subscriptionCount = 10
        let feedIcs = Self.makeSyntheticIcs(targetBytes: 512 * 1024)
        let nowMillis: Int64 = 1_760_000_000_000
        let zone = ICSCodec.shanghaiTimeZone
        let initialSubs = (0..<subscriptionCount).map { i in
            Self.makeSubscription(id: "sub-\(i)", title: "Feed \(i)", enabled: true)
        }
        let seedPayload = CalendarSubscriptionPayload(subscriptions: initialSubs, eventsBySubscription: [:])
        let syncStore = CountingSubscriptionStore(wrapping: CalendarSubscriptionStore(fileURL: tmpSync))
        let asyncStore = CountingSubscriptionStore(wrapping: CalendarSubscriptionStore(fileURL: tmpAsync))
        try syncStore.save(seedPayload)
        try asyncStore.save(seedPayload)
        syncStore.resetCounts()
        asyncStore.resetCounts()

        // Before: synchronous load, main-actor parse, and per-subscription save (N writes).
        let syncStart = ContinuousClock.now
        var syncPayload = syncStore.load()
        for idx in syncPayload.subscriptions.indices {
            let sub = syncPayload.subscriptions[idx]
            let parsed = IcsSubscriptionParser.parse(
                icsText: feedIcs,
                subscriptionId: sub.id,
                colorIndex: sub.colorIndex,
                nowMillis: nowMillis,
                zone: zone
            )
            if let feed = parsed.value {
                syncPayload.subscriptions[idx].eventCount = feed.events.count
                syncPayload.eventsBySubscription[sub.id] = feed.events
                try syncStore.save(syncPayload)
            }
        }
        let syncMainActorDuration = ContinuousClock.now - syncStart

        // After: off-main-actor load + parse, single batched coalesced persist (1 write).
        let queue = CalendarSubscriptionPersistenceQueue(store: asyncStore)
        var asyncMainActorTotal: Duration = .zero

        var asyncPayload = await queue.loadAsync()
        for idx in asyncPayload.subscriptions.indices {
            let sub = asyncPayload.subscriptions[idx]
            let parsed = await Task.detached(priority: .utility) {
                IcsSubscriptionParser.parse(
                    icsText: feedIcs,
                    subscriptionId: sub.id,
                    colorIndex: sub.colorIndex,
                    nowMillis: nowMillis,
                    zone: zone
                )
            }.value
            let applyStart = ContinuousClock.now
            if let feed = parsed.value {
                asyncPayload.subscriptions[idx].eventCount = feed.events.count
                asyncPayload.eventsBySubscription[sub.id] = feed.events
            }
            asyncMainActorTotal += ContinuousClock.now - applyStart
        }
        let enqueueStart = ContinuousClock.now
        queue.enqueue(asyncPayload)
        asyncMainActorTotal += ContinuousClock.now - enqueueStart
        await queue.flush()

        #expect(syncStore.saveCount == subscriptionCount)
        #expect(asyncStore.saveCount == 1)
        #expect(asyncMainActorTotal < syncMainActorDuration)
        #expect(asyncMainActorTotal < .milliseconds(5))
        #expect(asyncStore.load() == syncStore.load())
    }

    private static func makeSubscription(id: String, title: String, enabled: Bool) -> CalendarSubscription {
        CalendarSubscription(
            id: id,
            url: "https://example.edu/\(id).ics",
            title: title,
            colorIndex: 2,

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
        await manager.loadIfNeeded()
        let revisionBefore = manager.revision

        let summary = await manager.refreshAll(dueOnly: false)
        await manager.flushPendingPersist()

        #expect(summary == SubscriptionRefreshSummary(refreshedCount: 2, notModifiedCount: 1, failedCount: 1))
        #expect(saveCounter.totalCount == 1)
        #expect(manager.revision == revisionBefore + 1)

        let reloaded = store.load()
        #expect(reloaded.subscriptions.count == 4)
        #expect(reloaded.eventsBySubscription["sub-1"]?.count == 1)
        #expect(reloaded.eventsBySubscription["sub-2"]?.count == 1)
        #expect(reloaded.subscriptions.first(where: { $0.id == "sub-4" })?.lastError == "服务器返回 HTTP 500")
    }

    @Test("CalendarSubscription decodes legacy JSON payloads without backoff fields")
    func legacyJsonDecodingDefaultsBackoffFields() throws {
        let legacyJSON = """
            {
              "subscriptions": [
                {
                  "id": "legacy-sub-1",
                  "url": "https://example.edu/legacy.ics",
                  "title": "Legacy Calendar",
                  "colorIndex": 2,
                  "enabled": true,
                  "refreshInterval": "HOURS_6",
                  "allowInsecureHttp": false,
                  "etag": "\\"v0\\"",
                  "lastSyncedAt": 1760000000000,
                  "lastCheckedAt": 1760000000000,
                  "eventCount": 4
                }
              ],
              "eventsBySubscription": {}
            }
            """
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-legacy-sub-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data(legacyJSON.utf8).write(to: tmp, options: .atomic)

        let store = CalendarSubscriptionStore(fileURL: tmp)
        let payload = store.load()
        #expect(payload.subscriptions.count == 1)
        guard let decoded = payload.subscriptions.first else { return }
        #expect(decoded.id == "legacy-sub-1")
        #expect(decoded.url == "https://example.edu/legacy.ics")
        #expect(decoded.refreshInterval == .HOURS_6)
        #expect(decoded.consecutiveFailures == 0)
        #expect(decoded.retryAfterMillis == nil)

        var withBackoff = decoded
        withBackoff.consecutiveFailures = 3
        withBackoff.retryAfterMillis = 1_760_003_600_000
        try store.save(CalendarSubscriptionPayload(subscriptions: [withBackoff], eventsBySubscription: [:]))
        let roundTripped = store.load().subscriptions.first
        #expect(roundTripped == withBackoff)
        #expect(roundTripped?.consecutiveFailures == 3)
        #expect(roundTripped?.retryAfterMillis == 1_760_003_600_000)
    }

    @Test("CalendarSubscriptionBackoff scales exponentially, caps in normal/Low Power Mode, and checks boundaries")
    func exponentialBackoffProgressionAndCaps() {
        let minute: Int64 = 60 * 1000
        let hour: Int64 = 60 * minute

        // Normal mode: 15m -> 30m -> 1h -> 2h -> 4h -> 8h -> 16h -> 24h cap
        #expect(CalendarSubscriptionBackoff.failureBackoffMillis(consecutiveFailures: -1) == 0)
        #expect(CalendarSubscriptionBackoff.failureBackoffMillis(consecutiveFailures: 0) == 0)
        #expect(CalendarSubscriptionBackoff.failureBackoffMillis(consecutiveFailures: 1) == 15 * minute)
        #expect(CalendarSubscriptionBackoff.failureBackoffMillis(consecutiveFailures: 2) == 30 * minute)
        #expect(CalendarSubscriptionBackoff.failureBackoffMillis(consecutiveFailures: 3) == 1 * hour)
        #expect(CalendarSubscriptionBackoff.failureBackoffMillis(consecutiveFailures: 4) == 2 * hour)
        #expect(CalendarSubscriptionBackoff.failureBackoffMillis(consecutiveFailures: 5) == 4 * hour)
        #expect(CalendarSubscriptionBackoff.failureBackoffMillis(consecutiveFailures: 6) == 8 * hour)
        #expect(CalendarSubscriptionBackoff.failureBackoffMillis(consecutiveFailures: 7) == 16 * hour)
        #expect(CalendarSubscriptionBackoff.failureBackoffMillis(consecutiveFailures: 8) == 24 * hour)
        #expect(CalendarSubscriptionBackoff.failureBackoffMillis(consecutiveFailures: 100) == 24 * hour)

        // Low Power Mode: 15m -> ... -> 16h -> 32h -> 48h cap
        #expect(CalendarSubscriptionBackoff.failureBackoffMillis(consecutiveFailures: 0, isLowPowerMode: true) == 0)
        #expect(
            CalendarSubscriptionBackoff.failureBackoffMillis(consecutiveFailures: 1, isLowPowerMode: true)
                == 15 * minute
        )
        #expect(
            CalendarSubscriptionBackoff.failureBackoffMillis(consecutiveFailures: 7, isLowPowerMode: true) == 16 * hour
        )
        #expect(
            CalendarSubscriptionBackoff.failureBackoffMillis(consecutiveFailures: 8, isLowPowerMode: true) == 32 * hour
        )
        #expect(
            CalendarSubscriptionBackoff.failureBackoffMillis(consecutiveFailures: 9, isLowPowerMode: true) == 48 * hour
        )
        #expect(
            CalendarSubscriptionBackoff.failureBackoffMillis(consecutiveFailures: 100, isLowPowerMode: true)
                == 48 * hour
        )

        let t0: Int64 = 1_760_000_000_000
        let retryAfter = CalendarSubscriptionBackoff.nextFailureRetryAtMillis(nowMillis: t0, consecutiveFailures: 2)
        #expect(retryAfter == t0 + 30 * minute)
        #expect(CalendarSubscriptionBackoff.isInFailureBackoff(nowMillis: t0, retryAfterMillis: retryAfter))
        #expect(CalendarSubscriptionBackoff.isInFailureBackoff(nowMillis: retryAfter - 1, retryAfterMillis: retryAfter))
        #expect(!CalendarSubscriptionBackoff.isInFailureBackoff(nowMillis: retryAfter, retryAfterMillis: retryAfter))
        #expect(
            !CalendarSubscriptionBackoff.isInFailureBackoff(nowMillis: retryAfter + 1, retryAfterMillis: retryAfter)
        )
        #expect(!CalendarSubscriptionBackoff.isInFailureBackoff(nowMillis: t0, retryAfterMillis: nil))
        #expect(!CalendarSubscriptionBackoff.isInFailureBackoff(nowMillis: t0, retryAfterMillis: 0))
        #expect(
            !CalendarSubscriptionBackoff.isInFailureBackoff(nowMillis: t0, retryAfterMillis: retryAfter, bypass: true)
        )
    }

    @Test("CalendarSubscription.isDue respects failure backoff, reset, and 2x Low Power Mode scaling")
    func isDueRespectsBackoffAndLowPowerScaling() {
        let hour: Int64 = 60 * 60 * 1000
        let t0: Int64 = 1_760_000_000_000

        // Disabled and manual subscriptions are never due.
        let disabled = CalendarSubscription(
            id: "disabled",
            url: "https://example.edu/a.ics",
            title: "Disabled",
            enabled: false,
            refreshInterval: .HOURS_6
        )
        #expect(!disabled.isDue(nowMillis: t0))

        let manual = CalendarSubscription(
            id: "manual",
            url: "https://example.edu/b.ics",
            title: "Manual",
            enabled: true,
            refreshInterval: .MANUAL
        )
        #expect(!manual.isDue(nowMillis: t0))

        // 2x Low Power Mode interval scaling (6h -> 12h).
        var sub = CalendarSubscription(
            id: "sub-6h",
            url: "https://example.edu/c.ics",
            title: "Every 6h",
            enabled: true,
            refreshInterval: .HOURS_6,
            lastSyncedAt: t0,
            lastCheckedAt: t0
        )
        #expect(!sub.isDue(nowMillis: t0 + 6 * hour - 1, isLowPowerMode: false))
        #expect(sub.isDue(nowMillis: t0 + 6 * hour, isLowPowerMode: false))
        #expect(!sub.isDue(nowMillis: t0 + 6 * hour, isLowPowerMode: true))
        #expect(!sub.isDue(nowMillis: t0 + 12 * hour - 1, isLowPowerMode: true))
        #expect(sub.isDue(nowMillis: t0 + 12 * hour, isLowPowerMode: true))

        // Active failure backoff suppresses due check even after normal interval elapses.
        sub.consecutiveFailures = 7
        sub.retryAfterMillis = CalendarSubscriptionBackoff.nextFailureRetryAtMillis(
            nowMillis: t0,
            consecutiveFailures: 7,
            isLowPowerMode: false
        )
        #expect(!sub.isDue(nowMillis: t0 + 6 * hour, isLowPowerMode: false))
        #expect(!sub.isDue(nowMillis: t0 + 16 * hour - 1, isLowPowerMode: false))
        #expect(sub.isDue(nowMillis: t0 + 16 * hour, isLowPowerMode: false))

        // Resetting backoff fields restores normal cadence immediately.
        sub.consecutiveFailures = 0
        sub.retryAfterMillis = nil
        #expect(sub.isDue(nowMillis: t0 + 6 * hour, isLowPowerMode: false))
    }

    @Test("addSubscription persists subscription and propagates failed initial fetch outcome")
    @MainActor
    func addSubscriptionPropagatesFailedInitialFetch() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-sub-add-fail-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = CalendarSubscriptionStore(fileURL: tmp)
        let fetcher = MockIcsFeedFetcher { _, _, _, _ in
            .failed(message: "请求超时（超过 15 秒）")
        }
        let manager = CalendarSubscriptionManager(store: store, fetcher: fetcher, clock: { 1_760_000_000_000 })

        let result = await manager.addSubscription(
            rawUrl: "https://calendar.example.edu/offline.ics",
            title: "Campus Feed",
            colorIndex: 1,
            refreshInterval: .HOURS_12,
            allowInsecureHttp: false
        )

        guard case .success(let saveOutcome) = result else {
            Issue.record("Expected persist-first .success with failed refresh outcome")
            return
        }
        #expect(saveOutcome.refreshError == "请求超时（超过 15 秒）")
        #expect(saveOutcome.subscription.lastError == "请求超时（超过 15 秒）")
        if case .failed(let failedSub, let message) = saveOutcome.refreshOutcome {
            #expect(failedSub.id == saveOutcome.subscription.id)
            #expect(message == "请求超时（超过 15 秒）")
        } else {
            Issue.record("Expected .failed refresh outcome")
        }
        #expect(manager.subscriptions.count == 1)
        #expect(manager.subscriptions.first?.id == saveOutcome.subscription.id)
    }

    @Test("updateSubscription propagates failed URL-change fetch and retains cached events")
    @MainActor
    func updateSubscriptionPropagatesFailedUrlChangeFetch() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-sub-update-fail-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = CalendarSubscriptionStore(fileURL: tmp)
        let ics = Self.sampleIcsBody
        let fetcher = MockIcsFeedFetcher { url, _, _, _ in
            if url.hasSuffix("broken.ics") {
                return .failed(message: "服务器返回 HTTP 502")
            }
            return .updated(body: ics, etag: "\"v1\"", lastModified: nil)
        }
        let manager = CalendarSubscriptionManager(store: store, fetcher: fetcher, clock: { 1_760_000_000_000 })

        let addResult = await manager.addSubscription(
            rawUrl: "https://calendar.example.edu/initial.ics",
            title: "Initial",
            colorIndex: 2,
            refreshInterval: .HOURS_12,
            allowInsecureHttp: false
        )
        guard case .success(let addedOutcome) = addResult else {
            Issue.record("Expected initial add to succeed")
            return
        }
        let subId = addedOutcome.subscription.id
        #expect(manager.enabledOverlayEvents.count == 1)

        // Non-URL update does not fetch and yields refreshOutcome == nil.
        let metaResult = await manager.updateSubscription(
            id: subId,
            rawUrl: addedOutcome.subscription.url,
            title: "Renamed",
            colorIndex: 3,
            refreshInterval: .HOURS_6,
            allowInsecureHttp: false
        )
        guard case .success(let metaOutcome) = metaResult else {
            Issue.record("Expected metadata update to succeed")
            return
        }
        #expect(metaOutcome.refreshOutcome == nil)
        #expect(metaOutcome.refreshError == nil)
        #expect(metaOutcome.subscription.title == "Renamed")

        // URL change with failing fetch persists new URL, retains cached events, and propagates failure.
        let urlResult = await manager.updateSubscription(
            id: subId,
            rawUrl: "https://calendar.example.edu/broken.ics",
            title: "Renamed",
            colorIndex: 3,
            refreshInterval: .HOURS_6,
            allowInsecureHttp: false
        )
        guard case .success(let urlOutcome) = urlResult else {
            Issue.record("Expected persist-first URL update to return .success with failed outcome")
            return
        }
        #expect(urlOutcome.subscription.url == "https://calendar.example.edu/broken.ics")
        #expect(urlOutcome.refreshError == "服务器返回 HTTP 502")
        #expect(urlOutcome.subscription.lastError == "服务器返回 HTTP 502")
        #expect(manager.enabledOverlayEvents.count == 1)

        // Updating a missing subscription returns .failure with exact message.
        let missingResult = await manager.updateSubscription(
            id: "does-not-exist",
            rawUrl: "https://calendar.example.edu/initial.ics",
            title: "Ghost",
            colorIndex: 0,
            refreshInterval: .HOURS_12,
            allowInsecureHttp: false
        )
        if case .failure(let err) = missingResult {
            #expect(err.message == "未找到该订阅")
        } else {
            Issue.record("Expected .failure when updating missing subscription")
        }
    }

    @Test("refreshOne returns typed updated, notModified, failed, and missing outcomes")
    @MainActor
    func refreshOneReturnsTypedOutcomes() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-sub-refresh-one-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = CalendarSubscriptionStore(fileURL: tmp)
        let modeLock = NSLock()
        nonisolated(unsafe) var mode = 0
        let ics = Self.sampleIcsBody
        let fetcher = MockIcsFeedFetcher { _, _, _, _ in
            let current = modeLock.withLock { mode }
            switch current {
            case 0:
                return .updated(body: ics, etag: "\"v1\"", lastModified: nil)
            case 1:
                return .notModified(etag: "\"v1\"", lastModified: nil)
            case 2:
                return .updated(body: ics, etag: "\"v2\"", lastModified: nil)
            default:
                return .failed(message: "网络不可用，已保留上次缓存")
            }
        }
        let manager = CalendarSubscriptionManager(store: store, fetcher: fetcher, clock: { 1_760_000_000_000 })

        let missingOutcome = await manager.refreshOne(id: "missing-id")
        #expect(missingOutcome == .missing)

        let addResult = await manager.addSubscription(
            rawUrl: "https://calendar.example.edu/feed.ics",
            title: "Feed",
            colorIndex: 0,
            refreshInterval: .HOURS_12,
            allowInsecureHttp: false
        )
        guard case .success(let added) = addResult else {
            Issue.record("Expected add to succeed")
            return
        }
        let subId = added.subscription.id

        modeLock.withLock { mode = 1 }
        let notMod = await manager.refreshOne(id: subId)
        if case .notModified(let sub) = notMod {
            #expect(sub.lastError == nil)
        } else {
            Issue.record("Expected .notModified outcome")
        }

        modeLock.withLock { mode = 2 }
        let updated = await manager.refreshOne(id: subId)
        if case .updated(let sub) = updated {
            #expect(sub.etag == "\"v2\"")
            #expect(sub.eventCount == 1)
        } else {
            Issue.record("Expected .updated outcome")
        }

        modeLock.withLock { mode = 3 }
        let failed = await manager.refreshOne(id: subId)
        if case .failed(let sub, let message) = failed {
            #expect(message == "网络不可用，已保留上次缓存")
            #expect(sub.lastError == "网络不可用，已保留上次缓存")
            #expect(manager.enabledOverlayEvents.count == 1)
        } else {
            Issue.record("Expected .failed outcome")
        }
    }

    @Test("SubscriptionRefreshSummary suppresses success feedback and formats error toast when failedCount > 0")
    func refreshSummaryHandlesNonZeroFailedCount() {
        let clean = SubscriptionRefreshSummary(refreshedCount: 2, notModifiedCount: 1, failedCount: 0)
        #expect(!clean.hasFailures)
        #expect(clean.shouldPlaySuccessFeedback)
        #expect(clean.toastMessage == "已更新 2 个，1 个无变更")

        let empty = SubscriptionRefreshSummary(refreshedCount: 0, notModifiedCount: 0, failedCount: 0)
        #expect(!empty.hasFailures)
        #expect(!empty.shouldPlaySuccessFeedback)

        let partialFailure = SubscriptionRefreshSummary(refreshedCount: 1, notModifiedCount: 0, failedCount: 2)
        #expect(partialFailure.hasFailures)
        #expect(!partialFailure.shouldPlaySuccessFeedback)
        #expect(partialFailure.toastMessage == "已更新 1 个，2 个失败")
    }

    private static func makeEvent(subscriptionId: String, index: Int) -> Event {
        Event(
            id: "sub:\(subscriptionId):ev-\(index)",
            title: "Event \(index)",
            start: LocalDate(year: 2026, month: 10, day: 1).atStartOfDay(),
            end: LocalDate(year: 2026, month: 10, day: 1).atStartOfDay(),
            allDay: true,
            colorIndex: 2,
            source: .IMPORT
        )
    }

    private static func makeSyntheticIcs(targetBytes: Int) -> String {
        var lines: [String] = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//Goke Bench//EN",
            "X-WR-CALNAME:Synthetic Large Calendar",
        ]
        var byteCount = lines.reduce(0) { $0 + $1.utf8.count + 1 }
        var index = 0
        while byteCount < targetBytes {
            let day = (index % 28) + 1
            let month = ((index / 28) % 12) + 1
            let dateStr = String(format: "2026%02d%02d", month, day)
            let block = """
                BEGIN:VEVENT
                UID:bench-\(index)@goke.test
                SUMMARY:Synthetic Calendar Event #\(index)
                DTSTART:\(dateStr)T090000
                DTEND:\(dateStr)T100000
                LOCATION:Engineering Building Room \(index % 500)
                DESCRIPTION:Detailed benchmark payload entry \(index) for off-main-actor ICS parsing validation.
                END:VEVENT
                """
            lines.append(block)
            byteCount += block.utf8.count + 1
            index += 1
        }
        lines.append("END:VCALENDAR")
        return lines.joined(separator: "\n")
    }
}

private final class CountingSubscriptionStore: CalendarSubscriptionStoring, @unchecked Sendable {
    private let wrapped: CalendarSubscriptionStore
    private let loadDelayMillis: UInt32
    private let saveDelayMillis: UInt32
    private let lock = NSLock()
    private var _loadCount = 0
    private var _saveCount = 0
    private var _activeSaves = 0
    private var _maxConcurrentSaves = 0
    private var _loadCalledOnMainThread: Bool?
    private var _saveCalledOnMainThread: Bool?

    init(
        wrapping wrapped: CalendarSubscriptionStore,
        loadDelayMillis: UInt32 = 0,
        saveDelayMillis: UInt32 = 0
    ) {
        self.wrapped = wrapped
        self.loadDelayMillis = loadDelayMillis
        self.saveDelayMillis = saveDelayMillis
    }

    var loadCount: Int {
        lock.withLock { _loadCount }
    }

    var saveCount: Int {
        lock.withLock { _saveCount }
    }

    var maxConcurrentSaves: Int {
        lock.withLock { _maxConcurrentSaves }
    }

    var loadCalledOnMainThread: Bool? {
        lock.withLock { _loadCalledOnMainThread }
    }

    var saveCalledOnMainThread: Bool? {
        lock.withLock { _saveCalledOnMainThread }
    }

    func resetCounts() {
        lock.withLock {
            _loadCount = 0
            _saveCount = 0
            _maxConcurrentSaves = 0
            _loadCalledOnMainThread = nil
            _saveCalledOnMainThread = nil
        }
    }

    func load() -> CalendarSubscriptionPayload {
        let onMain = Thread.isMainThread
        lock.withLock {
            _loadCount += 1
            _loadCalledOnMainThread = onMain
        }
        if loadDelayMillis > 0 {
            usleep(loadDelayMillis * 1000)
        }
        return wrapped.load()
    }

    func save(_ payload: CalendarSubscriptionPayload) throws {
        let onMain = Thread.isMainThread
        lock.withLock {
            _saveCount += 1
            _activeSaves += 1
            _maxConcurrentSaves = max(_maxConcurrentSaves, _activeSaves)
            _saveCalledOnMainThread = onMain
        }
        defer {
            lock.withLock {
                _activeSaves -= 1
            }
        }
        if saveDelayMillis > 0 {
            usleep(saveDelayMillis * 1000)
        }
        try wrapped.save(payload)

    }
}
