import Foundation
import Testing
@testable import GokeCore

@Suite("TzcsGraduation & TzcsCalculator Updates")
struct TzcsGraduationAndCalcUpdatesTests {
    @Test("inferEntryYear parses 10-digit undergraduate student numbers")
    func inferEntryYear() {
        #expect(TzcsGraduationEstimator.inferEntryYear("3122001234") == 2022)
        #expect(TzcsGraduationEstimator.inferEntryYear("3223005678") == 2023)
        #expect(TzcsGraduationEstimator.inferEntryYear("2122001234") == nil)
        #expect(TzcsGraduationEstimator.inferEntryYear("31220012") == nil)
        #expect(TzcsGraduationEstimator.inferEntryYear(nil) == nil)
    }

    @Test("scoresFromReports aligns by student entry year with gaps")
    func scoresFromReportsAlignment() {
        let reports = [
            TzcsYearReport(year: 2022, studentNo: "3122001234", totalScore: "75.5"),
            TzcsYearReport(year: 2024, studentNo: "3122001234", totalScore: "82.0"),
        ]
        let slots = TzcsGraduationEstimator.scoresFromReports(reports)
        #expect(slots == [75.5, nil, 82.0, nil])
    }

    @Test("estimate covers noData, final tiers, and in-progress risk tiers")
    func estimateStatuses() {
        let empty = TzcsGraduationEstimator.estimate([nil, nil, nil, nil])
        #expect(empty.status == .noData)
        #expect(empty.neededPerRemainingForGrad == 50.0)
        #expect(empty.neededPerRemainingForPass == 60.0)

        let excellent = TzcsGraduationEstimator.estimate([90.0, 92.0, 88.0, 94.0])
        #expect(excellent.status == .finalExcellent)
        #expect(excellent.finalScore == 92.0)

        let gradOnly = TzcsGraduationEstimator.estimate([50.0, 50.0, 50.0, 56.0])
        #expect(gradOnly.status == .finalGradOnly)
        #expect(gradOnly.finalScore == 53.0)

        let fail = TzcsGraduationEstimator.estimate([40.0, 40.0, 40.0, 50.0])
        #expect(fail.status == .finalFail)
        #expect(fail.finalScore == 45.0)

        let seniorOnly = TzcsGraduationEstimator.estimate([80.0, 80.0, 80.0, nil])
        #expect(seniorOnly.isOnlySeniorRemaining == true)
        #expect(seniorOnly.status == .comfortable)
        #expect(seniorOnly.neededPerRemainingForGrad == 20.0)
        #expect(seniorOnly.neededSeniorIfKeepPaceForGrad == 20.0)
        #expect(seniorOnly.neededSeniorIfKeepPaceForPass == 40.0)

        let safe = TzcsGraduationEstimator.estimate([100.0, 100.0, 100.0, nil])
        #expect(safe.status == .safeGraduated)
        #expect(safe.neededPerRemainingForGrad == 0.0)
    }

    @Test("estimate distinguishes moderate, highRisk, and critical")
    func estimateRiskBoundaries() {
        // 3 lower years = 0 -> senior needs 100.0 -> highRisk
        let highRisk = TzcsGraduationEstimator.estimate([0.0, 0.0, 0.0, nil])
        #expect(highRisk.neededPerRemainingForGrad == 100.0)
        #expect(highRisk.status == .highRisk)

        // 2 lower years + senior = 40 -> remaining 1 lower year (weight 1/6) needs (50 - 20) / (1/6) = 180 -> critical
        let critical = TzcsGraduationEstimator.estimate([0.0, 0.0, nil, 40.0])
        #expect(critical.status == .critical)
        #expect(critical.neededPerRemainingForGrad > 100.0)

        // 3 lower years = 30 -> secured = 15 -> senior needs 70 -> moderate
        let moderate = TzcsGraduationEstimator.estimate([30.0, 30.0, 30.0, nil])
        #expect(moderate.neededPerRemainingForGrad == 70.0)
        #expect(moderate.status == .moderate)
    }

    @Test("TzcsCalculator female 800m 10-50pt thresholds match 1ebf2fb")
    func female800mUpdatedThresholds() {
        let lower50 = TzcsCalculator.calculate(
            TzcsCalcInput(gender: .female, gradeLevel: .freshman, enduranceSec: 284)
        )
        let lower10 = TzcsCalculator.calculate(
            TzcsCalcInput(gender: .female, gradeLevel: .freshman, enduranceSec: 324)
        )
        let lower0 = TzcsCalculator.calculate(
            TzcsCalcInput(gender: .female, gradeLevel: .freshman, enduranceSec: 325)
        )
        #expect(lower50.items.first(where: { $0.metric == .endurance })?.score == 50)
        #expect(lower10.items.first(where: { $0.metric == .endurance })?.score == 10)
        #expect(lower0.items.first(where: { $0.metric == .endurance })?.score == 0)

        let upper50 = TzcsCalculator.calculate(
            TzcsCalcInput(gender: .female, gradeLevel: .junior, enduranceSec: 282)
        )
        let upper10 = TzcsCalculator.calculate(
            TzcsCalcInput(gender: .female, gradeLevel: .junior, enduranceSec: 322)
        )
        let upper0 = TzcsCalculator.calculate(
            TzcsCalcInput(gender: .female, gradeLevel: .junior, enduranceSec: 323)
        )
        #expect(upper50.items.first(where: { $0.metric == .endurance })?.score == 50)
        #expect(upper10.items.first(where: { $0.metric == .endurance })?.score == 10)
        #expect(upper0.items.first(where: { $0.metric == .endurance })?.score == 0)
    }

    @Test("TzcsCalculator numeric parsers, normalizers, and endurance formats")
    func calculatorParsersAndNormalizers() {
        #expect(TzcsCalculator.parseDecimal("１７５．５") == 175.5)
        #expect(TzcsCalculator.parseDecimal("－２。5") == -2.5)
        #expect(TzcsCalculator.parseIntCount("15.0") == 15)
        #expect(TzcsCalculator.parseIntCount("15.3") == nil)
        #expect(TzcsCalculator.normalizeHeightCm(1.75) == 175.0)
        #expect(TzcsCalculator.normalizeHeightCm(175.0) == 175.0)
        #expect(TzcsCalculator.normalizeJumpCm(2.42) == 242.0)
        #expect(TzcsCalculator.normalizeJumpCm(242.0) == 242.0)

        #expect(TzcsCalculator.parseEnduranceSeconds("4'") == 240)
        #expect(TzcsCalculator.parseEnduranceSeconds("4分") == 240)
        #expect(TzcsCalculator.parseEnduranceSeconds("4分整") == 240)
        #expect(TzcsCalculator.parseEnduranceSeconds("3分45.2秒") == 226)
        #expect(TzcsCalculator.parseEnduranceSeconds("3'59.4\"") == 240)
        #expect(TzcsCalculator.parseEnduranceSeconds("225 秒") == 225)
        #expect(TzcsCalculator.parseEnduranceSeconds("３：４５") == 225)

        let report = TzcsYearReport(
            year: 2025,
            items: [
                TzcsItem(name: "身高/体重", rawValue: "1.76m / 66.5kg"),
                TzcsItem(name: "立定跳远", rawValue: "2.35"),
            ]
        )
        let prefill = TzcsCalculator.prefillFromReport(report)
        #expect(prefill.heightCm == 176.0)
        #expect(prefill.weightKg == 66.5)
        #expect(prefill.standingLongJumpCm == 235.0)
    }
}
