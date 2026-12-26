import Foundation
import GokeCore
import GokeCoreModel
import GokeShared
import SwiftUI

struct FocusTimerView: View {
    let initialTaskId: String?

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.gokePerformance) private var performance

    @State private var selectedTaskId: String?
    @State private var selectedMode: FocusMode = .POMODORO
    @State private var workMinutes: Int = FocusTimerState.defaultWorkMinutes
    @State private var breakMinutes: Int = FocusTimerState.defaultBreakMinutes
    @State private var pendingSwitchTask: GokeTask?

    private let workPresets = [15, 25, 45, 60]
    private let breakPresets = [5, 10, 15]

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    var body: some View {
        let manager = container.focusTimer
        let live = container.liveSnapshot
        let activeTasks = live.tasks.filter { !$0.done && !$0.dropped && $0.source != .PARCEL }
        let resolvedTaskId = manager.active?.taskId ?? selectedTaskId ?? initialTaskId ?? activeTasks.first?.id
        let selectedTask = resolvedTaskId.flatMap { id in live.tasks.first(where: { $0.id == id }) }
        let course = selectedTask?.courseId.flatMap { cid in live.courses.first(where: { $0.id == cid }) }

        ScrollView {
            VStack(spacing: 16) {
                if let banner = manager.completedBanner {
                    completedBannerCard(banner: banner, live: live, manager: manager)
                        .transition(simplifyMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }

                taskHeaderCard(
                    selectedTask: selectedTask,
                    course: course,
                    activeTasks: activeTasks,
                    isRunning: manager.active != nil
                )

                if manager.active == nil {
                    modeAndPresetCard
                        .transition(simplifyMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }

                clockCard(manager: manager, selectedTask: selectedTask, course: course)
            }
            .padding(16)
            .animation(GokeMotion.standard(reduceMotion: simplifyMotion), value: manager.completedBanner)
            .animation(GokeMotion.standard(reduceMotion: simplifyMotion), value: manager.active != nil)
        }
        .navigationTitle("专注计时")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    router.push(.focusStats)
                } label: {
                    Image(systemName: "chart.bar.xaxis")
                }
                .accessibilityLabel("专注统计")
            }
        }
        .onAppear {
            if selectedTaskId == nil {
                selectedTaskId = initialTaskId ?? manager.activeTaskId ?? activeTasks.first?.id
            }
            if let requestedId = initialTaskId, manager.hasActiveTimerForOtherTask(requestedId),
                let targetTask = live.tasks.first(where: { $0.id == requestedId })
            {
                pendingSwitchTask = targetTask
            }
            manager.refreshNow()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                manager.refreshNow()
            }
        }
        .alert(
            "切换专注任务？",
            isPresented: Binding(
                get: { pendingSwitchTask != nil },
                set: { if !$0 { pendingSwitchTask = nil } }
            )
        ) {
            Button("结束并切换") {
                guard let target = pendingSwitchTask else { return }
                pendingSwitchTask = nil
                let targetCourse = target.courseId.flatMap { cid in live.courses.first(where: { $0.id == cid }) }
                Task {
                    await manager.stopAndSave()
                    selectedTaskId = target.id
                    manager.start(
                        taskId: target.id,
                        taskTitle: target.title,
                        courseId: target.courseId,
                        courseName: targetCourse?.name,
                        mode: selectedMode,
                        workMinutes: workMinutes,
                        breakMinutes: breakMinutes
                    )
                }
            }
            Button("继续当前任务", role: .cancel) {
                pendingSwitchTask = nil
            }
        } message: {
            Text("当前正在专注「\(manager.taskTitle)」，是否结束当前计时并切换至「\(pendingSwitchTask?.title ?? "")」？")
        }
    }

    @ViewBuilder
    private func completedBannerCard(
        banner: CompletedFocusBanner,
        live: AppSnapshot,
        manager: FocusTimerManager
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(banner.fromBreak ? "休息结束" : "专注完成 · \(banner.focusedMinutes) 分钟")
                .font(.headline)
            Text(
                banner.fromBreak
                    ? "准备好开始下一轮专注了吗？"
                    : "已完成「\(banner.taskTitle)」的一轮专注，休息 \(banner.breakMinutes) 分钟或标记任务完成？"
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                if !banner.fromBreak {
                    Button("开始 \(banner.breakMinutes) 分钟休息") {
                        manager.startBreakFromBanner(in: live)
                    }
                    .buttonStyle(.borderedProminent)
                    if let task = live.tasks.first(where: { $0.id == banner.taskId }), !task.done {
                        Button("标记任务完成") {
                            var updated = task
                            updated.done = true
                            updated.doneAt = Int64(Date().timeIntervalSince1970 * 1000)
                            let cs = ChangeSet(
                                description: "完成任务：\(task.title)",
                                source: .MANUAL,
                                createdAt: updated.doneAt ?? 0,
                                changes: [.modify(before: .task(task), after: .task(updated))]
                            )
                            Task {
                                await container.actions.commit(cs, label: "已完成「\(task.title)」")
                                manager.dismissBanner()
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                }
                Button("关闭") {
                    manager.dismissBanner()
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private func taskHeaderCard(
        selectedTask: GokeTask?,
        course: Course?,
        activeTasks: [GokeTask],
        isRunning: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("当前关联任务")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Text(selectedTask?.title ?? "暂无未完成任务")
                    .font(.headline)
                    .lineLimit(2)
                Spacer(minLength: 8)
                if let course {
                    Text(course.name)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.tint.opacity(0.14), in: Capsule())
                }
            }
            if !isRunning && activeTasks.count > 1 {
                Picker(
                    "切换任务",
                    selection: Binding(
                        get: { selectedTask?.id ?? "" },
                        set: { selectedTaskId = $0 }
                    )
                ) {
                    ForEach(activeTasks) { task in
                        Text(task.title).tag(task.id)
                    }
                }
                .pickerStyle(.menu)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }

    private var modeAndPresetCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("计时模式", selection: $selectedMode) {
                Text("番茄钟").tag(FocusMode.POMODORO)
                Text("正计时").tag(FocusMode.STOPWATCH)
            }
            .pickerStyle(.segmented)

            if selectedMode == .POMODORO {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("专注时长")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        ForEach(workPresets, id: \.self) { mins in
                            Button("\(mins)m") {
                                workMinutes = mins
                            }
                            .buttonStyle(.bordered)
                            .tint(workMinutes == mins ? .accentColor : .secondary)
                        }
                    }
                    HStack {
                        Text("休息时长")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        ForEach(breakPresets, id: \.self) { mins in
                            Button("\(mins)m") {
                                breakMinutes = mins
                            }
                            .buttonStyle(.bordered)
                            .tint(breakMinutes == mins ? .accentColor : .secondary)
                        }
                    }
                }
                .transition(simplifyMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(16)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        .animation(GokeMotion.snappy(reduceMotion: simplifyMotion), value: selectedMode)
    }

    @ViewBuilder
    private func clockCard(
        manager: FocusTimerManager,
        selectedTask: GokeTask?,
        course: Course?
    ) -> some View {
        let displayMs: Int64 = {
            if let active = manager.active {
                return active.mode == .POMODORO
                    ? active.remainingMs(nowMs: manager.nowMs)
                    : active.elapsedMs(nowMs: manager.nowMs)
            }
            return selectedMode == .POMODORO ? Int64(workMinutes) * 60_000 : 0
        }()

        let statusText: String = {
            if let active = manager.active {
                if active.phase == .breakTime { return "休息中" }
                if active.isPaused { return "已暂停" }
                return active.mode == .POMODORO ? "番茄钟专注中" : "正计时专注中"
            }
            return selectedMode == .POMODORO
                ? "番茄钟 · 工作 \(workMinutes)m / 休息 \(breakMinutes)m"
                : "自由正计时 · 随时结束保存"
        }()

        let activeMode = manager.active?.mode ?? selectedMode
        let countsDown = activeMode == .POMODORO
        let clockText = FocusTimerManager.formatClock(ms: displayMs)

        VStack(spacing: 18) {
            Text(statusText)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(.tint.opacity(0.14), in: Capsule())
                .animation(GokeMotion.snappy(reduceMotion: simplifyMotion), value: statusText)

            Text(clockText)
                .font(.system(size: 56, weight: .bold, design: .rounded).monospacedDigit())
                .contentTransition(simplifyMotion ? .identity : .numericText(countsDown: countsDown))
                .animation(GokeMotion.snappy(reduceMotion: simplifyMotion), value: clockText)

            if let active = manager.active {
                HStack(spacing: 12) {
                    Button {
                        manager.togglePauseResume()
                    } label: {
                        Label(active.isPaused ? "继续" : "暂停", systemImage: active.isPaused ? "play.fill" : "pause.fill")
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        Task {
                            await manager.stopAndSave()
                        }
                    } label: {
                        Label("结束并保存", systemImage: "checkmark")
                    }
                    .buttonStyle(.bordered)

                    Button(role: .destructive) {
                        manager.cancelActive()
                    } label: {
                        Label("放弃", systemImage: "xmark")
                    }
                    .buttonStyle(.bordered)
                }
                .transition(simplifyMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
            } else {
                Button {
                    guard let task = selectedTask else { return }
                    manager.start(
                        taskId: task.id,
                        taskTitle: task.title,
                        courseId: task.courseId,
                        courseName: course?.name,
                        mode: selectedMode,
                        workMinutes: workMinutes,
                        breakMinutes: breakMinutes
                    )
                } label: {
                    Label("开始专注", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(selectedTask == nil)
                .transition(simplifyMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 20))
        .animation(GokeMotion.standard(reduceMotion: simplifyMotion), value: manager.active != nil)
    }
}
