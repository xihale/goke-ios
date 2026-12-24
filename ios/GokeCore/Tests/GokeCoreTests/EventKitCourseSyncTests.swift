import Foundation
import Testing
@testable import GokeCore

@Suite("EventKit Course Export Diff & Self-Change Suppression")
struct EventKitCourseSyncTests {
    private let utc = TimeZone(secondsFromGMT: 0) ?? .current

    private func makeOccurrence(
        name: String = "高等数学",
        teacher: String = "张老师",
        room: String = "教1-101",
        note: String = "带教材",
        remindMinutes: Int? = 15,
        startHour: Int = 8,
        endHour: Int = 9
    ) -> CourseOccurrence {
        let course = Course(
            id: "course-1",
            semesterId: "sem-1",
            name: name,
            teacher: teacher,
            room: room,
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1, 2],
            remindMinutes: remindMinutes,
            note: note
        )
        let date = LocalDate(year: 2026, month: 9, day: 7)
        return CourseOccurrence(
            course: course,
            week: 1,
            date: date,
            startPeriod: 1,
            endPeriod: 2,
            start: LocalDateTime(date: date, time: LocalTime(hour: startHour, minute: 0)),
            end: LocalDateTime(date: date, time: LocalTime(hour: endHour, minute: 40)),
            room: room,
            rescheduled: false
        )
    }

    private func makeMatchingSnapshot(
        for spec: EventKitCourseExportSpec,
        calendarIdentifier: String? = nil,
        title: String? = nil,
        location: String?? = nil,
        startDate: Date?? = nil,
        endDate: Date?? = nil,
        isAllDay: Bool? = nil,
        notes: String?? = nil,
        alarmRelativeOffsets: [TimeInterval?]? = nil
    ) -> EventKitCourseEventSnapshot {
        let defaultLocation: String? = spec.location.isEmpty ? nil : spec.location
        let defaultAlarms: [TimeInterval?] = spec.alarmRelativeOffset.map { [$0] } ?? []
        return EventKitCourseEventSnapshot(
            eventIdentifier: "ek-1",
            externalIdentifier: "ext-1",
            calendarIdentifier: calendarIdentifier ?? spec.calendarIdentifier,
            title: title ?? spec.title,
            location: location ?? defaultLocation,
            startDate: startDate ?? spec.startDate,
            endDate: endDate ?? spec.endDate,
            isAllDay: isAllDay ?? spec.isAllDay,
            notes: notes ?? spec.notes,
            alarmRelativeOffsets: alarmRelativeOffsets ?? defaultAlarms
        )
    }

    @Test("Identical course event does not need update")
    func identicalCourseEventNeedsNoUpdate() {
        let occ = makeOccurrence()
        let noteBody = EventKitCourseExportSpec.noteBody(for: occ)
        let notes = "\(noteBody)\n\n[goke:course:\(occ.id)]"
        let spec = EventKitCourseExportSpec.make(
            occurrence: occ,
            targetCalendarId: "cal-goke",
            formattedNotes: notes,
            timeZone: utc
        )
        let snapshot = makeMatchingSnapshot(for: spec)

        #expect(EventKitCourseEventDiff.needsUpdate(existing: snapshot, target: spec) == false)
    }

    @Test("Empty room matches both nil and empty location without spurious updates")
    func emptyRoomMatchesNilAndEmptyLocation() {
        let occ = makeOccurrence(room: "")
        let spec = EventKitCourseExportSpec.make(
            occurrence: occ,
            targetCalendarId: "cal-goke",
            formattedNotes: "[goke:course:\(occ.id)]",
            timeZone: utc
        )

        let nilLocationSnapshot = makeMatchingSnapshot(for: spec, location: .some(nil))
        let emptyLocationSnapshot = makeMatchingSnapshot(for: spec, location: .some(""))

        #expect(EventKitCourseEventDiff.needsUpdate(existing: nilLocationSnapshot, target: spec) == false)
        #expect(EventKitCourseEventDiff.needsUpdate(existing: emptyLocationSnapshot, target: spec) == false)
    }

    @Test("Sub-second timestamp drift within tolerance does not trigger update")
    func subSecondTimestampDriftIsIgnored() {
        let occ = makeOccurrence()
        let spec = EventKitCourseExportSpec.make(
            occurrence: occ,
            targetCalendarId: "cal-goke",
            formattedNotes: "[goke:course:\(occ.id)]",
            timeZone: utc
        )
        let snapshot = makeMatchingSnapshot(
            for: spec,
            startDate: .some(spec.startDate.addingTimeInterval(0.5)),
            endDate: .some(spec.endDate.addingTimeInterval(-0.5))
        )

        #expect(EventKitCourseEventDiff.needsUpdate(existing: snapshot, target: spec) == false)
    }

    @Test("Changing any exported field triggers an update")
    func mutatingAnyExportedFieldTriggersUpdate() {
        let occ = makeOccurrence()
        let noteBody = EventKitCourseExportSpec.noteBody(for: occ)
        let notes = "\(noteBody)\n\n[goke:course:\(occ.id)]"
        let spec = EventKitCourseExportSpec.make(
            occurrence: occ,
            targetCalendarId: "cal-goke",
            formattedNotes: notes,
            timeZone: utc
        )

        let calendarChanged = makeMatchingSnapshot(for: spec, calendarIdentifier: "cal-other")
        let titleChanged = makeMatchingSnapshot(for: spec, title: "线性代数")
        let locationChanged = makeMatchingSnapshot(for: spec, location: .some("教2-202"))
        let startChanged = makeMatchingSnapshot(for: spec, startDate: .some(spec.startDate.addingTimeInterval(60)))
        let endChanged = makeMatchingSnapshot(for: spec, endDate: .some(spec.endDate.addingTimeInterval(60)))
        let missingStart = makeMatchingSnapshot(for: spec, startDate: .some(nil))
        let allDayChanged = makeMatchingSnapshot(for: spec, isAllDay: true)
        let notesChanged = makeMatchingSnapshot(for: spec, notes: .some("旧备注\n\n[goke:course:\(occ.id)]"))
        let alarmChanged = makeMatchingSnapshot(for: spec, alarmRelativeOffsets: [-1800])

        #expect(EventKitCourseEventDiff.needsUpdate(existing: calendarChanged, target: spec) == true)
        #expect(EventKitCourseEventDiff.needsUpdate(existing: titleChanged, target: spec) == true)
        #expect(EventKitCourseEventDiff.needsUpdate(existing: locationChanged, target: spec) == true)
        #expect(EventKitCourseEventDiff.needsUpdate(existing: startChanged, target: spec) == true)
        #expect(EventKitCourseEventDiff.needsUpdate(existing: endChanged, target: spec) == true)
        #expect(EventKitCourseEventDiff.needsUpdate(existing: missingStart, target: spec) == true)
        #expect(EventKitCourseEventDiff.needsUpdate(existing: allDayChanged, target: spec) == true)
        #expect(EventKitCourseEventDiff.needsUpdate(existing: notesChanged, target: spec) == true)
        #expect(EventKitCourseEventDiff.needsUpdate(existing: alarmChanged, target: spec) == true)
    }

    @Test("Alarm diff handles nil, zero, multiple, and absolute-date alarms accurately")
    func alarmDiffEdgeCases() {
        let withReminderOcc = makeOccurrence(remindMinutes: 15)
        let withReminderSpec = EventKitCourseExportSpec.make(
            occurrence: withReminderOcc,
            targetCalendarId: "cal-goke",
            formattedNotes: "[goke:course:\(withReminderOcc.id)]",
            timeZone: utc
        )
        #expect(
            EventKitCourseEventDiff.needsUpdate(
                existing: makeMatchingSnapshot(for: withReminderSpec, alarmRelativeOffsets: []),
                target: withReminderSpec
            ) == true
        )
        #expect(
            EventKitCourseEventDiff.needsUpdate(
                existing: makeMatchingSnapshot(for: withReminderSpec, alarmRelativeOffsets: [-900, -1800]),
                target: withReminderSpec
            ) == true
        )
        #expect(
            EventKitCourseEventDiff.needsUpdate(
                existing: makeMatchingSnapshot(for: withReminderSpec, alarmRelativeOffsets: [nil]),
                target: withReminderSpec
            ) == true
        )

        let zeroReminderOcc = makeOccurrence(remindMinutes: 0)
        let zeroReminderSpec = EventKitCourseExportSpec.make(
            occurrence: zeroReminderOcc,
            targetCalendarId: "cal-goke",
            formattedNotes: "[goke:course:\(zeroReminderOcc.id)]",
            timeZone: utc
        )
        #expect(
            EventKitCourseEventDiff.needsUpdate(
                existing: makeMatchingSnapshot(for: zeroReminderSpec, alarmRelativeOffsets: [0]),
                target: zeroReminderSpec
            ) == false
        )
        #expect(
            EventKitCourseEventDiff.needsUpdate(
                existing: makeMatchingSnapshot(for: zeroReminderSpec, alarmRelativeOffsets: []),
                target: zeroReminderSpec
            ) == true
        )

        let noReminderOcc = makeOccurrence(remindMinutes: nil)
        let noReminderSpec = EventKitCourseExportSpec.make(
            occurrence: noReminderOcc,
            targetCalendarId: "cal-goke",
            formattedNotes: "[goke:course:\(noReminderOcc.id)]",
            timeZone: utc
        )
        #expect(
            EventKitCourseEventDiff.needsUpdate(
                existing: makeMatchingSnapshot(for: noReminderSpec, alarmRelativeOffsets: []),
                target: noReminderSpec
            ) == false
        )
        #expect(
            EventKitCourseEventDiff.needsUpdate(
                existing: makeMatchingSnapshot(for: noReminderSpec, alarmRelativeOffsets: [-900]),
                target: noReminderSpec
            ) == true
        )
    }

    @Test("Course note body formatting matches EventKitBridge conventions")
    func noteBodyFormatting() {
        let withTeacher = makeOccurrence(teacher: "李教授", note: "期中测验")
        let withoutTeacher = makeOccurrence(teacher: "", note: "实验楼集合")

        #expect(EventKitCourseExportSpec.noteBody(for: withTeacher) == "教师：李教授\n期中测验")
        #expect(EventKitCourseExportSpec.noteBody(for: withoutTeacher) == "实验楼集合")
    }

    @Test("Link update predicate skips unchanged links and detects missing or changed metadata")
    func linkUpdatePredicate() {
        #expect(
            EventKitCourseEventDiff.needsLinkUpdate(
                existingGokeId: "course:c1",
                existingEventId: "ek-1",
                existingExternalId: "ext-1",
                existingCalendarId: "cal-goke",
                isCourseKind: true,
                targetLinkKey: "course:c1",
                eventId: "ek-1",
                externalId: "ext-1",
                calendarId: "cal-goke"
            ) == false
        )
        #expect(
            EventKitCourseEventDiff.needsLinkUpdate(
                existingGokeId: nil,
                existingEventId: nil,
                existingExternalId: nil,
                existingCalendarId: nil,
                isCourseKind: false,
                targetLinkKey: "course:c1",
                eventId: "ek-1",
                externalId: "ext-1",
                calendarId: "cal-goke"
            ) == true
        )
        #expect(
            EventKitCourseEventDiff.needsLinkUpdate(
                existingGokeId: "course:c1",
                existingEventId: "ek-1",
                existingExternalId: "ext-1",
                existingCalendarId: "cal-old",
                isCourseKind: true,
                targetLinkKey: "course:c1",
                eventId: "ek-1",
                externalId: "ext-1",
                calendarId: "cal-new"
            ) == true
        )
    }

    @Test("Query calendar identifiers include target and deduplicated previously linked course calendars")
    func queryCalendarIdentifiersDeduplicates() {
        let ids = EventKitCourseEventDiff.queryCalendarIdentifiers(
            targetCalendarId: "cal-target",
            linkedCourseCalendarIds: ["", "cal-old-1", "cal-target", "cal-old-2", "cal-old-1"]
        )
        #expect(ids == ["cal-target", "cal-old-1", "cal-old-2"])
    }

    @Test("Store change suppressor masks in-flight and narrow post-commit echoes but allows external edits")
    func storeChangeSuppressorWindow() {
        var suppressor = EventKitStoreChangeSuppressor()

        // Before any commit, external edits pass through.
        #expect(suppressor.shouldSuppress(nowUptime: 100.0) == false)

        // During an in-flight commit, notifications are suppressed.
        suppressor.beginCommit()
        #expect(suppressor.shouldSuppress(nowUptime: 100.1) == true)

        // Nested commit does not end suppression early.
        suppressor.beginCommit()
        suppressor.endCommit(nowUptime: 100.2, echoWindow: 1.5)
        #expect(suppressor.shouldSuppress(nowUptime: 105.0) == true)

        // Ending the final commit starts the narrow post-commit echo window.
        suppressor.endCommit(nowUptime: 100.5, echoWindow: 1.5)
        #expect(suppressor.shouldSuppress(nowUptime: 100.6) == true)
        #expect(suppressor.shouldSuppress(nowUptime: 102.0) == true)

        // After the echo window expires, external Apple Calendar edits are observed again.
        #expect(suppressor.shouldSuppress(nowUptime: 102.01) == false)
    }
}
