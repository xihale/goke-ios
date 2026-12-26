import Foundation
import Testing
@testable import GokeCore

@Suite("QuickAdd Parser, Config & Course-Session Todo Scoping")
struct QuickAddTests {
    private let now = LocalDateTime(year: 2026, month: 10, day: 26, hour: 8, minute: 0)
    private let sem = Semester(
        id: "sem1",
        name: "2026秋",
        week1Monday: LocalDate(year: 2026, month: 8, day: 31),
        totalWeeks: 20
    )
    private let otherSem = Semester(
        id: "sem2",
        name: "2027春",
        week1Monday: LocalDate(year: 2027, month: 3, day: 1),
        totalWeeks: 20
    )

    // MARK: - Reminder Shorthands & Config

    @Test("Standalone remind keyword and bang (! / ！)")
    func standaloneRemindAndBang() {
        let normal = QuickAddParser.parse("明天下午3点 开会 提醒", now: now)
        #expect(normal.title == "开会")
        #expect(normal.remindMinutesList == [0, 15])
        #expect(!normal.remindPersistent)
        #expect(normal.tokens.contains(QuickToken(text: "提醒", kind: .remind)))

        let bangAscii = QuickAddParser.parse("明天下午3点 开会 提醒!", now: now)
        #expect(bangAscii.title == "开会")
        #expect(bangAscii.remindMinutesList == [0, 15])
        #expect(bangAscii.remindPersistent)
        #expect(bangAscii.tokens.contains(QuickToken(text: "提醒!", kind: .remind)))

        let bangFull = QuickAddParser.parse("明天下午3点 开会 提醒！", now: now)
        #expect(bangFull.title == "开会")
        #expect(bangFull.remindMinutesList == [0, 15])
        #expect(bangFull.remindPersistent)
        #expect(bangFull.tokens.contains(QuickToken(text: "提醒！", kind: .remind)))
    }

    @Test("Persistent aliases 重要提醒 and 持续提醒 match 提醒！ behavior")
    func persistentAliasesImportantAndContinuousRemind() {
        let important = QuickAddParser.parse("明天下午3点 开会 重要提醒", now: now)
        #expect(important.title == "开会")
        #expect(important.remindMinutesList == [0, 15])
        #expect(important.remindPersistent)
        #expect(important.tokens.contains(QuickToken(text: "重要提醒", kind: .remind)))

        let continuous = QuickAddParser.parse("明天下午3点 开会 持续提醒", now: now)
        #expect(continuous.title == "开会")
        #expect(continuous.remindMinutesList == [0, 15])
        #expect(continuous.remindPersistent)
        #expect(continuous.tokens.contains(QuickToken(text: "持续提醒", kind: .remind)))

        let prefixOffset = QuickAddParser.parse("提前15分钟重要提醒 交作业", now: now)
        #expect(prefixOffset.title == "交作业")
        #expect(prefixOffset.remindMinutesList == [15])
        #expect(prefixOffset.remindPersistent)
        #expect(prefixOffset.tokens.contains(QuickToken(text: "提前15分钟重要提醒", kind: .remind)))

        let suffixOffset = QuickAddParser.parse("交作业 持续提醒30分钟", now: now)
        #expect(suffixOffset.title == "交作业")
        #expect(suffixOffset.remindMinutesList == [30])
        #expect(suffixOffset.remindPersistent)
        #expect(suffixOffset.tokens.contains(QuickToken(text: "持续提醒30分钟", kind: .remind)))

        let mixedWithPlain = QuickAddParser.parse("交作业 重要提醒 提醒", now: now)
        #expect(mixedWithPlain.title == "交作业")
        #expect(mixedWithPlain.remindMinutesList == [0, 15])
        #expect(mixedWithPlain.remindPersistent)
        #expect(
            mixedWithPlain.tokens == [
                QuickToken(text: "重要提醒", kind: .remind),
                QuickToken(text: "提醒", kind: .remind),
            ])

        let priorityColocated = QuickAddParser.parse("买牛奶 持续提醒!高", now: now)
        #expect(priorityColocated.title == "买牛奶")
        #expect(priorityColocated.priority == 3)
        #expect(priorityColocated.remindMinutesList == [0, 15])
        #expect(priorityColocated.remindPersistent)

        let boundaryNoMatch = QuickAddParser.parse("设置重要提醒 持续提醒小明", now: now)
        #expect(boundaryNoMatch.title == "设置重要提醒 持续提醒小明")
        #expect(boundaryNoMatch.remindMinutesList.isEmpty)
        #expect(!boundaryNoMatch.remindPersistent)

        let cfg = QuickAddConfig(persistentRemindMinutesList: [10, 0], bangPersistent: false)
        let noPersistent = QuickAddParser.parse("交作业 重要提醒", now: now, config: cfg)
        #expect(noPersistent.title == "交作业")
        #expect(noPersistent.remindMinutesList == [0, 10])
        #expect(!noPersistent.remindPersistent)
    }

    @Test("Custom QuickAddConfig keyword, offsets, and blank disable")
    func customQuickAddConfig() {
        let cfg = QuickAddConfig(
            remindKeyword: " 闹钟 ",
            remindMinutesList: [30, 5, 5],
            persistentRemindMinutesList: [10, 0],
            bangPersistent: false
        )
        let r1 = QuickAddParser.parse("交作业 闹钟", now: now, config: cfg)
        #expect(r1.title == "交作业")
        #expect(r1.remindMinutesList == [5, 30])
        #expect(!r1.remindPersistent)

        let r2 = QuickAddParser.parse("交作业 闹钟!", now: now, config: cfg)
        #expect(r2.title == "交作业")
        #expect(r2.remindMinutesList == [0, 10])
        #expect(!r2.remindPersistent)

        let disabled = QuickAddConfig(remindKeyword: "   ")
        let r3 = QuickAddParser.parse("交作业 提醒 提醒!", now: now, config: disabled)
        #expect(r3.title == "交作业 提醒 提醒!")
        #expect(r3.remindMinutesList.isEmpty)
        #expect(!r3.remindPersistent)
    }

    @Test("Explicit offset shorthands and multiple remind tokens")
    func explicitOffsetShorthandsAndMultipleTokens() {
        let r1 = QuickAddParser.parse("交作业 提醒30分钟", now: now)
        #expect(r1.title == "交作业")
        #expect(r1.remindMinutesList == [30])
        #expect(!r1.remindPersistent)

        let r2 = QuickAddParser.parse("交作业 提醒30分钟!", now: now)
        #expect(r2.title == "交作业")
        #expect(r2.remindMinutesList == [30])
        #expect(r2.remindPersistent)

        let r3 = QuickAddParser.parse("提前15分钟提醒! 交作业", now: now)
        #expect(r3.title == "交作业")
        #expect(r3.remindMinutesList == [15])
        #expect(r3.remindPersistent)

        let r4 = QuickAddParser.parse("提前半小时提醒 交作业", now: now)
        #expect(r4.title == "交作业")
        #expect(r4.remindMinutesList == [30])
        #expect(!r4.remindPersistent)

        let r5 = QuickAddParser.parse("交作业 提醒1小时!", now: now)
        #expect(r5.title == "交作业")
        #expect(r5.remindMinutesList == [60])
        #expect(r5.remindPersistent)

        let r6 = QuickAddParser.parse("交作业 提醒15m!", now: now)
        #expect(r6.title == "交作业")
        #expect(r6.remindMinutesList == [15])
        #expect(r6.remindPersistent)

        let r7 = QuickAddParser.parse("交作业 提醒0分钟", now: now)
        #expect(r7.title == "交作业")
        #expect(r7.remindMinutesList == [0])
        #expect(!r7.remindPersistent)

        let multi = QuickAddParser.parse("交作业 提醒30分钟 提醒5分钟!", now: now)
        #expect(multi.title == "交作业")
        #expect(multi.remindMinutesList == [5, 30])
        #expect(multi.remindPersistent)
    }

    @Test("Strict boundaries prevent false positives on remind keyword")
    func strictBoundariesPreventFalsePositives() {
        let r1 = QuickAddParser.parse("提醒小明交作业", now: now)
        #expect(r1.title == "提醒小明交作业")
        #expect(r1.remindMinutesList.isEmpty)
        #expect(!r1.remindPersistent)

        let r2 = QuickAddParser.parse("设置提醒功能", now: now)
        #expect(r2.title == "设置提醒功能")
        #expect(r2.remindMinutesList.isEmpty)

        let r3 = QuickAddParser.parse("设置提醒", now: now)
        #expect(r3.title == "设置提醒")
        #expect(r3.remindMinutesList.isEmpty)

        let r4 = QuickAddParser.parse("提醒小明交作业 提醒", now: now)
        #expect(r4.title == "提醒小明交作业")
        #expect(r4.remindMinutesList == [0, 15])
        #expect(!r4.remindPersistent)
    }

    @Test("Priority coexistence without collision")
    func priorityCoexistenceWithoutCollision() {
        let r1 = QuickAddParser.parse("买牛奶 提醒! !高", now: now)
        #expect(r1.title == "买牛奶")
        #expect(r1.priority == 3)
        #expect(r1.remindMinutesList == [0, 15])
        #expect(r1.remindPersistent)

        let r2 = QuickAddParser.parse("买牛奶 提醒!高", now: now)
        #expect(r2.title == "买牛奶")
        #expect(r2.priority == 3)
        #expect(r2.remindMinutesList == [0, 15])
        #expect(!r2.remindPersistent)

        let r3 = QuickAddParser.parse("买牛奶 提醒!!高", now: now)
        #expect(r3.title == "买牛奶")
        #expect(r3.priority == 3)
        #expect(r3.remindMinutesList == [0, 15])
        #expect(r3.remindPersistent)

        let r4 = QuickAddParser.parse("买牛奶 提醒30分钟 !1", now: now)
        #expect(r4.title == "买牛奶")
        #expect(r4.priority == 1)
        #expect(r4.remindMinutesList == [30])
        #expect(!r4.remindPersistent)

        let r5 = QuickAddParser.parse("买牛奶 !3 提醒!", now: now)
        #expect(r5.title == "买牛奶")
        #expect(r5.priority == 3)
        #expect(r5.remindMinutesList == [0, 15])
        #expect(r5.remindPersistent)
    }

    @Test("Remind without due date does not fabricate due")
    func remindWithoutDueDateDoesNotFabricateDue() {
        let r = QuickAddParser.parse("买牛奶 提醒!", now: now)
        #expect(r.title == "买牛奶")
        #expect(r.due == nil)
        #expect(!r.dueHasTime)
        #expect(r.remindMinutesList == [0, 15])
        #expect(r.remindPersistent)
        #expect(r.tokens == [QuickToken(text: "提醒!", kind: .remind)])
    }

    // MARK: - Chinese & Mixed Time Variants + Dates + Slash/Course/List/Tag

    @Test("Chinese and mixed natural-language time variants")
    func chineseAndMixedTimeVariants() {
        func timeOf(_ expr: String) -> (Int, Int) {
            let r = QuickAddParser.parse("明天 \(expr) 开会", now: now)
            #expect(r.title == "开会", "title mismatch for: \(expr)")
            #expect(r.dueHasTime, "dueHasTime should be true for: \(expr)")
            guard let due = r.due else {
                Issue.record("Missing due for \(expr)")
                return (-1, -1)
            }
            return (due.hour, due.minute)
        }

        #expect(timeOf("十二点三十") == (12, 30))
        #expect(timeOf("十二点三十分") == (12, 30))
        #expect(timeOf("十点零五") == (10, 5))
        #expect(timeOf("十点零五分") == (10, 5))
        #expect(timeOf("十点〇五") == (10, 5))
        #expect(timeOf("两点半") == (2, 30))
        #expect(timeOf("八点一刻") == (8, 15))
        #expect(timeOf("八点两刻") == (8, 30))
        #expect(timeOf("九点三刻") == (9, 45))
        #expect(timeOf("下午三点四十五") == (15, 45))
        #expect(timeOf("晚上十一点二十") == (23, 20))
        #expect(timeOf("12点三十") == (12, 30))
        #expect(timeOf("十二点30") == (12, 30))
        #expect(timeOf("12点30分") == (12, 30))
        #expect(timeOf("差一刻九点") == (8, 45))
        #expect(timeOf("差十分八点") == (7, 50))
        #expect(timeOf("下午差一刻三点") == (14, 45))
        #expect(timeOf("差5分到9点") == (8, 55))
        #expect(timeOf("八点整") == (8, 0))
        #expect(timeOf("21:30") == (21, 30))
    }

    @Test("Slash dates, /course linkage, #list, @tags, and parseLines subtasks")
    func slashDatesCourseAndBatchParseLines() {
        let r = QuickAddParser.parse("11/02 提交报告 /概率论 #学习 @数学 @作业 !2", now: now)
        #expect(r.title == "提交报告")
        #expect(r.due?.date == LocalDate(year: 2026, month: 11, day: 2))
        #expect(!r.dueHasTime)
        #expect(r.courseName == "概率论")
        #expect(r.listName == "学习")
        #expect(r.tags == ["数学", "作业"])
        #expect(r.priority == 2)

        let batch = QuickAddParser.parseLines(
            """
            1. 完成实验报告 明天 提醒
              - 整理数据
              - 画图
            2. 预习高数 /高等数学 !高
            """, now: now)
        #expect(batch.count == 4)
        #expect(batch[0].parentIndex == nil)
        #expect(batch[0].result.title == "完成实验报告")
        #expect(batch[0].result.remindMinutesList == [0, 15])
        #expect(batch[1].parentIndex == 0)
        #expect(batch[1].result.title == "整理数据")
        #expect(batch[2].parentIndex == 0)
        #expect(batch[2].result.title == "画图")
        #expect(batch[3].parentIndex == nil)
        #expect(batch[3].result.courseName == "高等数学")
        #expect(batch[3].result.priority == 3)
    }

    // MARK: - Single-Session Course Todo Scoping

    @Test("CourseExpander nextOccurrence merges multi-slot courses and occurrence handles reschedule/cancel")
    func courseExpanderSessionLogic() {
        let mon = Course(
            id: "c-mon", semesterId: sem.id, name: "高等数学", dayOfWeek: 1, startPeriod: 1, endPeriod: 2,
            weeks: Set(1...16))
        let wed = Course(
            id: "c-wed", semesterId: sem.id, name: "高等数学", dayOfWeek: 3, startPeriod: 3, endPeriod: 4,
            weeks: Set(1...16))

        let next = CourseExpander.nextOccurrence(
            semester: sem,
            courses: [mon, wed],
            exceptions: [],
            courseId: mon.id,
            after: LocalDateTime(year: 2026, month: 9, day: 1, hour: 10, minute: 0)
        )
        #expect(next?.date == LocalDate(year: 2026, month: 9, day: 2))
        #expect(next?.course.id == wed.id)

        let course = Course(
            id: "c-prob", semesterId: sem.id, name: "概率论", dayOfWeek: 1, startPeriod: 1, endPeriod: 2,
            weeks: [1, 2, 3, 5])
        let exMove = CourseException(
            id: "ex-move",
            courseId: course.id,
            week: 3,
            type: .RESCHEDULE,
            newWeek: 4,
            newDayOfWeek: 5,
            newStartPeriod: 3,
            newEndPeriod: 4,
            newRoom: "教3-301"
        )
        let exCancel = CourseException(id: "ex-cancel", courseId: course.id, week: 5, type: .CANCEL)

        let occ2 = CourseExpander.occurrence(
            semester: sem, courses: [course], exceptions: [exMove, exCancel], courseId: course.id, originalWeek: 2)
        #expect(occ2?.week == 2)
        #expect(occ2?.originalWeek == 2)
        #expect(occ2?.date == LocalDate(year: 2026, month: 9, day: 7))

        let occ3 = CourseExpander.occurrence(
            semester: sem, courses: [course], exceptions: [exMove, exCancel], courseId: course.id, originalWeek: 3)
        #expect(occ3?.week == 4)
        #expect(occ3?.originalWeek == 3)
        #expect(occ3?.date == LocalDate(year: 2026, month: 9, day: 25))
        #expect(occ3?.room == "教3-301")
        #expect(occ3?.rescheduled == true)

        #expect(
            CourseExpander.occurrence(
                semester: sem, courses: [course], exceptions: [exMove, exCancel], courseId: course.id, originalWeek: 5)
                == nil)
        #expect(
            CourseExpander.occurrence(
                semester: sem, courses: [course], exceptions: [exMove, exCancel], courseId: course.id, originalWeek: 99)
                == nil)
    }

    @Test("Pinned courseWeek task only matches its pinned slot and week, follows reschedule, and clears on cancel")
    func pinnedCourseWeekScoping() {
        let mon = Course(
            id: "c-mon", semesterId: sem.id, name: "概率论", dayOfWeek: 1, startPeriod: 1, endPeriod: 2, weeks: Set(1...16)
        )
        let fri = Course(
            id: "c-fri", semesterId: sem.id, name: "概率论", dayOfWeek: 5, startPeriod: 1, endPeriod: 2, weeks: Set(1...16)
        )
        let courses = [mon, fri]
        let pinned = GokeTask(id: "t-pin", title: "交第一批作业").withCourseLink(
            courseId: mon.id, courseWeek: 14, dueBeforeNextClass: true)
        #expect(pinned.courseWeek == 14)

        let nowWeek14 = LocalDateTime(year: 2026, month: 11, day: 30, hour: 8, minute: 0)
        let counts = TaskLogic.occurrenceCounts(
            [pinned], semester: sem, courses: courses, exceptions: [], now: nowWeek14)
        #expect(counts == [TaskLogic.CourseOccurrenceKey(courseId: mon.id, originalWeek: 14): 1])

        let occMon14 = CourseExpander.occurrence(
            semester: sem, courses: courses, exceptions: [], courseId: mon.id, originalWeek: 14)!
        let occFri14 = CourseExpander.occurrence(
            semester: sem, courses: courses, exceptions: [], courseId: fri.id, originalWeek: 14)!
        let occMon15 = CourseExpander.occurrence(
            semester: sem, courses: courses, exceptions: [], courseId: mon.id, originalWeek: 15)!
        #expect(
            TaskLogic.matchesOccurrence(
                task: pinned, occurrence: occMon14, semester: sem, courses: courses, exceptions: [], now: nowWeek14))
        #expect(
            !TaskLogic.matchesOccurrence(
                task: pinned, occurrence: occFri14, semester: sem, courses: courses, exceptions: [], now: nowWeek14))
        #expect(
            !TaskLogic.matchesOccurrence(
                task: pinned, occurrence: occMon15, semester: sem, courses: courses, exceptions: [], now: nowWeek14))

        let resched = CourseException(
            id: "ex-r",
            courseId: mon.id,
            week: 14,
            type: .RESCHEDULE,
            newDayOfWeek: 2,
            newStartPeriod: 3,
            newEndPeriod: 4
        )
        let nowWeek15 = LocalDateTime(year: 2026, month: 12, day: 7, hour: 10, minute: 0)
        let movedOcc = CourseExpander.occurrence(
            semester: sem, courses: courses, exceptions: [resched], courseId: mon.id, originalWeek: 14)!
        #expect(movedOcc.date == LocalDate(year: 2026, month: 12, day: 1))
        #expect(
            TaskLogic.matchesOccurrence(
                task: pinned, occurrence: movedOcc, semester: sem, courses: courses, exceptions: [resched],
                now: nowWeek15))
        #expect(
            TaskLogic.effectiveDue(task: pinned, semester: sem, courses: courses, exceptions: [resched], now: nowWeek15)
                == movedOcc.start)

        let cancelled = CourseException(id: "ex-c", courseId: mon.id, week: 14, type: .CANCEL)
        #expect(
            TaskLogic.occurrenceCounts(
                [pinned], semester: sem, courses: courses, exceptions: [cancelled], now: nowWeek14
            ).isEmpty)
    }

    @Test("Unpinned dueBeforeNextClass task attaches only to single next occurrence")
    func unpinnedNextOccurrenceScoping() {
        let mon = Course(
            id: "c-mon", semesterId: sem.id, name: "高等数学", dayOfWeek: 1, startPeriod: 1, endPeriod: 2,
            weeks: Set(1...16))
        let fri = Course(
            id: "c-fri", semesterId: sem.id, name: "高等数学", dayOfWeek: 5, startPeriod: 1, endPeriod: 2,
            weeks: Set(1...16))
        let courses = [mon, fri]
        let unpinned = GokeTask(id: "t-unpinned", title: "预习", courseId: mon.id, dueBeforeNextClass: true)

        let tuesday = LocalDateTime(year: 2026, month: 9, day: 1, hour: 10, minute: 0)
        let counts = TaskLogic.occurrenceCounts(
            [unpinned], semester: sem, courses: courses, exceptions: [], now: tuesday)
        #expect(counts == [TaskLogic.CourseOccurrenceKey(courseId: fri.id, originalWeek: 1): 1])
    }

    @Test("forCourse groups same semester slots and isolates other semesters")
    func forCourseGrouping() {
        let mon = Course(
            id: "c1", semesterId: sem.id, name: "数字逻辑", dayOfWeek: 1, startPeriod: 1, endPeriod: 2, weeks: [1, 2])
        let thu = Course(
            id: "c2", semesterId: sem.id, name: " 数字逻辑 ", dayOfWeek: 4, startPeriod: 3, endPeriod: 4, weeks: [1, 2])
        let nextSemCourse = Course(
            id: "c3", semesterId: otherSem.id, name: "数字逻辑", dayOfWeek: 2, startPeriod: 1, endPeriod: 2, weeks: [1])

        let tasks = [
            GokeTask(id: "t1", title: "交预习报告", courseId: mon.id),
            GokeTask(id: "t2", title: "带实验板", courseId: thu.id),
            GokeTask(id: "t3", title: "已完成", done: true, courseId: mon.id),
            GokeTask(id: "t4", title: "子任务", parentId: "t1", courseId: mon.id),
            GokeTask(id: "t5", title: "已删除", courseId: mon.id, deletedAt: 123),
            GokeTask(id: "t6", title: "下学期", courseId: nextSemCourse.id),
        ]
        let courses = [mon, thu, nextSemCourse]

        #expect(TaskLogic.forCourse(tasks, courses: courses, target: mon).map(\.id) == ["t1", "t2"])
        #expect(
            TaskLogic.forCourse(tasks, courses: courses, target: thu, includeDone: true).map(\.id) == [
                "t1", "t2", "t3",
            ])
        #expect(TaskLogic.forCourse(tasks, courses: courses, target: nextSemCourse).map(\.id) == ["t6"])
    }
}

@Suite("QuickAddParser Spans, Body Guard & Rewrite Helpers")
struct QuickAddTokenSpanAndRewriteTests {
    private let now = LocalDateTime(year: 2026, month: 9, day: 1, hour: 10, minute: 0)

    @Test("hasBodyText rejects empty and token-only inputs while allowing real titles")
    func hasBodyTextPredicate() {
        let empty = QuickAddParser.parse("   ", now: now)
        #expect(!empty.hasBodyText)
        #expect(!empty.hasBodyText(in: "   "))

        let tokenOnly = QuickAddParser.parse("明天 !高", now: now)
        #expect(!tokenOnly.hasBodyText)
        #expect(!tokenOnly.hasBodyText(in: "明天 !高"))
        #expect(tokenOnly.priority == 3)
        #expect(tokenOnly.due?.date == LocalDate(year: 2026, month: 9, day: 2))

        let multiTokenOnly = QuickAddParser.parse("明天 15:00 #学习 /高数 提醒!", now: now)
        #expect(!multiTokenOnly.hasBodyText)

        let normal = QuickAddParser.parse("买牛奶 明天 !高", now: now)
        #expect(normal.hasBodyText)
        #expect(normal.hasBodyText(in: "买牛奶 明天 !高"))
        #expect(normal.title == "买牛奶")

        let plain = QuickAddParser.parse("写高数作业", now: now)
        #expect(plain.hasBodyText)
        #expect(plain.title == "写高数作业")

        let duplicateDate = QuickAddParser.parse("明天 明天", now: now)
        #expect(!duplicateDate.hasBodyText)

        let partialRemind = QuickAddParser.parse("提醒 提醒事项", now: now)
        #expect(partialRemind.hasBodyText)
        #expect(partialRemind.title == "提醒事项")
    }

    @Test("tokenRanges enforces non-overlap and remind-keyword boundary checks")
    func tokenRangesBoundaryAndOverlap() {
        // "提醒" inside "不提醒" must NOT match; standalone "提醒" after space MUST match.
        let text = "不提醒 明天 提醒 !高"
        let parsed = QuickAddParser.parse(text, now: now)
        let spans = QuickAddParser.tokenRanges(in: text, tokens: parsed.tokens)

        let remindSpan = spans.first(where: { $0.token.kind == .remind })
        #expect(remindSpan != nil)
        if let remindSpan {
            #expect(String(text[remindSpan.range]) == "提醒")
            // Must point to the standalone "提醒" at index 7 (UTF-16), NOT inside "不提醒" (index 1).
            #expect(remindSpan.utf16Range.lowerBound == 7)
            #expect(remindSpan.utf16Range.count == 2)
        }

        let dateSpan = spans.first(where: { $0.token.kind == .date })
        #expect(dateSpan.map { String(text[$0.range]) } == "明天")

        let prioSpan = spans.first(where: { $0.token.kind == .priority })
        #expect(prioSpan.map { String(text[$0.range]) } == "!高")

        // Ensure no two spans overlap in UTF-16 space.
        let sorted = spans.sorted { $0.utf16Range.lowerBound < $1.utf16Range.lowerBound }
        for i in 1..<sorted.count {
            #expect(sorted[i - 1].utf16Range.upperBound <= sorted[i].utf16Range.lowerBound)
        }

        // Delimiter-bounded remind token: comma on left, priority on right.
        let delimText = "交报告，提醒! !中"
        let delimSpans = QuickAddParser.tokenRanges(for: delimText, now: now)
        #expect(delimSpans.first(where: { $0.token.kind == .remind }).map { String(delimText[$0.range]) } == "提醒!")
        #expect(delimSpans.first(where: { $0.token.kind == .priority }).map { String(delimText[$0.range]) } == "!中")

        // Non-overlapping identical tokens in manually supplied token list.
        let dupText = "明天 明天"
        let dupSpans = QuickAddParser.tokenRanges(
            in: dupText,
            tokens: [QuickToken(text: "明天", kind: .date), QuickToken(text: "明天", kind: .date)]
        )
        #expect(dupSpans.count == 2)
        #expect(dupSpans[0].utf16Range == 0..<2)
        #expect(dupSpans[1].utf16Range == 3..<5)
    }

    @Test("rewriteQuickField replaces/clears tokens and handles prefix prompts")
    func rewriteQuickFieldBehavior() {
        let input = "交高数作业 明天 15:00 !高 #学习 /高数"
        let parsed = QuickAddParser.parse(input, now: now)

        // Replace priority
        let rPrio = QuickAddParser.rewriteQuickField(
            current: input,
            tokens: parsed.tokens,
            kinds: [.priority],
            add: "!低"
        )
        #expect(rPrio.text == "交高数作业 明天 15:00 #学习 /高数 !低 ")
        #expect(rPrio.cursorUTF16 == rPrio.text.utf16.count)

        // Clear priority
        let rClearPrio = QuickAddParser.rewriteQuickField(
            current: input,
            tokens: parsed.tokens,
            kinds: [.priority],
            add: nil
        )
        #expect(rClearPrio.text == "交高数作业 明天 15:00 #学习 /高数")

        // Clear date + time together
        let rClearWhen = QuickAddParser.rewriteQuickField(
            current: input,
            tokens: parsed.tokens,
            kinds: [.date, .time],
            add: nil
        )
        #expect(rClearWhen.text == "交高数作业 !高 #学习 /高数")

        // Replace course
        let rCourse = QuickAddParser.rewriteQuickField(
            current: input,
            tokens: parsed.tokens,
            kinds: [.course],
            add: "/线代"
        )
        #expect(rCourse.text == "交高数作业 明天 15:00 !高 #学习 /线代 ")

        // Prefix prompt '#' omits trailing space and is idempotent
        let rPrefixEmpty = QuickAddParser.rewriteQuickField(current: "", tokens: [], kinds: [.list], add: "#")
        #expect(rPrefixEmpty.text == "#")
        let rPrefixRepeat = QuickAddParser.rewriteQuickField(current: "买菜 #", tokens: [], kinds: [.list], add: "#")
        #expect(rPrefixRepeat.text == "买菜 #")
        let rPrefixAppend = QuickAddParser.rewriteQuickField(current: "买菜", tokens: [], kinds: [.list], add: "#")
        #expect(rPrefixAppend.text == "买菜 #")
    }

    @Test("toggleTag adds missing tags and removes existing tags without disturbing siblings")
    func toggleTagBehavior() {
        let base = "交作业 @重要 @考试"
        let parsed = QuickAddParser.parse(base, now: now)

        let removed = QuickAddParser.toggleTag(current: base, tokens: parsed.tokens, tag: "重要")
        #expect(removed.text == "交作业 @考试")

        let added = QuickAddParser.toggleTag(
            current: "交作业 @考试", tokens: QuickAddParser.parse("交作业 @考试", now: now).tokens, tag: "复习")
        #expect(added.text == "交作业 @考试 @复习 ")
    }

    // MARK: - Recurrence Parsing & Token Dismissal

    @Test("Parses Chinese and English recurrence phrases and synthesizes default anchor due")
    func parsesRecurrencePhrasesAndAnchorDue() {
        // 2026-10-26 is Monday 09:00
        let monNow = LocalDateTime(year: 2026, month: 10, day: 26, hour: 9, minute: 0)

        let dailyCn = QuickAddParser.parse("每天 吃维生素", now: monNow)
        #expect(dailyCn.title == "吃维生素")
        #expect(dailyCn.repeatRule == Recurrence(freq: .DAILY))
        #expect(dailyCn.due == LocalDateTime(year: 2026, month: 10, day: 26, hour: 0, minute: 0))
        #expect(!dailyCn.dueHasTime)
        #expect(dailyCn.tokens == [QuickToken(text: "每天", kind: .repeat)])

        let dailyEn = QuickAddParser.parse("Stretch every day", now: monNow)
        #expect(dailyEn.title == "Stretch")
        #expect(dailyEn.repeatRule == Recurrence(freq: .DAILY))
        #expect(dailyEn.due == LocalDateTime(year: 2026, month: 10, day: 26, hour: 0, minute: 0))
        #expect(dailyEn.tokens == [QuickToken(text: "every day", kind: .repeat)])

        let workdayCn = QuickAddParser.parse("工作日 9:30 站会", now: monNow)
        #expect(workdayCn.title == "站会")
        #expect(workdayCn.repeatRule == Recurrence(freq: .WEEKLY, byDays: [1, 2, 3, 4, 5]))
        #expect(workdayCn.due == LocalDateTime(year: 2026, month: 10, day: 26, hour: 9, minute: 30))
        #expect(workdayCn.dueHasTime)

        let workdayEn = QuickAddParser.parse(
            "Standup every weekday", now: LocalDateTime(year: 2026, month: 10, day: 31, hour: 9, minute: 0))
        #expect(workdayEn.title == "Standup")
        #expect(workdayEn.repeatRule == Recurrence(freq: .WEEKLY, byDays: [1, 2, 3, 4, 5]))
        // Saturday 2026-10-31 -> next workday Monday 2026-11-02
        #expect(workdayEn.due == LocalDateTime(year: 2026, month: 11, day: 2, hour: 0, minute: 0))

        let weeklyCn = QuickAddParser.parse("每周五 下午3点 周报", now: monNow)
        #expect(weeklyCn.title == "周报")
        #expect(weeklyCn.repeatRule == Recurrence(freq: .WEEKLY, byDays: [5]))
        #expect(weeklyCn.due == LocalDateTime(year: 2026, month: 10, day: 30, hour: 15, minute: 0))
        #expect(weeklyCn.dueHasTime)

        let weeklyEn = QuickAddParser.parse("Gym every Friday", now: monNow)
        #expect(weeklyEn.title == "Gym")
        #expect(weeklyEn.repeatRule == Recurrence(freq: .WEEKLY, byDays: [5]))
        #expect(weeklyEn.due == LocalDateTime(year: 2026, month: 10, day: 30, hour: 0, minute: 0))

        let monthlyHao = QuickAddParser.parse("每月15号 交房租", now: monNow)
        #expect(monthlyHao.title == "交房租")
        #expect(monthlyHao.repeatRule == Recurrence(freq: .MONTHLY, byDays: [15]))
        #expect(monthlyHao.due == LocalDateTime(year: 2026, month: 11, day: 15, hour: 0, minute: 0))

        let monthlyRi = QuickAddParser.parse("每月28日 还信用卡", now: monNow)
        #expect(monthlyRi.title == "还信用卡")
        #expect(monthlyRi.repeatRule == Recurrence(freq: .MONTHLY, byDays: [28]))
        #expect(monthlyRi.due == LocalDateTime(year: 2026, month: 10, day: 28, hour: 0, minute: 0))
    }

    @Test("Recurrence coexists with explicit date and enforces word boundaries & valid monthly days")
    func recurrenceCoexistenceAndBoundaries() {
        let monNow = LocalDateTime(year: 2026, month: 10, day: 26, hour: 9, minute: 0)

        let withExplicitDate = QuickAddParser.parse("明天 每天 吃药", now: monNow)
        #expect(withExplicitDate.title == "吃药")
        #expect(withExplicitDate.repeatRule == Recurrence(freq: .DAILY))
        #expect(withExplicitDate.due == LocalDateTime(year: 2026, month: 10, day: 27, hour: 0, minute: 0))

        let workdayCalendar = QuickAddParser.parse("整理工作日历", now: monNow)
        #expect(workdayCalendar.title == "整理工作日历")
        #expect(workdayCalendar.repeatRule == nil)
        #expect(workdayCalendar.due == nil)
        #expect(workdayCalendar.tokens.isEmpty)

        let everydayLiteral = QuickAddParser.parse("everyday carry", now: monNow)
        #expect(everydayLiteral.title == "everyday carry")
        #expect(everydayLiteral.repeatRule == nil)
        #expect(everydayLiteral.due == nil)
        #expect(everydayLiteral.tokens.isEmpty)

        let outOfRangeMonthly = QuickAddParser.parse("每月32号 交水电费", now: monNow)
        #expect(outOfRangeMonthly.title == "每月32号 交水电费")
        #expect(outOfRangeMonthly.repeatRule == nil)
        #expect(outOfRangeMonthly.due == nil)

        let zeroMonthly = QuickAddParser.parse("每月0日 交水电费", now: monNow)
        #expect(zeroMonthly.title == "每月0日 交水电费")
        #expect(zeroMonthly.repeatRule == nil)
        #expect(zeroMonthly.due == nil)

        // tokenRanges respects boundaries for 工作日 when preceded by 工作日历
        let mixedText = "工作日历 工作日 打卡"
        let mixedSpans = QuickAddParser.tokenRanges(for: mixedText, now: monNow)
        let repeatSpan = mixedSpans.first(where: { $0.token.kind == .repeat })
        #expect(repeatSpan != nil)
        if let repeatSpan {
            #expect(String(mixedText[repeatSpan.range]) == "工作日")
            #expect(repeatSpan.utf16Range.lowerBound == 5)
        }
    }

    @Test("Dismissing recurrence token keeps literal text and does not rematch date substring")
    func dismissRecurrenceDoesNotRematchDateSubstring() {
        let monNow = LocalDateTime(year: 2026, month: 10, day: 26, hour: 9, minute: 0)

        let weekly = QuickAddParser.parse(
            "每周五 复盘",
            now: monNow,
            ignoredTokens: [QuickToken(text: "每周五", kind: .repeat)]
        )
        #expect(weekly.title == "每周五 复盘")
        #expect(weekly.repeatRule == nil)
        #expect(weekly.due == nil)
        #expect(weekly.tokens.isEmpty)

        let monthly = QuickAddParser.parse(
            "每月15号 复盘",
            now: monNow,
            ignoredTokens: [QuickToken(text: "每月15号", kind: .repeat)]
        )
        #expect(monthly.title == "每月15号 复盘")
        #expect(monthly.repeatRule == nil)
        #expect(monthly.due == nil)
        #expect(monthly.tokens.isEmpty)

        let batch = QuickAddParser.parseLines(
            "每天 晨跑\n每周五 交周报",
            now: monNow,
            ignoredTokens: [QuickToken(text: "每周五", kind: .repeat)]
        )
        #expect(batch.count == 2)
        #expect(batch[0].result.title == "晨跑")
        #expect(batch[0].result.repeatRule == Recurrence(freq: .DAILY))
        #expect(batch[1].result.title == "每周五 交周报")
        #expect(batch[1].result.repeatRule == nil)
        #expect(batch[1].result.due == nil)
    }

    @Test("Dynamic remind keyword containing regex metacharacters is escaped verbatim")
    func dynamicRemindKeywordWithRegexMetacharacters() {
        let plusCfg = QuickAddConfig(remindKeyword: "a+b")
        let exactPlus = QuickAddParser.parse("明天 开会 a+b", now: now, config: plusCfg)
        #expect(exactPlus.title == "开会")
        #expect(exactPlus.remindMinutesList == [0, 15])
        #expect(!exactPlus.remindPersistent)
        #expect(exactPlus.tokens.contains(QuickToken(text: "a+b", kind: .remind)))

        let quantifierProbe = QuickAddParser.parse("明天 开会 aaab", now: now, config: plusCfg)
        #expect(quantifierProbe.title == "开会 aaab")
        #expect(quantifierProbe.remindMinutesList.isEmpty)

        let bracketCfg = QuickAddConfig(remindKeyword: "[提醒]")
        let prefixBracket = QuickAddParser.parse("提前10分钟[提醒]! 交作业", now: now, config: bracketCfg)
        #expect(prefixBracket.title == "交作业")
        #expect(prefixBracket.remindMinutesList == [10])
        #expect(prefixBracket.remindPersistent)
        #expect(prefixBracket.tokens.contains(QuickToken(text: "提前10分钟[提醒]!", kind: .remind)))

        let dotQCfg = QuickAddConfig(remindKeyword: "r.m?")
        let suffixDotQ = QuickAddParser.parse("开会 r.m?15m", now: now, config: dotQCfg)
        #expect(suffixDotQ.title == "开会")
        #expect(suffixDotQ.remindMinutesList == [15])
        #expect(!suffixDotQ.remindPersistent)

        let wildcardProbe = QuickAddParser.parse("开会 rxm", now: now, config: dotQCfg)
        #expect(wildcardProbe.title == "开会 rxm")
        #expect(wildcardProbe.remindMinutesList.isEmpty)

        let anchorCfg = QuickAddConfig(remindKeyword: "$alert^")
        let anchorMatch = QuickAddParser.parse("交作业 $alert^", now: now, config: anchorCfg)
        #expect(anchorMatch.title == "交作业")
        #expect(anchorMatch.remindMinutesList == [0, 15])
    }

    @Test("Multi-byte Unicode and emoji text around consumed tokens stays intact and aligned")
    func multiByteUnicodeAndEmojiAroundTokens() {
        let monNow = LocalDateTime(year: 2026, month: 10, day: 26, hour: 9, minute: 0)

        let emojiResult = QuickAddParser.parse("🎉 明天 下午3点 👨‍👩‍👧‍👦 聚餐 !高 提醒!", now: monNow)
        #expect(emojiResult.title == "🎉 👨‍👩‍👧‍👦 聚餐")
        #expect(emojiResult.due == LocalDateTime(year: 2026, month: 10, day: 27, hour: 15, minute: 0))
        #expect(emojiResult.dueHasTime)
        #expect(emojiResult.priority == 3)
        #expect(emojiResult.remindMinutesList == [0, 15])
        #expect(emojiResult.remindPersistent)

        let repeatEmoji = QuickAddParser.parse("🚀 每周五 9:30 👋🏽 站会 #工作 @团队", now: monNow)
        #expect(repeatEmoji.title == "🚀 👋🏽 站会")
        #expect(repeatEmoji.repeatRule == Recurrence(freq: .WEEKLY, byDays: [5]))
        #expect(repeatEmoji.due == LocalDateTime(year: 2026, month: 10, day: 30, hour: 9, minute: 30))
        #expect(repeatEmoji.dueHasTime)
        #expect(repeatEmoji.listName == "工作")
        #expect(repeatEmoji.tags == ["团队"])

        let spanInput = "🎉👨‍👩‍👧‍👦 明天 提醒 !高"
        let parsed = QuickAddParser.parse(spanInput, now: monNow)
        let spans = QuickAddParser.tokenRanges(in: spanInput, tokens: parsed.tokens)
        #expect(spans.first(where: { $0.token.kind == .date }).map { String(spanInput[$0.range]) } == "明天")
        #expect(spans.first(where: { $0.token.kind == .remind }).map { String(spanInput[$0.range]) } == "提醒")
        #expect(spans.first(where: { $0.token.kind == .priority }).map { String(spanInput[$0.range]) } == "!高")
        let sorted = spans.sorted { $0.utf16Range.lowerBound < $1.utf16Range.lowerBound }
        for i in 1..<sorted.count {
            #expect(sorted[i - 1].utf16Range.upperBound <= sorted[i].utf16Range.lowerBound)
        }
    }

    @Test("Time ranges parse into calendar blocks and handle edge cases")
    func timeRangesParseIntoCalendarBlocks() {
        let monNow = LocalDateTime(year: 2026, month: 10, day: 26, hour: 9, minute: 0)

        let r24 = QuickAddParser.parse("明天 14:00-16:00 组会 #科研", now: monNow)
        #expect(r24.title == "组会")
        #expect(r24.blockStart == LocalDateTime(year: 2026, month: 10, day: 27, hour: 14, minute: 0))
        #expect(r24.blockMinutes == 120)
        #expect(r24.due == LocalDateTime(year: 2026, month: 10, day: 27, hour: 16, minute: 0))
        #expect(r24.dueHasTime)
        #expect(r24.listName == "科研")
        #expect(r24.tokens.contains(QuickToken(text: "14:00-16:00", kind: .time)))

        let cnPeriod = QuickAddParser.parse("明天 下午2点-4点 写实验报告", now: monNow)
        #expect(cnPeriod.title == "写实验报告")
        #expect(cnPeriod.blockStart == LocalDateTime(year: 2026, month: 10, day: 27, hour: 14, minute: 0))
        #expect(cnPeriod.blockMinutes == 120)
        #expect(cnPeriod.due == LocalDateTime(year: 2026, month: 10, day: 27, hour: 16, minute: 0))
        #expect(cnPeriod.dueHasTime)
        #expect(cnPeriod.tokens.contains(QuickToken(text: "下午2点-4点", kind: .time)))

        let tilde = QuickAddParser.parse("明天 9:30~11:00 自习", now: monNow)
        #expect(tilde.title == "自习")
        #expect(tilde.blockStart == LocalDateTime(year: 2026, month: 10, day: 27, hour: 9, minute: 30))
        #expect(tilde.blockMinutes == 90)
        #expect(tilde.due == LocalDateTime(year: 2026, month: 10, day: 27, hour: 11, minute: 0))

        let fullTilde = QuickAddParser.parse("明天 9:30～11:00 自习", now: monNow)
        #expect(fullTilde.title == "自习")
        #expect(fullTilde.blockStart == LocalDateTime(year: 2026, month: 10, day: 27, hour: 9, minute: 30))
        #expect(fullTilde.blockMinutes == 90)
        #expect(fullTilde.due == LocalDateTime(year: 2026, month: 10, day: 27, hour: 11, minute: 0))

        let cnDao = QuickAddParser.parse("明天 下午2点半到4点半 讨论", now: monNow)
        #expect(cnDao.title == "讨论")
        #expect(cnDao.blockStart == LocalDateTime(year: 2026, month: 10, day: 27, hour: 14, minute: 30))
        #expect(cnDao.blockMinutes == 120)
        #expect(cnDao.due == LocalDateTime(year: 2026, month: 10, day: 27, hour: 16, minute: 30))

        let cnZhi = QuickAddParser.parse("明天 上午10点至下午2点 实验室", now: monNow)
        #expect(cnZhi.title == "实验室")
        #expect(cnZhi.blockStart == LocalDateTime(year: 2026, month: 10, day: 27, hour: 10, minute: 0))
        #expect(cnZhi.blockMinutes == 240)
        #expect(cnZhi.due == LocalDateTime(year: 2026, month: 10, day: 27, hour: 14, minute: 0))

        let impliedPm = QuickAddParser.parse("明晚 7点-9点 复习", now: monNow)
        #expect(impliedPm.title == "复习")
        #expect(impliedPm.blockStart == LocalDateTime(year: 2026, month: 10, day: 27, hour: 19, minute: 0))
        #expect(impliedPm.blockMinutes == 120)
        #expect(impliedPm.due == LocalDateTime(year: 2026, month: 10, day: 27, hour: 21, minute: 0))

        let reversed = QuickAddParser.parse("明天 16:00-14:00 开会", now: monNow)
        #expect(reversed.blockStart == nil)
        #expect(reversed.blockMinutes == nil)
        #expect(reversed.due == LocalDateTime(year: 2026, month: 10, day: 27, hour: 16, minute: 0))
        #expect(reversed.dueHasTime)

        let equalRange = QuickAddParser.parse("明天 14:00-14:00 开会", now: monNow)
        #expect(equalRange.blockStart == nil)
        #expect(equalRange.blockMinutes == nil)
        #expect(equalRange.due == LocalDateTime(year: 2026, month: 10, day: 27, hour: 14, minute: 0))
        #expect(equalRange.dueHasTime)

        let single = QuickAddParser.parse("明天 14:00 开会", now: monNow)
        #expect(single.title == "开会")
        #expect(single.blockStart == nil)
        #expect(single.blockMinutes == nil)
        #expect(single.due == LocalDateTime(year: 2026, month: 10, day: 27, hour: 14, minute: 0))
        #expect(single.dueHasTime)

        let dateHyphen = QuickAddParser.parse("10-28 交报告", now: monNow)
        #expect(dateHyphen.title == "交报告")
        #expect(dateHyphen.due?.date == LocalDate(year: 2026, month: 10, day: 28))
        #expect(!dateHyphen.dueHasTime)
        #expect(dateHyphen.blockStart == nil)
        #expect(dateHyphen.blockMinutes == nil)

        let dateLikeTimeRange = QuickAddParser.parse("明天 9:05-10:30 晨会", now: monNow)
        #expect(dateLikeTimeRange.title == "晨会")
        #expect(dateLikeTimeRange.blockStart == LocalDateTime(year: 2026, month: 10, day: 27, hour: 9, minute: 5))
        #expect(dateLikeTimeRange.blockMinutes == 85)
        #expect(dateLikeTimeRange.due == LocalDateTime(year: 2026, month: 10, day: 27, hour: 10, minute: 30))
        #expect(dateLikeTimeRange.dueHasTime)
    }

    @Test("Dismissing time-range token keeps literal text and does not rematch substrings")
    func dismissTimeRangeTokenDoesNotRematchSubstrings() {
        let monNow = LocalDateTime(year: 2026, month: 10, day: 26, hour: 9, minute: 0)

        let r = QuickAddParser.parse(
            "明天 14:00-16:00 组会",
            now: monNow,
            ignoredTokens: [QuickToken(text: "14:00-16:00", kind: .time)]
        )
        #expect(r.title == "14:00-16:00 组会")
        #expect(r.due == LocalDateTime(year: 2026, month: 10, day: 27, hour: 0, minute: 0))
        #expect(!r.dueHasTime)
        #expect(r.blockStart == nil)
        #expect(r.blockMinutes == nil)
        #expect(r.tokens == [QuickToken(text: "明天", kind: .date)])

        let cn = QuickAddParser.parse(
            "下午2点-4点 实验",
            now: monNow,
            ignoredTokens: [QuickToken(text: "下午2点-4点", kind: .time)]
        )
        #expect(cn.title == "下午2点-4点 实验")
        #expect(cn.due == nil)
        #expect(!cn.dueHasTime)
        #expect(cn.blockStart == nil)
        #expect(cn.blockMinutes == nil)
        #expect(cn.tokens.isEmpty)
    }

    @Test("Reminder regex cache compiles once per normalized keyword and caps custom entries")
    func reminderRegexCacheCompilesOncePerNormalizedKeywordAndCapsEntries() {
        let defaultCfg = QuickAddConfig.default
        let paddedDefaultCfg = QuickAddConfig(remindKeyword: " 提醒 ")
        let blankCfg = QuickAddConfig(remindKeyword: "   ")
        let alarmCfg = QuickAddConfig(remindKeyword: "闹钟")
        let paddedAlarmCfg = QuickAddConfig(remindKeyword: " 闹钟\n")
        let bellCfg = QuickAddConfig(remindKeyword: "铃声")

        let steps = QuickAddParser.reminderRegexCompileStepsForTesting(
            parsing: [
                ("明天下午3点 开会 提醒", defaultCfg),
                ("提前15分钟提醒! 交作业", paddedDefaultCfg),
                ("交作业 提醒", blankCfg),
                ("交作业 闹钟30分钟", alarmCfg),
                ("提前半小时闹钟! 交作业", paddedAlarmCfg),
                ("开会 铃声", bellCfg),
                ("开会 闹钟", alarmCfg),
            ],
            now: now
        )

        #expect(steps.count == 7)

        // Default keyword uses the static entry without custom compilation.
        #expect(steps[0].result.title == "开会")
        #expect(steps[0].result.remindMinutesList == [0, 15])
        #expect(steps[0].defaultCompiles == 1)
        #expect(steps[0].customCompiles == 0)
        #expect(steps[0].customCacheCount == 0)

        // Normalized default keyword reuses the same static entry.
        #expect(steps[1].result.title == "交作业")
        #expect(steps[1].result.remindMinutesList == [15])
        #expect(steps[1].result.remindPersistent)
        #expect(steps[1].defaultCompiles == 1)
        #expect(steps[1].customCompiles == 0)
        #expect(steps[1].customCacheCount == 0)

        // Blank keyword returns early before any cache lookup.
        #expect(steps[2].result.title == "交作业 提醒")
        #expect(steps[2].result.remindMinutesList.isEmpty)
        #expect(steps[2].customCompiles == 0)
        #expect(steps[2].customCacheCount == 0)

        // First custom keyword compiles once.
        #expect(steps[3].result.title == "交作业")
        #expect(steps[3].result.remindMinutesList == [30])
        #expect(steps[3].customCompiles == 1)
        #expect(steps[3].customCacheCount == 1)

        // Repeated parse with the same normalized custom keyword reuses the cached entry.
        #expect(steps[4].result.title == "交作业")
        #expect(steps[4].result.remindMinutesList == [30])
        #expect(steps[4].result.remindPersistent)
        #expect(steps[4].customCompiles == 1)
        #expect(steps[4].customCacheCount == 1)

        // Switching to a new custom keyword compiles the new entry.
        #expect(steps[5].result.title == "开会")
        #expect(steps[5].result.remindMinutesList == [0, 15])
        #expect(steps[5].customCompiles == 2)
        #expect(steps[5].customCacheCount == 2)

        // Switching back to the previously cached custom keyword does not recompile.
        #expect(steps[6].result.title == "开会")
        #expect(steps[6].result.remindMinutesList == [0, 15])
        #expect(steps[6].customCompiles == 2)
        #expect(steps[6].customCacheCount == 2)

        // Verify the 32-entry cap clears the custom cache before inserting the 33rd unique keyword.
        var capInputs: [(text: String, config: QuickAddConfig)] = (0..<32).map { index in
            ("交作业 kw\(index)", QuickAddConfig(remindKeyword: "kw\(index)"))
        }
        capInputs.append(("交作业 kw32", QuickAddConfig(remindKeyword: "kw32")))
        capInputs.append(("交作业 kw32!", QuickAddConfig(remindKeyword: "kw32")))
        capInputs.append(("交作业 kw0", QuickAddConfig(remindKeyword: "kw0")))

        let capSteps = QuickAddParser.reminderRegexCompileStepsForTesting(parsing: capInputs, now: now)
        #expect(capSteps[31].customCompiles == 32)
        #expect(capSteps[31].customCacheCount == 32)

        #expect(capSteps[32].result.title == "交作业")
        #expect(capSteps[32].result.remindMinutesList == [0, 15])
        #expect(capSteps[32].customCompiles == 33)
        #expect(capSteps[32].customCacheCount == 1)

        #expect(capSteps[33].result.remindPersistent)
        #expect(capSteps[33].customCompiles == 33)
        #expect(capSteps[33].customCacheCount == 1)

        #expect(capSteps[34].result.title == "交作业")
        #expect(capSteps[34].customCompiles == 34)
        #expect(capSteps[34].customCacheCount == 2)
    }

    @Test("Concurrent reminder parsing with default and custom keywords is thread-safe")
    func concurrentReminderParsingWithDefaultAndCustomKeywords() async {
        let testNow = now
        let cases: [(input: String, config: QuickAddConfig, title: String, offsets: [Int], persistent: Bool)] = [
            ("明天下午3点 开会 提醒!", .default, "开会", [0, 15], true),
            ("提前15分钟提醒 交作业", .default, "交作业", [15], false),
            ("交作业 闹钟30分钟!", QuickAddConfig(remindKeyword: "闹钟"), "交作业", [30], true),
            ("明天 开会 a+b", QuickAddConfig(remindKeyword: "a+b"), "开会", [0, 15], false),
            ("提前10分钟[提醒]! 交作业", QuickAddConfig(remindKeyword: "[提醒]"), "交作业", [10], true),
            ("开会 r.m?15m", QuickAddConfig(remindKeyword: "r.m?"), "开会", [15], false),
            ("交作业 $alert^", QuickAddConfig(remindKeyword: "$alert^"), "交作业", [0, 15], false),
            ("交作业 提醒", QuickAddConfig(remindKeyword: "   "), "交作业 提醒", [], false),
        ]

        let allMatched = await withTaskGroup(of: Bool.self, returning: Bool.self) { group in
            for worker in 0..<16 {
                group.addTask {
                    for iteration in 0..<25 {
                        let sample = cases[(worker + iteration) % cases.count]
                        let result = QuickAddParser.parse(sample.input, now: testNow, config: sample.config)
                        if result.title != sample.title
                            || result.remindMinutesList != sample.offsets
                            || result.remindPersistent != sample.persistent
                        {
                            return false
                        }
                    }
                    return true
                }
            }
            var ok = true
            for await workerOK in group {
                ok = ok && workerOK
            }
            return ok
        }

        #expect(allMatched)
    }

    @Test("Benchmark 1,000 simulated keystroke parses for default and custom remind keywords")
    func benchmarkSimulatedKeystrokeParses() {
        let keystrokePrefixes = [
            "明",
            "明天",
            "明天 ",
            "明天 下",
            "明天 下午",
            "明天 下午3",
            "明天 下午3点",
            "明天 下午3点 ",
            "明天 下午3点 开",
            "明天 下午3点 开会",
            "明天 下午3点 开会 ",
            "明天 下午3点 开会 提",
            "明天 下午3点 开会 提醒",
            "明天 下午3点 开会 提醒!",
            "明天 下午3点 开会 提前15分钟提醒",
            "明天 下午3点 开会 提醒30分钟!",
            "明天 下午3点 开会 闹",
            "明天 下午3点 开会 闹钟",
            "明天 下午3点 开会 闹钟!",
            "明天 下午3点 开会 提前10分钟闹钟",
        ]
        let iterations = 1_000
        let customConfig = QuickAddConfig(remindKeyword: "闹钟")
        let clock = ContinuousClock()

        // Warm up static non-reminder regexes once.
        _ = QuickAddParser.parse("明天 下午3点 开会 提醒!", now: now)
        _ = QuickAddParser.parse("明天 下午3点 开会 闹钟!", now: now, config: customConfig)

        var defaultTitleChars = 0
        let defaultDuration = clock.measure {
            for i in 0..<iterations {
                let input = keystrokePrefixes[i % keystrokePrefixes.count]
                let result = QuickAddParser.parse(input, now: now)
                defaultTitleChars += result.title.count
            }
        }

        var customTitleChars = 0
        let customDuration = clock.measure {
            for i in 0..<iterations {
                let input = keystrokePrefixes[i % keystrokePrefixes.count]
                let result = QuickAddParser.parse(input, now: now, config: customConfig)
                customTitleChars += result.title.count
            }
        }

        #expect(defaultTitleChars > 0)
        #expect(customTitleChars > 0)
        print(
            "[QuickAddBenchmark] 1000 keystrokes — default: \(defaultDuration), custom: \(customDuration)"
        )
    }
}
