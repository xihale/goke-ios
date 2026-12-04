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
            merged[index] = updated
        }
        return merged + appended
    }

    /// 刷新成绩时保留成绩单补齐的成绩：只处理 fresh 里 unevaluated == true 的行，
    /// 命中 existing 中有分数/绩点的行则补 score/gpa/credit 并清 unevaluated；
    /// 教务自己给分的行一律以教务为准；缓存无可用分数则保持未评教。
    ///
    /// - 只处理 `fresh` 里 `unevaluated == true` 的行：教务自己给出分数的行一律以教务为准；
    /// - `existing` 里没有对应行、或对应行本身也没有分数时保持原样（仍显示未评教）；
    /// - 命中时只补 `score` / `gpa` / `credit`，其余字段（课程性质、修读方式等）保留教务的。
    static func carryOverHidden(fresh: [JxfwGrade], existing: [JxfwGrade]) -> [JxfwGrade] {
        if existing.isEmpty { return fresh }
        return fresh.map { row in
            guard row.unevaluated else { return row }
            guard let old = existing.first(where: { transcriptMatches($0, row) }) else { return row }
            if old.score.transcriptTrimmed.isEmpty, old.gpa == nil { return row }
            var updated = row
            let rowScore = row.score.transcriptTrimmed
            updated.score = rowScore.isEmpty ? old.score : rowScore
            updated.gpa = row.gpa ?? old.gpa
            updated.credit = row.credit ?? old.credit
            updated.unevaluated = false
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
