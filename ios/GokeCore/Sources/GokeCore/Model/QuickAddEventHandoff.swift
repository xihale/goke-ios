import Foundation
import GokeCoreModel

/// Complete prefill draft transferred from `QuickAddSheet` ("新建日程" / "手动添加考试") to `EventEditView`.
public struct EventEditDraft: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var title: String
    public var note: String
    public var kind: EventKind
    public var start: LocalDateTime?
    public var end: LocalDateTime?
    public var allDay: Bool
    public var remindMinutesList: [Int]
    public var recurrence: Recurrence?

    public init(
        id: UUID = UUID(),
        title: String = "",
        note: String = "",
        kind: EventKind = .NORMAL,
        start: LocalDateTime? = nil,
        end: LocalDateTime? = nil,
        allDay: Bool = false,
        remindMinutesList: [Int] = [],
        recurrence: Recurrence? = nil
    ) {
        self.id = id
        self.title = title
        self.note = note
        self.kind = kind
        self.start = start
        self.end = end
        self.allDay = allDay
        self.remindMinutesList = remindMinutesList
        self.recurrence = recurrence
    }
}

/// Pure, testable mapping from resolved QuickAdd fields to `EventEditDraft`.
public enum QuickAddEventHandoffMapper {
    public static func makeEventDraft(
        title: String,
        note: String,
        kind: EventKind,
        due: LocalDateTime?,
        dueHasTime: Bool,
        startDate: LocalDate?,
        blockStart: LocalDateTime?,
        blockMinutes: Int?,
        anchorDate: LocalDate?,
        remindMinutesList: [Int],
        recurrence: Recurrence?,
        nowTime: LocalTime = LocalDateTime.now().time
    ) -> EventEditDraft {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedReminds = Reminders.normalize(remindMinutesList)

        let start: LocalDateTime?
        let end: LocalDateTime?
        let allDay: Bool

        if kind == .COUNTDOWN {
            allDay = true
            if let date = blockStart?.date ?? due?.date ?? startDate ?? anchorDate {
                start = date.atStartOfDay()
                end = date.atTime(.endOfDay)
            } else {
                start = nil
                end = nil
            }
        } else if let blockStart, let blockMinutes, blockMinutes > 0 {
            allDay = false
            start = blockStart
            end = blockStart.addingMinutes(blockMinutes)
        } else if let due {
            if dueHasTime {
                allDay = false
                start = due
                end = due.addingHours(1)
            } else {
                allDay = true
                start = due.date.atStartOfDay()
                end = due.date.atTime(.endOfDay)
            }
        } else if let fallbackDate = startDate ?? anchorDate {
            allDay = false
            let nextHour = min(22, max(8, nowTime.hour + 1))
            let startLDT = fallbackDate.atTime(hour: nextHour, minute: 0)
            start = startLDT
            end = startLDT.addingHours(1)
        } else {
            allDay = false
            start = nil
            end = nil
        }

        return EventEditDraft(
            title: trimmedTitle,
            note: trimmedNote,
            kind: kind,
            start: start,
            end: end,
            allDay: allDay,
            remindMinutesList: normalizedReminds,
            recurrence: recurrence
        )
    }
}

/// Pure, testable dirty-draft detection for `QuickAddSheet` dismiss protection.
public enum QuickAddDraftGuard {
    public static func hasDraft(
        title: String,
        note: String,
        hasManualDateTimeOverride: Bool,
        tags: [String],
        remindMinutesList: [Int],
        hasRecurrence: Bool,
        bypassGuard: Bool = false
    ) -> Bool {
        guard !bypassGuard else { return false }
        if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if hasManualDateTimeOverride {
            return true
        }
        if !tags.isEmpty {
            return true
        }
        if !remindMinutesList.isEmpty {
            return true
        }
        if hasRecurrence {
            return true
        }
        return false
    }
}
