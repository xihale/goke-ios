import Foundation
import GokeCore
import GokeShared
import SwiftUI

// MARK: - PhysicalTestHubView (Wraps PhysicalTestView + Calculator segment)

/// 「体测成绩」容器页：顶部提供「成绩查询」与「计算器」分段切换。
/// 计算器无需登录体测平台即可直接使用；已缓存成绩时支持一键「从当前成绩填入」。
public struct PhysicalTestHubView: View {
    private enum Mode: String, CaseIterable {
        case scores = "成绩查询"
        case calculator = "计算器"
    }

    @State private var mode: Mode = .scores

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            Picker("体测模式", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, GokeSpacing.md)
            .padding(.vertical, GokeSpacing.xs)

            switch mode {
            case .scores:
                PhysicalTestView()
            case .calculator:
                PhysicalTestCalculatorView()
            }
        }
        .navigationTitle("体测成绩")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .tabBar)
        #endif
    }
}

// MARK: - PhysicalTestCalculatorView (2014 National Standard Calculator)

public struct PhysicalTestCalculatorView: View {
    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme

    @State private var gender: TzcsGender = .male
    @State private var gradeLevel: TzcsGradeLevel = .freshman
    @State private var heightText: String = ""
    @State private var weightText: String = ""
    @State private var vitalText: String = ""
    @State private var sprintText: String = ""
    @State private var sitReachText: String = ""
    @State private var jumpText: String = ""
    @State private var strengthText: String = ""
    @State private var enduranceText: String = ""
    @State private var latestReport: TzcsYearReport?
    @State private var cachedReports: [TzcsYearReport] = []

    public init() {}

    private var calcInput: TzcsCalcInput {
        TzcsCalcInput(
            gender: gender,
            gradeLevel: gradeLevel,
            heightCm: TzcsCalculator.normalizeHeightCm(TzcsCalculator.parseDecimal(heightText)),
            weightKg: TzcsCalculator.parseDecimal(weightText),
            vitalCapacityMl: TzcsCalculator.parseDecimal(vitalText),
            sprint50mSec: TzcsCalculator.parseDecimal(sprintText),
            sitAndReachCm: TzcsCalculator.parseDecimal(sitReachText),
            standingLongJumpCm: TzcsCalculator.normalizeJumpCm(TzcsCalculator.parseDecimal(jumpText)),
            strengthCount: TzcsCalculator.parseIntCount(strengthText),
            enduranceSec: TzcsCalculator.parseEnduranceSeconds(enduranceText)
        )
    }

    private var result: TzcsCalcResult {
        TzcsCalculator.calculate(calcInput)
    }

    private var graduationEstimate: TzcsGraduationEstimate {
        var slots = TzcsGraduationEstimator.scoresFromReports(cachedReports)
        if result.completedCount > 0 {
            if let firstEmpty = slots.firstIndex(where: { $0 == nil }) {
                slots[firstEmpty] = result.totalScore
            } else {
                slots[3] = result.totalScore
            }
        }
        return TzcsGraduationEstimator.estimate(slots)
    }

    private var hasAnyInput: Bool {
        ![heightText, weightText, vitalText, sprintText, sitReachText, jumpText, strengthText, enduranceText]
            .allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    public var body: some View {
        Form {
            summarySection
            if graduationEstimate.status != .noData {
                TzcsGraduationBannerSection(
                    estimate: graduationEstimate,
                    isCalculatorPreview: result.completedCount > 0
                )
            }
            profileSection
            bodySection
            metricsSection
        }
        .scrollDismissesKeyboard(.interactively)
        .gokeKeyboardDoneToolbar()
        .task {
            loadLatestCachedReport()
        }
    }

    private var summarySection: some View {
        Section {
            VStack(alignment: .leading, spacing: GokeSpacing.xs) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("预估总分")
                            .font(.subheadline)
                            .foregroundStyle(theme.muted)
                        HStack(spacing: GokeSpacing.sm) {
                            Text(result.completedCount > 0 ? "\(Self.formatDecimal(result.totalScore)) 分" : "—")
                                .font(.system(.title, design: .rounded, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(theme.ink)
                            if let rating = result.rating {
                                Text(rating.displayName)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(ratingColor(rating).opacity(0.14), in: Capsule())
                                    .foregroundStyle(ratingColor(rating))
                            }
                        }
                    }
                    Spacer()
                    if hasAnyInput {
                        Button("清空", role: .destructive) {
                            clearAll()
                        }
                        .font(.subheadline)
                    }
                }

                Text(
                    "标准分 \(Self.formatDecimal(result.standardScore)) · 附加分 +\(result.bonusScore) · 已填 \(result.completedCount) / 7 项"
                )
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(theme.muted)

                if let report = latestReport, TzcsParse.hasRecordedScores(report) {
                    Button {
                        applyPrefill(from: report)
                    } label: {
                        Label("从当前成绩填入（\(report.year) 学年）", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .padding(.top, GokeSpacing.xs)
                }
            }
            .padding(.vertical, 4)
        } footer: {
            Text("依据《国家学生体质健康标准（2014年修订）》大学版，大一/大二与大三/大四分档计分，附加分上限 +20 分。")
        }
    }

    private var profileSection: some View {
        Section("基本档位") {
            Picker("性别", selection: $gender) {
                ForEach(TzcsGender.allCases, id: \.self) { item in
                    Text(item.displayName).tag(item)
                }
            }
            .pickerStyle(.segmented)

            Picker("年级", selection: $gradeLevel) {
                ForEach(TzcsGradeLevel.allCases, id: \.self) { level in
                    Text(level.displayName).tag(level)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private var bodySection: some View {
        Section {
            metricField(title: "身高 (cm)", placeholder: "如 175", text: $heightText, decimal: true)
            metricField(title: "体重 (kg)", placeholder: "如 65", text: $weightText, decimal: true)
            if let bmi = result.bmi, let bmiItem = itemResult(.bmi) {
                LabeledContent("BMI") {
                    HStack(spacing: GokeSpacing.xs) {
                        Text(Self.formatDecimal(bmi))
                            .monospacedDigit()
                            .foregroundStyle(theme.ink)
                        itemBadge(bmiItem)
                    }
                }
            }
        } header: {
            Text("身体形态 · BMI（15%）")
        }
    }

    private var metricsSection: some View {
        Section("体测项目") {
            metricRow(
                title: "肺活量 (ml) · 15%",
                placeholder: "如 4500",
                text: $vitalText,
                decimal: true,
                item: itemResult(.vitalCapacity)
            )
            metricRow(
                title: "50米跑 (秒) · 20%",
                placeholder: "如 7.2",
                text: $sprintText,
                decimal: true,
                item: itemResult(.sprint50m)
            )
            metricRow(
                title: "坐位体前屈 (cm) · 10%",
                placeholder: "如 16.5",
                text: $sitReachText,
                decimal: true,
                item: itemResult(.sitAndReach)
            )
            metricRow(
                title: "立定跳远 (cm) · 10%",
                placeholder: "如 240",
                text: $jumpText,
                decimal: true,
                item: itemResult(.standingLongJump)
            )
            metricRow(
                title: gender == .male ? "引体向上 (次) · 10%" : "1分钟仰卧起坐 (次) · 10%",
                placeholder: gender == .male ? "如 15" : "如 45",
                text: $strengthText,
                decimal: false,
                item: itemResult(.strength)
            )
            metricRow(
                title: gender == .male ? "1000米跑 (分'秒) · 20%" : "800米跑 (分'秒) · 20%",
                placeholder: "如 3'45",
                text: $enduranceText,
                decimal: false,
                useNumericPad: false,
                item: itemResult(.endurance)
            )
        }
    }

    @ViewBuilder
    private func metricField(title: String, placeholder: String, text: Binding<String>, decimal: Bool) -> some View {
        LabeledContent(title) {
            TextField(placeholder, text: text)
                .multilineTextAlignment(.trailing)
                #if os(iOS)
                    .keyboardType(decimal ? .decimalPad : .numberPad)
                #endif
        }
    }

    @ViewBuilder
    private func metricRow(
        title: String,
        placeholder: String,
        text: Binding<String>,
        decimal: Bool,
        useNumericPad: Bool = true,
        item: TzcsCalcItemResult?
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) {
                TextField(placeholder, text: text)
                    .multilineTextAlignment(.trailing)
                    #if os(iOS)
                        .keyboardType(useNumericPad ? (decimal ? .decimalPad : .numberPad) : .numbersAndPunctuation)
                    #endif
            }
            if let item, item.score != nil {
                HStack {
                    Spacer()
                    itemBadge(item)
                }
            }
        }
    }

    @ViewBuilder
    private func itemBadge(_ item: TzcsCalcItemResult) -> some View {
        if let score = item.score, let rating = item.rating {
            let bonusText = item.bonusScore > 0 ? " (+\(item.bonusScore))" : ""
            Text("\(score) 分\(bonusText) · \(rating.displayName)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(ratingColor(rating))
        }
    }

    private func itemResult(_ metric: TzcsMetric) -> TzcsCalcItemResult? {
        result.items.first { $0.metric == metric }
    }

    private func ratingColor(_ rating: TzcsRating) -> Color {
        switch rating {
        case .excellent, .good: return theme.accent
        case .pass: return .secondary
        case .fail: return theme.error
        }
    }

    private func loadLatestCachedReport() {
        let defaults = container.appGroup.userDefaults
        guard let data = defaults.data(forKey: CampusStorageKeys.tzcsCache),
            let decoded = try? MintJSON.makeDecoder().decode([TzcsYearReport].self, from: data)
        else {
            return
        }
        cachedReports = decoded
        latestReport = TzcsParse.summarizeReports(decoded).latestReport
    }

    private func applyPrefill(from report: TzcsYearReport) {
        let pre = TzcsCalculator.prefillFromReport(report, fallbackGender: gender, gradeLevel: gradeLevel)
        gender = pre.gender
        heightText = pre.heightCm.map(Self.formatDecimal) ?? ""
        weightText = pre.weightKg.map(Self.formatDecimal) ?? ""
        vitalText = pre.vitalCapacityMl.map(Self.formatDecimal) ?? ""
        sprintText = pre.sprint50mSec.map(Self.formatDecimal) ?? ""
        sitReachText = pre.sitAndReachCm.map(Self.formatDecimal) ?? ""
        jumpText = pre.standingLongJumpCm.map(Self.formatDecimal) ?? ""
        strengthText = pre.strengthCount.map(String.init) ?? ""
        enduranceText = pre.enduranceSec.map(TzcsCalculator.formatEnduranceSeconds) ?? ""
        actions.showToast(message: "已从 \(report.year) 学年成绩填入")
    }

    private func clearAll() {
        heightText = ""
        weightText = ""
        vitalText = ""
        sprintText = ""
        sitReachText = ""
        jumpText = ""
        strengthText = ""
        enduranceText = ""
    }

    private static func formatDecimal(_ value: Double) -> String {
        if value.rounded() == value {
            return String(format: "%.0f", value)
        }
        return String(format: "%.1f", value)
    }
}

// MARK: - TzcsGraduationBannerSection

/// Quiet inset-grouped graduation physical test score estimator powered by `TzcsGraduationEstimator`.
struct TzcsGraduationBannerSection: View {
    let estimate: TzcsGraduationEstimate
    var isCalculatorPreview: Bool = false

    @Environment(\.gokeTheme) private var theme

    private static let yearLabels = ["大一", "大二", "大三", "大四"]

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: GokeSpacing.sm) {
                HStack(alignment: .firstTextBaseline, spacing: GokeSpacing.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(estimate.finalScore != nil ? "毕业体测总评" : (isCalculatorPreview ? "毕业体测预估（含当前试算）" : "毕业体测预估"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)

                        HStack(alignment: .firstTextBaseline, spacing: GokeSpacing.xs) {
                            if let finalScore = estimate.finalScore {
                                Text("\(Self.formatScore(finalScore)) 分")
                                    .font(.system(.title2, design: .rounded, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(statusColor)
                            } else {
                                Text("已锁定 \(Self.formatScore(estimate.currentWeightedProgress)) 分")
                                    .font(.system(.title3, design: .rounded, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(theme.ink)
                            }
                        }
                    }

                    Spacer(minLength: 8)

                    Text(statusBadgeTitle)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(statusColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(statusColor)
                }

                HStack(spacing: GokeSpacing.sm) {
                    ForEach(0..<4, id: \.self) { index in
                        let score = index < estimate.yearScores.count ? estimate.yearScores[index] : nil
                        VStack(spacing: 2) {
                            Text(Self.yearLabels[index])
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(score.map(Self.formatScore) ?? "待测")
                                .font(.caption.weight(score != nil ? .semibold : .regular))
                                .monospacedDigit()
                                .foregroundStyle(score != nil ? theme.ink : .secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(
                            theme.surfaceHighest.opacity(0.65),
                            in: RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous))
                    }
                }

                Text(guidanceCopy)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        } footer: {
            Text("按《国家学生体质健康标准》毕业总评 = 前三年均分 × 50% + 大四 × 50%（≥ 50 分达毕业线，≥ 60 分及格）。")
        }
    }

    private var statusBadgeTitle: String {
        switch estimate.status {
        case .noData: "暂无成绩"
        case .finalExcellent: "优秀 · 可毕业"
        case .finalGood: "良好 · 可毕业"
        case .finalPass: "及格 · 可毕业"
        case .finalGradOnly: "达毕业线"
        case .finalFail: "未达毕业线"
        case .safeGraduated: "已稳过毕业线"
        case .comfortable: "形势轻松"
        case .moderate: "需保持发挥"
        case .highRisk: "需重点备考"
        case .critical: "风险较高"
        }
    }

    private var statusColor: Color {
        switch estimate.status {
        case .finalExcellent, .finalGood, .safeGraduated:
            theme.success
        case .finalPass, .comfortable:
            theme.accent
        case .finalGradOnly, .moderate, .highRisk:
            theme.secondary
        case .finalFail, .critical:
            theme.error
        case .noData:
            .secondary
        }
    }

    private var guidanceCopy: String {
        if let finalScore = estimate.finalScore {
            let lowerText = estimate.lowerAvg.map(Self.formatScore) ?? "—"
            let seniorText = estimate.seniorScore.map(Self.formatScore) ?? "—"
            return "4 学年成绩已录齐：前三年均分 \(lowerText) × 50% + 大四 \(seniorText) × 50% = \(Self.formatScore(finalScore)) 分。"
        }
        if estimate.status == .safeGraduated {
            if estimate.neededPerRemainingForPass <= 0 {
                return "当前加权分已同时满足 50 分毕业线与 60 分及格线，剩余 \(estimate.remainingCount) 年按期参加即可。"
            }
            return
                "当前加权分已锁定 50 分毕业线；若冲刺 60 分及格线，剩余 \(estimate.remainingCount) 年均分需 ≥ \(Self.formatScore(estimate.neededPerRemainingForPass)) 分。"
        }
        if estimate.isOnlySeniorRemaining {
            return
                "仅剩大四体测（占 50%）：大四需 ≥ \(Self.formatScore(estimate.neededPerRemainingForGrad)) 分达毕业线，≥ \(Self.formatScore(estimate.neededPerRemainingForPass)) 分及格。"
        }
        let gradNeed = Self.formatScore(estimate.neededPerRemainingForGrad)
        let passNeed = Self.formatScore(estimate.neededPerRemainingForPass)
        if let keepPace = estimate.neededSeniorIfKeepPaceForGrad {
            return
                "剩余 \(estimate.remainingCount) 年均分需 ≥ \(gradNeed) 分毕业（≥ \(passNeed) 分及格）；若保持当前低年级均分，大四需 ≥ \(Self.formatScore(keepPace)) 分。"
        }
        return "剩余 \(estimate.remainingCount) 年均分需 ≥ \(gradNeed) 分达毕业线，≥ \(passNeed) 分达及格线。"
    }

    private static func formatScore(_ value: Double) -> String {
        if value.rounded() == value {
            return String(format: "%.0f", value)
        }
        return String(format: "%.1f", value)
    }
}
