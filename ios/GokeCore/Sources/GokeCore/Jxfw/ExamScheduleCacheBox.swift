import Foundation
import GokeCoreModel

/// `@MainActor` two-stage revision-keyed cache box for `ExamSchedule` derived data.
///
/// - Stage 1 caches raw exam extraction (`ExamSchedule.collectRaw`) keyed by
///   `(examRevision, semesterId, fallbackBadge)`.
/// - Stage 2 caches classified `ExamScheduleState` (`ExamSchedule.classify`) keyed by
///   `(examRevision, semesterId, fallbackBadge, deferredExamKeys, dismissedAutoDeferredExamKeys, gradesSignature)`
///   plus the `[validFrom, validUntil)` window bounded by adjacent exam start/end timestamps.
@MainActor
public final class ExamScheduleCacheBox {
    /// Compact in-memory signature for `[JxfwGrade]` covering all fields relevant to
    /// deferred-grade detection and superseded-grade resolution.
    public struct GradesSignature: Hashable, Sendable {
        public let count: Int
        public let digest: Int

        public static let empty = GradesSignature(count: 0, digest: 0)

        public init(grades: [JxfwGrade]) {
            guard !grades.isEmpty else {
                self.count = 0
                self.digest = 0
                return
            }
            var hasher = Hasher()
            hasher.combine(grades.count)
            for grade in grades {
                hasher.combine(grade.term)
                hasher.combine(grade.code)
                hasher.combine(grade.name)
                hasher.combine(grade.credit)
                hasher.combine(grade.score)
                hasher.combine(grade.gpa)
                hasher.combine(grade.status)
                hasher.combine(grade.examType)
                hasher.combine(grade.unevaluated)
            }
            self.count = grades.count
            self.digest = hasher.finalize()
        }

        private init(count: Int, digest: Int) {
            self.count = count
            self.digest = digest
        }
    }

    private struct RawKey: Hashable {
        let examRevision: UInt64
        let semesterId: String?
        let fallbackBadge: String
    }

    private struct StateKey: Hashable {
        let examRevision: UInt64
        let semesterId: String?
        let fallbackBadge: String
        let deferredExamKeys: Set<String>
        let dismissedAutoDeferredExamKeys: Set<String>
        let gradesSignature: GradesSignature
    }

    private struct CachedState {
        let state: ExamScheduleState
        let validFrom: LocalDateTime?
        let validUntil: LocalDateTime?

        func isValid(at now: LocalDateTime) -> Bool {
            if let validFrom, now < validFrom {
                return false
            }
            if let validUntil, now >= validUntil {
                return false
            }
            return true
        }
    }

    private static let maxStateEntriesPerRevision = 8

    private var cachedExamRevision: UInt64?
    private var rawCache: [RawKey: [ExamSchedule.RawExam]] = [:]
    private var stateCache: [StateKey: CachedState] = [:]

    public private(set) var rawComputeCount: Int = 0
    public private(set) var stateComputeCount: Int = 0

    public init() {}

    public func clear() {
        cachedExamRevision = nil
        rawCache.removeAll(keepingCapacity: true)
        stateCache.removeAll(keepingCapacity: true)
    }

    public func schedule(
        snapshot: AppSnapshot,
        examRevision: UInt64,
        now: LocalDateTime,
        grades: [JxfwGrade] = [],
        manualDeferredKeys: Set<String> = [],
        dismissedAutoDeferredKeys: Set<String> = [],
        semesterId: String? = nil,
        fallbackBadge: String = "考试",
        gradesSignature: GradesSignature? = nil
    ) -> ExamScheduleState {
        if cachedExamRevision != examRevision {
            cachedExamRevision = examRevision
            rawCache.removeAll(keepingCapacity: true)
            stateCache.removeAll(keepingCapacity: true)
        }

        let resolvedGradesSignature = gradesSignature ?? GradesSignature(grades: grades)
        let stateKey = StateKey(
            examRevision: examRevision,
            semesterId: semesterId,
            fallbackBadge: fallbackBadge,
            deferredExamKeys: manualDeferredKeys,
            dismissedAutoDeferredExamKeys: dismissedAutoDeferredKeys,
            gradesSignature: resolvedGradesSignature
        )

        if let cached = stateCache[stateKey], cached.isValid(at: now) {
            return cached.state
        }

        let rawKey = RawKey(
            examRevision: examRevision,
            semesterId: semesterId,
            fallbackBadge: fallbackBadge
        )
        let raw: [ExamSchedule.RawExam]
        if let cachedRaw = rawCache[rawKey] {
            raw = cachedRaw
        } else {
            let collected = ExamSchedule.collectRaw(
                snapshot: snapshot,
                semesterId: semesterId,
                fallbackBadge: fallbackBadge
            )
            rawCache[rawKey] = collected
            rawComputeCount += 1
            raw = collected
        }

        let built = ExamSchedule.classify(
            raw: raw,
            now: now,
            grades: grades,
            manualDeferredKeys: manualDeferredKeys,
            dismissedAutoDeferredKeys: dismissedAutoDeferredKeys
        )
        stateComputeCount += 1

        let bounds = Self.validityBounds(for: raw, at: now)
        if stateCache.count >= Self.maxStateEntriesPerRevision, stateCache[stateKey] == nil {
            stateCache.removeAll(keepingCapacity: true)
        }
        stateCache[stateKey] = CachedState(
            state: built,
            validFrom: bounds.validFrom,
            validUntil: bounds.validUntil
        )
        return built
    }

    /// Computes `[validFrom, validUntil)` around `now` from all exam start/end timestamps in `raw`.
    /// Within this interval no exam can transition between `.upcoming`, `.inProgress`, and `.finished`.
    private static func validityBounds(
        for raw: [ExamSchedule.RawExam],
        at now: LocalDateTime
    ) -> (validFrom: LocalDateTime?, validUntil: LocalDateTime?) {
        var validFrom: LocalDateTime?
        var validUntil: LocalDateTime?

        for item in raw {
            updateBounds(boundary: item.start, now: now, validFrom: &validFrom, validUntil: &validUntil)
            updateBounds(boundary: item.end, now: now, validFrom: &validFrom, validUntil: &validUntil)
        }

        return (validFrom, validUntil)
    }

    private static func updateBounds(
        boundary: LocalDateTime,
        now: LocalDateTime,
        validFrom: inout LocalDateTime?,
        validUntil: inout LocalDateTime?
    ) {
        if boundary <= now {
            if let currentFrom = validFrom {
                if boundary > currentFrom {
                    validFrom = boundary
                }
            } else {
                validFrom = boundary
            }
        } else {
            if let currentUntil = validUntil {
                if boundary < currentUntil {
                    validUntil = boundary
                }
            } else {
                validUntil = boundary
            }
        }
    }
}
