import Foundation

/// Distinguishes same-day morning digest from next-day evening preview.
public enum DigestKind: String, Sendable, Hashable {
    case morning
    case evening

    public var title: String {
        switch self {
        case .morning: "今日安排"
        case .evening: "明日预告"
        }
    }
}

/// Aggregated schedule summary for a single target date used by morning and evening digests.
public struct DigestSummary: Sendable, Hashable {
    public let courseCount: Int
    public let taskCount: Int
    public let firstCourseStartTime: String?
    public let firstCourseName: String?
    public let firstCourseRoom: String?

    public var isEmpty: Bool {
        courseCount == 0 && taskCount == 0
    }

    public init(
        courseCount: Int,
        taskCount: Int,
        firstCourseStartTime: String? = nil,
        firstCourseName: String? = nil,
        firstCourseRoom: String? = nil
    ) {
        self.courseCount = courseCount
        self.taskCount = taskCount
        self.firstCourseStartTime = firstCourseStartTime
        self.firstCourseName = firstCourseName
        self.firstCourseRoom = firstCourseRoom
    }
}

/// Concrete per-date non-repeating digest entry planned inside the rolling horizon.
public struct RollingDigestEntry: Sendable, Hashable {
    public let kind: DigestKind
    public let fireDate: LocalDate
    public let targetDate: LocalDate
    public let fireAt: LocalDateTime
    public let title: String
    public let body: String
    public let deepLink: String

    public init(
        kind: DigestKind,
        fireDate: LocalDate,
        targetDate: LocalDate,
        fireAt: LocalDateTime,
        title: String,
        body: String,
        deepLink: String
    ) {
        self.kind = kind
        self.fireDate = fireDate
        self.targetDate = targetDate
        self.fireAt = fireAt
        self.title = title
        self.body = body
        self.deepLink = deepLink
    }
}

/// Pure, deterministic planner and formatter for rolling multi-day morning digests and evening next-day previews.
public enum DigestPlanner {
    public static let sampleEveningPreviewBody = "明天 3 节课 · 首节 08:00 高等数学 @ 教3-201 · 2 项待办"

    public static func formatTime(hour: Int, minute: Int) -> String {
        let clampedHour = min(max(hour, 0), 23)
        let clampedMinute = min(max(minute, 0), 59)
        let h = clampedHour < 10 ? "0\(clampedHour)" : "\(clampedHour)"
        let m = clampedMinute < 10 ? "0\(clampedMinute)" : "\(clampedMinute)"
        return "\(h):\(m)"
    }

    public static func summarize(items: [AgendaItem]) -> DigestSummary {
        var courses: [CourseOccurrence] = []
        var undoneTaskIds: Set<String> = []
        for item in items {
            switch item {
            case .course(let occ):
                courses.append(occ)
            case .task(let task, _, _) where !task.done:
                undoneTaskIds.insert(task.id)
            case .block(let task, _, _) where !task.done:
                undoneTaskIds.insert(task.id)
            default:
                break
            }
        }
        let firstCourse = courses.min { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            if lhs.startPeriod != rhs.startPeriod { return lhs.startPeriod < rhs.startPeriod }
            return lhs.course.name < rhs.course.name
        }
        let trimmedRoom = firstCourse?.room.trimmingCharacters(in: .whitespacesAndNewlines)
        return DigestSummary(
            courseCount: courses.count,
            taskCount: undoneTaskIds.count,
            firstCourseStartTime: firstCourse.map { formatTime(hour: $0.start.hour, minute: $0.start.minute) },
            firstCourseName: firstCourse?.course.name.trimmingCharacters(in: .whitespacesAndNewlines),
            firstCourseRoom: (trimmedRoom?.isEmpty == false) ? trimmedRoom : nil
        )
    }

    public static func formatBody(summary: DigestSummary, kind: DigestKind) -> String? {
        guard !summary.isEmpty else { return nil }
        let dayPrefix = kind == .evening ? "明天" : "今天"
        guard
            summary.courseCount > 0,
            let startTime = summary.firstCourseStartTime,
            let courseName = summary.firstCourseName,
            !courseName.isEmpty
        else {
            return "\(dayPrefix) \(summary.courseCount) 节课 · \(summary.taskCount) 项待办"
        }
        if let room = summary.firstCourseRoom, !room.isEmpty {
            let firstClass = "首节 \(startTime) \(courseName) @ \(room)"
            return "\(dayPrefix) \(summary.courseCount) 节课 · \(firstClass) · \(summary.taskCount) 项待办"
        }
        return "\(dayPrefix) \(summary.courseCount) 节课 · 首节 \(startTime) \(courseName) · \(summary.taskCount) 项待办"
    }

    public static func formatBody(items: [AgendaItem], kind: DigestKind) -> String? {
        formatBody(summary: summarize(items: items), kind: kind)
    }

    /// Computes per-date non-repeating morning and evening digest entries across `[now.date, now.date + horizonDays]`.
    /// Each evening preview on date D is computed from the expanded agenda for date D+1.
    public static func planRollingDigests(
        snapshot: AppSnapshot,
        settings: AppSettings,
        now: LocalDateTime,
        horizonDays: Int = 7
    ) -> [RollingDigestEntry] {
        guard settings.dailyDigest || settings.eveningDigest else { return [] }
        let live = snapshot.live()
        let startDate = now.date
        let clampedHorizon = max(0, horizonDays)
        let endDate = startDate.addingDays(clampedHorizon)
        let horizonCutoff = endDate.atTime(.endOfDay)
        let agendaEndDate = settings.eveningDigest ? endDate.addingDays(1) : endDate
        let agendaByDate = AgendaEngine.range(
            snapshot: live,
            from: startDate,
            to: agendaEndDate,
            defaultBlockMinutes: settings.defaultBlockMinutes,
            includeDoneTasks: false
        )

        var entries: [RollingDigestEntry] = []
        for offset in 0...clampedHorizon {
            let date = startDate.addingDays(offset)

            if settings.dailyDigest {
                let fireAt = date.atTime(hour: settings.digestHour, minute: settings.digestMinute)
                if fireAt > now && fireAt <= horizonCutoff,
                    let body = formatBody(items: agendaByDate[date] ?? [], kind: .morning)
                {
                    entries.append(
                        RollingDigestEntry(
                            kind: .morning,
                            fireDate: date,
                            targetDate: date,
                            fireAt: fireAt,
                            title: DigestKind.morning.title,
                            body: body,
                            deepLink: "goke://today"
                        )
                    )
                }
            }

            if settings.eveningDigest {
                let fireAt = date.atTime(hour: settings.eveningDigestHour, minute: settings.eveningDigestMinute)
                let nextDate = date.addingDays(1)
                if fireAt > now && fireAt <= horizonCutoff,
                    let body = formatBody(items: agendaByDate[nextDate] ?? [], kind: .evening)
                {
                    entries.append(
                        RollingDigestEntry(
                            kind: .evening,
                            fireDate: date,
                            targetDate: nextDate,
                            fireAt: fireAt,
                            title: DigestKind.evening.title,
                            body: body,
                            deepLink: "goke://calendar?date=\(nextDate.description)"
                        )
                    )
                }
            }
        }
        return entries
    }

    /// Selects up to `maxSlots` items using three priority tiers:
    /// 1. High-priority (exams & time-sensitive alerts)
    /// 2. Ordinary course/event/task reminders
    /// 3. Rolling daily/evening digests
    public static func prioritizeCandidates<T>(
        _ sortedCandidates: [T],
        maxSlots: Int,
        isHighPriority: (T) -> Bool,
        isDigest: (T) -> Bool
    ) -> [T] {
        let budget = max(0, maxSlots)
        guard sortedCandidates.count > budget else { return sortedCandidates }
        let high = sortedCandidates.filter(isHighPriority)
        let ordinary = sortedCandidates.filter { !isHighPriority($0) && !isDigest($0) }
        let digests = sortedCandidates.filter { !isHighPriority($0) && isDigest($0) }

        let takenHigh = Array(high.prefix(budget))
        let remAfterHigh = max(0, budget - takenHigh.count)
        let takenOrdinary = Array(ordinary.prefix(remAfterHigh))
        let remAfterOrdinary = max(0, remAfterHigh - takenOrdinary.count)
        let takenDigests = Array(digests.prefix(remAfterOrdinary))
        return takenHigh + takenOrdinary + takenDigests
    }
}
