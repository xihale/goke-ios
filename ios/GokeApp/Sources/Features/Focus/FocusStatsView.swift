import Foundation
import GokeCore
import GokeCoreModel
import GokeShared
import SwiftUI

struct FocusStatsView: View {
    @Environment(AppContainer.self) private var container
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

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                summaryCards(summary: summary)
                dailyTrendSection(points: summary.dailyTrend)

                if summary.totalSessions == 0 {
                    ContentUnavailableView(
                        "暂无专注记录",
                        systemImage: "timer",
                        description: Text("点击待办任务旁的播放按钮即可开始专注，完成后会自动同步统计。")
                    )
                    .padding(.vertical, 24)
                } else {
                    taskBreakdownSection(stats: summary.taskStats)
                    courseBreakdownSection(stats: summary.courseStats, totalMinutes: summary.totalMinutes)
                    timelineSection(sessions: Array(summary.timeline.prefix(20)), taskById: taskById)
                }
            }
            .padding(16)
        }
        .navigationTitle("专注统计")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func summaryCards(summary: FocusSummary) -> some View {
        HStack(spacing: 10) {
            metricTile(title: "累计专注", value: "\(summary.totalMinutes)m")
            metricTile(title: "专注次数", value: "\(summary.totalSessions)次")
            metricTile(title: "近 7 天", value: "\(summary.weekMinutes)m")
        }
    }

    private func metricTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(.tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    private func dailyTrendSection(points: [DailyFocusPoint]) -> some View {
        let maxMinutes = max(1, points.map(\.focusedMinutes).max() ?? 1)
        let showBars = simplifyMotion || hasAppearedBars
        return VStack(alignment: .leading, spacing: 10) {
            Text("近 7 天趋势")
                .font(.headline)
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(points) { pt in
                    let ratio = CGFloat(pt.focusedMinutes) / CGFloat(maxMinutes)
                    let targetHeight = max(6, ratio * 72)
                    VStack(spacing: 6) {
                        Text("\(pt.focusedMinutes)m")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        RoundedRectangle(cornerRadius: 4)
                            .fill(pt.focusedMinutes > 0 ? Color.accentColor : Color.secondary.opacity(0.2))
                            .frame(height: showBars ? targetHeight : 6)
                        Text("\(pt.date.month)/\(pt.date.day)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(12)
            .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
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
        return VStack(alignment: .leading, spacing: 10) {
            Text("任务专注统计（实际 vs 预计）")
                .font(.headline)
            VStack(spacing: 8) {
                ForEach(stats) { stat in
                    let denom = Double(max(stat.estimateMinutes ?? maxFocused, stat.focusedMinutes, 1))
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(stat.taskTitle)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            if let est = stat.estimateMinutes, est > 0 {
                                Text("\(stat.focusedMinutes) / \(est) 分钟")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("\(stat.focusedMinutes) 分钟 · \(stat.sessionCount) 次")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        ProgressView(value: Double(stat.focusedMinutes), total: denom)
                    }
                    .padding(12)
                    .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    private func courseBreakdownSection(stats: [CourseFocusStat], totalMinutes: Int) -> some View {
        let denom = Double(max(1, totalMinutes))
        return VStack(alignment: .leading, spacing: 10) {
            Text("课程分布")
                .font(.headline)
            VStack(spacing: 8) {
                ForEach(stats) { stat in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(stat.courseName)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text("\(stat.focusedMinutes) 分钟 · \(stat.sessionCount) 次")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: Double(stat.focusedMinutes), total: denom)
                    }
                    .padding(12)
                    .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    private func timelineSection(sessions: [FocusSession], taskById: [String: GokeTask]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("最近专注记录")
                .font(.headline)
            VStack(spacing: 8) {
                ForEach(sessions) { session in
                    let title = taskById[session.taskId]?.title ?? "已删除任务"
                    let date = Date(timeIntervalSince1970: Double(session.startedAt) / 1000.0)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text(
                                "\(date.formatted(date: .abbreviated, time: .shortened)) · \(session.mode == .POMODORO ? "番茄钟" : "正计时")"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Text("\(session.focusedMinutes) 分钟")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.tint.opacity(0.14), in: Capsule())
                    }
                    .padding(12)
                    .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }
}
