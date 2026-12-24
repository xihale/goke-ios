import Foundation
import Testing
@testable import GokeCore
@testable import GokeCoreModel

@Suite("Post-Exam Automatic Grade Check")
struct JxfwGradeCheckTests {
    private let sem = Semester(
        id: "sem-1",
        name: "2026-2027 第一学期",
        week1Monday: LocalDate(year: 2026, month: 8, day: 31),
        totalWeeks: 18,
        updatedAt: 1
    )

    private func examEvent(
        id: String,
        title: String,
        start: LocalDateTime,
        end: LocalDateTime
    ) -> Event {
        Event(
            id: id,
            title: title,
            start: start,
            end: end,
            kind: .EXAM,
            updatedAt: 1
        )
    }

    @Test("Non-exam courses with grades do not suppress pending exam check")
    func nonExamCoursesWithGradesDoNotSuppressPendingExamCheck() {
        let now = LocalDateTime(date: LocalDate(year: 2027, month: 1, day: 20), time: LocalTime(hour: 10, minute: 0))
        let snap = AppSnapshot(
            semesters: [sem],
            events: [
                examEvent(
                    id: "jxfw-exam/202601/1001",
                    title: "考试：数据结构",
                    start: LocalDateTime(
                        date: LocalDate(year: 2027, month: 1, day: 10), time: LocalTime(hour: 9, minute: 0)),
                    end: LocalDateTime(
                        date: LocalDate(year: 2027, month: 1, day: 10), time: LocalTime(hour: 11, minute: 0))
                )
            ]
        )
        // 已有 3 门无统一考试课程的成绩（总数 3 > 考试数 1），但「数据结构」仍未出分
        let grades = [
            JxfwGrade(term: "202601", code: "C1", name: "体育(1)", credit: 1.0, score: "88", gpa: 3.8),
            JxfwGrade(term: "202601", code: "C2", name: "数据结构实验", credit: 1.5, score: "优秀", gpa: 4.5),
            JxfwGrade(term: "202601", code: "C3", name: "音乐鉴赏", credit: 1.5, score: "92", gpa: 4.2),
        ]

        let pending = JxfwGradeCheck.pendingExamsForGradeCheck(snapshot: snap, now: now, grades: grades)
        #expect(pending.count == 1)
        #expect(pending[0].title == "数据结构")
    }

    @Test("Respects 7-day delay and 90-day cutoff")
    func respectsSevenDayDelayAndNinetyDayCutoff() {
        let now = LocalDateTime(date: LocalDate(year: 2027, month: 1, day: 20), time: LocalTime(hour: 10, minute: 0))
        let snap = AppSnapshot(
            semesters: [sem],
            events: [
                // 结束不足 7 天（6 天前）-> 不触发
                examEvent(
                    id: "jxfw-exam/202601/2001",
                    title: "考试：操作系统",
                    start: LocalDateTime(
                        date: LocalDate(year: 2027, month: 1, day: 14), time: LocalTime(hour: 9, minute: 0)),
                    end: LocalDateTime(
                        date: LocalDate(year: 2027, month: 1, day: 14), time: LocalTime(hour: 11, minute: 0))
                ),
                // 恰好满 7 天 -> 触发
                examEvent(
                    id: "jxfw-exam/202601/2002",
                    title: "考试：计算机网络",
                    start: LocalDateTime(
                        date: LocalDate(year: 2027, month: 1, day: 13), time: LocalTime(hour: 8, minute: 0)),
                    end: LocalDateTime(
                        date: LocalDate(year: 2027, month: 1, day: 13), time: LocalTime(hour: 10, minute: 0))
                ),
                // 超过 90 天止损 -> 不触发
                examEvent(
                    id: "jxfw-exam/202601/2003",
                    title: "考试：过旧考试",
                    start: LocalDateTime(
                        date: LocalDate(year: 2026, month: 10, day: 1), time: LocalTime(hour: 8, minute: 0)),
                    end: LocalDateTime(
                        date: LocalDate(year: 2026, month: 10, day: 1), time: LocalTime(hour: 10, minute: 0))
                ),
            ]
        )

        let pending = JxfwGradeCheck.pendingExamsForGradeCheck(snapshot: snap, now: now, grades: [])
        #expect(pending.map(\.title) == ["计算机网络"])
    }

    @Test("Deferred exams and already graded exams return empty")
    func deferredExamsAndAlreadyGradedExamsReturnEmpty() {
        let now = LocalDateTime(date: LocalDate(year: 2027, month: 1, day: 25), time: LocalTime(hour: 10, minute: 0))
        let snap = AppSnapshot(
            semesters: [sem],
            events: [
                examEvent(
                    id: "jxfw-exam/202601/3001",
                    title: "考试：数据结构",
                    start: LocalDateTime(
                        date: LocalDate(year: 2027, month: 1, day: 10), time: LocalTime(hour: 9, minute: 0)),
                    end: LocalDateTime(
                        date: LocalDate(year: 2027, month: 1, day: 10), time: LocalTime(hour: 11, minute: 0))
                ),
                examEvent(
                    id: "jxfw-exam/202601/3002",
                    title: "考试：复变函数",
                    start: LocalDateTime(
                        date: LocalDate(year: 2027, month: 1, day: 11), time: LocalTime(hour: 9, minute: 0)),
                    end: LocalDateTime(
                        date: LocalDate(year: 2027, month: 1, day: 11), time: LocalTime(hour: 11, minute: 0))
                ),
            ]
        )
        let grades = [
            JxfwGrade(term: "202601", code: "CS1", name: "数据结构", credit: 3.0, score: "91", gpa: 4.1),
            // 复变函数在成绩中标为缓考 -> ExamSchedule 自动归入 deferred 而非 finished
            JxfwGrade(term: "202601", code: "MA2", name: "复变函数", credit: 2.0, score: "0", gpa: 0.0, status: "缓考"),
        ]

        let pending = JxfwGradeCheck.pendingExamsForGradeCheck(snapshot: snap, now: now, grades: grades)
        #expect(pending.isEmpty)
    }

    @Test("Unevaluated blank grade still counts as pending")
    func unevaluatedBlankGradeStillCountsAsPending() {
        let now = LocalDateTime(date: LocalDate(year: 2027, month: 1, day: 25), time: LocalTime(hour: 10, minute: 0))
        let snap = AppSnapshot(
            semesters: [sem],
            events: [
                examEvent(
                    id: "jxfw-exam/202601/4001",
                    title: "考试：西方哲学导论",
                    start: LocalDateTime(
                        date: LocalDate(year: 2027, month: 1, day: 10), time: LocalTime(hour: 9, minute: 0)),
                    end: LocalDateTime(
                        date: LocalDate(year: 2027, month: 1, day: 10), time: LocalTime(hour: 11, minute: 0))
                )
            ]
        )
        let grades = [
            JxfwGrade(
                term: "202601", code: "TMP5799", name: "西方哲学导论", credit: 1.5, score: "", gpa: nil, unevaluated: true)
        ]

        let pending = JxfwGradeCheck.pendingExamsForGradeCheck(snapshot: snap, now: now, grades: grades)
        #expect(pending.count == 1)
    }

    @Test("diffNewlyReleasedGrades handles baseline, new, unlocked, and no change")
    func diffNewlyReleasedGradesHandlesBaselineNewUnlockedAndNoChange() {
        let g1 = JxfwGrade(term: "202601", code: "A", name: "高等数学", credit: 4.0, score: "88", gpa: 3.8)
        let g2Hidden = JxfwGrade(
            term: "202601", code: "B", name: "西方哲学导论", credit: 1.5, score: "", gpa: nil, unevaluated: true)
        var g2Unlocked = g2Hidden
        g2Unlocked.score = "91"
        g2Unlocked.gpa = 4.1
        g2Unlocked.unevaluated = false
        let g3New = JxfwGrade(term: "202601", code: "C", name: "数据结构", credit: 3.0, score: "94", gpa: 4.4)

        // 首次无基线 -> 不通知
        #expect(JxfwGradeCheck.diffNewlyReleasedGrades(before: [], after: [g1, g3New], hadBaseline: false).isEmpty)

        // 无变化 -> 不通知
        #expect(JxfwGradeCheck.diffNewlyReleasedGrades(before: [g1], after: [g1], hadBaseline: true).isEmpty)

        // 新增出分 + 从未评教解锁 -> 均识别为新出分
        let diff = JxfwGradeCheck.diffNewlyReleasedGrades(
            before: [g1, g2Hidden],
            after: [g1, g2Unlocked, g3New],
            hadBaseline: true
        )
        #expect(diff == [g2Unlocked, g3New])
    }

    @Test("AppSettings decodes autoGradeCheckEnabled and deferred exam keys with backward-compatible defaults")
    func appSettingsBackwardCompatibleDecoding() throws {
        let legacyJSON = #"{"preset":"mint","remindExam":true}"#
        let decoded = try MintJSON.makeDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.autoGradeCheckEnabled == true)
        #expect(decoded.deferredExamKeys.isEmpty)
        #expect(decoded.dismissedAutoDeferredExamKeys.isEmpty)

        var updated = AppSettings.default
        updated.autoGradeCheckEnabled = false
        updated.deferredExamKeys = ["event:e1", "course:c1:18"]
        updated.dismissedAutoDeferredExamKeys = ["event:e2"]
        let encoded = try MintJSON.makeEncoder().encode(updated)
        let roundTripped = try MintJSON.makeDecoder().decode(AppSettings.self, from: encoded)
        #expect(roundTripped.autoGradeCheckEnabled == false)
        #expect(roundTripped.deferredExamKeys == ["event:e1", "course:c1:18"])
        #expect(roundTripped.dismissedAutoDeferredExamKeys == ["event:e2"])
    }

    @Test("ExamSchedule supports manual deferred toggle, semestersWithExams, and daysUntil")
    func examScheduleDeferredToggleAndHelpers() {
        let semOld = Semester(
            id: "sem-old",
            name: "2025-2026 第二学期",
            week1Monday: LocalDate(year: 2026, month: 3, day: 2),
            totalWeeks: 18,
            isCurrent: false,
            updatedAt: 1
        )
        let semCurrent = Semester(
            id: "sem-cur",
            name: "2026-2027 第一学期",
            week1Monday: LocalDate(year: 2026, month: 8, day: 31),
            totalWeeks: 18,
            isCurrent: true,
            updatedAt: 1
        )
        let c1 = Course(
            id: "exam-c1",
            semesterId: semOld.id,
            name: "期末考试：线性代数",
            room: "教1-202",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [18],
            updatedAt: 1,
            kind: .EXAM
        )
        let c2 = Course(
            id: "exam-c2",
            semesterId: semCurrent.id,
            name: "期末考试：高等数学",
            room: "教2-301",
            dayOfWeek: 3,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [18],
            note: "座位号 15",
            updatedAt: 1,
            kind: .EXAM
        )
        let e1 = examEvent(
            id: "ev-1",
            title: "考试：大学物理",
            start: LocalDateTime(date: LocalDate(year: 2027, month: 1, day: 5), time: LocalTime(hour: 9, minute: 0)),
            end: LocalDateTime(date: LocalDate(year: 2027, month: 1, day: 5), time: LocalTime(hour: 11, minute: 0))
        )
        let snap = AppSnapshot(
            semesters: [semOld, semCurrent],
            courses: [c1, c2],
            events: [e1]
        )

        let examSemesters = ExamSchedule.semestersWithExams(snapshot: snap)
        #expect(examSemesters.map(\.id) == [semCurrent.id, semOld.id])

        let now = LocalDateTime(date: LocalDate(year: 2027, month: 1, day: 2), time: LocalTime(hour: 10, minute: 0))
        #expect(ExamSchedule.daysUntil(now: now, start: e1.start) == 3)

        let initial = ExamSchedule.build(snapshot: snap, now: now)
        #expect(initial.upcoming.contains { $0.key == "event:ev-1" })
        #expect(initial.deferred.isEmpty)

        let afterDefer = ExamSchedule.build(snapshot: snap, now: now, manualDeferredKeys: ["event:ev-1"])
        #expect(!afterDefer.upcoming.contains { $0.key == "event:ev-1" })
        #expect(afterDefer.deferred.contains { $0.key == "event:ev-1" && $0.deferredManual })
    }

    @Test("Failure backoff scales exponentially for retryable errors, caps at 6h, and allows force bypass")
    func failureBackoffExponentialAndForceBypass() {
        // Retryable kinds vs interactive/terminal kinds
        #expect(JxfwGradeCheck.isRetryableFailureKind(.network))
        #expect(JxfwGradeCheck.isRetryableFailureKind(.protocolError))
        #expect(JxfwGradeCheck.isRetryableFailureKind(.other))
        #expect(!JxfwGradeCheck.isRetryableFailureKind(.captcha))
        #expect(!JxfwGradeCheck.isRetryableFailureKind(.sms))
        #expect(!JxfwGradeCheck.isRetryableFailureKind(.blocked))
        #expect(!JxfwGradeCheck.isRetryableFailureKind(.credentials))
        #expect(!JxfwGradeCheck.isRetryableFailureKind(.session))
        #expect(!JxfwGradeCheck.isRetryableFailureKind(.unsupported))

        let minute: Int64 = 60 * 1000
        #expect(JxfwGradeCheck.failureBackoffMillis(consecutiveFailures: 0) == 0)
        #expect(JxfwGradeCheck.failureBackoffMillis(consecutiveFailures: 1) == 15 * minute)
        #expect(JxfwGradeCheck.failureBackoffMillis(consecutiveFailures: 2) == 30 * minute)
        #expect(JxfwGradeCheck.failureBackoffMillis(consecutiveFailures: 3) == 60 * minute)
        #expect(JxfwGradeCheck.failureBackoffMillis(consecutiveFailures: 4) == 120 * minute)
        #expect(JxfwGradeCheck.failureBackoffMillis(consecutiveFailures: 5) == 240 * minute)
        #expect(JxfwGradeCheck.failureBackoffMillis(consecutiveFailures: 6) == 360 * minute)
        #expect(JxfwGradeCheck.failureBackoffMillis(consecutiveFailures: 100) == 360 * minute)

        let t0: Int64 = 1_797_350_400_000
        let retryAfter = JxfwGradeCheck.nextFailureRetryAtMillis(nowMillis: t0, consecutiveFailures: 1)
        #expect(retryAfter == t0 + 15 * minute)

        // Throttled while before retryAfter
        #expect(JxfwGradeCheck.isInFailureBackoff(nowMillis: t0 + 1, retryAfterMillis: retryAfter))
        #expect(JxfwGradeCheck.isInFailureBackoff(nowMillis: retryAfter - 1, retryAfterMillis: retryAfter))

        // Manual / forced checks bypass failure backoff
        #expect(!JxfwGradeCheck.isInFailureBackoff(nowMillis: t0 + 1, retryAfterMillis: retryAfter, force: true))

        // Unthrottled at/after expiry or when cleared (nil)
        #expect(!JxfwGradeCheck.isInFailureBackoff(nowMillis: retryAfter, retryAfterMillis: retryAfter))
        #expect(!JxfwGradeCheck.isInFailureBackoff(nowMillis: t0 + 1, retryAfterMillis: nil))
    }

    @Test("ExamSchedule excludes reference semesters from semestersWithExams and global exam collection")
    func referenceSemesterExamsAreExcludedFromExamSchedule() {
        let primarySem = Semester(
            id: "sem-primary",
            name: "2026-2027 第一学期",
            week1Monday: LocalDate(year: 2026, month: 8, day: 31),
            totalWeeks: 18,
            isCurrent: true,
            isReference: false,
            updatedAt: 1
        )
        let refSem = Semester(
            id: "sem-ref",
            name: "好友参考课表",
            week1Monday: LocalDate(year: 2026, month: 8, day: 31),
            totalWeeks: 18,
            isCurrent: false,
            isReference: true,
            updatedAt: 1
        )
        let primaryExam = Course(
            id: "exam-primary",
            semesterId: primarySem.id,
            name: "期末考试：高等数学",
            room: "教1-101",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [18],
            updatedAt: 1,
            kind: .EXAM
        )
        let refExam = Course(
            id: "exam-ref",
            semesterId: refSem.id,
            name: "期末考试：好友的考试",
            room: "教2-202",
            dayOfWeek: 2,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [18],
            updatedAt: 1,
            kind: .EXAM
        )
        let snap = AppSnapshot(
            semesters: [primarySem, refSem],
            courses: [primaryExam, refExam]
        )

        let examSemesters = ExamSchedule.semestersWithExams(snapshot: snap)
        #expect(examSemesters.map(\.id) == [primarySem.id])

        let now = LocalDateTime(date: LocalDate(year: 2026, month: 12, day: 20), time: LocalTime(hour: 10, minute: 0))
        let schedule = ExamSchedule.build(snapshot: snap, now: now)
        let allKeys = (schedule.upcoming + schedule.finished + schedule.deferred).map(\.key)
        #expect(allKeys.contains("course:\(primaryExam.id):18"))
        #expect(!allKeys.contains("course:\(refExam.id):18"))
    }
}
