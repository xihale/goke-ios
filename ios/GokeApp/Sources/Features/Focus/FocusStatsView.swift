import Foundation
import GokeCore
import GokeCoreModel
import GokeShared
import SwiftUI

struct FocusStatsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.gokeTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.gokePerformance) private var performance

    @State private var hasAppearedBars = false

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    var body: some View {
        let live = container.liveSnapshot
        let summary = FocusAnalytics.summarize(snapshot: live, today: .today(), days: 7)
        let taskById = Dictionary(uniqueKeysWithValues: live.tasks.map { ($0.id, $0) })

        List {
            summarySection(summary: summary)
            dailyTrendSection(points: summary.dailyTrend)

            if summary.totalSessions == 0 {
                Section {
                    ContentUnavailableView(
                        "暂无专注记录",
                        systemImage: "timer",
                        description: Text("点击待办任务旁的播放按钮即可开始专注，完成后会自动同步统计。")
                    )
                    .padding(.vertical, GokeSpacing.lg)
                    .listRowBackground(Color.clear)
                }
            } else {
                if !summary.taskStats.isEmpty {
                    taskBreakdownSection(stats: summary.taskStats)
                }
                if !summary.courseStats.isEmpty {
                    courseBreakdownSection(stats: summary.courseStats, totalMinutes: summary.totalMinutes)
                }
                if !summary.timeline.isEmpty {
                    timelineSection(sessions: Array(summary.timeline.prefix(20)), taskById: taskById)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .gokeRootScreen(background: .grouped)
        .gokeDetailScreen(title: "专注统计")
    }

    private func summarySection(summary: FocusSummary) -> some View {
        Section {
            HStack(spacing: GokeSpacing.sm) {
                metricTile(title: "累计专注", value: "\(summary.totalMinutes)m")
                Divider()
                metricTile(title: "专注次数", value: "\(summary.totalSessions)次")
                Divider()
                metricTile(title: "近 7 天", value: "\(summary.weekMinutes)m")
            }
            .padding(.vertical, GokeSpacing.xs)
        }
    }

    private func metricTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: GokeSpacing.xs) {
            Text(title)
                .font(.caption)
                .foregroundStyle(theme.secondaryLabel)
                .lineLimit(1)
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(theme.accent)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dailyTrendSection(points: [DailyFocusPoint]) -> some View {
        let maxMinutes = max(1, points.map(\.focusedMinutes).max() ?? 1)
        let showBars = simplifyMotion || hasAppearedBars
        return Section("近 7 天趋势") {
            HStack(alignment: .bottom, spacing: GokeSpacing.sm) {
                ForEach(points) { pt in
                    let ratio = CGFloat(pt.focusedMinutes) / CGFloat(maxMinutes)
                    let targetHeight = max(6, ratio * 72)
                    VStack(spacing: GokeSpacing.xs) {
                        Text("\(pt.focusedMinutes)m")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(theme.secondaryLabel)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        RoundedRectangle(cornerRadius: GokeRadius.xs)
                            .fill(pt.focusedMinutes > 0 ? theme.accent : theme.tertiaryFill)
                            .frame(height: showBars ? targetHeight : 6)
                        Text("\(pt.date.month)/\(pt.date.day)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(theme.secondaryLabel)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, GokeSpacing.xs)
            .onAppear {
                guard !hasAppearedBars else { return }
                if simplifyMotion {
                    hasAppearedBars = true
                } else {
                    withAnimation(GokeMotion.gentle(reduceMotion: simplifyMotion)) {
                        hasAppearedBars = true
                    }
                }
            }
        }
    }

    private func taskBreakdownSection(stats: [TaskFocusStat]) -> some View {
        let maxFocused = max(1, stats.first?.focusedMinutes ?? 1)
        return Section("任务专注统计（实际 vs 预计）") {
            ForEach(stats) { stat in
                let denom = Double(max(stat.estimateMinutes ?? maxFocused, stat.focusedMinutes, 1))
                VStack(alignment: .leading, spacing: GokeSpacing.sm) {
                    HStack(spacing: GokeSpacing.sm) {
                        Text(stat.taskTitle)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(theme.primaryLabel)
                            .lineLimit(1)
                        Spacer(minLength: GokeSpacing.sm)
                        if let est = stat.estimateMinutes, est > 0 {
                            Text("\(stat.focusedMinutes) / \(est) 分钟")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(theme.secondaryLabel)
                        } else {
                            Text("\(stat.focusedMinutes) 分钟 · \(stat.sessionCount) 次")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(theme.secondaryLabel)
                        }
                    }
                    ProgressView(value: Double(stat.focusedMinutes), total: denom)
                        .tint(theme.accent)
                }
                .padding(.vertical, GokeSpacing.xs)
            }
        }
    }

    private func courseBreakdownSection(stats: [CourseFocusStat], totalMinutes: Int) -> some View {
        let denom = Double(max(1, totalMinutes))
        return Section("课程分布") {
            ForEach(stats) { stat in
                VStack(alignment: .leading, spacing: GokeSpacing.sm) {
                    HStack(spacing: GokeSpacing.sm) {
                        Text(stat.courseName)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(theme.primaryLabel)
                            .lineLimit(1)
                        Spacer(minLength: GokeSpacing.sm)
                        Text("\(stat.focusedMinutes) 分钟 · \(stat.sessionCount) 次")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(theme.secondaryLabel)
                    }
                    ProgressView(value: Double(stat.focusedMinutes), total: denom)
                        .tint(theme.accent)
                }
                .padding(.vertical, GokeSpacing.xs)
            }
        }
    }

    private func timelineSection(sessions: [FocusSession], taskById: [String: GokeTask]) -> some View {
        Section("最近专注记录") {
            ForEach(sessions) { session in
                let title = taskById[session.taskId]?.title ?? "已删除任务"
                let date = Date(timeIntervalSince1970: Double(session.startedAt) / 1000.0)
                let modeLabel = session.mode == .POMODORO ? "番茄钟" : "正计时"
                HStack(spacing: GokeSpacing.sm) {
                    VStack(alignment: .leading, spacing: GokeSpacing.xs) {
                        Text(title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(theme.primaryLabel)
                            .lineLimit(1)
                        Text("\(date.formatted(date: .abbreviated, time: .shortened)) · \(modeLabel)")
                            .font(.caption)
                            .foregroundStyle(theme.secondaryLabel)
                    }
                    Spacer(minLength: GokeSpacing.sm)
                    Text("\(session.focusedMinutes) 分钟")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(theme.onAccentContainer)
                        .padding(.horizontal, GokeSpacing.sm)
                        .padding(.vertical, GokeSpacing.xs)
                        .background(theme.accentContainer, in: Capsule())
                }
                .padding(.vertical, GokeSpacing.xs)
            }
        }
    }
}
