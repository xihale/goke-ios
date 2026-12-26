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
