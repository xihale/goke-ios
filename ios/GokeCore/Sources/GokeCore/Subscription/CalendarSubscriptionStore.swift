import Foundation
import GokeCoreModel

/// Dedicated local persistence payload for ICS URL subscriptions and their cached read-only events.
/// Completely separated from editable `AppSnapshot` records so subscribed events never enter undo
/// history or bidirectional EventKit calendar sync.
public struct CalendarSubscriptionPayload: Codable, Sendable, Hashable {
    public var subscriptions: [CalendarSubscription]
    public var eventsBySubscription: [String: [Event]]

    public init(
        subscriptions: [CalendarSubscription] = [],
        eventsBySubscription: [String: [Event]] = [:]
    ) {
        self.subscriptions = subscriptions
        self.eventsBySubscription = eventsBySubscription
    }
}

/// Persistence abstraction for remote ICS calendar subscriptions so production disk I/O and
/// unit-test counting wrappers share a single `Sendable` contract.
public protocol CalendarSubscriptionStoring: Sendable {
    func load() -> CalendarSubscriptionPayload
    func save(_ payload: CalendarSubscriptionPayload) throws
}

/// Atomic JSON file store for remote ICS calendar subscriptions.
public struct CalendarSubscriptionStore: CalendarSubscriptionStoring, Sendable {
    public let fileURL: URL
    private let onSave: (@Sendable () -> Void)?

    public init(fileURL: URL) {
        self.init(fileURL: fileURL, onSave: nil)
    }

    internal init(fileURL: URL, onSave: (@Sendable () -> Void)?) {
        self.fileURL = fileURL
        self.onSave = onSave
    }

    public func load() -> CalendarSubscriptionPayload {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return CalendarSubscriptionPayload()
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            return try decoder.decode(CalendarSubscriptionPayload.self, from: data)
        } catch {
            return CalendarSubscriptionPayload()
        }
    }

    public func save(_ payload: CalendarSubscriptionPayload) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        let data = try encoder.encode(payload)
        try data.write(to: fileURL, options: .atomic)
        onSave?()
    }
}

/// Coalescing serialized background persistence queue for `CalendarSubscriptionPayload`.
///
/// Enqueuing a payload returns immediately on `@MainActor` without performing synchronous JSON
/// encoding or file I/O. Rapid mutations overwrite the pending payload and drain sequentially on
/// a single background task so disk writes never race or persist out of order.
@MainActor
public final class CalendarSubscriptionPersistenceQueue {
    private let store: any CalendarSubscriptionStoring
    private var pendingPayload: CalendarSubscriptionPayload?
    private var writeTask: Task<Void, Never>?

    public init(store: any CalendarSubscriptionStoring) {
        self.store = store
    }

    /// Loads the persisted payload off `@MainActor`.
    public func loadAsync() async -> CalendarSubscriptionPayload {
        let store = self.store
        return await Task.detached(priority: .utility) {
            store.load()
        }.value
    }

    /// Schedules an asynchronous atomic save of `payload`, coalescing superseded payloads while
    /// an earlier disk write is in flight.
    public func enqueue(_ payload: CalendarSubscriptionPayload) {
        pendingPayload = payload
        guard writeTask == nil else { return }
        let store = self.store
        writeTask = Task { @MainActor in
            while let next = self.pendingPayload {
                self.pendingPayload = nil
                await Task.detached(priority: .utility) {
                    try? store.save(next)
                }.value
            }
            self.writeTask = nil
        }
    }

    /// Awaits completion of all enqueued background disk writes.
    public func flush() async {
        while let task = writeTask {
            await task.value
        }
    }
}

public struct ParsedSubscriptionFeed: Sendable, Hashable {
    public let calName: String?
    public let events: [Event]

    public init(calName: String?, events: [Event]) {
        self.calName = calName
        self.events = events
    }
}

/// Parses remote ICS text into deterministic read-only `Event` models for a subscription feed.
public enum IcsSubscriptionParser {
    public static func parse(
        icsText: String,
        subscriptionId: String,
        colorIndex: Int,
        nowMillis: Int64,
        zone: TimeZone = .current
    ) -> ImportResult<ParsedSubscriptionFeed> {
        let parsed = ICSCodec.parse(icsText, targetZone: zone)
        guard let cal = parsed.value else {
            return .failure(parsed.error ?? "not_ics", warnings: parsed.warnings)
        }
        var events: [Event] = []
        var seenIds = Set<String>()
        for (idx, comp) in cal.events.enumerated() {
            guard let start = comp.start else { continue }
            var end = comp.end ?? (comp.allDay ? start : start.addingHours(1))
            if comp.allDay && end > start {
                end = end.addingDays(-1)
            }
            if end < start {
                end = start
            }
            let baseUid = comp.uid.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawKey = baseUid.isEmpty ? "\(start.description)#\(idx)" : baseUid
            var eventId = "sub:\(subscriptionId):\(rawKey)"
            if seenIds.contains(eventId) {
                eventId = "\(eventId)#\(idx)"
            }
            seenIds.insert(eventId)
            let trimmedTitle = comp.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            events.append(
                Event(
                    id: eventId,
                    title: trimmedTitle.isEmpty ? "(无标题)" : comp.summary,
                    start: start,
                    end: end,
                    allDay: comp.allDay,
                    location: comp.location,
                    note: comp.description,
                    colorIndex: ((colorIndex % 8) + 8) % 8,
                    remindMinutes: nil,
                    recurrence: comp.rrule.flatMap {
                        ICSCodec.parseRecurrence($0, exDates: comp.exDates, zone: zone)
                    },
                    kind: .NORMAL,
                    source: .IMPORT,
                    updatedAt: nowMillis
                )
            )
        }
        return ImportResult(
            value: ParsedSubscriptionFeed(calName: cal.calName, events: events),
            warnings: parsed.warnings
        )
    }
}
