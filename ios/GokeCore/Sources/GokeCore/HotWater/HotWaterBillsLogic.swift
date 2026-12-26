import Foundation

/// Persisted page-1 bill snapshot per tab (non-sensitive order fields only; no credentials or PII).
public struct HotWaterBillCacheSnapshot: Sendable, Hashable, Codable {
    public var orders: [HotWaterOrder]
    public var totalAmount: Double?
    public var totalCount: Int?
    public var hasMore: Bool
    public var cachedAtMs: Int64

    public init(
        orders: [HotWaterOrder] = [],
        totalAmount: Double? = nil,
        totalCount: Int? = nil,
        hasMore: Bool = false,
        cachedAtMs: Int64 = 0
    ) {
        self.orders = orders
        self.totalAmount = totalAmount
        self.totalCount = totalCount
        self.hasMore = hasMore
        self.cachedAtMs = cachedAtMs
    }

    public init(page: HotWaterOrderPage, cachedAtMs: Int64) {
        self.init(
            orders: page.orders,
            totalAmount: page.totalAmount,
            totalCount: page.totalCount,
            hasMore: page.hasMore,
            cachedAtMs: cachedAtMs
        )
    }

    private enum CodingKeys: String, CodingKey {
        case orders
        case totalAmount
        case totalCount
        case hasMore
        case cachedAtMs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.orders = try container.decodeIfPresent([HotWaterOrder].self, forKey: .orders) ?? []
        self.totalAmount = try container.decodeIfPresent(Double.self, forKey: .totalAmount)
        self.totalCount = try container.decodeIfPresent(Int.self, forKey: .totalCount)
        self.hasMore = try container.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
        self.cachedAtMs = try container.decodeIfPresent(Int64.self, forKey: .cachedAtMs) ?? 0
    }
}

/// Captures the exact parameters of a failed bill fetch so inline retries replay the right request.
public struct HotWaterBillRequest: Sendable, Hashable, Codable {
    public var pageIndex: Int
    public var append: Bool

    public init(pageIndex: Int, append: Bool) {
        self.pageIndex = pageIndex
        self.append = append
    }
}

/// Pure formatting helpers for hot water unpaid bill summaries.
public enum HotWaterBillSummaryFormatter: Sendable {
    /// Returns an exact bill count label when `totalCount` is present or `hasMore` is false,
    /// and a qualified partial count (`N+`) when more pages exist without a known total count.
    public static func countLabel(
        loadedCount: Int,
        totalCount: Int?,
        hasMore: Bool
    ) -> String {
        if let totalCount {
            return "未结算共 \(totalCount) 笔"
        }
        if !hasMore {
            return "未结算共 \(loadedCount) 笔"
        }
        return "已加载 \(loadedCount)+ 笔"
    }

    /// Returns the server-provided total amount when available, falling back to the loaded orders sum.
    public static func resolvedTotalAmount(
        orders: [HotWaterOrder],
        totalAmount: Double?
    ) -> Double {
        totalAmount ?? orders.reduce(0.0) { $0 + (Double($1.usePrice) ?? 0.0) }
    }
}

/// Pure per-tab state machine for hot water bills supporting cache hydration, pull-to-refresh,
/// pagination loading separation, and explicit failed-request retry routing.
public struct HotWaterBillPageState: Sendable, Hashable {
    public var loaded: Bool
    public var attemptedInitialFetch: Bool
    public var initialLoading: Bool
    public var refreshing: Bool
    public var loadingMore: Bool
    public var orders: [HotWaterOrder]
    public var totalAmount: Double?
    public var totalCount: Int?
    public var hasMore: Bool
    public var pageIndex: Int
    public var error: HotWaterErrorCode?
    public var failedRequest: HotWaterBillRequest?

    public var isBusy: Bool {
        initialLoading || refreshing || loadingMore
    }

    public var retryTarget: HotWaterBillRequest {
        failedRequest ?? HotWaterBillRequest(pageIndex: 1, append: false)
    }

    public init(
        loaded: Bool = false,
        attemptedInitialFetch: Bool = false,
        initialLoading: Bool = false,
        refreshing: Bool = false,
        loadingMore: Bool = false,
        orders: [HotWaterOrder] = [],
        totalAmount: Double? = nil,
        totalCount: Int? = nil,
        hasMore: Bool = false,
        pageIndex: Int = 1,
        error: HotWaterErrorCode? = nil,
        failedRequest: HotWaterBillRequest? = nil
    ) {
        self.loaded = loaded
        self.attemptedInitialFetch = attemptedInitialFetch
        self.initialLoading = initialLoading
        self.refreshing = refreshing
        self.loadingMore = loadingMore
        self.orders = orders
        self.totalAmount = totalAmount
        self.totalCount = totalCount
        self.hasMore = hasMore
        self.pageIndex = pageIndex
        self.error = error
        self.failedRequest = failedRequest
    }

    /// Hydrates initial tab state from a persisted page-1 cache snapshot before the first network fetch.
    public static func hydrated(from snapshot: HotWaterBillCacheSnapshot?) -> HotWaterBillPageState {
        guard let snapshot else { return HotWaterBillPageState() }
        return HotWaterBillPageState(
            loaded: true,
            attemptedInitialFetch: false,
            orders: snapshot.orders,
            totalAmount: snapshot.totalAmount,
            totalCount: snapshot.totalCount,
            hasMore: snapshot.hasMore,
            pageIndex: 1
        )
    }

    public mutating func beginLoad(
        pageIndex: Int,
        append: Bool,
        isPullToRefresh: Bool = false
    ) {
        initialLoading = !append && !isPullToRefresh && orders.isEmpty
        refreshing = isPullToRefresh
        loadingMore = append
        error = nil
    }

    public mutating func applySuccess(
        page: HotWaterOrderPage,
        pageIndex: Int,
        append: Bool
    ) {
        let merged: [HotWaterOrder]
        if append {
            var seen = Set(orders.map(\.orderId))
            var combined = orders
            for item in page.orders where seen.insert(item.orderId).inserted {
                combined.append(item)
            }
            merged = combined
        } else {
            merged = page.orders
        }

        loaded = true
        attemptedInitialFetch = true
        initialLoading = false
        refreshing = false
        loadingMore = false
        orders = merged
        totalAmount = append ? (page.totalAmount ?? totalAmount) : page.totalAmount
        totalCount = append ? (page.totalCount ?? totalCount) : page.totalCount
        hasMore = page.hasMore
        self.pageIndex = pageIndex
        error = nil
        failedRequest = nil
    }

    public mutating func applyFailure(
        code: HotWaterErrorCode,
        pageIndex: Int,
        append: Bool
    ) {
        attemptedInitialFetch = true
        initialLoading = false
        refreshing = false
        loadingMore = false
        error = code
        failedRequest = HotWaterBillRequest(pageIndex: pageIndex, append: append)
    }
}
