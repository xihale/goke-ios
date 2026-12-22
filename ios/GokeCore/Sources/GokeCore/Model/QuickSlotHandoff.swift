import Foundation
import GokeCoreModel

/// Entry kind selectable in `TimetableQuickSlotSheet`.
public enum QuickSlotKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case todo
    case shift
    case course
    case exam

    public var id: String { rawValue }
}

/// Week recurrence scope selectable in `TimetableQuickSlotSheet`.
public enum QuickWeekScope: String, CaseIterable, Identifiable, Hashable, Sendable {
    case thisWeek
    case allWeeks
    case oddWeeks
    case evenWeeks

    public var id: String { rawValue }

    public func resolveWeeks(currentWeek: Int, totalWeeks: Int) -> Set<Int> {
        let maxW = max(1, totalWeeks)
        let clamped = min(max(1, currentWeek), maxW)
        switch self {
        case .thisWeek:
            return [clamped]
        case .allWeeks:
            return Set(1...maxW)
        case .oddWeeks:
            let set = Set((1...maxW).filter { $0 % 2 == 1 })
            return set.isEmpty ? [clamped] : set
        case .evenWeeks:
            let set = Set((1...maxW).filter { $0 % 2 == 0 })
            return set.isEmpty ? [clamped] : set
        }
    }
}

/// Clamped `[startPeriod, endPeriod]` bounds for quick-slot period selection.
public struct QuickSlotPeriodRange: Equatable, Hashable, Sendable {
    public let startPeriod: Int
    public let endPeriod: Int

    public init(startPeriod: Int, endPeriod: Int) {
        self.startPeriod = startPeriod
        self.endPeriod = endPeriod
    }
}

/// Typed course/shift/exam handoff payload emitted when switching from
/// `TimetableQuickSlotSheet` to the full `CourseEditView`.
public struct QuickSlotCourseHandoff: Identifiable, Equatable, Hashable, Sendable {
    public let title: String
    public let roomOrNote: String
    public let weekScope: QuickWeekScope
    public let dow: Int
    public let startPeriod: Int
    public let endPeriod: Int
    public let week: Int
    public let kind: QuickSlotKind
    public let colorIndex: Int

    public var id: String {
        "\(kind.rawValue):\(week):\(dow):\(startPeriod)-\(endPeriod):\(weekScope.rawValue):\(colorIndex):\(title):\(roomOrNote)"
    }

    public init(
        title: String,
        roomOrNote: String,
        weekScope: QuickWeekScope,
        dow: Int,
        startPeriod: Int,
        endPeriod: Int,
        week: Int,
        kind: QuickSlotKind,
        colorIndex: Int
    ) {
        self.title = title
        self.roomOrNote = roomOrNote
        self.weekScope = weekScope
        self.dow = dow
        self.startPeriod = startPeriod
        self.endPeriod = endPeriod
        self.week = week
        self.kind = kind
        self.colorIndex = colorIndex
    }
}

/// Resolved prefill fields ready to initialize `CourseEditView`.
public struct QuickSlotResolvedCourseDraft: Equatable, Hashable, Sendable {
    public let title: String
    public let room: String
    public let dayOfWeek: Int
    public let startPeriod: Int
    public let endPeriod: Int
    public let week: Int
    public let weeks: Set<Int>
    public let eventKind: EventKind
    public let remindPersistent: Bool
    public let colorIndex: Int

    public init(
        title: String,
        room: String,
        dayOfWeek: Int,
        startPeriod: Int,
        endPeriod: Int,
        week: Int,
        weeks: Set<Int>,
        eventKind: EventKind,
        remindPersistent: Bool,
        colorIndex: Int
    ) {
        self.title = title
        self.room = room
        self.dayOfWeek = dayOfWeek
        self.startPeriod = startPeriod
        self.endPeriod = endPeriod
        self.week = week
        self.weeks = weeks
        self.eventKind = eventKind
        self.remindPersistent = remindPersistent
        self.colorIndex = colorIndex
    }
}

/// Resolved prefill fields ready to initialize `TodoEditDraft` / `TodoEditView`.
public struct QuickSlotTodoHandoff: Equatable, Hashable, Sendable {
    public let title: String
    public let note: String
    public let blockStart: LocalDateTime?
    public let blockMinutes: Int

    public init(
        title: String,
        note: String,
        blockStart: LocalDateTime?,
        blockMinutes: Int
    ) {
        self.title = title
        self.note = note
        self.blockStart = blockStart
        self.blockMinutes = blockMinutes
    }
}

/// Pure, testable draft-mapping helpers for `TimetableQuickSlotSheet` full-editor handoff.
public enum QuickSlotHandoffMapper {
    public static func clampPeriodRange(
        startPeriod: Int,
        endPeriod: Int,
        maxPeriod: Int
    ) -> QuickSlotPeriodRange {
        let upper = max(1, maxPeriod)
        let sp = min(max(1, startPeriod), upper)
        let ep = min(max(sp, endPeriod), upper)
        return QuickSlotPeriodRange(startPeriod: sp, endPeriod: ep)
    }

    public static func durationMinutes(
        startTime: LocalTime,
        endTime: LocalTime
    ) -> Int {
        max(15, min(720, (endTime.totalSeconds - startTime.totalSeconds) / 60))
    }

    public static func makeCourseHandoff(
        title: String,
        roomOrNote: String,
        weekScope: QuickWeekScope,
        days: [Int],
        startPeriod: Int,
        endPeriod: Int,
        maxPeriod: Int,
        week: Int,
        kind: QuickSlotKind,
        colorIndex: Int
    ) -> QuickSlotCourseHandoff {
        let clamped = clampPeriodRange(
            startPeriod: startPeriod,
            endPeriod: endPeriod,
            maxPeriod: maxPeriod
        )
        let firstDow = min(max(1, days.first ?? 1), 7)
        return QuickSlotCourseHandoff(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            roomOrNote: roomOrNote.trimmingCharacters(in: .whitespacesAndNewlines),
            weekScope: weekScope,
            dow: firstDow,
            startPeriod: clamped.startPeriod,
            endPeriod: clamped.endPeriod,
            week: max(1, week),
            kind: kind,
            colorIndex: colorIndex
        )
    }

    public static func resolveCourseDraft(
        _ handoff: QuickSlotCourseHandoff,
        totalWeeks: Int,
        maxPeriod: Int
    ) -> QuickSlotResolvedCourseDraft {
        let maxW = max(1, totalWeeks)
        let clampedWeek = min(max(1, handoff.week), maxW)
        let clampedPeriods = clampPeriodRange(
            startPeriod: handoff.startPeriod,
            endPeriod: handoff.endPeriod,
            maxPeriod: maxPeriod
        )
        let eventKind: EventKind =
            switch handoff.kind {
            case .shift: .SHIFT
            case .exam: .EXAM
            case .course, .todo: .NORMAL
            }
        let weeks: Set<Int> =
            handoff.kind == .exam
            ? [clampedWeek]
            : handoff.weekScope.resolveWeeks(currentWeek: clampedWeek, totalWeeks: maxW)

        return QuickSlotResolvedCourseDraft(
            title: handoff.title.trimmingCharacters(in: .whitespacesAndNewlines),
            room: handoff.roomOrNote.trimmingCharacters(in: .whitespacesAndNewlines),
            dayOfWeek: min(max(1, handoff.dow), 7),
            startPeriod: clampedPeriods.startPeriod,
            endPeriod: clampedPeriods.endPeriod,
            week: clampedWeek,
            weeks: weeks,
            eventKind: eventKind,
            remindPersistent: eventKind == .EXAM,
            colorIndex: handoff.colorIndex
        )
    }

    public static func makeTodoHandoff(
        title: String,
        roomOrNote: String,
        dates: [LocalDate],
        startTime: LocalTime,
        endTime: LocalTime
    ) -> QuickSlotTodoHandoff {
        let blockStart = dates.first.map { LocalDateTime(date: $0, time: startTime) }
        return QuickSlotTodoHandoff(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            note: roomOrNote.trimmingCharacters(in: .whitespacesAndNewlines),
            blockStart: blockStart,
            blockMinutes: durationMinutes(startTime: startTime, endTime: endTime)
        )
    }
}
