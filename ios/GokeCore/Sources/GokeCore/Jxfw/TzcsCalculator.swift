import Foundation

// MARK: - 《国家学生体质健康标准（2014年修订）》大学版纯函数计算器 (matches `core/jxfw/TzcsCalculator.kt`)

public enum TzcsGender: String, Sendable, Hashable, CaseIterable, Codable {
    case male
    case female

    public var displayName: String {
        switch self {
        case .male: return "男"
        case .female: return "女"
        }
    }
}

public enum TzcsGradeLevel: String, Sendable, Hashable, CaseIterable, Codable {
    case freshman
    case sophomore
    case junior
    case senior

    public var isUpperClass: Bool {
        self == .junior || self == .senior
    }

    public var displayName: String {
        switch self {
        case .freshman: return "大一"
        case .sophomore: return "大二"
        case .junior: return "大三"
        case .senior: return "大四"
        }
    }
}

public enum TzcsRating: String, Sendable, Hashable, Codable {
    case excellent
    case good
    case pass
    case fail

    public var displayName: String {
        switch self {
        case .excellent: return "优秀"
        case .good: return "良好"
        case .pass: return "及格"
        case .fail: return "不及格"
        }
    }
}

public enum TzcsMetric: String, Sendable, Hashable, CaseIterable, Codable {
    case bmi
    case vitalCapacity
    case sprint50m
    case sitAndReach
    case standingLongJump
    case strength
    case endurance

    public var weight: Double {
        switch self {
        case .bmi: return 0.15
        case .vitalCapacity: return 0.15
        case .sprint50m: return 0.20
        case .sitAndReach: return 0.10
        case .standingLongJump: return 0.10
        case .strength: return 0.10
        case .endurance: return 0.20
        }
    }
}

public struct TzcsCalcInput: Sendable, Hashable {
    public var gender: TzcsGender
    public var gradeLevel: TzcsGradeLevel
    public var heightCm: Double?
    public var weightKg: Double?
    public var vitalCapacityMl: Double?
    public var sprint50mSec: Double?
    public var sitAndReachCm: Double?
    public var standingLongJumpCm: Double?
    public var strengthCount: Int?
    public var enduranceSec: Int?

    public init(
        gender: TzcsGender = .male,
        gradeLevel: TzcsGradeLevel = .freshman,
        heightCm: Double? = nil,
        weightKg: Double? = nil,
        vitalCapacityMl: Double? = nil,
        sprint50mSec: Double? = nil,
        sitAndReachCm: Double? = nil,
        standingLongJumpCm: Double? = nil,
        strengthCount: Int? = nil,
        enduranceSec: Int? = nil
    ) {
        self.gender = gender
        self.gradeLevel = gradeLevel
        self.heightCm = heightCm
        self.weightKg = weightKg
        self.vitalCapacityMl = vitalCapacityMl
        self.sprint50mSec = sprint50mSec
        self.sitAndReachCm = sitAndReachCm
        self.standingLongJumpCm = standingLongJumpCm
        self.strengthCount = strengthCount
        self.enduranceSec = enduranceSec
    }
}

public struct TzcsCalcItemResult: Sendable, Hashable {
    public let metric: TzcsMetric
    public let weight: Double
    public let score: Int?
    public let rating: TzcsRating?
    public let weightedScore: Double
    public let bonusScore: Int

    public init(
        metric: TzcsMetric,
        weight: Double,
        score: Int?,
        rating: TzcsRating?,
        weightedScore: Double,
        bonusScore: Int
    ) {
        self.metric = metric
        self.weight = weight
        self.score = score
        self.rating = rating
        self.weightedScore = weightedScore
        self.bonusScore = bonusScore
    }
}

public struct TzcsCalcResult: Sendable, Hashable {
    public let bmi: Double?
    public let items: [TzcsCalcItemResult]
    public let completedCount: Int
    public let standardScore: Double
    public let bonusScore: Int
    public let totalScore: Double
    public let rating: TzcsRating?

    public init(
        bmi: Double?,
        items: [TzcsCalcItemResult],
        completedCount: Int,
        standardScore: Double,
        bonusScore: Int,
        totalScore: Double,
        rating: TzcsRating?
    ) {
        self.bmi = bmi
        self.items = items
        self.completedCount = completedCount
        self.standardScore = standardScore
        self.bonusScore = bonusScore
        self.totalScore = totalScore
        self.rating = rating
    }
}

public enum TzcsCalculator {
    private static let maxTotalBonus = 20

    private struct Step: Sendable {
        let threshold: Double
        let score: Int
    }

    // MARK: - 肺活量 (ml)，越大越好

    private static let vitalMaleLower: [Step] = [
        .init(threshold: 5040, score: 100), .init(threshold: 4920, score: 95), .init(threshold: 4800, score: 90),
        .init(threshold: 4550, score: 85), .init(threshold: 4300, score: 80), .init(threshold: 4180, score: 78),
        .init(threshold: 4060, score: 76), .init(threshold: 3940, score: 74), .init(threshold: 3820, score: 72),
        .init(threshold: 3700, score: 70), .init(threshold: 3580, score: 68), .init(threshold: 3460, score: 66),
        .init(threshold: 3340, score: 64), .init(threshold: 3220, score: 62), .init(threshold: 3100, score: 60),
        .init(threshold: 2940, score: 50), .init(threshold: 2780, score: 40), .init(threshold: 2620, score: 30),
        .init(threshold: 2460, score: 20), .init(threshold: 2300, score: 10),
    ]

    private static let vitalMaleUpper: [Step] = [
        .init(threshold: 5140, score: 100), .init(threshold: 5020, score: 95), .init(threshold: 4900, score: 90),
        .init(threshold: 4650, score: 85), .init(threshold: 4400, score: 80), .init(threshold: 4280, score: 78),
        .init(threshold: 4160, score: 76), .init(threshold: 4040, score: 74), .init(threshold: 3920, score: 72),
        .init(threshold: 3800, score: 70), .init(threshold: 3680, score: 68), .init(threshold: 3560, score: 66),
        .init(threshold: 3440, score: 64), .init(threshold: 3320, score: 62), .init(threshold: 3200, score: 60),
        .init(threshold: 3030, score: 50), .init(threshold: 2860, score: 40), .init(threshold: 2690, score: 30),
        .init(threshold: 2520, score: 20), .init(threshold: 2350, score: 10),
    ]

    private static let vitalFemaleLower: [Step] = [
        .init(threshold: 3400, score: 100), .init(threshold: 3350, score: 95), .init(threshold: 3300, score: 90),
        .init(threshold: 3150, score: 85), .init(threshold: 3000, score: 80), .init(threshold: 2900, score: 78),
        .init(threshold: 2800, score: 76), .init(threshold: 2700, score: 74), .init(threshold: 2600, score: 72),
        .init(threshold: 2500, score: 70), .init(threshold: 2400, score: 68), .init(threshold: 2300, score: 66),
        .init(threshold: 2200, score: 64), .init(threshold: 2100, score: 62), .init(threshold: 2000, score: 60),
        .init(threshold: 1960, score: 50), .init(threshold: 1920, score: 40), .init(threshold: 1880, score: 30),
        .init(threshold: 1840, score: 20), .init(threshold: 1800, score: 10),
    ]

    private static let vitalFemaleUpper: [Step] = [
        .init(threshold: 3450, score: 100), .init(threshold: 3400, score: 95), .init(threshold: 3350, score: 90),
        .init(threshold: 3200, score: 85), .init(threshold: 3050, score: 80), .init(threshold: 2950, score: 78),
        .init(threshold: 2850, score: 76), .init(threshold: 2750, score: 74), .init(threshold: 2650, score: 72),
        .init(threshold: 2550, score: 70), .init(threshold: 2450, score: 68), .init(threshold: 2350, score: 66),
        .init(threshold: 2250, score: 64), .init(threshold: 2150, score: 62), .init(threshold: 2050, score: 60),
        .init(threshold: 2010, score: 50), .init(threshold: 1970, score: 40), .init(threshold: 1930, score: 30),
        .init(threshold: 1890, score: 20), .init(threshold: 1850, score: 10),
    ]

    // MARK: - 50米跑 (s)，越小越好

    private static let sprintMaleLower: [Step] = [
        .init(threshold: 6.7, score: 100), .init(threshold: 6.8, score: 95), .init(threshold: 6.9, score: 90),
        .init(threshold: 7.0, score: 85), .init(threshold: 7.1, score: 80), .init(threshold: 7.3, score: 78),
        .init(threshold: 7.5, score: 76), .init(threshold: 7.7, score: 74), .init(threshold: 7.9, score: 72),
        .init(threshold: 8.1, score: 70), .init(threshold: 8.3, score: 68), .init(threshold: 8.5, score: 66),
        .init(threshold: 8.7, score: 64), .init(threshold: 8.9, score: 62), .init(threshold: 9.1, score: 60),
        .init(threshold: 9.3, score: 50), .init(threshold: 9.5, score: 40), .init(threshold: 9.7, score: 30),
        .init(threshold: 9.9, score: 20), .init(threshold: 10.1, score: 10),
    ]

    private static let sprintMaleUpper: [Step] = [
        .init(threshold: 6.6, score: 100), .init(threshold: 6.7, score: 95), .init(threshold: 6.8, score: 90),
        .init(threshold: 6.9, score: 85), .init(threshold: 7.0, score: 80), .init(threshold: 7.2, score: 78),
        .init(threshold: 7.4, score: 76), .init(threshold: 7.6, score: 74), .init(threshold: 7.8, score: 72),
        .init(threshold: 8.0, score: 70), .init(threshold: 8.2, score: 68), .init(threshold: 8.4, score: 66),
        .init(threshold: 8.6, score: 64), .init(threshold: 8.8, score: 62), .init(threshold: 9.0, score: 60),
        .init(threshold: 9.2, score: 50), .init(threshold: 9.4, score: 40), .init(threshold: 9.6, score: 30),
        .init(threshold: 9.8, score: 20), .init(threshold: 10.0, score: 10),
    ]

    private static let sprintFemaleLower: [Step] = [
        .init(threshold: 7.5, score: 100), .init(threshold: 7.6, score: 95), .init(threshold: 7.7, score: 90),
        .init(threshold: 8.0, score: 85), .init(threshold: 8.3, score: 80), .init(threshold: 8.5, score: 78),
        .init(threshold: 8.7, score: 76), .init(threshold: 8.9, score: 74), .init(threshold: 9.1, score: 72),
        .init(threshold: 9.3, score: 70), .init(threshold: 9.5, score: 68), .init(threshold: 9.7, score: 66),
        .init(threshold: 9.9, score: 64), .init(threshold: 10.1, score: 62), .init(threshold: 10.3, score: 60),
        .init(threshold: 10.5, score: 50), .init(threshold: 10.7, score: 40), .init(threshold: 10.9, score: 30),
        .init(threshold: 11.1, score: 20), .init(threshold: 11.3, score: 10),
    ]

    private static let sprintFemaleUpper: [Step] = [
        .init(threshold: 7.4, score: 100), .init(threshold: 7.5, score: 95), .init(threshold: 7.6, score: 90),
        .init(threshold: 7.9, score: 85), .init(threshold: 8.2, score: 80), .init(threshold: 8.4, score: 78),
        .init(threshold: 8.6, score: 76), .init(threshold: 8.8, score: 74), .init(threshold: 9.0, score: 72),
        .init(threshold: 9.2, score: 70), .init(threshold: 9.4, score: 68), .init(threshold: 9.6, score: 66),
        .init(threshold: 9.8, score: 64), .init(threshold: 10.0, score: 62), .init(threshold: 10.2, score: 60),
        .init(threshold: 10.4, score: 50), .init(threshold: 10.6, score: 40), .init(threshold: 10.8, score: 30),
        .init(threshold: 11.0, score: 20), .init(threshold: 11.2, score: 10),
    ]

    // MARK: - 坐位体前屈 (cm)，越大越好

    private static let sitReachMaleLower: [Step] = [
        .init(threshold: 24.9, score: 100), .init(threshold: 23.1, score: 95), .init(threshold: 21.3, score: 90),
        .init(threshold: 19.5, score: 85), .init(threshold: 17.7, score: 80), .init(threshold: 16.3, score: 78),
        .init(threshold: 14.9, score: 76), .init(threshold: 13.5, score: 74), .init(threshold: 12.1, score: 72),
        .init(threshold: 10.7, score: 70), .init(threshold: 9.3, score: 68), .init(threshold: 7.9, score: 66),
        .init(threshold: 6.5, score: 64), .init(threshold: 5.1, score: 62), .init(threshold: 3.7, score: 60),
        .init(threshold: 2.7, score: 50), .init(threshold: 1.7, score: 40), .init(threshold: 0.7, score: 30),
        .init(threshold: -0.3, score: 20), .init(threshold: -1.3, score: 10),
    ]

    private static let sitReachMaleUpper: [Step] = [
        .init(threshold: 25.1, score: 100), .init(threshold: 23.3, score: 95), .init(threshold: 21.5, score: 90),
        .init(threshold: 19.9, score: 85), .init(threshold: 18.2, score: 80), .init(threshold: 16.8, score: 78),
        .init(threshold: 15.4, score: 76), .init(threshold: 14.0, score: 74), .init(threshold: 12.6, score: 72),
        .init(threshold: 11.2, score: 70), .init(threshold: 9.8, score: 68), .init(threshold: 8.4, score: 66),
        .init(threshold: 7.0, score: 64), .init(threshold: 5.6, score: 62), .init(threshold: 4.2, score: 60),
        .init(threshold: 3.2, score: 50), .init(threshold: 2.2, score: 40), .init(threshold: 1.2, score: 30),
        .init(threshold: 0.2, score: 20), .init(threshold: -0.8, score: 10),
    ]

    private static let sitReachFemaleLower: [Step] = [
        .init(threshold: 25.8, score: 100), .init(threshold: 24.0, score: 95), .init(threshold: 22.2, score: 90),
        .init(threshold: 20.6, score: 85), .init(threshold: 19.0, score: 80), .init(threshold: 17.7, score: 78),
        .init(threshold: 16.4, score: 76), .init(threshold: 15.1, score: 74), .init(threshold: 13.8, score: 72),
        .init(threshold: 12.5, score: 70), .init(threshold: 11.2, score: 68), .init(threshold: 9.9, score: 66),
        .init(threshold: 8.6, score: 64), .init(threshold: 7.3, score: 62), .init(threshold: 6.0, score: 60),
        .init(threshold: 5.2, score: 50), .init(threshold: 4.4, score: 40), .init(threshold: 3.6, score: 30),
        .init(threshold: 2.8, score: 20), .init(threshold: 2.0, score: 10),
    ]

    private static let sitReachFemaleUpper: [Step] = [
        .init(threshold: 26.3, score: 100), .init(threshold: 24.4, score: 95), .init(threshold: 22.4, score: 90),
        .init(threshold: 21.0, score: 85), .init(threshold: 19.5, score: 80), .init(threshold: 18.2, score: 78),
        .init(threshold: 16.9, score: 76), .init(threshold: 15.6, score: 74), .init(threshold: 14.3, score: 72),
        .init(threshold: 13.0, score: 70), .init(threshold: 11.7, score: 68), .init(threshold: 10.4, score: 66),
        .init(threshold: 9.1, score: 64), .init(threshold: 7.8, score: 62), .init(threshold: 6.5, score: 60),
        .init(threshold: 5.7, score: 50), .init(threshold: 4.9, score: 40), .init(threshold: 4.1, score: 30),
        .init(threshold: 3.3, score: 20), .init(threshold: 2.5, score: 10),
    ]

    // MARK: - 立定跳远 (cm)，越大越好

    private static let jumpMaleLower: [Step] = [
        .init(threshold: 273, score: 100), .init(threshold: 268, score: 95), .init(threshold: 263, score: 90),
        .init(threshold: 256, score: 85), .init(threshold: 248, score: 80), .init(threshold: 244, score: 78),
        .init(threshold: 240, score: 76), .init(threshold: 236, score: 74), .init(threshold: 232, score: 72),
        .init(threshold: 228, score: 70), .init(threshold: 224, score: 68), .init(threshold: 220, score: 66),
        .init(threshold: 216, score: 64), .init(threshold: 212, score: 62), .init(threshold: 208, score: 60),
        .init(threshold: 203, score: 50), .init(threshold: 198, score: 40), .init(threshold: 193, score: 30),
        .init(threshold: 188, score: 20), .init(threshold: 183, score: 10),
    ]

    private static let jumpMaleUpper: [Step] = [
        .init(threshold: 275, score: 100), .init(threshold: 270, score: 95), .init(threshold: 265, score: 90),
        .init(threshold: 258, score: 85), .init(threshold: 250, score: 80), .init(threshold: 246, score: 78),
        .init(threshold: 242, score: 76), .init(threshold: 238, score: 74), .init(threshold: 234, score: 72),
        .init(threshold: 230, score: 70), .init(threshold: 226, score: 68), .init(threshold: 222, score: 66),
        .init(threshold: 218, score: 64), .init(threshold: 214, score: 62), .init(threshold: 210, score: 60),
        .init(threshold: 205, score: 50), .init(threshold: 200, score: 40), .init(threshold: 195, score: 30),
        .init(threshold: 190, score: 20), .init(threshold: 185, score: 10),
    ]

    private static let jumpFemaleLower: [Step] = [
        .init(threshold: 207, score: 100), .init(threshold: 201, score: 95), .init(threshold: 195, score: 90),
        .init(threshold: 188, score: 85), .init(threshold: 181, score: 80), .init(threshold: 178, score: 78),
        .init(threshold: 175, score: 76), .init(threshold: 172, score: 74), .init(threshold: 169, score: 72),
        .init(threshold: 166, score: 70), .init(threshold: 163, score: 68), .init(threshold: 160, score: 66),
        .init(threshold: 157, score: 64), .init(threshold: 154, score: 62), .init(threshold: 151, score: 60),
        .init(threshold: 146, score: 50), .init(threshold: 141, score: 40), .init(threshold: 136, score: 30),
        .init(threshold: 131, score: 20), .init(threshold: 126, score: 10),
    ]

    private static let jumpFemaleUpper: [Step] = [
        .init(threshold: 208, score: 100), .init(threshold: 202, score: 95), .init(threshold: 196, score: 90),
        .init(threshold: 189, score: 85), .init(threshold: 182, score: 80), .init(threshold: 179, score: 78),
        .init(threshold: 176, score: 76), .init(threshold: 173, score: 74), .init(threshold: 170, score: 72),
        .init(threshold: 167, score: 70), .init(threshold: 164, score: 68), .init(threshold: 161, score: 66),
        .init(threshold: 158, score: 64), .init(threshold: 155, score: 62), .init(threshold: 152, score: 60),
        .init(threshold: 147, score: 50), .init(threshold: 142, score: 40), .init(threshold: 137, score: 30),
        .init(threshold: 132, score: 20), .init(threshold: 127, score: 10),
    ]

    // MARK: - 引体向上 / 1分钟仰卧起坐，越大越好

    private static let pullupMaleLower: [Step] = [
        .init(threshold: 19, score: 100), .init(threshold: 18, score: 95), .init(threshold: 17, score: 90),
        .init(threshold: 16, score: 85), .init(threshold: 15, score: 80), .init(threshold: 14, score: 76),
        .init(threshold: 13, score: 72), .init(threshold: 12, score: 68), .init(threshold: 11, score: 64),
        .init(threshold: 10, score: 60), .init(threshold: 9, score: 50), .init(threshold: 8, score: 40),
        .init(threshold: 7, score: 30), .init(threshold: 6, score: 20), .init(threshold: 5, score: 10),
    ]

    private static let pullupMaleUpper: [Step] = [
        .init(threshold: 20, score: 100), .init(threshold: 19, score: 95), .init(threshold: 18, score: 90),
        .init(threshold: 17, score: 85), .init(threshold: 16, score: 80), .init(threshold: 15, score: 76),
        .init(threshold: 14, score: 72), .init(threshold: 13, score: 68), .init(threshold: 12, score: 64),
        .init(threshold: 11, score: 60), .init(threshold: 10, score: 50), .init(threshold: 9, score: 40),
        .init(threshold: 8, score: 30), .init(threshold: 7, score: 20), .init(threshold: 6, score: 10),
    ]

    private static let situpFemaleLower: [Step] = [
        .init(threshold: 56, score: 100), .init(threshold: 54, score: 95), .init(threshold: 52, score: 90),
        .init(threshold: 49, score: 85), .init(threshold: 46, score: 80), .init(threshold: 44, score: 78),
        .init(threshold: 42, score: 76), .init(threshold: 40, score: 74), .init(threshold: 38, score: 72),
        .init(threshold: 36, score: 70), .init(threshold: 34, score: 68), .init(threshold: 32, score: 66),
        .init(threshold: 30, score: 64), .init(threshold: 28, score: 62), .init(threshold: 26, score: 60),
        .init(threshold: 24, score: 50), .init(threshold: 22, score: 40), .init(threshold: 20, score: 30),
        .init(threshold: 18, score: 20), .init(threshold: 16, score: 10),
    ]

    private static let situpFemaleUpper: [Step] = [
        .init(threshold: 57, score: 100), .init(threshold: 55, score: 95), .init(threshold: 53, score: 90),
        .init(threshold: 50, score: 85), .init(threshold: 47, score: 80), .init(threshold: 45, score: 78),
        .init(threshold: 43, score: 76), .init(threshold: 41, score: 74), .init(threshold: 39, score: 72),
        .init(threshold: 37, score: 70), .init(threshold: 35, score: 68), .init(threshold: 33, score: 66),
        .init(threshold: 31, score: 64), .init(threshold: 29, score: 62), .init(threshold: 27, score: 60),
        .init(threshold: 25, score: 50), .init(threshold: 23, score: 40), .init(threshold: 21, score: 30),
        .init(threshold: 19, score: 20), .init(threshold: 17, score: 10),
    ]

    // MARK: - 1000米跑 / 800米跑 (秒)，越小越好

    private static let run1000MaleLower: [Step] = [
        .init(threshold: 197, score: 100), .init(threshold: 202, score: 95), .init(threshold: 207, score: 90),
        .init(threshold: 214, score: 85), .init(threshold: 222, score: 80), .init(threshold: 227, score: 78),
        .init(threshold: 232, score: 76), .init(threshold: 237, score: 74), .init(threshold: 242, score: 72),
        .init(threshold: 247, score: 70), .init(threshold: 252, score: 68), .init(threshold: 257, score: 66),
        .init(threshold: 262, score: 64), .init(threshold: 267, score: 62), .init(threshold: 272, score: 60),
        .init(threshold: 292, score: 50), .init(threshold: 312, score: 40), .init(threshold: 332, score: 30),
        .init(threshold: 352, score: 20), .init(threshold: 372, score: 10),
    ]

    private static let run1000MaleUpper: [Step] = [
        .init(threshold: 195, score: 100), .init(threshold: 200, score: 95), .init(threshold: 205, score: 90),
        .init(threshold: 212, score: 85), .init(threshold: 220, score: 80), .init(threshold: 225, score: 78),
        .init(threshold: 230, score: 76), .init(threshold: 235, score: 74), .init(threshold: 240, score: 72),
        .init(threshold: 245, score: 70), .init(threshold: 250, score: 68), .init(threshold: 255, score: 66),
        .init(threshold: 260, score: 64), .init(threshold: 265, score: 62), .init(threshold: 270, score: 60),
        .init(threshold: 290, score: 50), .init(threshold: 310, score: 40), .init(threshold: 330, score: 30),
        .init(threshold: 350, score: 20), .init(threshold: 370, score: 10),
    ]

    private static let run800FemaleLower: [Step] = [
        .init(threshold: 198, score: 100), .init(threshold: 203, score: 95), .init(threshold: 208, score: 90),
        .init(threshold: 215, score: 85), .init(threshold: 223, score: 80), .init(threshold: 228, score: 78),
        .init(threshold: 233, score: 76), .init(threshold: 238, score: 74), .init(threshold: 243, score: 72),
        .init(threshold: 248, score: 70), .init(threshold: 253, score: 68), .init(threshold: 258, score: 66),
        .init(threshold: 263, score: 64), .init(threshold: 268, score: 62), .init(threshold: 274, score: 60),
        .init(threshold: 284, score: 50), .init(threshold: 294, score: 40), .init(threshold: 304, score: 30),
        .init(threshold: 314, score: 20), .init(threshold: 324, score: 10),
    ]

    private static let run800FemaleUpper: [Step] = [
        .init(threshold: 196, score: 100), .init(threshold: 201, score: 95), .init(threshold: 206, score: 90),
        .init(threshold: 213, score: 85), .init(threshold: 221, score: 80), .init(threshold: 226, score: 78),
        .init(threshold: 231, score: 76), .init(threshold: 236, score: 74), .init(threshold: 241, score: 72),
        .init(threshold: 246, score: 70), .init(threshold: 251, score: 68), .init(threshold: 256, score: 66),
        .init(threshold: 261, score: 64), .init(threshold: 266, score: 62), .init(threshold: 272, score: 60),
        .init(threshold: 282, score: 50), .init(threshold: 292, score: 40), .init(threshold: 302, score: 30),
        .init(threshold: 312, score: 20), .init(threshold: 322, score: 10),
    ]

    // MARK: - 附加分加分表

    private static let bonusPullupExtra: [Step] = [
        .init(threshold: 10, score: 10), .init(threshold: 9, score: 9), .init(threshold: 8, score: 8),
        .init(threshold: 7, score: 7), .init(threshold: 6, score: 6), .init(threshold: 5, score: 5),
        .init(threshold: 4, score: 4), .init(threshold: 3, score: 3), .init(threshold: 2, score: 2),
        .init(threshold: 1, score: 1),
    ]

    private static let bonusRun1000FasterSec: [Step] = [
        .init(threshold: 35, score: 10), .init(threshold: 32, score: 9), .init(threshold: 29, score: 8),
        .init(threshold: 26, score: 7), .init(threshold: 23, score: 6), .init(threshold: 20, score: 5),
        .init(threshold: 16, score: 4), .init(threshold: 12, score: 3), .init(threshold: 8, score: 2),
        .init(threshold: 4, score: 1),
    ]

    private static let bonusSitupExtra: [Step] = [
        .init(threshold: 13, score: 10), .init(threshold: 12, score: 9), .init(threshold: 11, score: 8),
        .init(threshold: 10, score: 7), .init(threshold: 9, score: 6), .init(threshold: 8, score: 5),
        .init(threshold: 7, score: 4), .init(threshold: 6, score: 3), .init(threshold: 4, score: 2),
        .init(threshold: 2, score: 1),
    ]

    private static let bonusRun800FasterSec: [Step] = [
        .init(threshold: 50, score: 10), .init(threshold: 45, score: 9), .init(threshold: 40, score: 8),
        .init(threshold: 35, score: 7), .init(threshold: 30, score: 6), .init(threshold: 25, score: 5),
        .init(threshold: 20, score: 4), .init(threshold: 15, score: 3), .init(threshold: 10, score: 2),
        .init(threshold: 5, score: 1),
    ]

    // MARK: - Public API

    public static func calculate(_ input: TzcsCalcInput) -> TzcsCalcResult {
        let bmi = computeBmi(heightCm: input.heightCm, weightKg: input.weightKg)
        let upper = input.gradeLevel.isUpperClass

        let bmiItem = buildItem(metric: .bmi, score: bmi.map { scoreBmi($0, gender: input.gender) }, bonus: 0)

        let vitalScore: Int? = input.vitalCapacityMl.flatMap { v in
            guard v > 0 else { return nil }
            let table: [Step]
            switch input.gender {
            case .male: table = upper ? vitalMaleUpper : vitalMaleLower
            case .female: table = upper ? vitalFemaleUpper : vitalFemaleLower
            }
            return scoreHigherBetter(v, table: table)
        }
        let vitalItem = buildItem(metric: .vitalCapacity, score: vitalScore, bonus: 0)

        let sprintScore: Int? = input.sprint50mSec.flatMap { s in
            guard s > 0 else { return nil }
            let table: [Step]
            switch input.gender {
            case .male: table = upper ? sprintMaleUpper : sprintMaleLower
            case .female: table = upper ? sprintFemaleUpper : sprintFemaleLower
            }
            return scoreLowerBetter(s, table: table)
        }
        let sprintItem = buildItem(metric: .sprint50m, score: sprintScore, bonus: 0)

        let sitReachScore: Int? = input.sitAndReachCm.map { cm in
            let table: [Step]
            switch input.gender {
            case .male: table = upper ? sitReachMaleUpper : sitReachMaleLower
            case .female: table = upper ? sitReachFemaleUpper : sitReachFemaleLower
            }
            return scoreHigherBetter(cm, table: table)
        }
        let sitReachItem = buildItem(metric: .sitAndReach, score: sitReachScore, bonus: 0)

        let jumpScore: Int? = input.standingLongJumpCm.flatMap { cm in
            guard cm > 0 else { return nil }
            let table: [Step]
            switch input.gender {
            case .male: table = upper ? jumpMaleUpper : jumpMaleLower
            case .female: table = upper ? jumpFemaleUpper : jumpFemaleLower
            }
            return scoreHigherBetter(cm, table: table)
        }
        let jumpItem = buildItem(metric: .standingLongJump, score: jumpScore, bonus: 0)

        let strengthPair: (Int?, Int) = {
            guard let count = input.strengthCount, count >= 0 else { return (nil, 0) }
            let table: [Step]
            switch input.gender {
            case .male: table = upper ? pullupMaleUpper : pullupMaleLower
            case .female: table = upper ? situpFemaleUpper : situpFemaleLower
            }
            let s = scoreHigherBetter(Double(count), table: table)
            let extra = Double(count) - table[0].threshold
            let b: Int
            if extra > 0 {
                let bonusTable = input.gender == .male ? bonusPullupExtra : bonusSitupExtra
                b = scoreHigherBetter(extra, table: bonusTable)
            } else {
                b = 0
            }
            return (s, b)
        }()
        let strengthItem = buildItem(metric: .strength, score: strengthPair.0, bonus: strengthPair.1)

        let endurancePair: (Int?, Int) = {
            guard let sec = input.enduranceSec, sec > 0 else { return (nil, 0) }
            let table: [Step]
            switch input.gender {
            case .male: table = upper ? run1000MaleUpper : run1000MaleLower
            case .female: table = upper ? run800FemaleUpper : run800FemaleLower
            }
            let s = scoreLowerBetter(Double(sec), table: table)
            let faster = table[0].threshold - Double(sec)
            let b: Int
            if faster > 0 {
                let bonusTable = input.gender == .male ? bonusRun1000FasterSec : bonusRun800FasterSec
                b = scoreHigherBetter(faster, table: bonusTable)
            } else {
                b = 0
            }
            return (s, b)
        }()
        let enduranceItem = buildItem(metric: .endurance, score: endurancePair.0, bonus: endurancePair.1)

        let items = [bmiItem, vitalItem, sprintItem, sitReachItem, jumpItem, strengthItem, enduranceItem]
        let completedCount = items.filter { $0.score != nil }.count
        let standardScore = round1(items.reduce(0.0) { $0 + $1.weightedScore })
        let bonusScore = min(maxTotalBonus, items.reduce(0) { $0 + $1.bonusScore })
        let totalScore = round1(standardScore + Double(bonusScore))
        let rating = completedCount == 0 ? nil : ratingFor(totalScore)

        return TzcsCalcResult(
            bmi: bmi,
            items: items,
            completedCount: completedCount,
            standardScore: standardScore,
            bonusScore: bonusScore,
            totalScore: totalScore,
            rating: rating
        )
    }

    public static func computeBmi(heightCm: Double?, weightKg: Double?) -> Double? {
        guard let h = heightCm, let w = weightKg, h > 0, w > 0 else { return nil }
        let hM = h / 100.0
        return round1(w / (hM * hM))
    }

    public static func scoreBmi(_ bmi: Double, gender: TzcsGender) -> Int {
        let normalMin = gender == .male ? 17.9 : 17.2
        if bmi >= normalMin && bmi <= 23.9 {
            return 100
        } else if bmi < normalMin {
            return 80
        } else if bmi <= 27.9 {
            return 80
        } else {
            return 60
        }
    }

    public static func ratingFor(_ score: Double) -> TzcsRating {
        if score >= 90.0 { return .excellent }
        if score >= 80.0 { return .good }
        if score >= 60.0 { return .pass }
        return .fail
    }

    /// Parses user-entered decimal text (supporting full-width digits/dots/minus and whitespace).
    public static func parseDecimal(_ raw: String) -> Double? {
        let text = normalizeNumericText(raw)
        guard !text.isEmpty, let value = Double(text), value.isFinite else { return nil }
        return value
    }

    /// Parses user-entered integer count (accepting integer-valued decimals like `"15.0"`).
    public static func parseIntCount(_ raw: String) -> Int? {
        let text = normalizeNumericText(raw)
        guard !text.isEmpty else { return nil }
        if let exact = Int(text) { return exact }
        guard let d = Double(text), d.isFinite else { return nil }
        let rounded = Int(d.rounded())
        return abs(d - Double(rounded)) < 1e-6 ? rounded : nil
    }

    /// Converts meter-based height input (e.g. `1.75`) into centimeters (`175.0`).
    public static func normalizeHeightCm(_ value: Double?) -> Double? {
        value.map { v in (1.0...2.5).contains(v) ? round1(v * 100.0) : v }
    }

    /// Converts meter-based standing long jump input (e.g. `2.42`) into centimeters (`242.0`).
    public static func normalizeJumpCm(_ value: Double?) -> Double? {
        value.map { v in (0.5...4.0).contains(v) ? round1(v * 100.0) : v }
    }

    /// Parses endurance run duration text into total seconds.
    /// Supports `3'45"`, `3'45`, `3′45`, `3:45`, `3分45秒`, `3分45.2秒`, `4分`, `4'`, `3.45` (3m45s), `225` / `225 秒`.
    public static func parseEnduranceSeconds(_ raw: String) -> Int? {
        let text = normalizeNumericText(raw)
        guard !text.isEmpty else { return nil }

        // 匹配整分形式：4' / 4分 / 4分整
        if let m = matchGroups(text, pattern: #"^(\d{1,2})\s*['′’分]\s*整?$"#),
            m.count == 1,
            let minVal = Int(m[0]),
            (1...15).contains(minVal)
        {
            return minVal * 60
        }

        // 匹配 m'ss" / m:ss / m分ss.x秒（小数秒按国家标准向上取整）
        if let m = matchGroups(text, pattern: #"^(\d{1,2})\s*['′’分:：]\s*(\d{1,2}(?:\.\d+)?)\s*["″”秒sS]?$"#),
            m.count == 2,
            let minVal = Int(m[0]),
            let secDouble = Double(m[1]),
            secDouble.isFinite
        {
            let secVal = Int(ceil(secDouble - 1e-9))
            if (0...59).contains(secVal), (1...15).contains(minVal) {
                return minVal * 60 + secVal
            }
            if secVal == 60, (1...14).contains(minVal) {
                return (minVal + 1) * 60
            }
            return nil
        }

        // 匹配 3.45 形式
        if let m = matchGroups(text, pattern: #"^(\d{1,2})\.(\d{1,2})$"#),
            m.count == 2,
            let minVal = Int(m[0]),
            let secParsed = Int(m[1])
        {
            let secVal = m[1].count == 1 ? secParsed * 10 : secParsed
            if (0...59).contains(secVal), (1...15).contains(minVal) {
                return minVal * 60 + secVal
            }
            return nil
        }

        // 纯秒数（支持 "225 秒" / "225 s" / "225 S"）
        var stripped = text
        if stripped.hasSuffix("秒") { stripped.removeLast() }
        if stripped.hasSuffix("s") || stripped.hasSuffix("S") { stripped.removeLast() }
        stripped = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        if let secs = Int(stripped), (60...900).contains(secs) {
            return secs
        }
        return nil
    }

    public static func formatEnduranceSeconds(_ totalSeconds: Int) -> String {
        let m = totalSeconds / 60
        let s = totalSeconds % 60
        return String(format: "%d'%02d\"", m, s)
    }

    public static func prefillFromReport(
        _ report: TzcsYearReport,
        fallbackGender: TzcsGender = .male,
        gradeLevel: TzcsGradeLevel = .freshman
    ) -> TzcsCalcInput {
        var detectedGender: TzcsGender?
        var heightCm: Double?
        var weightKg: Double?
        var vitalCapacityMl: Double?
        var sprint50mSec: Double?
        var sitAndReachCm: Double?
        var standingLongJumpCm: Double?
        var strengthCount: Int?
        var enduranceSec: Int?

        for item in report.items {
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let raw = item.rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty { continue }

            if name.contains("身高") && name.contains("体重") {
                let nums = extractAllNumbers(raw)
                if nums.count >= 2 {
                    heightCm = normalizeHeightCm(nums[0])
                    weightKg = nums[1]
                }
            } else if name.contains("身高") && !name.contains("体重") {
                if let v = extractNumber(raw) {
                    heightCm = normalizeHeightCm(v)
                }
            } else if name.contains("体重") && !name.contains("身高") && !name.contains("指数")
                && !name.uppercased().contains("BMI")
            {
                if let v = extractNumber(raw) { weightKg = v }
            } else if name.contains("肺活量") {
                if let v = extractNumber(raw) { vitalCapacityMl = v }
            } else if name.contains("50米") || name.lowercased().contains("50m") {
                if let v = extractNumber(raw) { sprint50mSec = v }
            } else if name.contains("坐位体前屈") {
                if let v = extractNumber(raw) { sitAndReachCm = v }
            } else if name.contains("立定跳远") {
                if let v = extractNumber(raw) {
                    standingLongJumpCm = normalizeJumpCm(v)
                }
            } else if name.contains("引体向上") {
                detectedGender = .male
                if let v = extractNumber(raw) { strengthCount = Int(v.rounded()) }
            } else if name.contains("仰卧起坐") {
                detectedGender = .female
                if let v = extractNumber(raw) { strengthCount = Int(v.rounded()) }
            } else if name.contains("1000米") || name.lowercased().contains("1000m") {
                detectedGender = .male
                if let s = parseEnduranceSeconds(raw) { enduranceSec = s }
            } else if name.contains("800米") || name.lowercased().contains("800m") {
                detectedGender = .female
                if let s = parseEnduranceSeconds(raw) { enduranceSec = s }
            }
        }

        return TzcsCalcInput(
            gender: detectedGender ?? fallbackGender,
            gradeLevel: gradeLevel,
            heightCm: heightCm,
            weightKg: weightKg,
            vitalCapacityMl: vitalCapacityMl,
            sprint50mSec: sprint50mSec,
            sitAndReachCm: sitAndReachCm,
            standingLongJumpCm: standingLongJumpCm,
            strengthCount: strengthCount,
            enduranceSec: enduranceSec
        )
    }

    // MARK: - Private Helpers

    private static func buildItem(metric: TzcsMetric, score: Int?, bonus: Int) -> TzcsCalcItemResult {
        TzcsCalcItemResult(
            metric: metric,
            weight: metric.weight,
            score: score,
            rating: score.map { ratingFor(Double($0)) },
            weightedScore: score.map { Double($0) * metric.weight } ?? 0.0,
            bonusScore: bonus
        )
    }

    private static func scoreHigherBetter(_ value: Double, table: [Step]) -> Int {
        for step in table where value >= step.threshold - 1e-9 {
            return step.score
        }
        return 0
    }

    private static func scoreLowerBetter(_ value: Double, table: [Step]) -> Int {
        for step in table where value <= step.threshold + 1e-9 {
            return step.score
        }
        return 0
    }

    private static func round1(_ value: Double) -> Double {
        (value * 10.0).rounded() / 10.0
    }

    private static func matchGroups(_ text: String, pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        return (1..<match.numberOfRanges).compactMap { idx in
            let r = match.range(at: idx)
            guard r.location != NSNotFound else { return nil }
            return ns.substring(with: r)
        }
    }

    private static func extractNumber(_ raw: String) -> Double? {
        let normalized = normalizeNumericText(raw)
        guard let regex = try? NSRegularExpression(pattern: #"-?\d+(?:\.\d+)?"#) else { return nil }
        let ns = normalized as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: normalized, range: range) else { return nil }
        return Double(ns.substring(with: match.range))
    }

    private static func extractAllNumbers(_ raw: String) -> [Double] {
        let normalized = normalizeNumericText(raw)
        guard let regex = try? NSRegularExpression(pattern: #"-?\d+(?:\.\d+)?"#) else { return [] }
        let ns = normalized as NSString
        let range = NSRange(location: 0, length: ns.length)
        return regex.matches(in: normalized, range: range).compactMap { match in
            Double(ns.substring(with: match.range))
        }
    }

    private static func normalizeNumericText(_ raw: String) -> String {
        var result = ""
        result.reserveCapacity(raw.count)
        for ch in raw.trimmingCharacters(in: .whitespacesAndNewlines) {
            switch ch {
            case "０"..."９":
                if let scalar = ch.unicodeScalars.first,
                    let zeroScalar = UnicodeScalar("０").value as UInt32?,
                    let asciiZero = UnicodeScalar(48 + (scalar.value - zeroScalar))
                {
                    result.append(Character(asciiZero))
                } else {
                    result.append(ch)
                }
            case "．", "。":
                result.append(".")
            case "－", "−", "—":
                result.append("-")
            case "：":
                result.append(":")
            default:
                result.append(ch)
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
