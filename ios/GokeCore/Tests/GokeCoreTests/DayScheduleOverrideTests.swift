import Foundation
import Testing

@testable import GokeCore

@Suite("DayScheduleOverride")
struct DayScheduleOverrideTests {
    private let week1Monday = LocalDate(year: 2026, month: 9, day: 7)  // Monday

    private func baseSemester(overrides: [DayScheduleOverride] = []) -> Semester {
        Semester(
            id: "sem-1",
            name: "2026秋",
            week1Monday: week1Monday,
            totalWeeks: 18,
            periods: GdutPeriods.default,
            dayOverrides: overrides
        )
    }

    private func course(
        id: String,
        name: String,
        dayOfWeek: Int,
        startPeriod: Int = 1,
        endPeriod: Int = 2,
        weeks: Set<Int> = Set(1...16),
        kind: EventKind = .NORMAL,
        startTime: String? = nil,
        endTime: String? = nil
    ) -> Course {
        Course(
            id: id,
            semesterId: "sem-1",
            name: name,
            dayOfWeek: dayOfWeek,
            startPeriod: startPeriod,
            endPeriod: endPeriod,
            weeks: weeks,
            kind: kind,
            startTime: startTime,
            endTime: endTime
        )
    }

    @Test("MOVE shifts all regular classes from weekday onto weekend makeup day")
    func moveShiftsRegularClasses() {
        let wedWeek5 = LocalDate(year: 2026, month: 10, day: 7)
        let satWeek5 = LocalDate(year: 2026, month: 10, day: 10)
        let ov = DayScheduleOverride(
            id: "ov-1",
            mode: .MOVE,
            sourceDate: wedWeek5,
            targetDate: satWeek5,
            label: "国庆调休"
        )
        let sem = baseSemester(overrides: [ov])
        let c1 = course(id: "c1", name: "高等数学", dayOfWeek: 3, startPeriod: 1, endPeriod: 2)
        let c2 = course(id: "c2", name: "大学物理", dayOfWeek: 3, startPeriod: 3, endPeriod: 4)

        let wedOccs = CourseExpander.occurrences(
            semester: sem, courses: [c1, c2], exceptions: [], from: wedWeek5, to: wedWeek5)
        #expect(wedOccs.isEmpty)

        let satOccs = CourseExpander.occurrences(
            semester: sem, courses: [c1, c2], exceptions: [], from: satWeek5, to: satWeek5)
        #expect(satOccs.count == 2)
        #expect(satOccs.map(\.course.name) == ["高等数学", "大学物理"])
        #expect(satOccs.allSatisfy { $0.date == satWeek5 && $0.week == 5 && $0.originalWeek == 5 && $0.rescheduled })

        let snap = AppSnapshot(semesters: [sem], courses: [c1, c2])
        let agendaSat = AgendaEngine.forDay(snapshot: snap, date: satWeek5)
        let courseItems = agendaSat.filter {
            if case .course = $0 { return true }
            return false
        }
        #expect(courseItems.count == 2)
    }

    @Test("CANCEL hides all regular classes on holiday date")
    func cancelHidesRegularClasses() {
        let thuWeek4 = LocalDate(year: 2026, month: 10, day: 1)
        let ov = DayScheduleOverride(id: "ov-cancel", mode: .CANCEL, sourceDate: thuWeek4, label: "国庆节")
        let sem = baseSemester(overrides: [ov])
        let c1 = course(id: "c1", name: "线性代数", dayOfWeek: 4)

        let occs = CourseExpander.occurrences(
            semester: sem, courses: [c1], exceptions: [], from: thuWeek4, to: thuWeek4)
        #expect(occs.isEmpty)

        let idx = CourseOccurrenceIndex(semester: sem, courses: [c1], exceptions: [])
        #expect(idx.occurrence(courseId: "c1", originalWeek: 4) == nil)
    }

    @Test("Cross-week MOVE is discovered when querying only target week and matches nonEmptyWeeks")
    func crossWeekMoveAndNonEmptyWeeks() {
        let wedWeek5 = LocalDate(year: 2026, month: 10, day: 7)  // Week 5 Wed
        let sunWeek4 = LocalDate(year: 2026, month: 10, day: 4)  // Week 4 Sun
        let ov = DayScheduleOverride(id: "ov-cross", mode: .MOVE, sourceDate: wedWeek5, targetDate: sunWeek4)
        let sem = baseSemester(overrides: [ov])
        let c1 = course(id: "c1", name: "数据结构", dayOfWeek: 3, weeks: [5])

        let sunOccs = CourseExpander.occurrences(
            semester: sem, courses: [c1], exceptions: [], from: sunWeek4, to: sunWeek4)
        #expect(sunOccs.count == 1)
        #expect(sunOccs[0].date == sunWeek4)
        #expect(sunOccs[0].week == 4)
        #expect(sunOccs[0].originalWeek == 5)
        #expect(sunOccs[0].rescheduled)

        let snap = AppSnapshot(semesters: [sem], courses: [c1])
        let nonEmpty = TimetableLayout.nonEmptyWeeks(snapshot: snap, semester: sem)
        #expect(nonEmpty == Set([4]))
    }

    @Test("EXAM and SHIFT are excluded by default and included when opted in")
    func examAndShiftExclusionAndOptIn() {
        let wedWeek5 = LocalDate(year: 2026, month: 10, day: 7)
        let satWeek5 = LocalDate(year: 2026, month: 10, day: 10)
        let regular = course(id: "c1", name: "操作系统", dayOfWeek: 3, startPeriod: 1, endPeriod: 2)
        let exam = course(
            id: "c2",
            name: "期中考试",
            dayOfWeek: 3,
            startPeriod: 5,
            endPeriod: 6,
            kind: .EXAM,
            startTime: "14:00",
            endTime: "16:00"
        )
        let shift = course(id: "c3", name: "图书馆值班", dayOfWeek: 3, startPeriod: 7, endPeriod: 8, kind: .SHIFT)

        let semDefault = baseSemester(overrides: [
            DayScheduleOverride(
                id: "ov1", mode: .MOVE, sourceDate: wedWeek5, targetDate: satWeek5, includeExamsAndShifts: false)
        ])
        let wedDefault = CourseExpander.occurrences(
            semester: semDefault, courses: [regular, exam, shift], exceptions: [], from: wedWeek5, to: wedWeek5)
        let satDefault = CourseExpander.occurrences(
            semester: semDefault, courses: [regular, exam, shift], exceptions: [], from: satWeek5, to: satWeek5)
        #expect(Set(wedDefault.map(\.course.name)) == Set(["期中考试", "图书馆值班"]))
        #expect(satDefault.map(\.course.name) == ["操作系统"])

        let semInclude = baseSemester(overrides: [
            DayScheduleOverride(
                id: "ov1", mode: .MOVE, sourceDate: wedWeek5, targetDate: satWeek5, includeExamsAndShifts: true)
        ])
        let wedInclude = CourseExpander.occurrences(
            semester: semInclude, courses: [regular, exam, shift], exceptions: [], from: wedWeek5, to: wedWeek5)
        let satInclude = CourseExpander.occurrences(
            semester: semInclude, courses: [regular, exam, shift], exceptions: [], from: satWeek5, to: satWeek5)
        #expect(wedInclude.isEmpty)
        #expect(satInclude.count == 3)
        let movedExam = satInclude.first { $0.course.id == "c2" }
        #expect(movedExam?.start.time == LocalTime(hour: 14, minute: 0))
        #expect(movedExam?.end.time == LocalTime(hour: 16, minute: 0))
    }

    @Test("Single-course CourseException takes precedence over day override")
    func singleCourseExceptionPrecedence() {
        let wedWeek5 = LocalDate(year: 2026, month: 10, day: 7)
        let satWeek5 = LocalDate(year: 2026, month: 10, day: 10)
        let friWeek5 = LocalDate(year: 2026, month: 10, day: 9)
        let sem = baseSemester(overrides: [
            DayScheduleOverride(id: "ov1", mode: .MOVE, sourceDate: wedWeek5, targetDate: satWeek5)
        ])
        let c1 = course(id: "c1", name: "普通课", dayOfWeek: 3, startPeriod: 1, endPeriod: 2)
        let c2 = course(id: "c2", name: "实验课", dayOfWeek: 3, startPeriod: 3, endPeriod: 4)
        let c3 = course(id: "c3", name: "选修课", dayOfWeek: 3, startPeriod: 5, endPeriod: 6)

        let exReschedule = CourseException(
            id: "ex-1",
            courseId: "c2",
            week: 5,
            type: .RESCHEDULE,
            newWeek: 5,
            newDayOfWeek: 5,
            newStartPeriod: 3,
            newEndPeriod: 4
        )
        let exCancel = CourseException(id: "ex-2", courseId: "c3", week: 5, type: .CANCEL)

        let satOccs = CourseExpander.occurrences(
            semester: sem, courses: [c1, c2, c3], exceptions: [exReschedule, exCancel], from: satWeek5, to: satWeek5)
        #expect(satOccs.map(\.course.name) == ["普通课"])

        let friOccs = CourseExpander.occurrences(
            semester: sem, courses: [c1, c2, c3], exceptions: [exReschedule, exCancel], from: friWeek5, to: friWeek5)
        #expect(friOccs.map(\.course.name) == ["实验课"])

        let idx = CourseOccurrenceIndex(semester: sem, courses: [c1, c2, c3], exceptions: [exReschedule, exCancel])
        #expect(idx.occurrence(courseId: "c1", originalWeek: 5)?.date == satWeek5)
        #expect(idx.occurrence(courseId: "c2", originalWeek: 5)?.date == friWeek5)
        #expect(idx.occurrence(courseId: "c3", originalWeek: 5) == nil)
    }

    @Test("Validator rejects missing target, self-move, duplicate source, and circular overrides")
    func validatorRejectsInvalidRules() {
        let d1 = LocalDate(year: 2026, month: 10, day: 1)
        let d2 = LocalDate(year: 2026, month: 10, day: 2)
        let d3 = LocalDate(year: 2026, month: 10, day: 3)

        #expect(
            DayScheduleOverrides.validate(
                existing: [],
                candidate: DayScheduleOverride(id: "1", mode: .MOVE, sourceDate: d1, targetDate: nil)
            ) == .missingTargetDate
        )
        #expect(
            DayScheduleOverrides.validate(
                existing: [],
                candidate: DayScheduleOverride(id: "1", mode: .MOVE, sourceDate: d1, targetDate: d1)
            ) == .sameSourceAndTarget
        )

        let existing = [DayScheduleOverride(id: "1", mode: .MOVE, sourceDate: d1, targetDate: d2)]
        #expect(
            DayScheduleOverrides.validate(
                existing: existing,
                candidate: DayScheduleOverride(id: "2", mode: .CANCEL, sourceDate: d1)
            ) == .duplicateSourceDate
        )
        #expect(
            DayScheduleOverrides.validate(
                existing: existing,
                candidate: DayScheduleOverride(id: "2", mode: .MOVE, sourceDate: d2, targetDate: d1)
            ) == .circularOverride
        )

        let second = DayScheduleOverride(id: "2", mode: .MOVE, sourceDate: d2, targetDate: d3)
        #expect(DayScheduleOverrides.validate(existing: existing, candidate: second) == nil)
        #expect(
            DayScheduleOverrides.validate(
                existing: existing + [second],
                candidate: DayScheduleOverride(id: "3", mode: .MOVE, sourceDate: d3, targetDate: d1)
            ) == .circularOverride
        )
    }

    @Test("Preview reports affected classes, conflicts, skipped exceptions, and excluded exams")
    func previewReportsConflictsAndSkips() {
        let wedWeek5 = LocalDate(year: 2026, month: 10, day: 7)
        let satWeek5 = LocalDate(year: 2026, month: 10, day: 10)
        let sem = baseSemester()
        let c1 = course(id: "c1", name: "高等数学", dayOfWeek: 3, startPeriod: 1, endPeriod: 2)
        let c2 = course(id: "c2", name: "已单独调课", dayOfWeek: 3, startPeriod: 3, endPeriod: 4)
        let exam = course(id: "c3", name: "随堂考", dayOfWeek: 3, startPeriod: 5, endPeriod: 6, kind: .EXAM)
        let satExisting = course(id: "c4", name: "周末公选", dayOfWeek: 6, startPeriod: 1, endPeriod: 2)
        let ex = CourseException(id: "ex1", courseId: "c2", week: 5, type: .CANCEL)

        let candidate = DayScheduleOverride(id: "cand", mode: .MOVE, sourceDate: wedWeek5, targetDate: satWeek5)
        let preview = DayScheduleOverrides.preview(
            semester: sem, courses: [c1, c2, exam, satExisting], exceptions: [ex], candidate: candidate)

        #expect(preview.isValid)
        #expect(preview.affectedOccurrences.map(\.course.name) == ["高等数学"])
        #expect(preview.conflicts.count == 1)
        #expect(preview.conflicts[0].moved.course.name == "高等数学")
        #expect(preview.conflicts[0].existing.course.name == "周末公选")
        #expect(preview.skippedByExceptionCount == 1)
        #expect(preview.excludedExamOrShiftCount == 1)
    }

    @Test("JSON decoding is backward compatible and round-trips through SnapshotMerger")
    func jsonBackwardCompatibilityAndMergeRoundTrip() throws {
        let legacyJSON = #"{"id":"s1","name":"Legacy","week1Monday":"2026-09-07"}"#
        let decodedLegacy = try JSONDecoder().decode(Semester.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.dayOverrides.isEmpty)

        let ov = DayScheduleOverride(
            id: "ov-1",
            mode: .MOVE,
            sourceDate: LocalDate(year: 2026, month: 10, day: 7),
            targetDate: LocalDate(year: 2026, month: 10, day: 10),
            label: "国庆调休",
            includeExamsAndShifts: true
        )
        let sem = Semester(
            id: "sem-1",
            name: "2026秋",
            week1Monday: week1Monday,
            totalWeeks: 18,
            periods: GdutPeriods.default,
            dayOverrides: [ov],
            updatedAt: 200
        )
        let encoded = try JSONEncoder().encode(sem)
        let decoded = try JSONDecoder().decode(Semester.self, from: encoded)
        #expect(decoded == sem)

        let localSnap = AppSnapshot(semesters: [baseSemester().withMeta(updatedAt: 100, deletedAt: nil)])
        let remoteSnap = AppSnapshot(semesters: [sem])
        let merged = SnapshotMerger.merge(local: localSnap, remote: remoteSnap)
        #expect(merged.mergedSnapshot.semesters.first?.dayOverrides == [ov])
        #expect(!merged.remoteNeedsUpdate)
    }
}
