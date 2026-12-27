import Foundation
import Testing
@testable import GokeCore

@Suite("Calendar Subscription Overlay Cache")
struct CalendarSubscriptionOverlayCacheTests {
    private static func uncachedOverlayEvents(
        subscriptions: [CalendarSubscription],
        eventsBySubscription: [String: [Event]]
    ) -> [SubscribedEvent] {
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

    private static func makeSubscription(
        id: String,
        title: String,
        colorIndex: Int = 2,
        enabled: Bool = true
    ) -> CalendarSubscription {
        CalendarSubscription(
            id: id,
            url: "https://calendar.example.edu/\(id).ics",
            title: title,
            colorIndex: colorIndex,
            enabled: enabled,
            refreshInterval: .HOURS_12
        )
    }

    private static func makeEvent(
        subscriptionId: String,
        index: Int,
        colorIndex: Int = 0
    ) -> Event {
        let baseDate = LocalDate(year: 2026, month: 10, day: 1)
        let day = baseDate.addingDays(index % 28)
        let hour = 8 + (index % 10)
        return Event(
            id: "sub:\(subscriptionId):ev-\(index)",
            title: "Event \(index)",
            start: LocalDateTime(date: day, time: LocalTime(hour: hour, minute: 0)),
            end: LocalDateTime(date: day, time: LocalTime(hour: hour + 1, minute: 0)),
            allDay: index % 7 == 0,
            colorIndex: colorIndex,
            source: .IMPORT
        )
    }

    private static func makeIcsFeed(summaryPrefix: String, count: Int) -> String {
        var lines: [String] = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//Goke Test//EN",
        ]
        for index in 0..<count {
            let day = (index % 28) + 1
            let dateStr = String(format: "202610%02d", day)
            lines.append(
                """
                BEGIN:VEVENT
                UID:\(summaryPrefix)-\(index)@goke.test
                SUMMARY:\(summaryPrefix) \(index)
                DTSTART:\(dateStr)T090000
                DTEND:\(dateStr)T100000
                END:VEVENT
                """
            )
        }
        lines.append("END:VCALENDAR")
        return lines.joined(separator: "\n")
    }

    private final class ScriptedIcsFeedFetcher: IcsFeedFetching, @unchecked Sendable {
        private let lock = NSLock()
        private var handler: @Sendable (String) -> IcsFetchOutcome

        init(handler: @escaping @Sendable (String) -> IcsFetchOutcome) {
            self.handler = handler
        }

        func setHandler(_ newHandler: @escaping @Sendable (String) -> IcsFetchOutcome) {
            lock.withLock {
                handler = newHandler
            }
        }

        func fetch(
            url: String,
            etag: String?,
            lastModified: String?,
            allowInsecureHttp: Bool,
            allowsConstrainedNetworkAccess: Bool
        ) async -> IcsFetchOutcome {
            let current = lock.withLock { handler }
            return current(url)
        }
    }

    @Test("CalendarSubscriptionOverlayCache returns exact parity and caches across 120 reads")
    @MainActor
    func overlayCacheParityAnd120ReadStability() {
        let subA = Self.makeSubscription(id: "sub-a", title: "Alpha", colorIndex: 1, enabled: true)
        let subDisabled = Self.makeSubscription(id: "sub-disabled", title: "Hidden", colorIndex: 4, enabled: false)
        let subB = Self.makeSubscription(id: "sub-b", title: "Beta", colorIndex: 6, enabled: true)
        let subscriptions = [subA, subDisabled, subB]

        let eventsBySubscription: [String: [Event]] = [
            "sub-a": (0..<3).map { Self.makeEvent(subscriptionId: "sub-a", index: $0, colorIndex: 0) },
            "sub-disabled": (0..<4).map { Self.makeEvent(subscriptionId: "sub-disabled", index: $0, colorIndex: 0) },
            "sub-b": (0..<2).map { Self.makeEvent(subscriptionId: "sub-b", index: $0, colorIndex: 3) },
        ]

        let expected = Self.uncachedOverlayEvents(
            subscriptions: subscriptions,
            eventsBySubscription: eventsBySubscription
        )
        let cache = CalendarSubscriptionOverlayCache()
        #expect(cache.rebuildCount == 0)
        #expect(!cache.hasCachedEvents)

        for _ in 0..<120 {
            let actual = cache.events(
                revision: 5,
                subscriptions: subscriptions,
                eventsBySubscription: eventsBySubscription
            )
            #expect(actual == expected)
        }

        #expect(cache.rebuildCount == 1)
        #expect(cache.cachedRevision == 5)
        #expect(cache.hasCachedEvents)
        #expect(expected.count == 5)
        #expect(expected[0].subscriptionId == "sub-a")
        #expect(expected[0].subscriptionTitle == "Alpha")
        #expect(expected[0].event.colorIndex == 1)
        #expect(expected[3].subscriptionId == "sub-b")
        #expect(expected[3].subscriptionTitle == "Beta")
        #expect(expected[3].event.colorIndex == 6)

        // Revision change invalidates and rebuilds once
        var recolored = subscriptions
        recolored[0].colorIndex = 7
        let updatedExpected = Self.uncachedOverlayEvents(
            subscriptions: recolored,
            eventsBySubscription: eventsBySubscription
        )
        let rebuilt = cache.events(
            revision: 6,
            subscriptions: recolored,
            eventsBySubscription: eventsBySubscription
        )
        #expect(rebuilt == updatedExpected)
        #expect(cache.rebuildCount == 2)
        #expect(cache.cachedRevision == 6)

        // clear() drops cached entries immediately
        cache.clear()
        #expect(!cache.hasCachedEvents)
        #expect(cache.cachedRevision == nil)
    }

    @Test("CalendarSubscriptionManager memoizes enabledOverlayEvents and invalidates on overlay mutations")
    @MainActor
    func managerMemoizesAndInvalidatesOnMutations() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-overlay-cache-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let sub1 = Self.makeSubscription(id: "sub-1", title: "Academic", colorIndex: 2, enabled: true)
        let sub2 = Self.makeSubscription(id: "sub-2", title: "Club", colorIndex: 5, enabled: false)
        let initialEvents: [String: [Event]] = [
            "sub-1": (0..<3).map { Self.makeEvent(subscriptionId: "sub-1", index: $0, colorIndex: 0) },
            "sub-2": (0..<2).map { Self.makeEvent(subscriptionId: "sub-2", index: $0, colorIndex: 0) },
        ]
        let store = CalendarSubscriptionStore(fileURL: tmp)
        try store.save(CalendarSubscriptionPayload(subscriptions: [sub1, sub2], eventsBySubscription: initialEvents))

        let fetcher = ScriptedIcsFeedFetcher { _ in
            .notModified(etag: "\"v1\"", lastModified: nil)
        }
        let manager = CalendarSubscriptionManager(store: store, fetcher: fetcher, clock: { 1_760_000_000_000 })
        await manager.loadIfNeeded()

        // 120 repeated reads trigger exactly 1 build
        let expectedInitial = Self.uncachedOverlayEvents(
            subscriptions: manager.subscriptions,
            eventsBySubscription: manager.eventsBySubscription
        )
        for _ in 0..<120 {
            #expect(manager.enabledOverlayEvents == expectedInitial)
        }
        #expect(manager.overlayRebuildCount == 1)

        // Enable sub-2 -> invalidates and includes sub-2 events
        manager.toggleEnabled(id: "sub-2", enabled: true)
        #expect(!manager.hasCachedOverlayEvents)
        let afterEnable = manager.enabledOverlayEvents
        #expect(
            afterEnable
                == Self.uncachedOverlayEvents(
                    subscriptions: manager.subscriptions,
                    eventsBySubscription: manager.eventsBySubscription
                )
        )
        #expect(afterEnable.count == 5)
        #expect(manager.overlayRebuildCount == 2)

        // Disable sub-2 -> evicts stale entries immediately and removes sub-2 events
        manager.toggleEnabled(id: "sub-2", enabled: false)
        #expect(!manager.hasCachedOverlayEvents)
        let afterDisable = manager.enabledOverlayEvents
        #expect(afterDisable.count == 3)
        #expect(afterDisable.allSatisfy { $0.subscriptionId == "sub-1" })
        #expect(manager.overlayRebuildCount == 3)

        // Rename & recolor via updateSubscription -> invalidates and updates title + colorIndex
        let updateResult = await manager.updateSubscription(
            id: "sub-1",
            rawUrl: sub1.url,
            title: "Renamed Academic",
            colorIndex: 7,
            refreshInterval: .HOURS_12,
            allowInsecureHttp: false
        )
        if case .failure(let err) = updateResult {
            Issue.record("Unexpected updateSubscription failure: \(err.message)")
        }
        #expect(!manager.hasCachedOverlayEvents)
        let afterUpdate = manager.enabledOverlayEvents
        #expect(afterUpdate.count == 3)
        #expect(afterUpdate.allSatisfy { $0.subscriptionTitle == "Renamed Academic" && $0.event.colorIndex == 7 })
        #expect(manager.overlayRebuildCount == 4)

        // Event replacement via .updated refresh -> invalidates and reflects new events
        let updatedIcs = Self.makeIcsFeed(summaryPrefix: "Refreshed", count: 4)
        fetcher.setHandler { _ in
            .updated(body: updatedIcs, etag: "\"v2\"", lastModified: nil)
        }
        _ = await manager.refreshOne(id: "sub-1")
        #expect(!manager.hasCachedOverlayEvents)
        let afterRefresh = manager.enabledOverlayEvents
        #expect(afterRefresh.count == 4)
        #expect(
            afterRefresh
                == Self.uncachedOverlayEvents(
                    subscriptions: manager.subscriptions,
                    eventsBySubscription: manager.eventsBySubscription
                )
        )
        #expect(manager.overlayRebuildCount == 5)

        // addSubscription -> invalidates and reflects newly added subscription events
        let addedIcs = Self.makeIcsFeed(summaryPrefix: "Added", count: 2)
        fetcher.setHandler { _ in
            .updated(body: addedIcs, etag: "\"v1\"", lastModified: nil)
        }
        let addResult = await manager.addSubscription(
            rawUrl: "https://calendar.example.edu/new-feed.ics",
            title: "New Feed",
            colorIndex: 3,
            refreshInterval: .HOURS_12,
            allowInsecureHttp: false
        )
        guard case .success(let addOutcome) = addResult else {
            Issue.record("Expected addSubscription to succeed")
            return
        }
        let addedSub = addOutcome.subscription
        let afterAdd = manager.enabledOverlayEvents
        #expect(afterAdd.count == 6)
        #expect(afterAdd.contains { $0.subscriptionId == addedSub.id && $0.event.colorIndex == 3 })
        let rebuildsAfterAdd = manager.overlayRebuildCount
        #expect(rebuildsAfterAdd == 6)

        // deleteSubscription -> evicts stale entries immediately and removes deleted subscription events
        manager.deleteSubscription(id: addedSub.id)
        #expect(!manager.hasCachedOverlayEvents)
        let afterDelete = manager.enabledOverlayEvents
        #expect(afterDelete.count == 4)
        #expect(!afterDelete.contains { $0.subscriptionId == addedSub.id })
        #expect(manager.overlayRebuildCount == rebuildsAfterAdd + 1)

        await manager.flushPendingPersist()
    }

    @Test("notModified and failed refresh outcomes do not invalidate enabledOverlayEvents cache")
    @MainActor
    func notModifiedAndFailedRefreshesSkipOverlayInvalidation() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-overlay-meta-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let sub1 = Self.makeSubscription(id: "sub-1", title: "Feed 1", colorIndex: 1, enabled: true)
        let sub2 = Self.makeSubscription(id: "sub-2", title: "Feed 2", colorIndex: 4, enabled: true)
        let initialEvents: [String: [Event]] = [
            "sub-1": (0..<3).map { Self.makeEvent(subscriptionId: "sub-1", index: $0, colorIndex: 1) },
            "sub-2": (0..<2).map { Self.makeEvent(subscriptionId: "sub-2", index: $0, colorIndex: 4) },
        ]
        let store = CalendarSubscriptionStore(fileURL: tmp)
        try store.save(CalendarSubscriptionPayload(subscriptions: [sub1, sub2], eventsBySubscription: initialEvents))

        let fetcher = ScriptedIcsFeedFetcher { _ in
            .notModified(etag: "\"v2\"", lastModified: "Mon, 05 Oct 2026 00:00:00 GMT")
        }
        let manager = CalendarSubscriptionManager(store: store, fetcher: fetcher, clock: { 1_760_000_000_000 })
        await manager.loadIfNeeded()

        let baseline = manager.enabledOverlayEvents
        #expect(baseline.count == 5)
        #expect(manager.overlayRebuildCount == 1)
        let revisionBefore = manager.revision

        // 1. .notModified via refreshOne updates metadata & revision but preserves overlay cache
        _ = await manager.refreshOne(id: "sub-1")
        #expect(manager.revision == revisionBefore + 1)
        #expect(manager.subscriptions.first(where: { $0.id == "sub-1" })?.etag == "\"v2\"")
        #expect(manager.hasCachedOverlayEvents)
        #expect(manager.enabledOverlayEvents == baseline)
        #expect(manager.overlayRebuildCount == 1)

        // 2. .failed via refreshOne updates lastError & revision but preserves overlay cache
        fetcher.setHandler { _ in
            .failed(message: "服务器返回 HTTP 503")
        }
        _ = await manager.refreshOne(id: "sub-2")
        #expect(manager.revision == revisionBefore + 2)
        #expect(manager.subscriptions.first(where: { $0.id == "sub-2" })?.lastError == "服务器返回 HTTP 503")
        #expect(manager.hasCachedOverlayEvents)
        #expect(manager.enabledOverlayEvents == baseline)
        #expect(manager.overlayRebuildCount == 1)

        // 3. Invalid ICS body (parse failure -> .failed) preserves overlay cache
        fetcher.setHandler { _ in
            .updated(body: "NOT A VALID ICS FILE", etag: "\"bad\"", lastModified: nil)
        }
        _ = await manager.refreshOne(id: "sub-1")
        #expect(manager.hasCachedOverlayEvents)
        #expect(manager.enabledOverlayEvents == baseline)
        #expect(manager.overlayRebuildCount == 1)

        // 4. refreshAll with mixed .notModified and .failed outcomes preserves overlay cache
        fetcher.setHandler { url in
            if url.contains("sub-1") {
                return .notModified(etag: "\"v3\"", lastModified: nil)
            }
            return .failed(message: "请求超时")
        }
        let summary = await manager.refreshAll(dueOnly: false)
        #expect(summary == SubscriptionRefreshSummary(refreshedCount: 0, notModifiedCount: 1, failedCount: 1))
        #expect(manager.hasCachedOverlayEvents)
        #expect(manager.enabledOverlayEvents == baseline)
        #expect(manager.overlayRebuildCount == 1)

        await manager.flushPendingPersist()
    }

    @Test("Benchmark: 120 repeated cached reads over 500 subscribed events achieve >= 10x speedup")
    @MainActor
    func benchmark120ReadsOver500SubscribedEvents() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-overlay-bench-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        var subscriptions: [CalendarSubscription] = []
        var eventsBySubscription: [String: [Event]] = [:]
        for subIndex in 0..<5 {
            let subId = "sub-\(subIndex)"
            subscriptions.append(
                Self.makeSubscription(
                    id: subId,
                    title: "Calendar \(subIndex)",
                    colorIndex: subIndex % 8,
                    enabled: true
                )
            )
            eventsBySubscription[subId] = (0..<100).map { evIndex in
                Self.makeEvent(subscriptionId: subId, index: evIndex, colorIndex: 0)
            }
        }
        subscriptions.append(
            Self.makeSubscription(id: "sub-disabled", title: "Disabled", colorIndex: 7, enabled: false))
        eventsBySubscription["sub-disabled"] = (0..<50).map { evIndex in
            Self.makeEvent(subscriptionId: "sub-disabled", index: evIndex, colorIndex: 0)
        }

        let store = CalendarSubscriptionStore(fileURL: tmp)
        try store.save(
            CalendarSubscriptionPayload(subscriptions: subscriptions, eventsBySubscription: eventsBySubscription)
        )

        let manager = CalendarSubscriptionManager(store: store, clock: { 1_760_000_000_000 })
        await manager.loadIfNeeded()

        let reads = 120
        let clock = ContinuousClock()

        // Baseline: 120 uncached full rebuilds over 500 enabled subscribed events
        var uncachedChecksum = 0
        let uncachedDuration = clock.measure {
            for _ in 0..<reads {
                let overlay = Self.uncachedOverlayEvents(
                    subscriptions: manager.subscriptions,
                    eventsBySubscription: manager.eventsBySubscription
                )
                uncachedChecksum &+= overlay.count + (overlay.last?.event.colorIndex ?? 0)
            }
        }

        // Cached: 1 initial build + 119 O(1) Copy-on-Write cache hits via CalendarSubscriptionManager
        var cachedChecksum = 0
        let cachedDuration = clock.measure {
            for _ in 0..<reads {
                let overlay = manager.enabledOverlayEvents
                cachedChecksum &+= overlay.count + (overlay.last?.event.colorIndex ?? 0)
            }
        }

        let expectedOverlay = Self.uncachedOverlayEvents(
            subscriptions: manager.subscriptions,
            eventsBySubscription: manager.eventsBySubscription
        )
        #expect(expectedOverlay.count == 500)
        #expect(cachedChecksum == uncachedChecksum)
        #expect(manager.overlayRebuildCount == 1)
        #expect(cachedDuration * 10 < uncachedDuration)
    }
}
