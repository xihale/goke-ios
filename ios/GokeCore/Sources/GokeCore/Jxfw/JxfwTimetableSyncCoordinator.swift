import Foundation
import GokeCoreModel

/// Structured progress milestones emitted by `JxfwTimetableSyncCoordinator`.
public enum JxfwSyncProgress: Sendable, Hashable {
    case fetchingFullTimetable(includeExams: Bool)
    case calibratingAmbiguousWeeks(completed: Int, total: Int, latestWeek: Int?)
    case fetchingWeekTimetable(week: Int, includeExams: Bool)
}

/// Aggregated payload returned by a concurrent full-semester timetable fetch.
public struct JxfwFullSyncData: Sendable, Hashable {
    public let lessons: [JxfwLesson]
    public let exams: [JxfwExam]?
    public let week1Monday: LocalDate?
    public let weekInstances: [Int: [JxfwInstance]]

    public init(
        lessons: [JxfwLesson],
        exams: [JxfwExam]?,
        week1Monday: LocalDate?,
        weekInstances: [Int: [JxfwInstance]]
    ) {
        self.lessons = lessons
        self.exams = exams
        self.week1Monday = week1Monday
        self.weekInstances = weekInstances
    }
}

/// Aggregated payload returned by a concurrent single-week timetable fetch.
public struct JxfwWeeklySyncData: Sendable, Hashable {
    public let week: Int
    public let instances: [JxfwInstance]
    public let days: [JxfwDay]
    public let exams: [JxfwExam]?

    public init(
        week: Int,
        instances: [JxfwInstance],
        days: [JxfwDay],
        exams: [JxfwExam]?
    ) {
        self.week = week
        self.instances = instances
        self.days = days
        self.exams = exams
    }
}

/// Coordinates concurrent academic portal timetable fetches with bounded week-calibration parallelism.
///
/// Error and cancellation semantics:
/// - In full sync, `fetchAllLessons(term:)` errors propagate to the caller; `fetchExams(term:)`,
///   `fetchWeek(term:week:1)`, and ambiguous-week `fetchWeek(term:week:)` calls are best-effort.
/// - In weekly sync, `fetchWeek(term:week:)` errors propagate to the caller; `fetchExams(term:)` is best-effort.
/// - Swift structured task cancellation propagates to all in-flight child tasks and throws `CancellationError`.
public struct JxfwTimetableSyncCoordinator: Sendable {
    public static let defaultMaxConcurrentWeekFetches = 4

    public let maxConcurrentWeekFetches: Int
    private let client: any JxfwAdapterClient

    public init(
        client: any JxfwAdapterClient,
        maxConcurrentWeekFetches: Int = defaultMaxConcurrentWeekFetches
    ) {
        self.client = client
        self.maxConcurrentWeekFetches = max(1, maxConcurrentWeekFetches)
    }

    public func fetchFullSync(
        term: String,
        includeExams: Bool = true,
        onProgress: (@Sendable (JxfwSyncProgress) -> Void)? = nil
    ) async throws -> JxfwFullSyncData {
        try Task.checkCancellation()
        onProgress?(.fetchingFullTimetable(includeExams: includeExams))

        async let lessonsTask = client.fetchAllLessons(term: term)
        async let examsTask: [JxfwExam]? = includeExams ? (try? await client.fetchExams(term: term)) : nil
        async let week1Task: (instances: [JxfwInstance], days: [JxfwDay])? =
            try? await client.fetchWeek(term: term, week: 1)

        let lessons = try await lessonsTask
        let exams = await examsTask
        let week1 = await week1Task
        try Task.checkCancellation()

        let week1Monday = week1.flatMap { JxfwParse.firstMonday(from: $0.days) }
        let ambiguous = JxfwSyncMapper.ambiguousWeeks(lessons).sorted()

        var weekInstances: [Int: [JxfwInstance]] = [:]
        if let week1, ambiguous.contains(1) {
            weekInstances[1] = week1.instances
        }

        let remainingWeeks = ambiguous.filter { weekInstances[$0] == nil }
        if !remainingWeeks.isEmpty {
            let fetchedWeeks = try await fetchAmbiguousWeeks(
                term: term,
                weeks: remainingWeeks,
                onProgress: onProgress
            )
            for (week, instances) in fetchedWeeks {
                weekInstances[week] = instances
            }
        }

        return JxfwFullSyncData(
            lessons: lessons,
            exams: exams,
            week1Monday: week1Monday,
            weekInstances: weekInstances
        )
    }

    public func fetchWeeklySync(
        term: String,
        week: Int,
        includeExams: Bool = true,
        onProgress: (@Sendable (JxfwSyncProgress) -> Void)? = nil
    ) async throws -> JxfwWeeklySyncData {
        try Task.checkCancellation()
        onProgress?(.fetchingWeekTimetable(week: week, includeExams: includeExams))

        async let weekTask = client.fetchWeek(term: term, week: week)
        async let examsTask: [JxfwExam]? = includeExams ? (try? await client.fetchExams(term: term)) : nil

        let weekData = try await weekTask
        let exams = await examsTask
        try Task.checkCancellation()

        return JxfwWeeklySyncData(
            week: week,
            instances: weekData.instances,
            days: weekData.days,
            exams: exams
        )
    }

    private func fetchAmbiguousWeeks(
        term: String,
        weeks: [Int],
        onProgress: (@Sendable (JxfwSyncProgress) -> Void)?
    ) async throws -> [Int: [JxfwInstance]] {
        let total = weeks.count
        let limit = max(1, maxConcurrentWeekFetches)
        onProgress?(.calibratingAmbiguousWeeks(completed: 0, total: total, latestWeek: nil))

        let collected: [Int: [JxfwInstance]] = await withTaskGroup(
            of: (Int, [JxfwInstance]?).self
        ) { group in
            var nextIndex = 0
            let initialBatch = min(limit, total)
            while nextIndex < initialBatch {
                let week = weeks[nextIndex]
                nextIndex += 1
                group.addTask { [client] in
                    guard !Task.isCancelled else { return (week, nil) }
                    let fetched = try? await client.fetchWeek(term: term, week: week)
                    return (week, fetched?.instances)
                }
            }

            var results: [Int: [JxfwInstance]] = [:]
            var completed = 0
            while let (week, instances) = await group.next() {
                if let instances {
                    results[week] = instances
                }
                completed += 1
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                onProgress?(.calibratingAmbiguousWeeks(completed: completed, total: total, latestWeek: week))
                if nextIndex < total {
                    let nextWeek = weeks[nextIndex]
                    nextIndex += 1
                    group.addTask { [client] in
                        guard !Task.isCancelled else { return (nextWeek, nil) }
                        let fetched = try? await client.fetchWeek(term: term, week: nextWeek)
                        return (nextWeek, fetched?.instances)
                    }
                }
            }
            return results
        }

        try Task.checkCancellation()
        return collected
    }
}
