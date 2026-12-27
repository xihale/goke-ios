import Foundation

public enum DayOverrideValidationError: String, Sendable, Hashable, Equatable {
    case missingTargetDate
    case sameSourceAndTarget
    case duplicateSourceDate
    case circularOverride
}

public struct DayOverrideConflict: Sendable, Hashable, Identifiable {
    public var id: String { "\(moved.id)|\(existing.id)" }
    public let moved: CourseOccurrence
    public let existing: CourseOccurrence

    public init(moved: CourseOccurrence, existing: CourseOccurrence) {
        self.moved = moved
        self.existing = existing
    }
}

public struct DayOverridePreview: Sendable, Hashable {
    public let validationError: DayOverrideValidationError?
    public let affectedOccurrences: [CourseOccurrence]
    public let targetExistingOccurrences: [CourseOccurrence]
    public let conflicts: [DayOverrideConflict]
    public let skippedByExceptionCount: Int
    public let excludedExamOrShiftCount: Int

    public var isValid: Bool {
        validationError == nil
    }

    public init(
        validationError: DayOverrideValidationError?,
        affectedOccurrences: [CourseOccurrence],
        targetExistingOccurrences: [CourseOccurrence],
        conflicts: [DayOverrideConflict],
        skippedByExceptionCount: Int,
        excludedExamOrShiftCount: Int
    ) {
        self.validationError = validationError
        self.affectedOccurrences = affectedOccurrences
        self.targetExistingOccurrences = targetExistingOccurrences
        self.conflicts = conflicts
        self.skippedByExceptionCount = skippedByExceptionCount
        self.excludedExamOrShiftCount = excludedExamOrShiftCount
    }
}

public enum DayScheduleOverrides {
    /// Builds a lookup table keyed by `sourceDate` (later entry wins on duplicates).
    public static func indexBySourceDate(_ overrides: [DayScheduleOverride]) -> [LocalDate: DayScheduleOverride] {
        guard !overrides.isEmpty else { return [:] }
        var map: [LocalDate: DayScheduleOverride] = [:]
        map.reserveCapacity(overrides.count)
        for ov in overrides {
            map[ov.sourceDate] = ov
        }
        return map
    }

    /// Validates a candidate override against existing rules on the semester.
    public static func validate(
        existing: [DayScheduleOverride],
        candidate: DayScheduleOverride
    ) -> DayOverrideValidationError? {
        if candidate.mode == .MOVE {
            guard let target = candidate.targetDate else {
                return .missingTargetDate
            }
            if target == candidate.sourceDate {
                return .sameSourceAndTarget
            }
        }

        let others = existing.filter { $0.id != candidate.id }
        if others.contains(where: { $0.sourceDate == candidate.sourceDate }) {
            return .duplicateSourceDate
        }

        if candidate.mode == .MOVE, let target = candidate.targetDate {
            var moveMap: [LocalDate: LocalDate] = [:]
            moveMap.reserveCapacity(others.count + 1)
            for ov in others where ov.mode == .MOVE {
                if let ovTarget = ov.targetDate {
                    moveMap[ov.sourceDate] = ovTarget
                }
            }
            moveMap[candidate.sourceDate] = target
            if hasCycle(moveMap) {
                return .circularOverride
            }
        }

        return nil
    }

    private static func hasCycle(_ moveMap: [LocalDate: LocalDate]) -> Bool {
        var state: [LocalDate: Int] = [:]  // 1 = visiting, 2 = visited
        state.reserveCapacity(moveMap.count)
        for start in moveMap.keys {
            if state[start] == 2 { continue }
            var cur: LocalDate? = start
            var path: [LocalDate] = []
            while let node = cur {
                if state[node] == 1 {
                    return true
                }
                if state[node] == 2 {
                    break
                }
                state[node] = 1
                path.append(node)
                cur = moveMap[node]
            }
            for node in path {
                state[node] = 2
            }
        }
        return false
    }

    /// Computes a non-mutating preview of applying `candidate` onto `semester`.
    public static func preview(
        semester: Semester,
        courses: [Course],
        exceptions: [CourseException],
        candidate: DayScheduleOverride
    ) -> DayOverridePreview {
        let validationError = validate(existing: semester.dayOverrides, candidate: candidate)
        let cal = SemesterCalendar(semester: semester)
        let sourceWeek = cal.weekOf(candidate.sourceDate)
        let sourceDow = candidate.sourceDate.dayOfWeek

        var exByKey: [CourseExpander.ExceptionKey: CourseException] = [:]
        if !exceptions.isEmpty {
            exByKey.reserveCapacity(exceptions.count)
            for ex in exceptions where ex.deletedAt == nil {
                exByKey[CourseExpander.ExceptionKey(courseId: ex.courseId, week: ex.week)] = ex
            }
        }

        var affected: [CourseOccurrence] = []
        var skippedByException = 0
        var excludedExamOrShift = 0

        for c in courses where c.deletedAt == nil && c.semesterId == semester.id {
            guard c.dayOfWeek == sourceDow, c.weeks.contains(sourceWeek) else { continue }
            if exByKey[CourseExpander.ExceptionKey(courseId: c.id, week: sourceWeek)] != nil {
                skippedByException += 1
                continue
            }
            if !candidate.appliesTo(c) {
                excludedExamOrShift += 1
                continue
            }
            if let baseOcc = CourseExpander.expandOne(
                cal: cal,
                course: c,
                week: sourceWeek,
                exception: nil,
                dayOverridesBySource: [:]
            ) {
                affected.append(baseOcc)
            }
        }

        let sortedAffected = CourseExpander.promoteExamOccurrences(affected).sorted { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.course.name < rhs.course.name
        }

        guard candidate.mode == .MOVE, let targetDate = candidate.targetDate else {
            return DayOverridePreview(
                validationError: validationError,
                affectedOccurrences: sortedAffected,
                targetExistingOccurrences: [],
                conflicts: [],
                skippedByExceptionCount: skippedByException,
                excludedExamOrShiftCount: excludedExamOrShift
            )
        }

        let targetExisting = CourseExpander.occurrences(
            semester: semester,
            courses: courses,
            exceptions: exceptions,
            from: targetDate,
            to: targetDate
        )

        let targetWeek = cal.weekOf(targetDate)
        var conflicts: [DayOverrideConflict] = []
        for movedBase in sortedAffected {
            let movedOcc = CourseOccurrence(
                course: movedBase.course,
                week: targetWeek,
                date: targetDate,
                startPeriod: movedBase.startPeriod,
                endPeriod: movedBase.endPeriod,
                start: targetDate.atTime(movedBase.start.time),
                end: targetDate.atTime(movedBase.end.time),
                room: movedBase.room,
                rescheduled: true,
                originalWeek: movedBase.originalWeek
            )
            for existingOcc in targetExisting where overlaps(movedOcc, existingOcc) {
                conflicts.append(DayOverrideConflict(moved: movedOcc, existing: existingOcc))
            }
        }

        return DayOverridePreview(
            validationError: validationError,
            affectedOccurrences: sortedAffected,
            targetExistingOccurrences: targetExisting,
            conflicts: conflicts,
            skippedByExceptionCount: skippedByException,
            excludedExamOrShiftCount: excludedExamOrShift
        )
    }

    private static func overlaps(_ a: CourseOccurrence, _ b: CourseOccurrence) -> Bool {
        (a.start < b.end && b.start < a.end)
            || (a.startPeriod <= b.endPeriod && b.startPeriod <= a.endPeriod)
    }
}
