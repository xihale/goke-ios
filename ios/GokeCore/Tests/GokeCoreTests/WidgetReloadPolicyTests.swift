import Foundation
import Testing
@testable import GokeCore

@Suite("Widget Reload Budget, Scoped Routing & Hot-Water Policy")
struct WidgetReloadPolicyTests {

    private let baseNow = Date(timeIntervalSince1970: 1_760_000_000)

    // MARK: - Per-Kind 24h Background Budget Guard

    @Test("Background reload of 6 schedule kinds consumes 6 slots and caps total individual reloads at 36")
    func backgroundBudgetChargesPerKindAndCapsAt36() {
        var timestamps: [Int64] = []
        var totalReloaded = 0

        // 6 full batches of 6 kinds = 36 reloads
        for step in 0..<6 {
            let now = baseNow.addingTimeInterval(TimeInterval(step * 600))
            let decision = WidgetReloadBudget.evaluate(
                requestedKinds: GokeWidgetKind.allScheduleKinds,
                source: .background,
                existingTimestamps: timestamps,
                now: now
            )
            #expect(decision.allowedKinds.count == 6)
            #expect(decision.droppedKinds.isEmpty)
            timestamps = decision.updatedTimestamps
            totalReloaded += decision.allowedKinds.count
            #expect(timestamps.count == (step + 1) * 6)
            #expect(decision.remainingBudget == 36 - (step + 1) * 6)
        }

        #expect(totalReloaded == 36)

        // 7th batch within 24h window: 0 slots remain -> nothing reloads
        let seventhNow = baseNow.addingTimeInterval(6 * 600)
        let seventh = WidgetReloadBudget.evaluate(
            requestedKinds: GokeWidgetKind.allScheduleKinds,
            source: .background,
            existingTimestamps: timestamps,
            now: seventhNow
        )
        #expect(seventh.allowedKinds.isEmpty)
        #expect(seventh.droppedKinds.count == 6)
        #expect(seventh.updatedTimestamps.count == 36)
        #expect(seventh.remainingBudget == 0)
    }

    @Test("Partial remaining background budget trims kinds in deterministic priority order")
    func partialRemainingBudgetUsesDeterministicPriorityOrder() {
        let nowSec = Int64(baseNow.timeIntervalSince1970)
        // 33 slots already used -> 3 slots remaining
        let existing = Array(repeating: nowSec - 60, count: 33)

        let decision = WidgetReloadBudget.evaluate(
            requestedKinds: GokeWidgetKind.allScheduleKinds,
            source: .background,
            existingTimestamps: existing,
            now: baseNow
        )

        #expect(decision.allowedKinds == [.today, .nextClass, .todoChecklist])
        #expect(decision.droppedKinds == [.weeklyTimetable, .examCountdown, .milestoneCountdown])
        #expect(decision.updatedTimestamps.count == 36)
        #expect(decision.remainingBudget == 0)
    }

    @Test("Rolling 24-hour window prunes expired timestamps before enforcing budget")
    func rolling24HourWindowPrunesExpiredTimestamps() {
        let nowSec = Int64(baseNow.timeIntervalSince1970)
        let expired = Array(repeating: nowSec - 86_401, count: 34)
        let recent = Array(repeating: nowSec - 100, count: 2)

        let decision = WidgetReloadBudget.evaluate(
            requestedKinds: GokeWidgetKind.allScheduleKinds,
            source: .background,
            existingTimestamps: expired + recent,
            now: baseNow
        )

        #expect(decision.allowedKinds.count == 6)
        #expect(decision.droppedKinds.isEmpty)
        #expect(decision.updatedTimestamps.count == 8)
        #expect(decision.remainingBudget == 28)
    }

    @Test("Foreground user mutations and settings changes are exempt from background budget guard")
    func foregroundSourcesExemptFromBackgroundBudget() {
        let nowSec = Int64(baseNow.timeIntervalSince1970)
        let exhausted = Array(repeating: nowSec - 30, count: 36)

        for source: WidgetReloadSource in [.userMutation, .settingsChanged] {
            let decision = WidgetReloadBudget.evaluate(
                requestedKinds: GokeWidgetKind.allScheduleKinds,
                source: source,
                existingTimestamps: exhausted,
                now: baseNow
            )
            #expect(decision.allowedKinds.count == 6)
            #expect(decision.droppedKinds.isEmpty)
            #expect(decision.updatedTimestamps.count == 36)
            #expect(decision.remainingBudget == 0)
        }
    }

    // MARK: - Scoped Main-App Mutation Routing

    @Test("Non-course task edit reloads only taskKinds")
    func nonCourseTaskEditReloadsTaskKinds() {
        let task = GokeTask(id: "t-1", title: "买牛奶", updatedAt: 1000)
        let cs = ChangeSet(
            description: "新增待办",
            changes: [.add(after: .task(task))]
        )

        #expect(GokeWidgetKind.affectedKinds(for: cs) == GokeWidgetKind.taskKinds)
    }

    @Test("Course-linked task edit reloads courseTaskKinds")
    func courseLinkedTaskEditReloadsCourseTaskKinds() {
        let task = GokeTask(
            id: "t-2",
            title: "提交高数作业",
            courseId: "course-math",
            updatedAt: 1000
        )
        let cs = ChangeSet(
            description: "新增课程待办",
            changes: [.add(after: .task(task))]
        )

        #expect(GokeWidgetKind.affectedKinds(for: cs) == GokeWidgetKind.courseTaskKinds)
    }

    @Test("Modifying a task to link or unlink a course reloads courseTaskKinds")
    func taskCourseLinkChangeReloadsCourseTaskKinds() {
        let before = GokeTask(id: "t-3", title: "实验报告", courseId: "course-phy", updatedAt: 1000)
        var after = before
        after.courseId = nil
        after.updatedAt = 2000

        let unlinkCS = ChangeSet(
            description: "取消关联课程",
            changes: [.modify(before: .task(before), after: .task(after))]
        )
        #expect(GokeWidgetKind.affectedKinds(for: unlinkCS) == GokeWidgetKind.courseTaskKinds)

        let linkCS = ChangeSet(
            description: "关联课程",
            changes: [.modify(before: .task(after), after: .task(before))]
        )
        #expect(GokeWidgetKind.affectedKinds(for: linkCS) == GokeWidgetKind.courseTaskKinds)
    }

    @Test("Timed block task edit also includes weeklyTimetable")
    func timedBlockTaskIncludesWeeklyTimetable() {
        let blockTask = GokeTask(
            id: "t-block",
            title: "晚自习",
            blockStart: LocalDate(year: 2026, month: 10, day: 14).atTime(hour: 19, minute: 0),
            blockMinutes: 90,
            updatedAt: 1000
        )
        let cs = ChangeSet(
            description: "新增专注块",
            changes: [.add(after: .task(blockTask))]
        )

        #expect(GokeWidgetKind.affectedKinds(for: cs) == GokeWidgetKind.taskKinds.union([.weeklyTimetable]))
    }

    @Test("Non-exam and exam events, task lists, and schedule records map to minimal affected kinds")
    func eventTaskListAndScheduleRecordMappings() {
        let day = LocalDate(year: 2026, month: 10, day: 14)
        let generalEvent = Event(
            id: "ev-1",
            title: "社团例会",
            start: day.atTime(hour: 18, minute: 0),
            end: day.atTime(hour: 19, minute: 0),
            kind: .NORMAL,
            updatedAt: 1000
        )
        let examEvent = Event(
            id: "ev-2",
            title: "高等数学期末考试",
            start: day.atTime(hour: 9, minute: 0),
            end: day.atTime(hour: 11, minute: 0),
            kind: .EXAM,
            updatedAt: 1000
        )
        let countdownEvent = Event(
            id: "ev-3",
            title: "考研初试",
            start: day.addingDays(60).atStartOfDay(),
            end: day.addingDays(60).atTime(.endOfDay),
            allDay: true,
            kind: .COUNTDOWN,
            updatedAt: 1000
        )
        let list = TaskList(id: "list-1", name: "学习", colorIndex: 1, updatedAt: 1000)
        let course = Course(
            id: "c-1",
            semesterId: "sem-1",
            name: "数据结构",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1, 2],
            updatedAt: 1000
        )

        #expect(
            GokeWidgetKind.affectedKinds(for: ChangeSet(changes: [.add(after: .event(generalEvent))]))
                == [.today, .weeklyTimetable]
        )
        #expect(
            GokeWidgetKind.affectedKinds(for: ChangeSet(changes: [.add(after: .event(examEvent))]))
                == [.today, .weeklyTimetable, .examCountdown, .milestoneCountdown]
        )
        #expect(
            GokeWidgetKind.affectedKinds(for: ChangeSet(changes: [.add(after: .event(countdownEvent))]))
                == [.today, .weeklyTimetable, .milestoneCountdown]
        )
        #expect(
            GokeWidgetKind.affectedKinds(for: ChangeSet(changes: [.add(after: .taskList(list))]))
                == [.today, .todoChecklist, .weeklyTimetable]
        )
        #expect(
            GokeWidgetKind.affectedKinds(for: ChangeSet(changes: [.add(after: .course(course))]))
                == GokeWidgetKind.allScheduleKinds
        )
    }

    @Test("Rapid mixed edits union their affected widget kinds across debounce window")
    func rapidMixedEditsUnionAffectedKinds() {
        let day = LocalDate(year: 2026, month: 10, day: 14)
        let nonCourseTask = GokeTask(id: "t-1", title: "取快递", updatedAt: 1000)
        let generalEvent = Event(
            id: "ev-1",
            title: "组会",
            start: day.atTime(hour: 15, minute: 0),
            end: day.atTime(hour: 16, minute: 0),
            kind: .NORMAL,
            updatedAt: 1000
        )
        let courseTask = GokeTask(id: "t-2", title: "物理作业", courseId: "c-phy", updatedAt: 1000)

        var accumulator = WidgetReloadAccumulator()
        #expect(accumulator.isEmpty)

        // Edit 1: non-course task
        accumulator.merge(changeSet: ChangeSet(changes: [.add(after: .task(nonCourseTask))]))
        #expect(accumulator.pendingKinds == GokeWidgetKind.taskKinds)

        // Edit 2 (within debounce): non-exam event -> unions weeklyTimetable
        accumulator.merge(changeSet: ChangeSet(changes: [.add(after: .event(generalEvent))]))
        #expect(accumulator.pendingKinds == [.today, .todoChecklist, .examCountdown, .weeklyTimetable])

        // Edit 3 (within debounce): course-linked task -> unions nextClass (5 of 6 schedule kinds)
        accumulator.merge(changeSet: ChangeSet(changes: [.add(after: .task(courseTask))]))
        #expect(accumulator.pendingKinds == [.nextClass, .today, .weeklyTimetable, .todoChecklist, .examCountdown])

        // Edit 4 (within debounce): countdown event -> unions milestoneCountdown (now all 6 schedule kinds)
        let countdownEvent = Event(
            id: "ev-cd",
            title: "考研初试",
            start: day.atTime(hour: 8, minute: 30),
            end: day.atTime(hour: 11, minute: 30),
            kind: .COUNTDOWN,
            updatedAt: 1000
        )
        accumulator.merge(changeSet: ChangeSet(changes: [.add(after: .event(countdownEvent))]))
        #expect(accumulator.pendingKinds == GokeWidgetKind.allScheduleKinds)

        // Reset after flush
        accumulator.reset()
        #expect(accumulator.isEmpty)
        #expect(accumulator.pendingSource == .userMutation)
    }

    // MARK: - Hot-Water Appearance Reload Policy

    @Test("Hot-water widget reloads explicitly on theme or dark mode changes, not unrelated settings")
    func hotWaterAppearanceSettingsReloadPolicy() {
        let base = AppSettings.default

        var darkChanged = base
        darkChanged.darkMode = .DARK
        #expect(WidgetReloadPolicy.shouldReloadHotWaterForSettingsChange(from: base, to: darkChanged))

        var presetChanged = base
        presetChanged.preset = "indigo"
        #expect(WidgetReloadPolicy.shouldReloadHotWaterForSettingsChange(from: base, to: presetChanged))

        var themeSourceChanged = base
        themeSourceChanged.themeSource = .CUSTOM
        #expect(WidgetReloadPolicy.shouldReloadHotWaterForSettingsChange(from: base, to: themeSourceChanged))

        var seedChanged = base
        seedChanged.seedColorARGB = 0xFF11_2233
        #expect(WidgetReloadPolicy.shouldReloadHotWaterForSettingsChange(from: base, to: seedChanged))

        var unrelatedChanged = base
        unrelatedChanged.showTeacher = !base.showTeacher
        unrelatedChanged.hapticFeedback = !base.hapticFeedback
        #expect(!WidgetReloadPolicy.shouldReloadHotWaterForSettingsChange(from: base, to: unrelatedChanged))
    }
}
