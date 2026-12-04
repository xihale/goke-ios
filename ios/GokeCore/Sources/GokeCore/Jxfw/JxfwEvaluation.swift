import Foundation

// MARK: - 教务评教模型与纯逻辑（matches `core/jxfw/JxfwEvaluation.kt`）

/// 单条待评/已评教师课程记录（对应 `xswjxx!getTeaDataList.action` 行）。
public struct EvalItem: Sendable, Hashable {
    public var pdm: String
    public var wjdm: String
    public var term: String
    public var targetType: String
    public var evalType: String
    public var targetId: String
    public var targetCode: String
    public var teacherName: String
    public var coursePlatformId: String
    public var courseName: String
    public var linkCode: String
    public var linkName: String
    public var scheduleType: String
    public var requireImpression: Bool
    public var minScoreForReason: Int?
    public var maxScoreForReason: Int?
    public var impressionRatio: String
    public var impressionLabel: String
    public var hasComment: Bool
    public var commentLabel: String
    public var questionnaireType: String
    public var surveyIndicator: String
    public var evaluatedCount: Int
    public var evaluated: Bool

    public init(
        pdm: String,
        wjdm: String,
        term: String,
        targetType: String,
        evalType: String,
        targetId: String,
        targetCode: String,
        teacherName: String,
        coursePlatformId: String,
        courseName: String,
        linkCode: String,
        linkName: String,
        scheduleType: String,
        requireImpression: Bool,
        minScoreForReason: Int? = nil,
        maxScoreForReason: Int? = nil,
        impressionRatio: String,
        impressionLabel: String,
        hasComment: Bool,
        commentLabel: String,
        questionnaireType: String,
        surveyIndicator: String,
        evaluatedCount: Int,
        evaluated: Bool
    ) {
        self.pdm = pdm
        self.wjdm = wjdm
        self.term = term
        self.targetType = targetType
        self.evalType = evalType
        self.targetId = targetId
        self.targetCode = targetCode
        self.teacherName = teacherName
        self.coursePlatformId = coursePlatformId
        self.courseName = courseName
        self.linkCode = linkCode
        self.linkName = linkName
        self.scheduleType = scheduleType
        self.requireImpression = requireImpression
        self.minScoreForReason = minScoreForReason
        self.maxScoreForReason = maxScoreForReason
        self.impressionRatio = impressionRatio
        self.impressionLabel = impressionLabel
        self.hasComment = hasComment
        self.commentLabel = commentLabel
        self.questionnaireType = questionnaireType
        self.surveyIndicator = surveyIndicator
        self.evaluatedCount = evaluatedCount
        self.evaluated = evaluated
    }
}

/// 单个问卷选项（对应 `wtxm`）。
public struct EvalOption: Sendable, Hashable {
    public var id: String
    public var questionId: String
    public var order: Int
    public var label: String
    public var ratio: Int

    public init(id: String, questionId: String, order: Int, label: String, ratio: Int) {
        self.id = id
        self.questionId = questionId
        self.order = order
        self.label = label
        self.ratio = ratio
    }
}

/// 单个问卷问题（对应 `wt`）。
public struct EvalQuestion: Sendable, Hashable {
    public var id: String
    public var number: String
    public var title: String
    public var type: String
    public var weight: Double
    public var options: [EvalOption]

    public init(
        id: String,
        number: String,
        title: String,
        type: String,
        weight: Double,
        options: [EvalOption]
    ) {
        self.id = id
        self.number = number
        self.title = title
        self.type = type
        self.weight = weight
        self.options = options
    }
}

/// 已加载的单门课程评教问卷。
public struct EvalForm: Sendable, Hashable {
    public var item: EvalItem
    public var questions: [EvalQuestion]

    public init(item: EvalItem, questions: [EvalQuestion]) {
        self.item = item
        self.questions = questions
    }
}

/// 一键评教档位预设（按选项序 / 分值比例选取）。
public enum EvalPreset: Sendable, Hashable, CaseIterable {
    case EXCELLENT
    case GOOD
    case AVERAGE

    /// 该档位目标分值比例（百分比）。
    public var targetRatio: Int {
        switch self {
        case .EXCELLENT: return 100
        case .GOOD: return 80
        case .AVERAGE: return 60
        }
    }

    /// 该档位默认总体印象分。
    public var impressionDefault: Int {
        switch self {
        case .EXCELLENT: return 98
        case .GOOD: return 85
        case .AVERAGE: return 70
        }
    }
}

/// 单门课程评教提交载荷。
public struct EvalSubmission: Sendable, Hashable {
    public var item: EvalItem
    public var selectedOptionIds: [String: String]
    public var impressionScore: Int?
    public var comment: String
    public var scoreReason: String

    public init(
        item: EvalItem,
        selectedOptionIds: [String: String],
        impressionScore: Int? = nil,
        comment: String = "",
        scoreReason: String = ""
    ) {
        self.item = item
        self.selectedOptionIds = selectedOptionIds
        self.impressionScore = impressionScore
        self.comment = comment
        self.scoreReason = scoreReason
    }
}

/// 一键批量评教里单门课程的失败原因（课程名 + 错误信息）。
public struct EvalFailure: Sendable, Hashable {
    public var courseName: String
    public var message: String

    public init(courseName: String, message: String) {
        self.courseName = courseName
        self.message = message
    }
}

/// 一键批量评教结果。
public struct EvalBatchResult: Sendable, Hashable {
    public var submitted: Int
    public var failed: Int
    public var errors: [EvalFailure]

    public init(submitted: Int, failed: Int, errors: [EvalFailure] = []) {
        self.submitted = submitted
        self.failed = failed
        self.errors = errors
    }
}

/// 评教纯逻辑：预设答题、分数计算与评分说明校验。
public enum EvalLogic {
    /// 按档位为问卷生成每题默认选中项（`questionId -> optionId`）。
    public static func buildPresetAnswers(form: EvalForm, preset: EvalPreset) -> [String: String] {
        var answers: [String: String] = [:]
        for q in form.questions {
            guard let chosen = pickOption(options: q.options, targetRatio: preset.targetRatio) else { continue }
            answers[q.id] = chosen.id
        }
        return answers
    }

    /// 选取最接近目标分值比例的选项（同距优先较高项，再优先较大 order）。
    public static func pickOption(options: [EvalOption], targetRatio: Int) -> EvalOption? {
        var best: EvalOption?
        for option in options {
            guard let current = best else {
                best = option
                continue
            }
            let distOption = abs(option.ratio - targetRatio)
            let distCurrent = abs(current.ratio - targetRatio)
            if distOption != distCurrent {
                if distOption < distCurrent { best = option }
                continue
            }
            if option.ratio != current.ratio {
                if option.ratio > current.ratio { best = option }
                continue
            }
            if option.order > current.order { best = option }
        }
        return best
    }

    /// 计算单题得分（与教务前端 `(fz * fzbl / 100).toFixed(2)` 一致）。
    ///
    /// 口径与 Kotlin 一致：`BigDecimal.valueOf(weight) * ratio / 100` 后按两位小数 HALF_UP。
    /// 这里先把 `weight` 按其最短十进制表示解析成 `Decimal`，避免二进制浮点误差在 `.xx5` 边界上改变取整方向。
    public static func questionScore(weight: Double, ratio: Int) -> Decimal {
        let weighted = decimalFromDouble(weight) * Decimal(ratio)
        var quotient = weighted / Decimal(100)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &quotient, 2, .plain)
        return rounded
    }

    /// 计算整份问卷当前总分（两位小数）。
    public static func computeScore(form: EvalForm, selectedOptionIds: [String: String]) -> Double {
        var total = Decimal(0)
        for q in form.questions {
            guard let optId = selectedOptionIds[q.id] else { continue }
            guard let opt = q.options.first(where: { $0.id == optId }) else { continue }
            total += questionScore(weight: q.weight, ratio: opt.ratio)
        }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &total, 2, .plain)
        return NSDecimalNumber(decimal: rounded).doubleValue
    }

    /// 是否已为全部问题选择了选项。
    public static func isComplete(form: EvalForm, selectedOptionIds: [String: String]) -> Bool {
        !form.questions.isEmpty && form.questions.allSatisfy { selectedOptionIds[$0.id] != nil }
    }

    /// 与教务前端校验一致：当同时配置了最低/最高说明阈值且总分低于最低阈值时必填 `pfsm`。
    public static func requiresScoreReason(item: EvalItem, score: Double) -> Bool {
        guard let min = item.minScoreForReason else { return false }
        guard item.maxScoreForReason != nil else { return false }
        return Int(score) < min
    }

    /// `BigDecimal.valueOf(Double)` 等价：取 Double 的最短十进制表示再精确解析。
    private static func decimalFromDouble(_ value: Double) -> Decimal {
        Decimal(string: "\(value)", locale: Locale(identifier: "en_US_POSIX")) ?? Decimal(value)
    }
}
