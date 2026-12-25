import Foundation
import GokeCoreModel

/// Scope for direct single-course editing.
public enum CourseEditScope: String, Sendable, Hashable, CaseIterable {
    /// Edit only the currently focused week.
    case thisWeek
    /// Edit the currently focused week and all following matching weeks.
    case thisAndFollowing
    /// Edit all matching weeks at the same slot (same name, weekday, periods; default for multi-week courses).
    case allSimilar
}

/// Attribute patch submitted from the direct single-course editor.
public struct SingleCoursePatch: Sendable, Hashable {
    public var name: String
    public var teacher: String
    public var room: String
    public var dayOfWeek: Int
    public var startPeriod: Int
    public var endPeriod: Int
    public var colorIndex: Int
    public var kind: EventKind
    public var remindMinutesList: [Int]
    public var suppressReminder: Bool
    public var remindPersistent: Bool
    public var note: String
    /// Optional custom start clock (`"HH:mm"`).
    public var startTime: String?
    /// Optional custom end clock (`"HH:mm"`).
    public var endTime: String?
    /// Whether to sync `name` and `colorIndex` to other weekday/period slots of the same course name in the same semester.
    public var syncNameColorToOtherSlots: Bool
    /// Optional custom week set; applied only when scope covers all matching weeks (`.allSimilar` or single-week course).
    public var weeks: Set<Int>?

    public init(
        name: String,
        teacher: String,
        room: String,
        dayOfWeek: Int,
        startPeriod: Int,
        endPeriod: Int,
        colorIndex: Int,
        kind: EventKind,
        remindMinutesList: [Int],
        suppressReminder: Bool = false,
        remindPersistent: Bool,
        note: String,
        startTime: String? = nil,
        endTime: String? = nil,
        syncNameColorToOtherSlots: Bool = false,
        weeks: Set<Int>? = nil
    ) {
        self.name = name
        self.teacher = teacher
        self.room = room
        self.dayOfWeek = dayOfWeek
        self.startPeriod = startPeriod
        self.endPeriod = endPeriod
        self.colorIndex = colorIndex
        self.kind = kind
        self.remindMinutesList = remindMinutesList
        self.suppressReminder = suppressReminder
        self.remindPersistent = remindPersistent
        self.note = note
        self.startTime = startTime
        self.endTime = endTime
        self.syncNameColorToOtherSlots = syncNameColorToOtherSlots
        self.weeks = weeks
    }
}

/// Initial slot and room values for a given `CourseEditScope` in the direct single-course editor.
public struct ScopeInitialSlot: Sendable, Hashable {
    public var dayOfWeek: Int
    public var startPeriod: Int
    public var endPeriod: Int
    public var room: String

    public init(
        dayOfWeek: Int,
        startPeriod: Int,
        endPeriod: Int,
        room: String
    ) {
        self.dayOfWeek = dayOfWeek
        self.startPeriod = startPeriod
        self.endPeriod = endPeriod
        self.room = room
    }
}

/// Pure, deterministic planner for direct single-course editing (matches Android `CourseEditPlanner.kt`):
/// - Splits or batch-updates courses according to `CourseEditScope` (`thisWeek` / `thisAndFollowing` / `allSimilar`);
/// - Coalesces non-overlapping fragments with identical attributes back into a single course to prevent fragmentation;
/// - Migrates linked tasks (`GokeTask.courseId` / `courseWeek`) and schedule exceptions (`CourseException`);
/// - Packs all mutations into a pure `[Change]` array for atomic `ChangeSet` commit and one-tap undo.
public enum CourseEditPlanner: Sendable {
    private struct MergeKey: Hashable {
        let semesterId: String
        let name: String
        let teacher: String
        let room: String
        let dayOfWeek: Int
        let startPeriod: Int
        let endPeriod: Int
        let colorIndex: Int
        let kind: EventKind
        let remindMinutesList: [Int]
        let suppressReminder: Bool
        let remindPersistent: Bool
        let startTime: String?
        let endTime: String?
    }

    private struct CourseWeekPair: Hashable {
        let courseId: String
        let week: Int
    }

    private static func mergeKey(of course: Course) -> MergeKey {
        let effective = course.effectiveRemindMinutes
        return MergeKey(
            semesterId: course.semesterId,
            name: course.name,
            teacher: course.teacher,
            room: course.room,
            dayOfWeek: course.dayOfWeek,
            startPeriod: course.startPeriod,
            endPeriod: course.endPeriod,
            colorIndex: course.colorIndex,
            kind: course.kind,
            remindMinutesList: effective,
            suppressReminder: effective.isEmpty && course.remindMinutes == 0,
            remindPersistent: course.remindPersistent,
            startTime: course.startTime,
            endTime: course.endTime
        )
    }

    /// Finds live courses sharing the same slot (semester, name, weekday, periods) as `target`, sorted by earliest week.
    public static func similarGroup(
        snapshot: AppSnapshot,
        target: Course
    ) -> [Course] {
        let matches = snapshot.courses
            .filter {
                $0.deletedAt == nil
                    && $0.semesterId == target.semesterId
                    && $0.name == target.name
                    && $0.dayOfWeek == target.dayOfWeek
                    && $0.startPeriod == target.startPeriod
                    && $0.endPeriod == target.endPeriod
            }
            .sorted { ($0.weeks.min() ?? Int.max) < ($1.weeks.min() ?? Int.max) }
        return matches.contains(where: { $0.id == target.id }) ? matches : [target]
    }

    /// Finds live courses in the same semester with the same name but located at other weekdays or period ranges.
    public static func otherNamedSlots(
        snapshot: AppSnapshot,
        target: Course
    ) -> [Course] {
        let groupIds = Set(similarGroup(snapshot: snapshot, target: target).map(\.id))
        return snapshot.courses.filter {
            $0.deletedAt == nil
                && $0.semesterId == target.semesterId
                && $0.name == target.name
                && !groupIds.contains($0.id)
        }
    }

    /// Computes available edit scopes for `focusWeek` (automatically omitting semantically equivalent options).
    public static func availableScopes(
        snapshot: AppSnapshot,
        target: Course,
        focusWeek: Int
    ) -> [CourseEditScope] {
        var allWeeks = Set<Int>()
        for c in similarGroup(snapshot: snapshot, target: target) {
            allWeeks.formUnion(c.weeks)
        }
        if allWeeks.count <= 1 {
            return [.thisWeek]
        }
        let hasBefore = allWeeks.contains(where: { $0 < focusWeek })
        let hasAfter = allWeeks.contains(where: { $0 > focusWeek })
        var scopes: [CourseEditScope] = [.thisWeek]
        if hasBefore && hasAfter {
            scopes.append(.thisAndFollowing)
        }
        scopes.append(.allSimilar)
        return scopes
    }

    /// Computes the set of weeks affected by `scope`, for UI preview hints.
    public static func affectedWeeksForScope(
        snapshot: AppSnapshot,
        target: Course,
        focusWeek: Int,
        scope: CourseEditScope
    ) -> Set<Int> {
        let group = similarGroup(snapshot: snapshot, target: target)
        switch scope {
        case .thisWeek:
            return [focusWeek]
        case .thisAndFollowing:
            var result = Set<Int>()
            for c in group {
                for w in c.weeks where w >= focusWeek {
                    result.insert(w)
                }
            }
            return result
        case .allSimilar:
            var result = Set<Int>()
            for c in group {
                result.formUnion(c.weeks)
            }
            return result
        }
    }

    /// Computes the initial note text to display in the form for `scope`.
    public static func initialNoteForScope(
        snapshot: AppSnapshot,
        target: Course,
        focusWeek: Int,
        scope: CourseEditScope,
        maxWeeks: Int = CourseNotes.defaultMaxWeeks
    ) -> String {
        let group = similarGroup(snapshot: snapshot, target: target)
        switch scope {
        case .thisWeek:
            return CourseNotes.summaryForWeek(target.note, week: focusWeek, maxWeeks: maxWeeks)
        case .thisAndFollowing:
            let segments: [(weeks: Set<Int>, note: String)] = group.compactMap { c in
                let ws = Set(c.weeks.filter { $0 >= focusWeek })
                guard !ws.isEmpty else { return nil }
                let split = CourseNotes.splitForWeeks(
                    c.note,
                    keptWeeks: c.weeks.subtracting(ws),
                    splitWeeks: ws,
                    maxWeeks: maxWeeks
                )
                return (ws, split.split)
            }
            return CourseNotes.mergeNotes(segments, maxWeeks: maxWeeks)
        case .allSimilar:
            return CourseNotes.mergeNotes(group.map { ($0.weeks, $0.note) }, maxWeeks: maxWeeks)
        }
    }

    /// Computes the initial weekday, period range, and room for `scope`
    /// (prefers an active `RESCHEDULE` exception on `focusWeek` when `scope == .thisWeek`).
    public static func initialSlotForScope(
        snapshot: AppSnapshot,
        target: Course,
        focusWeek: Int,
        scope: CourseEditScope,
        periodCount: Int? = nil
    ) -> ScopeInitialSlot {
        let weekException: CourseException? =
            if scope == .thisWeek {
                snapshot.exceptions.first(where: {
                    $0.deletedAt == nil
                        && $0.courseId == target.id
                        && $0.week == focusWeek
                        && $0.type == .RESCHEDULE
                })
            } else {
                nil
            }
        let rawDow = weekException?.newDayOfWeek ?? target.dayOfWeek
        let rawStart = weekException?.newStartPeriod ?? target.startPeriod
        let rawEnd = weekException?.newEndPeriod ?? target.endPeriod
        let rawRoom = weekException?.newRoom ?? target.room
        let clampedStart: Int
        let clampedEnd: Int
        if let periodCount {
            let maxPeriod = max(1, periodCount)
            clampedStart = min(max(1, rawStart), maxPeriod)
            clampedEnd = min(max(clampedStart, rawEnd), maxPeriod)
        } else {
            clampedStart = rawStart
            clampedEnd = max(clampedStart, rawEnd)
        }
        return ScopeInitialSlot(
            dayOfWeek: rawDow,
            startPeriod: clampedStart,
            endPeriod: clampedEnd,
            room: rawRoom
        )
    }

    /// Refreshes only unmodified slot and room fields from `nextScopeInitial` when switching scope.
    public static func resolveSlotOnScopeSwitch(
        current: ScopeInitialSlot,
        nextScopeInitial: ScopeInitialSlot,
        dayOfWeekEdited: Bool,
        startPeriodEdited: Bool,
        endPeriodEdited: Bool,
        roomEdited: Bool
    ) -> ScopeInitialSlot {
        let nextDow = dayOfWeekEdited ? current.dayOfWeek : nextScopeInitial.dayOfWeek
        let nextStart = startPeriodEdited ? current.startPeriod : nextScopeInitial.startPeriod
        let rawEnd = endPeriodEdited ? current.endPeriod : nextScopeInitial.endPeriod
        let nextEnd = max(nextStart, rawEnd)
        let nextRoom = roomEdited ? current.room : nextScopeInitial.room
        return ScopeInitialSlot(
            dayOfWeek: nextDow,
            startPeriod: nextStart,
            endPeriod: nextEnd,
            room: nextRoom
        )
    }

    /// Plans all changes for saving a single-course edit (splitting, batch-updating, coalescing, and migrating exceptions & tasks).
    public static func planSave(
        snapshot: AppSnapshot,
        targetId: String,
        focusWeek: Int,
        scope: CourseEditScope,
        patch: SingleCoursePatch,
        idGenerator: () -> String = { UUID().uuidString.lowercased() },
        maxWeeks: Int = CourseNotes.defaultMaxWeeks
    ) -> [Change] {
        guard let target = snapshot.courses.first(where: { $0.id == targetId && $0.deletedAt == nil }) else {
            return []
        }
        let cleanName = patch.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return [] }
        let cleanTeacher = patch.teacher.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRoom = patch.room.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = patch.note.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedRemind = patch.suppressReminder ? [] : Reminders.normalize(patch.remindMinutesList)
        let savedRemindMinutes: Int? = patch.suppressReminder ? 0 : normalizedRemind.first

        var origCourseOrder: [String] = []
        var origCourses: [String: Course] = [:]
        for c in snapshot.courses where c.deletedAt == nil {
            if origCourses[c.id] == nil { origCourseOrder.append(c.id) }
            origCourses[c.id] = c
        }

        var origExceptionOrder: [String] = []
        var origExceptions: [String: CourseException] = [:]
        for ex in snapshot.exceptions where ex.deletedAt == nil {
            if origExceptions[ex.id] == nil { origExceptionOrder.append(ex.id) }
            origExceptions[ex.id] = ex
        }

        var origTaskOrder: [String] = []
        var origTasks: [String: GokeTask] = [:]
        for t in snapshot.tasks where t.deletedAt == nil {
            if origTasks[t.id] == nil { origTaskOrder.append(t.id) }
            origTasks[t.id] = t
        }

        var courses = origCourses
        var courseOrder = origCourseOrder
        var exceptions = origExceptions
        var tasks = origTasks

        let group = similarGroup(snapshot: snapshot, target: target)
        let groupIds = Set(group.map(\.id))
        var allGroupWeeks = Set<Int>()
        for c in group { allGroupWeeks.formUnion(c.weeks) }
        let useCustomWeeks =
            patch.weeks != nil
            && (scope == .allSimilar || (scope == .thisWeek && allGroupWeeks.count <= 1))

        let affectedCourses: [Course]
        let origAffectedWeeks: Set<Int>
        let targetWeeks: Set<Int>
        if useCustomWeeks, let rawWeeks = patch.weeks {
            let desired = Set(rawWeeks.filter { $0 >= 1 })
            guard !desired.isEmpty else { return [] }
            affectedCourses = group
            origAffectedWeeks = allGroupWeeks
            targetWeeks = desired
        } else {
            switch scope {
            case .thisWeek:
                affectedCourses = [target]
                origAffectedWeeks = [focusWeek]
                let activeReschedule = snapshot.exceptions.first(where: {
                    $0.deletedAt == nil
                        && $0.courseId == target.id
                        && $0.week == focusWeek
                        && $0.type == .RESCHEDULE
                })
                if let newWeek = activeReschedule?.newWeek, newWeek >= 1, newWeek != focusWeek {
                    targetWeeks = [newWeek]
                } else {
                    targetWeeks = origAffectedWeeks
                }
            case .thisAndFollowing:
                affectedCourses = group.filter { c in c.weeks.contains(where: { $0 >= focusWeek }) }
                var ws = Set<Int>()
                for c in affectedCourses {
                    for w in c.weeks where w >= focusWeek { ws.insert(w) }
                }
                origAffectedWeeks = ws
                targetWeeks = origAffectedWeeks
            case .allSimilar:
                affectedCourses = group
                origAffectedWeeks = allGroupWeeks
                targetWeeks = origAffectedWeeks
            }
        }
        guard !targetWeeks.isEmpty else { return [] }

        var weekMigration: [CourseWeekPair: String] = [:]
        var courseMigration: [String: String] = [:]
        var consumedExceptions: Set<CourseWeekPair> = []
        if scope == .thisWeek {
            consumedExceptions.insert(CourseWeekPair(courseId: target.id, week: focusWeek))
        }
        var droppedExceptionPairs: Set<CourseWeekPair> = []
        let removedWeeks: Set<Int> = useCustomWeeks ? origAffectedWeeks.subtracting(targetWeeks) : []

        let targetStayWeeks: Set<Int> = useCustomWeeks ? [] : target.weeks.subtracting(origAffectedWeeks)
        let reuseTarget = targetStayWeeks.isEmpty
        let editedId = reuseTarget ? target.id : idGenerator()

        // 1. Split or remove affected source courses.
        for c in affectedCourses {
            if useCustomWeeks {
                for w in c.weeks.intersection(removedWeeks) {
                    droppedExceptionPairs.insert(CourseWeekPair(courseId: c.id, week: w))
                }
                if c.id != editedId {
                    courses.removeValue(forKey: c.id)
                    courseMigration[c.id] = editedId
                    for w in c.weeks.intersection(targetWeeks) {
                        weekMigration[CourseWeekPair(courseId: c.id, week: w)] = editedId
                    }
                }
            } else {
                let stayWeeks = c.weeks.subtracting(origAffectedWeeks)
                let moveWeeks = c.weeks.intersection(origAffectedWeeks)
                if !stayWeeks.isEmpty {
                    let split = CourseNotes.splitForWeeks(
                        c.note, keptWeeks: stayWeeks, splitWeeks: moveWeeks, maxWeeks: maxWeeks)
                    var updatedStay = c
                    updatedStay.weeks = stayWeeks
                    updatedStay.note = split.kept
                    updatedStay.userModified = c.userModified || c.source == .IMPORT
                    courses[c.id] = updatedStay
                    for w in moveWeeks {
                        weekMigration[CourseWeekPair(courseId: c.id, week: w)] = editedId
                    }
                } else if c.id != editedId {
                    courses.removeValue(forKey: c.id)
                    courseMigration[c.id] = editedId
                    for w in moveWeeks {
                        weekMigration[CourseWeekPair(courseId: c.id, week: w)] = editedId
                    }
                }
            }
        }

        // 2. Construct the edited course record.
        let candidate: Course
        if reuseTarget {
            var next = target
            next.name = cleanName
            next.teacher = cleanTeacher
            next.room = cleanRoom
            next.dayOfWeek = patch.dayOfWeek
            next.startPeriod = patch.startPeriod
            next.endPeriod = patch.endPeriod
            next.weeks = targetWeeks
            next.colorIndex = patch.colorIndex
            next.remindMinutes = savedRemindMinutes
            next.remindMinutesList = normalizedRemind
            next.note = cleanNote
            next.kind = patch.kind
            next.remindPersistent = patch.remindPersistent
            next.startTime = patch.startTime
            next.endTime = patch.endTime
            let markModified =
                target.userModified
                || (target.source == .IMPORT && JxfwSyncMapper.hasAcademicFieldDiff(before: target, after: next))
            next.userModified = markModified
            candidate = next
        } else {
            candidate = Course(
                id: editedId,
                semesterId: target.semesterId,
                name: cleanName,
                teacher: cleanTeacher,
                room: cleanRoom,
                dayOfWeek: patch.dayOfWeek,
                startPeriod: patch.startPeriod,
                endPeriod: patch.endPeriod,
                weeks: targetWeeks,
                colorIndex: patch.colorIndex,
                remindMinutes: savedRemindMinutes,
                note: cleanNote,
                source: .MANUAL,
                remindMinutesList: normalizedRemind,
                kind: patch.kind,
                remindPersistent: patch.remindPersistent,
                startTime: patch.startTime,
                endTime: patch.endTime,
                userModified: true
            )
            if courses[editedId] == nil {
                courseOrder.append(editedId)
            }
        }
        courses[editedId] = candidate

        // 3. Optional: sync name and color to other slots of the same course name in the same semester.
        if patch.syncNameColorToOtherSlots {
            for id in origCourseOrder {
                guard let other = origCourses[id],
                    other.semesterId == target.semesterId,
                    other.name == target.name,
                    !groupIds.contains(other.id),
                    var current = courses[other.id]
                else { continue }
                let nameChanged = current.name != cleanName
                current.name = cleanName
                current.colorIndex = patch.colorIndex
                current.userModified = current.userModified || (current.source == .IMPORT && nameChanged)
                courses[other.id] = current
            }
        }

        // 4. Coalesce non-overlapping fragments with identical attributes.
        let editedKey = mergeKey(of: candidate)
        let sameKeyCourses = courses.values
            .filter { mergeKey(of: $0) == editedKey }
            .sorted { lhs, rhs in
                let lhsImport = lhs.source == .IMPORT
                let rhsImport = rhs.source == .IMPORT
                if lhsImport != rhsImport { return lhsImport }
                let lhsTarget = lhs.id == target.id
                let rhsTarget = rhs.id == target.id
                if lhsTarget != rhsTarget { return lhsTarget }
                if lhs.weeks.count != rhs.weeks.count { return lhs.weeks.count > rhs.weeks.count }
                return (lhs.weeks.min() ?? Int.max) < (rhs.weeks.min() ?? Int.max)
            }

        if sameKeyCourses.count > 1 {
            var mergedWeeks = Set<Int>()
            var hasOverlap = false
            for c in sameKeyCourses {
                if !mergedWeeks.isDisjoint(with: c.weeks) {
                    hasOverlap = true
                    break
                }
                mergedWeeks.formUnion(c.weeks)
            }
            if !hasOverlap, let keeper = sameKeyCourses.first {
                let mergedNote = CourseNotes.mergeNotes(
                    sameKeyCourses.map { ($0.weeks, $0.note) },
                    maxWeeks: maxWeeks
                )
                var mergedCourse = keeper
                mergedCourse.weeks = mergedWeeks
                mergedCourse.note = mergedNote
                mergedCourse.userModified = sameKeyCourses.contains(where: \.userModified)
                courses[keeper.id] = mergedCourse

                for absorbed in sameKeyCourses.dropFirst() {
                    courses.removeValue(forKey: absorbed.id)
                    courseMigration[absorbed.id] = keeper.id
                    for w in absorbed.weeks {
                        weekMigration[CourseWeekPair(courseId: absorbed.id, week: w)] = keeper.id
                    }
                    for (k, v) in weekMigration where v == absorbed.id {
                        weekMigration[k] = keeper.id
                    }
                    for (k, v) in courseMigration where v == absorbed.id {
                        courseMigration[k] = keeper.id
                    }
                }
            }
        }

        // 5. Migrate or clean up CourseException records.
        for exId in origExceptionOrder {
            guard let ex = origExceptions[exId] else { continue }
            let pair = CourseWeekPair(courseId: ex.courseId, week: ex.week)
            if consumedExceptions.contains(pair) || droppedExceptionPairs.contains(pair) {
                exceptions.removeValue(forKey: ex.id)
                continue
            }
            let destId = weekMigration[pair] ?? courseMigration[ex.courseId]
            if let destId, destId != ex.courseId {
                var migrated = ex
                migrated.courseId = destId
                exceptions[ex.id] = migrated
            } else if courses[ex.courseId] == nil {
                exceptions.removeValue(forKey: ex.id)
            }
        }

        // 6. Migrate linked GokeTask records.
        for taskId in origTaskOrder {
            guard let t = origTasks[taskId], let cid = t.courseId else { continue }
            let cw = t.courseWeek
            let destId: String?
            if let cw {
                destId = weekMigration[CourseWeekPair(courseId: cid, week: cw)] ?? courseMigration[cid]
            } else {
                destId = courseMigration[cid]
            }
            if let destId, destId != cid, courses[destId] != nil {
                tasks[t.id] = t.withCourseLink(
                    courseId: destId,
                    courseWeek: cw,
                    dueBeforeNextClass: t.dueBeforeNextClass
                )
            }
        }

        return diffChanges(
            courseOrder: courseOrder,
            origCourses: origCourses,
            newCourses: courses,
            origExceptionOrder: origExceptionOrder,
            origExceptions: origExceptions,
            newExceptions: exceptions,
            origTaskOrder: origTaskOrder,
            origTasks: origTasks,
            newTasks: tasks
        )
    }

    /// Plans scoped deletion of a course (`thisWeek` / `thisAndFollowing` / `allSimilar`).
    public static func planDelete(
        snapshot: AppSnapshot,
        targetId: String,
        focusWeek: Int,
        scope: CourseEditScope,
        maxWeeks: Int = CourseNotes.defaultMaxWeeks
    ) -> [Change] {
        guard let target = snapshot.courses.first(where: { $0.id == targetId && $0.deletedAt == nil }) else {
            return []
        }

        var origCourseOrder: [String] = []
        var origCourses: [String: Course] = [:]
        for c in snapshot.courses where c.deletedAt == nil {
            if origCourses[c.id] == nil { origCourseOrder.append(c.id) }
            origCourses[c.id] = c
        }

        var origExceptionOrder: [String] = []
        var origExceptions: [String: CourseException] = [:]
        for ex in snapshot.exceptions where ex.deletedAt == nil {
            if origExceptions[ex.id] == nil { origExceptionOrder.append(ex.id) }
            origExceptions[ex.id] = ex
        }

        var courses = origCourses
        var exceptions = origExceptions
        let group = similarGroup(snapshot: snapshot, target: target)

        let affectedCourses: [Course]
        let dropWeeks: Set<Int>
        switch scope {
        case .thisWeek:
            affectedCourses = [target]
            dropWeeks = [focusWeek]
        case .thisAndFollowing:
            affectedCourses = group.filter { c in c.weeks.contains(where: { $0 >= focusWeek }) }
            var ws = Set<Int>()
            for c in affectedCourses {
                for w in c.weeks where w >= focusWeek { ws.insert(w) }
            }
            dropWeeks = ws
        case .allSimilar:
            affectedCourses = group
            var ws = Set<Int>()
            for c in group { ws.formUnion(c.weeks) }
            dropWeeks = ws
        }

        var droppedPairs: Set<CourseWeekPair> = []
        for c in affectedCourses {
            let stayWeeks = c.weeks.subtracting(dropWeeks)
            let removedWeeks = c.weeks.intersection(dropWeeks)
            for w in removedWeeks {
                droppedPairs.insert(CourseWeekPair(courseId: c.id, week: w))
            }
            if stayWeeks.isEmpty {
                courses.removeValue(forKey: c.id)
            } else {
                let split = CourseNotes.splitForWeeks(
                    c.note, keptWeeks: stayWeeks, splitWeeks: removedWeeks, maxWeeks: maxWeeks)
                var updated = c
                updated.weeks = stayWeeks
                updated.note = split.kept
                updated.userModified = c.userModified || c.source == .IMPORT
                courses[c.id] = updated
            }
        }

        for exId in origExceptionOrder {
            guard let ex = origExceptions[exId] else { continue }
            if courses[ex.courseId] == nil
                || droppedPairs.contains(CourseWeekPair(courseId: ex.courseId, week: ex.week))
            {
                exceptions.removeValue(forKey: ex.id)
            }
        }

        return diffChanges(
            courseOrder: origCourseOrder,
            origCourses: origCourses,
            newCourses: courses,
            origExceptionOrder: origExceptionOrder,
            origExceptions: origExceptions,
            newExceptions: exceptions,
            origTaskOrder: [],
            origTasks: [:],
            newTasks: [:]
        )
    }

    private static func diffChanges(
        courseOrder: [String],
        origCourses: [String: Course],
        newCourses: [String: Course],
        origExceptionOrder: [String],
        origExceptions: [String: CourseException],
        newExceptions: [String: CourseException],
        origTaskOrder: [String],
        origTasks: [String: GokeTask],
        newTasks: [String: GokeTask]
    ) -> [Change] {
        var changes: [Change] = []

        for id in courseOrder {
            guard let after = newCourses[id] else { continue }
            if let before = origCourses[id] {
                if after.withMeta(updatedAt: 0, deletedAt: nil) != before.withMeta(updatedAt: 0, deletedAt: nil) {
                    changes.append(.modify(before: .course(before), after: .course(after)))
                }
            } else {
                changes.append(.add(after: .course(after)))
            }
        }
        for id in courseOrder {
            if let before = origCourses[id], newCourses[id] == nil {
                changes.append(.remove(before: .course(before)))
            }
        }

        for id in origExceptionOrder {
            guard let before = origExceptions[id] else { continue }
            if let after = newExceptions[id] {
                if after.withMeta(updatedAt: 0, deletedAt: nil) != before.withMeta(updatedAt: 0, deletedAt: nil) {
                    changes.append(.modify(before: .courseException(before), after: .courseException(after)))
                }
            } else {
                changes.append(.remove(before: .courseException(before)))
            }
        }

        for id in origTaskOrder {
            guard let before = origTasks[id], let after = newTasks[id] else { continue }
            if after.withMeta(updatedAt: 0, deletedAt: nil) != before.withMeta(updatedAt: 0, deletedAt: nil) {
                changes.append(.modify(before: .task(before), after: .task(after)))
            }
        }

        return changes
    }
}
