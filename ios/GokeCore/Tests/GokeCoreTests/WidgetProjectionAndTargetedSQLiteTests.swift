import Foundation
import Testing
@testable import GokeCore

#if canImport(SQLite3)
    import SQLite3
#else
    import CSQLite
#endif

@Suite("Windowed Widget Projection & Targeted SQLite Intent Path")
struct WidgetProjectionAndTargetedSQLiteTests {

    private let utc = TimeZone(secondsFromGMT: 0)!

    private func makeDate(year: Int, month: Int, day: Int, hour: Int = 10, minute: Int = 0) -> Date {
        LocalDateTime(
            date: LocalDate(year: year, month: month, day: day),
            time: LocalTime(hour: hour, minute: minute)
        ).toDate(in: utc)
    }

    private func tempDBPath() -> String {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-widget-sqlite-tests-\(UUID().uuidString)", isDirectory: true)
        return dir.appendingPathComponent("goke.db").path
    }

    /// Builds a rich multi-semester dataset (current semester + historical semesters, courses,
    /// exceptions, events, recurring events, open/completed/block/parcel/subtask tasks, tombstones, lists).
    private func buildSyntheticMultiSemesterSnapshot(
        referenceDate: LocalDate,
        historicalSemesters: Int = 9,
        coursesPerSemester: Int = 12,
        historicalEventsCount: Int = 500,
        completedTasksCount: Int = 1200
    ) -> AppSnapshot {
        let activeWeek1 = referenceDate.startOfWeekMonday.addingWeeks(-5)
        let activeSem = Semester(
            id: "sem-active",
            name: "2026 秋季学期",
            week1Monday: activeWeek1,
            totalWeeks: 20,
            periods: GdutPeriods.default,
            isCurrent: true,
            updatedAt: 1000
        )

        var semesters: [Semester] = [activeSem]
        var courses: [Course] = []
        var exceptions: [CourseException] = []

        // Active semester courses
        for i in 0..<coursesPerSemester {
            let cid = "c-active-\(i)"
            courses.append(
                Course(
                    id: cid,
                    semesterId: activeSem.id,
                    name: "当前课程 \(i)",
                    teacher: "老师 \(i)",
                    room: "教2-\(100 + i)",
                    dayOfWeek: (i % 5) + 1,
                    startPeriod: (i % 4) * 2 + 1,
                    endPeriod: (i % 4) * 2 + 2,
                    weeks: WeekSets.all(16),
                    colorIndex: i % 6,
                    updatedAt: 1000
                )
            )
            if i < 3 {
                exceptions.append(
                    CourseException(
                        id: "ex-active-\(i)",
                        courseId: cid,
                        week: 6,
                        type: .RESCHEDULE,
                        newWeek: 6,
                        newDayOfWeek: ((i + 1) % 5) + 1,
                        newStartPeriod: 7,
                        newEndPeriod: 8,
                        newRoom: "实验楼 \(200 + i)",
                        updatedAt: 1000
                    )
                )
            }
        }
        // Soft-deleted course in active semester
        courses.append(
            Course(
                id: "c-active-deleted",
                semesterId: activeSem.id,
                name: "已删除课程",
                dayOfWeek: 1,
                startPeriod: 9,
                endPeriod: 10,
                weeks: WeekSets.all(16),
                updatedAt: 1000,
                deletedAt: 2000
            )
        )

        // Historical semesters (e.g. 5 years of history)
        for s in 0..<historicalSemesters {
            let semId = "sem-hist-\(s)"
            semesters.append(
                Semester(
                    id: semId,
                    name: "历史学期 \(s)",
                    week1Monday: activeWeek1.addingWeeks(-(s + 1) * 26),
                    totalWeeks: 20,
                    periods: GdutPeriods.default,
                    isCurrent: false,
                    updatedAt: 500
                )
            )
            for i in 0..<coursesPerSemester {
                let cid = "c-hist-\(s)-\(i)"
                courses.append(
                    Course(
                        id: cid,
                        semesterId: semId,
                        name: "历史课程 \(s)-\(i)",
                        teacher: "旧老师 \(i)",
                        room: "教1-\(100 + i)",
                        dayOfWeek: (i % 5) + 1,
                        startPeriod: (i % 4) * 2 + 1,
                        endPeriod: (i % 4) * 2 + 2,
                        weeks: WeekSets.all(16),
                        colorIndex: i % 6,
                        updatedAt: 500
                    )
                )
                if i == 0 {
                    exceptions.append(
                        CourseException(
                            id: "ex-hist-\(s)",
                            courseId: cid,
                            week: 4,
                            type: .CANCEL,
                            updatedAt: 500
                        )
                    )
                }
            }
        }

        // Events: active window, active recurring, expired non-recurring, expired recurring, far future, soft-deleted
        var events: [Event] = [
            Event(
                id: "ev-today",
                title: "组会",
                start: referenceDate.atTime(hour: 15, minute: 0),
                end: referenceDate.atTime(hour: 16, minute: 30),
                updatedAt: 1000
            ),
            Event(
                id: "ev-window-plus10",
                title: "期中答辩",
                start: referenceDate.addingDays(10).atTime(hour: 9, minute: 0),
                end: referenceDate.addingDays(10).atTime(hour: 11, minute: 0),
                updatedAt: 1000
            ),
            Event(
                id: "ev-recurring-active",
                title: "每周例会",
                start: referenceDate.addingDays(-60).atTime(hour: 19, minute: 0),
                end: referenceDate.addingDays(-60).atTime(hour: 20, minute: 0),
                recurrence: Recurrence(freq: .WEEKLY, interval: 1),
                updatedAt: 1000
            ),
            Event(
                id: "ev-recurring-expired",
                title: "去年社团例会",
                start: referenceDate.addingDays(-400).atTime(hour: 19, minute: 0),
                end: referenceDate.addingDays(-400).atTime(hour: 20, minute: 0),
                recurrence: Recurrence(freq: .WEEKLY, interval: 1, until: referenceDate.addingDays(-30)),
                updatedAt: 500
            ),
            Event(
                id: "ev-far-future",
                title: "明年毕业典礼",
                start: referenceDate.addingDays(90).atTime(hour: 9, minute: 0),
                end: referenceDate.addingDays(90).atTime(hour: 11, minute: 0),
                updatedAt: 1000
            ),
            Event(
                id: "ev-deleted",
                title: "已删除日程",
                start: referenceDate.atTime(hour: 12, minute: 0),
                end: referenceDate.atTime(hour: 13, minute: 0),
                updatedAt: 1000,
                deletedAt: 2000
            ),
        ]
        for i in 0..<historicalEventsCount {
            let pastDay = referenceDate.addingDays(-(30 + i))
            events.append(
                Event(
                    id: "ev-hist-\(i)",
                    title: "历史日程 \(i)",
                    start: pastDay.atTime(hour: 14, minute: 0),
                    end: pastDay.atTime(hour: 15, minute: 0),
                    updatedAt: 500
                )
            )
        }

        // Lists
        var lists: [TaskList] = (0..<6).map { i in
            TaskList(id: "list-\(i)", name: "清单 \(i)", colorIndex: i % 6, updatedAt: 1000)
        }
        lists.append(TaskList(id: "list-deleted", name: "已删除清单", colorIndex: 0, updatedAt: 1000, deletedAt: 2000))

        // Tasks: open non-parcel, open recurring, open course-linked, completed timed block in window,
        // completed timed block outside window, completed non-block (historical), parcel task, subtask, deleted task
        var tasks: [GokeTask] = [
            GokeTask(
                id: "t-open-today",
                title: "完成高数作业",
                listId: "list-0",
                priority: 2,
                due: referenceDate.atTime(hour: 22, minute: 0),
                dueHasTime: true,
                courseId: "c-active-0",
                updatedAt: 1000
            ),
            GokeTask(
                id: "t-open-overdue",
                title: "补交实验报告",
                listId: "list-1",
                priority: 3,
                due: referenceDate.addingDays(-2).atTime(hour: 23, minute: 59),
                dueHasTime: false,
                updatedAt: 1000
            ),
            GokeTask(
                id: "t-open-inbox",
                title: "整理复习笔记",
                priority: 1,
                updatedAt: 1000
            ),
            GokeTask(
                id: "t-open-due-before-class",
                title: "预习下一章",
                priority: 1,
                courseId: "c-active-1",
                dueBeforeNextClass: true,
                updatedAt: 1000
            ),
            GokeTask(
                id: "t-open-block-today",
                title: "下午自习块",
                listId: "list-2",
                blockStart: referenceDate.atTime(hour: 14, minute: 0),
                blockMinutes: 90,
                updatedAt: 1000
            ),
            GokeTask(
                id: "t-done-block-in-window",
                title: "已完成本周专注块",
                listId: "list-2",
                done: true,
                doneAt: 1500,
                blockStart: referenceDate.addingDays(-1).atTime(hour: 10, minute: 0),
                blockMinutes: 60,
                updatedAt: 1500
            ),
            GokeTask(
                id: "t-done-block-expired",
                title: "已完成历史专注块",
                done: true,
                doneAt: 500,
                blockStart: referenceDate.addingDays(-45).atTime(hour: 10, minute: 0),
                blockMinutes: 60,
                updatedAt: 500
            ),
            GokeTask(
                id: "t-open-parcel",
                title: "菜鸟驿站取件",
                due: referenceDate.atTime(hour: 20, minute: 0),
                source: .PARCEL,
                extra: ["code": "12-3-4567"],
                updatedAt: 1000
            ),
            GokeTask(
                id: "t-subtask-open",
                title: "子任务步骤1",
                parentId: "t-open-today",
                updatedAt: 1000
            ),
            GokeTask(
                id: "t-deleted-open",
                title: "已删除待办",
                updatedAt: 1000,
                deletedAt: 2000
            ),
        ]

        for i in 0..<completedTasksCount {
            tasks.append(
                GokeTask(
                    id: "t-done-hist-\(i)",
                    title: "历史已完成待办 \(i)",
                    note: "包含一些历史备注信息以模拟真实负载 \(i)",
                    listId: "list-\(i % 6)",
                    due: referenceDate.addingDays(-(20 + (i % 1500))).atTime(hour: 23, minute: 59),
                    done: true,
                    doneAt: Int64(500 + i),
                    updatedAt: Int64(500 + i)
                )
            )
        }

        return AppSnapshot(
            semesters: semesters,
            courses: courses,
            exceptions: exceptions,
            events: events,
            tasks: tasks,
            lists: lists
        )
    }

    @Test("AppSnapshot.widgetProjected retains only active semester, ±14-day window, and open non-parcel tasks")
    func widgetProjectedFiltering() {
        let today = LocalDate(year: 2026, month: 10, day: 14)  // Wednesday
        let nowDate = makeDate(year: 2026, month: 10, day: 14, hour: 10, minute: 0)
        let full = buildSyntheticMultiSemesterSnapshot(
            referenceDate: today,
            historicalSemesters: 4,
            coursesPerSemester: 6,
            historicalEventsCount: 50,
            completedTasksCount: 100
        )

        let projected = full.widgetProjected(now: nowDate, timeZone: utc)

        // Semesters: only active semester
        #expect(projected.semesters.map(\.id) == ["sem-active"])

        // Courses: only live courses of active semester
        #expect(projected.courses.count == 6)
        #expect(projected.courses.allSatisfy { $0.semesterId == "sem-active" && $0.deletedAt == nil })

        // Exceptions: only live exceptions of active courses
        #expect(projected.exceptions.count == 3)
        #expect(projected.exceptions.allSatisfy { $0.id.hasPrefix("ex-active-") })

        // Events: only live events overlapping ±14 days or active recurring
        let eventIds = Set(projected.events.map(\.id))
        #expect(eventIds == ["ev-today", "ev-window-plus10", "ev-recurring-active"])

        // Tasks: live top-level open non-parcel tasks + live non-parcel timed blocks in ±14 days
        let taskIds = Set(projected.tasks.map(\.id))
        #expect(taskIds.contains("t-open-today"))
        #expect(taskIds.contains("t-open-overdue"))
        #expect(taskIds.contains("t-open-inbox"))
        #expect(taskIds.contains("t-open-due-before-class"))
        #expect(taskIds.contains("t-open-block-today"))
        #expect(taskIds.contains("t-done-block-in-window"))
        #expect(!taskIds.contains("t-done-block-expired"))
        #expect(!taskIds.contains("t-open-parcel"))
        #expect(!taskIds.contains("t-subtask-open"))
        #expect(!taskIds.contains("t-deleted-open"))
        #expect(!taskIds.contains("t-done-hist-0"))

        // Lists: only live lists
        #expect(projected.lists.count == 6)
        #expect(!projected.lists.contains { $0.id == "list-deleted" })
    }

    @Test(
        "All 5 widget scopes produce identical outputs from windowed snapshot and full snapshot across dates in window")
    func allFiveWidgetScopesEquivalent() {
        let today = LocalDate(year: 2026, month: 10, day: 14)  // Wednesday
        let nowDate = makeDate(year: 2026, month: 10, day: 14, hour: 10, minute: 0)
        // Build dataset without open parcel on timetable day (parcels are excluded by Requirement 2)
        var full = buildSyntheticMultiSemesterSnapshot(
            referenceDate: today,
            historicalSemesters: 4,
            coursesPerSemester: 8,
            historicalEventsCount: 100,
            completedTasksCount: 200
        )
        full.tasks.removeAll { $0.source == .PARCEL }
        let liveFull = full.live()
        let projected = full.widgetProjected(now: nowDate, timeZone: utc)

        let testDates: [LocalDateTime] = [
            today.atTime(hour: 8, minute: 30),
            today.atTime(hour: 14, minute: 15),
            today.addingDays(2).atTime(hour: 9, minute: 0),
            today.addingDays(-2).atTime(hour: 16, minute: 0),
        ]

        for localNow in testDates {
            let day = localNow.date

            // 1. nextUp scope
            let fullNextUp = NextUps.find(snapshot: liveFull, now: localNow, horizonDays: 7)
            let projNextUp = NextUps.find(snapshot: projected, now: localNow, horizonDays: 7)
            #expect(fullNextUp == projNextUp)

            // 2. todayAgenda scope
            let fullAgenda = AgendaEngine.forDay(
                snapshot: liveFull,
                date: day,
                defaultBlockMinutes: 60,
                includeDoneTasks: false
            )
            let projAgenda = AgendaEngine.forDay(
                snapshot: projected,
                date: day,
                defaultBlockMinutes: 60,
                includeDoneTasks: false
            )
            #expect(fullAgenda == projAgenda)

            // 3. checklistTasks scope
            let fullTodayTasks = TaskLogic.filter(
                liveFull.tasks,
                smartList: .TODAY,
                semester: liveFull.currentSemester,
                courses: liveFull.courses,
                exceptions: liveFull.exceptions,
                now: localNow
            ).filter { !$0.done && $0.source != .PARCEL }
            let projTodayTasks = TaskLogic.filter(
                projected.tasks,
                smartList: .TODAY,
                semester: projected.currentSemester,
                courses: projected.courses,
                exceptions: projected.exceptions,
                now: localNow
            ).filter { !$0.done && $0.source != .PARCEL }
            #expect(fullTodayTasks == projTodayTasks)

            let fullAllTasks = TaskLogic.filter(
                liveFull.tasks,
                smartList: .ALL,
                semester: liveFull.currentSemester,
                courses: liveFull.courses,
                exceptions: liveFull.exceptions,
                now: localNow
            ).filter { !$0.done && $0.source != .PARCEL }
            let projAllTasks = TaskLogic.filter(
                projected.tasks,
                smartList: .ALL,
                semester: projected.currentSemester,
                courses: projected.courses,
                exceptions: projected.exceptions,
                now: localNow
            ).filter { !$0.done && $0.source != .PARCEL }
            #expect(fullAllTasks == projAllTasks)

            // 4. weekLayout scope
            let semCal = SemesterCalendar(semester: liveFull.currentSemester!)
            let weekNum = semCal.currentWeek(today: day)
            let fullWeek = TimetableLayout.buildWeek(
                snapshot: liveFull,
                semester: liveFull.currentSemester,
                week: weekNum,
                defaultBlockMinutes: 60,
                includeTimedEvents: true
            )
            let projWeek = TimetableLayout.buildWeek(
                snapshot: projected,
                semester: projected.currentSemester,
                week: weekNum,
                defaultBlockMinutes: 60,
                includeTimedEvents: true
            )
            #expect(fullWeek == projWeek)

            // 5. intraDayTicks + Live Activity state machine
            let fullLiveState = LiveClassStateMachine.resolve(snapshot: liveFull, now: localNow)
            let projLiveState = LiveClassStateMachine.resolve(snapshot: projected, now: localNow)
            #expect(fullLiveState == projLiveState)
        }
    }

    @Test("SQLiteStore creates idx_records_kind_deleted index and uses indexed plans for targeted queries")
    func sqliteIndexAndQueryPlans() async throws {
        let path = tempDBPath()
        defer { try? FileManager.default.removeItem(at: URL(fileURLWithPath: path).deletingLastPathComponent()) }

        let store = try SQLiteStore(path: path, deferOpen: false, lowMemory: true)
        let task = GokeTask(id: "t-idx-1", title: "Indexed Task", updatedAt: 1000)
        try await store.write(upserts: [.task(task)])

        // Inspect sqlite_master and EXPLAIN QUERY PLAN directly
        var db: OpaquePointer?
        #expect(sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { if let db { sqlite3_close(db) } }

        func queryStrings(_ sql: String) -> [String] {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
            defer { sqlite3_finalize(stmt) }
            var rows: [String] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let colCount = sqlite3_column_count(stmt)
                let lastCol = colCount - 1
                if let ptr = sqlite3_column_text(stmt, lastCol) {
                    rows.append(String(cString: ptr))
                }
            }
            return rows
        }

        let indexes = queryStrings("SELECT name FROM sqlite_master WHERE type='index' AND tbl_name='records';")
        #expect(indexes.contains("idx_records_kind_deleted"))

        let pkPlan = queryStrings(
            "EXPLAIN QUERY PLAN SELECT kind, json FROM records WHERE id = 't-idx-1' AND deleted_at IS NULL LIMIT 1;")
        #expect(pkPlan.contains { $0.contains("SEARCH records USING INDEX") })
        #expect(!pkPlan.contains { $0.contains("SCAN records") })

        let kindPlan = queryStrings(
            "EXPLAIN QUERY PLAN SELECT kind, json FROM records WHERE kind IN ('Task', 'task') AND deleted_at IS NULL;")
        #expect(kindPlan.contains { $0.contains("idx_records_kind_deleted") })
        #expect(!kindPlan.contains { $0.contains("SCAN records") })
    }

    @Test("Targeted SQLiteStore loadRecord, loadLiveRecords, loadWidgetSnapshot, and commitChangeSet with undo parity")
    func targetedSQLiteMethodsAndToggleFlow() async throws {
        let path = tempDBPath()
        defer { try? FileManager.default.removeItem(at: URL(fileURLWithPath: path).deletingLastPathComponent()) }

        let today = LocalDate(year: 2026, month: 10, day: 14)
        let nowDate = makeDate(year: 2026, month: 10, day: 14, hour: 10, minute: 0)
        let nowLocal = LocalDateTime.fromDate(nowDate, in: utc)
        let nowMillis = Int64(nowDate.timeIntervalSince1970 * 1000)

        var full = buildSyntheticMultiSemesterSnapshot(
            referenceDate: today,
            historicalSemesters: 3,
            coursesPerSemester: 4,
            historicalEventsCount: 30,
            completedTasksCount: 50
        )
        let recurringTask = GokeTask(
            id: "t-recurring",
            title: "每日背单词",
            due: today.atTime(hour: 21, minute: 0),
            dueHasTime: true,
            repeat: Recurrence(freq: .DAILY, interval: 1),
            updatedAt: 1000
        )
        full.tasks.append(recurringTask)

        let store = try SQLiteStore(path: path, deferOpen: false, lowMemory: true)
        try await store.write(upserts: full.allRecords())

        // 1. loadTask(id:) single-row lookup
        let loadedTask = try await store.loadTask(id: "t-recurring")
        #expect(loadedTask?.id == "t-recurring")
        #expect(try await store.loadTask(id: "t-deleted-open") == nil)
        #expect(try await store.loadTask(id: "t-deleted-open", includeDeleted: true)?.id == "t-deleted-open")
        #expect(try await store.loadTask(id: "nonexistent") == nil)

        // 2. loadLiveRecords(kind:) and loadLiveRecords(ofType:)
        let liveListsByKind = try await store.loadLiveRecords(kind: "TaskList")
        let liveListsByType = try await store.loadLiveRecords(ofType: .LIST)
        #expect(liveListsByKind.count == 6)
        #expect(liveListsByType.count == 6)

        // 3. loadWidgetSnapshot matches loadSnapshot().widgetProjected(...)
        let targetedWidgetSnap = try await store.loadWidgetSnapshot(now: nowDate, timeZone: utc)
        let fullProjectedSnap = try await store.loadSnapshot().widgetProjected(now: nowDate, timeZone: utc)
        #expect(Set(targetedWidgetSnap.semesters.map(\.id)) == Set(fullProjectedSnap.semesters.map(\.id)))
        #expect(Set(targetedWidgetSnap.courses.map(\.id)) == Set(fullProjectedSnap.courses.map(\.id)))
        #expect(Set(targetedWidgetSnap.exceptions.map(\.id)) == Set(fullProjectedSnap.exceptions.map(\.id)))
        #expect(Set(targetedWidgetSnap.events.map(\.id)) == Set(fullProjectedSnap.events.map(\.id)))
        #expect(Set(targetedWidgetSnap.tasks.map(\.id)) == Set(fullProjectedSnap.tasks.map(\.id)))
        #expect(Set(targetedWidgetSnap.lists.map(\.id)) == Set(fullProjectedSnap.lists.map(\.id)))

        // 4. Simulate ToggleWidgetTaskIntent on recurring task: complete + spawn next + commitChangeSet + in-place patch
        let (finished, spawned) = TaskLogic.complete(
            loadedTask!,
            nowMillis: nowMillis,
            now: nowLocal,
            nextId: { "t-recurring-next" }
        )
        #expect(finished.done)
        #expect(spawned?.id == "t-recurring-next")
        #expect(spawned?.done == false)

        let cs = ChangeSet(
            id: "op-widget-toggle-1",
            description: "小组件完成待办 \(loadedTask!.title)",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [
                .modify(before: .task(loadedTask!), after: .task(finished)),
                .add(after: .task(spawned!)),
            ]
        )
        let upserts = try await store.commitChangeSet(cs, record: true, at: nowMillis)
        #expect(upserts.count == 2)

        // Verify SQLite state via targeted lookups
        let persistedFinished = try await store.loadTask(id: "t-recurring")
        let persistedSpawned = try await store.loadTask(id: "t-recurring-next")
        #expect(persistedFinished?.done == true)
        #expect(persistedSpawned?.done == false)

        // Verify in-place patch of widget-snapshot.json matches fresh targeted SQLite load
        let patchedWidgetSnap = targetedWidgetSnap.putBatch(upserts).widgetProjected(now: nowDate, timeZone: utc)
        let reloadedWidgetSnap = try await store.loadWidgetSnapshot(now: nowDate, timeZone: utc)
        #expect(Set(patchedWidgetSnap.tasks.map(\.id)) == Set(reloadedWidgetSnap.tasks.map(\.id)))
        #expect(!patchedWidgetSnap.tasks.contains { $0.id == "t-recurring" })
        #expect(patchedWidgetSnap.tasks.contains { $0.id == "t-recurring-next" })

        // Verify exact oplog + undo parity via RepositoryActor
        let ops = try await store.ops(limit: 10)
        #expect(ops.count == 1)
        #expect(ops[0].id == "op-widget-toggle-1")

        let repo = RepositoryActor(store: store, clock: { nowMillis + 5000 })
        _ = try await repo.load()
        let undone = try await repo.undo(opId: "op-widget-toggle-1")
        #expect(undone)
        let afterUndoSnap = await repo.snapshot
        if case .task(let restored) = afterUndoSnap.find(id: "t-recurring") {
            #expect(restored.done == false)
        } else {
            Issue.record("Expected restored recurring task after undo")
        }
        #expect(afterUndoSnap.find(id: "t-recurring-next") == nil)
    }

    @Test(
        "Benchmark: 5-year multi-semester dataset shows reduced widget JSON size, faster encoding, and targeted lookup")
    func multiSemesterBenchmark() async throws {
        let today = LocalDate(year: 2026, month: 10, day: 14)
        let nowDate = makeDate(year: 2026, month: 10, day: 14, hour: 10, minute: 0)
        let full = buildSyntheticMultiSemesterSnapshot(
            referenceDate: today,
            historicalSemesters: 9,
            coursesPerSemester: 12,
            historicalEventsCount: 500,
            completedTasksCount: 1200
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        // Baseline: full live() sorted-keys encode
        let baselineStart = ContinuousClock.now
        var baselineBytes = 0
        for _ in 0..<10 {
            let live = full.live()
            let data = try encoder.encode(live)
            baselineBytes = data.count
        }
        let baselineDuration = ContinuousClock.now - baselineStart

        // Windowed: widgetProjected() sorted-keys encode
        let windowedStart = ContinuousClock.now
        var windowedBytes = 0
        for _ in 0..<10 {
            let projected = full.widgetProjected(now: nowDate, timeZone: utc)
            let data = try encoder.encode(projected)
            windowedBytes = data.count
        }
        let windowedDuration = ContinuousClock.now - windowedStart

        // SQLite benchmark: full loadSnapshot vs targeted loadTask(id:)
        let path = tempDBPath()
        defer { try? FileManager.default.removeItem(at: URL(fileURLWithPath: path).deletingLastPathComponent()) }
        let store = try SQLiteStore(path: path, deferOpen: false, lowMemory: true)
        let allRecords = full.allRecords()
        try await store.write(upserts: allRecords)

        let fullLoadStart = ContinuousClock.now
        let fullLoaded = try await store.loadSnapshot()
        let fullLoadDuration = ContinuousClock.now - fullLoadStart

        let targetedLoadStart = ContinuousClock.now
        let singleTask = try await store.loadTask(id: "t-open-today")
        let targetedLoadDuration = ContinuousClock.now - targetedLoadStart

        #expect(singleTask?.id == "t-open-today")
        #expect(fullLoaded.allRecords().count == allRecords.count)

        let sizeReductionPct = (1.0 - Double(windowedBytes) / Double(baselineBytes)) * 100.0
        print(
            """
            [Benchmark 5-year dataset (\(allRecords.count) records)]
              JSON size: baseline=\(baselineBytes) B vs windowed=\(windowedBytes) B (-\(String(format: "%.1f", sizeReductionPct))%)
              10x sortedKeys encode: baseline=\(baselineDuration) vs windowed=\(windowedDuration)
              SQLite read: full loadSnapshot(\(allRecords.count) rows)=\(fullLoadDuration) vs loadTask(1 row)=\(targetedLoadDuration)
            """
        )

        // Strict assertions verifying dramatic improvement
        #expect(windowedBytes * 5 < baselineBytes)  // >80% reduction in payload size
        #expect(windowedDuration < baselineDuration)
        #expect(targetedLoadDuration < fullLoadDuration)
    }
}
