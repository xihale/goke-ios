import Foundation
import GokeCoreModel

/// Stable row wrapper for a grade item rendered in `GradesView`, with deterministic
/// duplicate-ID suffixing (`base`, `base#1`, `base#2`, ...).
public struct GradesDerivedRow: Identifiable, Hashable, Sendable {
    public let id: String
    public let grade: JxfwGrade

    public init(id: String, grade: JxfwGrade) {
        self.id = id
        self.grade = grade
    }
}

/// Complete derived view-state snapshot resolved by `GradesDerivedCacheBox` for a single
/// `GradesView.body` evaluation.
public struct GradesDerivedSnapshot: Equatable, Sendable {
    // MARK: Base transcript tier

    public let grouping: Bool
    public let countedKeys: Set<String>
    public let preTransferKeys: Set<String>
    public let supersededKeys: Set<String>
    public let countedGrades: [JxfwGrade]
    public let excludedGrades: [JxfwGrade]
    public let availableTerms: [String]

    // MARK: Query & simulator tier

    public let scale: GpaScale
    public let termScopedGrades: [JxfwGrade]
    public let termScopedExcludedGrades: [JxfwGrade]
    public let categories: [String]
    public let summary: JxfwGradeSummary
    public let officialSummary: JxfwGradeSummary
    public let gpaDelta: Double?
    public let trendPoints: [JxfwTermGpaTrendPoint]
    public let averageScore: Double?
    public let displayedGrades: [JxfwGrade]
    public let preTransferVisible: [JxfwGrade]
    public let otherExcludedVisible: [JxfwGrade]
    public let displayedRows: [GradesDerivedRow]
    public let preTransferRows: [GradesDerivedRow]
    public let otherExcludedRows: [GradesDerivedRow]

    // MARK: Finished exams tier

    public let finishedExams: [ExamEntry]
    public let pendingGradeExamKeys: Set<String>
}

/// `@MainActor` three-tier cache box for `GradesView` derived transcript, filter/simulator,
/// and finished-exam state.
///
/// - Tier 1 (Base transcript): keyed by `(grades, planCodes)`. Computes transcript classification
///   sets (`countedKeys`, `preTransferKeys`, `supersededKeys`), partitioned grade lists, and
///   `availableTerms` once per transcript or study-plan change.
/// - Tier 2 (Query & simulator): keyed by `(baseRevision, selectedTerm, searchText, excludedKeys,
///   excludedCategories)`. Computes term-scoped lists, categories, GPA summary, weighted average
///   score, sorted visible sections, and stable row IDs in linear passes.
/// - Tier 3 (Finished exams): keyed by `(snapshotRevision, grades, deferredExamKeys,
///   dismissedAutoDeferredExamKeys, hasSavedCredentials, autoGradeCheckEnabled, nowMinute)`.
///   Runs `ExamSchedule.build` at most once and derives `finishedExams` and `pendingGradeExamKeys`
///   together.
@MainActor
public final class GradesDerivedCacheBox {
    private struct BaseKey: Equatable {
        let grades: [JxfwGrade]
        let planCodes: [String]
    }

    private struct BaseTier {
        let grouping: Bool
        let countedKeys: Set<String>
        let preTransferKeys: Set<String>
        let supersededKeys: Set<String>
        let countedGrades: [JxfwGrade]
        let excludedGrades: [JxfwGrade]
        let availableTerms: [String]
    }

    private struct QueryKey: Equatable {
        let baseRevision: UInt64
        let selectedTerm: String?
        let searchText: String
        let excludedKeys: Set<String>
        let excludedCategories: Set<String>
        let scale: GpaScale
        let scoreOverrides: [String: String]
        let hypotheticals: [JxfwHypotheticalGrade]
    }

    private struct QueryTier {
        let scale: GpaScale
        let termScopedGrades: [JxfwGrade]
        let termScopedExcludedGrades: [JxfwGrade]
        let categories: [String]
        let summary: JxfwGradeSummary
        let officialSummary: JxfwGradeSummary
        let gpaDelta: Double?
        let trendPoints: [JxfwTermGpaTrendPoint]
        let averageScore: Double?
        let displayedGrades: [JxfwGrade]
        let preTransferVisible: [JxfwGrade]
        let otherExcludedVisible: [JxfwGrade]
        let displayedRows: [GradesDerivedRow]
        let preTransferRows: [GradesDerivedRow]
        let otherExcludedRows: [GradesDerivedRow]
    }

    private struct ExamsKey: Equatable {
        let snapshotRevision: UInt64
        let grades: [JxfwGrade]
        let deferredExamKeys: Set<String>
        let dismissedAutoDeferredExamKeys: Set<String>
        let hasSavedCredentials: Bool
        let autoGradeCheckEnabled: Bool
        let nowMinute: LocalDateTime
    }

    private struct ExamsTier {
        let finishedExams: [ExamEntry]
        let pendingGradeExamKeys: Set<String>
    }

    private var cachedBaseKey: BaseKey?
    private var cachedBase: BaseTier?
    private var baseRevision: UInt64 = 0

    private var cachedQueryKey: QueryKey?
    private var cachedQuery: QueryTier?

    private var cachedExamsKey: ExamsKey?
    private var cachedExams: ExamsTier?

    public private(set) var baseComputeCount: Int = 0
    public private(set) var queryComputeCount: Int = 0
    public private(set) var examsComputeCount: Int = 0

    public init() {}

    public func clear() {
        cachedBaseKey = nil
        cachedBase = nil
        cachedQueryKey = nil
        cachedQuery = nil
        cachedExamsKey = nil
        cachedExams = nil
    }

    public func resolve(
        grades: [JxfwGrade],
        planCodes: [String],
        selectedTerm: String?,
        searchText: String,
        excludedKeys: Set<String>,
        excludedCategories: Set<String>,
        snapshotRevision: UInt64,
        snapshot: AppSnapshot,
        deferredExamKeys: Set<String>,
        dismissedAutoDeferredExamKeys: Set<String>,
        hasSavedCredentials: Bool,
        autoGradeCheckEnabled: Bool,
        now: LocalDateTime,
        scale: GpaScale = .gdut5,
        scoreOverrides: [String: String] = [:],
        hypotheticals: [JxfwHypotheticalGrade] = []
    ) -> GradesDerivedSnapshot {
        let base = resolveBase(grades: grades, planCodes: planCodes)
        let query = resolveQuery(
            base: base,
            selectedTerm: selectedTerm,
            searchText: searchText,
            excludedKeys: excludedKeys,
            excludedCategories: excludedCategories,
            scale: scale,
            scoreOverrides: scoreOverrides,
            hypotheticals: hypotheticals
        )
        let exams = resolveExams(
            snapshotRevision: snapshotRevision,
            snapshot: snapshot,
            grades: grades,
            deferredExamKeys: deferredExamKeys,
            dismissedAutoDeferredExamKeys: dismissedAutoDeferredExamKeys,
            hasSavedCredentials: hasSavedCredentials,
            autoGradeCheckEnabled: autoGradeCheckEnabled,
            now: now
        )

        return GradesDerivedSnapshot(
            grouping: base.grouping,
            countedKeys: base.countedKeys,
            preTransferKeys: base.preTransferKeys,
            supersededKeys: base.supersededKeys,
            countedGrades: base.countedGrades,
            excludedGrades: base.excludedGrades,
            availableTerms: base.availableTerms,
            scale: query.scale,
            termScopedGrades: query.termScopedGrades,
            termScopedExcludedGrades: query.termScopedExcludedGrades,
            categories: query.categories,
            summary: query.summary,
            officialSummary: query.officialSummary,
            gpaDelta: query.gpaDelta,
            trendPoints: query.trendPoints,
            averageScore: query.averageScore,
            displayedGrades: query.displayedGrades,
            preTransferVisible: query.preTransferVisible,
            otherExcludedVisible: query.otherExcludedVisible,
            displayedRows: query.displayedRows,
            preTransferRows: query.preTransferRows,
            otherExcludedRows: query.otherExcludedRows,
            finishedExams: exams.finishedExams,
            pendingGradeExamKeys: exams.pendingGradeExamKeys
        )
    }

    private func resolveBase(grades: [JxfwGrade], planCodes: [String]) -> BaseTier {
        let key = BaseKey(grades: grades, planCodes: planCodes)
        if cachedBaseKey == key, let cachedBase {
            return cachedBase
        }

        let grouping = !planCodes.isEmpty
        let countedKeys: Set<String>
        let preTransferKeys: Set<String>
        let countedGrades: [JxfwGrade]
        let excludedGrades: [JxfwGrade]

        if grouping {
            let computedCountedKeys = JxfwParse.countedGradeKeys(planCourseCodes: planCodes, grades: grades)
            countedKeys = computedCountedKeys
            preTransferKeys = JxfwParse.preTransferGradeKeys(planCourseCodes: planCodes, grades: grades)

            var counted: [JxfwGrade] = []
            var excluded: [JxfwGrade] = []
            counted.reserveCapacity(grades.count)
            for grade in grades {
                if computedCountedKeys.contains(grade.filterKey) {
                    counted.append(grade)
                } else {
                    excluded.append(grade)
                }
            }
            countedGrades = counted
            excludedGrades = excluded
        } else {
            countedKeys = Set(grades.map(\.filterKey))
            preTransferKeys = []
            countedGrades = grades
            excludedGrades = []
        }

        let supersededKeys = JxfwParse.supersededGradeKeys(grades)
        let availableTerms = Array(Set(countedGrades.map(\.term).filter { !$0.isEmpty })).sorted(by: >)

        let built = BaseTier(
            grouping: grouping,
            countedKeys: countedKeys,
            preTransferKeys: preTransferKeys,
            supersededKeys: supersededKeys,
            countedGrades: countedGrades,
            excludedGrades: excludedGrades,
            availableTerms: availableTerms
        )
        baseRevision &+= 1
        baseComputeCount += 1
        cachedBaseKey = key
        cachedBase = built
        return built
    }

    private func resolveQuery(
        base: BaseTier,
        selectedTerm: String?,
        searchText: String,
        excludedKeys: Set<String>,
        excludedCategories: Set<String>,
        scale: GpaScale,
        scoreOverrides: [String: String],
        hypotheticals: [JxfwHypotheticalGrade]
    ) -> QueryTier {
        let key = QueryKey(
            baseRevision: baseRevision,
            selectedTerm: selectedTerm,
            searchText: searchText,
            excludedKeys: excludedKeys,
            excludedCategories: excludedCategories,
            scale: scale,
            scoreOverrides: scoreOverrides,
            hypotheticals: hypotheticals
        )
        if cachedQueryKey == key, let cachedQuery {
            return cachedQuery
        }

        let termScopedGrades: [JxfwGrade]
        let termScopedExcludedGrades: [JxfwGrade]
        if let selectedTerm {
            termScopedGrades = base.countedGrades.filter { $0.term == selectedTerm }
            termScopedExcludedGrades = base.excludedGrades.filter { $0.term == selectedTerm }
        } else {
            termScopedGrades = base.countedGrades
            termScopedExcludedGrades = base.excludedGrades
        }

        let simulatedTermScoped = JxfwParse.applySimulation(
            termScopedGrades,
            scoreOverrides: scoreOverrides,
            hypotheticals: hypotheticals
        )
        let simulatedAllCounted = JxfwParse.applySimulation(
            base.countedGrades,
            scoreOverrides: scoreOverrides,
            hypotheticals: hypotheticals
        )

        let categories = JxfwParse.gradeCategories(termScopedGrades)
        let officialSummary = JxfwParse.summarizeGrades(
            termScopedGrades,
            excludedKeys: [],
            excludedCategories: excludedCategories,
            supersededKeys: base.supersededKeys,
            scale: scale
        )
        let summary = JxfwParse.summarizeGrades(
            simulatedTermScoped,
            excludedKeys: excludedKeys,
            excludedCategories: excludedCategories,
            supersededKeys: base.supersededKeys,
            scale: scale
        )
        let hasSimulationEdits = !excludedKeys.isEmpty || !scoreOverrides.isEmpty || !hypotheticals.isEmpty
        let gpaDelta: Double?
        if hasSimulationEdits,
            let simGpa = summary.weightedGpa,
            let baseGpa = officialSummary.weightedGpa
        {
            gpaDelta = simGpa - baseGpa
        } else {
            gpaDelta = nil
        }

        let trendPoints = JxfwParse.summarizeTermTrends(
            simulatedAllCounted,
            excludedKeys: excludedKeys,
            excludedCategories: excludedCategories,
            supersededKeys: base.supersededKeys,
            scale: scale
        )

        let averageScore = Self.computeAverageScore(
            termScopedGrades: simulatedTermScoped,
            excludedKeys: excludedKeys,
            excludedCategories: excludedCategories,
            supersededKeys: base.supersededKeys
        )

        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayedGrades = Self.searchScoped(termScopedGrades, trimmedQuery: trimmedQuery)

        var preTransferBucket: [JxfwGrade] = []
        var otherExcludedBucket: [JxfwGrade] = []
        if !termScopedExcludedGrades.isEmpty {
            preTransferBucket.reserveCapacity(termScopedExcludedGrades.count)
            otherExcludedBucket.reserveCapacity(termScopedExcludedGrades.count)
            for grade in termScopedExcludedGrades {
                if base.preTransferKeys.contains(grade.filterKey) {
                    preTransferBucket.append(grade)
                } else {
                    otherExcludedBucket.append(grade)
                }
            }
        }

        let preTransferVisible = Self.searchScoped(preTransferBucket, trimmedQuery: trimmedQuery)
        let otherExcludedVisible = Self.searchScoped(otherExcludedBucket, trimmedQuery: trimmedQuery)

        let built = QueryTier(
            scale: scale,
            termScopedGrades: termScopedGrades,
            termScopedExcludedGrades: termScopedExcludedGrades,
            categories: categories,
            summary: summary,
            officialSummary: officialSummary,
            gpaDelta: gpaDelta,
            trendPoints: trendPoints,
            averageScore: averageScore,
            displayedGrades: displayedGrades,
            preTransferVisible: preTransferVisible,
            otherExcludedVisible: otherExcludedVisible,
            displayedRows: Self.makeRows(displayedGrades),
            preTransferRows: Self.makeRows(preTransferVisible),
            otherExcludedRows: Self.makeRows(otherExcludedVisible)
        )
        queryComputeCount += 1
        cachedQueryKey = key
        cachedQuery = built
        return built
    }

    private func resolveExams(
        snapshotRevision: UInt64,
        snapshot: AppSnapshot,
        grades: [JxfwGrade],
        deferredExamKeys: Set<String>,
        dismissedAutoDeferredExamKeys: Set<String>,
        hasSavedCredentials: Bool,
        autoGradeCheckEnabled: Bool,
        now: LocalDateTime
    ) -> ExamsTier {
        let nowMinute = Self.minuteQuantized(now)
        let key = ExamsKey(
            snapshotRevision: snapshotRevision,
            grades: grades,
            deferredExamKeys: deferredExamKeys,
            dismissedAutoDeferredExamKeys: dismissedAutoDeferredExamKeys,
            hasSavedCredentials: hasSavedCredentials,
            autoGradeCheckEnabled: autoGradeCheckEnabled,
            nowMinute: nowMinute
        )
        if cachedExamsKey == key, let cachedExams {
            return cachedExams
        }

        let finishedExams = ExamSchedule.build(
            snapshot: snapshot,
            now: nowMinute,
            grades: grades,
            manualDeferredKeys: deferredExamKeys,
            dismissedAutoDeferredKeys: dismissedAutoDeferredExamKeys
        ).finished

        let pendingGradeExamKeys: Set<String>
        if hasSavedCredentials, autoGradeCheckEnabled {
            pendingGradeExamKeys = Set(
                JxfwGradeCheck.pendingExamsForGradeCheck(
                    finishedExams: finishedExams,
                    now: nowMinute,
                    grades: grades
                ).map(\.key)
            )
        } else {
            pendingGradeExamKeys = []
        }

        let built = ExamsTier(
            finishedExams: finishedExams,
            pendingGradeExamKeys: pendingGradeExamKeys
        )
        examsComputeCount += 1
        cachedExamsKey = key
        cachedExams = built
        return built
    }

    private static func computeAverageScore(
        termScopedGrades: [JxfwGrade],
        excludedKeys: Set<String>,
        excludedCategories: Set<String>,
        supersededKeys: Set<String>
    ) -> Double? {
        let active = JxfwParse.filterGrades(
            termScopedGrades,
            excludedKeys: excludedKeys,
            excludedCategories: excludedCategories
        )
        var weightedSum = 0.0
        var creditSum = 0.0
        var plainSum = 0.0
        var plainCount = 0
        for grade in active {
            if JxfwParse.isDeferredGrade(grade)
                || JxfwParse.isUngradedGrade(grade)
                || supersededKeys.contains(grade.filterKey)
            {
                continue
            }
            guard
                let numeric = Double(grade.score.trimmingCharacters(in: .whitespacesAndNewlines)),
                numeric.isFinite
            else {
                continue
            }
            plainSum += numeric
            plainCount += 1
            if let credit = grade.credit, credit > 0.0 {
                weightedSum += numeric * credit
                creditSum += credit
            }
        }
        if creditSum > 0.0 {
            return weightedSum / creditSum
        }
        return plainCount > 0 ? (plainSum / Double(plainCount)) : nil
    }

    private static func searchScoped(_ list: [JxfwGrade], trimmedQuery: String) -> [JxfwGrade] {
        let filtered =
            trimmedQuery.isEmpty
            ? list
            : list.filter {
                $0.name.localizedCaseInsensitiveContains(trimmedQuery)
                    || $0.code.localizedCaseInsensitiveContains(trimmedQuery)
                    || $0.category.localizedCaseInsensitiveContains(trimmedQuery)
            }
        return filtered.sorted { lhs, rhs in
            if lhs.term != rhs.term { return lhs.term > rhs.term }
            return lhs.name < rhs.name
        }
    }

    private static func makeRows(_ list: [JxfwGrade]) -> [GradesDerivedRow] {
        var counts: [String: Int] = [:]
        counts.reserveCapacity(list.count)
        return list.map { grade in
            let base = "\(grade.filterKey)|\(grade.examType)|\(grade.status)"
            let index = counts[base, default: 0]
            counts[base] = index + 1
            return GradesDerivedRow(id: index == 0 ? base : "\(base)#\(index)", grade: grade)
        }
    }

    private static func minuteQuantized(_ now: LocalDateTime) -> LocalDateTime {
        LocalDateTime(
            date: now.date,
            time: LocalTime(hour: now.time.hour, minute: now.time.minute, second: 0)
        )
    }
}
