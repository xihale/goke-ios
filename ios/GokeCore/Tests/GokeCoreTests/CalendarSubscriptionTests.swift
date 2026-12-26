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
}
