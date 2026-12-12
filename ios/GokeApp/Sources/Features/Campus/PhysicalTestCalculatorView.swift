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

    public init() {}

    private var calcInput: TzcsCalcInput {
        TzcsCalcInput(
            gender: gender,
            gradeLevel: gradeLevel,
            heightCm: Double(heightText.trimmingCharacters(in: .whitespacesAndNewlines)),
            weightKg: Double(weightText.trimmingCharacters(in: .whitespacesAndNewlines)),
            vitalCapacityMl: Double(vitalText.trimmingCharacters(in: .whitespacesAndNewlines)),
            sprint50mSec: Double(sprintText.trimmingCharacters(in: .whitespacesAndNewlines)),
            sitAndReachCm: Double(sitReachText.trimmingCharacters(in: .whitespacesAndNewlines)),
            standingLongJumpCm: Double(jumpText.trimmingCharacters(in: .whitespacesAndNewlines)),
            strengthCount: Int(strengthText.trimmingCharacters(in: .whitespacesAndNewlines)),
            enduranceSec: TzcsCalculator.parseEnduranceSeconds(enduranceText)
        )
    }

    private var result: TzcsCalcResult {
        TzcsCalculator.calculate(calcInput)
    }

    private var hasAnyInput: Bool {
        ![heightText, weightText, vitalText, sprintText, sitReachText, jumpText, strengthText, enduranceText]
            .allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    public var body: some View {
        Form {
            summarySection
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

                Text("标准分 \(Self.formatDecimal(result.standardScore)) · 附加分 +\(result.bonusScore) · 已填 \(result.completedCount) / 7 项")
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
