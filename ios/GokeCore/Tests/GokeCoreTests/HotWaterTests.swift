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
}
