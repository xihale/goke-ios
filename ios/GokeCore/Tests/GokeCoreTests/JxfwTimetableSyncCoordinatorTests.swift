import Foundation
import Testing
@testable import GokeCore

private actor SyncProbeState {
    struct Span: Sendable {
        let key: String
        let start: ContinuousClock.Instant
        let end: ContinuousClock.Instant
    }

    var activeTotal = 0
    var maxActiveTotal = 0
    var activeWeekFetches = 0
    var maxActiveWeekFetches = 0
    var weekCallCounts: [Int: Int] = [:]
    var examCallCount = 0
    var lessonCallCount = 0
    var cancelledCalls = 0
    var spans: [Span] = []

    func begin(key: String, week: Int? = nil) -> ContinuousClock.Instant {
        activeTotal += 1
        if activeTotal > maxActiveTotal {
            maxActiveTotal = activeTotal
        }
        if let week {
            activeWeekFetches += 1
            if activeWeekFetches > maxActiveWeekFetches {
                maxActiveWeekFetches = activeWeekFetches
            }
            weekCallCounts[week, default: 0] += 1
        }
        if key == "lessons" {
            lessonCallCount += 1
        } else if key == "exams" {
            examCallCount += 1
        }
        return ContinuousClock.now
    }

    func end(key: String, week: Int? = nil, startedAt: ContinuousClock.Instant, wasCancelled: Bool = false) {
        activeTotal -= 1
        if week != nil {
            activeWeekFetches -= 1
        }
        if wasCancelled {
            cancelledCalls += 1
        }
        spans.append(Span(key: key, start: startedAt, end: ContinuousClock.now))
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [JxfwSyncProgress] = []

    func append(_ progress: JxfwSyncProgress) {
        lock.lock()
        items.append(progress)
        lock.unlock()
    }

    func snapshot() -> [JxfwSyncProgress] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

private struct FakeJxfwAdapterClient: JxfwAdapterClient, Sendable {
    let isSupported: Bool = true
    let portalHost: String = "jxfw.example.test"
    var isAuthenticated: Bool {
        get async { true }
    }

    let probe: SyncProbeState
    let lessons: [JxfwLesson]
    let exams: [JxfwExam]
    let weekDays: [Int: [JxfwDay]]
    let weekInstances: [Int: [JxfwInstance]]

    let lessonsDelay: Duration
    let examsDelay: Duration
    let weekDelay: Duration

    let failLessons: Bool
    let failExams: Bool
    let failingWeeks: Set<Int>

    init(
        probe: SyncProbeState = SyncProbeState(),
        lessons: [JxfwLesson] = [],
        exams: [JxfwExam] = [],
        weekDays: [Int: [JxfwDay]] = [:],
        weekInstances: [Int: [JxfwInstance]] = [:],
        lessonsDelay: Duration = .zero,
        examsDelay: Duration = .zero,
        weekDelay: Duration = .zero,
        failLessons: Bool = false,
        failExams: Bool = false,
        failingWeeks: Set<Int> = []
    ) {
        self.probe = probe
        self.lessons = lessons
        self.exams = exams
        self.weekDays = weekDays
        self.weekInstances = weekInstances
        self.lessonsDelay = lessonsDelay
        self.examsDelay = examsDelay
        self.weekDelay = weekDelay
        self.failLessons = failLessons
        self.failExams = failExams
        self.failingWeeks = failingWeeks
    }

    private func sleepRespectingCancellation(_ delay: Duration) async throws {
        guard delay > .zero else {
            try Task.checkCancellation()
            return
        }
        try await Task.sleep(for: delay)
    }

    func login(username: String, password: String) async throws {}
    func resetSession() async {}

    func fetchAllLessons(term: String) async throws -> [JxfwLesson] {
        let start = await probe.begin(key: "lessons")
        do {
            try await sleepRespectingCancellation(lessonsDelay)
            await probe.end(key: "lessons", startedAt: start)
        } catch is CancellationError {
            await probe.end(key: "lessons", startedAt: start, wasCancelled: true)
            throw CancellationError()
        }
        if failLessons {
            throw JxfwError("模拟全量课表拉取失败", kind: .network)
        }
        return lessons
    }

    func fetchWeek(term: String, week: Int) async throws -> (instances: [JxfwInstance], days: [JxfwDay]) {
        let key = "week-\(week)"
        let start = await probe.begin(key: key, week: week)
        do {
            try await sleepRespectingCancellation(weekDelay)
            await probe.end(key: key, week: week, startedAt: start)
        } catch is CancellationError {
            await probe.end(key: key, week: week, startedAt: start, wasCancelled: true)
            throw CancellationError()
        }
        if failingWeeks.contains(week) {
            throw JxfwError("模拟第 \(week) 周拉取失败", kind: .network)
        }
        return (
            instances: weekInstances[week] ?? [],
            days: weekDays[week] ?? []
        )
    }

    func fetchExams(term: String) async throws -> [JxfwExam] {
        let start = await probe.begin(key: "exams")
        do {
            try await sleepRespectingCancellation(examsDelay)
            await probe.end(key: "exams", startedAt: start)
        } catch is CancellationError {
            await probe.end(key: "exams", startedAt: start, wasCancelled: true)
            throw CancellationError()
        }
        if failExams {
            throw JxfwError("模拟考试安排拉取失败", kind: .network)
        }
        return exams
    }

    private func unsupported() -> JxfwError {
        JxfwError("not used in timetable sync tests", kind: .unsupported)
    }

    func fetchGrades(termCode: String) async throws -> [JxfwGrade] { throw unsupported() }
    func fetchGradesViaTranscript(username: String, password: String) async throws -> [JxfwGrade] {
        throw unsupported()
    }
    func prepareLoginCaptcha(username: String) async throws -> JxfwSliderChallenge? { throw unsupported() }
    func verifyLoginCaptcha(canvasLength: Int, moveLength: Int, tracks: [JxfwSliderTrack]) async throws -> Bool {
        throw unsupported()
    }
    func loadEvaluations() async throws -> [EvalItem] { throw unsupported() }
    func loadEvaluationForm(item: EvalItem) async throws -> EvalForm { throw unsupported() }
    func submitEvaluation(form: EvalForm, submission: EvalSubmission) async throws { throw unsupported() }
    func submitAllEvaluations(preset: EvalPreset, comment: String) async throws -> EvalBatchResult {
        throw unsupported()
    }
    func fetchXkWindowStatus() async throws -> XkWindowStatus { throw unsupported() }
    func fetchXkOpenPlans(term: String) async throws -> [XkOpenPlan] { throw unsupported() }
    func fetchXkAvailableCourses(
        page: Int,
        rows: Int,
        searchKey: String,
        searchValue: String
    ) async throws -> (total: Int, items: [XkCourseItem]) { throw unsupported() }
    func fetchXkEnrolledCourses(page: Int, rows: Int) async throws -> (total: Int, items: [XkCourseItem]) {
        throw unsupported()
    }
    func fetchXkCreditWallet() async throws -> XkCreditWallet? { throw unsupported() }
    func fetchXkBatchSchedule(kcrwdms: [String]) async throws -> [XkSessionSlot] { throw unsupported() }
    func fetchXkStudentSchedule(term: String) async throws -> [XkOccupiedSlot] { throw unsupported() }
    func fetchXkSyllabus(kcptdm: String) async throws -> (zh: String, en: String) { throw unsupported() }
    func fetchXkTeachingCalendar(kcrwdm: String) async throws -> [XkSessionSlot] { throw unsupported() }
    func fetchXkTaskMetadata(term: String, courseName: String) async throws -> [String: XkExtraMeta] {
        throw unsupported()
    }
    func xkEnroll(kcrwdm: String, kcmc: String) async throws -> XkActionResult { throw unsupported() }
    func xkDrop(kcrwdm: String, kcmc: String) async throws -> XkActionResult { throw unsupported() }
}

private func makeAmbiguousLessons(weeks: [Int]) -> [JxfwLesson] {
    let zcs = weeks.map(String.init).joined(separator: ",")
    return [
        JxfwLesson(
            kcmc: "实验物理",
            jcdm2: "01,02",
            zcs: zcs,
            xq: "1",
            jxcdmcs: "实验楼A101,实验楼B202",
            teaxms: "张老师,李老师"
        )
    ]
}

private func makeWeekInstancesMap(weeks: [Int]) -> [Int: [JxfwInstance]] {
    var map: [Int: [JxfwInstance]] = [:]
    for week in weeks {
        map[week] = [
            JxfwInstance(
                kcmc: "实验物理",
                jcdm2: "01,02",
                xq: "1",
                jxcdmc: week.isMultiple(of: 2) ? "实验楼B202" : "实验楼A101",
                teaxms: week.isMultiple(of: 2) ? "李老师" : "张老师",
                zc: "\(week)"
            )
        ]
    }
    return map
}

private func makeSampleExams() -> [JxfwExam] {
    [
        JxfwExam(
            ksrcdm: "EX100",
            kcmc: "实验物理",
            ksrq: "2026-12-20",
            kssj: "14:00--16:00",
            kscdmc: "教3-201",
            xqmc: "大学城校区",
            ksaplxmc: "期末考试",
            zwh: "12"
        )
    ]
}

private func makeWeek1Days() -> [JxfwDay] {
    [JxfwDay(xqmc: "1", rq: "2026-08-31")]
}

private func runSequentialFullBaseline(
    client: any JxfwAdapterClient,
    term: String,
    includeExams: Bool
) async throws -> JxfwFullSyncData {
    let exams: [JxfwExam]? = includeExams ? (try? await client.fetchExams(term: term)) : nil
    let lessons = try await client.fetchAllLessons(term: term)
    let week1 = try? await client.fetchWeek(term: term, week: 1)
    let monday = week1.flatMap { JxfwParse.firstMonday(from: $0.days) }
    let ambiguous = JxfwSyncMapper.ambiguousWeeks(lessons).sorted()
    var weekInstances: [Int: [JxfwInstance]] = [:]
    if let week1, ambiguous.contains(1) {
        weekInstances[1] = week1.instances
    }
    for week in ambiguous where weekInstances[week] == nil {
        if let fetched = try? await client.fetchWeek(term: term, week: week) {
            weekInstances[week] = fetched.instances
        }
    }
    return JxfwFullSyncData(
        lessons: lessons,
        exams: exams,
        week1Monday: monday,
        weekInstances: weekInstances
    )
}

private func runSequentialWeeklyBaseline(
    client: any JxfwAdapterClient,
    term: String,
    week: Int,
    includeExams: Bool
) async throws -> JxfwWeeklySyncData {
    let exams: [JxfwExam]? = includeExams ? (try? await client.fetchExams(term: term)) : nil
    let weekData = try await client.fetchWeek(term: term, week: week)
    return JxfwWeeklySyncData(
        week: week,
        instances: weekData.instances,
        days: weekData.days,
        exams: exams
    )
}

@Suite("JxfwTimetableSyncCoordinator")
struct JxfwTimetableSyncCoordinatorTests {
    @Test("Full sync runs lessons, exams, and week 1 concurrently and skips exams when disabled")
    func fullSyncInitialOverlapAndIncludeExamsFlag() async throws {
        let probe = SyncProbeState()
        let lessons = [
            JxfwLesson(
                kcmc: "高等数学",
                jcdm2: "01,02",
                zcs: "1,2,3",
                xq: "1",
                jxcdmcs: "教3-101",
                teaxms: "张三"
            )
        ]
        let exams = makeSampleExams()
        let client = FakeJxfwAdapterClient(
            probe: probe,
            lessons: lessons,
            exams: exams,
            weekDays: [1: makeWeek1Days()],
            lessonsDelay: .milliseconds(60),
            examsDelay: .milliseconds(60),
            weekDelay: .milliseconds(60)
        )
        let recorder = ProgressRecorder()
        let coordinator = JxfwTimetableSyncCoordinator(client: client)

        let data = try await coordinator.fetchFullSync(
            term: "202601",
            includeExams: true,
            onProgress: { recorder.append($0) }
        )

        #expect(data.lessons == lessons)
        #expect(data.exams == exams)
        #expect(data.week1Monday == LocalDate(year: 2026, month: 8, day: 31))
        #expect(data.weekInstances.isEmpty)

        let maxConcurrent = await probe.maxActiveTotal
        let spans = await probe.spans
        #expect(maxConcurrent == 3)
        #expect(spans.count == 3)
        let latestStart = try #require(spans.map(\.start).max())
        let earliestEnd = try #require(spans.map(\.end).min())
        #expect(latestStart < earliestEnd)
        #expect(recorder.snapshot() == [.fetchingFullTimetable(includeExams: true)])

        // Verify includeExams == false skips fetchExams completely.
        let probeNoExams = SyncProbeState()
        let clientNoExams = FakeJxfwAdapterClient(
            probe: probeNoExams,
            lessons: lessons,
            exams: exams,
            weekDays: [1: makeWeek1Days()],
            lessonsDelay: .milliseconds(30),
            examsDelay: .milliseconds(30),
            weekDelay: .milliseconds(30)
        )
        let dataNoExams = try await JxfwTimetableSyncCoordinator(client: clientNoExams).fetchFullSync(
            term: "202601",
            includeExams: false
        )
        #expect(dataNoExams.exams == nil)
        #expect(await probeNoExams.examCallCount == 0)
        #expect(await probeNoExams.maxActiveTotal == 2)
    }

    @Test("Weekly sync overlaps fetchWeek and fetchExams and skips exams when disabled")
    func weeklySyncOverlapsWeekAndExams() async throws {
        let probe = SyncProbeState()
        let week5Instances = [
            JxfwInstance(kcmc: "高等数学", jcdm2: "03,04", xq: "2", jxcdmc: "教2-201", teaxms: "张三", zc: "5")
        ]
        let exams = makeSampleExams()
        let client = FakeJxfwAdapterClient(
            probe: probe,
            exams: exams,
            weekDays: [5: [JxfwDay(xqmc: "1", rq: "2026-09-28")]],
            weekInstances: [5: week5Instances],
            examsDelay: .milliseconds(60),
            weekDelay: .milliseconds(60)
        )
        let recorder = ProgressRecorder()

        let data = try await JxfwTimetableSyncCoordinator(client: client).fetchWeeklySync(
            term: "202601",
            week: 5,
            includeExams: true,
            onProgress: { recorder.append($0) }
        )

        #expect(data.week == 5)
        #expect(data.instances == week5Instances)
        #expect(data.exams == exams)
        #expect(await probe.maxActiveTotal == 2)
        let spans = await probe.spans
        let latestStart = try #require(spans.map(\.start).max())
        let earliestEnd = try #require(spans.map(\.end).min())
        #expect(latestStart < earliestEnd)
        #expect(recorder.snapshot() == [.fetchingWeekTimetable(week: 5, includeExams: true)])

        let probeNoExams = SyncProbeState()
        let clientNoExams = FakeJxfwAdapterClient(
            probe: probeNoExams,
            exams: exams,
            weekInstances: [5: week5Instances]
        )
        let dataNoExams = try await JxfwTimetableSyncCoordinator(client: clientNoExams).fetchWeeklySync(
            term: "202601",
            week: 5,
            includeExams: false
        )
        #expect(dataNoExams.exams == nil)
        #expect(await probeNoExams.examCallCount == 0)
    }

    @Test("Ambiguous week calibration caps active fetchWeek calls at 4, reuses week 1, and populates all weeks")
    func ambiguousWeeksRespectConcurrencyCapOfFour() async throws {
        let weeks = Array(1...10)
        let probe = SyncProbeState()
        let lessons = makeAmbiguousLessons(weeks: weeks)
        let expectedInstances = makeWeekInstancesMap(weeks: weeks)
        let client = FakeJxfwAdapterClient(
            probe: probe,
            lessons: lessons,
            exams: makeSampleExams(),
            weekDays: [1: makeWeek1Days()],
            weekInstances: expectedInstances,
            lessonsDelay: .milliseconds(10),
            examsDelay: .milliseconds(10),
            weekDelay: .milliseconds(40)
        )
        let recorder = ProgressRecorder()
        let coordinator = JxfwTimetableSyncCoordinator(client: client)

        let data = try await coordinator.fetchFullSync(
            term: "202601",
            includeExams: true,
            onProgress: { recorder.append($0) }
        )

        #expect(data.weekInstances.count == weeks.count)
        for week in weeks {
            #expect(data.weekInstances[week] == expectedInstances[week])
        }

        let maxWeekConcurrency = await probe.maxActiveWeekFetches
        let weekCounts = await probe.weekCallCounts
        #expect(maxWeekConcurrency <= 4)
        #expect(maxWeekConcurrency == 4)
        // Week 1 must be reused from the initial fetchWeek(1) call and never fetched twice.
        #expect(weekCounts[1] == 1)
        for week in 2...10 {
            #expect(weekCounts[week] == 1)
        }

        let progressEvents = recorder.snapshot()
        #expect(progressEvents.first == .fetchingFullTimetable(includeExams: true))
        let calibrationEvents = progressEvents.compactMap { event -> (Int, Int)? in
            if case .calibratingAmbiguousWeeks(let completed, let total, _) = event {
                return (completed, total)
            }
            return nil
        }
        #expect(calibrationEvents.count == 10)  // 0/9 through 9/9
        #expect(calibrationEvents.first?.0 == 0)
        #expect(calibrationEvents.first?.1 == 9)
        #expect(calibrationEvents.last?.0 == 9)
        #expect(calibrationEvents.last?.1 == 9)
    }

    @Test("Optional endpoint failures do not abort full or weekly sync, while primary failures still throw")
    func partialOptionalFailureAndPrimaryErrorSemantics() async throws {
        let weeks = [1, 2, 3, 4]
        let lessons = makeAmbiguousLessons(weeks: weeks)
        let weekInstances = makeWeekInstancesMap(weeks: weeks)

        // Full sync: fetchExams fails, fetchWeek(1) fails, and ambiguous week 3 fails -> still succeeds.
        let partialClient = FakeJxfwAdapterClient(
            lessons: lessons,
            exams: makeSampleExams(),
            weekDays: [1: makeWeek1Days()],
            weekInstances: weekInstances,
            failExams: true,
            failingWeeks: [1, 3]
        )
        let coordinator = JxfwTimetableSyncCoordinator(client: partialClient)
        let concurrentData = try await coordinator.fetchFullSync(term: "202601", includeExams: true)
        let sequentialData = try await runSequentialFullBaseline(
            client: partialClient,
            term: "202601",
            includeExams: true
        )

        #expect(concurrentData == sequentialData)
        #expect(concurrentData.exams == nil)
        #expect(concurrentData.week1Monday == nil)
        #expect(concurrentData.weekInstances[1] == nil)
        #expect(concurrentData.weekInstances[2] == weekInstances[2])
        #expect(concurrentData.weekInstances[3] == nil)
        #expect(concurrentData.weekInstances[4] == weekInstances[4])

        // Verify JxfwSyncMapper.fullImport produces identical JxfwPlan output.
        let sem = Semester(
            id: "sem-sync",
            name: "2026-2027 第一学期",
            week1Monday: LocalDate(year: 2026, month: 8, day: 31)
        )
        let snap = AppSnapshot(semesters: [sem])
        let planConcurrent = JxfwSyncMapper.fullImport(
            snapshot: snap,
            semester: sem,
            term: "202601",
            lessons: concurrentData.lessons,
            exams: concurrentData.exams,
            week1Monday: concurrentData.week1Monday,
            weekInstances: concurrentData.weekInstances,
            now: 1000
        )
        let planSequential = JxfwSyncMapper.fullImport(
            snapshot: snap,
            semester: sem,
            term: "202601",
            lessons: sequentialData.lessons,
            exams: sequentialData.exams,
            week1Monday: sequentialData.week1Monday,
            weekInstances: sequentialData.weekInstances,
            now: 1000
        )
        #expect(planConcurrent.changeSet.changes == planSequential.changeSet.changes)
        #expect(planConcurrent.changeSet.description == planSequential.changeSet.description)
        #expect(planConcurrent.changeSet.source == planSequential.changeSet.source)
        #expect(planConcurrent.courseCount == planSequential.courseCount)
        #expect(planConcurrent.examCount == planSequential.examCount)
        #expect(planConcurrent.exceptionCount == planSequential.exceptionCount)
        #expect(planConcurrent.extraCount == planSequential.extraCount)
        #expect(planConcurrent.skippedReason == planSequential.skippedReason)

        // Full sync: fetchAllLessons failure MUST still throw.
        let failingLessonsClient = FakeJxfwAdapterClient(
            lessons: lessons,
            exams: makeSampleExams(),
            failLessons: true
        )
        await #expect(throws: JxfwError.self) {
            _ = try await JxfwTimetableSyncCoordinator(client: failingLessonsClient).fetchFullSync(term: "202601")
        }

        // Weekly sync: fetchExams failure does NOT abort, but fetchWeek failure throws.
        let weeklyPartialClient = FakeJxfwAdapterClient(
            exams: makeSampleExams(),
            weekInstances: [2: weekInstances[2] ?? []],
            failExams: true
        )
        let weeklyData = try await JxfwTimetableSyncCoordinator(client: weeklyPartialClient).fetchWeeklySync(
            term: "202601",
            week: 2,
            includeExams: true
        )
        #expect(weeklyData.exams == nil)
        #expect(weeklyData.instances == weekInstances[2])

        let weeklyFailingClient = FakeJxfwAdapterClient(
            exams: makeSampleExams(),
            failingWeeks: [2]
        )
        await #expect(throws: JxfwError.self) {
            _ = try await JxfwTimetableSyncCoordinator(client: weeklyFailingClient).fetchWeeklySync(
                term: "202601",
                week: 2,
                includeExams: true
            )
        }
    }

    @Test("Cancelling parent task cancels in-flight ambiguous week fetches cleanly")
    func taskCancellationStopsRemainingAmbiguousWeeks() async throws {
        let weeks = Array(2...12)
        let probe = SyncProbeState()
        let client = FakeJxfwAdapterClient(
            probe: probe,
            lessons: makeAmbiguousLessons(weeks: weeks),
            exams: makeSampleExams(),
            weekDays: [1: makeWeek1Days()],
            weekInstances: makeWeekInstancesMap(weeks: weeks),
            lessonsDelay: .milliseconds(5),
            examsDelay: .milliseconds(5),
            weekDelay: .milliseconds(120)
        )
        let coordinator = JxfwTimetableSyncCoordinator(client: client)

        let task = Task {
            try await coordinator.fetchFullSync(term: "202601", includeExams: true)
        }
        try await Task.sleep(for: .milliseconds(60))
        task.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }

        let cancelled = await probe.cancelledCalls
        let totalWeekCalls = await probe.weekCallCounts.values.reduce(0, +)
        #expect(cancelled > 0)
        // Initial week 1 + at most the first 4 ambiguous weeks should have started before cancellation.
        #expect(totalWeekCalls <= 5)
    }

    @Test("Before-and-after benchmark records wall-clock speedup for full sync and weekly sync")
    func wallClockBenchmarkSpeedup() async throws {
        let latency: Duration = .milliseconds(45)
        let weeks = Array(1...9)  // week 1 reused + 8 remaining ambiguous weeks = 2 batches of 4
        let lessons = makeAmbiguousLessons(weeks: weeks)
        let weekInstances = makeWeekInstancesMap(weeks: weeks)
        let exams = makeSampleExams()
        let client = FakeJxfwAdapterClient(
            lessons: lessons,
            exams: exams,
            weekDays: [1: makeWeek1Days()],
            weekInstances: weekInstances,
            lessonsDelay: latency,
            examsDelay: latency,
            weekDelay: latency
        )

        let clock = ContinuousClock()
        let sequentialFullElapsed = try await clock.measure {
            _ = try await runSequentialFullBaseline(client: client, term: "202601", includeExams: true)
        }
        let concurrentFullElapsed = try await clock.measure {
            _ = try await JxfwTimetableSyncCoordinator(client: client).fetchFullSync(
                term: "202601",
                includeExams: true
            )
        }

        let sequentialWeeklyElapsed = try await clock.measure {
            _ = try await runSequentialWeeklyBaseline(
                client: client,
                term: "202601",
                week: 3,
                includeExams: true
            )
        }
        let concurrentWeeklyElapsed = try await clock.measure {
            _ = try await JxfwTimetableSyncCoordinator(client: client).fetchWeeklySync(
                term: "202601",
                week: 3,
                includeExams: true
            )
        }

        // Full sync: 11 sequential calls (~495ms) vs 3 concurrent waves (~135ms) -> expect >= 2.0x speedup.
        let fullSpeedup = sequentialFullElapsed / concurrentFullElapsed
        #expect(fullSpeedup >= 2.0)

        // Weekly sync: 2 sequential calls (~90ms) vs 1 concurrent wave (~45ms) -> expect >= 1.35x speedup.
        let weeklySpeedup = sequentialWeeklyElapsed / concurrentWeeklyElapsed
        #expect(weeklySpeedup >= 1.35)
    }
}
