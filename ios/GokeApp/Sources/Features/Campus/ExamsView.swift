import Foundation
import GokeCore
import GokeShared
import SwiftUI

/// 专用的「考试安排」页面：集中展示下一场考试倒计时、待考列表、缓考分组、
/// 默认折叠的已考完场次（含考后自动查分提示），以及支持缓考状态持久化与编辑/提醒跳转的详情面板。
struct ExamsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var grades: [JxfwGrade] = []
    @State private var hasSavedCredentials: Bool = false
    @State private var savedUsername: String = ""
    @State private var savedPassword: String = ""
    @State private var isSyncing: Bool = false
    @State private var syncBannerError: MappedGokeError?
    @State private var captchaChallenge: JxfwSliderChallenge?
    @State private var showCaptchaSheet: Bool = false

    @State private var selectedSemesterId: String?
    @State private var hasInitializedSemester: Bool = false
    @State private var finishedExpanded: Bool = false
    @State private var inspectedExamKey: String?
    @State private var pendingRouteAfterDismiss: GokeRoute?
    @State private var lastHandledJxfwAuthTick: Int?

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    private var now: LocalDateTime {
        LocalDateTime.now()
    }

    private var liveSnapshot: AppSnapshot {
        container.liveSnapshot
    }

    private var examSemesters: [Semester] {
        ExamSchedule.semestersWithExams(snapshot: liveSnapshot)
    }

    private var activeSemesterId: String? {
        guard let selectedSemesterId else { return nil }
        return examSemesters.contains(where: { $0.id == selectedSemesterId }) ? selectedSemesterId : nil
    }

    private func resolvedSchedule(now: LocalDateTime) -> ExamScheduleState {
        let settings = settingsStore.settings
        return container.examSchedule(
            now: now,
            grades: grades,
            manualDeferredKeys: settings.deferredExamKeys,
            dismissedAutoDeferredKeys: settings.dismissedAutoDeferredExamKeys,
            semesterId: activeSemesterId
        )
    }

    private func pendingGradeExamKeys(finishedExams: [ExamEntry], now: LocalDateTime) -> Set<String> {
        let settings = settingsStore.settings
        guard hasSavedCredentials, settings.autoGradeCheckEnabled else {
            return []
        }
        return Set(
            JxfwGradeCheck.pendingExamsForGradeCheck(
                finishedExams: finishedExams,
                now: now,
                grades: grades
            ).map(\.key)
        )
    }

    private func inspectedExam(in schedule: ExamScheduleState) -> ExamEntry? {
        guard let key = inspectedExamKey else { return nil }
        return schedule.upcoming.first(where: { $0.key == key })
            ?? schedule.deferred.first(where: { $0.key == key })
            ?? schedule.finished.first(where: { $0.key == key })
    }

    var body: some View {
        let currentNow = now
        let currentSchedule = resolvedSchedule(now: currentNow)
        let semesters = examSemesters

        Group {
            if currentSchedule.isEmpty && !isSyncing && syncBannerError == nil && semesters.count < 2 {
                emptyStateView
            } else {
                List {
                    summaryHeroSection(schedule: currentSchedule, now: currentNow)

                    if let syncBannerError {
                        errorBannerSection(syncBannerError)
                    }

                    if semesters.count >= 2 {
                        semesterFilterSection(semesters: semesters)
                    }

                    if currentSchedule.isEmpty {
                        Section {
                            emptyStateView
                                .padding(.vertical, GokeSpacing.md)
                        }
                        .listRowBackground(theme.surface)
                    } else {
                        if !currentSchedule.upcoming.isEmpty {
                            Section {
                                ForEach(currentSchedule.upcoming) { entry in
                                    examRowButton(entry: entry, now: currentNow, checkingGrade: false)
                                }
                            } header: {
                                Text("待考 · \(currentSchedule.upcoming.count)")
                                    .monospacedDigit()
                            }
                            .listRowBackground(theme.surface)
                        }

                        if !currentSchedule.deferred.isEmpty {
                            Section {
                                ForEach(currentSchedule.deferred) { entry in
                                    examRowButton(entry: entry, now: currentNow, checkingGrade: false)
                                }
                            } header: {
                                Text("缓考 · \(currentSchedule.deferred.count)")
                                    .monospacedDigit()
                            }
                            .listRowBackground(theme.surface)
                        }

                        if !currentSchedule.finished.isEmpty {
                            finishedSection(entries: currentSchedule.finished, now: currentNow)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .gokeRootScreen(background: .grouped)
                .refreshable {
                    await syncExamsFromPortal()
                }
            }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .gokeDetailScreen(title: "考试安排")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    openManualAddExam()
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("手动添加考试")

                Button {
                    router.push(.reminders)
                } label: {
                    Image(systemName: "bell")
                }
                .accessibilityLabel("考试提醒设置")

                Button {
                    if hasSavedCredentials && container.jxfwClient.isSupported {
                        Task { await syncExamsFromPortal() }
                    } else {
                        router.push(.jxfw(returnToCaller: true))
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .gokeSpinningSymbol(isActive: isSyncing)
                }
                .disabled(isSyncing)
                .accessibilityLabel(isSyncing ? "正在同步考试" : "同步考试安排")
            }
        }
        .sheet(isPresented: $showCaptchaSheet) {
            if let challenge = captchaChallenge {
                sliderCaptchaSheet(challenge: challenge)
            }
        }
        .sheet(
            item: Binding(
                get: { inspectedExam(in: currentSchedule) },
                set: { next in
                    inspectedExamKey = next?.key
                }
            ),
            onDismiss: {
                if let route = pendingRouteAfterDismiss {
                    pendingRouteAfterDismiss = nil
                    router.push(route)
                }
            }
        ) { entry in
            ExamDetailSheet(
                entry: entry,
                now: currentNow,
                onToggleDeferred: {
                    toggleDeferred(entry)
                },
                onEdit: {
                    pendingRouteAfterDismiss = editRoute(for: entry)
                    inspectedExamKey = nil
                },
                onOpenReminders: {
                    pendingRouteAfterDismiss = .reminders
                    inspectedExamKey = nil
                },
                onDelete: {
                    deleteExam(entry)
                }
            )
            .gokeSheet(detents: [.medium, .large])
        }
        .onAppear {
            if let lastTick = lastHandledJxfwAuthTick {
                if router.jxfwAuthTick != lastTick {
                    lastHandledJxfwAuthTick = router.jxfwAuthTick
                    Task { await syncExamsFromPortal() }
                }
            } else {
                lastHandledJxfwAuthTick = router.jxfwAuthTick
            }
        }
        .task {
            loadCachedGrades()
            await loadSavedCredentials()
            initializeSemesterSelectionIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: .gokeCampusGradesCacheDidChange)) { _ in
            loadCachedGrades()
        }
    }

    // MARK: - Hero Summary Card

    private func summaryHeroSection(schedule: ExamScheduleState, now: LocalDateTime) -> some View {
        let next = schedule.nextExam
        let labelText: String = {
            if next?.status == .inProgress { return "正在考试" }
            if next != nil { return "下一场考试" }
            return "考试安排"
        }()

        let heroText: String = {
            if next?.status == .inProgress {
                return "进行中"
            }
            if let next {
                let days = ExamSchedule.daysUntil(now: now, start: next.start)
                if days <= 0 { return "今天开考" }
                if days == 1 { return "明天开考" }
                return "还有 \(days) 天"
            }
            if !schedule.deferred.isEmpty {
                return "\(schedule.deferred.count) 场缓考"
            }
            if !schedule.finished.isEmpty {
                return "已全部考完"
            }
            return "—"
        }()

        let heroColor: Color = {
            if let next {
                if next.status == .inProgress || ExamSchedule.daysUntil(now: now, start: next.start) <= 0 {
                    return theme.error
                }
                return theme.accent
            }
            return theme.ink
        }()

        var statParts = [
            "待考 \(schedule.upcoming.count)",
            "已考完 \(schedule.finished.count)",
        ]
        if !schedule.deferred.isEmpty {
            statParts.append("缓考 \(schedule.deferred.count)")
        }
        let statsLine = statParts.joined(separator: " · ")

        return Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: GokeSpacing.md) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(labelText)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(theme.muted)

                        Text(heroText)
                            .font(.system(.title, design: .rounded, weight: .bold))
                            .monospacedDigit()
                            .contentTransition(simplifyMotion ? .identity : .numericText())
                            .animation(GokeMotion.snappy(reduceMotion: simplifyMotion), value: heroText)
                            .foregroundStyle(heroColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    syncActionButton
                }

                if let next {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(next.title)
                                .font(.headline)
                                .foregroundStyle(theme.ink)
                                .lineLimit(2)

                            if !next.badge.isEmpty && next.badge != "考试" {
                                examBadgeTag(next.badge)
                            }
                        }

                        let timeStr = formattedDateTimeRange(entry: next)
                        let locStr = formattedLocation(entry: next)
                        Text(locStr.isEmpty ? timeStr : "\(timeStr) · \(locStr)")
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(theme.muted)
                            .lineLimit(2)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        inspectedExamKey = next.key
                    }
                }

                HStack(spacing: 8) {
                    Text(statsLine)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(theme.muted)

                    Spacer(minLength: 4)

                    Button {
                        router.push(.reminders)
                    } label: {
                        Label(
                            settingsStore.settings.remindExam ? "提醒已开启" : "开启考试提醒",
                            systemImage: settingsStore.settings.remindExam ? "bell.badge.fill" : "bell"
                        )
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(theme.surface)
    }

    @ViewBuilder
    private var syncActionButton: some View {
        let canSyncDirectly = hasSavedCredentials && container.jxfwClient.isSupported
        Button {
            if canSyncDirectly {
                Task { await syncExamsFromPortal() }
            } else {
                router.push(.jxfw(returnToCaller: true))
            }
        } label: {
            if isSyncing {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("同步中")
                        .font(.subheadline.weight(.medium))
                }
            } else if canSyncDirectly {
                Label("同步考试", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.medium))
            } else {
                Text("绑定教务")
                    .font(.subheadline.weight(.medium))
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .disabled(isSyncing)
    }

    // MARK: - Error Banner & Semester Filter

    private func errorBannerSection(_ error: MappedGokeError) -> some View {
        GokeErrorBannerSection(
            message: error.message,
            retryTitle: "重试",
            onRetry: {
                Task { await syncExamsFromPortal() }
            },
            retryDisabled: isSyncing,
            secondaryTitle: "前往教务同步",
            onSecondaryAction: {
                router.push(.jxfw(returnToCaller: true))
            },
            suggestsPortalSelfCheck: error.suggestsPortalSelfCheck,
            diagnosticSource: "Exams",
            diagnosticDetail: error.diagnosticDetail
        )
    }

    private enum SemesterFilterID: Hashable {
        case all
        case semester(String)
    }

    private func semesterFilterSection(semesters: [Semester]) -> some View {
        var items: [GokeInlineFilterItem<SemesterFilterID>] = [
            GokeInlineFilterItem(id: .all, title: "全部学期")
        ]
        items.append(
            contentsOf: semesters.map {
                GokeInlineFilterItem(id: .semester($0.id), title: $0.name)
            }
        )
        let selectedFilterID: SemesterFilterID = activeSemesterId.map(SemesterFilterID.semester) ?? .all

        return Section {
            GokeInlineFilterStrip(
                items: items,
                selectedID: selectedFilterID
            ) { selection in
                switch selection {
                case .all:
                    selectedSemesterId = nil
                case .semester(let id):
                    selectedSemesterId = id
                }
            }
        }
        .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 2, trailing: 12))
        .listRowBackground(Color.clear)
    }

    // MARK: - Exam Rows & Finished Section

    private func finishedSection(entries: [ExamEntry], now: LocalDateTime) -> some View {
        let checkingKeys = pendingGradeExamKeys(finishedExams: entries, now: now)
        return Section {
            DisclosureGroup(isExpanded: $finishedExpanded) {
                ForEach(entries) { entry in
                    examRowButton(
                        entry: entry,
                        now: now,
                        checkingGrade: checkingKeys.contains(entry.key)
                    )
                }
            } label: {
                HStack(spacing: 6) {
                    Text("已考完（\(entries.count)）")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(theme.ink)
                    if !checkingKeys.isEmpty {
                        Image(systemName: "bell.badge")
                            .font(.caption)
                            .foregroundStyle(theme.accent)
                            .accessibilityLabel("自动查分中")
                    }
                }
            }
        }
        .listRowBackground(theme.surface)
    }

    private func examRowButton(entry: ExamEntry, now: LocalDateTime, checkingGrade: Bool) -> some View {
        let dimmed = entry.isDeferred || entry.isFinished
        let days = ExamSchedule.daysUntil(now: now, start: entry.start)
        let statusText: String = {
            switch entry.status {
            case .inProgress: return "进行中"
            case .deferred: return "已缓考"
            case .finished: return "已考完"
            case .upcoming:
                if days <= 0 { return "今天" }
                if days == 1 { return "明天" }
                return "\(days) 天后"
            }
        }()
        let statusColor: Color = {
            switch entry.status {
            case .inProgress: return theme.error
            case .upcoming: return days <= 0 ? theme.error : theme.accent
            case .deferred, .finished: return theme.muted
            }
        }()
        let secondaryTag: String? = {
            if entry.isDeferred && entry.deferredByGrade {
                return "成绩标注缓考"
            }
            if let week = entry.week {
                return "第 \(week) 周"
            }
            return nil
        }()
        let locationText = formattedLocation(entry: entry)

        return Button {
            inspectedExamKey = entry.key
        } label: {
            HStack(alignment: .center, spacing: GokeSpacing.md) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(entry.title)
                            .font(.body.weight(.medium))
                            .foregroundStyle(theme.ink)
                            .lineLimit(2)

                        if !entry.badge.isEmpty && entry.badge != "考试" {
                            examBadgeTag(entry.badge)
                        }
                    }

                    Text(formattedDateTimeRange(entry: entry))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)

                    if !locationText.isEmpty {
                        Text(locationText)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 4) {
                        if checkingGrade {
                            Image(systemName: "bell.badge")
                                .font(.caption)
                                .foregroundStyle(theme.accent)
                                .accessibilityLabel("自动查分中")
                        }
                        Text(statusText)
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(statusColor)
                            .lineLimit(1)
                    }

                    if let secondaryTag {
                        Text(secondaryTag)
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }
                }
            }
            .opacity(dimmed ? 0.65 : 1.0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func examBadgeTag(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(theme.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(theme.accentContainer.opacity(0.65), in: Capsule())
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        let canSync = hasSavedCredentials && container.jxfwClient.isSupported
        return ContentUnavailableView {
            Label("暂无考试安排", systemImage: "calendar.badge.clock")
        } description: {
            Text(
                canSync
                    ? "点击下方按钮从教务系统同步最新考场与座位号，或手动添加考试日程。"
                    : "绑定教务系统即可自动同步考试时间、考场与座位号，也可手动添加考试日程。"
            )
        } actions: {
            if !isSyncing {
                Button(canSync ? "同步考试" : "前往教务系统") {
                    if canSync {
                        Task { await syncExamsFromPortal() }
                    } else {
                        router.push(.jxfw(returnToCaller: true))
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            Button("手动添加考试") {
                openManualAddExam()
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Formatting

    private func formattedDateTimeRange(entry: ExamEntry) -> String {
        let d = entry.start.date
        let wd = Self.weekdayLabel(d.dayOfWeek)
        let startTime = String(format: "%02d:%02d", entry.start.time.hour, entry.start.time.minute)
        let endTime = String(format: "%02d:%02d", entry.end.time.hour, entry.end.time.minute)
        return "\(d.month)月\(d.day)日 \(wd) \(startTime)-\(endTime)"
    }

    private func formattedLocation(entry: ExamEntry) -> String {
        JxfwSyncMapper.formatExamLocation(
            location: entry.room,
            note: entry.note,
            seatSuffix: "号"
        ) ?? entry.room
    }

    private static func weekdayLabel(_ dayOfWeek: Int) -> String {
        switch dayOfWeek {
        case 1: "周一"
        case 2: "周二"
        case 3: "周三"
        case 4: "周四"
        case 5: "周五"
        case 6: "周六"
        case 7: "周日"
        default: ""
        }
    }

    // MARK: - Actions & Persistence

    private func initializeSemesterSelectionIfNeeded() {
        guard !hasInitializedSemester else { return }
        let semesters = examSemesters
        if let currentId = liveSnapshot.currentSemester?.id,
            semesters.contains(where: { $0.id == currentId })
        {
            selectedSemesterId = currentId
            hasInitializedSemester = true
        }
    }

    private func openManualAddExam() {
        router.push(.eventEdit(eventId: nil, initialDate: .today(), initialKind: .EXAM))
    }

    private func loadCachedGrades() {
        let defaults = container.appGroup.userDefaults
        if let data = defaults.data(forKey: CampusStorageKeys.gradesCache),
            let decoded = try? MintJSON.makeDecoder().decode([JxfwGrade].self, from: data)
        {
            grades = decoded
            ExamAutoDeferralSync.sync(
                snapshot: container.liveSnapshot,
                settings: settingsStore.settings,
                grades: decoded,
                source: .userMutation,
                container: container.appGroup
            )
        }
    }

    private func loadSavedCredentials() async {
        let account =
            ((try? await container.keychain.get(.jxfwAccount)) ?? nil)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let password = ((try? await container.keychain.get(.jxfwPassword)) ?? nil) ?? ""
        savedUsername = account
        savedPassword = password
        hasSavedCredentials = !account.isEmpty && !password.isEmpty
    }

    private func toggleDeferred(_ entry: ExamEntry) {
        settingsStore.update { st in
            if entry.isDeferred {
                st.deferredExamKeys.remove(entry.key)
                if entry.deferredByGrade {
                    st.dismissedAutoDeferredExamKeys.insert(entry.key)
                }
            } else {
                st.deferredExamKeys.insert(entry.key)
                st.dismissedAutoDeferredExamKeys.remove(entry.key)
            }
        }
        let autoDeferredChanged = ExamAutoDeferralSync.sync(
            snapshot: container.liveSnapshot,
            settings: settingsStore.settings,
            grades: grades,
            source: .settingsChanged,
            container: container.appGroup,
            reloadIfChanged: false
        )
        let snapshotSynced =
            (try? WidgetReloadCoordinator.shared.syncIfChanged(
                snapshot: container.liveSnapshot,
                settings: settingsStore.settings,
                kinds: [.examCountdown],
                source: .settingsChanged,
                container: container.appGroup
            )) ?? false
        if autoDeferredChanged && !snapshotSynced {
            WidgetReloadCoordinator.shared.reload(
                .examCountdown,
                source: .settingsChanged,
                container: container.appGroup
            )
        }
        GokeFeedback.play(.success)
    }

    private func editRoute(for entry: ExamEntry) -> GokeRoute {
        switch entry.sourceKind {
        case .course:
            return .courseEdit(courseId: entry.sourceId)
        case .task:
            return .todoEdit(taskId: entry.sourceId)
        case .event:
            return .eventEdit(eventId: entry.sourceId)
        }
    }

    private func deleteExam(_ entry: ExamEntry) {
        let snapshot = container.liveSnapshot
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let desc = "删除「\(entry.title)」"
        let label = "已删除「\(entry.title)」"
        let changes: [Change]

        switch entry.sourceKind {
        case .event:
            guard let event = snapshot.events.first(where: { $0.id == entry.sourceId }) else { return }
            changes = [.remove(before: .event(event))]
        case .course:
            guard let course = snapshot.courses.first(where: { $0.id == entry.sourceId }) else { return }
            var list: [Change] = [.remove(before: .course(course))]
            for ex in snapshot.exceptions where ex.courseId == course.id {
                list.append(.remove(before: .courseException(ex)))
            }
            changes = list
        case .task:
            guard let task = snapshot.tasks.first(where: { $0.id == entry.sourceId }) else { return }
            var list: [Change] = [.remove(before: .task(task))]
            for sub in TaskLogic.subtasks(snapshot.tasks, parentId: task.id) {
                list.append(.remove(before: .task(sub)))
            }
            changes = list
        }

        let cs = ChangeSet(
            description: desc,
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            _ = await actions.commit(cs, label: label)
        }
    }

    private func syncExamsFromPortal(retryLeft: Int = 1) async {
        guard container.jxfwClient.isSupported else {
            router.push(.jxfw(returnToCaller: true))
            return
        }
        await loadSavedCredentials()
        guard hasSavedCredentials else {
            router.push(.jxfw(returnToCaller: true))
            return
        }
        guard let semester = liveSnapshot.currentSemester else {
            syncBannerError = GokeErrorMapper.mapMessage("当前没有可用学期，请先在课表管理中创建学期。")
            return
        }

        isSyncing = true
        syncBannerError = nil
        defer { isSyncing = false }

        let defaults = container.appGroup.userDefaults
        let savedTerm =
            defaults.string(forKey: CampusStorageKeys.lastJxfwTerm)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let term = savedTerm.isEmpty ? JxfwParse.currentTerm(today: .today()) : savedTerm

        do {
            if !(await container.jxfwClient.isAuthenticated) {
                try await container.jxfwClient.login(username: savedUsername, password: savedPassword)
            }
            let fetchedExams: [JxfwExam]
            do {
                fetchedExams = try await container.jxfwClient.fetchExams(term: term)
            } catch let err as JxfwError where err.kind == .session {
                try await container.jxfwClient.login(username: savedUsername, password: savedPassword)
                fetchedExams = try await container.jxfwClient.fetchExams(term: term)
            }

            let changes = JxfwSyncMapper.examChanges(
                snapshot: container.snapshot,
                semester: semester,
                term: term,
                exams: fetchedExams
            )
            if changes.isEmpty {
                actions.showToast(message: "考试安排已是最新")
            } else {
                let cs = ChangeSet(
                    description: "同步教务考试安排",
                    source: .IMPORT,
                    createdAt: Int64(Date().timeIntervalSince1970 * 1000),
                    changes: changes
                )
                _ = await actions.commit(cs, label: "已更新考试安排")
            }
            GokeFeedback.play(.success)
        } catch let err as JxfwError where err.kind == .captcha && retryLeft > 0 {
            await presentCaptchaForRetry(retryLeft: retryLeft - 1)
        } catch {
            syncBannerError = GokeErrorMapper.map(error, fallback: "同步考试安排失败，请稍后重试")
        }
    }

    private func presentCaptchaForRetry(retryLeft: Int) async {
        let user = savedUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty else { return }
        do {
            if let challenge = try await container.jxfwClient.prepareLoginCaptcha(username: user) {
                captchaChallenge = challenge
                showCaptchaSheet = true
                return
            }
            await syncExamsFromPortal(retryLeft: retryLeft)
        } catch {
            syncBannerError = GokeErrorMapper.map(error, fallback: "准备登录验证失败，请稍后重试")
        }
    }

    @ViewBuilder
    private func sliderCaptchaSheet(challenge: JxfwSliderChallenge) -> some View {
        let client = container.jxfwClient
        let loginUser = savedUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        SliderCaptchaSheet(
            challenge: challenge,
            onVerify: { canvasLength, moveLength, tracks in
                try await client.verifyLoginCaptcha(
                    canvasLength: canvasLength,
                    moveLength: moveLength,
                    tracks: tracks
                )
            },
            onReload: { try await client.prepareLoginCaptcha(username: loginUser) },
            onSolved: {
                showCaptchaSheet = false
                captchaChallenge = nil
                Task { await syncExamsFromPortal(retryLeft: 0) }
            },
            onCancel: {
                showCaptchaSheet = false
                captchaChallenge = nil
            }
        )
    }
}

// MARK: - Exam Detail Sheet

private struct ExamDetailSheet: View {
    let entry: ExamEntry
    let now: LocalDateTime
    let onToggleDeferred: () -> Void
    let onEdit: () -> Void
    let onOpenReminders: () -> Void
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.gokeTheme) private var theme

    private var dateTimeText: String {
        let d = entry.start.date
        let weekdays = ["", "周一", "周二", "周三", "周四", "周五", "周六", "周日"]
        let wd = (1...7).contains(d.dayOfWeek) ? weekdays[d.dayOfWeek] : ""
        let start = String(format: "%02d:%02d", entry.start.time.hour, entry.start.time.minute)
        let end = String(format: "%02d:%02d", entry.end.time.hour, entry.end.time.minute)
        return "\(d.year)年\(d.month)月\(d.day)日 \(wd) \(start)–\(end)"
    }

    private var statusBadgeText: String {
        switch entry.status {
        case .inProgress: return "进行中"
        case .deferred: return "已缓考"
        case .finished: return "已考完"
        case .upcoming:
            let days = ExamSchedule.daysUntil(now: now, start: entry.start)
            if days <= 0 { return "今天开考" }
            if days == 1 { return "明天开考" }
            return "还有 \(days) 天"
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .center, spacing: 8) {
                            Text(entry.title)
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(theme.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            Text(statusBadgeText)
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(entry.isDeferred || entry.isFinished ? theme.muted : theme.accent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    (entry.isDeferred || entry.isFinished ? theme.fill : theme.accentContainer),
                                    in: Capsule()
                                )
                        }

                        if !entry.badge.isEmpty && entry.badge != "考试" {
                            Text(entry.badge)
                                .font(.caption)
                                .foregroundStyle(theme.muted)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listRowBackground(theme.surface)

                Section("考试详情") {
                    LabeledContent("时间") {
                        Text(dateTimeText)
                            .monospacedDigit()
                            .multilineTextAlignment(.trailing)
                    }

                    if let week = entry.week {
                        LabeledContent("周次") {
                            Text("第 \(week) 周")
                                .monospacedDigit()
                        }
                    }

                    if !entry.room.isEmpty {
                        LabeledContent("考场") {
                            Text(entry.room)
                                .monospacedDigit()
                                .multilineTextAlignment(.trailing)
                        }
                    }

                    if let seat = entry.seat, !seat.isEmpty {
                        LabeledContent("座位号") {
                            Text("\(seat) 号")
                                .monospacedDigit()
                                .fontWeight(.semibold)
                                .foregroundStyle(theme.accent)
                        }
                    }

                    if !entry.teacher.isEmpty {
                        LabeledContent("任课教师") {
                            Text(entry.teacher)
                        }
                    }

                    if !entry.note.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("备注")
                                .font(.caption)
                                .foregroundStyle(theme.muted)
                            Text(entry.note)
                                .font(.subheadline)
                                .foregroundStyle(theme.ink)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    }

                    if entry.deferredByGrade {
                        Label("已由教务成绩记录自动识别为缓考", systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(theme.accent)
                    }
                }
                .listRowBackground(theme.surface)

                Section {
                    Button {
                        onToggleDeferred()
                        dismiss()
                    } label: {
                        Label(
                            entry.isDeferred ? "取消缓考标记" : "标记为缓考",
                            systemImage: entry.isDeferred
                                ? "arrow.uturn.backward.circle" : "clock.badge.exclamationmark"
                        )
                    }

                    Button {
                        onEdit()
                    } label: {
                        Label("编辑考试", systemImage: "pencil")
                    }

                    Button {
                        onOpenReminders()
                    } label: {
                        Label("考试提醒设置", systemImage: "bell.badge")
                    }
                }
                .listRowBackground(theme.surface)

                Section {
                    Button(role: .destructive) {
                        onDelete()
                        dismiss()
                    } label: {
                        Label("删除考试", systemImage: "trash")
                    }
                }
                .listRowBackground(theme.surface)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("考试详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
