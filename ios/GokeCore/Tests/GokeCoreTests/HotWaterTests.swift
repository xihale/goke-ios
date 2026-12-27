import Foundation
import Testing
@testable import GokeCore

@Suite("Hot Water Domain & Metrics")
struct HotWaterTests {
    @Test("HotWaterMetrics duration, cost, liters, and +/-5s local record matching")
    func metricsCalculationAndOrderMatching() {
        #expect(
            HotWaterMetrics.durationSecondsBetween(startTime: "2026-11-25 18:10:05", endTime: "2026-11-25 18:15:30")
                == 325)
        #expect(HotWaterMetrics.estimateCostYuan(useAmount: 100) == 2.45)
        #expect(HotWaterMetrics.estimateLiters(useAmount: 50, costYuan: 1.23) == 50.0)

        let local = HotWaterShowerRecord(
            consumeId: 1,
            startTime: "2026-11-25 18:10:05",
            endTime: "2026-11-25 18:15:30",
            durationSec: 325,
            useAmount: 42,
            costYuan: 1.03,
            liters: 42.0
        )
        let orderWithin5s = HotWaterOrder(
            orderId: "ord-1",
            usePrice: "1.03",
            status: 1,
            createTime: "2026-11-25 18:10:08",
            payTime: "2026-11-25 18:16:00"
        )
        let matched = HotWaterMetrics.estimateForOrder(orderWithin5s, localRecords: [local])
        #expect(matched.durationSec == 325)
        #expect(matched.liters == 42.0)

        let unmatchedOrder = HotWaterOrder(
            orderId: "ord-2",
            usePrice: "2.454",
            status: 0,
            createTime: "2026-11-25 20:00:00",
            payTime: ""
        )
        let unmatched = HotWaterMetrics.estimateForOrder(unmatchedOrder, localRecords: [local])
        #expect(unmatched.durationSec == nil)
        #expect(abs(unmatched.liters - 100.0) < 0.01)
    }

    @Test("HotWaterConfig and HotWaterState helpers clamp thresholds and format labels")
    func configAndStateHelpers() {
        let cfg = HotWaterConfig(
            machineSn: "11223344556677",
            houseName: "西三",
            dormitoryNo: "408",
            arrearsThresholdYuan: 500
        )
        #expect(cfg.dormLabel == "西三 408")
        #expect(cfg.hasMeter)
        #expect(cfg.arrearsThresholdYuan == 200)

        let state = HotWaterState(isBound: true, config: cfg, phase: .idle, canUseAmount: 1580)
        #expect(abs(state.balanceYuan - 15.80) < 0.001)
    }

    @Test("HotWaterWidgetSnapshot decodes legacy/partial JSON and round-trips via file")
    func widgetSnapshotBackwardCompatibleDecodeAndFileRoundTrip() throws {
        let partialJSON = Data(
            #"{"isBound":true,"dormLabel":"西三 408","canUseAmount":1850,"phase":"FUTURE_PHASE"}"#.utf8)
        let decoded = try JSONDecoder().decode(HotWaterWidgetSnapshot.self, from: partialJSON)
        #expect(decoded.isBound == true)
        #expect(decoded.dormLabel == "西三 408")
        #expect(decoded.canUseAmount == 1850)
        #expect(decoded.isArrearage == false)
        #expect(decoded.phase == .idle)
        #expect(decoded.lastCheckAt == 0)
        #expect(decoded.lastActionAt == 0)

        let emptyJSON = Data("{}".utf8)
        let unbound = try JSONDecoder().decode(HotWaterWidgetSnapshot.self, from: emptyJSON)
        #expect(unbound.isBound == false)
        #expect(unbound.phase == .unbound)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("goke-hw-snap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let fileURL = tmpDir.appendingPathComponent(HotWaterWidgetSnapshot.defaultFileName)
        let full = HotWaterWidgetSnapshot(
            isBound: true,
            dormLabel: "西四 408",
            canUseAmount: 2450,
            isArrearage: false,
            phase: .valveOpen,
            lastCheckAt: 1_700_000_000_000,
            lastActionAt: 1_700_000_001_000
        )
        try full.save(to: fileURL)
        let loaded = try #require(HotWaterWidgetSnapshot.load(from: fileURL))
        #expect(loaded == full)
    }

    @Test("HotWaterArrearsTodo creates Today task, reconciles Inbox task, and preserves dedup")
    func arrearsTodoSchedulesOnTodayAndReconcilesInbox() throws {
        let tz = try #require(TimeZone(secondsFromGMT: 8 * 3600))
        // 2026-12-04 10:30:00 +08:00
        let nowMillis: Int64 = 1_796_351_400_000
        let expectedToday = LocalDate(year: 2026, month: 12, day: 4)
        let expectedDue = expectedToday.atTime(hour: 23, minute: 59)
        let nowLocal = LocalDateTime(date: expectedToday, time: LocalTime(hour: 10, minute: 30))

        // 1. No pending task -> creates Today task (not Inbox)
        let createCs = try #require(
            HotWaterArrearsTodo.plan(
                tasks: [],
                balanceYuan: 3.50,
                nowMillis: nowMillis,
                timeZone: tz,
                idGenerator: { "hw-task-1" }
            )
        )
        #expect(createCs.changes.count == 1)
        guard case .add(after: .task(let created)) = createCs.changes[0] else {
            Issue.record("Expected .add(.task) change")
            return
        }
        #expect(created.id == "hw-task-1")
        #expect(created.due == expectedDue)
        #expect(created.dueHasTime == false)
        #expect(created.extra[HotWaterArrearsTodo.extraKindKey] == HotWaterArrearsTodo.extraKindArrears)
        #expect(created.extra[HotWaterArrearsTodo.extraBalanceKey] == "3.50")
        #expect(TaskLogic.bucketOf(task: created, due: created.due, now: nowLocal) == .TODAY)

        // 2. Pending task already scheduled on Today -> dedup (returns nil)
        #expect(
            HotWaterArrearsTodo.plan(
                tasks: [created],
                balanceYuan: 3.00,
                nowMillis: nowMillis + 60_000,
                timeZone: tz
            ) == nil
        )

        // 3. Pending task user-rescheduled to Tomorrow -> dedup & preserves schedule
        var tomorrowTask = created
        tomorrowTask.due = expectedToday.addingDays(1).atTime(hour: 23, minute: 59)
        #expect(
            HotWaterArrearsTodo.plan(
                tasks: [tomorrowTask],
                balanceYuan: 2.50,
                nowMillis: nowMillis + 120_000,
                timeZone: tz
            ) == nil
        )

        // 4. Existing active task stuck in Inbox (due == nil) -> reconciled in-place to Today
        let inboxTask = GokeTask(
            id: "legacy-inbox-hw",
            title: "热水余额不足，请及时充值",
            priority: 2,
            due: nil,
            dueHasTime: false,
            source: .MANUAL,
            extra: [
                HotWaterArrearsTodo.extraKindKey: HotWaterArrearsTodo.extraKindArrears,
                HotWaterArrearsTodo.extraBalanceKey: "4.00",
            ],
            updatedAt: nowMillis - 10_000
        )
        #expect(TaskLogic.bucketOf(task: inboxTask, due: inboxTask.due, now: nowLocal) == .INBOX)
        let reconcileCs = try #require(
            HotWaterArrearsTodo.plan(
                tasks: [inboxTask],
                balanceYuan: 4.00,
                nowMillis: nowMillis,
                timeZone: tz
            )
        )
        #expect(reconcileCs.changes.count == 1)
        guard case .modify(before: .task(let before), after: .task(let after)) = reconcileCs.changes[0] else {
            Issue.record("Expected .modify(.task) change")
            return
        }
        #expect(before.id == "legacy-inbox-hw")
        #expect(after.id == "legacy-inbox-hw")
        #expect(after.due == expectedDue)
        #expect(after.dueHasTime == false)
        #expect(TaskLogic.bucketOf(task: after, due: after.due, now: nowLocal) == .TODAY)

        // 5. Completed task -> creates a new Today task
        var doneTask = created
        doneTask.done = true
        doneTask.doneAt = nowMillis
        let recreateCs = try #require(
            HotWaterArrearsTodo.plan(
                tasks: [doneTask],
                balanceYuan: 1.80,
                nowMillis: nowMillis + 300_000,
                timeZone: tz,
                idGenerator: { "hw-task-2" }
            )
        )
        guard case .add(after: .task(let recreated)) = recreateCs.changes[0] else {
            Issue.record("Expected .add(.task) change after completion")
            return
        }
        #expect(recreated.id == "hw-task-2")
        #expect(recreated.due == expectedDue)
        #expect(recreated.dueHasTime == false)
    }

    @Test("HotWaterArrearsBackoff scales exponentially, caps in normal/Low Power Mode, and checks window boundaries")
    func arrearsBackoffScheduleAndBoundaries() {
        let minute: Int64 = 60 * 1000
        let hour: Int64 = 60 * minute

        // 1. Retryable error classification
        #expect(HotWaterArrearsBackoff.isRetryableFailure(.networkError))
        #expect(!HotWaterArrearsBackoff.isRetryableFailure(.authFailed))
        #expect(!HotWaterArrearsBackoff.isRetryableFailure(.notBound))
        #expect(!HotWaterArrearsBackoff.isRetryableFailure(.unsupported))
        #expect(!HotWaterArrearsBackoff.isRetryableFailure(.busy))

        // 2. Normal-mode exponential backoff: 15m -> 30m -> 1h -> 2h -> 4h -> 6h cap
        #expect(HotWaterArrearsBackoff.failureBackoffMillis(consecutiveFailures: -1) == 0)
        #expect(HotWaterArrearsBackoff.failureBackoffMillis(consecutiveFailures: 0) == 0)
        #expect(HotWaterArrearsBackoff.failureBackoffMillis(consecutiveFailures: 1) == 15 * minute)
        #expect(HotWaterArrearsBackoff.failureBackoffMillis(consecutiveFailures: 2) == 30 * minute)
        #expect(HotWaterArrearsBackoff.failureBackoffMillis(consecutiveFailures: 3) == 1 * hour)
        #expect(HotWaterArrearsBackoff.failureBackoffMillis(consecutiveFailures: 4) == 2 * hour)
        #expect(HotWaterArrearsBackoff.failureBackoffMillis(consecutiveFailures: 5) == 4 * hour)
        #expect(HotWaterArrearsBackoff.failureBackoffMillis(consecutiveFailures: 6) == 6 * hour)
        #expect(HotWaterArrearsBackoff.failureBackoffMillis(consecutiveFailures: 100) == 6 * hour)

        // 3. Low Power Mode exponential backoff: 15m -> 30m -> 1h -> 2h -> 4h -> 8h -> 12h cap
        #expect(HotWaterArrearsBackoff.failureBackoffMillis(consecutiveFailures: 0, isLowPowerMode: true) == 0)
        #expect(
            HotWaterArrearsBackoff.failureBackoffMillis(consecutiveFailures: 1, isLowPowerMode: true) == 15 * minute)
        #expect(HotWaterArrearsBackoff.failureBackoffMillis(consecutiveFailures: 5, isLowPowerMode: true) == 4 * hour)
        #expect(HotWaterArrearsBackoff.failureBackoffMillis(consecutiveFailures: 6, isLowPowerMode: true) == 8 * hour)
        #expect(HotWaterArrearsBackoff.failureBackoffMillis(consecutiveFailures: 7, isLowPowerMode: true) == 12 * hour)
        #expect(
            HotWaterArrearsBackoff.failureBackoffMillis(consecutiveFailures: 100, isLowPowerMode: true) == 12 * hour)

        // 4. isInFailureBackoff boundary conditions & manual bypass
        let t0: Int64 = 1_796_351_400_000
        let retryAfter = HotWaterArrearsBackoff.nextFailureRetryAtMillis(nowMillis: t0, consecutiveFailures: 1)
        #expect(retryAfter == t0 + 15 * minute)
        #expect(HotWaterArrearsBackoff.isInFailureBackoff(nowMillis: t0, retryAfterMillis: retryAfter))
        #expect(HotWaterArrearsBackoff.isInFailureBackoff(nowMillis: retryAfter - 1, retryAfterMillis: retryAfter))
        #expect(!HotWaterArrearsBackoff.isInFailureBackoff(nowMillis: retryAfter, retryAfterMillis: retryAfter))
        #expect(!HotWaterArrearsBackoff.isInFailureBackoff(nowMillis: retryAfter + 1, retryAfterMillis: retryAfter))
        #expect(!HotWaterArrearsBackoff.isInFailureBackoff(nowMillis: t0, retryAfterMillis: nil))
        #expect(!HotWaterArrearsBackoff.isInFailureBackoff(nowMillis: t0, retryAfterMillis: 0))
        #expect(!HotWaterArrearsBackoff.isInFailureBackoff(nowMillis: t0, retryAfterMillis: retryAfter, bypass: true))

        // 5. Non-retryable error suppresses automatic retries for the full polling interval
        let nonRetryableNormal = HotWaterArrearsBackoff.nextNonRetryableRetryAtMillis(
            nowMillis: t0,
            isLowPowerMode: false
        )
        #expect(nonRetryableNormal == t0 + 6 * hour)
        let nonRetryableLowPower = HotWaterArrearsBackoff.nextNonRetryableRetryAtMillis(
            nowMillis: t0,
            isLowPowerMode: true
        )
        #expect(nonRetryableLowPower == t0 + 12 * hour)
    }

    @Test("HotWaterArrearsBackoff foreground gate and background refresh delay respect backoff and reset")
    func arrearsBackoffForegroundGateAndBackgroundDelay() {
        let minute: Int64 = 60 * 1000
        let hour: Int64 = 60 * minute
        let t0: Int64 = 1_796_351_400_000
        let staleLastCheck = t0 - 8 * hour

        // Due when stale and no backoff
        #expect(
            HotWaterArrearsBackoff.shouldRunAutomaticCheck(
                nowMillis: t0,
                lastCheckAtMillis: staleLastCheck,
                retryAfterMillis: 0
            )
        )

        // Suppressed during active backoff even when lastCheckAt is stale (or 0)
        let retryAfter = HotWaterArrearsBackoff.nextFailureRetryAtMillis(nowMillis: t0, consecutiveFailures: 1)
        #expect(
            !HotWaterArrearsBackoff.shouldRunAutomaticCheck(
                nowMillis: t0 + 5 * minute,
                lastCheckAtMillis: staleLastCheck,
                retryAfterMillis: retryAfter
            )
        )
        #expect(
            !HotWaterArrearsBackoff.shouldRunAutomaticCheck(
                nowMillis: t0 + 5 * minute,
                lastCheckAtMillis: 0,
                retryAfterMillis: retryAfter
            )
        )

        // Resumes once backoff expires
        #expect(
            HotWaterArrearsBackoff.shouldRunAutomaticCheck(
                nowMillis: retryAfter,
                lastCheckAtMillis: staleLastCheck,
                retryAfterMillis: retryAfter
            )
        )

        // Still gated by normal 6h / 12h Low Power Mode interval after a recent success
        #expect(
            !HotWaterArrearsBackoff.shouldRunAutomaticCheck(
                nowMillis: t0 + 5 * hour,
                lastCheckAtMillis: t0,
                retryAfterMillis: 0,
                isLowPowerMode: false
            )
        )
        #expect(
            HotWaterArrearsBackoff.shouldRunAutomaticCheck(
                nowMillis: t0 + 6 * hour,
                lastCheckAtMillis: t0,
                retryAfterMillis: 0,
                isLowPowerMode: false
            )
        )
        #expect(
            !HotWaterArrearsBackoff.shouldRunAutomaticCheck(
                nowMillis: t0 + 6 * hour,
                lastCheckAtMillis: t0,
                retryAfterMillis: 0,
                isLowPowerMode: true
            )
        )
        #expect(
            HotWaterArrearsBackoff.shouldRunAutomaticCheck(
                nowMillis: t0 + 12 * hour,
                lastCheckAtMillis: t0,
                retryAfterMillis: 0,
                isLowPowerMode: true
            )
        )

        // Background refresh delay: healthy 6h / 12h LPM, extended on consecutive failures, bounded at cap
        #expect(
            HotWaterArrearsBackoff.nextBackgroundRefreshDelaySeconds(
                nowMillis: t0,
                consecutiveFailures: 0,
                retryAfterMillis: 0,
                isLowPowerMode: false
            ) == 6 * 3600
        )
        #expect(
            HotWaterArrearsBackoff.nextBackgroundRefreshDelaySeconds(
                nowMillis: t0,
                consecutiveFailures: 0,
                retryAfterMillis: 0,
                isLowPowerMode: true
            ) == 12 * 3600
        )
        #expect(
            HotWaterArrearsBackoff.nextBackgroundRefreshDelaySeconds(
                nowMillis: t0,
                consecutiveFailures: 1,
                retryAfterMillis: t0 + 15 * minute,
                isLowPowerMode: false
            ) == 6 * 3600 + 15 * 60
        )
        #expect(
            HotWaterArrearsBackoff.nextBackgroundRefreshDelaySeconds(
                nowMillis: t0,
                consecutiveFailures: 4,
                retryAfterMillis: t0 + 2 * hour,
                isLowPowerMode: false
            ) == 8 * 3600
        )
        #expect(
            HotWaterArrearsBackoff.nextBackgroundRefreshDelaySeconds(
                nowMillis: t0,
                consecutiveFailures: 6,
                retryAfterMillis: t0 + 6 * hour,
                isLowPowerMode: false
            ) == 12 * 3600
        )
        #expect(
            HotWaterArrearsBackoff.nextBackgroundRefreshDelaySeconds(
                nowMillis: t0,
                consecutiveFailures: 7,
                retryAfterMillis: t0 + 12 * hour,
                isLowPowerMode: true
            ) == 24 * 3600
        )
    }

    @Test("HotWaterOrderPage and HotWaterBillSummaryFormatter render honest partial vs exact counts")
    func billSummaryLabelsAndOrderPageBackwardCompat() throws {
        // Legacy JSON without totalCount decodes with totalCount == nil
        let legacyJSON = Data(
            #"{"orders":[{"orderId":"ORD-1","usePrice":"1.50","status":0,"createTime":"2026-12-20 21:00","payTime":""}],"totalAmount":5.50,"hasMore":true}"#
                .utf8
        )
        let decodedLegacy = try JSONDecoder().decode(HotWaterOrderPage.self, from: legacyJSON)
        #expect(decodedLegacy.orders.count == 1)
        #expect(decodedLegacy.totalAmount == 5.50)
        #expect(decodedLegacy.hasMore == true)
        #expect(decodedLegacy.totalCount == nil)

        // When hasMore == true and totalCount == nil, label qualifies partial count with N+
        #expect(
            HotWaterBillSummaryFormatter.countLabel(loadedCount: 2, totalCount: nil, hasMore: true)
                == "已加载 2+ 笔"
        )
        // When totalCount is present, show exact total count even if hasMore == true
        #expect(
            HotWaterBillSummaryFormatter.countLabel(loadedCount: 2, totalCount: 12, hasMore: true)
                == "未结算共 12 笔"
        )
        // When hasMore == false and totalCount == nil, show exact loaded count
        #expect(
            HotWaterBillSummaryFormatter.countLabel(loadedCount: 3, totalCount: nil, hasMore: false)
                == "未结算共 3 笔"
        )
        // Fallback total amount sums order prices when totalAmount is nil
        let orders = [
            HotWaterOrder(orderId: "O1", usePrice: "1.50", status: 0, createTime: "", payTime: ""),
            HotWaterOrder(orderId: "O2", usePrice: "2.25", status: 0, createTime: "", payTime: ""),
        ]
        #expect(abs(HotWaterBillSummaryFormatter.resolvedTotalAmount(orders: orders, totalAmount: nil) - 3.75) < 0.001)
        #expect(
            abs(HotWaterBillSummaryFormatter.resolvedTotalAmount(orders: orders, totalAmount: 9.90) - 9.90) < 0.001
        )
    }

    @Test("HotWaterBillPageState routes failed refresh retries to page 1 and separates loading indicators")
    func billPageStateRetryRoutingAndLoadingSeparation() {
        let page1 = HotWaterOrderPage(
            orders: [
                HotWaterOrder(orderId: "O1", usePrice: "1.50", status: 0, createTime: "2026-12-20 21:00", payTime: ""),
                HotWaterOrder(orderId: "O2", usePrice: "2.20", status: 0, createTime: "2026-12-21 21:00", payTime: ""),
            ],
            totalAmount: 5.50,
            hasMore: true,
            totalCount: nil
        )
        let page2 = HotWaterOrderPage(
            orders: [
                HotWaterOrder(orderId: "O2", usePrice: "2.20", status: 0, createTime: "2026-12-21 21:00", payTime: ""),
                HotWaterOrder(orderId: "O3", usePrice: "1.80", status: 0, createTime: "2026-12-22 21:00", payTime: ""),
            ],
            totalAmount: nil,
            hasMore: false,
            totalCount: 3
        )

        var state = HotWaterBillPageState()
        // Initial load sets initialLoading only
        state.beginLoad(pageIndex: 1, append: false, isPullToRefresh: false)
        #expect(state.initialLoading == true)
        #expect(state.refreshing == false)
        #expect(state.loadingMore == false)
        #expect(state.isBusy == true)

        state.applySuccess(page: page1, pageIndex: 1, append: false)
        #expect(state.loaded == true)
        #expect(state.isBusy == false)
        #expect(state.hasMore == true)
        #expect(state.failedRequest == nil)

        // Pull-to-refresh sets refreshing only (not loadingMore)
        state.beginLoad(pageIndex: 1, append: false, isPullToRefresh: true)
        #expect(state.refreshing == true)
        #expect(state.loadingMore == false)
        #expect(state.initialLoading == false)

        // Failed pull-to-refresh while hasMore == true MUST record pageIndex: 1, append: false
        state.applyFailure(code: .networkError, pageIndex: 1, append: false)
        #expect(state.isBusy == false)
        #expect(state.hasMore == true)
        #expect(state.error == .networkError)
        #expect(state.failedRequest == HotWaterBillRequest(pageIndex: 1, append: false))
        #expect(state.retryTarget == HotWaterBillRequest(pageIndex: 1, append: false))

        // Retrying page 1 clears failedRequest on success
        state.beginLoad(pageIndex: state.retryTarget.pageIndex, append: state.retryTarget.append)
        state.applySuccess(page: page1, pageIndex: 1, append: false)
        #expect(state.error == nil)
        #expect(state.failedRequest == nil)

        // Load-more sets loadingMore only (not refreshing)
        state.beginLoad(pageIndex: 2, append: true, isPullToRefresh: false)
        #expect(state.loadingMore == true)
        #expect(state.refreshing == false)
        #expect(state.initialLoading == false)

        // Failed load-more records pageIndex: 2, append: true
        state.applyFailure(code: .networkError, pageIndex: 2, append: true)
        #expect(state.retryTarget == HotWaterBillRequest(pageIndex: 2, append: true))

        // Retrying page 2 deduplicates orders and preserves totalAmount when page 2 omits it
        state.beginLoad(pageIndex: 2, append: true)
        state.applySuccess(page: page2, pageIndex: 2, append: true)
        #expect(state.orders.map(\.orderId) == ["O1", "O2", "O3"])
        #expect(state.totalAmount == 5.50)
        #expect(state.totalCount == 3)
        #expect(state.hasMore == false)
        #expect(state.failedRequest == nil)
    }

    @Test("HotWaterBillCacheSnapshot hydrates offline state and tolerates partial or corrupt JSON")
    func billCacheSnapshotHydrationAndOfflineFallback() throws {
        let page1 = HotWaterOrderPage(
            orders: [
                HotWaterOrder(orderId: "C1", usePrice: "1.20", status: 0, createTime: "2026-12-20 20:00", payTime: "")
            ],
            totalAmount: 4.80,
            hasMore: true,
            totalCount: nil
        )
        let snapshot = HotWaterBillCacheSnapshot(page: page1, cachedAtMs: 1_700_000_000_000)
        let encoded = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(HotWaterBillCacheSnapshot.self, from: encoded)
        #expect(decoded == snapshot)

        // Corrupt JSON fails cleanly (returns nil via try?)
        let corrupt = try? JSONDecoder().decode(HotWaterBillCacheSnapshot.self, from: Data("{bad".utf8))
        #expect(corrupt == nil)

        // Hydrating from cached page 1 displays orders immediately while still triggering initial network fetch
        var state = HotWaterBillPageState.hydrated(from: decoded)
        #expect(state.loaded == true)
        #expect(state.attemptedInitialFetch == false)
        #expect(state.orders.map(\.orderId) == ["C1"])
        #expect(state.hasMore == true)

        // Offline initial fetch failure preserves cached orders and routes retry to page 1
        state.beginLoad(pageIndex: 1, append: false)
        #expect(state.initialLoading == false)
        state.applyFailure(code: .networkError, pageIndex: 1, append: false)
        #expect(state.orders.map(\.orderId) == ["C1"])
        #expect(state.error == .networkError)
        #expect(state.retryTarget == HotWaterBillRequest(pageIndex: 1, append: false))

        // Nil cache snapshot hydrates cleanly to empty state (e.g. after unbind clear)
        let emptyState = HotWaterBillPageState.hydrated(from: nil)
        #expect(emptyState.loaded == false)
        #expect(emptyState.orders.isEmpty)
    }
}
