import Foundation
import GokeCore
import Testing

@Suite("DigestPlanner & Evening Preview Settings")
struct DigestPlannerTests {
    private let semester = Semester(
        id: "sem-1",
        name: "2026-2",
        week1Monday: LocalDate(year: 2026, month: 3, day: 2),
        totalWeeks: 18,
        isCurrent: true
    )

    @Test("Upgrading AppSettings preserves morning digest and defaults evening preview off at 21:00")
    func appSettingsDecodeBackwardCompatibility() throws {
        let legacyJson = """
            {
                "dailyDigest": true,
                "digestHour": 8,
                "digestMinute": 15
            }
            """
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJson.utf8))
        #expect(decoded.dailyDigest == true)
        #expect(decoded.digestHour == 8)
        #expect(decoded.digestMinute == 15)
        #expect(decoded.eveningDigest == false)
        #expect(decoded.eveningDigestHour == 21)
        #expect(decoded.eveningDigestMinute == 0)
        #expect(decoded.hasAnyReminderEnabled == true)
    }

    @Test("Rolling multi-day digests reflect each day's exact schedule across three consecutive days")
    func rollingMultiDayAccuracy() {
        let day1Course = Course(
            id: "c-mon",
            semesterId: "sem-1",
            name: "线性代数",
            room: "教1-101",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1],
            startTime: "08:30",
            endTime: "10:05"
        )
        let day2Early = Course(
            id: "c-tue-1",
            semesterId: "sem-1",
            name: "高等数学",
            room: "教3-201",
            dayOfWeek: 2,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1],
            startTime: "08:00",
            endTime: "09:40"
        )
        let day2Late = Course(
            id: "c-tue-2",
            semesterId: "sem-1",
            name: "大学物理",
            room: "教2-305",
            dayOfWeek: 2,
            startPeriod: 3,
            endPeriod: 4,
            weeks: [1],
            startTime: "10:00",
            endTime: "11:40"
        )
        let day3Course = Course(
            id: "c-wed",
            semesterId: "sem-1",
            name: "形势与政策",
            room: "   ",
            dayOfWeek: 3,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1],
            startTime: "09:00",
            endTime: "10:40"
        )
        let day2Task1 = GokeTask(
            id: "t-1",
            title: "高数作业",
            due: LocalDateTime(year: 2026, month: 3, day: 3, hour: 22, minute: 0),
            dueHasTime: true
        )
        let day2Task2 = GokeTask(
            id: "t-2",
            title: "物理预习",
            due: LocalDateTime(year: 2026, month: 3, day: 3, hour: 23, minute: 0),
            dueHasTime: true
        )
        let day2DoneTask = GokeTask(
            id: "t-done",
            title: "已完成任务",
            due: LocalDateTime(year: 2026, month: 3, day: 3, hour: 23, minute: 0),
            dueHasTime: true,
            done: true
        )
        let snapshot = AppSnapshot(
            semesters: [semester],
            courses: [day1Course, day2Late, day2Early, day3Course],
            tasks: [day2Task1, day2Task2, day2DoneTask]
        )
        let settings = AppSettings(
            dailyDigest: true,
            digestHour: 7,
            digestMinute: 30,
            eveningDigest: true,
            eveningDigestHour: 21,
            eveningDigestMinute: 0
        )
        let now = LocalDateTime(year: 2026, month: 3, day: 2, hour: 7, minute: 0)

        let entries = DigestPlanner.planRollingDigests(
            snapshot: snapshot,
            settings: settings,
            now: now,
            horizonDays: 7
        )

        let monMorning = entries.first { $0.kind == .morning && $0.fireDate == LocalDate(year: 2026, month: 3, day: 2) }
        #expect(monMorning?.body == "今天 1 节课 · 首节 08:30 线性代数 @ 教1-101 · 0 项待办")
        #expect(monMorning?.deepLink == "goke://today")

        let monEvening = entries.first { $0.kind == .evening && $0.fireDate == LocalDate(year: 2026, month: 3, day: 2) }
        #expect(monEvening?.targetDate == LocalDate(year: 2026, month: 3, day: 3))
        #expect(monEvening?.fireAt == LocalDateTime(year: 2026, month: 3, day: 2, hour: 21, minute: 0))
        #expect(monEvening?.body == "明天 2 节课 · 首节 08:00 高等数学 @ 教3-201 · 2 项待办")
        #expect(monEvening?.deepLink == "goke://calendar?date=2026-03-03")

        let tueMorning = entries.first { $0.kind == .morning && $0.fireDate == LocalDate(year: 2026, month: 3, day: 3) }
        #expect(tueMorning?.body == "今天 2 节课 · 首节 08:00 高等数学 @ 教3-201 · 2 项待办")

        let tueEvening = entries.first { $0.kind == .evening && $0.fireDate == LocalDate(year: 2026, month: 3, day: 3) }
        #expect(tueEvening?.body == "明天 1 节课 · 首节 09:00 形势与政策 · 0 项待办")
        #expect(tueEvening?.body.contains("@") == false)

        let wedMorning = entries.first { $0.kind == .morning && $0.fireDate == LocalDate(year: 2026, month: 3, day: 4) }
        #expect(wedMorning?.body == "今天 1 节课 · 首节 09:00 形势与政策 · 0 项待办")

        // Thursday 2026-03-05 has zero classes and zero tasks -> Wednesday evening preview is skipped.
        let wedEvening = entries.first { $0.kind == .evening && $0.fireDate == LocalDate(year: 2026, month: 3, day: 4) }
        #expect(wedEvening == nil)
    }

    @Test("Prioritization caps at 60 slots while preserving all exams and time-sensitive reminders over digests")
    func sixtySlotPrioritization() {
        struct Candidate {
            let id: String
            let high: Bool
            let digest: Bool
        }
        var items: [Candidate] = []
        for i in 0..<25 {
            items.append(Candidate(id: "exam-\(i)", high: true, digest: false))
        }
        for i in 0..<40 {
            items.append(Candidate(id: "course-\(i)", high: false, digest: false))
        }
        for i in 0..<14 {
            items.append(Candidate(id: "digest-\(i)", high: false, digest: true))
        }

        let selected = DigestPlanner.prioritizeCandidates(
            items,
            maxSlots: 60,
            isHighPriority: \.high,
            isDigest: \.digest
        )
        #expect(selected.count == 60)
        #expect(selected.filter(\.high).count == 25)
        #expect(selected.filter { !$0.high && !$0.digest }.count == 35)
        #expect(selected.filter(\.digest).isEmpty)
    }
}
