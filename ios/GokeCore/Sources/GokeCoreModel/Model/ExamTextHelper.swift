import Foundation

/// Lightweight exam remark/seat/name matching helpers shared by `CourseExpander`,
/// `JxfwSyncMapper`, and `GokeWidgetExtension` without pulling in JXFW networking/parsing.
public enum ExamTextHelper {
    private static var examRemarkIncludeRegex: Regex<Substring> {
        /考试|测验|小测|机考|机试|笔试|口试|补考|重考|缓考|随堂考|结课考|实验考|(?:期中|期末|随堂|结课)(?:测试|考核)|实验考核|\b(?:midterm|final\s+exam|quiz)\b/
            .ignoresCase()
    }
    private static var examRemarkExcludeRegex: Regex<Substring> {
        /复习|答疑|辅导|讲评|讲解|动员|不考|免考|无考|取消/
    }
    private static var examNamePrefixRegex: Regex<Substring> {
        /^(?:(?:期中|期末|随堂|结课|实验|上机)?(?:考试|测验|小测|考核)|(?:期中|期末|随堂|结课)测试|补考|重考|缓考|机考|机试)\s*[:：·\-—]\s*/
    }
    private static var examNameSuffixRegex: Regex<Substring> {
        /\s*[:：·\-—]?\s*(?:(?:期中|期末|随堂|结课|实验|上机)?(?:考试|测验|小测|考核)|(?:期中|期末|随堂|结课)测试|补考|重考|缓考|机考|机试)$/
    }
    private static var examSeatRegex: Regex<(Substring, Substring)> {
        /座位号\s*([^\s·,，;；]+)/
    }

    /// Normalizes a course/exam name by stripping exam prefixes/suffixes, brackets, and whitespace.
    public static func normalizeCourseNameForExam(_ raw: String) -> String {
        var s =
            raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        var prev = ""
        while s != prev && !s.isEmpty {
            prev = s
            s = s.replacing(examNamePrefixRegex, with: "")
            s = s.replacing(examNameSuffixRegex, with: "")
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s.lowercased()
    }

    public static func isSameCourseForExam(_ examName: String, _ courseName: String) -> Bool {
        let a = normalizeCourseNameForExam(examName)
        let b = normalizeCourseNameForExam(courseName)
        return !a.isEmpty && a == b
    }

    /// Returns true if a course remark represents an exam/quiz arrangement while filtering out
    /// review/Q&A/cancellation notices and software testing topics.
    public static func isExamRemark(_ remark: String) -> Bool {
        let text = remark.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        guard text.firstMatch(of: examRemarkIncludeRegex) != nil else { return false }
        return text.firstMatch(of: examRemarkExcludeRegex) == nil
    }

    public static func extractExamSeat(from note: String) -> String? {
        guard let match = note.firstMatch(of: examSeatRegex) else {
            return nil
        }
        let trimmed = String(match.output.1).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
