import ActivityKit
import GokeCoreModel
import GokeShared
import SwiftUI
import WidgetKit

/// Lock Screen and Dynamic Island Live Activity for an active Focus Timer session.
struct GokeFocusLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: GokeFocusActivityAttributes.self) { context in
            FocusLiveActivityLockScreenView(state: context.state)
                .widgetURL(URL(string: "goke://focus/\(context.attributes.taskId)"))
                .activitySystemActionForegroundColor(.primary)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(
                        state.isBreak ? "休息中" : (state.isPaused ? "已暂停" : "专注中"),
                        systemImage: state.isBreak ? "cup.and.saucer.fill" : "timer"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.mint)
                    .padding(.leading, 6)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    FocusLiveActivityTimerText(state: state)
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.trailing, 6)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(state.taskTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if let courseName = state.courseName, !courseName.isEmpty {
                            Text(courseName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 4)
                }
            } compactLeading: {
                Image(systemName: state.isBreak ? "cup.and.saucer.fill" : "timer")
                    .foregroundStyle(.mint)
            } compactTrailing: {
                FocusLiveActivityTimerText(state: state)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(maxWidth: 52)
            } minimal: {
                Image(systemName: "timer")
                    .foregroundStyle(.mint)
            }
            .widgetURL(URL(string: "goke://focus/\(context.attributes.taskId)"))
            .keylineTint(.mint)
        }
    }
}

private struct FocusLiveActivityLockScreenView: View {
    let state: GokeFocusActivityState

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: state.isBreak ? "cup.and.saucer.fill" : "timer")
                .font(.title3)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.taskTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(state.isBreak ? "休息中" : (state.isPaused ? "已暂停" : (state.mode == .POMODORO ? "番茄钟" : "正计时")))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let courseName = state.courseName, !courseName.isEmpty {
                        Text("· \(courseName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 8)
            FocusLiveActivityTimerText(state: state)
                .font(.title2.weight(.bold).monospacedDigit())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private struct FocusLiveActivityTimerText: View {
    let state: GokeFocusActivityState

    var body: some View {
        if state.isPaused {
            Text(state.pausedDisplayText)
        } else if state.mode == .POMODORO, state.endDate > state.startDate {
            Text(timerInterval: state.startDate...state.endDate, countsDown: true)
        } else {
            Text(state.startDate, style: .timer)
        }
    }
}
