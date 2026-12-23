import Foundation
import GokeCoreModel

/// Immutable snapshot of an existing Apple Calendar `EKEvent` used for course diffing.
public struct EventKitCourseEventSnapshot: Sendable, Equatable {
    public let eventIdentifier: String?
    public let externalIdentifier: String?
    public let calendarIdentifier: String?
    public let title: String?
    public let location: String?
    public let startDate: Date?
    public let endDate: Date?
    public let isAllDay: Bool
    public let notes: String?
    /// Relative alarm offsets in seconds; `nil` represents an absolute-date alarm.
    public let alarmRelativeOffsets: [TimeInterval?]

    public init(
        eventIdentifier: String? = nil,
        externalIdentifier: String? = nil,
        calendarIdentifier: String?,
        title: String?,
        location: String?,
        startDate: Date?,
        endDate: Date?,
        isAllDay: Bool,
        notes: String?,
        alarmRelativeOffsets: [TimeInterval?]
    ) {
        self.eventIdentifier = eventIdentifier
        self.externalIdentifier = externalIdentifier
        self.calendarIdentifier = calendarIdentifier
        self.title = title
        self.location = location
        self.startDate = startDate
        self.endDate = endDate
        self.isAllDay = isAllDay
        self.notes = notes
        self.alarmRelativeOffsets = alarmRelativeOffsets
    }
}

/// Target Apple Calendar representation for a single `CourseOccurrence`.
public struct EventKitCourseExportSpec: Sendable, Equatable {
    public let calendarIdentifier: String
    public let title: String
    public let location: String
    public let startDate: Date
    public let endDate: Date
    public let isAllDay: Bool
    public let notes: String
    public let alarmRelativeOffset: TimeInterval?

    public init(
        calendarIdentifier: String,
        title: String,
        location: String,
        startDate: Date,
        endDate: Date,
        isAllDay: Bool = false,
        notes: String,
        alarmRelativeOffset: TimeInterval?
    ) {
        self.calendarIdentifier = calendarIdentifier
        self.title = title
        self.location = location
        self.startDate = startDate
        self.endDate = endDate
        self.isAllDay = isAllDay
        self.notes = notes
        self.alarmRelativeOffset = alarmRelativeOffset
    }

    /// Formats the user-visible course note body (before attaching the `[goke:course:<id>]` sync tag).
    public static func noteBody(for occurrence: CourseOccurrence) -> String {
        occurrence.course.teacher.isEmpty
            ? occurrence.course.note
            : "教师：\(occurrence.course.teacher)\n\(occurrence.course.note)"
    }

    /// Builds the target export specification for a course occurrence.
    public static func make(
        occurrence: CourseOccurrence,
        targetCalendarId: String,
        formattedNotes: String,
        timeZone: TimeZone
    ) -> EventKitCourseExportSpec {
        let alarmOffset: TimeInterval? =
            if let remind = occurrence.course.remindMinutes, remind >= 0 {
                -TimeInterval(remind * 60)
            } else {
                nil
            }
        return EventKitCourseExportSpec(
            calendarIdentifier: targetCalendarId,
            title: occurrence.course.name,
            location: occurrence.room,
            startDate: occurrence.start.toDate(in: timeZone),
            endDate: occurrence.end.toDate(in: timeZone),
            isAllDay: false,
            notes: formattedNotes,
            alarmRelativeOffset: alarmOffset
        )
    }
}

/// Pure diff and query helpers for `EventKitBridge.exportCourses`.
public enum EventKitCourseEventDiff {
    public static let dateToleranceSeconds: TimeInterval = 1

    /// Returns `true` when any exported field of `existing` differs from `target`.
    public static func needsUpdate(
        existing: EventKitCourseEventSnapshot,
        target: EventKitCourseExportSpec
    ) -> Bool {
        let startChanged =
            existing.startDate.map { abs($0.timeIntervalSince(target.startDate)) > dateToleranceSeconds } ?? true
        let endChanged =
            existing.endDate.map { abs($0.timeIntervalSince(target.endDate)) > dateToleranceSeconds } ?? true

        return (existing.calendarIdentifier ?? "") != target.calendarIdentifier
            || (existing.title ?? "") != target.title
            || (existing.location ?? "") != target.location
            || startChanged
            || endChanged
            || existing.isAllDay != target.isAllDay
            || (existing.notes ?? "") != target.notes
            || !alarmsMatch(existing: existing.alarmRelativeOffsets, expected: target.alarmRelativeOffset)
    }

    /// Returns `true` when the persisted link metadata needs to be created or updated.
    public static func needsLinkUpdate(
        existingGokeId: String?,
        existingEventId: String?,
        existingExternalId: String?,
        existingCalendarId: String?,
        isCourseKind: Bool,
        targetLinkKey: String,
        eventId: String,
        externalId: String?,
        calendarId: String
    ) -> Bool {
        existingGokeId != targetLinkKey
            || existingEventId != eventId
            || existingExternalId != externalId
            || existingCalendarId != calendarId
            || !isCourseKind
    }

    /// Collects deduplicated calendar identifiers covering the target calendar
    /// and any previously linked course calendars.
    public static func queryCalendarIdentifiers(
        targetCalendarId: String,
        linkedCourseCalendarIds: [String]
    ) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        if !targetCalendarId.isEmpty, seen.insert(targetCalendarId).inserted {
            result.append(targetCalendarId)
        }
        for id in linkedCourseCalendarIds where !id.isEmpty {
            if seen.insert(id).inserted {
                result.append(id)
            }
        }
        return result
    }

    private static func alarmsMatch(existing: [TimeInterval?], expected: TimeInterval?) -> Bool {
        guard let expected else {
            return existing.isEmpty
        }
        guard existing.count == 1, let actual = existing[0] else {
            return false
        }
        return abs(actual - expected) <= dateToleranceSeconds
    }
}

/// Tracks in-flight EventKit commits and a narrow post-commit echo window to suppress self-originated
/// `.EKEventStoreChanged` notifications without masking genuine external Apple Calendar edits.
public struct EventKitStoreChangeSuppressor: Sendable, Equatable {
    public static let defaultEchoWindowSeconds: TimeInterval = 2.0

    private var activeCommitDepth: Int = 0
    private var suppressUntilUptime: TimeInterval?

    public init() {}

    public mutating func beginCommit() {
        activeCommitDepth += 1
    }

    public mutating func endCommit(
        nowUptime: TimeInterval,
        echoWindow: TimeInterval = Self.defaultEchoWindowSeconds
    ) {
        activeCommitDepth = max(0, activeCommitDepth - 1)
        let deadline = nowUptime + max(0, echoWindow)
        if let existing = suppressUntilUptime {
            suppressUntilUptime = max(existing, deadline)
        } else {
            suppressUntilUptime = deadline
        }
    }

    public func shouldSuppress(nowUptime: TimeInterval) -> Bool {
        if activeCommitDepth > 0 {
            return true
        }
        guard let suppressUntilUptime else {
            return false
        }
        return nowUptime <= suppressUntilUptime
    }
}
