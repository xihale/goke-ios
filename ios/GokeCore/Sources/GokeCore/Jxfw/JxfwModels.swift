import Foundation
import GokeCoreModel

// MARK: - Raw GDUT jxfw Wire Models (matches `core/jxfw/Jxfw.kt`)

/// Full-semester timetable row (`var kbxx` element from `xsgrkbcx!xsAllKbList.action`).
public struct JxfwLesson: Sendable, Hashable, Codable {
    public var kcmc: String
    public var kcbh: String
    public var jxbmc: String
    public var jcdm2: String
    public var zcs: String
    public var xq: String
    public var jxcdmcs: String
    public var teaxms: String
    public var kcrwdm: String
    public var sknrjj: String
    public var bz: String

    public var remark: String {
        JxfwParse.mergeRemarks(sknrjj, bz)
    }

    public init(
        kcmc: String,
        kcbh: String = "",
        jxbmc: String = "",
        jcdm2: String,
        zcs: String,
        xq: String,
        jxcdmcs: String = "",
        teaxms: String = "",
        kcrwdm: String = "",
        sknrjj: String = "",
        bz: String = ""
    ) {
        self.kcmc = kcmc
        self.kcbh = kcbh
        self.jxbmc = jxbmc
        self.jcdm2 = jcdm2
        self.zcs = zcs
        self.xq = xq
        self.jxcdmcs = jxcdmcs
        self.teaxms = teaxms
        self.kcrwdm = kcrwdm
        self.sknrjj = sknrjj
        self.bz = bz
    }

    private enum CodingKeys: String, CodingKey {
        case kcmc, kcbh, jxbmc, jcdm2, zcs, xq, jxcdmcs, teaxms, kcrwdm, sknrjj, bz
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.kcmc = try c.decode(String.self, forKey: .kcmc)
        self.kcbh = try c.decodeIfPresent(String.self, forKey: .kcbh) ?? ""
        self.jxbmc = try c.decodeIfPresent(String.self, forKey: .jxbmc) ?? ""
        self.jcdm2 = try c.decode(String.self, forKey: .jcdm2)
        self.zcs = try c.decode(String.self, forKey: .zcs)
        self.xq = try c.decode(String.self, forKey: .xq)
        self.jxcdmcs = try c.decodeIfPresent(String.self, forKey: .jxcdmcs) ?? ""
        self.teaxms = try c.decodeIfPresent(String.self, forKey: .teaxms) ?? ""
        self.kcrwdm = try c.decodeIfPresent(String.self, forKey: .kcrwdm) ?? ""
        self.sknrjj = try c.decodeIfPresent(String.self, forKey: .sknrjj) ?? ""
        self.bz = try c.decodeIfPresent(String.self, forKey: .bz) ?? ""
    }
}

/// Weekly timetable row (`data[0]` element from `xsgrkbcx!getKbRq.action`). Note singular `jxcdmc`.
public struct JxfwInstance: Sendable, Hashable, Codable {
    public var kcmc: String
    public var jcdm2: String
    public var xq: String
    public var jxcdmc: String
    public var teaxms: String
    public var zc: String
    public var kcbh: String
    public var sknrjj: String
    public var bz: String

    public var remark: String {
        JxfwParse.mergeRemarks(sknrjj, bz)
    }

    public init(
        kcmc: String,
        jcdm2: String,
        xq: String,
        jxcdmc: String = "",
        teaxms: String = "",
        zc: String = "",
        kcbh: String = "",
        sknrjj: String = "",
        bz: String = ""
    ) {
        self.kcmc = kcmc
        self.jcdm2 = jcdm2
        self.xq = xq
        self.jxcdmc = jxcdmc
        self.teaxms = teaxms
        self.zc = zc
        self.kcbh = kcbh
        self.sknrjj = sknrjj
        self.bz = bz
    }

    private enum CodingKeys: String, CodingKey {
        case kcmc, jcdm2, xq, jxcdmc, teaxms, zc, kcbh, sknrjj, bz
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.kcmc = try c.decode(String.self, forKey: .kcmc)
        self.jcdm2 = try c.decode(String.self, forKey: .jcdm2)
        self.xq = try c.decode(String.self, forKey: .xq)
        self.jxcdmc = try c.decodeIfPresent(String.self, forKey: .jxcdmc) ?? ""
        self.teaxms = try c.decodeIfPresent(String.self, forKey: .teaxms) ?? ""
        self.zc = try c.decodeIfPresent(String.self, forKey: .zc) ?? ""
        self.kcbh = try c.decodeIfPresent(String.self, forKey: .kcbh) ?? ""
        self.sknrjj = try c.decodeIfPresent(String.self, forKey: .sknrjj) ?? ""
        self.bz = try c.decodeIfPresent(String.self, forKey: .bz) ?? ""
    }
}

/// Weekly calendar date row (`data[1]` element from `xsgrkbcx!getKbRq.action`).
public struct JxfwDay: Sendable, Hashable, Codable {
    public var xqmc: String
    public var rq: String

    public init(xqmc: String = "", rq: String = "") {
        self.xqmc = xqmc
        self.rq = rq
    }

    private enum CodingKeys: String, CodingKey {
        case xqmc, rq
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.xqmc = try c.decodeIfPresent(String.self, forKey: .xqmc) ?? ""
        self.rq = try c.decodeIfPresent(String.self, forKey: .rq) ?? ""
    }
}

/// Exam schedule row (`rows` element from `xsksap!getDataList.action`).
public struct JxfwExam: Sendable, Hashable, Codable {
    public var ksrcdm: String
    public var kcmc: String
    public var kcbh: String
    public var ksrq: String
    public var kssj: String
    public var zc: String
    public var xq: String
    public var jcdm2: String
    public var kscdmc: String
    public var xqmc: String
    public var kslbmc: String
    public var ksaplxmc: String
    public var zwh: String
    public var jkteaxms: String

    public init(
        ksrcdm: String,
        kcmc: String,
        kcbh: String = "",
        ksrq: String = "",
        kssj: String = "",
        zc: String = "",
        xq: String = "",
        jcdm2: String = "",
        kscdmc: String = "",
        xqmc: String = "",
        kslbmc: String = "",
        ksaplxmc: String = "",
        zwh: String = "",
        jkteaxms: String = ""
    ) {
        self.ksrcdm = ksrcdm
        self.kcmc = kcmc
        self.kcbh = kcbh
        self.ksrq = ksrq
        self.kssj = kssj
        self.zc = zc
        self.xq = xq
        self.jcdm2 = jcdm2
        self.kscdmc = kscdmc
        self.xqmc = xqmc
        self.kslbmc = kslbmc
        self.ksaplxmc = ksaplxmc
        self.zwh = zwh
        self.jkteaxms = jkteaxms
    }

    private enum CodingKeys: String, CodingKey {
        case ksrcdm, kcmc, kcbh, ksrq, kssj, zc, xq, jcdm2, kscdmc, xqmc, kslbmc, ksaplxmc, zwh, jkteaxms
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ksrcdm = try c.decode(String.self, forKey: .ksrcdm)
        self.kcmc = try c.decode(String.self, forKey: .kcmc)
        self.kcbh = try c.decodeIfPresent(String.self, forKey: .kcbh) ?? ""
        self.ksrq = try c.decodeIfPresent(String.self, forKey: .ksrq) ?? ""
        self.kssj = try c.decodeIfPresent(String.self, forKey: .kssj) ?? ""
        self.zc = try c.decodeIfPresent(String.self, forKey: .zc) ?? ""
        self.xq = try c.decodeIfPresent(String.self, forKey: .xq) ?? ""
        self.jcdm2 = try c.decodeIfPresent(String.self, forKey: .jcdm2) ?? ""
        self.kscdmc = try c.decodeIfPresent(String.self, forKey: .kscdmc) ?? ""
        self.xqmc = try c.decodeIfPresent(String.self, forKey: .xqmc) ?? ""
        self.kslbmc = try c.decodeIfPresent(String.self, forKey: .kslbmc) ?? ""
        self.ksaplxmc = try c.decodeIfPresent(String.self, forKey: .ksaplxmc) ?? ""
        self.zwh = try c.decodeIfPresent(String.self, forKey: .zwh) ?? ""
        self.jkteaxms = try c.decodeIfPresent(String.self, forKey: .jkteaxms) ?? ""
    }
}

/// Course grade row (`rows` element from `xskccjxx!getDataList.action`).
/// 课程成绩分项构成与录入元数据（平时 / 实验 / 期中 / 期末 + 录入时间 / 教师）。
public struct JxfwGradeBreakdown: Sendable, Hashable, Codable {
    /// 单项成绩条目（用于 UI 展示过滤后的有效分项）。
    public struct Component: Sendable, Hashable {
        public var label: String
        public var score: String?
        public var weight: String?

        public init(label: String, score: String? = nil, weight: String? = nil) {
            self.label = label
            self.score = score
            self.weight = weight
        }
    }

    public var usualScore: String?
    public var usualWeight: String?
    public var labScore: String?
    public var labWeight: String?
    public var midtermScore: String?
    public var midtermWeight: String?
    public var finalScore: String?
    public var finalWeight: String?
    public var recordedAt: String?
    public var recordedBy: String?

    public init(
        usualScore: String? = nil,
        usualWeight: String? = nil,
        labScore: String? = nil,
        labWeight: String? = nil,
        midtermScore: String? = nil,
        midtermWeight: String? = nil,
        finalScore: String? = nil,
        finalWeight: String? = nil,
        recordedAt: String? = nil,
        recordedBy: String? = nil
    ) {
        self.usualScore = usualScore
        self.usualWeight = usualWeight
        self.labScore = labScore
        self.labWeight = labWeight
        self.midtermScore = midtermScore
        self.midtermWeight = midtermWeight
        self.finalScore = finalScore
        self.finalWeight = finalWeight
        self.recordedAt = recordedAt
        self.recordedBy = recordedBy
    }

    /// 某分项仅当 `score` 非空，或 `weight` 非空且不为 `"0"` 时视为有效（注意 `score="0", weight="10"` 是真实 0 分，必须展示）。
    public static func isActiveComponent(score: String?, weight: String?) -> Bool {
        let trimmedScore = score?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedScore.isEmpty { return true }
        let trimmedWeight = weight?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedWeight.isEmpty else { return false }
        if trimmedWeight == "0" { return false }
        if let numeric = Double(trimmedWeight), numeric == 0.0 { return false }
        return true
    }

    /// 按「平时 → 实验 → 期中 → 期末」顺序返回所有有效分项。
    public var activeComponents: [Component] {
        let candidates: [(String, String?, String?)] = [
            ("平时", usualScore, usualWeight),
            ("实验", labScore, labWeight),
            ("期中", midtermScore, midtermWeight),
            ("期末", finalScore, finalWeight),
        ]
        return candidates.compactMap { label, rawScore, rawWeight in
            guard Self.isActiveComponent(score: rawScore, weight: rawWeight) else { return nil }
            let cleanScore = rawScore?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanWeight = rawWeight?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Component(
                label: label,
                score: (cleanScore?.isEmpty == false) ? cleanScore : nil,
                weight: (cleanWeight?.isEmpty == false) ? cleanWeight : nil
            )
        }
    }

    /// 是否包含录入时间或录入教师信息。
    public var hasMetadata: Bool {
        let time = recordedAt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let teacher = recordedBy?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !time.isEmpty || !teacher.isEmpty
    }

    /// 是否存在任一可展示的有效分项或录入信息。
    public var hasContent: Bool {
        !activeComponents.isEmpty || hasMetadata
    }
}

/// 查卷成绩明细行（纯领域模型，用于与主成绩列表做免教评解锁与分项合并）。
public struct JxfwGradeReviewItem: Sendable, Hashable {
    public var term: String
    public var code: String
    public var name: String
    public var examType: String
    public var score: String
    public var breakdown: JxfwGradeBreakdown?

    public init(
        term: String,
        code: String = "",
        name: String,
        examType: String = "",
        score: String = "",
        breakdown: JxfwGradeBreakdown? = nil
    ) {
        self.term = term
        self.code = code
        self.name = name
        self.examType = examType
        self.score = score
        self.breakdown = breakdown
    }
}

public struct JxfwGrade: Sendable, Hashable, Codable {
    public var term: String
    public var code: String
    public var name: String
    public var credit: Double?
    public var score: String
    public var gpa: Double?
    public var category: String
    public var studyMode: String
    public var examType: String
    public var status: String
    /// 教务标记为「未评教」（`wpj=1`）：成绩被服务端隐藏，评教后才会返回。
    public var unevaluated: Bool = false
    /// 分项成绩构成与录入元数据（平时/实验/期中/期末，可选）。
    public var breakdown: JxfwGradeBreakdown?

    public init(
        term: String,
        code: String = "",
        name: String,
        credit: Double? = nil,
        score: String = "",
        gpa: Double? = nil,
        category: String = "",
        studyMode: String = "",
        examType: String = "",
        status: String = "",
        unevaluated: Bool = false,
        breakdown: JxfwGradeBreakdown? = nil
    ) {
        self.term = term
        self.code = code
        self.name = name
        self.credit = credit
        self.score = score
        self.gpa = gpa
        self.category = category
        self.studyMode = studyMode
        self.examType = examType
        self.status = status
        self.unevaluated = unevaluated
        self.breakdown = breakdown
    }

    private enum CodingKeys: String, CodingKey {
        case term, code, name, credit, score, gpa, category, studyMode, examType, status, unevaluated, breakdown
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.term = try c.decode(String.self, forKey: .term)
        self.code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
        self.name = try c.decode(String.self, forKey: .name)
        self.credit = try c.decodeIfPresent(Double.self, forKey: .credit)
        self.score = try c.decodeIfPresent(String.self, forKey: .score) ?? ""
        self.gpa = try c.decodeIfPresent(Double.self, forKey: .gpa)
        self.category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        self.studyMode = try c.decodeIfPresent(String.self, forKey: .studyMode) ?? ""
        self.examType = try c.decodeIfPresent(String.self, forKey: .examType) ?? ""
        self.status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        // 旧缓存（无 `unevaluated` / `breakdown` 键）必须仍能解码，故用 decodeIfPresent 兜底。
        self.unevaluated = try c.decodeIfPresent(Bool.self, forKey: .unevaluated) ?? false
        self.breakdown = try c.decodeIfPresent(JxfwGradeBreakdown.self, forKey: .breakdown)
    }

    public var filterKey: String { "\(term)|\(code)|\(name)" }
}

/// Aggregated grade summary (credits + weighted GPA).
public struct JxfwGradeSummary: Sendable, Hashable {
    public var totalCredits: Double
    public var gpaCredits: Double
    public var weightedGpa: Double?
    public var count: Int
    public var earnedCredits: Double

    public init(
        totalCredits: Double,
        gpaCredits: Double,
        weightedGpa: Double?,
        count: Int,
        earnedCredits: Double = 0.0
    ) {
        self.totalCredits = totalCredits
        self.gpaCredits = gpaCredits
        self.weightedGpa = weightedGpa
        self.count = count
        self.earnedCredits = earnedCredits
    }
}

/// 绩点换算制式（与 Android `core/jxfw/Jxfw.kt` 保持一致）。
public enum GpaScale: String, CaseIterable, Sendable, Hashable, Codable, Identifiable {
    case gdut5
    case standard4
    case wes4
    case percentage100

    public var id: String { rawValue }

    public var maxValue: Double {
        switch self {
        case .gdut5: return 5.0
        case .standard4, .wes4: return 4.0
        case .percentage100: return 100.0
        }
    }

    public var fractionDigits: Int {
        switch self {
        case .percentage100: return 1
        case .gdut5, .standard4, .wes4: return 2
        }
    }

    public var displayName: String {
        switch self {
        case .gdut5: return "广工 5.0"
        case .standard4: return "标准 4.0"
        case .wes4: return "WES 4.0"
        case .percentage100: return "百分制"
        }
    }
}

/// 单学期趋势节点（含当学期加权均绩与截至该学期的累计均绩）。
public struct JxfwTermGpaTrendPoint: Identifiable, Sendable, Hashable, Equatable {
    public let term: String
    public let termLabel: String
    public let termGpa: Double
    public let cumulativeGpa: Double
    public let termCredits: Double
    public let cumulativeCredits: Double
    public let courseCount: Int

    public var id: String { term }

    public init(
        term: String,
        termLabel: String,
        termGpa: Double,
        cumulativeGpa: Double,
        termCredits: Double,
        cumulativeCredits: Double,
        courseCount: Int
    ) {
        self.term = term
        self.termLabel = termLabel
        self.termGpa = termGpa
        self.cumulativeGpa = cumulativeGpa
        self.termCredits = termCredits
        self.cumulativeCredits = cumulativeCredits
        self.courseCount = courseCount
    }
}

/// 内存级临时计划课程（仅用于试算，不落盘、不覆盖官方成绩）。
public struct JxfwHypotheticalGrade: Identifiable, Sendable, Hashable, Equatable {
    public var id: String
    public var name: String
    public var credit: Double
    public var score: String
    public var term: String
    public var category: String

    public init(
        id: String = UUID().uuidString,
        name: String,
        credit: Double,
        score: String,
        term: String = "",
        category: String = "计划课程"
    ) {
        self.id = id
        self.name = name
        self.credit = credit
        self.score = score
        self.term = term
        self.category = category
    }

    public func toGrade() -> JxfwGrade {
        JxfwGrade(
            term: term,
            code: "SIM:\(id)",
            name: name,
            credit: credit,
            score: score,
            gpa: JxfwParse.deriveGpaFromScore(score, scale: .gdut5),
            category: category,
            examType: "模拟"
        )
    }
}

/// 目标均绩反推结果。
public enum JxfwTargetGpaResult: Equatable, Sendable {
    case invalidInput
    case alreadyMet
    case achievable(requiredGpa: Double)
    case impossible(requiredGpa: Double, maxScale: Double)
}

// MARK: - Pure jxfw Parsers (matches `JxfwParse` in Kotlin)

public enum JxfwParse {
    private static let failScoreTokens: Set<String> = [
        "不及格", "不合格", "不通过", "未通过", "缺考", "旷考", "作弊", "违纪", "取消资格", "缓考",
    ]

    private static let placeholderZeroScores: Set<String> = [
        "", "0", "0.0", "缓考", "缺考", "旷考",
    ]

    /// Merges raw remark parts, trimming whitespace and deduplicating while preserving order.
    public static func mergeRemarks(_ parts: String...) -> String {
        var seen = Set<String>()
        var out: [String] = []
        for raw in parts {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                out.append(trimmed)
            }
        }
        return out.joined(separator: " · ")
    }

    /// Finds week 1 Monday (`xqmc == "1"`) from weekly day rows.
    public static func firstMonday(from days: [JxfwDay]) -> LocalDate? {
        guard let rawDate = days.first(where: { $0.xqmc == "1" })?.rq else { return nil }
        return LocalDate.parse(rawDate)
    }

    /// Parses `"14:00--16:00"` into `(14:00, 16:00)`.
    public static func parseKssj(_ text: String) -> (LocalTime, LocalTime)? {
        let parts = text.components(separatedBy: "--").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count == 2,
            let start = LocalTime.parse(parts[0]),
            let end = LocalTime.parse(parts[1])
        else {
            return nil
        }
        return (start, end)
    }

    /// Parses period code `"02,01"` into sorted, deduplicated `[1, 2]`.
    public static func periods(_ text: String) -> [Int] {
        let nums = text.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return Array(Set(nums)).sorted()
    }

    /// Parses weeks `"10,12,11"` into `{10, 11, 12}`.
    public static func weeks(_ text: String) -> Set<Int> {
        Set(text.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) })
    }

    /// Parses day-of-week `"1"..."7"`.
    public static func dayOfWeek(_ xq: String) -> Int? {
        guard let n = Int(xq.trimmingCharacters(in: .whitespacesAndNewlines)), (1...7).contains(n) else {
            return nil
        }
        return n
    }

    /// Derives GDUT term code from calendar date:
    /// month >= 8 -> `YYYY01`, month == 1 -> `(YYYY-1)01`, months 2..7 -> `(YYYY-1)02`.
    public static func currentTerm(today: LocalDate) -> String {
        if today.month >= 8 {
            return "\(today.year)01"
        } else if today.month == 1 {
            return "\(today.year - 1)01"
        } else {
            return "\(today.year - 1)02"
        }
    }

    /// Converts `"202601"` -> `"2026-2027 第一学期"`; unknown formats returned as-is.
    public static func termLabel(_ termCode: String) -> String {
        let trimmed = termCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 6,
            let year = Int(trimmed.prefix(4))
        else {
            return termCode
        }
        switch trimmed.suffix(2) {
        case "01": return "\(year)-\(year + 1) 第一学期"
        case "02": return "\(year)-\(year + 1) 第二学期"
        default: return termCode
        }
    }

    /// 按指定制式由总评成绩推导绩点（默认广工 5.0 制式）。
    ///
    /// - 广工 5.0：`< 60 -> 0.0`，`>= 60 -> round(clamp((v - 50) / 10, 0, 5) * 100) / 100`；五级制 `4.5 / 3.5 / 2.5 / 1.5 / 0.0`。
    /// - 标准 4.0：`>= 90 -> 4.0`，`>= 80 -> 3.0`，`>= 70 -> 2.0`，`>= 60 -> 1.0`，`< 60 -> 0.0`；五级制 `4.0 / 3.0 / 2.0 / 1.0 / 0.0`。
    /// - WES 4.0：`>= 85 -> 4.0`，`>= 75 -> 3.0`，`>= 60 -> 2.0`，`< 60 -> 0.0`；五级制 `4.0 / 3.5 / 3.0 / 2.0 / 0.0`。
    /// - 百分制：`round(clamp(v, 0, 100) * 100) / 100`；五级制 `95 / 85 / 75 / 65 / 0`。
    public static func deriveGpaFromScore(_ raw: String, scale: GpaScale = .gdut5) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let v = Double(trimmed), v.isFinite {
            switch scale {
            case .gdut5:
                if v < 60.0 { return 0.0 }
                let clamped = min(max((v - 50.0) / 10.0, 0.0), 5.0)
                return (clamped * 100.0).rounded() / 100.0
            case .standard4:
                if v >= 90.0 { return 4.0 }
                if v >= 80.0 { return 3.0 }
                if v >= 70.0 { return 2.0 }
                if v >= 60.0 { return 1.0 }
                return 0.0
            case .wes4:
                if v >= 85.0 { return 4.0 }
                if v >= 75.0 { return 3.0 }
                if v >= 60.0 { return 2.0 }
                return 0.0
            case .percentage100:
                let clamped = min(max(v, 0.0), 100.0)
                return (clamped * 100.0).rounded() / 100.0
            }
        }
        switch scale {
        case .gdut5:
            switch trimmed {
            case "优秀": return 4.5
            case "良好": return 3.5
            case "中等": return 2.5
            case "及格": return 1.5
            case "不及格": return 0.0
            default: return nil
            }
        case .standard4:
            switch trimmed {
            case "优秀": return 4.0
            case "良好": return 3.0
            case "中等": return 2.0
            case "及格": return 1.0
            case "不及格": return 0.0
            default: return nil
            }
        case .wes4:
            switch trimmed {
            case "优秀": return 4.0
            case "良好": return 3.5
            case "中等": return 3.0
            case "及格": return 2.0
            case "不及格": return 0.0
            default: return nil
            }
        case .percentage100:
            switch trimmed {
            case "优秀": return 95.0
            case "良好": return 85.0
            case "中等": return 75.0
            case "及格": return 65.0
            case "不及格": return 0.0
            default: return nil
            }
        }
    }

    /// 返回单门课程在目标制式下的绩点（无原始绩点的通过/不通过课程返回 `nil`，与现有排除口径一致）。
    public static func gradeGpa(_ grade: JxfwGrade, scale: GpaScale = .gdut5) -> Double? {
        guard let baseGpa = grade.gpa else { return nil }
        if scale == .gdut5 { return baseGpa }
        if let converted = deriveGpaFromScore(grade.score, scale: scale) {
            return converted
        }
        let approxScore = baseGpa <= 0.0 ? 0.0 : min(max(baseGpa * 10.0 + 50.0, 0.0), 100.0)
        return deriveGpaFromScore(String(approxScore), scale: scale)
    }

    /// Returns true if the grade entry is explicitly marked as deferred (`缓考`).
    public static func isDeferredGrade(_ grade: JxfwGrade) -> Bool {
        grade.status.contains("缓考")
            || grade.examType.contains("缓考")
            || grade.score.trimmingCharacters(in: .whitespacesAndNewlines) == "缓考"
    }

    /// Returns true if the grade entry has no score text and no GPA yet.
    public static func isUngradedGrade(_ grade: JxfwGrade) -> Bool {
        grade.score.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && grade.gpa == nil
    }

    /// Identifies `filterKey`s of deferred/ungraded/0-GPA placeholder rows superseded by a later passing row for the same course.
    public static func supersededGradeKeys(_ grades: [JxfwGrade]) -> Set<String> {
        guard grades.count >= 2 else { return [] }
        var result: Set<String> = []
        let byCourse = Dictionary(grouping: grades) { g -> String in
            let code = g.code.trimmingCharacters(in: .whitespacesAndNewlines)
            return code.isEmpty ? g.name.trimmingCharacters(in: .whitespacesAndNewlines) : code
        }
        for (courseKey, group) in byCourse {
            guard !courseKey.isEmpty, group.count >= 2 else { continue }
            guard group.contains(where: { isPassedGrade($0) }) else { continue }
            for g in group {
                let trimmedScore = g.score.trimmingCharacters(in: .whitespacesAndNewlines)
                let isZeroPlaceholder = g.gpa == 0.0 && placeholderZeroScores.contains(trimmedScore)
                if isDeferredGrade(g) || isUngradedGrade(g) || isZeroPlaceholder {
                    result.insert(g.filterKey)
                }
            }
        }
        return result
    }

    public static func isPassedGrade(_ grade: JxfwGrade) -> Bool {
        if isDeferredGrade(grade) { return false }
        guard let c = grade.credit, c > 0.0 else { return false }
        if let gpa = grade.gpa { return gpa > 0.0 }
        let s = grade.score.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return false }
        if let numeric = Double(s) { return numeric >= 60.0 }
        return !failScoreTokens.contains(s)
    }

    public static func gradeCategories(_ grades: [JxfwGrade]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for g in grades {
            for raw in [g.category, g.studyMode] {
                let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty, seen.insert(s).inserted {
                    out.append(s)
                }
            }
        }
        return out
    }

    public static func filterGrades(
        _ grades: [JxfwGrade],
        excludedKeys: Set<String> = [],
        excludedCategories: Set<String> = []
    ) -> [JxfwGrade] {
        if excludedKeys.isEmpty && excludedCategories.isEmpty { return grades }
        return grades.filter { g in
            !excludedKeys.contains(g.filterKey)
                && (g.category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !excludedCategories.contains(g.category))
                && (g.studyMode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !excludedCategories.contains(g.studyMode))
        }
    }

    public static func summarizeGrades(
        _ grades: [JxfwGrade],
        excludedKeys: Set<String> = [],
        excludedCategories: Set<String> = [],
        supersededKeys: Set<String>? = nil,
        scale: GpaScale = .gdut5
    ) -> JxfwGradeSummary {
        let effectiveSuperseded = supersededKeys ?? supersededGradeKeys(grades)
        let active = filterGrades(grades, excludedKeys: excludedKeys, excludedCategories: excludedCategories)
        var totalCredits = 0.0
        var earnedCredits = 0.0
        var gpaCredits = 0.0
        var weightedPoints = 0.0
        for g in active {
            if isDeferredGrade(g) || isUngradedGrade(g) || effectiveSuperseded.contains(g.filterKey) {
                continue
            }
            guard let c = g.credit, c > 0.0 else { continue }
            totalCredits += c
            if isPassedGrade(g) { earnedCredits += c }
            guard let p = gradeGpa(g, scale: scale) else { continue }
            gpaCredits += c
            weightedPoints += c * p
        }
        let weightedGpa = gpaCredits > 0.0 ? (weightedPoints / gpaCredits) : nil
        return JxfwGradeSummary(
            totalCredits: totalCredits,
            gpaCredits: gpaCredits,
            weightedGpa: weightedGpa,
            count: active.count,
            earnedCredits: earnedCredits
        )
    }

    /// 按学期时间顺序（升序）聚合每学期均绩与截至该学期的累计均绩。
    public static func summarizeTermTrends(
        _ grades: [JxfwGrade],
        excludedKeys: Set<String> = [],
        excludedCategories: Set<String> = [],
        supersededKeys: Set<String>? = nil,
        scale: GpaScale = .gdut5
    ) -> [JxfwTermGpaTrendPoint] {
        let effectiveSuperseded = supersededKeys ?? supersededGradeKeys(grades)
        let active = filterGrades(grades, excludedKeys: excludedKeys, excludedCategories: excludedCategories)
        var grouped: [String: [JxfwGrade]] = [:]
        for g in active {
            let term = g.term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { continue }
            grouped[term, default: []].append(g)
        }
        let sortedTerms = grouped.keys.sorted()
        var points: [JxfwTermGpaTrendPoint] = []
        points.reserveCapacity(sortedTerms.count)

        var cumulativeCredits = 0.0
        var cumulativeWeighted = 0.0

        for term in sortedTerms {
            guard let list = grouped[term] else { continue }
            var termCredits = 0.0
            var termWeighted = 0.0
            var termCount = 0
            for g in list {
                if isDeferredGrade(g) || isUngradedGrade(g) || effectiveSuperseded.contains(g.filterKey) {
                    continue
                }
                guard let c = g.credit, c > 0.0, let p = gradeGpa(g, scale: scale) else { continue }
                termCredits += c
                termWeighted += c * p
                termCount += 1
            }
            guard termCredits > 0.0 else { continue }
            cumulativeCredits += termCredits
            cumulativeWeighted += termWeighted
            points.append(
                JxfwTermGpaTrendPoint(
                    term: term,
                    termLabel: termLabel(term),
                    termGpa: termWeighted / termCredits,
                    cumulativeGpa: cumulativeWeighted / cumulativeCredits,
                    termCredits: termCredits,
                    cumulativeCredits: cumulativeCredits,
                    courseCount: termCount
                )
            )
        }
        return points
    }

    /// 非破坏性地将成绩覆盖与临时计划课程叠加到课程列表中（返回新数组，不修改原数据）。
    public static func applySimulation(
        _ grades: [JxfwGrade],
        scoreOverrides: [String: String] = [:],
        hypotheticals: [JxfwHypotheticalGrade] = []
    ) -> [JxfwGrade] {
        if scoreOverrides.isEmpty && hypotheticals.isEmpty { return grades }
        var out: [JxfwGrade] = []
        out.reserveCapacity(grades.count + hypotheticals.count)
        for grade in grades {
            if let overrideRaw = scoreOverrides[grade.filterKey] {
                let trimmed = overrideRaw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, let derived = deriveGpaFromScore(trimmed, scale: .gdut5) {
                    var copy = grade
                    copy.score = trimmed
                    copy.gpa = derived
                    out.append(copy)
                    continue
                }
            }
            out.append(grade)
        }
        for hyp in hypotheticals where hyp.credit > 0.0 && deriveGpaFromScore(hyp.score, scale: .gdut5) != nil {
            out.append(hyp.toGrade())
        }
        return out
    }

    /// 反推在后续 `plannedCredits` 学分中需要取得的平均绩点以达到 `targetGpa`。
    public static func solveTargetGpa(
        currentGpaCredits: Double,
        currentGpa: Double,
        plannedCredits: Double,
        targetGpa: Double,
        scale: GpaScale = .gdut5
    ) -> JxfwTargetGpaResult {
        guard currentGpaCredits >= 0.0,
            currentGpa.isFinite,
            plannedCredits > 0.0,
            plannedCredits.isFinite,
            targetGpa.isFinite,
            targetGpa >= 0.0,
            targetGpa <= scale.maxValue
        else {
            return .invalidInput
        }
        let needed =
            (targetGpa * (currentGpaCredits + plannedCredits) - currentGpa * currentGpaCredits)
            / plannedCredits
        guard needed.isFinite else { return .invalidInput }
        if needed <= 0.0 { return .alreadyMet }
        if needed > scale.maxValue + 1e-9 {
            return .impossible(requiredGpa: needed, maxScale: scale.maxValue)
        }
        return .achievable(requiredGpa: min(needed, scale.maxValue))
    }
}
