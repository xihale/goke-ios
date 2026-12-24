import Foundation
import GokeCoreModel

// MARK: - Exam Schedule Models

public enum ExamSourceKind: String, Sendable, Hashable, Codable {
    case course
    case event
    case task
}

public enum ExamStatus: String, Sendable, Hashable, Codable {
    case inProgress
    case upcoming
    case deferred
    case finished
}

/// 考试安排展示条目（汇聚课程考试、日程考试与考试待办，支持缓考识别与状态分组）。
public struct ExamEntry: Sendable, Hashable, Identifiable {
    public var id: String { key }
    public let key: String
    public let sourceKind: ExamSourceKind
    public let sourceId: String
    public let semesterId: String?
    public let rawTitle: String
    public let title: String
    public let badge: String
    public let isScheduledDeferredSitting: Bool
    public let start: LocalDateTime
    public let end: LocalDateTime
    public let week: Int?
    public let room: String
    public let seat: String?
    public let note: String
    public let teacher: String
    public let status: ExamStatus
    public let deferredByGrade: Bool
    public let deferredManual: Bool

    public var isDeferred: Bool { status == .deferred }
    public var isFinished: Bool { status == .finished }
    public var isUpcomingOrInProgress: Bool { status == .upcoming || status == .inProgress }

    public init(
        key: String,
        sourceKind: ExamSourceKind,
        sourceId: String,
        semesterId: String?,
        rawTitle: String,
        title: String,
        badge: String,
        isScheduledDeferredSitting: Bool,
        start: LocalDateTime,
        end: LocalDateTime,
        week: Int?,
        room: String,
        seat: String?,
        note: String,
        teacher: String,
        status: ExamStatus,
        deferredByGrade: Bool,
        deferredManual: Bool
    ) {
        self.key = key
        self.sourceKind = sourceKind
        self.sourceId = sourceId
        self.semesterId = semesterId
        self.rawTitle = rawTitle
        self.title = title
        self.badge = badge
        self.isScheduledDeferredSitting = isScheduledDeferredSitting
        self.start = start
        self.end = end
        self.week = week
        self.room = room
        self.seat = seat
        self.note = note
        self.teacher = teacher
        self.status = status
        self.deferredByGrade = deferredByGrade
        self.deferredManual = deferredManual
    }
}

/// 考试安排聚合结果（已按待考、缓考、已考完分好组并排好序）。
public struct ExamScheduleState: Sendable, Hashable {
    public let upcoming: [ExamEntry]
    public let deferred: [ExamEntry]
    public let finished: [ExamEntry]

    public var totalCount: Int { upcoming.count + deferred.count + finished.count }
    public var isEmpty: Bool { totalCount == 0 }
    public var nextExam: ExamEntry? { upcoming.first }

    public init(
        upcoming: [ExamEntry] = [],
        deferred: [ExamEntry] = [],
        finished: [ExamEntry] = []
    ) {
        self.upcoming = upcoming
        self.deferred = deferred
        self.finished = finished
    }
}

// MARK: - ExamSchedule

public enum ExamSchedule {
    public struct RawExam: Sendable, Hashable {
        public let key: String
        public let sourceKind: ExamSourceKind
        public let sourceId: String
        public let semesterId: String?
        public let rawTitle: String
        public let normalizedCourseName: String
        public let title: String
        public let badge: String
        public let isScheduledDeferredSitting: Bool
        public let start: LocalDateTime
        public let end: LocalDateTime
        public let week: Int?
        public let room: String
        public let seat: String?
        public let note: String
        public let teacher: String
        public internal(set) var hasLaterExam: Bool

        public init(
            key: String,
            sourceKind: ExamSourceKind,
            sourceId: String,
            semesterId: String?,
            rawTitle: String,
            normalizedCourseName: String,
            title: String,
            badge: String,
            isScheduledDeferredSitting: Bool,
            start: LocalDateTime,
            end: LocalDateTime,
            week: Int?,
            room: String,
            seat: String?,
            note: String,
            teacher: String,
            hasLaterExam: Bool = false
        ) {
            self.key = key
            self.sourceKind = sourceKind
            self.sourceId = sourceId
            self.semesterId = semesterId
            self.rawTitle = rawTitle
            self.normalizedCourseName = normalizedCourseName
            self.title = title
            self.badge = badge
            self.isScheduledDeferredSitting = isScheduledDeferredSitting
            self.start = start
            self.end = end
            self.week = week
            self.room = room
            self.seat = seat
            self.note = note
            self.teacher = teacher
            self.hasLaterExam = hasLaterExam
        }
    }

    /// 收集并分组当前快照中的考试安排；`semesterId` 非空时仅包含该学期的考试课程（日程/待办按日期归属）。
    public static func build(
        snapshot: AppSnapshot,
        now: LocalDateTime,
        grades: [JxfwGrade] = [],
        manualDeferredKeys: Set<String> = [],
        dismissedAutoDeferredKeys: Set<String> = [],
        semesterId: String? = nil,
        fallbackBadge: String = "考试"
    ) -> ExamScheduleState {
        let raw = collectRaw(snapshot: snapshot, semesterId: semesterId, fallbackBadge: fallbackBadge)
        return classify(
            raw: raw,
            now: now,
            grades: grades,
            manualDeferredKeys: manualDeferredKeys,
            dismissedAutoDeferredKeys: dismissedAutoDeferredKeys
        )
    }

    /// Stage 2: 根据 `now`、成绩与缓考配置，对 Stage 1 抽取的原始考试列表做状态分类与排序。
    public static func classify(
        raw: [RawExam],
        now: LocalDateTime,
        grades: [JxfwGrade] = [],
        manualDeferredKeys: Set<String> = [],
        dismissedAutoDeferredKeys: Set<String> = []
    ) -> ExamScheduleState {
        guard !raw.isEmpty else { return ExamScheduleState() }

        let activeDeferredGradeCourses = activeDeferredGradeCourseNames(grades)

        var upcoming: [ExamEntry] = []
        var deferred: [ExamEntry] = []
        var finished: [ExamEntry] = []

        for item in raw {
            let norm = item.normalizedCourseName
            let deferredManual = manualDeferredKeys.contains(item.key)
            let deferredByGrade =
                !item.isScheduledDeferredSitting
                && !norm.isEmpty
                && activeDeferredGradeCourses.contains(norm)
                && !item.hasLaterExam
                && !dismissedAutoDeferredKeys.contains(item.key)

            let status: ExamStatus
            if deferredManual || deferredByGrade {
                status = .deferred
            } else if now >= item.start && now < item.end {
                status = .inProgress
            } else if now < item.start {
                status = .upcoming
            } else {
                status = .finished
            }

            let entry = ExamEntry(
                key: item.key,
                sourceKind: item.sourceKind,
                sourceId: item.sourceId,
                semesterId: item.semesterId,
                rawTitle: item.rawTitle,
                title: item.title,
                badge: item.badge,
                isScheduledDeferredSitting: item.isScheduledDeferredSitting,
                start: item.start,
                end: item.end,
                week: item.week,
                room: item.room,
                seat: item.seat,
                note: item.note,
                teacher: item.teacher,
                status: status,
                deferredByGrade: deferredByGrade,
                deferredManual: deferredManual
            )

            switch status {
            case .inProgress, .upcoming:
                upcoming.append(entry)
            case .deferred:
                deferred.append(entry)
            case .finished:
                finished.append(entry)
            }
        }

        upcoming.sort { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.title < rhs.title
        }
        deferred.sort { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start > rhs.start }
            return lhs.title < rhs.title
        }
        finished.sort { lhs, rhs in
            if lhs.end != rhs.end { return lhs.end > rhs.end }
            return lhs.title < rhs.title
        }

        return ExamScheduleState(upcoming: upcoming, deferred: deferred, finished: finished)
    }

    /// Compares exam-relevant records between two live snapshots so unrelated todo/event/course edits
    /// do not invalidate cached exam schedules.
    public static func hasExamRelevantChange(from prev: AppSnapshot, to next: AppSnapshot) -> Bool {
        if prev.semesters != next.semesters || prev.exceptions != next.exceptions {
            return true
        }
        if prev.courses.filter(\.isExam) != next.courses.filter(\.isExam) {
            return true
        }
        if prev.events.filter(\.isExam) != next.events.filter(\.isExam) {
            return true
        }
        return prev.tasks.filter(\.isExam) != next.tasks.filter(\.isExam)
    }

    /// 返回包含未删除考试课程的学期列表（当前学期优先，其余按开学日期倒序）。
    public static func semestersWithExams(snapshot: AppSnapshot) -> [Semester] {
        let examSemesterIds = Set(
            snapshot.courses
                .filter { $0.deletedAt == nil && $0.isExam }
                .map(\.semesterId)
        )
        guard !examSemesterIds.isEmpty else { return [] }
        return snapshot.semesters
            .filter { $0.deletedAt == nil && !$0.isReference && examSemesterIds.contains($0.id) }
            .sorted { lhs, rhs in
                if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
                if lhs.week1Monday != rhs.week1Monday { return lhs.week1Monday > rhs.week1Monday }
                return lhs.name > rhs.name
            }
    }

    /// 计算从 `now` 所在自然日到考试开始自然日的剩余天数（当天返回 0，明天返回 1）。
    public static func daysUntil(now: LocalDateTime, start: LocalDateTime) -> Int {
        now.date.daysUntil(start.date)
    }

    private static func activeDeferredGradeCourseNames(_ grades: [JxfwGrade]) -> Set<String> {
        guard !grades.isEmpty else { return [] }
        let superseded = JxfwParse.supersededGradeKeys(grades)
        var out: Set<String> = []
        for g in grades {
            if superseded.contains(g.filterKey) { continue }
            if JxfwParse.isDeferredGrade(g) {
                let norm = JxfwSyncMapper.normalizeCourseNameForExam(g.name)
                if !norm.isEmpty { out.insert(norm) }
            }
        }
        return out
    }

    /// Stage 1: 从快照中展开考试课程、扫描考试日程与考试待办，并预计算课程名称归一化与后续场次标记。
    public static func collectRaw(
        snapshot: AppSnapshot,
        semesterId: String? = nil,
        fallbackBadge: String = "考试"
    ) -> [RawExam] {
        var out: [RawExam] = []
        let semesters = snapshot.semesters.filter {
            $0.deletedAt == nil && (semesterId == nil ? !$0.isReference : $0.id == semesterId)
        }
        let activeCourses = snapshot.courses.filter { $0.deletedAt == nil }
        let activeExceptions = snapshot.exceptions.filter { $0.deletedAt == nil }

        for sem in semesters {
            let semExamCourses = activeCourses.filter { $0.semesterId == sem.id && $0.isExam }
            guard !semExamCourses.isEmpty else { continue }
            let cal = SemesterCalendar(semester: sem)
            let allWeeks = semExamCourses.flatMap(\.weeks)
            let minWeek = min(allWeeks.min() ?? 1, 1)
            let maxWeek = max(allWeeks.max() ?? sem.totalWeeks, sem.totalWeeks)
            let from = cal.weekStart(minWeek)
            let to = cal.weekEnd(maxWeek)
            let occs =
                CourseExpander
                .occurrences(semester: sem, courses: semExamCourses, exceptions: activeExceptions, from: from, to: to)
                .filter { $0.course.isExam }
            for occ in occs {
                let c = occ.course
                let display = JxfwSyncMapper.splitExamDisplay(c.name, fallbackBadge: fallbackBadge)
                let scheduledDeferred = isDeferredSittingText(
                    rawTitle: c.name, note: c.note, badgeShort: display.badgeShort)
                out.append(
                    RawExam(
                        key: "course:\(c.id):\(occ.originalWeek)",
                        sourceKind: .course,
                        sourceId: c.id,
                        semesterId: sem.id,
                        rawTitle: c.name,
                        normalizedCourseName: JxfwSyncMapper.normalizeCourseNameForExam(c.name),
                        title: display.title,
                        badge: display.badgeShort,
                        isScheduledDeferredSitting: scheduledDeferred,
                        start: occ.start,
                        end: occ.end,
                        week: occ.week,
                        room: occ.room.trimmingCharacters(in: .whitespacesAndNewlines),
                        seat: JxfwSyncMapper.extractExamSeat(from: c.note),
                        note: c.note.trimmingCharacters(in: .whitespacesAndNewlines),
                        teacher: c.teacher.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                )
            }
        }

        let semRange: (LocalDate, LocalDate)? = {
            guard semesterId != nil, let sem = semesters.first else { return nil }
            let cal = SemesterCalendar(semester: sem)
            return (cal.weekStart(1), cal.weekEnd(sem.totalWeeks))
        }()

        for e in snapshot.events {
            if e.deletedAt != nil || e.kind != .EXAM { continue }
            if let (rangeStart, rangeEnd) = semRange {
                let d = e.start.date
                if d < rangeStart || d > rangeEnd { continue }
            }
            let display = JxfwSyncMapper.splitExamDisplay(e.title, fallbackBadge: fallbackBadge)
            out.append(
                RawExam(
                    key: "event:\(e.id)",
                    sourceKind: .event,
                    sourceId: e.id,
                    semesterId: semesterId,
                    rawTitle: e.title,
                    normalizedCourseName: JxfwSyncMapper.normalizeCourseNameForExam(e.title),
                    title: display.title,
                    badge: display.badgeShort,
                    isScheduledDeferredSitting: isDeferredSittingText(
                        rawTitle: e.title, note: e.note, badgeShort: display.badgeShort),
                    start: e.start,
                    end: e.end,
                    week: nil,
                    room: e.location.trimmingCharacters(in: .whitespacesAndNewlines),
                    seat: JxfwSyncMapper.extractExamSeat(from: e.note),
                    note: e.note.trimmingCharacters(in: .whitespacesAndNewlines),
                    teacher: ""
                )
            )
        }

        for t in snapshot.tasks {
            if t.deletedAt != nil || !t.isExam || t.dropped { continue }
            let start: LocalDateTime
            let end: LocalDateTime
            if let blockStart = t.blockStart {
                start = blockStart
                let mins = max(1, t.blockMinutes ?? 120)
                end = blockStart.addingMinutes(mins)
            } else if let due = t.due {
                start = due
                end = t.dueHasTime ? due.addingMinutes(120) : due.date.atTime(LocalTime(hour: 23, minute: 59))
            } else if let startDate = t.startDate {
                start = startDate.atTime(LocalTime(hour: 0, minute: 0))
                end = startDate.atTime(LocalTime(hour: 23, minute: 59))
            } else {
                continue
            }
            if let (rangeStart, rangeEnd) = semRange {
                let d = start.date
                if d < rangeStart || d > rangeEnd { continue }
            }
            let display = JxfwSyncMapper.splitExamDisplay(t.title, fallbackBadge: fallbackBadge)
            out.append(
                RawExam(
                    key: "task:\(t.id)",
                    sourceKind: .task,
                    sourceId: t.id,
                    semesterId: semesterId,
                    rawTitle: t.title,
                    normalizedCourseName: JxfwSyncMapper.normalizeCourseNameForExam(t.title),
                    title: display.title,
                    badge: display.badgeShort,
                    isScheduledDeferredSitting: isDeferredSittingText(
                        rawTitle: t.title, note: t.note, badgeShort: display.badgeShort),
                    start: start,
                    end: end,
                    week: nil,
                    room: (t.extra["location"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    seat: JxfwSyncMapper.extractExamSeat(from: t.note),
                    note: t.note.trimmingCharacters(in: .whitespacesAndNewlines),
                    teacher: ""
                )
            )
        }

        guard !out.isEmpty else { return [] }

        var latestStartByCourse: [String: LocalDateTime] = [:]
        for item in out where !item.normalizedCourseName.isEmpty {
            if let prev = latestStartByCourse[item.normalizedCourseName] {
                if item.start > prev {
                    latestStartByCourse[item.normalizedCourseName] = item.start
                }
            } else {
                latestStartByCourse[item.normalizedCourseName] = item.start
            }
        }

        for index in out.indices {
            let norm = out[index].normalizedCourseName
            if !norm.isEmpty, let latest = latestStartByCourse[norm] {
                out[index].hasLaterExam = latest > out[index].start
            }
        }

        return out
    }

    private static func isDeferredSittingText(rawTitle: String, note: String, badgeShort: String) -> Bool {
        badgeShort == "缓考" || rawTitle.contains("缓考") || note.contains("缓考")
    }
}

// MARK: - JxfwGradeCheck

/// 考后自动查成绩的纯本地门控与新成绩 Diff 工具（不含网络与平台依赖）。
///
/// 规则：
/// - 逐门科目比对，而非简单比较成绩总数与考试总数（无考试考查课/实验课也会出分）。
/// - 仅关注已结束且满足 `delayDays <= 已过天数 <= maxAgeDays` 的非缓考考试科目；
///   若本地缓存中同学期尚无对应有效成绩，则纳入待出分列表。
/// - 首次无基线缓存时静默建基线，不触发新成绩通知。
public enum JxfwGradeCheck: Sendable {
    public static let defaultDelayDays: Int = 7
    public static let defaultMaxAgeDays: Int = 90
    public static let baseFailureBackoffMillis: Int64 = 15 * 60 * 1000
    public static let maxFailureBackoffMillis: Int64 = 6 * 60 * 60 * 1000

    /// Whether a `JxfwErrorKind` should trigger exponential failure backoff rather than full-interval suppression.
    public static func isRetryableFailureKind(_ kind: JxfwErrorKind) -> Bool {
        switch kind {
        case .network, .protocolError, .other:
            return true
        case .captcha, .sms, .blocked, .credentials, .session, .unsupported:
            return false
        }
    }

    /// Computes bounded exponential backoff duration (15m -> 30m -> 1h -> 2h -> 4h -> 6h cap) in milliseconds.
    public static func failureBackoffMillis(consecutiveFailures: Int) -> Int64 {
        guard consecutiveFailures > 0 else { return 0 }
        let shift = min(consecutiveFailures - 1, 20)
        let scaled = baseFailureBackoffMillis.multipliedReportingOverflow(by: Int64(1) << shift)
        if scaled.overflow {
            return maxFailureBackoffMillis
        }
        return min(scaled.partialValue, maxFailureBackoffMillis)
    }

    /// Computes the epoch millisecond timestamp until which automatic grade checks should wait after a failure.
    public static func nextFailureRetryAtMillis(nowMillis: Int64, consecutiveFailures: Int) -> Int64 {
        nowMillis + failureBackoffMillis(consecutiveFailures: consecutiveFailures)
    }

    /// Returns `true` when an automatic grade check should be throttled due to an active failure backoff window.
    public static func isInFailureBackoff(
        nowMillis: Int64,
        retryAfterMillis: Int64?,
        force: Bool = false
    ) -> Bool {
        guard !force, let retryAfterMillis, retryAfterMillis > 0 else { return false }
        return nowMillis < retryAfterMillis
    }

    private static let jxfwExamPrefixes = ["jxfw-exam/", "jxfw-course-exam/"]

    private struct TermCourseKey: Hashable {
        let term: String
        let normalizedName: String
    }

    /// 从考试条目的 `sourceId` 提取教务学期代码；无教务前缀时按结束日期推导。
    public static func extractExamTerm(_ exam: ExamEntry) -> String {
        for prefix in jxfwExamPrefixes where exam.sourceId.hasPrefix(prefix) {
            let remainder = exam.sourceId.dropFirst(prefix.count)
            let segment =
                remainder.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(
                    String.init) ?? ""
            if segment.count == 6 && segment.allSatisfy(\.isASCII) && segment.allSatisfy(\.isNumber) {
                return segment
            }
        }
        return JxfwParse.currentTerm(today: exam.end.date)
    }

    /// 成绩条目是否已有有效分数（排除缓考、空分及未解锁的 `unevaluated` 占位行）。
    public static func isEffectiveGrade(_ grade: JxfwGrade) -> Bool {
        if JxfwParse.isDeferredGrade(grade) { return false }
        let hasScore = !grade.score.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasScore || grade.gpa != nil
    }

    /// 找出已结束至少 `delayDays` 天（且不超过 `maxAgeDays` 天）但本地缓存中同学期尚未出有效成绩的考试科目。
    ///
    /// 返回非空列表时才允许触发后台查分；空列表表示无需网络查询。
    public static func pendingExamsForGradeCheck(
        snapshot: AppSnapshot,
        now: LocalDateTime,
        grades: [JxfwGrade],
        manualDeferredKeys: Set<String> = [],
        dismissedAutoDeferredKeys: Set<String> = [],
        delayDays: Int = defaultDelayDays,
        maxAgeDays: Int = defaultMaxAgeDays
    ) -> [ExamEntry] {
        let finished = ExamSchedule.build(
            snapshot: snapshot,
            now: now,
            grades: grades,
            manualDeferredKeys: manualDeferredKeys,
            dismissedAutoDeferredKeys: dismissedAutoDeferredKeys
        ).finished
        return pendingExamsForGradeCheck(
            finishedExams: finished,
            now: now,
            grades: grades,
            delayDays: delayDays,
            maxAgeDays: maxAgeDays
        )
    }

    /// 复用已构建的 `finishedExams` 列表筛选待出分考试科目，避免重复调用 `ExamSchedule.build`。
    public static func pendingExamsForGradeCheck(
        finishedExams: [ExamEntry],
        now: LocalDateTime,
        grades: [JxfwGrade],
        delayDays: Int = defaultDelayDays,
        maxAgeDays: Int = defaultMaxAgeDays
    ) -> [ExamEntry] {
        guard !finishedExams.isEmpty else { return [] }

        let latestAllowedEnd = now.addingDays(-delayDays)
        let earliestAllowedEnd = now.addingDays(-maxAgeDays)
        let effectiveGradesByTerm = Dictionary(
            grouping: grades.filter(isEffectiveGrade),
            by: { $0.term.trimmingCharacters(in: .whitespacesAndNewlines) }
        )

        var seenKeys: Set<TermCourseKey> = []
        var pending: [ExamEntry] = []
        for exam in finishedExams {
            if exam.end > latestAllowedEnd || exam.end < earliestAllowedEnd { continue }
            let term = extractExamTerm(exam)
            let rawNorm = JxfwSyncMapper.normalizeCourseNameForExam(exam.rawTitle)
            let normName = rawNorm.isEmpty ? exam.title.trimmingCharacters(in: .whitespacesAndNewlines) : rawNorm
            guard seenKeys.insert(TermCourseKey(term: term, normalizedName: normName)).inserted else { continue }

            let termGrades = effectiveGradesByTerm[term] ?? []
            let hasGrade = termGrades.contains { g in
                JxfwSyncMapper.isSameCourseForExam(exam.rawTitle, g.name)
                    || JxfwSyncMapper.isSameCourseForExam(exam.title, g.name)
            }
            if !hasGrade {
                pending.append(exam)
            }
        }
        return pending
    }

    /// 比对查分前后成绩列表，找出新出分的有效成绩条目。
    ///
    /// - `hadBaseline` 为 false（首次从未拉过成绩）时返回空列表，仅建基线不发通知。
    /// - 识别新增有效成绩，以及原先为空分/未评教占位、本次变为有有效分数的条目。
    public static func diffNewlyReleasedGrades(
        before: [JxfwGrade],
        after: [JxfwGrade],
        hadBaseline: Bool
    ) -> [JxfwGrade] {
        guard hadBaseline, !after.isEmpty else { return [] }
        let beforeEffectiveKeys = Set(before.filter(isEffectiveGrade).map(\.filterKey))
        var seen: Set<String> = []
        return after.filter { g in
            isEffectiveGrade(g) && !beforeEffectiveKeys.contains(g.filterKey) && seen.insert(g.filterKey).inserted
        }
    }
}
