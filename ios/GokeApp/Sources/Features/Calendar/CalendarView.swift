import Foundation
import GokeCore
import GokeShared
import SwiftUI

// MARK: - Calendar Display Models

private enum CalendarDisplayMode: String, Hashable, Sendable {
    case month
    case week
    case threeDay
    case day

    var isTimeline: Bool {
        self == .day || self == .threeDay
    }

    var subtitle: String {
        switch self {
        case .month: "月视图"
        case .week: "周视图"
        case .threeDay: "3日视图"
        case .day: "日视图"
        }
    }

    var shortLabel: String {
        switch self {
        case .month: "月"
        case .week: "周"
        case .threeDay: "3日"
        case .day: "日"
        }
    }

    var systemImage: String {
        switch self {
        case .month: "calendar"
        case .week: "calendar.day.timeline.left"
        case .threeDay: "rectangle.split.3x1"
        case .day: "calendar.day.timeline.leading"
        }
    }
}

private struct CalendarPreviewDate: Identifiable, Equatable, Sendable {
    let date: LocalDate
    var id: String { date.description }
}

private struct CalendarCellData: Identifiable, Equatable, Sendable {
    let date: LocalDate
    let isCurrentMonth: Bool
    let isToday: Bool
    let marks: DayMarks

    var id: LocalDate { date }
}

private struct CalendarGridData: Equatable, Sendable {
    let mode: CalendarDisplayMode
    let anchorDate: LocalDate
    let today: LocalDate
    let weekStartsMonday: Bool
    let rowCount: Int
    let cells: [CalendarCellData]
    let agendaByDate: [LocalDate: [AgendaItem]]

    var headerTitle: String {
        switch mode {
        case .month:
            return "\(anchorDate.year)年\(anchorDate.month)月"
        case .week:
            guard let first = cells.first?.date, let last = cells.last?.date else {
                return "\(anchorDate.year)年\(anchorDate.month)月"
            }
            if first.month == last.month {
                return "\(first.month)月\(first.day)日 – \(last.day)日"
            }
            return "\(first.month)月\(first.day)日 – \(last.month)月\(last.day)日"
        case .threeDay:
            let last = anchorDate.addingDays(2)
            if anchorDate.month == last.month {
                return "\(anchorDate.month)月\(anchorDate.day)日 – \(last.day)日"
            }
            return "\(anchorDate.month)月\(anchorDate.day)日 – \(last.month)月\(last.day)日"
        case .day:
            return "\(anchorDate.month)月\(anchorDate.day)日 \(TodayFormatters.weekdayLabel(anchorDate.dayOfWeek))"
        }
    }

    func agendaItems(
        for date: LocalDate,
        liveSnapshot: AppSnapshot,
        defaultBlockMinutes: Int,
        subscribedEvents: [SubscribedEvent] = []
    ) -> [AgendaItem] {
        if let cached = agendaByDate[date] {
            return cached
        }
        if let first = cells.first?.date, let last = cells.last?.date, date >= first && date <= last {
            return []
        }
        return AgendaEngine.forDay(
            snapshot: liveSnapshot,
            date: date,
            defaultBlockMinutes: defaultBlockMinutes,
            subscribedEvents: subscribedEvents
        )
    }

    static func build(
        mode: CalendarDisplayMode,
        anchorDate: LocalDate,
        today: LocalDate,
        weekStartsMonday: Bool,
        defaultBlockMinutes: Int,
        liveSnapshot: AppSnapshot,
        subscribedEvents: [SubscribedEvent] = []
    ) -> CalendarGridData {
        let startDate: LocalDate
        let totalCells: Int
        let rowCount: Int

        switch mode {
        case .month:
            let firstOfMonth = LocalDate(year: anchorDate.year, month: anchorDate.month, day: 1)
            let daysInMonth = firstOfMonth.lengthOfMonth
            let leadingDays: Int =
                weekStartsMonday
                ? (firstOfMonth.dayOfWeek - 1)
                : (firstOfMonth.dayOfWeek % 7)
            let totalNeeded = leadingDays + daysInMonth
            // Dynamic 4 / 5 / 6 rows (fixes 4-row February when Monday-first)
            rowCount = max(4, (totalNeeded + 6) / 7)
            totalCells = rowCount * 7
            startDate = firstOfMonth.addingDays(-leadingDays)

        case .week:
            let offset: Int =
                weekStartsMonday
                ? (anchorDate.dayOfWeek - 1)
                : (anchorDate.dayOfWeek % 7)
            startDate = anchorDate.addingDays(-offset)
            rowCount = 1
            totalCells = 7

        case .threeDay:
            startDate = anchorDate
            rowCount = 1
            totalCells = 3

        case .day:
            startDate = anchorDate
            rowCount = 1
            totalCells = 1
        }

        let endDate = startDate.addingDays(totalCells - 1)
        let agendaMap = AgendaEngine.range(
            snapshot: liveSnapshot,
            from: startDate,
            to: endDate,
            defaultBlockMinutes: defaultBlockMinutes,
            subscribedEvents: subscribedEvents
        )
        let marksMap = AgendaEngine.marks(from: agendaMap)

        var cells: [CalendarCellData] = []
        cells.reserveCapacity(totalCells)
        for index in 0..<totalCells {
            let d = startDate.addingDays(index)
            let inPeriod = mode != .month || (d.year == anchorDate.year && d.month == anchorDate.month)
            let marks = marksMap[d] ?? DayMarks(courses: 0, events: 0, tasks: 0, doneTasks: 0)
            cells.append(
                CalendarCellData(
                    date: d,
                    isCurrentMonth: inPeriod,
                    isToday: d == today,
                    marks: marks
                )
            )
        }

        return CalendarGridData(
            mode: mode,
            anchorDate: anchorDate,
            today: today,
            weekStartsMonday: weekStartsMonday,
            rowCount: rowCount,
            cells: cells,
            agendaByDate: agendaMap
        )
    }
}

private struct CalendarGridBaseKey: Equatable {
    let mode: CalendarDisplayMode
    let pageAnchorBase: LocalDate
    let today: LocalDate
    let weekStartsMonday: Bool
    let defaultBlockMinutes: Int
    let snapshotRevision: UInt64
    let subscriptionRevision: UInt64
}

private struct CalendarGridWindowKey: Equatable {
    let base: CalendarGridBaseKey
    let pageOffset: Int
}

private struct CalendarPagerReloadToken: Equatable {
    let base: CalendarGridBaseKey
    let selectedDate: LocalDate
    let simplifyMotion: Bool
}

@MainActor
private final class CalendarGridCacheBox {
    private var baseKey: CalendarGridBaseKey?
    private var grids: [Int: CalendarGridData] = [:]

    func clear() {
        baseKey = nil
        grids.removeAll(keepingCapacity: true)
    }

    func grid(
        for offset: Int,
        key: CalendarGridBaseKey,
        anchorDate: LocalDate,
        liveSnapshot: AppSnapshot,
        subscribedEvents: [SubscribedEvent]
    ) -> CalendarGridData {
        if baseKey != key {
            baseKey = key
            grids.removeAll(keepingCapacity: true)
        }
        if let cached = grids[offset] {
            return cached
        }
        let built = CalendarGridData.build(
            mode: key.mode,
            anchorDate: anchorDate,
            today: key.today,
            weekStartsMonday: key.weekStartsMonday,
            defaultBlockMinutes: key.defaultBlockMinutes,
            liveSnapshot: liveSnapshot,
            subscribedEvents: subscribedEvents
        )
        grids[offset] = built
        return built
    }

    func prewarm(
        offsets: [Int],
        key: CalendarGridBaseKey,
        anchorForOffset: (Int) -> LocalDate,
        liveSnapshot: AppSnapshot,
        subscribedEvents: [SubscribedEvent]
    ) {
        if baseKey != key {
            baseKey = key
            grids.removeAll(keepingCapacity: true)
        }
        for offset in offsets where grids[offset] == nil {
            grids[offset] = CalendarGridData.build(
                mode: key.mode,
                anchorDate: anchorForOffset(offset),
                today: key.today,
                weekStartsMonday: key.weekStartsMonday,
                defaultBlockMinutes: key.defaultBlockMinutes,
                liveSnapshot: liveSnapshot,
                subscribedEvents: subscribedEvents
            )
        }
        let keep = Set(offsets)
        if grids.count > keep.count + 4 {
            grids = grids.filter { keep.contains($0.key) }
        }
    }
}

private enum CalendarPendingDismissAction {
    case openCourse(CourseOccurrence)
    case openEvent(Event)
    case openSubscribedEvent(Event, subscriptionTitle: String)
    case presentSheet(GokeSheet)
    case pushRoute(GokeRoute)
}

private enum CalendarActiveSheet: Identifiable {
    case datePicker
    case dayPreview(CalendarPreviewDate)
    case eventDetail(Event)
    case subscribedEventDetail(Event, subscriptionTitle: String)
    case coursePreview(CourseOccurrence)

    var id: String {
        switch self {
        case .datePicker: "datePicker"
        case .dayPreview(let wrapper): "dayPreview:\(wrapper.id)"
        case .eventDetail(let event): "eventDetail:\(event.id)"
        case .subscribedEventDetail(let event, _): "subscribedEventDetail:\(event.id)"
        case .coursePreview(let occ): "coursePreview:\(occ.id)"
        }
    }
}

// MARK: - CalendarView (Android CalendarScreen.kt 1:1 Parity)

/// Native Apple Calendar style screen: toolbar date-jump (`.graphical` DatePicker sheet) and `月 / 周` menu,
/// an inset-grouped grid with `GokeHorizontalPager` month/week paging (selected-day circle, accent today,
/// small event dots), long-press day preview sheet, live minute ticker, and an inset-grouped agenda
/// list of `GokeAgendaRow`s for the selected day.
struct CalendarView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var mode: CalendarDisplayMode = .month
    @State private var selectedDate: LocalDate = .today()
    @State private var pageAnchorBase: LocalDate = .today()
    @State private var pageOffset: Int = 0
    @State private var cachedNow: LocalDateTime = GokeForegroundMinuteClock.minuteQuantizedNow()
    @State private var cachedListColors: [String: Int] = [:]
    @State private var today: LocalDate = .today()
    @State private var gridCache = CalendarGridCacheBox()
    @State private var activeSheet: CalendarActiveSheet?
    @State private var pendingDismissAction: CalendarPendingDismissAction?
    @State private var isTimelineDragging: Bool = false

    init() {}

    private var weekStartsMonday: Bool { settingsStore.settings.weekStartsMonday }
    private var simplifyMotion: Bool { reduceMotion || performance.shouldSimplifyMotion }
    private var shouldTickLiveTimelineClock: Bool { !performance.shouldPauseCosmeticTimers }

    private var isShowingDayPreview: Bool {
        if case .dayPreview = activeSheet { return true }
        return false
    }

    private var gridBaseKey: CalendarGridBaseKey {
        CalendarGridBaseKey(
            mode: mode,
            pageAnchorBase: pageAnchorBase,
            today: today,
            weekStartsMonday: weekStartsMonday,
            defaultBlockMinutes: settingsStore.settings.defaultBlockMinutes,
            snapshotRevision: container.snapshotRevision,
            subscriptionRevision: container.calendarSubscriptions.revision
        )
    }

    private var gridWindowKey: CalendarGridWindowKey {
        CalendarGridWindowKey(base: gridBaseKey, pageOffset: pageOffset)
    }

    private func weekStart(of date: LocalDate) -> LocalDate {
        let offset = weekStartsMonday ? (date.dayOfWeek - 1) : (date.dayOfWeek % 7)
        return date.addingDays(-offset)
    }

    private func anchorDate(forPageOffset offset: Int, mode: CalendarDisplayMode) -> LocalDate {
        switch mode {
        case .month:
            return LocalDate(year: pageAnchorBase.year, month: pageAnchorBase.month, day: 1)
                .addingMonths(offset)
        case .week:
            return weekStart(of: pageAnchorBase).addingDays(offset * 7)
        case .threeDay:
            return pageAnchorBase.addingDays(offset * 3)
        case .day:
            return pageAnchorBase.addingDays(offset)
        }
    }

    private func pageOffset(for date: LocalDate, mode: CalendarDisplayMode) -> Int {
        switch mode {
        case .month:
            return (date.year - pageAnchorBase.year) * 12 + (date.month - pageAnchorBase.month)
        case .week:
            return weekStart(of: pageAnchorBase).daysUntil(weekStart(of: date)) / 7
        case .threeDay:
            let diff = pageAnchorBase.daysUntil(date)
            return diff >= 0 ? (diff / 3) : ((diff - 2) / 3)
        case .day:
            return pageAnchorBase.daysUntil(date)
        }
    }

    private func timelineDates(forPageOffset offset: Int, dayCount: Int) -> [LocalDate] {
        let start = anchorDate(forPageOffset: offset, mode: mode)
        return (0..<dayCount).map { start.addingDays($0) }
    }

    private func resolvedGrid(for offset: Int) -> CalendarGridData {
        gridCache.grid(
            for: offset,
            key: gridBaseKey,
            anchorDate: anchorDate(forPageOffset: offset, mode: mode),
            liveSnapshot: container.liveSnapshot,
            subscribedEvents: container.calendarSubscriptions.enabledOverlayEvents
        )
    }

    private var weekdayHeaders: [String] {
        weekStartsMonday
            ? ["一", "二", "三", "四", "五", "六", "日"]
            : ["日", "一", "二", "三", "四", "五", "六"]
    }

    var body: some View {
        let live = container.liveSnapshot
        let grid = resolvedGrid(for: pageOffset)
        let now = cachedNow
        let dayItems = grid.agendaItems(
            for: selectedDate,
            liveSnapshot: live,
            defaultBlockMinutes: settingsStore.settings.defaultBlockMinutes,
            subscribedEvents: container.calendarSubscriptions.enabledOverlayEvents
        )
        let listColors = cachedListColors

        Group {
            if mode.isTimeline {
                let count = mode == .threeDay ? 3 : 1
                let activeDates = timelineDates(forPageOffset: pageOffset, dayCount: count)
                let isLiveTimelineActive =
                    scenePhase == .active
                    && router.selectedTab == .calendar
                    && mode.isTimeline
                CalendarTimelineView(
                    dates: activeDates,
                    selectedDate: selectedDate,
                    today: today,
                    now: now,
                    simplifyMotion: simplifyMotion,
                    isDragging: $isTimelineDragging,
                    onSelectDate: { goto($0) },
                    onStepPage: { stepPage(by: $0) },
                    onGotoToday: { goto(today) },
                    onOpenCourse: { occ in activeSheet = .coursePreview(occ) },
                    onOpenEvent: { event in activeSheet = .eventDetail(event) },
                    onOpenSubscribedEvent: { event, title in
                        activeSheet = .subscribedEventDetail(event, subscriptionTitle: title)
                    }
                ) { renderPage in
                    GokeHorizontalPager(
                        selection: $pageOffset,
                        bounds: nil,
                        preloadNeighbors: true,
                        isScrollEnabled: !isTimelineDragging,
                        reloadToken: CalendarPagerReloadToken(
                            base: gridBaseKey,
                            selectedDate: selectedDate,
                            simplifyMotion: simplifyMotion
                        )
                    ) { offset in
                        let pageDates = timelineDates(forPageOffset: offset, dayCount: count)
                        let isActivePage = offset == pageOffset
                        if pageDates.contains(today) {
                            CalendarTimelineClockHost(
                                isVisible: isLiveTimelineActive && isActivePage,
                                shouldTick: shouldTickLiveTimelineClock,
                                refreshNow: now,
                                today: today,
                                onDayChanged: { nextDay in
                                    handleDayRolloverIfNeeded(currentToday: nextDay)
                                }
                            ) { liveNow in
                                renderPage(pageDates, liveNow, isActivePage)
                            }
                        } else {
                            renderPage(pageDates, now, isActivePage)
                        }
                    }
                    .id(mode)
                }
            } else {
                VStack(spacing: 0) {
                    calendarGridCard(activeGrid: grid)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 6)

                    List {
                        dayAgendaSection(
                            date: selectedDate,
                            items: dayItems,
                            now: now,
                            listColors: listColors
                        )
                    }
                    .listStyle(.insetGrouped)
                    .contentMargins(.top, 6, for: .scrollContent)
                }
            }
        }
        .gokeRootScreen(background: mode.isTimeline ? .plain : .grouped)
        .navigationTitle(grid.headerTitle)
        .navigationBarTitleDisplayMode(.inline)
        .gokeNavigationSubtitle(mode.subtitle)
        .toolbarTitleMenu { calendarTitleMenu() }
        .toolbar { calendarToolbar() }
        .task(id: container.snapshotRevision) {
            cachedListColors = Dictionary(
                uniqueKeysWithValues: container.liveSnapshot.lists.map { ($0.id, $0.colorIndex) })
        }
        .task(id: gridWindowKey) {
            recomputeGridWindow()
        }
        .onAppear {
            container.calendarSubscriptions.ensureLoaded()
            refreshClockAndToday()
            consumeRequestedDateIfNeeded()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                refreshClockAndToday()
            }
        }
        .onChange(of: router.selectedTab) { _, newTab in
            if newTab == .calendar {
                refreshClockAndToday()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            refreshClockAndToday()
        }
        .onChange(of: router.requestedCalendarDate) { _, _ in
            consumeRequestedDateIfNeeded()
        }
        .onChange(of: router.reselectCount(for: .calendar)) { _, _ in
            goto(today)
        }
        .onChange(of: mode) { _, _ in
            refreshClockAndToday()
            isTimelineDragging = false
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                pageAnchorBase = selectedDate
                pageOffset = 0
                gridCache.clear()
            }
        }
        .onChange(of: pageOffset) { _, newOffset in
            syncSelectedDateForPage(offset: newOffset)
        }
        .sheet(
            item: $activeSheet,
            onDismiss: {
                guard let pending = pendingDismissAction else { return }
                pendingDismissAction = nil
                switch pending {
                case .openCourse(let occ):
                    activeSheet = .coursePreview(occ)
                case .openEvent(let event):
                    activeSheet = .eventDetail(event)
                case .openSubscribedEvent(let event, let subscriptionTitle):
                    activeSheet = .subscribedEventDetail(event, subscriptionTitle: subscriptionTitle)
                case .presentSheet(let sheet):
                    router.present(sheet)
                case .pushRoute(let route):
                    router.push(route)
                }
            }
        ) { sheet in
            switch sheet {
            case .datePicker:
                CalendarDatePickerSheet(
                    initialDate: selectedDate,
                    onSelect: { picked in
                        activeSheet = nil
                        goto(picked)
                    },
                    onCancel: {
                        activeSheet = nil
                    }
                )
                .gokeSheet(detents: [.medium, .large])

            case .dayPreview(let wrapper):
                let entries = grid.agendaItems(
                    for: wrapper.date,
                    liveSnapshot: live,
                    defaultBlockMinutes: settingsStore.settings.defaultBlockMinutes,
                    subscribedEvents: container.calendarSubscriptions.enabledOverlayEvents
                )
                CalendarDayPreviewSheet(
                    date: wrapper.date,
                    entries: entries,
                    now: now,
                    showTeacher: settingsStore.settings.showTeacher,
                    listColors: listColors,
                    onOpenCourse: { occ in
                        pendingDismissAction = .openCourse(occ)
                        activeSheet = nil
                    },
                    onOpenEvent: { eventId in
                        if let event = live.events.first(where: { $0.id == eventId }) {
                            pendingDismissAction = .openEvent(event)
                        } else if let sub = container.calendarSubscriptions.enabledOverlayEvents.first(where: {
                            $0.event.id == eventId
                        }) {
                            pendingDismissAction = .openSubscribedEvent(
                                sub.event, subscriptionTitle: sub.subscriptionTitle)
                        }
                        activeSheet = nil
                    },
                    onEditEvent: { eventId in
                        pendingDismissAction = .presentSheet(.eventEdit(eventId: eventId))
                        activeSheet = nil
                    },
                    onOpenTask: { taskId in
                        pendingDismissAction = .presentSheet(.todoEdit(taskId: taskId))
                        activeSheet = nil
                    },
                    onToggleTask: { task, done in
                        GokeAgendaActions.toggleTask(
                            task,
                            done: done,
                            now: now,
                            snapshot: container.liveSnapshot,
                            defaultBlockMinutes: settingsStore.settings.defaultBlockMinutes,
                            actions: actions
                        )
                    },
                    onCreateNew: {
                        let target = wrapper.date
                        pendingDismissAction = .presentSheet(.todoEdit(initialDate: target))
                        activeSheet = nil
                    },
                    onCreateEvent: {
                        let target = wrapper.date
                        pendingDismissAction = .presentSheet(.eventEdit(initialDate: target))
                        activeSheet = nil
                    },
                    onViewDay: {
                        let target = wrapper.date
                        activeSheet = nil
                        goto(target)
                    }
                )
                .gokeSheet(detents: [.medium, .large])

            case .eventDetail(let event):
                GokeEventDetailSheet(
                    event: event,
                    snapshot: container.liveSnapshot,
                    onDismiss: { activeSheet = nil },
                    onEdit: {
                        pendingDismissAction = .presentSheet(.eventEdit(eventId: event.id))
                    },
                    onOpenConvertedTask: { taskId in
                        pendingDismissAction = .presentSheet(.todoEdit(taskId: taskId))
                    }
                )
                .gokeSheet(detents: [.medium, .large])

            case .subscribedEventDetail(let event, let subscriptionTitle):
                GokeEventDetailSheet(
                    event: event,
                    snapshot: container.liveSnapshot,
                    onDismiss: { activeSheet = nil },
                    onEdit: nil,
                    onOpenConvertedTask: { _ in },
                    readOnly: true,
                    subscriptionTitle: subscriptionTitle,
                    onManageSubscriptions: {
                        pendingDismissAction = .pushRoute(.calendarSync)
                        activeSheet = nil
                    }
                )
                .gokeSheet(detents: [.medium, .large])

            case .coursePreview(let occ):
                CourseQuickPreviewSheet(
                    occurrence: occ,
                    semester: CourseOccurrenceActions.semester(for: occ, in: container.liveSnapshot),
                    onCancelWeek: { targetOcc in
                        activeSheet = nil
                        CourseOccurrenceActions.cancelSingleWeek(
                            targetOcc,
                            snapshot: container.liveSnapshot,
                            actions: actions
                        )
                    },
                    onStartReschedule: { targetOcc in
                        activeSheet = nil
                        router.startTimetableReschedulePicking(
                            courseId: targetOcc.course.id,
                            preferredSourceWeek: targetOcc.originalWeek
                        )
                    },
                    onRestoreOriginal: { targetOcc in
                        activeSheet = nil
                        CourseOccurrenceActions.restoreOriginalOccurrence(
                            targetOcc,
                            snapshot: container.liveSnapshot,
                            actions: actions
                        )
                    },
                    onOpenTask: { taskId in
                        pendingDismissAction = .presentSheet(.todoEdit(taskId: taskId))
                        activeSheet = nil
                    }
                )
                .gokeSheet(detents: [.medium, .large])
            }
        }
    }

    // MARK: - Native Toolbar & Title Menu

    @ViewBuilder
    private func calendarTitleMenu() -> some View {
        Button {
            activeSheet = .datePicker
        } label: {
            Label("跳转日期…", systemImage: "calendar.badge.clock")
        }
        if selectedDate != today {
            Button {
                goto(today)
            } label: {
                Label("回到今天", systemImage: "calendar.circle")
            }
        }
        Button {
            stepPage(by: -1)
        } label: {
            Label(previousPeriodLabel, systemImage: "chevron.left")
        }
        Button {
            stepPage(by: 1)
        } label: {
            Label(nextPeriodLabel, systemImage: "chevron.right")
        }
        Divider()
        Picker("视图", selection: $mode) {
            Label("月视图", systemImage: "calendar").tag(CalendarDisplayMode.month)
            Label("周视图", systemImage: "calendar.day.timeline.left").tag(CalendarDisplayMode.week)
            Label("3日视图", systemImage: "rectangle.split.3x1").tag(CalendarDisplayMode.threeDay)
            Label("日视图", systemImage: "calendar.day.timeline.leading").tag(CalendarDisplayMode.day)
        }
        Divider()
        Button {
            router.push(.calendarSync)
        } label: {
            Label("日历订阅与同步", systemImage: "arrow.triangle.2.circlepath")
        }
    }

    private var previousPeriodLabel: String {
        switch mode {
        case .month: "上个月"
        case .week: "上一周"
        case .threeDay: "前三天"
        case .day: "前一天"
        }
    }

    private var nextPeriodLabel: String {
        switch mode {
        case .month: "下个月"
        case .week: "下一周"
        case .threeDay: "后三天"
        case .day: "后一天"
        }
    }

    @ToolbarContentBuilder
    private func calendarToolbar() -> some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Picker("视图", selection: $mode) {
                    Label("月视图", systemImage: "calendar").tag(CalendarDisplayMode.month)
                    Label("周视图", systemImage: "calendar.day.timeline.left").tag(CalendarDisplayMode.week)
                    Label("3日视图", systemImage: "rectangle.split.3x1").tag(CalendarDisplayMode.threeDay)
                    Label("日视图", systemImage: "calendar.day.timeline.leading").tag(CalendarDisplayMode.day)
                }
                Divider()
                Button {
                    router.push(.calendarSync)
                } label: {
                    Label("日历订阅与同步", systemImage: "arrow.triangle.2.circlepath")
                }
            } label: {
                Label(mode.shortLabel, systemImage: mode.systemImage)
            }
            .accessibilityLabel("切换日历视图，当前为\(mode.subtitle)")
        }
        GokeAddToolbarMenu(
            label: "添加",
            accessibilityLabel: "添加待办、日程或考试"
        ) {
            Button {
                router.presentQuickAdd(anchorDate: selectedDate)
            } label: {
                Label("快速添加待办", systemImage: "checkmark.circle")
            }
            Button {
                router.present(.eventEdit(initialDate: selectedDate))
            } label: {
                Label("新建日程", systemImage: "calendar.badge.plus")
            }
            Button {
                router.present(.eventEdit(initialDate: selectedDate, initialKind: .EXAM))
            } label: {
                Label("手动添加考试", systemImage: "graduationcap")
            }
        }
    }

    // MARK: - Inset-Grouped Calendar Grid

    /// Pinned above `List(.insetGrouped)` so `GokeHorizontalPager` (`TabView(.page)`) never
    /// nests inside a `UICollectionViewListCell` and never conflicts with `List` vertical scroll
    /// or row `.swipeActions`.
    private func calendarGridCard(activeGrid: CalendarGridData) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
        let gridHeight = CGFloat(activeGrid.rowCount) * 48 + CGFloat(max(0, activeGrid.rowCount - 1)) * 2

        return VStack(spacing: 4) {
            HStack(spacing: 0) {
                ForEach(weekdayHeaders, id: \.self) { label in
                    Text(label)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(horizontalPageSwipeGesture)

            GokeHorizontalPager(
                selection: $pageOffset,
                bounds: nil,
                preloadNeighbors: true,
                isScrollEnabled: true,
                reloadToken: CalendarPagerReloadToken(
                    base: gridBaseKey,
                    selectedDate: selectedDate,
                    simplifyMotion: simplifyMotion
                )
            ) { offset in
                let pageGrid = resolvedGrid(for: offset)
                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(pageGrid.cells) { cell in
                        CalendarDayCellView(
                            cell: cell,
                            isSelected: cell.date == selectedDate,
                            simplifyMotion: simplifyMotion,
                            onTap: { goto(cell.date) },
                            onLongPress: {
                                GokeHaptics.longPressStarted()
                                activeSheet = .dayPreview(CalendarPreviewDate(date: cell.date))
                            }
                        )
                        .equatable()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .id(mode)
            .frame(height: gridHeight)
            .clipped()
            .animation(GokeMotion.standard(reduceMotion: simplifyMotion), value: gridHeight)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .background(
            theme.groupedSurface,
            in: RoundedRectangle(cornerRadius: GokeRadius.grouped, style: .continuous)
        )
        .clipped()
    }

    // MARK: - Unified Selected-Day Agenda Section

    @ViewBuilder
    private func dayAgendaSection(
        date: LocalDate,
        items: [AgendaItem],
        now: LocalDateTime,
        listColors: [String: Int]
    ) -> some View {
        let counts = Self.dayCounts(from: items)
        let titleText = "\(date.month)月\(date.day)日 \(TodayFormatters.weekdayLabel(date.dayOfWeek))"
        let detailParts: [String] = {
            var parts: [String] = []
            if counts.scheduled > 0 { parts.append("\(counts.scheduled) 项日程") }
            if counts.pending > 0 { parts.append("\(counts.pending) 项待办") }
            if counts.done > 0 { parts.append("\(counts.done) 项已完成") }
            return parts
        }()

        Section {
            if items.isEmpty {
                ContentUnavailableView {
                    Label(
                        EmptyPoetry.pick(
                            kind: date == now.date ? .today : .day, tier: .wide, date: date, multiline: true),
                        systemImage: "tray"
                    )
                } actions: {
                    Button("添加待办") {
                        router.presentQuickAdd(anchorDate: date)
                    }
                    .buttonStyle(.borderedProminent)
                    Button("新建日程") {
                        router.present(.eventEdit(initialDate: date))
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            } else {
                ForEach(items) { item in
                    GokeAgendaRow(
                        item: item,
                        now: now,
                        showTeacher: settingsStore.settings.showTeacher,
                        listColors: listColors,
                        onOpenCourse: { occ in
                            activeSheet = .coursePreview(occ)
                        },
                        onOpenEvent: { eventId in
                            if let event = container.liveSnapshot.events.first(where: { $0.id == eventId }) {
                                activeSheet = .eventDetail(event)
                            } else if let sub = container.calendarSubscriptions.enabledOverlayEvents.first(where: {
                                $0.event.id == eventId
                            }) {
                                activeSheet = .subscribedEventDetail(
                                    sub.event, subscriptionTitle: sub.subscriptionTitle)
                            }
                        },
                        onEditEvent: { eventId in
                            router.present(.eventEdit(eventId: eventId))
                        },
                        onOpenTask: { taskId in
                            router.present(.todoEdit(taskId: taskId))
                        },
                        onToggleTask: { task, done in
                            GokeAgendaActions.toggleTask(
                                task,
                                done: done,
                                now: now,
                                snapshot: container.liveSnapshot,
                                defaultBlockMinutes: settingsStore.settings.defaultBlockMinutes,
                                actions: actions
                            )
                        }
                    )
                    .gokeAgendaItemSwipeActions(item: item, now: now)
                }
            }
        } header: {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(titleText)
                        .font(.headline)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !detailParts.isEmpty {
                        Text(detailParts.joined(separator: " · "))
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if date != today {
                    Button("回今天") {
                        goto(today)
                    }
                    .font(.subheadline.weight(.medium))
                }
            }
            .textCase(nil)
            .accessibilityElement(children: .contain)
        }
    }

    // MARK: - Navigation & Helpers

    /// Non-blocking horizontal swipe fallback for Calendar surfaces outside `GokeHorizontalPager`
    /// (weekday header and lower agenda section) so swiping left/right anywhere on Calendar
    /// smoothly advances/rewinds months or weeks without interfering with vertical scrolling.
    private var horizontalPageSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 28, coordinateSpace: .local)
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                let predictedDx = value.predictedEndTranslation.width
                let horizontalMagnitude = max(abs(dx), abs(predictedDx) * 0.65)
                guard horizontalMagnitude >= 52, abs(dx) > abs(dy) * 1.6 else { return }
                stepPage(by: dx < 0 ? 1 : -1)
            }
    }

    private func stepPage(by delta: Int) {
        withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
            pageOffset += delta
        }
    }

    private func consumeRequestedDateIfNeeded() {
        guard let requested = router.requestedCalendarDate else { return }
        router.requestedCalendarDate = nil
        goto(requested)
    }

    private func goto(_ date: LocalDate) {
        let targetOffset = pageOffset(for: date, mode: mode)
        let samePage = targetOffset == pageOffset
        let anim =
            samePage
            ? GokeMotion.press(reduceMotion: simplifyMotion)
            : GokeMotion.snappy(reduceMotion: simplifyMotion)
        withAnimation(anim) {
            selectedDate = date
            pageOffset = targetOffset
        }
    }

    private func syncSelectedDateForPage(offset: Int) {
        let pageAnchor = anchorDate(forPageOffset: offset, mode: mode)
        switch mode {
        case .month:
            if selectedDate.year != pageAnchor.year || selectedDate.month != pageAnchor.month {
                let clampedDay = min(selectedDate.day, pageAnchor.lengthOfMonth)
                selectedDate = LocalDate(year: pageAnchor.year, month: pageAnchor.month, day: clampedDay)
            }
        case .week:
            let nextWeekStart = weekStart(of: pageAnchor)
            let nextWeekEnd = nextWeekStart.addingDays(6)
            if selectedDate < nextWeekStart || selectedDate > nextWeekEnd {
                let dayIndex = weekStart(of: selectedDate).daysUntil(selectedDate)
                let clampedIndex = min(6, max(0, dayIndex))
                selectedDate = nextWeekStart.addingDays(clampedIndex)
            }
        case .threeDay:
            let end = pageAnchor.addingDays(2)
            if selectedDate < pageAnchor || selectedDate > end {
                selectedDate = pageAnchor
            }
        case .day:
            if selectedDate != pageAnchor {
                selectedDate = pageAnchor
            }
        }
    }

    private func refreshClockAndToday() {
        let freshNow = GokeForegroundMinuteClock.minuteQuantizedNow()
        if cachedNow != freshNow {
            cachedNow = freshNow
        }
        handleDayRolloverIfNeeded(currentToday: freshNow.date)
    }

    private func handleDayRolloverIfNeeded(currentToday: LocalDate) {
        guard today != currentToday else { return }
        let wasOnOldToday = selectedDate == today
        today = currentToday
        let freshNow = GokeForegroundMinuteClock.minuteQuantizedNow()
        if cachedNow != freshNow {
            cachedNow = freshNow
        }
        if wasOnOldToday {
            let targetOffset = pageOffset(for: currentToday, mode: mode)
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                selectedDate = currentToday
                pageOffset = targetOffset
            }
        }
    }

    private func recomputeGridWindow() {
        let key = gridBaseKey
        let targetOffsets = [pageOffset - 2, pageOffset - 1, pageOffset, pageOffset + 1, pageOffset + 2]
        gridCache.prewarm(
            offsets: targetOffsets,
            key: key,
            anchorForOffset: { anchorDate(forPageOffset: $0, mode: key.mode) },
            liveSnapshot: container.liveSnapshot,
            subscribedEvents: container.calendarSubscriptions.enabledOverlayEvents
        )
    }

    static func dayCounts(from items: [AgendaItem]) -> (scheduled: Int, pending: Int, done: Int) {
        var scheduled = 0
        var pendingIds = Set<String>()
        var doneIds = Set<String>()
        for item in items {
            switch item {
            case .course, .event, .subscribedEvent:
                scheduled += 1
            case .task(let t, _, _):
                if t.done { doneIds.insert(t.id) } else { pendingIds.insert(t.id) }
            case .block(let t, _, _):
                if t.done { doneIds.insert(t.id) } else { pendingIds.insert(t.id) }
            }
        }
        return (scheduled, pendingIds.count, doneIds.count)
    }
}

// MARK: - Scoped Timeline Live Clock Host

/// Scopes the 60-second live `now` tick exclusively to the timeline page displaying `today`,
/// so `CalendarView.body` never rebuilds on minute ticks in `.month`/`.week` modes, on
/// non-today timeline pages, or when cosmetic timers are paused by `GokePerformancePolicy`.
private struct CalendarTimelineClockHost<Content: View>: View {
    let isVisible: Bool
    let shouldTick: Bool
    let refreshNow: LocalDateTime
    let today: LocalDate
    let onDayChanged: (LocalDate) -> Void
    let content: @MainActor (LocalDateTime) -> Content

    @State private var currentNow: LocalDateTime

    init(
        isVisible: Bool,
        shouldTick: Bool,
        refreshNow: LocalDateTime,
        today: LocalDate,
        onDayChanged: @escaping (LocalDate) -> Void,
        @ViewBuilder content: @escaping @MainActor (LocalDateTime) -> Content
    ) {
        self.isVisible = isVisible
        self.shouldTick = shouldTick
        self.refreshNow = refreshNow
        self.today = today
        self.onDayChanged = onDayChanged
        self.content = content
        self._currentNow = State(initialValue: refreshNow)
    }

    private var clockKey: GokeForegroundClockKey {
        GokeForegroundClockKey(isVisible: isVisible, shouldTick: shouldTick)
    }

    var body: some View {
        content(currentNow)
            .task(id: clockKey) {
                await GokeForegroundMinuteClock.run(key: clockKey) { freshNow in
                    if freshNow != currentNow {
                        currentNow = freshNow
                    }
                    if freshNow.date != today {
                        onDayChanged(freshNow.date)
                    }
                }
            }
            .onChange(of: refreshNow) { _, newNow in
                if newNow != currentNow {
                    currentNow = newNow
                }
            }
    }
}

// MARK: - Day Cell & 3-Shape Canvas Indicators (Android CalendarScreen.kt:802-890, 1110-1147 Parity)

private struct CalendarDayCellView: View, Equatable {
    let cell: CalendarCellData
    let isSelected: Bool
    let simplifyMotion: Bool
    let onTap: () -> Void
    let onLongPress: () -> Void

    @Environment(\.gokeTheme) private var theme
    @State private var didTriggerLongPress: Bool = false

    nonisolated static func == (lhs: CalendarDayCellView, rhs: CalendarDayCellView) -> Bool {
        lhs.cell == rhs.cell
            && lhs.isSelected == rhs.isSelected
            && lhs.simplifyMotion == rhs.simplifyMotion
    }

    private var hasMarks: Bool {
        cell.marks.scheduled > 0 || cell.marks.tasks > 0 || cell.marks.doneTasks > 0
    }

    var body: some View {
        let fgColor: Color = {
            if isSelected { return theme.onAccent }
            if cell.isToday { return theme.accent }
            if !cell.isCurrentMonth { return theme.tertiaryLabel }
            return .primary
        }()

        Button {
            if didTriggerLongPress {
                didTriggerLongPress = false
                return
            }
            onTap()
        } label: {
            VStack(spacing: 2) {
                ZStack {
                    if isSelected {
                        Circle()
                            .fill(cell.isToday ? Color.accentColor : Color.primary)
                            .frame(width: 32, height: 32)
                            .transition(simplifyMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
                    }

                    Text("\(cell.date.day)")
                        .font(.body.weight((cell.isToday || isSelected) ? .semibold : .regular))
                        .monospacedDigit()
                        .foregroundStyle(isSelected && !cell.isToday ? theme.systemBackground : fgColor)
                }
                .frame(width: 32, height: 32)
                .animation(GokeMotion.press(reduceMotion: simplifyMotion), value: isSelected)

                if hasMarks && cell.isCurrentMonth {
                    // 0 = course (muted), 1 = event (orange), 2 = pending task (accent), 3 = done task (tertiary)
                    let shapes: [Int] = {
                        var list: [Int] = []
                        if cell.marks.events > 0 { list.append(1) }
                        if cell.marks.tasks > 0 && list.count < 3 { list.append(2) }
                        if cell.marks.courses > 0 && list.count < 3 { list.append(0) }
                        if list.isEmpty && cell.marks.doneTasks > 0 { list.append(3) }
                        return list
                    }()
                    HStack(spacing: 3) {
                        ForEach(Array(shapes.enumerated()), id: \.offset) { _, kind in
                            let markColor: Color = {
                                switch kind {
                                case 1: return theme.secondary
                                case 2: return theme.accent
                                case 3: return theme.tertiaryLabel
                                default: return Color.secondary.opacity(0.65)
                                }
                            }()
                            if kind == 2 {
                                Circle()
                                    .strokeBorder(markColor, lineWidth: 1.2)
                                    .frame(width: 5.5, height: 5.5)
                            } else {
                                Circle()
                                    .fill(markColor)
                                    .frame(width: 4.5, height: 4.5)
                            }
                        }
                    }
                    .frame(width: 36, height: 9)
                } else {
                    Color.clear.frame(width: 36, height: 9)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.mintCompact)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45, maximumDistance: 8)
                .onEnded { _ in
                    didTriggerLongPress = true
                    onLongPress()
                }
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(cell.date.month)月\(cell.date.day)日")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "预览当日日程", onLongPress)
    }
}

// MARK: - Date Picker Dialog Sheet (HIG Graphical DatePicker)

private struct CalendarDatePickerSheet: View {
    let initialDate: LocalDate
    let onSelect: (LocalDate) -> Void
    let onCancel: () -> Void

    @State private var pickedDate: Date

    init(
        initialDate: LocalDate,
        onSelect: @escaping (LocalDate) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.initialDate = initialDate
        self.onSelect = onSelect
        self.onCancel = onCancel
        var comps = DateComponents()
        comps.year = initialDate.year
        comps.month = initialDate.month
        comps.day = initialDate.day
        let d = Calendar.current.date(from: comps) ?? Date()
        self._pickedDate = State(initialValue: d)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    DatePicker(
                        "选择日期",
                        selection: $pickedDate,
                        displayedComponents: [.date]
                    )
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("跳转日期")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        let comps = Calendar.current.dateComponents([.year, .month, .day], from: pickedDate)
                        let result = LocalDate(
                            year: comps.year ?? initialDate.year,
                            month: comps.month ?? initialDate.month,
                            day: comps.day ?? initialDate.day
                        )
                        onSelect(result)
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}

// MARK: - Long-Press Day Preview Sheet (Android CalendarScreen.kt:340-404 Parity)

private struct CalendarDayPreviewSheet: View {
    let date: LocalDate
    let entries: [AgendaItem]
    let now: LocalDateTime
    let showTeacher: Bool
    let listColors: [String: Int]
    let onOpenCourse: (CourseOccurrence) -> Void
    let onOpenEvent: (String) -> Void
    let onEditEvent: (String) -> Void
    let onOpenTask: (String) -> Void
    let onToggleTask: (GokeTask, Bool) -> Void
    let onCreateNew: () -> Void
    let onCreateEvent: () -> Void
    let onViewDay: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let counts = CalendarView.dayCounts(from: entries)
        let titleText = "\(date.month)月\(date.day)日 \(TodayFormatters.weekdayLabel(date.dayOfWeek))"
        let detailText: String? = {
            var parts: [String] = []
            if counts.scheduled > 0 { parts.append("\(counts.scheduled) 项日程") }
            if counts.pending > 0 { parts.append("\(counts.pending) 项待办") }
            if counts.done > 0 { parts.append("\(counts.done) 项已完成") }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }()

        NavigationStack {
            Group {
                if entries.isEmpty {
                    ContentUnavailableView(
                        EmptyPoetry.pick(
                            kind: date == now.date ? .today : .day, tier: .wide, date: date, multiline: true),
                        systemImage: "tray"
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            ForEach(entries) { entry in
                                GokeAgendaRow(
                                    item: entry,
                                    now: now,
                                    showTeacher: showTeacher,
                                    listColors: listColors,
                                    onOpenCourse: onOpenCourse,
                                    onOpenEvent: onOpenEvent,
                                    onEditEvent: onEditEvent,
                                    onOpenTask: onOpenTask,
                                    onToggleTask: onToggleTask
                                )
                                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                    if let task = entry.extractedTask {
                                        GokeAgendaSwipeButtons.taskComplete(task) {
                                            onToggleTask(task, !task.done)
                                        }
                                    }
                                }
                            }
                        } header: {
                            if #unavailable(iOS 26.0), let detailText {
                                Text(detailText)
                                    .monospacedDigit()
                                    .textCase(nil)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle(titleText)
            .navigationBarTitleDisplayMode(.inline)
            .gokeNavigationSubtitle(detailText ?? "")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if #available(iOS 26.0, *) {
                        Button(role: .close) { dismiss() }
                    } else {
                        Button("关闭") { dismiss() }
                    }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Menu("新建") {
                        Button(action: onCreateNew) {
                            Label("新建待办", systemImage: "checkmark.circle")
                        }
                        Button(action: onCreateEvent) {
                            Label("新建日程", systemImage: "calendar.badge.plus")
                        }
                    }
                    Spacer()
                    Button("查看当天", action: onViewDay)
                        .fontWeight(.semibold)
                }
            }
        }
    }
}
