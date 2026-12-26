import ActivityKit
import AppIntents
import GokeCoreModel
import GokeShared
import SwiftUI
import WidgetKit

/// ActivityKit Live Activity & Dynamic Island UI for Goke's day-session class tracker.
/// Supports `upcoming`, `inProgress`, `breakBetweenClasses`, and `ended` phases with
/// forced `.colorScheme(.dark)` botanical dark-surface tokens on Dynamic Island, adaptive
/// Lock Screen / StandBy / Always-On Display styling, interactive `LiveActivityIntent` controls,
/// and iOS 18 `.supplementalActivityFamilies([.small])` for Apple Watch / CarPlay Smart Stack.
struct GokeClassLiveActivity: Widget {
    var body: some WidgetConfiguration {
        Self.makeConfiguration()
    }

    static func makeConfiguration() -> ActivityConfiguration<GokeClassActivityAttributes> {
        ActivityConfiguration(for: GokeClassActivityAttributes.self) { context in
            ClassLiveActivityLockScreenHost(
                attributes: context.attributes,
                state: context.state,
                isStale: context.isStale
            )
            .widgetURL(WidgetDeepLink.course(context.state.courseId))
            .activitySystemActionForegroundColor(.primary)
        } dynamicIsland: { context in
            let state = context.state
            let phase = Self.effectivePhase(state: state)
            let isExam = Self.isExam(state)
            let pair = Self.coursePair(for: state.colorIndex, isExam: isExam)
            let venueText = Self.formattedRoom(state.room, isExam: isExam)
            let brightTint = pair.darkBarColor
            let brightText = pair.darkForeground
            let activeInterval = Self.activeInterval(state: state, phase: phase)

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 5) {
                        if phase == .breakBetweenClasses {
                            Image(systemName: "cup.and.saucer.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(brightTint)
                        } else if isExam {
                            Image(systemName: "graduationcap.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(brightTint)
                        } else {
                            Circle()
                                .fill(brightTint)
                                .frame(width: 7, height: 7)
                        }
                        Text(Self.expandedPhaseBadgeLabel(phase, isExam: isExam))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(brightText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .padding(.leading, 6)
                    .environment(\.colorScheme, .dark)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    let trailingMeta = Self.expandedTrailingMeta(state: state, phase: phase)
                    if !trailingMeta.isEmpty {
                        Text(trailingMeta)
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .padding(.trailing, 6)
                            .environment(\.colorScheme, .dark)
                    }
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(phase == .breakBetweenClasses ? "下节：\(state.courseName)" : state.courseName)
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                let subtitle = Self.expandedSubtitle(
                                    state: state,
                                    phase: phase,
                                    venueText: venueText
                                )
                                if !subtitle.isEmpty {
                                    Text(subtitle)
                                        .font(.system(size: 12, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            VStack(alignment: .trailing, spacing: 1) {
                                let usesWideSlot = Self.countdownUsesWideSlot(state: state, phase: phase)
                                Self.countdownText(state: state, phase: phase, isExam: isExam)
                                    .font(.system(size: 18, weight: .bold, design: .monospaced))
                                    .foregroundStyle(brightText)
                                    .monospacedDigit()
                                    .multilineTextAlignment(.trailing)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                    .frame(
                                        minWidth: usesWideSlot ? 78 : 58,
                                        maxWidth: usesWideSlot ? 96 : 72,
                                        alignment: .trailing
                                    )
                                Text(Self.countdownCaption(phase: phase, isExam: isExam))
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .layoutPriority(1)
                        }

                        if phase == .inProgress || phase == .breakBetweenClasses,
                            let interval = activeInterval
                        {
                            ProgressView(
                                timerInterval: interval,
                                countsDown: false
                            ) {
                                EmptyView()
                            } currentValueLabel: {
                                EmptyView()
                            }
                            .tint(brightTint)
                        }

                        let nextSummary = phase == .breakBetweenClasses ? nil : Self.nextCourseSummary(state: state)
                        HStack(alignment: .center, spacing: 6) {
                            if let nextSummary {
                                Text(nextSummary)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            } else if context.isStale {
                                Text("等待状态同步")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if state.pendingTaskCount > 0 {
                                Self.pendingTaskPill(
                                    count: state.pendingTaskCount,
                                    foreground: brightText,
                                    background: brightTint.opacity(0.2)
                                )
                            }
                            if context.isStale {
                                Self.islandIconButton(
                                    intent: RefreshLiveActivityIntent(),
                                    systemImage: "arrow.clockwise",
                                    label: "刷新课程状态",
                                    tint: brightText
                                )
                            }
                            Self.islandIconButton(
                                intent: DismissLiveActivityIntent(),
                                systemImage: "xmark",
                                label: "关闭实时活动",
                                tint: .secondary
                            )
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 4)
                    .environment(\.colorScheme, .dark)
                }
            } compactLeading: {
                HStack(spacing: 4.5) {
                    if phase == .breakBetweenClasses {
                        Image(systemName: "cup.and.saucer.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(brightTint)
                    } else if isExam {
                        Image(systemName: "graduationcap.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(brightTint)
                    } else {
                        Circle()
                            .fill(brightTint)
                            .frame(width: 6, height: 6)
                    }
                    Text(Self.shortCompactTitle(state.courseName, phase: phase, isExam: isExam))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .environment(\.colorScheme, .dark)
            } compactTrailing: {
                Self.countdownText(state: state, phase: phase, isExam: isExam)
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(brightText)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(minWidth: 36, maxWidth: 58, alignment: .trailing)
                    .environment(\.colorScheme, .dark)
            } minimal: {
                Group {
                    if phase == .inProgress || phase == .breakBetweenClasses,
                        let interval = activeInterval
                    {
                        ProgressView(
                            timerInterval: interval,
                            countsDown: false
                        ) {
                            EmptyView()
                        } currentValueLabel: {
                            Image(systemName: Self.phaseIcon(phase, isExam: isExam))
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(brightTint)
                        }
                        .progressViewStyle(.circular)
                        .tint(brightTint)
                    } else {
                        Image(systemName: Self.phaseIcon(phase, isExam: isExam))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(brightTint)
                    }
                }
                .environment(\.colorScheme, .dark)
            }
            .widgetURL(WidgetDeepLink.course(state.courseId))
            .keylineTint(brightTint)
        }
    }

    // MARK: - Helpers

    static func coursePair(for colorIndex: Int, isExam: Bool = false) -> CourseColorPair {
        let colors = CourseColorPair.botanical
        if isExam, colors.indices.contains(2) {
            return colors[2]  // Iris botanical token (#5E56B0 light / #A69DF2 dark)
        }
        let normalized = ((colorIndex % colors.count) + colors.count) % colors.count
        return colors[normalized]
    }

    static func isExam(_ state: GokeClassActivityState) -> Bool {
        state.isExam || ExamTextHelper.isExamRemark(state.courseName)
    }

    /// Derives the effective display phase from timestamps so an `.upcoming` or `.breakBetweenClasses`
    /// activity rolls smoothly into `.inProgress` or `.ended` even if background wake is delayed.
    static func effectivePhase(state: GokeClassActivityState, now: Date = Date.now) -> ClassActivityPhase {
        if state.phase == .ended || now >= state.courseEndDate {
            return .ended
        }
        if now >= state.courseStartDate && now < state.courseEndDate {
            return .inProgress
        }
        if state.phase == .breakBetweenClasses && now < state.courseStartDate {
            return .breakBetweenClasses
        }
        return .upcoming
    }

    static func activeInterval(state: GokeClassActivityState, phase: ClassActivityPhase) -> ClosedRange<Date>? {
        switch phase {
        case .inProgress:
            return state.courseEndDate > state.courseStartDate
                ? state.courseStartDate...state.courseEndDate
                : nil
        case .breakBetweenClasses:
            return state.endDate > state.startDate
                ? state.startDate...state.endDate
                : nil
        case .upcoming:
            return state.courseStartDate > state.startDate
                ? state.startDate...state.courseStartDate
                : nil
        case .ended:
            return nil
        }
    }

    /// Smart CJK/Latin compact title helper:
    /// - `.breakBetweenClasses`: `"课间"`
    /// - CJK first scalar: up to 4 characters
    /// - Latin / ASCII: first word up to 6 characters (e.g. `"CS101"`, `"Linear"`)
    static func shortCompactTitle(
        _ rawName: String,
        phase: ClassActivityPhase,
        isExam: Bool
    ) -> String {
        if phase == .breakBetweenClasses {
            return "课间"
        }
        let base = (isExam ? WidgetFormat.splitExamDisplay(rawName).title : rawName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let firstScalar = base.unicodeScalars.first else {
            return isExam ? "考试" : "课程"
        }
        let isCJK =
            (0x4E00...0x9FFF).contains(firstScalar.value)
            || (0x3400...0x4DBF).contains(firstScalar.value)
            || (0x3000...0x303F).contains(firstScalar.value)
            || (0xFF00...0xFFEF).contains(firstScalar.value)
        if isCJK {
            return String(base.prefix(4))
        }
        let firstToken = base.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? base
        return String(firstToken.prefix(6))
    }

    static func formattedRoom(_ rawRoom: String, isExam: Bool) -> String {
        let trimmed = rawRoom.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if isExam, let seat = ExamTextHelper.extractExamSeat(from: trimmed) {
            return trimmed.replacingOccurrences(of: "座位号 \(seat)", with: "座位 \(seat)")
        }
        return trimmed
    }

    static func phaseIcon(_ phase: ClassActivityPhase, isExam: Bool = false) -> String {
        switch phase {
        case .upcoming:
            isExam ? "graduationcap.fill" : "clock.fill"
        case .inProgress:
            "graduationcap.fill"
        case .breakBetweenClasses:
            "cup.and.saucer.fill"
        case .ended:
            "checkmark.circle.fill"
        }
    }

    static func phaseLabel(_ phase: ClassActivityPhase, isExam: Bool = false) -> String {
        switch phase {
        case .upcoming:
            isExam ? "即将开考" : "即将上课"
        case .inProgress:
            isExam ? "考试中" : "上课中"
        case .breakBetweenClasses:
            "课间休息"
        case .ended:
            isExam ? "已交卷" : "今日课程已结束"
        }
    }

    static func expandedPhaseBadgeLabel(_ phase: ClassActivityPhase, isExam: Bool = false) -> String {
        switch phase {
        case .upcoming:
            isExam ? "即将开考" : "即将上课"
        case .inProgress:
            isExam ? "考试中" : "上课中"
        case .breakBetweenClasses:
            "课间休息"
        case .ended:
            isExam ? "已交卷" : "已下课"
        }
    }

    static func expandedTrailingMeta(
        state: GokeClassActivityState,
        phase: ClassActivityPhase
    ) -> String {
        if phase == .breakBetweenClasses {
            return (state.nextCourseTimeText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return state.periodRangeText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func countdownUsesWideSlot(
        state: GokeClassActivityState,
        phase: ClassActivityPhase,
        now: Date = Date.now
    ) -> Bool {
        switch phase {
        case .upcoming, .breakBetweenClasses:
            if state.courseStartDate > now {
                return state.courseStartDate.timeIntervalSince(now) >= 3600
            }
            return true
        case .inProgress:
            if state.courseEndDate > now {
                return state.courseEndDate.timeIntervalSince(now) >= 3600
            }
            return false
        case .ended:
            return false
        }
    }

    static func expandedLeadingLabel(
        state: GokeClassActivityState,
        phase: ClassActivityPhase,
        isExam: Bool
    ) -> String {
        if phase == .breakBetweenClasses {
            return "课间休息"
        }
        let label = phaseLabel(phase, isExam: isExam)
        return state.periodRangeText.isEmpty ? label : "\(label) · \(state.periodRangeText)"
    }

    static func expandedSubtitle(
        state: GokeClassActivityState,
        phase: ClassActivityPhase,
        venueText: String
    ) -> String {
        if phase == .breakBetweenClasses {
            return [venueText, state.nextCourseTimeText ?? ""]
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
        }
        return [venueText, state.teacher]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    static func countdownCaption(phase: ClassActivityPhase, isExam: Bool) -> String {
        switch phase {
        case .upcoming:
            isExam ? "距开考" : "距上课"
        case .inProgress:
            isExam ? "距交卷" : "距下课"
        case .breakBetweenClasses:
            "距下节"
        case .ended:
            isExam ? "已结束" : "已下课"
        }
    }

    static func nextCourseSummary(state: GokeClassActivityState) -> String? {
        guard let nextName = state.nextCourseName?.trimmingCharacters(in: .whitespacesAndNewlines),
            !nextName.isEmpty
        else {
            return nil
        }
        let nextRoom = state.nextCourseRoom?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return "下节：\(nextName)\(nextRoom.isEmpty ? "" : " · \(nextRoom)")"
    }

    @ViewBuilder
    static func pendingTaskPill(count: Int, foreground: Color, background: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "checklist")
                .font(.system(size: 9.5, weight: .semibold))
            Text("\(count) 待办")
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(background, in: Capsule())
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    static func islandIconButton<I: AppIntent>(
        intent: I,
        systemImage: String,
        label: String,
        tint: Color
    ) -> some View {
        Button(intent: intent) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 22, height: 22)
                .background(Color.white.opacity(0.10), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private static func timerOrStaticTimeText(
        _ targetDate: Date,
        isLuminanceReduced: Bool
    ) -> some View {
        if isLuminanceReduced {
            Text(targetDate, format: .dateTime.hour().minute())
        } else {
            Text(targetDate, style: .timer)
        }
    }

    @ViewBuilder
    static func countdownText(
        state: GokeClassActivityState,
        phase: ClassActivityPhase,
        isExam: Bool = false,
        isLuminanceReduced: Bool = false,
        now: Date = Date.now
    ) -> some View {
        switch phase {
        case .upcoming, .breakBetweenClasses:
            if state.courseStartDate > now {
                Self.timerOrStaticTimeText(state.courseStartDate, isLuminanceReduced: isLuminanceReduced)
            } else if state.courseEndDate > state.courseStartDate {
                Self.timerOrStaticTimeText(state.courseEndDate, isLuminanceReduced: isLuminanceReduced)
            } else {
                Text("即将开始")
            }
        case .inProgress:
            if state.courseEndDate > now {
                Self.timerOrStaticTimeText(state.courseEndDate, isLuminanceReduced: isLuminanceReduced)
            } else {
                Text("进行中")
            }
        case .ended:
            Text(isExam ? "已结束" : "已下课")
        }
    }
}

@available(iOS 18.0, *)
struct GokeClassLiveActivitySupplemental: Widget {
    var body: some WidgetConfiguration {
        GokeClassLiveActivity.makeConfiguration()
            .supplementalActivityFamilies([.small])
    }
}

// MARK: - Lock Screen / StandBy / Watch / CarPlay Host

private struct ClassLiveActivityLockScreenHost: View {
    let attributes: GokeClassActivityAttributes
    let state: GokeClassActivityState
    let isStale: Bool

    var body: some View {
        if #available(iOS 18.0, *) {
            ClassLiveActivityAdaptiveLockScreenView(
                attributes: attributes,
                state: state,
                isStale: isStale
            )
        } else {
            ClassLiveActivityLockScreenView(
                attributes: attributes,
                state: state,
                isStale: isStale
            )
        }
    }
}

@available(iOS 18.0, *)
private struct ClassLiveActivityAdaptiveLockScreenView: View {
    let attributes: GokeClassActivityAttributes
    let state: GokeClassActivityState
    let isStale: Bool

    @Environment(\.activityFamily) private var activityFamily

    var body: some View {
        if activityFamily == .small {
            ClassLiveActivityCompactSmallView(state: state)
        } else {
            ClassLiveActivityLockScreenView(
                attributes: attributes,
                state: state,
                isStale: isStale
            )
        }
    }
}

/// Ultra-compact 2-row layout for Apple Watch Smart Stack & CarPlay (`.supplementalActivityFamilies([.small])`).
@available(iOS 18.0, *)
private struct ClassLiveActivityCompactSmallView: View {
    let state: GokeClassActivityState

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let phase = GokeClassLiveActivity.effectivePhase(state: state)
        let isExam = GokeClassLiveActivity.isExam(state)
        let pair = GokeClassLiveActivity.coursePair(for: state.colorIndex, isExam: isExam)
        let venueText = GokeClassLiveActivity.formattedRoom(state.room, isExam: isExam)
        let accentColor: Color = colorScheme == .dark ? pair.darkBarColor : pair.barColor
        let activeInterval = GokeClassLiveActivity.activeInterval(state: state, phase: phase)

        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 5) {
                Circle()
                    .fill(isLuminanceReduced ? Color.secondary : accentColor)
                    .frame(width: 6, height: 6)
                Text(phase == .breakBetweenClasses ? "下节：\(state.courseName)" : state.courseName)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                GokeClassLiveActivity.countdownText(
                    state: state,
                    phase: phase,
                    isExam: isExam,
                    isLuminanceReduced: isLuminanceReduced
                )
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundStyle(isLuminanceReduced ? Color.primary : accentColor)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(minWidth: 46, maxWidth: 80, alignment: .trailing)
                .layoutPriority(1)
            }

            if !isLuminanceReduced,
                phase == .inProgress || phase == .breakBetweenClasses,
                let interval = activeInterval
            {
                ProgressView(timerInterval: interval, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .tint(accentColor)
            } else if !venueText.isEmpty {
                Text(venueText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Lock Screen / StandBy Banner View

private struct ClassLiveActivityLockScreenView: View {
    let attributes: GokeClassActivityAttributes
    let state: GokeClassActivityState
    let isStale: Bool

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let phase = GokeClassLiveActivity.effectivePhase(state: state)
        let isExam = GokeClassLiveActivity.isExam(state)
        let pair = GokeClassLiveActivity.coursePair(for: state.colorIndex, isExam: isExam)
        let venueText = GokeClassLiveActivity.formattedRoom(state.room, isExam: isExam)
        let accentColor: Color = colorScheme == .dark ? pair.darkBarColor : pair.barColor
        let activeInterval = GokeClassLiveActivity.activeInterval(state: state, phase: phase)

        VStack(alignment: .leading, spacing: 8) {
            // Row 1: quiet botanical dot + status/period + right-aligned bold countdown
            HStack(alignment: .center, spacing: 6) {
                Circle()
                    .fill(isLuminanceReduced ? Color.secondary : accentColor)
                    .frame(width: 7, height: 7)

                Text(GokeClassLiveActivity.expandedLeadingLabel(state: state, phase: phase, isExam: isExam))
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .layoutPriority(1)

                Spacer(minLength: 6)

                GokeClassLiveActivity.countdownText(
                    state: state,
                    phase: phase,
                    isExam: isExam,
                    isLuminanceReduced: isLuminanceReduced
                )
                .font(.system(size: 15, weight: .bold, design: .monospaced))
                .foregroundStyle(isLuminanceReduced ? Color.primary : accentColor)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(minWidth: 56, maxWidth: 96, alignment: .trailing)
                .layoutPriority(2)
            }

            // Row 2: bold course title + clean trailing venue
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(phase == .breakBetweenClasses ? "下节：\(state.courseName)" : state.courseName)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .layoutPriority(1)

                Spacer(minLength: 4)

                if !venueText.isEmpty {
                    Text(venueText)
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            // Row 3: native live progress bar while ongoing or during inter-class break (hidden in AOD)
            if !isLuminanceReduced,
                phase == .inProgress || phase == .breakBetweenClasses,
                let interval = activeInterval
            {
                ProgressView(
                    timerInterval: interval,
                    countsDown: false
                ) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .tint(accentColor)
            }

            // Row 4: quiet footer with next class, pending task pill, and subtle AOD-hidden controls
            let nextSummary =
                phase == .breakBetweenClasses ? nil : GokeClassLiveActivity.nextCourseSummary(state: state)
            let showControls = !isLuminanceReduced
            if nextSummary != nil || state.pendingTaskCount > 0 || showControls {
                HStack(alignment: .center, spacing: 6) {
                    if let nextSummary {
                        Text(nextSummary)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if isStale, !isLuminanceReduced {
                        Text("轻点右侧刷新状态")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if state.pendingTaskCount > 0 {
                        GokeClassLiveActivity.pendingTaskPill(
                            count: state.pendingTaskCount,
                            foreground: isLuminanceReduced ? Color.secondary : accentColor,
                            background: (isLuminanceReduced ? Color.secondary : accentColor).opacity(0.14)
                        )
                    }
                    if showControls {
                        Button(intent: RefreshLiveActivityIntent()) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(isStale ? accentColor : .secondary)
                                .frame(width: 24, height: 24)
                                .background(Color.secondary.opacity(0.12), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("刷新课程状态")

                        Button(intent: DismissLiveActivityIntent()) {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                                .background(Color.secondary.opacity(0.12), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("关闭实时活动")
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#if DEBUG
    private enum ClassLiveActivityPreviewFixtures {
        static let attributes = GokeClassActivityAttributes(
            sessionDate: "2026-09-14",
            weekNumber: 3
        )

        static func state(
            for phase: ClassActivityPhase,
            room: String = "教一 201",
            now: Date = Date.now
        ) -> GokeClassActivityState {
            switch phase {
            case .upcoming:
                let start = now.addingTimeInterval(20 * 60)
                let end = start.addingTimeInterval(95 * 60)
                return GokeClassActivityState(
                    phase: .upcoming,
                    courseId: "preview-upcoming",
                    courseName: "高等数学",
                    teacher: "张明",
                    room: room,
                    colorIndex: 0,
                    periodRangeText: "第 1-2 节",
                    startDate: now.addingTimeInterval(-25 * 60),
                    endDate: start,
                    courseStartDate: start,
                    courseEndDate: end,
                    nextCourseName: "大学物理",
                    nextCourseRoom: "教二 105",
                    pendingTaskCount: 2
                )
            case .inProgress:
                let start = now.addingTimeInterval(-35 * 60)
                let end = now.addingTimeInterval(60 * 60)
                return GokeClassActivityState(
                    phase: .inProgress,
                    courseId: "preview-in-progress",
                    courseName: "高等数学",
                    teacher: "张明",
                    room: room,
                    colorIndex: 1,
                    periodRangeText: "第 1-2 节",
                    startDate: start,
                    endDate: end,
                    courseStartDate: start,
                    courseEndDate: end,
                    nextCourseName: "大学物理",
                    nextCourseRoom: "教二 105",
                    pendingTaskCount: 1
                )
            case .breakBetweenClasses:
                let prevEnd = now.addingTimeInterval(-5 * 60)
                let nextStart = now.addingTimeInterval(15 * 60)
                let nextEnd = nextStart.addingTimeInterval(95 * 60)
                return GokeClassActivityState(
                    phase: .breakBetweenClasses,
                    courseId: "preview-break",
                    courseName: "大学物理",
                    teacher: "李华",
                    room: room,
                    colorIndex: 3,
                    periodRangeText: "第 3-4 节",
                    startDate: prevEnd,
                    endDate: nextStart,
                    courseStartDate: nextStart,
                    courseEndDate: nextEnd,
                    nextCourseTimeText: "10:10"
                )
            case .ended:
                let start = now.addingTimeInterval(-120 * 60)
                let end = now.addingTimeInterval(-25 * 60)
                return GokeClassActivityState(
                    phase: .ended,
                    courseId: "preview-ended",
                    courseName: "大学物理",
                    teacher: "李华",
                    room: room,
                    colorIndex: 4,
                    periodRangeText: "第 3-4 节",
                    startDate: start,
                    endDate: end,
                    courseStartDate: start,
                    courseEndDate: end
                )
            }
        }
    }

    #Preview("Lock Screen · Awake") {
        VStack(spacing: 12) {
            ForEach(
                [ClassActivityPhase.upcoming, .inProgress, .breakBetweenClasses, .ended],
                id: \.self
            ) { phase in
                ClassLiveActivityLockScreenView(
                    attributes: ClassLiveActivityPreviewFixtures.attributes,
                    state: ClassLiveActivityPreviewFixtures.state(for: phase),
                    isStale: false
                )
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .padding()
        .environment(\.isLuminanceReduced, false)
    }

    #Preview("Lock Screen · AOD") {
        VStack(spacing: 12) {
            ForEach(
                [ClassActivityPhase.upcoming, .inProgress, .breakBetweenClasses, .ended],
                id: \.self
            ) { phase in
                ClassLiveActivityLockScreenView(
                    attributes: ClassLiveActivityPreviewFixtures.attributes,
                    state: ClassLiveActivityPreviewFixtures.state(for: phase),
                    isStale: false
                )
                .background(.black, in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .padding()
        .environment(\.colorScheme, .dark)
        .environment(\.isLuminanceReduced, true)
    }

    #Preview("Watch Small · Awake") {
        if #available(iOS 18.0, *) {
            VStack(spacing: 10) {
                ForEach(
                    [ClassActivityPhase.upcoming, .inProgress, .breakBetweenClasses, .ended],
                    id: \.self
                ) { phase in
                    ClassLiveActivityCompactSmallView(
                        state: ClassLiveActivityPreviewFixtures.state(for: phase)
                    )
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .padding()
            .environment(\.isLuminanceReduced, false)
        }
    }

    #Preview("Watch Small · AOD") {
        if #available(iOS 18.0, *) {
            VStack(spacing: 10) {
                ForEach(
                    [ClassActivityPhase.upcoming, .inProgress, .breakBetweenClasses, .ended],
                    id: \.self
                ) { phase in
                    ClassLiveActivityCompactSmallView(
                        state: ClassLiveActivityPreviewFixtures.state(for: phase)
                    )
                    .background(.black, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .padding()
            .environment(\.colorScheme, .dark)
            .environment(\.isLuminanceReduced, true)
        }
    }
#endif
