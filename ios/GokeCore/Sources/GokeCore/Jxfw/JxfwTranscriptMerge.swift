import Foundation

// MARK: - 门户成绩单合并纯逻辑（matches `adapters/jxfw/InfoPlusTranscriptParse.kt` 的 merge / carryOverHidden）

private extension String {
    /// 与 Kotlin `String.trim()` 口径一致的空白裁剪。
    var transcriptTrimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Kotlin `ifBlank { fallback }`。
    func transcriptIfBlank(_ fallback: String) -> String {
        transcriptTrimmed.isEmpty ? fallback : self
    }
}

public extension JxfwParse {
    /// 把门户成绩单行合并进已有成绩列表：命中（同学期 + 课程编号相同或课程名相同）则更新，否则追加。
    ///
    /// - 以「学期 + 课程编号」匹配（两边编号都非空时比编号，否则比课程名），只与 `existing` 原始行匹配；
    /// - 命中：保留 existing 的 `studyMode` / `status` / `category` / `examType`（existing 为空则用 transcript 的），
    ///   用 transcript 覆盖 `score` / `gpa` / `credit`（transcript 为空/null 时保留 existing 的），`unevaluated` 置为 false；
    /// - 未命中：把 transcript 那行追加到末尾（保持 transcript 内部顺序）；
    /// - existing 里没被覆盖的行原样保留，顺序不变。
    static func mergeTranscript(_ transcript: [JxfwGrade], into existing: [JxfwGrade]) -> [JxfwGrade] {
        if transcript.isEmpty { return existing }
        var merged = existing
        var appended: [JxfwGrade] = []
        for row in transcript {
            guard let index = existing.firstIndex(where: { transcriptMatches($0, row) }) else {
                appended.append(row)
                continue
            }
            let old = merged[index]
            var updated = old
            let rowScore = row.score.transcriptTrimmed
            updated.score = rowScore.isEmpty ? old.score : rowScore
            updated.gpa = row.gpa ?? old.gpa
            updated.credit = row.credit ?? old.credit
            updated.category = old.category.transcriptIfBlank(row.category)
            updated.studyMode = old.studyMode.transcriptIfBlank(row.studyMode)
            updated.status = old.status.transcriptIfBlank(row.status)
            updated.examType = old.examType.transcriptIfBlank(row.examType)
            updated.unevaluated = false
            updated.breakdown = old.breakdown ?? row.breakdown
            merged[index] = updated
        }
        return merged + appended
    }

    /// 刷新成绩时保留成绩单补齐的成绩与已有分项明细：
    ///
    /// - 对 `fresh` 里 `unevaluated == true` 的行：若 `existing` 对应行有分数/绩点，补齐 `score` / `gpa` / `credit` 并清 `unevaluated`；
    /// - 对所有行：若 `fresh` 无 `breakdown` 而 `existing` 有 `breakdown`，保留已有 `breakdown` 不丢失；
    /// - 教务自己给出分数的行，其 `score` / `gpa` / `credit` 一律以教务为准。
    static func carryOverHidden(fresh: [JxfwGrade], existing: [JxfwGrade]) -> [JxfwGrade] {
        if existing.isEmpty { return fresh }
        return fresh.map { row in
            guard let old = existing.first(where: { transcriptMatches($0, row) }) else { return row }
            var updated = row
            var changed = false
            if updated.breakdown == nil, let oldBreakdown = old.breakdown {
                updated.breakdown = oldBreakdown
                changed = true
            }
            if row.unevaluated, !old.score.transcriptTrimmed.isEmpty || old.gpa != nil {
                let rowScore = row.score.transcriptTrimmed
                updated.score = rowScore.isEmpty ? old.score : rowScore
                updated.gpa = row.gpa ?? old.gpa
                updated.credit = row.credit ?? old.credit
                updated.unevaluated = false
                changed = true
            }
            return changed ? updated : row
        }
    }

    /// 将查卷成绩明细合并进直查成绩列表：免教评解锁 + 分项构成附加，不新增多余行。
    ///
    /// - 关联键：优先按 `(term, code, examType)` 匹配；未命中且 `(term, code)` 在查卷结果中唯一时回退 `(term, code)`；
    ///   若 `code` 为空则优先按 `(term, name, examType)`、再回退唯一 `(term, name)`。
    /// - 免教评解锁：仅当主行 `unevaluated == true && score` 为空且查卷行 `score` 非空时，填充 `score`、`deriveGpaFromScore` 并清 `unevaluated`。
    /// - 五级制防覆盖：若主行 `score` 已有值（如 `"优秀"`），绝不用查卷行数字分覆盖 `score` 或 `gpa`。
    /// - 分项附加：匹配到的行只要查卷侧 `breakdown.hasContent == true`，即附加 `breakdown`。
    static func mergeReviewGrades(_ reviewRows: [JxfwGradeReviewItem], into grades: [JxfwGrade]) -> [JxfwGrade] {
        if reviewRows.isEmpty || grades.isEmpty { return grades }

        var mainTermCodeCounts: [String: Int] = [:]
        var mainTermNameCounts: [String: Int] = [:]
        for grade in grades {
            let term = grade.term.transcriptTrimmed
            let code = grade.code.transcriptTrimmed
            let name = grade.name.transcriptTrimmed
            if !code.isEmpty {
                mainTermCodeCounts["\(term)|\(code)", default: 0] += 1
            } else if !name.isEmpty {
                mainTermNameCounts["\(term)|\(name)", default: 0] += 1
            }
        }

        var byTermCodeExam: [String: JxfwGradeReviewItem] = [:]
        var byTermCode: [String: [JxfwGradeReviewItem]] = [:]
        var byTermNameExam: [String: JxfwGradeReviewItem] = [:]
        var byTermName: [String: [JxfwGradeReviewItem]] = [:]

        for item in reviewRows {
            let term = item.term.transcriptTrimmed
            let code = item.code.transcriptTrimmed
            let name = item.name.transcriptTrimmed
            let exam = item.examType.transcriptTrimmed

            if !code.isEmpty {
                if !exam.isEmpty {
                    let key = "\(term)|\(code)|\(exam)"
                    if byTermCodeExam[key] == nil { byTermCodeExam[key] = item }
                }
                byTermCode["\(term)|\(code)", default: []].append(item)
            }
            if !name.isEmpty {
                if !exam.isEmpty {
                    let key = "\(term)|\(name)|\(exam)"
                    if byTermNameExam[key] == nil { byTermNameExam[key] = item }
                }
                byTermName["\(term)|\(name)", default: []].append(item)
            }
        }

        return grades.map { grade in
            let term = grade.term.transcriptTrimmed
            let code = grade.code.transcriptTrimmed
            let name = grade.name.transcriptTrimmed
            let exam = grade.examType.transcriptTrimmed

            let matched: JxfwGradeReviewItem? = {
                if !code.isEmpty {
                    if !exam.isEmpty, let exact = byTermCodeExam["\(term)|\(code)|\(exam)"] {
                        return exact
                    }
                    let termCodeKey = "\(term)|\(code)"
                    if mainTermCodeCounts[termCodeKey] == 1,
                        let bucket = byTermCode[termCodeKey],
                        bucket.count == 1
                    {
                        return bucket[0]
                    }
                    return nil
                }
                if !name.isEmpty {
                    if !exam.isEmpty, let exact = byTermNameExam["\(term)|\(name)|\(exam)"] {
                        return exact
                    }
                    let termNameKey = "\(term)|\(name)"
                    if mainTermNameCounts[termNameKey] == 1,
                        let bucket = byTermName[termNameKey],
                        bucket.count == 1
                    {
                        return bucket[0]
                    }
                }
                return nil
            }()

            guard let review = matched else { return grade }

            var updated = grade
            let currentScore = grade.score.transcriptTrimmed
            let reviewScore = review.score.transcriptTrimmed

            // 免教评解锁：仅当主行未评教且无总评成绩时补齐，避免覆盖已有五级制文案或已评教成绩。
            if grade.unevaluated, currentScore.isEmpty, !reviewScore.isEmpty {
                updated.score = reviewScore
                updated.gpa = grade.gpa ?? deriveGpaFromScore(reviewScore)
                updated.unevaluated = false
            }

            if let breakdown = review.breakdown, breakdown.hasContent {
                updated.breakdown = breakdown
            }

            return updated
        }
    }

    /// 学期 + 课程编号（两边编号都非空）否则课程名。
    private static func transcriptMatches(_ a: JxfwGrade, _ b: JxfwGrade) -> Bool {
        if a.term.transcriptTrimmed != b.term.transcriptTrimmed { return false }
        let codeA = a.code.transcriptTrimmed
        let codeB = b.code.transcriptTrimmed
        if !codeA.isEmpty, !codeB.isEmpty { return codeA == codeB }
        return a.name.transcriptTrimmed == b.name.transcriptTrimmed
    }
}
