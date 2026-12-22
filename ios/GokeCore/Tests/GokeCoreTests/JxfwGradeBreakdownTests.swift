import Foundation
import GokeCore
import GokeCoreModel
import Testing

@Suite("JxfwGradeBreakdown & Review Merge")
struct JxfwGradeBreakdownTests {
    // MARK: - deriveGpaFromScore

    @Test("deriveGpaFromScore 与广工 5.0 绩点实测公式完全一致")
    func deriveGpaFromScoreNumericAndFiveLevel() {
        #expect(JxfwParse.deriveGpaFromScore("100") == 5.0)
        #expect(JxfwParse.deriveGpaFromScore("96") == 4.6)
        #expect(JxfwParse.deriveGpaFromScore("95") == 4.5)
        #expect(JxfwParse.deriveGpaFromScore("91") == 4.1)
        #expect(JxfwParse.deriveGpaFromScore("80") == 3.0)
        #expect(JxfwParse.deriveGpaFromScore("76") == 2.6)
        #expect(JxfwParse.deriveGpaFromScore("72") == 2.2)
        #expect(JxfwParse.deriveGpaFromScore("69") == 1.9)
        #expect(JxfwParse.deriveGpaFromScore("65") == 1.5)
        #expect(JxfwParse.deriveGpaFromScore("60") == 1.0)
        #expect(JxfwParse.deriveGpaFromScore("59.9") == 0.0)
        #expect(JxfwParse.deriveGpaFromScore("0") == 0.0)
        #expect(JxfwParse.deriveGpaFromScore("105") == 5.0)
        #expect(JxfwParse.deriveGpaFromScore(" 82.345 ") == 3.23)

        // 文本五级制兜底
        #expect(JxfwParse.deriveGpaFromScore("优秀") == 4.5)
        #expect(JxfwParse.deriveGpaFromScore("良好") == 3.5)
        #expect(JxfwParse.deriveGpaFromScore("中等") == 2.5)
        #expect(JxfwParse.deriveGpaFromScore("及格") == 1.5)
        #expect(JxfwParse.deriveGpaFromScore("不及格") == 0.0)

        // 无效文本
        #expect(JxfwParse.deriveGpaFromScore("") == nil)
        #expect(JxfwParse.deriveGpaFromScore("   ") == nil)
        #expect(JxfwParse.deriveGpaFromScore("缓考") == nil)
        #expect(JxfwParse.deriveGpaFromScore("缺考") == nil)
    }

    // MARK: - activeComponents

    @Test("activeComponents 正确过滤空分项并保留真实 0 分与小数分")
    func activeComponentsFiltersAndPreservesRealZero() {
        let breakdown = JxfwGradeBreakdown(
            usualScore: "0",
            usualWeight: "10",
            labScore: "67.96",
            labWeight: "20",
            midtermScore: "",
            midtermWeight: "0",
            finalScore: "74.5",
            finalWeight: "70",
            recordedAt: "2026-11-30 19:46:32",
            recordedBy: "某教师"
        )
        let active = breakdown.activeComponents
        #expect(active.count == 3)
        #expect(active[0] == JxfwGradeBreakdown.Component(label: "平时", score: "0", weight: "10"))
        #expect(active[1] == JxfwGradeBreakdown.Component(label: "实验", score: "67.96", weight: "20"))
        #expect(active[2] == JxfwGradeBreakdown.Component(label: "期末", score: "74.5", weight: "70"))
        #expect(breakdown.hasMetadata == true)
        #expect(breakdown.hasContent == true)

        let emptyBreakdown = JxfwGradeBreakdown(
            usualScore: "",
            usualWeight: "0",
            labScore: nil,
            labWeight: "",
            midtermScore: " ",
            midtermWeight: "0.0",
            finalScore: nil,
            finalWeight: nil,
            recordedAt: "",
            recordedBy: nil
        )
        #expect(emptyBreakdown.activeComponents.isEmpty)
        #expect(emptyBreakdown.hasMetadata == false)
        #expect(emptyBreakdown.hasContent == false)
    }

    // MARK: - Codable 兼容

    @Test("旧版 JxfwGrade JSON（无 breakdown/unevaluated 键）无缝解码且新版往返无损")
    func legacyJsonDecodesWithoutBreakdown() throws {
        let legacyJSON = """
            {
              "term": "202601",
              "code": "TMP5799",
              "name": "西方哲学导论",
              "credit": 1.5,
              "score": "91",
              "gpa": 4.1,
              "category": "公共选修课",
              "studyMode": "选修",
              "examType": "正常考试",
              "status": ""
            }
            """
        let decoded = try MintJSON.makeDecoder().decode(JxfwGrade.self, from: Data(legacyJSON.utf8))
        #expect(decoded.name == "西方哲学导论")
        #expect(decoded.unevaluated == false)
        #expect(decoded.breakdown == nil)

        var withBreakdown = decoded
        withBreakdown.breakdown = JxfwGradeBreakdown(
            usualScore: "90",
            usualWeight: "30",
            finalScore: "92",
            finalWeight: "70",
            recordedAt: "2026-11-30 19:46:32",
            recordedBy: "某教师"
        )
        let encoded = try MintJSON.makeEncoder().encode(withBreakdown)
        let roundTripped = try MintJSON.makeDecoder().decode(JxfwGrade.self, from: encoded)
        #expect(roundTripped == withBreakdown)
    }

    // MARK: - mergeReviewGrades

    @Test("mergeReviewGrades 解锁 wpj=1、防覆盖五级制、附加分项并支持主键回退")
    func mergeReviewGradesUnlocksAndProtectsFiveLevel() {
        let grades: [JxfwGrade] = [
            // 1. 未评教行：无 score/gpa，需解锁 + 推导 GPA + 附加分项
            JxfwGrade(
                term: "202601",
                code: "TMP5799",
                name: "西方哲学导论",
                credit: 1.5,
                score: "",
                gpa: nil,
                category: "公共选修课",
                studyMode: "选修",
                examType: "正常考试",
                unevaluated: true
            ),
            // 2. 五级制已评教行：绝不能被查卷数字分 "95" 覆盖 "优秀"
            JxfwGrade(
                term: "202502",
                code: "TMP2001",
                name: "程序设计课程设计",
                credit: 2.0,
                score: "优秀",
                gpa: 4.5,
                category: "设计(论文)",
                studyMode: "必修",
                examType: "正常考试",
                unevaluated: false
            ),
            // 3. 同一门课存在正常考试与补考，需按 examType 精确区分
            JxfwGrade(
                term: "202501",
                code: "TMP1001",
                name: "高等数学(1)",
                credit: 5.0,
                score: "52",
                gpa: 0.0,
                examType: "正常考试"
            ),
            JxfwGrade(
                term: "202501",
                code: "TMP1001",
                name: "高等数学(1)",
                credit: 5.0,
                score: "76",
                gpa: 2.6,
                examType: "补考"
            ),
            // 4. code 为空时回退 (term, name)
            JxfwGrade(
                term: "202502",
                code: "",
                name: "无编号选修课",
                credit: 1.0,
                score: "",
                gpa: nil,
                unevaluated: true
            ),
        ]

        let reviewRows: [JxfwGradeReviewItem] = [
            JxfwGradeReviewItem(
                term: "202601",
                code: "TMP5799",
                name: "西方哲学导论",
                examType: "正常考试",
                score: "91",
                breakdown: JxfwGradeBreakdown(
                    usualScore: "90",
                    usualWeight: "10",
                    labScore: "93",
                    labWeight: "20",
                    finalScore: "90",
                    finalWeight: "70",
                    recordedAt: "2026-11-30 19:46:32",
                    recordedBy: "某教师"
                )
            ),
            JxfwGradeReviewItem(
                term: "202502",
                code: "TMP2001",
                name: "程序设计课程设计",
                examType: "正常考试",
                score: "95",
                breakdown: JxfwGradeBreakdown(
                    usualScore: "95",
                    usualWeight: "40",
                    finalScore: "95",
                    finalWeight: "60"
                )
            ),
            JxfwGradeReviewItem(
                term: "202501",
                code: "TMP1001",
                name: "高等数学(1)",
                examType: "正常考试",
                score: "52",
                breakdown: JxfwGradeBreakdown(usualScore: "60", usualWeight: "30", finalScore: "48", finalWeight: "70")
            ),
            JxfwGradeReviewItem(
                term: "202501",
                code: "TMP1001",
                name: "高等数学(1)",
                examType: "补考",
                score: "76",
                breakdown: JxfwGradeBreakdown(finalScore: "76", finalWeight: "100")
            ),
            JxfwGradeReviewItem(
                term: "202502",
                code: "",
                name: "无编号选修课",
                examType: "正常考试",
                score: "88",
                breakdown: JxfwGradeBreakdown(usualScore: "88", usualWeight: "100")
            ),
        ]

        let merged = JxfwParse.mergeReviewGrades(reviewRows, into: grades)
        #expect(merged.count == 5)

        // 1. wpj=1 解锁成功
        #expect(merged[0].unevaluated == false)
        #expect(merged[0].score == "91")
        #expect(merged[0].gpa == 4.1)
        #expect(merged[0].breakdown?.usualScore == "90")
        #expect(merged[0].breakdown?.recordedBy == "某教师")

        // 2. 五级制未被覆盖，且附加分项
        #expect(merged[1].score == "优秀")
        #expect(merged[1].gpa == 4.5)
        #expect(merged[1].breakdown?.finalWeight == "60")

        // 3. 正常考试与补考精确区分
        #expect(merged[2].breakdown?.finalScore == "48")
        #expect(merged[3].breakdown?.finalScore == "76")

        // 4. 空 code 回退 (term, name) 解锁成功
        #expect(merged[4].unevaluated == false)
        #expect(merged[4].score == "88")
        #expect(merged[4].gpa == 3.8)
    }

    @Test("主列表存在同课程正常考与补考两行而查卷仅返回一行时，不误匹配到另一行")
    func mergeReviewGradesRequiresMainListUniquenessOnFallback() {
        let grades: [JxfwGrade] = [
            JxfwGrade(
                term: "202501",
                code: "TMP1001",
                name: "高等数学(1)",
                credit: 5.0,
                score: "52",
                gpa: 0.0,
                examType: "正常考试"
            ),
            JxfwGrade(
                term: "202501",
                code: "TMP1001",
                name: "高等数学(1)",
                credit: 5.0,
                score: "",
                gpa: nil,
                examType: "补考",
                unevaluated: true
            ),
            // 空 code 场景：主列表同 (term, name) 有两行
            JxfwGrade(
                term: "202502",
                code: "",
                name: "实验课",
                credit: 1.0,
                score: "55",
                gpa: 0.0,
                examType: "正常考试"
            ),
            JxfwGrade(
                term: "202502",
                code: "",
                name: "实验课",
                credit: 1.0,
                score: "",
                gpa: nil,
                examType: "补考",
                unevaluated: true
            ),
        ]

        // 查卷仅返回「正常考试」一行（在查卷侧唯一，但在主列表不唯一）
        let reviewRows: [JxfwGradeReviewItem] = [
            JxfwGradeReviewItem(
                term: "202501",
                code: "TMP1001",
                name: "高等数学(1)",
                examType: "正常考试",
                score: "52",
                breakdown: JxfwGradeBreakdown(finalScore: "48", finalWeight: "70")
            ),
            JxfwGradeReviewItem(
                term: "202502",
                code: "",
                name: "实验课",
                examType: "正常考试",
                score: "55",
                breakdown: JxfwGradeBreakdown(finalScore: "55", finalWeight: "100")
            ),
        ]

        let merged = JxfwParse.mergeReviewGrades(reviewRows, into: grades)
        // 正常考试行精确命中 (term, code, examType) / (term, name, examType)
        #expect(merged[0].breakdown?.finalScore == "48")
        #expect(merged[2].breakdown?.finalScore == "55")
        // 补考行绝不能回退误匹配到正常考试行
        #expect(merged[1].breakdown == nil)
        #expect(merged[1].unevaluated == true)
        #expect(merged[1].score == "")
        #expect(merged[3].breakdown == nil)
        #expect(merged[3].unevaluated == true)
        #expect(merged[3].score == "")
    }

    // MARK: - carryOverHidden & mergeTranscript 保留 breakdown

    @Test("carryOverHidden 与 mergeTranscript 均保留已有 breakdown 不丢失")
    func carryOverAndTranscriptMergePreserveBreakdown() {
        let breakdown = JxfwGradeBreakdown(
            usualScore: "90",
            usualWeight: "30",
            finalScore: "92",
            finalWeight: "70"
        )
        let existing = [
            JxfwGrade(
                term: "202601",
                code: "TMP5799",
                name: "西方哲学导论",
                credit: 1.5,
                score: "91",
                gpa: 4.1,
                unevaluated: false,
                breakdown: breakdown
            ),
            JxfwGrade(
                term: "202502",
                code: "TMP1002",
                name: "数据结构",
                credit: 4.0,
                score: "89",
                gpa: 3.9,
                unevaluated: false,
                breakdown: breakdown
            ),
        ]

        // 模拟查卷接口临时失败导致 fresh 侧 breakdown == nil
        let fresh = [
            JxfwGrade(
                term: "202601",
                code: "TMP5799",
                name: "西方哲学导论",
                credit: 1.5,
                score: "",
                gpa: nil,
                unevaluated: true,
                breakdown: nil
            ),
            JxfwGrade(
                term: "202502",
                code: "TMP1002",
                name: "数据结构",
                credit: 4.0,
                score: "89",
                gpa: 3.9,
                unevaluated: false,
                breakdown: nil
            ),
        ]

        let carried = JxfwParse.carryOverHidden(fresh: fresh, existing: existing)
        #expect(carried[0].unevaluated == false)
        #expect(carried[0].score == "91")
        #expect(carried[0].gpa == 4.1)
        #expect(carried[0].breakdown == breakdown)
        #expect(carried[1].breakdown == breakdown)

        let transcript = [
            JxfwGrade(
                term: "202601",
                code: "TMP5799",
                name: "西方哲学导论",
                credit: 1.5,
                score: "91",
                gpa: 4.1
            )
        ]
        let merged = JxfwParse.mergeTranscript(transcript, into: existing)
        #expect(merged[0].breakdown == breakdown)
    }
}
