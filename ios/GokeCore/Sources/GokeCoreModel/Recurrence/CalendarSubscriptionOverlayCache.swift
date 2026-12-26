import Foundation

/// `@MainActor` revision-keyed cache helper for `CalendarSubscriptionManager.enabledOverlayEvents`.
///
/// Materializes `[SubscribedEvent]` from `[CalendarSubscription]` and `[String: [Event]]` with
/// pre-sized buffer capacity (`reserveCapacity`) and returns the cached array in O(1) time via
/// Swift Copy-on-Write across repeated SwiftUI body passes at the same overlay revision.
@MainActor
public final class CalendarSubscriptionOverlayCache {
    public private(set) var cachedRevision: UInt64?
    public private(set) var rebuildCount: Int = 0
    private var cachedEvents: [SubscribedEvent]?

    public var hasCachedEvents: Bool {
        cachedEvents != nil
    }

    public init() {}

    /// Evicts cached overlay events immediately so no stale `SubscribedEvent` entries remain retained.
    public func clear() {
        cachedRevision = nil
        cachedEvents = nil
    }

    /// Returns memoized `[SubscribedEvent]` for `revision`, rebuilding once with pre-sized capacity on miss.
    public func events(
        revision: UInt64,
        subscriptions: [CalendarSubscription],
        eventsBySubscription: [String: [Event]]
    ) -> [SubscribedEvent] {
        if cachedRevision == revision, let cachedEvents {
            return cachedEvents
        }

        let built = Self.build(
            subscriptions: subscriptions,
            eventsBySubscription: eventsBySubscription
        )
        cachedRevision = revision
        cachedEvents = built
        rebuildCount += 1
        return built
    }

    /// Builds tinted `[SubscribedEvent]` entries for all enabled subscriptions in subscription order.
    public static func build(
        subscriptions: [CalendarSubscription],
        eventsBySubscription: [String: [Event]]
    ) -> [SubscribedEvent] {
        var totalCount = 0
        for sub in subscriptions where sub.enabled {
            totalCount += eventsBySubscription[sub.id]?.count ?? 0
        }

        var result: [SubscribedEvent] = []
        result.reserveCapacity(totalCount)
        for sub in subscriptions where sub.enabled {
            guard let events = eventsBySubscription[sub.id] else { continue }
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
}
