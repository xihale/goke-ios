import Foundation
import Testing
@testable import GokeCore

// MARK: - Helpers

private func makeEvalItem(
    courseName: String = "Program Design",
    minScoreForReason: Int? = nil,
    maxScoreForReason: Int? = nil,
    evaluated: Bool = false
) -> EvalItem {
    EvalItem(
        pdm: "PDM1",
        wjdm: "WJDM1",
        term: "202601",
        targetType: "teacher",
        evalType: "student",
        targetId: "T1",
        targetCode: "TC1",
        teacherName: "张三",
        coursePlatformId: "KCPT1",
        courseName: courseName,
        linkCode: "LINK1",
        linkName: "理论课",
        scheduleType: "normal",
        requireImpression: true,
        minScoreForReason: minScoreForReason,
        maxScoreForReason: maxScoreForReason,
        impressionRatio: "98",
        impressionLabel: "总体印象",
        hasComment: true,
        commentLabel: "评语",
        questionnaireType: "A",
        surveyIndicator: "I1",
        evaluatedCount: 0,
        evaluated: evaluated
    )
}

private func makeOption(_ id: String, questionId: String, order: Int, ratio: Int) -> EvalOption {
    EvalOption(id: id, questionId: questionId, order: order, label: "选项\(order)", ratio: ratio)
}

private func makeForm() -> EvalForm {
    let q1 = EvalQuestion(
        id: "q1",
        number: "1",
        title: "教学态度",
        type: "radio",
        weight: 3.0,
        options: [
            makeOption("q1o1", questionId: "q1", order: 1, ratio: 100),
            makeOption("q1o2", questionId: "q1", order: 2, ratio: 80),
            makeOption("q1o3", questionId: "q1", order: 3, ratio: 60),
        ]
    )
    let q2 = EvalQuestion(
        id: "q2",
        number: "2",
        title: "作业负担",
        type: "radio",
        weight: 0.35,
        options: [
            makeOption("q2o1", questionId: "q2", order: 1, ratio: 100),
            makeOption("q2o2", questionId: "q2", order: 2, ratio: 50),
        ]
    )
    return EvalForm(item: makeEvalItem(), questions: [q1, q2])
}

// MARK: - JxfwGrade Codable 兼容

@Suite("JxfwGrade unevaluated Codable compatibility")
struct JxfwGradeCodableTests {
    @Test("旧缓存 JSON（无 unevaluated 键）仍可解码")
    func decodesLegacyJsonWithoutUnevaluated() throws {
        let legacy = """
            {"term":"202501","code":"TMP0801","name":"Program Design","credit":3,"score":"82","gpa":3.2,        "category":"必修","studyMode":"初修","examType":"正常考试","status":"正常"}
            """
        let grade = try MintJSON.makeDecoder().decode(JxfwGrade.self, from: Data(legacy.utf8))
        #expect(grade.term == "202501")
        #expect(grade.name == "Program Design")
        #expect(grade.credit == 3.0)
        #expect(grade.gpa == 3.2)
        #expect(grade.unevaluated == false)
    }

    @Test("旧缓存 JSON 数组（整份成绩缓存）仍可解码")
    func decodesLegacyGradeArray() throws {
        let legacy = """
            [{"term":"202501","name":"A"},{"term":"202502","name":"B"}]
            """
        let grades = try MintJSON.makeDecoder().decode([JxfwGrade].self, from: Data(legacy.utf8))
        #expect(grades.count == 2)
        #expect(grades.allSatisfy { !$0.unevaluated })
    }

    @Test("带 unevaluated 的新 JSON 往返正常")
    func roundTripsUnevaluatedFlag() throws {
        let grade = JxfwGrade(
            term: "202601",
            code: "TMP5799",
            name: "西方哲学导论",
            credit: 1.5,
            unevaluated: true
        )
        let data = try MintJSON.makeEncoder().encode([grade])
        let decoded = try MintJSON.makeDecoder().decode([JxfwGrade].self, from: data)
        #expect(decoded == [grade])
        #expect(decoded[0].unevaluated == true)

        let text = try MintJSON.encodeToString(grade)
        #expect(text.contains("unevaluated"))
    }
}

// MARK: - 滑块验证码模型

@Suite("JxfwSliderChallenge models")
struct JxfwSliderChallengeTests {
    @Test("默认画布尺寸与官方脚本一致")
    func defaultsMatchOfficialCanvas() {
        let challenge = JxfwSliderChallenge(background: Data([1, 2]), piece: Data([3]))
        #expect(challenge.canvasLength == 280)
        #expect(challenge.canvasHeight == 155)

        let track = JxfwSliderTrack(dx: 12, dy: -1, dt: 16)
        #expect(track.dx == 12)
        #expect(track.dy == -1)
        #expect(track.dt == 16)
    }
}

// MARK: - EvalLogic

@Suite("EvalLogic pure logic")
struct EvalLogicTests {
    @Test("questionScore 与 Kotlin BigDecimal HALF_UP 两位小数一致")
    func questionScoreRounding() {
        #expect(EvalLogic.questionScore(weight: 3.0, ratio: 100) == Decimal(string: "3.00"))
        #expect(EvalLogic.questionScore(weight: 12.5, ratio: 80) == Decimal(string: "10.00"))
        // 0.35 的二进制表示略小于 0.35，必须按最短十进制表示计算：0.175 -> HALF_UP -> 0.18
        #expect(EvalLogic.questionScore(weight: 0.35, ratio: 50) == Decimal(string: "0.18"))
        #expect(EvalLogic.questionScore(weight: 1.25, ratio: 10) == Decimal(string: "0.13"))
        #expect(EvalLogic.questionScore(weight: 3.0, ratio: 60) == Decimal(string: "1.80"))
    }

    @Test("computeScore 汇总已选题得分并保留两位小数")
    func computeScoreSumsSelectedOptions() {
        let form = makeForm()
        #expect(EvalLogic.computeScore(form: form, selectedOptionIds: [:]) == 0.0)
        #expect(EvalLogic.computeScore(form: form, selectedOptionIds: ["q1": "q1o1"]) == 3.0)
        #expect(
            EvalLogic.computeScore(form: form, selectedOptionIds: ["q1": "q1o1", "q2": "q2o2"]) == 3.18
        )
        // 未知题目 / 未知选项不计入
        #expect(
            EvalLogic.computeScore(form: form, selectedOptionIds: ["q1": "q1o2", "q9": "x", "q2": "nope"]) == 2.4
        )
    }

    @Test("pickOption 同距优先较高 ratio，再优先较大 order")
    func pickOptionTieBreaks() {
        let tie = [
            makeOption("a", questionId: "q", order: 1, ratio: 80),
            makeOption("b", questionId: "q", order: 2, ratio: 100),
        ]
        #expect(EvalLogic.pickOption(options: tie, targetRatio: 90)?.id == "b")

        let sameRatio = [
            makeOption("a", questionId: "q", order: 1, ratio: 80),
            makeOption("b", questionId: "q", order: 2, ratio: 80),
        ]
        #expect(EvalLogic.pickOption(options: sameRatio, targetRatio: 80)?.id == "b")

        let nearest = [
            makeOption("a", questionId: "q", order: 1, ratio: 60),
            makeOption("b", questionId: "q", order: 2, ratio: 100),
        ]
        #expect(EvalLogic.pickOption(options: nearest, targetRatio: 80)?.id == "b")
        #expect(EvalLogic.pickOption(options: nearest, targetRatio: 55)?.id == "a")
        #expect(EvalLogic.pickOption(options: [], targetRatio: 100) == nil)
    }

    @Test("buildPresetAnswers 按档位目标比例选题并跳过无选项题目")
    func buildPresetAnswers() {
        let form = makeForm()
        #expect(EvalLogic.buildPresetAnswers(form: form, preset: .EXCELLENT) == ["q1": "q1o1", "q2": "q2o1"])
        #expect(EvalLogic.buildPresetAnswers(form: form, preset: .AVERAGE) == ["q1": "q1o3", "q2": "q2o2"])

        let emptyQuestion = EvalQuestion(
            id: "q3",
            number: "3",
            title: "开放题",
            type: "text",
            weight: 1.0,
            options: []
        )
        let formWithEmpty = EvalForm(item: form.item, questions: form.questions + [emptyQuestion])
        let answers = EvalLogic.buildPresetAnswers(form: formWithEmpty, preset: .GOOD)
        #expect(answers["q3"] == nil)
        #expect(answers.count == 2)

        #expect(EvalPreset.EXCELLENT.targetRatio == 100)
        #expect(EvalPreset.EXCELLENT.impressionDefault == 98)
        #expect(EvalPreset.GOOD.targetRatio == 80)
        #expect(EvalPreset.GOOD.impressionDefault == 85)
        #expect(EvalPreset.AVERAGE.targetRatio == 60)
        #expect(EvalPreset.AVERAGE.impressionDefault == 70)
    }

    @Test("isComplete 要求非空问卷且全部题目已选")
    func isCompleteRules() {
        let form = makeForm()
        #expect(EvalLogic.isComplete(form: form, selectedOptionIds: [:]) == false)
        #expect(EvalLogic.isComplete(form: form, selectedOptionIds: ["q1": "q1o1"]) == false)
        #expect(
            EvalLogic.isComplete(form: form, selectedOptionIds: ["q1": "q1o1", "q2": "q2o1"]) == true
        )
        let emptyForm = EvalForm(item: form.item, questions: [])
        #expect(EvalLogic.isComplete(form: emptyForm, selectedOptionIds: [:]) == false)
    }

    @Test("requiresScoreReason 需要同时配置最低/最高阈值且总分低于最低阈值")
    func requiresScoreReasonRules() {
        let both = makeEvalItem(minScoreForReason: 80, maxScoreForReason: 100)
        #expect(EvalLogic.requiresScoreReason(item: both, score: 79.99) == true)
        #expect(EvalLogic.requiresScoreReason(item: both, score: 80.0) == false)
        #expect(EvalLogic.requiresScoreReason(item: both, score: 95.0) == false)

        let minOnly = makeEvalItem(minScoreForReason: 80, maxScoreForReason: nil)
        #expect(EvalLogic.requiresScoreReason(item: minOnly, score: 10.0) == false)

        let maxOnly = makeEvalItem(minScoreForReason: nil, maxScoreForReason: 100)
        #expect(EvalLogic.requiresScoreReason(item: maxOnly, score: 10.0) == false)
    }
}

// MARK: - 成绩单合并

@Suite("JxfwParse transcript merge")
struct JxfwTranscriptMergeTests {
    @Test("春季学期行合并进已有同学期而不是追加成新学期")
    func mergeMatchesExistingSpringTerm() {
        let existing = [
            JxfwGrade(
                term: "202502",
                code: "TMP0801",
                name: "Program Design",
                credit: 3.0,
                category: "必修",
                studyMode: "初修",
                unevaluated: true
            )
        ]
        // 门户标签「2026春季」= 2025-2026 学年第二学期 -> 202502（适配器已归一化）
        let transcript = [
            JxfwGrade(
                term: "202502",
                code: "TMP0801",
                name: "Program Design",
                credit: 3.0,
                score: "82",
                gpa: 3.2,
                category: "专业基础课",
                examType: "正常考试"
            )
        ]

        let merged = JxfwParse.mergeTranscript(transcript, into: existing)
        #expect(merged.count == 1)
        #expect(merged[0].term == "202502")
        #expect(merged[0].score == "82")
        #expect(merged[0].gpa == 3.2)
        #expect(merged[0].category == "必修")
        #expect(merged[0].studyMode == "初修")
        #expect(merged[0].examType == "正常考试")
        #expect(merged[0].unevaluated == false)
    }

    @Test("未命中行追加到末尾，未被覆盖的行原样保留")
    func mergeAppendsUnmatchedRows() {
        let kept = JxfwGrade(
            term: "202501",
            code: "TMP0915",
            name: "Career Planning",
            credit: 1.0,
            score: "85",
            gpa: 3.5,
            category: "限选",
            studyMode: "初修",
            status: "正常"
        )
        let extra = JxfwGrade(
            term: "202602",
            code: "TMP9999",
            name: "New Course",
            credit: 2.0,
            score: "90",
            gpa: 4.0,
            category: "选修",
            examType: "正常考试"
        )

        let merged = JxfwParse.mergeTranscript([extra], into: [kept])
        #expect(merged == [kept, extra])
        #expect(JxfwParse.mergeTranscript([], into: [kept]) == [kept])
    }

    @Test("成绩单为空值时保留缓存，编号缺失时按课程名匹配")
    func mergeKeepsExistingValuesAndFallsBackToNameMatch() {
        let existing = [
            JxfwGrade(
                term: "202501",
                code: "",
                name: "形势与政策",
                credit: 0.5,
                score: "合格",
                category: "必修",
                studyMode: "初修"
            )
        ]
        let transcript = [
            JxfwGrade(
                term: "202501",
                code: "TMP0001",
                name: "形势与政策",
                score: "",
                category: "公共选修课",
                examType: "正常考试"
            )
        ]

        let merged = JxfwParse.mergeTranscript(transcript, into: existing)
        #expect(merged.count == 1)
        #expect(merged[0].score == "合格")
        #expect(merged[0].credit == 0.5)
        #expect(merged[0].gpa == nil)
        #expect(merged[0].category == "必修")
        #expect(merged[0].studyMode == "初修")
        #expect(merged[0].examType == "正常考试")
        #expect(merged[0].unevaluated == false)
    }

    @Test("隐藏行沿用缓存分数")
    func carryOverHiddenFillsFromCache() {
        let fresh = [
            JxfwGrade(
                term: "202601",
                code: "TMP5799",
                name: "西方哲学导论",
                credit: 1.5,
                category: "公共选修课",
                studyMode: "选修",
                examType: "正常考试",
                unevaluated: true
            )
        ]
        let existing = [
            JxfwGrade(
                term: "202601",
                code: "TMP5799",
                name: "西方哲学导论",
                credit: 1.5,
                score: "91",
                gpa: 4.1,
                category: "公共选修课",
                studyMode: "选修",
                examType: "正常考试"
            )
        ]

        let merged = JxfwParse.carryOverHidden(fresh: fresh, existing: existing)
        #expect(merged.count == 1)
        #expect(merged[0].score == "91")
        #expect(merged[0].gpa == 4.1)
        #expect(merged[0].credit == 1.5)
        #expect(merged[0].unevaluated == false)
    }

    @Test("教务已给分行不被覆盖，缓存无可用分数保持未评教")
    func carryOverHiddenKeepsFreshScoresAndUntouchedRows() {
        let fresh = [
            // 教务已给分：即使缓存里有别的分数也以教务为准
            JxfwGrade(
                term: "202502",
                code: "TMP0801",
                name: "Program Design",
                credit: 3.0,
                score: "88",
                gpa: 3.8,
                unevaluated: false
            ),
            // 教务隐藏但缓存里没有分数：保持未评教
            JxfwGrade(
                term: "202601",
                code: "TMP5799",
                name: "西方哲学导论",
                credit: 1.5,
                unevaluated: true
            ),
            // 教务隐藏且缓存里根本没有这一行：保持未评教
            JxfwGrade(
                term: "202601",
                code: "TMP9999",
                name: "New Course",
                credit: 2.0,
                unevaluated: true
            ),
        ]
        let existing = [
            JxfwGrade(
                term: "202502",
                code: "TMP0801",
                name: "Program Design",
                credit: 3.0,
                score: "70",
                gpa: 2.0
            ),
            JxfwGrade(
                term: "202601",
                code: "TMP5799",
                name: "西方哲学导论",
                credit: 1.5,
                unevaluated: true
            ),
        ]

        let merged = JxfwParse.carryOverHidden(fresh: fresh, existing: existing)
        #expect(merged.count == 3)
        #expect(merged[0].score == "88")
        #expect(merged[0].gpa == 3.8)
        #expect(merged[0].unevaluated == false)
        #expect(merged[1].unevaluated == true)
        #expect(merged[1].score == "")
        #expect(merged[2].unevaluated == true)

        #expect(JxfwParse.carryOverHidden(fresh: fresh, existing: []) == fresh)
    }
}

// MARK: - 开源降级桩

@Suite("UnavailableJxfwAdapterClient new methods")
struct UnavailableJxfwNewMethodTests {
    @Test("7 个新增方法全部抛 unsupported")
    func newMethodsThrowUnsupported() async {
        let client = UnavailableJxfwAdapterClient()
        let item = makeEvalItem()
        let form = makeForm()
        let submission = EvalSubmission(item: item, selectedOptionIds: [:])

        await expectUnsupported { _ = try await client.fetchGradesViaTranscript(username: "u", password: "p") }
        await expectUnsupported { _ = try await client.prepareLoginCaptcha(username: "u") }
        await expectUnsupported {
            _ = try await client.verifyLoginCaptcha(
                canvasLength: 280,
                moveLength: 100,
                tracks: [JxfwSliderTrack(dx: 10, dy: 0, dt: 16)]
            )
        }
        await expectUnsupported { _ = try await client.loadEvaluations() }
        await expectUnsupported { _ = try await client.loadEvaluationForm(item: item) }
        await expectUnsupported { try await client.submitEvaluation(form: form, submission: submission) }
        await expectUnsupported { _ = try await client.submitAllEvaluations(preset: .EXCELLENT, comment: "") }
        // 默认参数版本
        await expectUnsupported { _ = try await client.submitAllEvaluations(preset: .GOOD) }
    }

    private func expectUnsupported(_ body: () async throws -> Void) async {
        do {
            try await body()
            Issue.record("expected unsupported error")
        } catch let error as JxfwError {
            #expect(error.kind == .unsupported)
            #expect(error.message == CampusAdapterErrorMessages.unsupported)
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }
}
