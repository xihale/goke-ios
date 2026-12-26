import Foundation
import GokeCore
import GokeCoreModel
import GokeShared
import SwiftUI

struct FocusTimerView: View {
    let initialTaskId: String?

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(\.gokeTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.gokePerformance) private var performance

    @ScaledMetric(relativeTo: .subheadline) private var presetMinWidth: CGFloat = 68
    @ScaledMetric(relativeTo: .largeTitle) private var clockFontSize: CGFloat = 56

    @State private var selectedTaskId: String?
    @State private var selectedMode: FocusMode = .POMODORO
    @State private var workMinutes: Int = FocusTimerState.defaultWorkMinutes
    @State private var breakMinutes: Int = FocusTimerState.defaultBreakMinutes
    @State private var pendingSwitchTask: GokeTask?
    @State private var showCancelConfirm = false

    private let workPresets = [15, 25, 45, 60]
    private let breakPresets = [5, 10, 15]

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    private var presetColumns: [GridItem] {
        [GridItem(.adaptive(minimum: presetMinWidth), spacing: GokeSpacing.sm)]
    }

    var body: some View {
        let manager = container.focusTimer
        let live = container.liveSnapshot
        let activeTasks = live.tasks.filter { !$0.done && !$0.dropped && $0.source != .PARCEL }
        let resolvedTaskId = manager.active?.taskId ?? selectedTaskId ?? initialTaskId ?? activeTasks.first?.id
        let selectedTask = resolvedTaskId.flatMap { id in live.tasks.first(where: { $0.id == id }) }
        let course = selectedTask?.courseId.flatMap { cid in live.courses.first(where: { $0.id == cid }) }

        List {
            if let banner = manager.completedBanner {
                completedBannerSection(banner: banner, live: live, manager: manager)
                    .transition(simplifyMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }

            taskHeaderSection(
                selectedTask: selectedTask,
                course: course,
                activeTasks: activeTasks,
                isRunning: manager.active != nil
            )

            if manager.active == nil {
                modeAndPresetSection
                    .transition(simplifyMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }

            clockSection(manager: manager, selectedTask: selectedTask, course: course)
        }
        .animation(GokeMotion.standard(reduceMotion: simplifyMotion), value: manager.completedBanner)
        .animation(GokeMotion.standard(reduceMotion: simplifyMotion), value: manager.active != nil)
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .gokeRootScreen(background: .grouped)
        .gokeDetailScreen(title: "专注计时")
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
        .confirmationDialog("放弃本次专注？", isPresented: $showCancelConfirm, titleVisibility: .visible) {
            Button("放弃并清除计时", role: .destructive) {
                manager.cancelActive()
            }
            Button("继续专注", role: .cancel) {}
        } message: {
            Text("放弃后本次计时不会被保存至专注统计。")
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
    private func completedBannerSection(
        banner: CompletedFocusBanner,
        live: AppSnapshot,
        manager: FocusTimerManager
    ) -> some View {
        Section {
            VStack(alignment: .leading, spacing: GokeSpacing.md) {
                Text(banner.fromBreak ? "休息结束" : "专注完成 · \(banner.focusedMinutes) 分钟")
                    .font(.headline)
                    .foregroundStyle(theme.primaryLabel)
                Text(
                    banner.fromBreak
                        ? "准备好开始下一轮专注了吗？"
                        : "已完成「\(banner.taskTitle)」的一轮专注，休息 \(banner.breakMinutes) 分钟或标记任务完成？"
                )
                .font(.subheadline)
                .foregroundStyle(theme.secondaryLabel)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: GokeSpacing.sm) {
                        completedBannerActions(banner: banner, live: live, manager: manager)
                    }
                    VStack(alignment: .leading, spacing: GokeSpacing.sm) {
                        completedBannerActions(banner: banner, live: live, manager: manager)
                    }
                }
            }
            .padding(.vertical, GokeSpacing.xs)
            .listRowBackground(theme.accentContainer)
        }
    }

    @ViewBuilder
    private func completedBannerActions(
        banner: CompletedFocusBanner,
        live: AppSnapshot,
        manager: FocusTimerManager
    ) -> some View {
        if !banner.fromBreak {
            Button("开始 \(banner.breakMinutes) 分钟休息") {
                manager.startBreakFromBanner(in: live)
            }
            .buttonStyle(.borderedProminent)
            .tint(theme.accent)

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

    @ViewBuilder
    private func taskHeaderSection(
        selectedTask: GokeTask?,
        course: Course?,
        activeTasks: [GokeTask],
        isRunning: Bool
    ) -> some View {
        Section("当前关联任务") {
            HStack(spacing: GokeSpacing.sm) {
                Text(selectedTask?.title ?? "暂无未完成任务")
                    .font(.headline)
                    .foregroundStyle(theme.primaryLabel)
                    .lineLimit(2)
                Spacer(minLength: GokeSpacing.sm)
                if let course {
                    Text(course.name)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme.onAccentContainer)
                        .padding(.horizontal, GokeSpacing.sm)
                        .padding(.vertical, GokeSpacing.xs)
                        .background(theme.accentContainer, in: Capsule())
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
    }

    private var modeAndPresetSection: some View {
        Section("计时设置") {
            Picker("计时模式", selection: $selectedMode) {
                Text("番茄钟").tag(FocusMode.POMODORO)
                Text("正计时").tag(FocusMode.STOPWATCH)
            }
            .pickerStyle(.segmented)

            if selectedMode == .POMODORO {
                presetGroup(title: "专注时长", presets: workPresets, selectedMinutes: workMinutes) { mins in
                    workMinutes = mins
                }
                presetGroup(title: "休息时长", presets: breakPresets, selectedMinutes: breakMinutes) { mins in
                    breakMinutes = mins
                }
            }
        }
        .animation(GokeMotion.snappy(reduceMotion: simplifyMotion), value: selectedMode)
    }

    private func presetGroup(
        title: String,
        presets: [Int],
        selectedMinutes: Int,
        onSelect: @escaping (Int) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: GokeSpacing.sm) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(theme.secondaryLabel)

            LazyVGrid(columns: presetColumns, spacing: GokeSpacing.sm) {
                ForEach(presets, id: \.self) { mins in
                    presetButton(minutes: mins, isSelected: selectedMinutes == mins) {
                        onSelect(mins)
                    }
                }
                .transition(simplifyMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, GokeSpacing.xs)
    }

    @ViewBuilder
    private func presetButton(
        minutes: Int,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        if isSelected {
            Button(action: action) {
                presetButtonLabel(minutes: minutes)
            }
            .buttonStyle(.borderedProminent)
            .tint(theme.accent)
            .accessibilityAddTraits(.isSelected)
        } else {
            Button(action: action) {
                presetButtonLabel(minutes: minutes)
            }
            .buttonStyle(.bordered)
            .tint(theme.muted)
        }
    }

    private func presetButtonLabel(minutes: Int) -> some View {
        Text("\(minutes)m")
            .font(.subheadline.weight(.medium).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .frame(maxWidth: .infinity)
            .gokeMinTapTarget(44)
    }

    @ViewBuilder
    private func clockSection(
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

        Section {
            VStack(spacing: GokeSpacing.lg) {
                Text(statusText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.onAccentContainer)
                    .padding(.horizontal, GokeSpacing.md)
                    .padding(.vertical, GokeSpacing.xs)
                    .background(theme.accentContainer, in: Capsule())
                    .animation(GokeMotion.snappy(reduceMotion: simplifyMotion), value: statusText)

                Text(clockText)
                    .font(.system(size: clockFontSize, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(theme.primaryLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(simplifyMotion ? .identity : .numericText(countsDown: countsDown))
                    .animation(GokeMotion.snappy(reduceMotion: simplifyMotion), value: clockText)

                if let active = manager.active {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: GokeSpacing.md) {
                            activeTimerControls(active: active, manager: manager)
                        }
                        VStack(spacing: GokeSpacing.sm) {
                            activeTimerControls(active: active, manager: manager, expandFullWidth: true)
                        }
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
                    .tint(theme.accent)
                    .controlSize(.large)
                    .disabled(selectedTask == nil)
                    .transition(simplifyMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, GokeSpacing.lg)
            .animation(GokeMotion.standard(reduceMotion: simplifyMotion), value: manager.active != nil)
        }
    }

    @ViewBuilder
    private func activeTimerControls(
        active: FocusTimerState,
        manager: FocusTimerManager,
        expandFullWidth: Bool = false
    ) -> some View {
        Button {
            manager.togglePauseResume()
        } label: {
            Label(active.isPaused ? "继续" : "暂停", systemImage: active.isPaused ? "play.fill" : "pause.fill")
                .frame(maxWidth: expandFullWidth ? .infinity : nil)
        }
        .buttonStyle(.borderedProminent)
        .tint(theme.accent)

        Button {
            Task {
                await manager.stopAndSave()
            }
        } label: {
            Label("结束并保存", systemImage: "checkmark")
                .frame(maxWidth: expandFullWidth ? .infinity : nil)
        }
        .buttonStyle(.bordered)

        Button(role: .destructive) {
            showCancelConfirm = true
        } label: {
            Label("放弃", systemImage: "xmark")
                .frame(maxWidth: expandFullWidth ? .infinity : nil)
        }
        .buttonStyle(.bordered)
    }
}
