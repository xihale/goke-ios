import Foundation
import GokeCoreModel
import GokeShared
import SwiftUI
import WidgetKit

/// Exam Countdown Widget supporting Home Screen (`.systemSmall`, `.systemMedium`)
/// and Lock Screen (`.accessoryRectangular`, `.accessoryInline`).
/// Built strictly on `GokeCoreModel` + `GokeShared` to stay well under iOS's 30 MB Jetsam cap.
struct ExamCountdownWidget: Widget {
    static let kind = GokeWidgetKind.examCountdown.rawValue

    var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: Self.kind,
            provider: WidgetSnapshotProvider(scope: [.examCountdown])
        ) { entry in
            ExamCountdownWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    entry.theme.paper
                }
                .widgetPreferredColorScheme(entry.settings.darkMode)
        }
        .contentMarginsDisabled()
        .configurationDisplayName("考试倒计时")
        .description("追踪下一场考试的剩余天数、时间、考场与座位号。")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .accessoryRectangular,
            .accessoryInline,
        ])
    }
}

// MARK: - Adaptive View

private struct ExamCountdownWidgetView: View {
    let entry: GokeWidgetEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var theme: GokeTheme { entry.theme }
    private var isAccented: Bool { WidgetFormat.isAccentedMode(renderingMode) }
    private var nextExam: WidgetExamItem? { entry.upcomingExams.first }

    var body: some View {
        Group {
            switch family {
            case .systemSmall:
                smallView
            case .systemMedium:
                mediumView
            case .accessoryRectangular:
                accessoryRectangularView
            case .accessoryInline:
                accessoryInlineView
            default:
                smallView
            }
        }
        .widgetURL(WidgetDeepLink.exams)
    }

    // MARK: - Home Screen Small

    private var smallView: some View {
        Group {
            if let exam = nextExam {
                let inProgress = exam.isInProgress(at: entry.localNow)
                let days = exam.daysUntil(from: entry.localNow)
                let isUrgent = inProgress || days <= 0
                let dotColor = isAccented ? Color.primary : (isUrgent ? theme.error : theme.accent)
                let venueLine = exam.locationLine
                let dateLine = "\(WidgetFormat.shortDate(exam.start.date)) \(WidgetFormat.hhmm(exam.start.time))"

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 7, height: 7)
                            .widgetAccentable()
                        Text("\(exam.badgeShort) · \(dateLine)")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }

                    Spacer().frame(height: 8)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(exam.title)
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundStyle(isAccented ? Color.primary : theme.ink)
                            .lineLimit(2)

                        if !venueLine.isEmpty {
                            Text(venueLine)
                                .font(.system(size: 11.5, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 6)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(inProgress ? "考试状态" : "距离开考")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                            .lineLimit(1)

                        Text(primaryCountdownLabel(for: exam))
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(dotColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .widgetAccentable()
                    }
                }
                .padding(WidgetMetrics.editorialPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                emptyHomeView
                    .padding(WidgetMetrics.editorialPadding)
            }
        }
    }

    // MARK: - Home Screen Medium

    private var mediumView: some View {
        Group {
            if let exam = nextExam {
                let inProgress = exam.isInProgress(at: entry.localNow)
                let days = exam.daysUntil(from: entry.localNow)
                let isUrgent = inProgress || days <= 0
                let accentColor = isAccented ? Color.primary : (isUrgent ? theme.error : theme.accent)
                let venueLine = exam.locationLine
                let timeStr =
                    "\(WidgetFormat.shortDate(exam.start.date)) \(WidgetFormat.weekdayLabel(exam.start.date.dayOfWeek)) \(WidgetFormat.timeRange(start: exam.start.time, end: exam.end.time))"
                let metaLine = venueLine.isEmpty ? timeStr : "\(timeStr) · \(venueLine)"
                let following = Array(entry.upcomingExams.dropFirst().prefix(2))

                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(accentColor)
                                    .frame(width: 7, height: 7)
                                    .widgetAccentable()
                                Text(exam.badgeShort)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(accentColor)
                                    .widgetAccentable()
                                Text(metaLine)
                                    .font(.system(size: 11, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                                    .lineLimit(1)
                            }

                            Text(exam.title)
                                .font(.system(size: 16.5, weight: .bold))
                                .foregroundStyle(isAccented ? Color.primary : theme.ink)
                                .lineLimit(following.isEmpty ? 2 : 1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        VStack(alignment: .trailing, spacing: 1) {
                            Text(primaryCountdownLabel(for: exam))
                                .font(.system(size: 18, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(accentColor)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .widgetAccentable()

                            Text("共 \(entry.upcomingExams.count) 场待考")
                                .font(.system(size: 10, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                                .lineLimit(1)
                        }
                        .frame(width: 82, alignment: .trailing)
                        .layoutPriority(1)
                    }

                    if !following.isEmpty {
                        Spacer().frame(height: 8)
                        Rectangle()
                            .fill(isAccented ? Color.primary.opacity(0.18) : theme.outlineVariant.opacity(0.6))
                            .frame(height: 0.5)
                        Spacer().frame(height: 7)

                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(following) { item in
                                HStack(spacing: 8) {
                                    Text(WidgetFormat.shortDate(item.start.date))
                                        .font(.system(size: 11, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                                        .frame(width: 48, alignment: .leading)

                                    Text(item.title)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(isAccented ? Color.primary : theme.ink)
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                    Text(compactCountdownLabel(for: item))
                                        .font(.system(size: 11, weight: .semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(isAccented ? Color.primary : theme.accent)
                                        .lineLimit(1)
                                        .widgetAccentable()
                                }
                            }
                        }
                    }

                    Spacer(minLength: 0)
                }
                .padding(WidgetMetrics.editorialPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                emptyHomeView
                    .padding(WidgetMetrics.editorialPadding)
            }
        }
    }

    // MARK: - Lock Screen Accessories

    private var accessoryRectangularView: some View {
        Group {
            if let exam = nextExam {
                let venueLine = exam.locationLine
                let dateTime = "\(WidgetFormat.shortDate(exam.start.date)) \(WidgetFormat.hhmm(exam.start.time))"
                let bottomLine = venueLine.isEmpty ? dateTime : "\(dateTime) · \(venueLine)"

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(exam.badgeShort)
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                        Text("·")
                            .font(.system(size: 11))
                        Text(primaryCountdownLabel(for: exam))
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .widgetAccentable()

                    Text(exam.title)
                        .font(.system(size: 13.5, weight: .bold))
                        .lineLimit(1)

                    Text(bottomLine)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("考试倒计时")
                        .font(.system(size: 11, weight: .semibold))
                        .widgetAccentable()
                    Text("暂无待考安排")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var accessoryInlineView: some View {
        Group {
            if let exam = nextExam {
                Label(
                    "\(compactCountdownLabel(for: exam)) · \(exam.title)",
                    systemImage: "calendar.badge.clock"
                )
                .monospacedDigit()
            } else {
                Label("暂无待考安排", systemImage: "calendar.badge.clock")
            }
        }
    }

    // MARK: - Empty & Formatting Helpers

    private var emptyHomeView: some View {
        VStack(spacing: 6) {
            Image(systemName: "calendar.badge.clock")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(isAccented ? Color.secondary : theme.muted)
            Text("暂无待考安排")
                .font(.system(size: family == .systemSmall ? 13 : 14, weight: .medium))
                .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private func primaryCountdownLabel(for exam: WidgetExamItem) -> String {
        if exam.isInProgress(at: entry.localNow) {
            return "进行中"
        }
        let days = exam.daysUntil(from: entry.localNow)
        if days <= 0 { return "今天开考" }
        if days == 1 { return "明天开考" }
        return "还有 \(days) 天"
    }

    private func compactCountdownLabel(for exam: WidgetExamItem) -> String {
        if exam.isInProgress(at: entry.localNow) {
            return "进行中"
        }
        let days = exam.daysUntil(from: entry.localNow)
        if days <= 0 { return "今天" }
        if days == 1 { return "明天" }
        return "\(days)天后"
    }
}
