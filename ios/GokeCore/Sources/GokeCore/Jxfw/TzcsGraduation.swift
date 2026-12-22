import Foundation

// MARK: - Physical Fitness Test Graduation Estimator (matches `core/jxfw/TzcsGraduation.kt`)

/// Graduation physical test assessment status under the 2014 National Student Physical Health Standard:
/// `graduationScore = average(freshman, sophomore, junior) * 0.5 + senior * 0.5`
/// (`>= 50.0` to graduate, `>= 60.0` pass, `>= 80.0` good, `>= 90.0` excellent).
public enum TzcsGraduationStatus: String, Sendable, Hashable, Codable {
    /// No valid yearly score recorded yet.
    case noData
    /// All 4 years recorded: excellent (`>= 90`).
    case finalExcellent
    /// All 4 years recorded: good (`>= 80`).
    case finalGood
    /// All 4 years recorded: pass (`>= 60`).
    case finalPass
    /// All 4 years recorded: met graduation line (`>= 50`) but below pass (`< 60`).
    case finalGradOnly
    /// All 4 years recorded: below graduation line (`< 50`).
    case finalFail
    /// Secured weighted progress already `>= 50.0`; graduation guaranteed even with 0 in remaining years.
    case safeGraduated
    /// Remaining years need average `<= 60.0` to graduate.
    case comfortable
    /// Remaining years need average in `(60.0, 80.0]` to graduate.
    case moderate
    /// Remaining years need average in `(80.0, 100.0]` to graduate.
    case highRisk
    /// Remaining years need average `> 100.0` (requires bonus points or difficult to recover).
    case critical
}

/// Physical test graduation score estimate across the 4 undergraduate years.
public struct TzcsGraduationEstimate: Sendable, Hashable, Codable {
    /// Four yearly slots `[freshman, sophomore, junior, senior]`, `nil` when unrecorded.
    public let yearScores: [Double?]
    /// Number of recorded years (`0...4`).
    public let recordedCount: Int
    /// Number of remaining years (`0...4`).
    public let remainingCount: Int
    /// Arithmetic mean of recorded lower-year scores (freshman–junior), or `nil` if none.
    public let lowerAvg: Double?
    /// Recorded senior year score, or `nil` if unrecorded.
    public let seniorScore: Double?
    /// Weighted graduation score already locked in by recorded years.
    public let currentWeightedProgress: Double
    /// Final graduation score when all 4 years are recorded; otherwise `nil`.
    public let finalScore: Double?
    /// Average score needed across remaining years to reach `50.0` graduation threshold (`0.0` if already met/done).
    public let neededPerRemainingForGrad: Double
    /// Average score needed across remaining years to reach `60.0` pass threshold (`0.0` if already met/done).
    public let neededPerRemainingForPass: Double
    /// Senior score needed to graduate if remaining lower years maintain current `lowerAvg` (`nil` if senior recorded or no lower scores).
    public let neededSeniorIfKeepPaceForGrad: Double?
    /// Senior score needed to pass if remaining lower years maintain current `lowerAvg` (`nil` if senior recorded or no lower scores).
    public let neededSeniorIfKeepPaceForPass: Double?
    /// Overall assessment status for UI copy & color mapping.
    public let status: TzcsGraduationStatus

    /// `true` when only the senior-year physical test remains.
    public var isOnlySeniorRemaining: Bool {
        remainingCount == 1 && seniorScore == nil
    }

    public init(
        yearScores: [Double?],
        recordedCount: Int,
        remainingCount: Int,
        lowerAvg: Double?,
        seniorScore: Double?,
        currentWeightedProgress: Double,
        finalScore: Double?,
        neededPerRemainingForGrad: Double,
        neededPerRemainingForPass: Double,
        neededSeniorIfKeepPaceForGrad: Double?,
        neededSeniorIfKeepPaceForPass: Double?,
        status: TzcsGraduationStatus
    ) {
        self.yearScores = yearScores
        self.recordedCount = recordedCount
        self.remainingCount = remainingCount
        self.lowerAvg = lowerAvg
        self.seniorScore = seniorScore
        self.currentWeightedProgress = currentWeightedProgress
        self.finalScore = finalScore
        self.neededPerRemainingForGrad = neededPerRemainingForGrad
        self.neededPerRemainingForPass = neededPerRemainingForPass
        self.neededSeniorIfKeepPaceForGrad = neededSeniorIfKeepPaceForGrad
        self.neededSeniorIfKeepPaceForPass = neededSeniorIfKeepPaceForPass
        self.status = status
    }
}

/// Pure graduation physical test score estimator.
public enum TzcsGraduationEstimator {
    public static let graduationThreshold: Double = 50.0
    public static let passThreshold: Double = 60.0
    public static let goodThreshold: Double = 80.0
    public static let excellentThreshold: Double = 90.0

    /// Maps fetched yearly reports to `[freshman, sophomore, junior, senior]` slots.
    /// Aligns by inferred entry year from 10-digit student ID when possible; otherwise fills
    /// slots sequentially in ascending year order (up to the most recent 4 years).
    public static func scoresFromReports(
        _ reports: [TzcsYearReport],
        studentNo: String? = nil
    ) -> [Double?] {
        let valid: [(year: Int, score: Double)] = reports.compactMap { r in
            let trimmed = r.totalScore.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let s = Double(trimmed), s.isFinite, s > 0.0 else { return nil }
            return (r.year, s)
        }.sorted { $0.year < $1.year }

        if valid.isEmpty {
            return [nil, nil, nil, nil]
        }

        var slots: [Double?] = [nil, nil, nil, nil]
        let resolvedNo =
            studentNo
            ?? reports.first {
                !$0.studentNo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }?.studentNo
        if let entryYear = inferEntryYear(resolvedNo),
            valid.allSatisfy({ (0...3).contains($0.year - entryYear) })
        {
            for (y, score) in valid {
                slots[y - entryYear] = score
            }
            return slots
        }

        let recent = Array(valid.suffix(4))
        for (idx, item) in recent.enumerated() {
            slots[idx] = item.score
        }
        return slots
    }

    /// Computes graduation score estimate and status from 4 yearly slots `[freshman, sophomore, junior, senior]`.
    public static func estimate(_ rawYearScores: [Double?]) -> TzcsGraduationEstimate {
        let slots: [Double?] = (0..<4).map { i in
            guard i < rawYearScores.count, let v = rawYearScores[i], v.isFinite, v >= 0.0 else {
                return nil
            }
            return v
        }
        let recordedLower = slots[0..<3].compactMap { $0 }
        let senior = slots[3]

        let recordedCount = recordedLower.count + (senior != nil ? 1 : 0)
        let remainingLowerCount = 3 - recordedLower.count
        let remainingCount = 4 - recordedCount
        let lowerAvg: Double? =
            recordedLower.isEmpty
            ? nil
            : round1(recordedLower.reduce(0.0, +) / Double(recordedLower.count))

        let securedRaw =
            0.5 * (recordedLower.reduce(0.0, +) / 3.0) + (senior.map { 0.5 * $0 } ?? 0.0)
        let currentWeightedProgress = round1(securedRaw)

        if recordedCount == 0 {
            return TzcsGraduationEstimate(
                yearScores: slots,
                recordedCount: 0,
                remainingCount: 4,
                lowerAvg: nil,
                seniorScore: nil,
                currentWeightedProgress: 0.0,
                finalScore: nil,
                neededPerRemainingForGrad: graduationThreshold,
                neededPerRemainingForPass: passThreshold,
                neededSeniorIfKeepPaceForGrad: nil,
                neededSeniorIfKeepPaceForPass: nil,
                status: .noData
            )
        }

        if remainingCount == 0, let senior {
            let lowerMean = recordedLower.reduce(0.0, +) / Double(recordedLower.count)
            let finalScore = round1(0.5 * lowerMean + 0.5 * senior)
            let status: TzcsGraduationStatus
            if finalScore >= excellentThreshold {
                status = .finalExcellent
            } else if finalScore >= goodThreshold {
                status = .finalGood
            } else if finalScore >= passThreshold {
                status = .finalPass
            } else if finalScore >= graduationThreshold {
                status = .finalGradOnly
            } else {
                status = .finalFail
            }
            return TzcsGraduationEstimate(
                yearScores: slots,
                recordedCount: 4,
                remainingCount: 0,
                lowerAvg: lowerAvg,
                seniorScore: round1(senior),
                currentWeightedProgress: finalScore,
                finalScore: finalScore,
                neededPerRemainingForGrad: 0.0,
                neededPerRemainingForPass: 0.0,
                neededSeniorIfKeepPaceForGrad: nil,
                neededSeniorIfKeepPaceForPass: nil,
                status: status
            )
        }

        let remainingWeight =
            0.5 * (Double(remainingLowerCount) / 3.0) + (senior == nil ? 0.5 : 0.0)

        let neededGrad: Double
        if securedRaw >= graduationThreshold - 1e-9 {
            neededGrad = 0.0
        } else {
            neededGrad = round1Ceil(max(0.0, (graduationThreshold - securedRaw) / remainingWeight))
        }

        let neededPass: Double
        if securedRaw >= passThreshold - 1e-9 {
            neededPass = 0.0
        } else {
            neededPass = round1Ceil(max(0.0, (passThreshold - securedRaw) / remainingWeight))
        }

        let keepPaceSeniorGrad: Double?
        let keepPaceSeniorPass: Double?
        if senior == nil && !recordedLower.isEmpty {
            let projectedLowerAvg = recordedLower.reduce(0.0, +) / Double(recordedLower.count)
            keepPaceSeniorGrad = round1Ceil(max(0.0, 2.0 * graduationThreshold - projectedLowerAvg))
            keepPaceSeniorPass = round1Ceil(max(0.0, 2.0 * passThreshold - projectedLowerAvg))
        } else {
            keepPaceSeniorGrad = nil
            keepPaceSeniorPass = nil
        }

        let status: TzcsGraduationStatus
        if securedRaw >= graduationThreshold - 1e-9 {
            status = .safeGraduated
        } else if neededGrad <= passThreshold + 1e-9 {
            status = .comfortable
        } else if neededGrad <= goodThreshold + 1e-9 {
            status = .moderate
        } else if neededGrad <= 100.0 + 1e-9 {
            status = .highRisk
        } else {
            status = .critical
        }

        return TzcsGraduationEstimate(
            yearScores: slots,
            recordedCount: recordedCount,
            remainingCount: remainingCount,
            lowerAvg: lowerAvg,
            seniorScore: senior.map(round1),
            currentWeightedProgress: currentWeightedProgress,
            finalScore: nil,
            neededPerRemainingForGrad: neededGrad,
            neededPerRemainingForPass: neededPass,
            neededSeniorIfKeepPaceForGrad: keepPaceSeniorGrad,
            neededSeniorIfKeepPaceForPass: keepPaceSeniorPass,
            status: status
        )
    }

    /// Infers entry year from a 10-digit undergraduate student ID (e.g. `3122001234` -> `2022`).
    public static func inferEntryYear(_ studentNo: String?) -> Int? {
        let cleaned = studentNo?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard cleaned.count == 10,
            cleaned.allSatisfy(\.isASCII),
            cleaned.allSatisfy(\.isNumber),
            cleaned.hasPrefix("31") || cleaned.hasPrefix("32")
        else {
            return nil
        }
        let start = cleaned.index(cleaned.startIndex, offsetBy: 2)
        let end = cleaned.index(cleaned.startIndex, offsetBy: 4)
        guard let yy = Int(cleaned[start..<end]) else { return nil }
        let year = 2000 + yy
        return (2015...2040).contains(year) ? year : nil
    }

    private static func round1(_ v: Double) -> Double {
        (v * 10.0).rounded() / 10.0
    }

    private static func round1Ceil(_ v: Double) -> Double {
        ceil(v * 10.0 - 1e-9) / 10.0
    }
}
