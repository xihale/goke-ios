import Foundation
import Testing
@testable import GokeCore

@Suite("TzcsCalculator (2014 National Physical Test Standard)")
struct TzcsCalculatorTests {
    @Test("Empty input returns zero score and nil rating")
    func emptyInput() {
        let result = TzcsCalculator.calculate(TzcsCalcInput())
        #expect(result.bmi == nil)
        #expect(result.completedCount == 0)
        #expect(result.standardScore == 0.0)
        #expect(result.bonusScore == 0)
        #expect(result.totalScore == 0.0)
        #expect(result.rating == nil)
        #expect(result.items.count == 7)
    }

    @Test("BMI scoring matches male and female thresholds")
    func bmiThresholds() {
        #expect(TzcsCalculator.scoreBmi(17.8, gender: .male) == 80)
        #expect(TzcsCalculator.scoreBmi(17.9, gender: .male) == 100)
        #expect(TzcsCalculator.scoreBmi(23.9, gender: .male) == 100)
        #expect(TzcsCalculator.scoreBmi(24.0, gender: .male) == 80)
        #expect(TzcsCalculator.scoreBmi(27.9, gender: .male) == 80)
        #expect(TzcsCalculator.scoreBmi(28.0, gender: .male) == 60)

        #expect(TzcsCalculator.scoreBmi(17.1, gender: .female) == 80)
        #expect(TzcsCalculator.scoreBmi(17.2, gender: .female) == 100)
        #expect(TzcsCalculator.scoreBmi(23.9, gender: .female) == 100)
        #expect(TzcsCalculator.scoreBmi(24.0, gender: .female) == 80)
        #expect(TzcsCalculator.scoreBmi(28.0, gender: .female) == 60)
    }

    @Test("Male freshman perfect standard score equals 100 with zero bonus")
    func maleFreshmanPerfect() {
        let input = TzcsCalcInput(
            gender: .male,
            gradeLevel: .freshman,
            heightCm: 175.0,
            weightKg: 65.0,
            vitalCapacityMl: 5040.0,
            sprint50mSec: 6.7,
            sitAndReachCm: 24.9,
            standingLongJumpCm: 273.0,
            strengthCount: 19,
            enduranceSec: 197
        )
        let result = TzcsCalculator.calculate(input)
        #expect(result.bmi == 21.2)
        #expect(result.completedCount == 7)
        #expect(result.standardScore == 100.0)
        #expect(result.bonusScore == 0)
        #expect(result.totalScore == 100.0)
        #expect(result.rating == .excellent)
    }

    @Test("Male junior upper-class thresholds are stricter than freshman")
    func maleJuniorStricter() {
        let input = TzcsCalcInput(
            gender: .male,
            gradeLevel: .junior,
            heightCm: 175.0,
            weightKg: 65.0,
            vitalCapacityMl: 5040.0,
            sprint50mSec: 6.7,
            sitAndReachCm: 24.9,
            standingLongJumpCm: 273.0,
            strengthCount: 19,
            enduranceSec: 197
        )
        let result = TzcsCalculator.calculate(input)
        #expect(result.standardScore == 95.8)
        #expect(result.bonusScore == 0)
        #expect(result.rating == .excellent)
    }

    @Test("Male maximum bonus caps at +20 for total 120")
    func maleMaxBonus() {
        let input = TzcsCalcInput(
            gender: .male,
            gradeLevel: .sophomore,
            heightCm: 175.0,
            weightKg: 65.0,
            vitalCapacityMl: 5500.0,
            sprint50mSec: 6.2,
            sitAndReachCm: 26.0,
            standingLongJumpCm: 280.0,
            strengthCount: 32,
            enduranceSec: 160
        )
        let result = TzcsCalculator.calculate(input)
        #expect(result.standardScore == 100.0)
        #expect(result.bonusScore == 20)
        #expect(result.totalScore == 120.0)
        #expect(result.rating == .excellent)
    }

    @Test("Female senior partial bonus and good rating")
    func femaleSeniorPartialBonus() {
        let input = TzcsCalcInput(
            gender: .female,
            gradeLevel: .senior,
            heightCm: 165.0,
            weightKg: 55.0,
            vitalCapacityMl: 2550.0,
            sprint50mSec: 9.2,
            sitAndReachCm: 13.0,
            standingLongJumpCm: 167.0,
            strengthCount: 61,
            enduranceSec: 186
        )
        let result = TzcsCalculator.calculate(input)
        #expect(result.standardScore == 83.5)
        #expect(result.bonusScore == 4)
        #expect(result.totalScore == 87.5)
        #expect(result.rating == .good)
    }

    @Test("Endurance time parser supports multiple formats")
    func enduranceParsing() {
        #expect(TzcsCalculator.parseEnduranceSeconds("3'45\"") == 225)
        #expect(TzcsCalculator.parseEnduranceSeconds("3'45") == 225)
        #expect(TzcsCalculator.parseEnduranceSeconds("3:45") == 225)
        #expect(TzcsCalculator.parseEnduranceSeconds("3分45秒") == 225)
        #expect(TzcsCalculator.parseEnduranceSeconds("3.45") == 225)
        #expect(TzcsCalculator.parseEnduranceSeconds("225") == 225)
        #expect(TzcsCalculator.formatEnduranceSeconds(225) == "3'45\"")
        #expect(TzcsCalculator.formatEnduranceSeconds(245) == "4'05\"")
        #expect(TzcsCalculator.parseEnduranceSeconds("3'65") == nil)
        #expect(TzcsCalculator.parseEnduranceSeconds("abc") == nil)
    }

    @Test("prefillFromReport extracts raw values and detects gender")
    func prefillReport() {
        let report = TzcsYearReport(
            year: 2025,
            items: [
                TzcsItem(name: "身高", rawValue: "176.5cm"),
                TzcsItem(name: "体重", rawValue: "68.0kg"),
                TzcsItem(name: "肺活量", rawValue: "4500"),
                TzcsItem(name: "50米跑", rawValue: "7.2"),
                TzcsItem(name: "坐位体前屈", rawValue: "14.5"),
                TzcsItem(name: "立定跳远", rawValue: "2.42"),
                TzcsItem(name: "引体向上", rawValue: "14"),
                TzcsItem(name: "1000米跑", rawValue: "3'50\""),
            ]
        )
        let prefilled = TzcsCalculator.prefillFromReport(report, fallbackGender: .female)
        #expect(prefilled.gender == .male)
        #expect(prefilled.heightCm == 176.5)
        #expect(prefilled.weightKg == 68.0)
        #expect(prefilled.vitalCapacityMl == 4500.0)
        #expect(prefilled.sprint50mSec == 7.2)
        #expect(prefilled.sitAndReachCm == 14.5)
        #expect(prefilled.standingLongJumpCm == 242.0)
        #expect(prefilled.strengthCount == 14)
        #expect(prefilled.enduranceSec == 230)
    }
}
