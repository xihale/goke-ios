import Foundation
import GokeCoreModel

// MARK: - Study Plan (培养方案)

// MARK: - Study Plan Model

/// Current-major study plan (培养方案): plan code + the course codes it contains.
public struct JxfwStudyPlan: Sendable, Hashable, Codable {
    /// 培养方案代码（jxjhdm）。
    public var id: String
    /// 方案内课程编号（kcbh，与成绩行 code 同一套编号）。
    public var courseCodes: [String]

    public init(id: String = "", courseCodes: [String] = []) {
        self.id = id
        self.courseCodes = courseCodes
    }
}

// MARK: - Official Transcript Counting Rules (mirrors `JxfwParse` in Kotlin)

public extension JxfwParse {
    /// 官方成绩单口径：公共选修课即使不在培养方案内也会计入。
    static let electiveCategory = "公共选修课"

    /// 培养方案拉取失败后的重试冷却（天）。
    static let planRetryCooldownDays = 7

    /// 官方成绩单口径下「计入汇总」的课程 `JxfwGrade.filterKey` 集合。
    ///
    /// 教务官方成绩单只统计当前专业培养方案内的课程，外加跨专业通用的公共选修课；
    /// 未通过 / 0 分 / 未出分的行没有绩点，自然不计入；同一门课重修或跨学期修读多次时，
    /// 官方只取绩点最高的那一次（并列时取学期较新的一次），因此这里返回的是「被计入的那一行」。
    ///
    /// 旧口径（按学籍异动 + 转专业前学期 + 课程性质推断）已实测会误判 3 门，故整体废弃。
    static func countedGradeKeys(planCourseCodes: [String], grades: [JxfwGrade]) -> Set<String> {
        let planCodes = Set(planCourseCodes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        let candidates = grades.filter { g in
            let code = g.code.trimmingCharacters(in: .whitespacesAndNewlines)
            let inPlan = !code.isEmpty && planCodes.contains(code)
            let isElective = g.category.trimmingCharacters(in: .whitespacesAndNewlines) == electiveCategory
            return (inPlan || isElective) && (g.gpa ?? 0.0) > 0.0
        }
        guard !candidates.isEmpty else { return [] }

        // 按课程编号分组（编号为空时退回课程名称），每组只留绩点最高、并列时学期较新的一行。
        var bestByCourse: [String: JxfwGrade] = [:]
        for g in candidates {
            let trimmedCode = g.code.trimmingCharacters(in: .whitespacesAndNewlines)
            let courseKey =
                trimmedCode.isEmpty
                ? g.name.trimmingCharacters(in: .whitespacesAndNewlines)
                : trimmedCode
            if let current = bestByCourse[courseKey] {
                if isPreferredGrade(g, over: current) { bestByCourse[courseKey] = g }
            } else {
                bestByCourse[courseKey] = g
            }
        }

        let best = Set(bestByCourse.values.map(\.filterKey))
        // 调用方按原始成绩顺序过滤，集合本身无需保序。
        return Set(grades.filter { best.contains($0.filterKey) }.map(\.filterKey))
    }

    /// 「转专业前」课程的 `JxfwGrade.filterKey` 集合：不在当前专业培养方案内、且不是公共选修课的课程。
    ///
    /// 当前专业方案里没有、又不是跨专业通用的公共选修课，只可能是转专业（或大类分专业）之前在原专业修的。
    /// 判定只看方案命中与课程类别，不依赖学籍异动记录；方案为空（抓不到）时返回空集，调用方不分组。
    static func preTransferGradeKeys(planCourseCodes: [String], grades: [JxfwGrade]) -> Set<String> {
        guard !planCourseCodes.isEmpty else { return [] }
        let planCodes = Set(planCourseCodes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        return Set(
            grades.filter { g in
                let code = g.code.trimmingCharacters(in: .whitespacesAndNewlines)
                let inPlan = !code.isEmpty && planCodes.contains(code)
                let isElective = g.category.trimmingCharacters(in: .whitespacesAndNewlines) == electiveCategory
                return !inPlan && !isElective
            }.map(\.filterKey)
        )
    }

    /// 是否需要（重新）拉取培养方案课程明细。
    ///
    /// 静默、克制：平时不动，只在方案可能变了（转专业 / 大类分专业）或一年一次的新学年培养方案更新时拉。
    /// 判断顺序：
    /// 1. `currentPlanId` 为空 → false（无法判定，保持缓存）；
    /// 2. 距上次尝试不足 `planRetryCooldownDays` 天 → false（失败后不重试风暴）；
    /// 3. `cachedPlanId` 与 `currentPlanId` 不同 → true（方案变了，要立刻重拉）；
    /// 4. `lastFetchedAt` 为 nil（从未成功）→ true；
    /// 5. 今天早于当年 9 月 15 日 → false；
    /// 6. 否则仅当 `lastFetchedAt` 早于当年 9 月 1 日才 true（一年一次）。
    static func shouldFetchPlan(
        cachedPlanId: String,
        currentPlanId: String,
        lastFetchedAt: LocalDate?,
        lastAttemptAt: LocalDate?,
        today: LocalDate
    ) -> Bool {
        if currentPlanId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if let lastAttemptAt, today < lastAttemptAt.addingDays(planRetryCooldownDays) { return false }
        if cachedPlanId != currentPlanId { return true }
        guard let lastFetchedAt else { return true }
        if today < LocalDate(year: today.year, month: 9, day: 15) { return false }
        return lastFetchedAt < LocalDate(year: today.year, month: 9, day: 1)
    }

    /// Strict `>` on (gpa, term): ties on both keep the earlier row, matching Kotlin's `maxWith`.
    private static func isPreferredGrade(_ lhs: JxfwGrade, over rhs: JxfwGrade) -> Bool {
        let lhsGpa = lhs.gpa ?? 0.0
        let rhsGpa = rhs.gpa ?? 0.0
        if lhsGpa != rhsGpa { return lhsGpa > rhsGpa }
        return lhs.term > rhs.term
    }
}
