import GokeCore
import GokeShared
import SwiftUI

// MARK: - Timeline Drag State Models

fileprivate struct TimelineDrawerDragSession: Equatable {
    let task: GokeTask
    let durationMinutes: Int
    var rootLocation: CGPoint
    var targetDate: LocalDate?
    var snappedMinute: Int?
}

fileprivate struct TimelineBlockMoveSession: Equatable {
    let task: GokeTask
    let sourceDate: LocalDate
    let originalStartMinute: Int
    let durationMinutes: Int
    var targetDate: LocalDate
    var snappedMinute: Int
    var translation: CGSize
}

private struct TimelineAllDayOverflowTarget: Identifiable, Hashable {
    let date: LocalDate
    var id: LocalDate { date }
}

private enum TimelineAllDayOverflowAction {
    case openEvent(Event)
    case openSubscribedEvent(Event, String)
    case openTask(String)
}

fileprivate struct TimelineBlockResizeSession: Equatable {
    let task: GokeTask
    let startMinute: Int
    let originalDurationMinutes: Int
    var snappedDurationMinutes: Int
}

fileprivate struct TimelineViewportBoundsKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

fileprivate struct TimelineColumnsBoundsKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

fileprivate struct TimelineScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        if let next = nextValue() { value = next }
    }
}

/// Plain non-observable reference holder for scroll and column bounds reported via
/// `.onPreferenceChange`. None of these coordinates are read during `body` rendering,
/// so mutating them on every scroll frame avoids SwiftUI body invalidation.
@MainActor
private final class TimelineGeometryBox {
    var viewportBounds: CGRect = .zero
    var columnsBounds: CGRect = .zero
    var scrollContentTopY: CGFloat = 0
}

// MARK: - CalendarTimelineView (Day & 3-Day 24-Hour Timeline with Drag Time-Blocking)

typealias CalendarTimelinePageBuilder =
    @MainActor ([LocalDate], LocalDateTime, Bool) -> CalendarTimelinePageView

struct CalendarTimelineView<PagedCanvas: View>: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(\.gokeTheme) private var theme

    let dates: [LocalDate]
    let selectedDate: LocalDate
    let today: LocalDate
    let now: LocalDateTime
    let simplifyMotion: Bool
    @Binding var isDragging: Bool
    let onSelectDate: (LocalDate) -> Void
    let onStepPage: (Int) -> Void
    let onGotoToday: () -> Void
    let onOpenCourse: (CourseOccurrence) -> Void
    let onOpenEvent: (Event) -> Void
    let onOpenSubscribedEvent: (Event, String) -> Void
    let pagedCanvas: @MainActor (@escaping CalendarTimelinePageBuilder) -> PagedCanvas

    @State private var drawerExpanded: Bool = false
    @State private var filter: UnscheduledTaskFilter = .today
    @State private var tapToPlaceTask: GokeTask?
    @State private var activeBlockTask: GokeTask?
    @State private var pendingRouteAfterBlockDismiss: GokeSheet?
    @State private var overflowAllDayTarget: TimelineAllDayOverflowTarget?
    @State private var pendingOverflowAction: TimelineAllDayOverflowAction?

    @State private var drawerDrag: TimelineDrawerDragSession?
    @State private var blockMove: TimelineBlockMoveSession?
    @State private var blockResize: TimelineBlockResizeSession?
    @State private var lastSnapKey: String?

    @State private var cache = CalendarTimelineCacheBox()
    @State private var geometry = TimelineGeometryBox()
    @State private var autoScrollAnchorHour: Int?
    @State private var syncedAnchorHour: Int?

    init(
        dates: [LocalDate],
        selectedDate: LocalDate,
        today: LocalDate,
        now: LocalDateTime,
        simplifyMotion: Bool,
        isDragging: Binding<Bool>,
        onSelectDate: @escaping (LocalDate) -> Void,
        onStepPage: @escaping (Int) -> Void,
        onGotoToday: @escaping () -> Void,
        onOpenCourse: @escaping (CourseOccurrence) -> Void,
        onOpenEvent: @escaping (Event) -> Void,
        onOpenSubscribedEvent: @escaping (Event, String) -> Void,
        @ViewBuilder pagedCanvas: @escaping @MainActor (@escaping CalendarTimelinePageBuilder) -> PagedCanvas
    ) {
        self.dates = dates
        self.selectedDate = selectedDate
        self.today = today
        self.now = now
        self.simplifyMotion = simplifyMotion
        self._isDragging = isDragging
        self.onSelectDate = onSelectDate
        self.onStepPage = onStepPage
        self.onGotoToday = onGotoToday
        self.onOpenCourse = onOpenCourse
        self.onOpenEvent = onOpenEvent
        self.onOpenSubscribedEvent = onOpenSubscribedEvent
        self.pagedCanvas = pagedCanvas
    }

    private let hourHeight: CGFloat = 64
    private let gutterWidth: CGFloat = 48
    private let coordinateSpaceName = "gokeTimelineRoot"
    private let durationPresets: [Int] = [15, 30, 45, 60, 90, 120]

    private var minuteHeight: CGFloat { hourHeight / 60.0 }
    private var isAnyDragging: Bool { drawerDrag != nil || blockMove != nil || blockResize != nil }
    private var dayCount: Int { max(1, dates.count) }
    private var defaultBlockMinutes: Int { settingsStore.settings.defaultBlockMinutes }

    private var unscheduledTasks: [GokeTask] {
        cache.unscheduledTasks(
            tasks: container.liveSnapshot.tasks,
            filter: filter,
            snapshotRevision: container.snapshotRevision,
            now: now
        )
    }

    private var totalUnscheduledCount: Int {
        cache.totalUnscheduledCount(
            tasks: container.liveSnapshot.tasks,
            snapshotRevision: container.snapshotRevision,
            now: now
        )
    }

    var body: some View {
        let includesToday = dates.contains(today)

        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                headerStrip(includesToday: includesToday)

                if let pending = tapToPlaceTask {
                    tapToPlaceBanner(pending)
                }

                pagedCanvas { pageDates, pageNow, isActivePage in
                    CalendarTimelinePageView(
                        dates: pageDates,
                        today: today,
                        now: pageNow,
                        isActivePage: isActivePage,
                        simplifyMotion: simplifyMotion,
                        coordinateSpaceName: coordinateSpaceName,
                        hourHeight: hourHeight,
                        gutterWidth: gutterWidth,
                        isAnyDragging: isAnyDragging,
                        tapToPlaceTask: tapToPlaceTask,
                        drawerDrag: drawerDrag,
                        blockMove: $blockMove,
                        blockResize: $blockResize,
                        lastSnapKey: $lastSnapKey,
                        autoScrollAnchorHour: $autoScrollAnchorHour,
                        syncedAnchorHour: $syncedAnchorHour,
                        onClearTapToPlace: { tapToPlaceTask = nil },
                        onOpenBlockSheet: { activeBlockTask = $0 },
                        onOpenAllDayOverflow: { date in
                            overflowAllDayTarget = TimelineAllDayOverflowTarget(date: date)
                        },
                        onOpenCourse: onOpenCourse,
                        onOpenEvent: onOpenEvent,
                        onOpenSubscribedEvent: onOpenSubscribedEvent,
                        onCommitSchedule: { task, targetDate, startMinute, durationMinutes, isReschedule in
                            commitSchedule(
                                task: task,
                                targetDate: targetDate,
                                startMinute: startMinute,
                                durationMinutes: durationMinutes,
                                isReschedule: isReschedule
                            )
                        },
                        onCommitResize: { task, durationMinutes in
                            commitResize(task: task, durationMinutes: durationMinutes)
                        },
                        onMaybeAutoScroll: { rootY in
                            maybeTriggerAutoScroll(rootY: rootY)
                        }
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                unscheduledDrawer()
            }
            .coordinateSpace(name: coordinateSpaceName)
            .onPreferenceChange(TimelineViewportBoundsKey.self) { geometry.viewportBounds = $0 }
            .onPreferenceChange(TimelineColumnsBoundsKey.self) { geometry.columnsBounds = $0 }
            .onPreferenceChange(TimelineScrollOffsetKey.self) { topY in
                guard let topY else { return }
                geometry.scrollContentTopY = topY
                updateSyncedAnchorHourIfNeeded()
            }

            if let session = drawerDrag {
                floatingDragGhost(session: session)
            }
        }
        .onChange(of: isAnyDragging) { _, dragging in
            if isDragging != dragging {
                isDragging = dragging
            }
        }
        .onDisappear {
            if isDragging {
                isDragging = false
            }
        }
        .onChange(of: container.snapshotRevision) { _, _ in
            guard let pending = tapToPlaceTask else { return }
            let latest = container.liveSnapshot.tasks.first {
                $0.id == pending.id && $0.deletedAt == nil && !$0.done && $0.blockStart == nil
            }
            tapToPlaceTask = latest
        }
        .sheet(
            item: $activeBlockTask,
            onDismiss: {
                if let pending = pendingRouteAfterBlockDismiss {
                    pendingRouteAfterBlockDismiss = nil
                    router.present(pending)
                }
            }
        ) { task in
            let latest = container.liveSnapshot.tasks.first { $0.id == task.id && $0.deletedAt == nil } ?? task
            blockQuickActionSheet(task: latest)
                .gokeSheet(detents: [.medium])
        }
        .sheet(
            item: $overflowAllDayTarget,
            onDismiss: {
                if let action = pendingOverflowAction {
                    pendingOverflowAction = nil
                    switch action {
                    case .openEvent(let event):
                        onOpenEvent(event)
                    case .openSubscribedEvent(let event, let title):
                        onOpenSubscribedEvent(event, title)
                    case .openTask(let taskId):
                        router.present(.todoEdit(taskId: taskId))
                    }
                }
            }
        ) { target in
            let targetLayouts = cache.dayLayouts(
                dates: [target.date],
                defaultBlockMinutes: defaultBlockMinutes,
                snapshotRevision: container.snapshotRevision,
                snapshot: container.liveSnapshot,
                subscriptionRevision: container.calendarSubscriptions.revision,
                subscribedEvents: container.calendarSubscriptions.enabledOverlayEvents
            )
            let items = targetLayouts.first?.allDayItems ?? []
            allDayOverflowSheet(date: target.date, items: items)
                .gokeSheet(detents: [.medium])
        }
    }

    // MARK: - Day Header Strip

    private var previousPeriodAccessibilityLabel: String {
        dates.count > 1 ? "前三天" : "前一天"
    }

    private var nextPeriodAccessibilityLabel: String {
        dates.count > 1 ? "后三天" : "后一天"
    }

    private func headerStrip(includesToday: Bool) -> some View {
        VStack(spacing: 4) {
            if !includesToday {
                HStack {
                    Spacer()
                    Button("回今天", action: onGotoToday)
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
            }

            HStack(spacing: 0) {
                Button {
                    guard !isAnyDragging else { return }
                    onStepPage(-1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: gutterWidth, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(previousPeriodAccessibilityLabel)

                HStack(spacing: 0) {
                    ForEach(dates, id: \.self) { date in
                        let isToday = date == today
                        let isSelected = date == selectedDate
                        Button {
                            onSelectDate(date)
                        } label: {
                            VStack(spacing: 2) {
                                Text(shortWeekdayLabel(date.dayOfWeek))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(isToday ? Color.accentColor : Color.secondary)
                                ZStack {
                                    if isToday {
                                        Circle()
                                            .fill(Color.accentColor)
                                            .frame(width: 28, height: 28)
                                    } else if isSelected {
                                        Circle()
                                            .fill(Color.accentColor.opacity(0.16))
                                            .frame(width: 28, height: 28)
                                    }
                                    Text("\(date.day)")
                                        .font(.subheadline.weight((isToday || isSelected) ? .bold : .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(
                                            isToday ? theme.onAccent : (isSelected ? theme.accent : theme.ink))
                                }
                                .frame(width: 28, height: 28)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .overlay(alignment: .trailing) {
                    Button {
                        guard !isAnyDragging else { return }
                        onStepPage(1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(nextPeriodAccessibilityLabel)
                }
            }
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
            .simultaneousGesture(headerSwipeGesture)
        }
        .background(theme.systemBackground)
    }

    private var headerSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 28, coordinateSpace: .local)
            .onEnded { value in
                guard !isAnyDragging else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) >= 48, abs(dx) > abs(dy) * 1.5 else { return }
                onStepPage(dx < 0 ? 1 : -1)
            }
    }

    // MARK: - Tap-to-Place Banner

    private func tapToPlaceBanner(_ task: GokeTask) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.badge.checkmark")
                .foregroundStyle(Color.accentColor)
            Text("轻触时间格放置「\(task.title)」")
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("取消") {
                tapToPlaceTask = nil
            }
            .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.12))
    }

    // MARK: - All-Day Overflow Sheet

    private func allDayOverflowSheet(date: LocalDate, items: [AgendaItem]) -> some View {
        NavigationStack {
            List {
                ForEach(items) { item in
                    switch item {
                    case .event(let event, _, _, _):
                        Button {
                            pendingOverflowAction = .openEvent(event)
                            overflowAllDayTarget = nil
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(theme.secondary)
                                    .frame(width: 8, height: 8)
                                Text(event.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                            }
                        }
                    case .subscribedEvent(let event, _, _, _, _, let subscriptionTitle):
                        let pair = theme.courseColor(index: event.colorIndex)
                        Button {
                            pendingOverflowAction = .openSubscribedEvent(event, subscriptionTitle)
                            overflowAllDayTarget = nil
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(pair.barColor)
                                    .frame(width: 8, height: 8)
                                Text(event.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                Spacer()
                                Text(subscriptionTitle.isEmpty ? "只读" : subscriptionTitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    case .task(let task, _, _):
                        Button {
                            pendingOverflowAction = .openTask(task.id)
                            overflowAllDayTarget = nil
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(theme.accent)
                                    .frame(width: 8, height: 8)
                                Text(task.title)
                                    .font(.subheadline.weight(.medium))
                                    .strikethrough(task.done)
                                    .foregroundStyle(task.done ? .secondary : .primary)
                                    .lineLimit(2)
                            }
                        }
                    default:
                        EmptyView()
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("\(date.month)月\(date.day)日 · 全天")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { overflowAllDayTarget = nil }
                }
            }
        }
    }

    // MARK: - Collapsible Unscheduled Todo Drawer

    private func unscheduledDrawer() -> some View {
        VStack(spacing: 8) {
            Button {
                withAnimation(GokeMotion.standard(reduceMotion: simplifyMotion)) {
                    drawerExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Text("未排期 (\(totalUnscheduledCount))")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("长按拖动或轻触放置")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Image(systemName: drawerExpanded ? "chevron.down" : "chevron.up")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if drawerExpanded {
                let tasks = unscheduledTasks
                VStack(spacing: 8) {
                    Picker("筛选", selection: $filter) {
                        Text("今天").tag(UnscheduledTaskFilter.today)
                        Text("收集箱").tag(UnscheduledTaskFilter.inbox)
                        Text("全部").tag(UnscheduledTaskFilter.all)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)

                    if tasks.isEmpty {
                        if totalUnscheduledCount > 0 && filter != .all {
                            let emptyText = filter == .today ? "今天暂无未排期任务" : "收集箱暂无未排期任务"
                            HStack(spacing: 8) {
                                Text(emptyText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Button("查看全部 (\(totalUnscheduledCount))") {
                                    withAnimation(GokeMotion.standard(reduceMotion: simplifyMotion)) {
                                        filter = .all
                                    }
                                }
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                        } else {
                            Text("暂无未排期任务")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 12)
                        }
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(tasks) { task in
                                    drawerTaskCard(task)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, 10)
                        }
                    }
                }
                .transition(simplifyMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(theme.groupedSurface)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private func drawerTaskCard(_ task: GokeTask) -> some View {
        let isSelected = tapToPlaceTask?.id == task.id
        let duration = TimelineLayout.defaultBlockDuration(task: task, defaultBlockMinutes: defaultBlockMinutes)

        let dragToTimeline = LongPressGesture(minimumDuration: 0.2)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpaceName)))
            .onChanged { value in
                switch value {
                case .first(true):
                    if drawerDrag == nil {
                        GokeHaptics.longPressStarted()
                        tapToPlaceTask = nil
                    }
                case .second(true, let drag?):
                    let loc = drag.location
                    let slot = computeDropSlot(rootLocation: loc, durationMinutes: duration)
                    if let slot {
                        let key = "\(slot.date.description)#\(slot.minute)"
                        if key != lastSnapKey {
                            lastSnapKey = key
                            GokeHaptics.dragSnap()
                        }
                    }
                    drawerDrag = TimelineDrawerDragSession(
                        task: task,
                        durationMinutes: duration,
                        rootLocation: loc,
                        targetDate: slot?.date,
                        snappedMinute: slot?.minute
                    )
                    maybeTriggerAutoScroll(rootY: loc.y)
                default:
                    break
                }
            }
            .onEnded { _ in
                if let session = drawerDrag {
                    drawerDrag = nil
                    lastSnapKey = nil
                    autoScrollAnchorHour = nil
                    if let targetDate = session.targetDate, let snappedMin = session.snappedMinute {
                        commitSchedule(
                            task: session.task,
                            targetDate: targetDate,
                            startMinute: snappedMin,
                            durationMinutes: session.durationMinutes,
                            isReschedule: false
                        )
                    }
                }
            }

        return VStack(alignment: .leading, spacing: 3) {
            Text(task.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                .lineLimit(1)
            Text("\(duration)分钟")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minWidth: 124, maxWidth: 184, alignment: .leading)
        .background(
            isSelected ? Color.accentColor.opacity(0.14) : theme.systemBackground,
            in: RoundedRectangle(cornerRadius: GokeRadius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: GokeRadius.card, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor : theme.separator.opacity(0.5), lineWidth: isSelected ? 1.5 : 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if tapToPlaceTask?.id == task.id {
                tapToPlaceTask = nil
            } else {
                tapToPlaceTask = task
                withAnimation(GokeMotion.standard(reduceMotion: simplifyMotion)) {
                    drawerExpanded = false
                }
            }
        }
        .simultaneousGesture(dragToTimeline)
    }

    private func floatingDragGhost(session: TimelineDrawerDragSession) -> some View {
        HStack(spacing: 6) {
            Text(session.task.title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            if let minute = session.snappedMinute {
                Text(formatHourMinute(minute))
                    .font(.caption2.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .gokeGlassCard(cornerRadius: GokeRadius.card)
        .position(x: session.rootLocation.x, y: max(36, session.rootLocation.y - 28))
        .allowsHitTesting(false)
    }

    // MARK: - Block Quick Action Sheet

    private func blockQuickActionSheet(task: GokeTask) -> some View {
        let currentDur = TimelineLayout.defaultBlockDuration(task: task, defaultBlockMinutes: defaultBlockMinutes)
        return NavigationStack {
            List {
                Section("调整时长") {
                    GokeInlineFilterStrip(
                        items: durationPresets.map {
                            GokeInlineFilterItem(id: $0, title: "\($0)分钟")
                        },
                        selectedID: currentDur
                    ) { preset in
                        activeBlockTask = nil
                        commitResize(task: task, durationMinutes: preset)
                    }
                    .monospacedDigit()
                }

                Section {
                    Button {
                        activeBlockTask = nil
                        toggleTaskDone(task)
                    } label: {
                        Label(
                            task.done ? "标记未完成" : "标记完成",
                            systemImage: task.done ? "arrow.uturn.backward.circle" : "checkmark.circle"
                        )
                    }

                    Button {
                        pendingRouteAfterBlockDismiss = .todoEdit(taskId: task.id)
                        activeBlockTask = nil
                    } label: {
                        Label("编辑任务", systemImage: "pencil")
                    }

                    Button(role: .destructive) {
                        activeBlockTask = nil
                        commitClearBlock(task: task)
                    } label: {
                        Label("移回未排期", systemImage: "tray.and.arrow.down")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(task.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { activeBlockTask = nil }
                }
            }
        }
    }

    // MARK: - Drop Math & Auto-Scroll

    private func computeDropSlot(rootLocation: CGPoint, durationMinutes: Int) -> (date: LocalDate, minute: Int)? {
        let viewportBounds = geometry.viewportBounds
        let columnsBounds = geometry.columnsBounds
        let scrollContentTopY = geometry.scrollContentTopY
        guard viewportBounds != .zero, columnsBounds != .zero else { return nil }
        guard rootLocation.x >= columnsBounds.minX, rootLocation.x <= columnsBounds.maxX else { return nil }
        guard rootLocation.y >= viewportBounds.minY - 24, rootLocation.y <= viewportBounds.maxY + 24 else { return nil }

        let colWidth = max(1, columnsBounds.width / CGFloat(dayCount))
        let colIndex = min(dayCount - 1, max(0, Int((rootLocation.x - columnsBounds.minX) / colWidth)))
        let contentY = rootLocation.y - scrollContentTopY
        let rawMin = Int((contentY / minuteHeight).rounded())
        let snapped = TimelineLayout.snapStartForDuration(rawMin, durationMinutes: durationMinutes)
        return (dates[colIndex], snapped)
    }

    private func updateSyncedAnchorHourIfNeeded() {
        guard syncedAnchorHour != nil, geometry.viewportBounds != .zero else { return }
        let visibleTopMin = max(
            0, Int(((geometry.viewportBounds.minY - geometry.scrollContentTopY) / minuteHeight).rounded())
        )
        let topHour = min(23, max(0, visibleTopMin / 60))
        if syncedAnchorHour != topHour {
            syncedAnchorHour = topHour
        }
    }

    private func maybeTriggerAutoScroll(rootY: CGFloat) {
        let viewportBounds = geometry.viewportBounds
        let scrollContentTopY = geometry.scrollContentTopY
        guard viewportBounds != .zero else { return }
        let edgeThreshold: CGFloat = 52
        let visibleTopMin = max(0, Int(((viewportBounds.minY - scrollContentTopY) / minuteHeight).rounded()))
        let currentTopHour = min(23, max(0, visibleTopMin / 60))
        if rootY < viewportBounds.minY + edgeThreshold && currentTopHour > 0 {
            autoScrollAnchorHour = max(0, currentTopHour - 1)
        } else if rootY > viewportBounds.maxY - edgeThreshold && currentTopHour < 20 {
            autoScrollAnchorHour = min(23, currentTopHour + 1)
        }
    }

    // MARK: - Atomic ChangeSet Commits

    private func commitSchedule(
        task: GokeTask,
        targetDate: LocalDate,
        startMinute: Int,
        durationMinutes: Int,
        isReschedule: Bool
    ) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var updated = task
        updated.blockStart = TimelineLayout.dateTimeAtMinute(date: targetDate, minuteOfDay: startMinute)
        updated.blockMinutes = durationMinutes
        updated.updatedAt = nowMillis

        let timeText = formatHourMinute(startMinute)
        let desc = isReschedule ? "调整时间块「\(task.title)」" : "排期「\(task.title)」"
        let label = isReschedule ? "已移至 \(timeText)" : "已排入 \(timeText) (\(durationMinutes)分钟)"
        let cs = ChangeSet(
            description: desc,
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.modify(before: .task(task), after: .task(updated))]
        )
        GokeHaptics.swipeCommit()
        Task {
            await actions.commit(cs, label: label)
        }
    }

    private func commitResize(task: GokeTask, durationMinutes: Int) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var updated = task
        updated.blockMinutes = durationMinutes
        updated.updatedAt = nowMillis
        let cs = ChangeSet(
            description: "调整时长「\(task.title)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.modify(before: .task(task), after: .task(updated))]
        )
        GokeHaptics.swipeCommit()
        Task {
            await actions.commit(cs, label: "时长已调为 \(durationMinutes) 分钟")
        }
    }

    private func commitClearBlock(task: GokeTask) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var updated = task
        updated.blockStart = nil
        updated.blockMinutes = nil
        updated.updatedAt = nowMillis
        let cs = ChangeSet(
            description: "清除时间块「\(task.title)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.modify(before: .task(task), after: .task(updated))]
        )
        Task {
            await actions.commit(cs, label: "已移回未排期")
        }
    }

    private func toggleTaskDone(_ task: GokeTask) {
        let snap = container.liveSnapshot
        let blockMins = defaultBlockMinutes
        Task {
            await GokeTaskToggle.toggle(
                task: task,
                done: !task.done,
                snapshot: snap,
                now: now,
                defaultBlockMinutes: blockMins,
                actions: actions
            )
        }
    }

    // MARK: - Formatting Helpers

    private func shortWeekdayLabel(_ dayOfWeek: Int) -> String {
        let labels = ["一", "二", "三", "四", "五", "六", "日"]
        return labels[max(0, min(6, dayOfWeek - 1))]
    }

    private func formatHourMinute(_ minuteOfDay: Int) -> String {
        let clamped = min(max(minuteOfDay, 0), TimelineLayout.minutesPerDay)
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }
}

// MARK: - Paged 24-Hour Timeline Page View

/// Per-page timeline surface hosted inside `GokeHorizontalPager`.
///
/// Maintains its own `CalendarTimelineCacheBox` so adjacent preloaded pages compute day layouts
/// independently without thrashing, reports `TimelineGeometryBox` preferences only when active,
/// and synchronizes vertical scroll anchor hours across neighbor pages.
struct CalendarTimelinePageView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(\.gokeTheme) private var theme

    private let dates: [LocalDate]
    private let today: LocalDate
    private let now: LocalDateTime
    private let isActivePage: Bool
    private let simplifyMotion: Bool
    private let coordinateSpaceName: String
    private let hourHeight: CGFloat
    private let gutterWidth: CGFloat
    private let isAnyDragging: Bool
    private let tapToPlaceTask: GokeTask?
    private let drawerDrag: TimelineDrawerDragSession?
    @Binding private var blockMove: TimelineBlockMoveSession?
    @Binding private var blockResize: TimelineBlockResizeSession?
    @Binding private var lastSnapKey: String?
    @Binding private var autoScrollAnchorHour: Int?
    @Binding private var syncedAnchorHour: Int?
    private let onClearTapToPlace: () -> Void
    private let onOpenBlockSheet: (GokeTask) -> Void
    private let onOpenAllDayOverflow: (LocalDate) -> Void
    private let onOpenCourse: (CourseOccurrence) -> Void
    private let onOpenEvent: (Event) -> Void
    private let onOpenSubscribedEvent: (Event, String) -> Void
    private let onCommitSchedule: (GokeTask, LocalDate, Int, Int, Bool) -> Void
    private let onCommitResize: (GokeTask, Int) -> Void
    private let onMaybeAutoScroll: (CGFloat) -> Void

    @State private var pageCache = CalendarTimelineCacheBox()

    fileprivate init(
        dates: [LocalDate],
        today: LocalDate,
        now: LocalDateTime,
        isActivePage: Bool,
        simplifyMotion: Bool,
        coordinateSpaceName: String,
        hourHeight: CGFloat,
        gutterWidth: CGFloat,
        isAnyDragging: Bool,
        tapToPlaceTask: GokeTask?,
        drawerDrag: TimelineDrawerDragSession?,
        blockMove: Binding<TimelineBlockMoveSession?>,
        blockResize: Binding<TimelineBlockResizeSession?>,
        lastSnapKey: Binding<String?>,
        autoScrollAnchorHour: Binding<Int?>,
        syncedAnchorHour: Binding<Int?>,
        onClearTapToPlace: @escaping () -> Void,
        onOpenBlockSheet: @escaping (GokeTask) -> Void,
        onOpenAllDayOverflow: @escaping (LocalDate) -> Void,
        onOpenCourse: @escaping (CourseOccurrence) -> Void,
        onOpenEvent: @escaping (Event) -> Void,
        onOpenSubscribedEvent: @escaping (Event, String) -> Void,
        onCommitSchedule: @escaping (GokeTask, LocalDate, Int, Int, Bool) -> Void,
        onCommitResize: @escaping (GokeTask, Int) -> Void,
        onMaybeAutoScroll: @escaping (CGFloat) -> Void
    ) {
        self.dates = dates
        self.today = today
        self.now = now
        self.isActivePage = isActivePage
        self.simplifyMotion = simplifyMotion
        self.coordinateSpaceName = coordinateSpaceName
        self.hourHeight = hourHeight
        self.gutterWidth = gutterWidth
        self.isAnyDragging = isAnyDragging
        self.tapToPlaceTask = tapToPlaceTask
        self.drawerDrag = drawerDrag
        self._blockMove = blockMove
        self._blockResize = blockResize
        self._lastSnapKey = lastSnapKey
        self._autoScrollAnchorHour = autoScrollAnchorHour
        self._syncedAnchorHour = syncedAnchorHour
        self.onClearTapToPlace = onClearTapToPlace
        self.onOpenBlockSheet = onOpenBlockSheet
        self.onOpenAllDayOverflow = onOpenAllDayOverflow
        self.onOpenCourse = onOpenCourse
        self.onOpenEvent = onOpenEvent
        self.onOpenSubscribedEvent = onOpenSubscribedEvent
        self.onCommitSchedule = onCommitSchedule
        self.onCommitResize = onCommitResize
        self.onMaybeAutoScroll = onMaybeAutoScroll
    }

    private var minuteHeight: CGFloat { hourHeight / 60.0 }
    private var totalGridHeight: CGFloat { hourHeight * 24.0 }
    private var dayCount: Int { max(1, dates.count) }
    private var defaultBlockMinutes: Int { settingsStore.settings.defaultBlockMinutes }

    private var dayLayouts: [TimelineDayLayout] {
        pageCache.dayLayouts(
            dates: dates,
            defaultBlockMinutes: defaultBlockMinutes,
            snapshotRevision: container.snapshotRevision,
            snapshot: container.liveSnapshot,
            subscriptionRevision: container.calendarSubscriptions.revision,
            subscribedEvents: container.calendarSubscriptions.enabledOverlayEvents
        )
    }

    var body: some View {
        let layouts = dayLayouts
        let hasAllDay = layouts.contains { !$0.allDayItems.isEmpty }

        VStack(spacing: 0) {
            if hasAllDay {
                allDayStrip(dayLayouts: layouts)
            }

            Divider()

            timelineScrollBody(dayLayouts: layouts)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - All-Day Strip

    private func allDayStrip(dayLayouts: [TimelineDayLayout]) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text("全天")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: gutterWidth, alignment: .trailing)
                .padding(.trailing, 6)
                .padding(.top, 4)

            ForEach(dayLayouts) { layout in
                let overflowCount = layout.allDayItems.count - 3
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(layout.allDayItems.prefix(3)) { item in
                        allDayChip(item)
                    }
                    if overflowCount > 0 {
                        Button {
                            onOpenAllDayOverflow(layout.date)
                        } label: {
                            Text("+\(overflowCount)")
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(
                                    theme.tertiaryFill,
                                    in: RoundedRectangle(cornerRadius: GokeRadius.xs, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 2)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(theme.secondarySystemBackground.opacity(0.45))
    }

    @ViewBuilder
    private func allDayChip(_ item: AgendaItem) -> some View {
        switch item {
        case .event(let event, _, _, _):
            Button {
                onOpenEvent(event)
            } label: {
                Text(event.title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(theme.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        theme.secondaryContainer,
                        in: RoundedRectangle(cornerRadius: GokeRadius.xs, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
        case .subscribedEvent(let event, _, _, _, _, let subscriptionTitle):
            let pair = theme.courseColor(index: event.colorIndex)
            Button {
                onOpenSubscribedEvent(event, subscriptionTitle)
            } label: {
                Text(event.title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(pair.foreground)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        pair.background,
                        in: RoundedRectangle(cornerRadius: GokeRadius.xs, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
        case .task(let task, _, _):
            Button {
                router.present(.todoEdit(taskId: task.id))
            } label: {
                Text(task.title)
                    .font(.caption2.weight(.medium))
                    .strikethrough(task.done)
                    .foregroundStyle(theme.accent)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        theme.accentContainer,
                        in: RoundedRectangle(cornerRadius: GokeRadius.xs, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
        default:
            EmptyView()
        }
    }

    // MARK: - 24-Hour Scrollable Timeline Grid

    private func timelineScrollBody(dayLayouts: [TimelineDayLayout]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                HStack(alignment: .top, spacing: 0) {
                    // Left time gutter
                    VStack(spacing: 0) {
                        ForEach(0..<24, id: \.self) { hour in
                            Text(String(format: "%02d:00", hour))
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: gutterWidth, height: hourHeight, alignment: .topTrailing)
                                .padding(.trailing, 6)
                                .id("hour-\(hour)")
                        }
                    }

                    // Day columns canvas + positioned items
                    GeometryReader { geo in
                        let colWidth = max(1, geo.size.width / CGFloat(dayCount))
                        ZStack(alignment: .topLeading) {
                            gridLinesCanvas(totalWidth: geo.size.width, colWidth: colWidth)

                            HStack(spacing: 0) {
                                ForEach(Array(dayLayouts.enumerated()), id: \.element.id) { colIndex, layout in
                                    dayColumnView(
                                        layout: layout,
                                        colIndex: colIndex,
                                        colWidth: colWidth
                                    )
                                    .frame(width: colWidth, height: totalGridHeight, alignment: .topLeading)
                                }
                            }
                        }
                        .background {
                            if isActivePage {
                                GeometryReader { colsGeo in
                                    Color.clear
                                        .preference(
                                            key: TimelineColumnsBoundsKey.self,
                                            value: colsGeo.frame(in: .named(coordinateSpaceName)))
                                }
                            }
                        }
                    }
                    .frame(height: totalGridHeight)
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 16)
                .background {
                    if isActivePage {
                        GeometryReader { contentGeo in
                            Color.clear
                                .preference(
                                    key: TimelineScrollOffsetKey.self,
                                    value: contentGeo.frame(in: .named(coordinateSpaceName)).minY)
                        }
                    }
                }
            }
            .scrollDisabled(isAnyDragging)
            .background {
                if isActivePage {
                    GeometryReader { vpGeo in
                        Color.clear
                            .preference(
                                key: TimelineViewportBoundsKey.self,
                                value: vpGeo.frame(in: .named(coordinateSpaceName)))
                    }
                }
            }
            .onAppear {
                if let synced = syncedAnchorHour {
                    proxy.scrollTo("hour-\(synced)", anchor: .top)
                } else {
                    let initialHour = initialScrollHour(for: dayLayouts)
                    proxy.scrollTo("hour-\(initialHour)", anchor: .top)
                    if isActivePage {
                        syncedAnchorHour = initialHour
                    }
                }
            }
            .onChange(of: syncedAnchorHour) { _, targetHour in
                guard !isActivePage, let targetHour else { return }
                proxy.scrollTo("hour-\(targetHour)", anchor: .top)
            }
            .onChange(of: autoScrollAnchorHour) { _, targetHour in
                guard isActivePage, let targetHour else { return }
                if simplifyMotion {
                    proxy.scrollTo("hour-\(targetHour)", anchor: .top)
                } else {
                    withAnimation(.easeOut(duration: 0.18)) {
                        proxy.scrollTo("hour-\(targetHour)", anchor: .top)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func initialScrollHour(for dayLayouts: [TimelineDayLayout]) -> Int {
        let initialMin = TimelineLayout.initialScrollMinute(layouts: dayLayouts, today: today, now: now)
        return min(23, max(0, initialMin / 60))
    }

    private func gridLinesCanvas(totalWidth: CGFloat, colWidth: CGFloat) -> some View {
        Canvas { context, size in
            if tapToPlaceTask != nil {
                context.fill(
                    Path(CGRect(origin: .zero, size: size)),
                    with: .color(Color.accentColor.opacity(0.06))
                )
            }
            let lineColor = theme.separator.opacity(0.45)
            let halfLineColor = theme.separator.opacity(0.22)
            for h in 0..<24 {
                let y = CGFloat(h) * hourHeight
                var p = Path()
                p.move(to: CGPoint(x: 0, y: y))
                p.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(p, with: .color(lineColor), lineWidth: 0.5)

                let halfY = y + hourHeight / 2.0
                var hp = Path()
                hp.move(to: CGPoint(x: 0, y: halfY))
                hp.addLine(to: CGPoint(x: size.width, y: halfY))
                context.stroke(hp, with: .color(halfLineColor), style: StrokeStyle(lineWidth: 0.5, dash: [4, 4]))
            }
            for c in 1..<dayCount {
                let x = CGFloat(c) * colWidth
                var vp = Path()
                vp.move(to: CGPoint(x: x, y: 0))
                vp.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(vp, with: .color(lineColor), lineWidth: 0.5)
            }
        }
        .frame(width: totalWidth, height: totalGridHeight)
        .allowsHitTesting(false)
    }

    private func dayColumnView(
        layout: TimelineDayLayout,
        colIndex: Int,
        colWidth: CGFloat
    ) -> some View {
        ZStack(alignment: .topLeading) {
            // Tap-to-place & empty-slot quick-add target surface
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { location in
                    guard !isAnyDragging else { return }
                    if let pending = tapToPlaceTask {
                        let duration = TimelineLayout.defaultBlockDuration(
                            task: pending, defaultBlockMinutes: defaultBlockMinutes)
                        let rawMin = Int((location.y / minuteHeight).rounded())
                        let snapped = TimelineLayout.snapStartForDuration(rawMin, durationMinutes: duration)
                        onCommitSchedule(pending, layout.date, snapped, duration, false)
                        onClearTapToPlace()
                        return
                    }
                    let duration = defaultBlockMinutes
                    let rawMin = Int((location.y / minuteHeight).rounded())
                    let snapped = TimelineLayout.snapStartForDuration(rawMin, durationMinutes: duration)
                    let blockStart = TimelineLayout.dateTimeAtMinute(date: layout.date, minuteOfDay: snapped)
                    router.presentQuickAdd(
                        anchorDate: layout.date,
                        defaultBlockStart: blockStart,
                        defaultBlockMinutes: duration
                    )
                }

            // Positioned timed items
            ForEach(layout.timedItems) { positioned in
                let subWidth = colWidth / CGFloat(max(1, positioned.columnCount))
                let x = CGFloat(positioned.columnIndex) * subWidth
                let y = CGFloat(positioned.startMinute) * minuteHeight
                let isBeingMoved = isBlock(positioned.item, matching: blockMove?.task.id)
                let activeResize = isBlock(positioned.item, matching: blockResize?.task.id) ? blockResize : nil
                let effectiveDuration = activeResize?.snappedDurationMinutes ?? positioned.durationMinutes
                let cardHeight = max(24, CGFloat(effectiveDuration) * minuteHeight)

                timelineItemCard(
                    positioned: positioned,
                    date: layout.date,
                    colIndex: colIndex,
                    colWidth: colWidth,
                    durationMinutes: effectiveDuration,
                    isBeingMoved: isBeingMoved,
                    isResizing: activeResize != nil
                )
                .frame(width: max(24, subWidth - 2), height: cardHeight)
                .offset(x: x + 1, y: y)
            }

            // Snap preview ghost for drawer drag or block move
            if let preview = snapPreview(for: layout.date) {
                let previewY = CGFloat(preview.startMinute) * minuteHeight
                let previewH = max(24, CGFloat(preview.durationMinutes) * minuteHeight)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(formatHourMinute(preview.startMinute)) \(preview.title)")
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .frame(width: max(24, colWidth - 4), height: previewH, alignment: .topLeading)
                .background(
                    Color.accentColor.opacity(0.18),
                    in: RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 1.5)
                )
                .offset(x: 2, y: previewY)
                .allowsHitTesting(false)
            }

            // Live current-time indicator line across today's column
            if layout.date == today {
                let nowY = CGFloat(now.hour * 60 + now.minute) * minuteHeight
                HStack(spacing: 0) {
                    Circle()
                        .fill(theme.error)
                        .frame(width: 7, height: 7)
                    Rectangle()
                        .fill(theme.error)
                        .frame(height: 1.5)
                }
                .offset(x: -3, y: nowY - 3.5)
                .allowsHitTesting(false)
            }
        }
    }

    private func snapPreview(for date: LocalDate) -> (title: String, startMinute: Int, durationMinutes: Int)? {
        if let drag = drawerDrag, drag.targetDate == date, let snapped = drag.snappedMinute {
            return (drag.task.title, snapped, drag.durationMinutes)
        }
        if let move = blockMove, move.targetDate == date {
            return (move.task.title, move.snappedMinute, move.durationMinutes)
        }
        return nil
    }

    private func isBlock(_ item: AgendaItem, matching taskId: String?) -> Bool {
        guard let taskId else { return false }
        if case .block(let task, _, _) = item {
            return task.id == taskId
        }
        return false
    }

    // MARK: - Timeline Item Card (Course / Event / Block)

    @ViewBuilder
    private func timelineItemCard(
        positioned: TimelinePositionedItem,
        date: LocalDate,
        colIndex: Int,
        colWidth: CGFloat,
        durationMinutes: Int,
        isBeingMoved: Bool,
        isResizing: Bool
    ) -> some View {
        switch positioned.item {
        case .course(let occ):
            let pair = theme.courseColor(index: occ.course.colorIndex)
            Button {
                onOpenCourse(occ)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(occ.course.name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(pair.foreground)
                        .lineLimit(durationMinutes >= 45 ? 2 : 1)
                    if !occ.room.isEmpty && durationMinutes >= 35 {
                        Text(occ.room)
                            .font(.caption2)
                            .foregroundStyle(pair.foreground.opacity(0.8))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(pair.background, in: RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous))
            }
            .buttonStyle(.plain)

        case .event(let event, _, _, _):
            Button {
                onOpenEvent(event)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.secondary)
                        .lineLimit(durationMinutes >= 45 ? 2 : 1)
                    if !event.location.isEmpty && durationMinutes >= 35 {
                        Text(event.location)
                            .font(.caption2)
                            .foregroundStyle(theme.secondary.opacity(0.8))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(
                    theme.secondaryContainer,
                    in: RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous)
                        .strokeBorder(theme.secondary.opacity(0.45), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

        case .subscribedEvent(let event, _, _, _, _, let subscriptionTitle):
            let pair = theme.courseColor(index: event.colorIndex)
            Button {
                onOpenSubscribedEvent(event, subscriptionTitle)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(pair.foreground)
                        .lineLimit(durationMinutes >= 45 ? 2 : 1)
                    if !event.location.isEmpty && durationMinutes >= 35 {
                        Text(event.location)
                            .font(.caption2)
                            .foregroundStyle(pair.foreground.opacity(0.8))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(
                    pair.background,
                    in: RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous)
                        .strokeBorder(pair.barColor.opacity(0.45), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

        case .block(let task, _, _):
            let endMin = min(TimelineLayout.minutesPerDay, positioned.startMinute + durationMinutes)
            let timeRangeText = "\(formatHourMinute(positioned.startMinute))–\(formatHourMinute(endMin))"
            let moveGesture = LongPressGesture(minimumDuration: 0.22)
                .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpaceName)))
                .onChanged { value in
                    switch value {
                    case .first(true):
                        if blockMove == nil {
                            GokeHaptics.longPressStarted()
                            blockMove = TimelineBlockMoveSession(
                                task: task,
                                sourceDate: date,
                                originalStartMinute: positioned.startMinute,
                                durationMinutes: positioned.durationMinutes,
                                targetDate: date,
                                snappedMinute: positioned.startMinute,
                                translation: .zero
                            )
                        }
                    case .second(true, let drag?):
                        if blockMove == nil {
                            GokeHaptics.longPressStarted()
                            blockMove = TimelineBlockMoveSession(
                                task: task,
                                sourceDate: date,
                                originalStartMinute: positioned.startMinute,
                                durationMinutes: positioned.durationMinutes,
                                targetDate: date,
                                snappedMinute: positioned.startMinute,
                                translation: .zero
                            )
                        }
                        guard var session = blockMove else { return }
                        session.translation = drag.translation
                        let colShift = Int((drag.translation.width / max(1, colWidth)).rounded())
                        let nextCol = min(dayCount - 1, max(0, colIndex + colShift))
                        let nextDate = dates[nextCol]
                        let deltaMin = Int((drag.translation.height / minuteHeight).rounded())
                        let nextMin = TimelineLayout.snapStartForDuration(
                            session.originalStartMinute + deltaMin,
                            durationMinutes: session.durationMinutes
                        )
                        let key = "\(nextDate.description)#\(nextMin)"
                        if key != lastSnapKey {
                            lastSnapKey = key
                            GokeHaptics.dragSnap()
                        }
                        session.targetDate = nextDate
                        session.snappedMinute = nextMin
                        blockMove = session
                        onMaybeAutoScroll(drag.location.y)
                    default:
                        break
                    }
                }
                .onEnded { _ in
                    if let session = blockMove {
                        blockMove = nil
                        lastSnapKey = nil
                        autoScrollAnchorHour = nil
                        if session.targetDate != session.sourceDate
                            || session.snappedMinute != session.originalStartMinute
                        {
                            onCommitSchedule(
                                session.task,
                                session.targetDate,
                                session.snappedMinute,
                                session.durationMinutes,
                                true
                            )
                        }
                    }
                }

            ZStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.title)
                        .font(.caption.weight(.semibold))
                        .strikethrough(task.done)
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(durationMinutes >= 45 ? 2 : 1)
                    if durationMinutes >= 35 {
                        Text(timeRangeText)
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(Color.accentColor.opacity(0.8))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 4)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .contentShape(Rectangle())
                .onTapGesture {
                    onOpenBlockSheet(task)
                }
                .simultaneousGesture(moveGesture)

                // Bottom resize handle
                Capsule()
                    .fill(Color.accentColor.opacity(0.65))
                    .frame(width: 24, height: 3.5)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { drag in
                                if blockResize == nil {
                                    GokeHaptics.prepareDragSession()
                                    blockResize = TimelineBlockResizeSession(
                                        task: task,
                                        startMinute: positioned.startMinute,
                                        originalDurationMinutes: positioned.durationMinutes,
                                        snappedDurationMinutes: positioned.durationMinutes
                                    )
                                }
                                guard var session = blockResize else { return }
                                let deltaMin = Int((drag.translation.height / minuteHeight).rounded())
                                let maxDur = min(
                                    TimelineLayout.maxBlockMinutes,
                                    max(
                                        TimelineLayout.minBlockMinutes,
                                        TimelineLayout.minutesPerDay - session.startMinute)
                                )
                                let nextDur = TimelineLayout.snapDuration(
                                    session.originalDurationMinutes + deltaMin,
                                    maxDuration: maxDur
                                )
                                if nextDur != session.snappedDurationMinutes {
                                    GokeHaptics.dragSnap()
                                    session.snappedDurationMinutes = nextDur
                                    blockResize = session
                                }
                            }
                            .onEnded { _ in
                                if let session = blockResize {
                                    blockResize = nil
                                    if session.snappedDurationMinutes != session.originalDurationMinutes {
                                        onCommitResize(session.task, session.snappedDurationMinutes)
                                    }
                                }
                            }
                    )
            }
            .background(
                Color.accentColor.opacity(isBeingMoved ? 0.08 : 0.14),
                in: RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous)
                    .strokeBorder(
                        Color.accentColor,
                        style: StrokeStyle(lineWidth: isResizing ? 2 : 1.2, dash: [5, 3])
                    )
            )

        case .task:
            EmptyView()
        }
    }

    private func formatHourMinute(_ minuteOfDay: Int) -> String {
        let clamped = min(max(minuteOfDay, 0), TimelineLayout.minutesPerDay)
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }
}
