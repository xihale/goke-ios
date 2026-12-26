import Foundation
import GokeCore
import GokeCoreModel
import XCTest

final class FocusLogicTests: XCTestCase {
    func testWallClockPauseResumeAndBackgroundElapsed() {
        let t0: Int64 = 1_700_000_000_000
        var timer = FocusTimerState(
            taskId: "task-1",
            courseId: "course-1",
            mode: .POMODORO,
            workMinutes: 25,
            breakMinutes: 5,
            startedAtMs: t0
        )

        // 10 minutes elapsed
        XCTAssertEqual(timer.elapsedMs(nowMs: t0 + 10 * 60_000), 10 * 60_000)
        XCTAssertEqual(timer.remainingMs(nowMs: t0 + 10 * 60_000), 15 * 60_000)

        // Pause at +10m, stay paused for 20m, resume at +30m
        timer = timer.paused(at: t0 + 10 * 60_000)
        XCTAssertEqual(timer.elapsedMs(nowMs: t0 + 25 * 60_000), 10 * 60_000)
        timer = timer.resumed(at: t0 + 30 * 60_000)

        // 15 more minutes -> finished (total 25m work)
        XCTAssertTrue(timer.isFinished(nowMs: t0 + 45 * 60_000))
        XCTAssertEqual(timer.focusedMinutes(nowMs: t0 + 45 * 60_000), 25)
    }

    func testShortSessionUnderOneMinuteIsDiscardedOrCancelled() {
        let t0: Int64 = 1_700_000_000_000
        let timer = FocusTimerState(taskId: "task-1", mode: .STOPWATCH, startedAtMs: t0)
        XCTAssertNil(timer.toFocusSession(nowMs: t0 + 45_000, includeCancelled: false))

        let cancelled = timer.toFocusSession(nowMs: t0 + 45_000, includeCancelled: true)
        XCTAssertEqual(cancelled?.status, .CANCELLED)
        XCTAssertEqual(cancelled?.focusedMinutes, 0)
    }

    func testRecordCodableRoundTripAndSnapshotAnalytics() throws {
        let t0: Int64 = 1_700_000_000_000
        let session = FocusSession(
            id: "fs-1",
            taskId: "task-1",
            courseId: "course-1",
            mode: .POMODORO,
            startedAt: t0,
            endedAt: t0 + 25 * 60_000,
            focusedMinutes: 25,
            status: .COMPLETED,
            updatedAt: t0 + 25 * 60_000
        )
        let record = Record.focusSession(session)
        let data = try MintJSON.makeEncoder().encode(record)
        let decoded = try MintJSON.makeDecoder().decode(Record.self, from: data)
        XCTAssertEqual(decoded, record)
        XCTAssertEqual(decoded.discriminator, "focusSession")
        XCTAssertEqual(decoded.syncKind, "FocusSession")

        let task = GokeTask(id: "task-1", title: "算法作业", estimateMinutes: 60, courseId: "course-1")
        let cancelled = FocusSession(
            id: "fs-2",
            taskId: "task-1",
            mode: .STOPWATCH,
            startedAt: t0,
            endedAt: t0 + 10_000,
            focusedMinutes: 0,
            status: .CANCELLED
        )
        let snap = AppSnapshot(tasks: [task], focusSessions: [session, cancelled])
        let today = LocalDateTime.fromDate(Date(timeIntervalSince1970: Double(t0) / 1000.0)).date
        let summary = FocusAnalytics.summarize(snapshot: snap, today: today)
        XCTAssertEqual(summary.totalMinutes, 25)
        XCTAssertEqual(summary.totalSessions, 1)
        XCTAssertEqual(summary.taskStats.first?.estimateMinutes, 60)
    }
}
