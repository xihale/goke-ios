import Foundation
import GokeCore
import GokeCoreModel
import XCTest

final class EisenhowerMatrixTests: XCTestCase {
    private let now = LocalDateTime(
        date: LocalDate(year: 2026, month: 4, day: 15),
        time: LocalTime(hour: 10, minute: 0, second: 0)
    )
    private let nowMillis: Int64 = 1_776_247_200_000

    func testQuadrantClassificationByImportanceAndUrgency() {
        let q1Overdue = GokeTask(
            id: "q1-overdue",
            title: "逾期高优",
            priority: 3,
            due: LocalDateTime(date: LocalDate(year: 2026, month: 4, day: 14), time: .endOfDay),
            important: true
        )
        let q1TomorrowPriority2 = GokeTask(
            id: "q1-tomorrow",
            title: "明天中优",
            priority: 2,
            due: LocalDateTime(date: LocalDate(year: 2026, month: 4, day: 16), time: .endOfDay)
        )
        let q2LaterImportant = GokeTask(
            id: "q2-later",
            title: "下周重要",
            priority: 1,
            due: LocalDateTime(date: LocalDate(year: 2026, month: 4, day: 20), time: .endOfDay),
            important: true
        )
        let q2Exam = GokeTask(
            id: "q2-exam",
            title: "期末考试",
            priority: 0,
            due: LocalDateTime(date: LocalDate(year: 2026, month: 5, day: 1), time: .endOfDay),
            extra: ["kind": EventKind.EXAM.rawValue]
        )
        let q3Today = GokeTask(
            id: "q3-today",
            title: "今日杂事",
            priority: 1,
            due: LocalDateTime(date: LocalDate(year: 2026, month: 4, day: 15), time: .endOfDay)
        )
        let q3StartDate = GokeTask(
            id: "q3-start",
            title: "今日开始",
            priority: 0,
            startDate: LocalDate(year: 2026, month: 4, day: 15)
        )
        let q4Inbox = GokeTask(
            id: "q4-inbox",
            title: "以后再看",
            priority: 0
        )

        XCTAssertEqual(TaskLogic.quadrantOf(task: q1Overdue, due: q1Overdue.due, now: now), .Q1)
        XCTAssertEqual(TaskLogic.quadrantOf(task: q1TomorrowPriority2, due: q1TomorrowPriority2.due, now: now), .Q1)
        XCTAssertEqual(TaskLogic.quadrantOf(task: q2LaterImportant, due: q2LaterImportant.due, now: now), .Q2)
        XCTAssertEqual(TaskLogic.quadrantOf(task: q2Exam, due: q2Exam.due, now: now), .Q2)
        XCTAssertEqual(TaskLogic.quadrantOf(task: q3Today, due: q3Today.due, now: now), .Q3)
        XCTAssertEqual(TaskLogic.quadrantOf(task: q3StartDate, due: q3StartDate.due, now: now), .Q3)
        XCTAssertEqual(TaskLogic.quadrantOf(task: q4Inbox, due: q4Inbox.due, now: now), .Q4)
    }

    func testEisenhowerMatrixExcludesDoneDroppedDeletedAndSubtasks() {
        let openTask = GokeTask(
            id: "open-1",
            title: "进行中",
            priority: 3,
            due: LocalDateTime(date: now.date, time: .endOfDay)
        )
        let doneTask = GokeTask(
            id: "done-1",
            title: "已完成",
            priority: 3,
            due: LocalDateTime(date: now.date, time: .endOfDay),
            done: true
        )
        let droppedTask = GokeTask(
            id: "drop-1",
            title: "不做了",
            priority: 3,
            due: LocalDateTime(date: now.date, time: .endOfDay),
            dropped: true
        )
        let deletedTask = GokeTask(
            id: "del-1",
            title: "已删除",
            priority: 3,
            due: LocalDateTime(date: now.date, time: .endOfDay),
            deletedAt: nowMillis
        )
        let subtask = GokeTask(
            id: "sub-1",
            title: "子任务",
            priority: 3,
            due: LocalDateTime(date: now.date, time: .endOfDay),
            parentId: "open-1"
        )

        let sections = TaskLogic.eisenhowerMatrix(
            [openTask, doneTask, droppedTask, deletedTask, subtask],
            now: now
        )
        XCTAssertEqual(sections.map(\.quadrant), [.Q1, .Q2, .Q3, .Q4])
        XCTAssertEqual(sections[0].tasks.map(\.id), ["open-1"])
        XCTAssertTrue(sections[1].tasks.isEmpty)
        XCTAssertTrue(sections[2].tasks.isEmpty)
        XCTAssertTrue(sections[3].tasks.isEmpty)
    }

    func testMovedToQuadrantCoversAllSixteenTransitions() {
        let seeds: [MatrixQuadrant: GokeTask] = [
            .Q1: GokeTask(
                id: "seed-q1",
                title: "Q1",
                priority: 3,
                due: LocalDateTime(date: now.date, time: .endOfDay),
                important: true
            ),
            .Q2: GokeTask(
                id: "seed-q2",
                title: "Q2",
                priority: 2,
                due: LocalDateTime(date: now.date.addingDays(5), time: .endOfDay),
                important: true
            ),
            .Q3: GokeTask(
                id: "seed-q3",
                title: "Q3",
                priority: 1,
                due: LocalDateTime(date: now.date, time: .endOfDay),
                important: false
            ),
            .Q4: GokeTask(
                id: "seed-q4",
                title: "Q4",
                priority: 0,
                important: false
            ),
        ]

        for source in MatrixQuadrant.allCases {
            guard let task = seeds[source] else { continue }
            XCTAssertEqual(TaskLogic.quadrantOf(task: task, due: task.due, now: now), source)
            for target in MatrixQuadrant.allCases {
                let moved = TaskLogic.movedToQuadrant(
                    task,
                    to: target,
                    now: now,
                    nowMillis: nowMillis
                )
                XCTAssertEqual(
                    TaskLogic.quadrantOf(task: moved, due: moved.due, now: now),
                    target,
                    "Expected \(source) -> \(target)"
                )
            }
        }
    }

    func testMovedToQuadrantPreservesExamMarker() {
        let examTask = GokeTask(
            id: "exam-1",
            title: "高等数学期末考试",
            priority: 2,
            due: LocalDateTime(date: now.date.addingDays(10), time: LocalTime(hour: 9, minute: 0, second: 0)),
            dueHasTime: true,
            extra: ["kind": EventKind.EXAM.rawValue],
            important: true
        )

        let movedToQ3 = TaskLogic.movedToQuadrant(examTask, to: .Q3, now: now, nowMillis: nowMillis)
        XCTAssertEqual(movedToQ3.extra["kind"], EventKind.EXAM.rawValue)
        XCTAssertTrue(movedToQ3.isExam)
        XCTAssertTrue(TaskLogic.isMatrixImportant(movedToQ3))
        XCTAssertTrue(TaskLogic.isMatrixUrgent(movedToQ3, due: movedToQ3.due, now: now))

        let movedToQ4 = TaskLogic.movedToQuadrant(examTask, to: .Q4, now: now, nowMillis: nowMillis)
        XCTAssertEqual(movedToQ4.extra["kind"], EventKind.EXAM.rawValue)
        XCTAssertTrue(movedToQ4.isExam)
    }
}
