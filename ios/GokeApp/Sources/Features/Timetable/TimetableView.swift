import Foundation
import GokeCore
import GokeShared
import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

// MARK: - Drag / Selection / Sheet Draft Models

private enum TaskBlockDragMode: Equatable {
    case move
    case resizeTop
    case resizeBottom
}

private struct DraggingTaskBlockState: Equatable {
    let task: GokeTask
    let originStart: LocalDateTime
    let originMinutes: Int
    let mode: TaskBlockDragMode
    var previewStart: LocalDateTime
    var previewMinutes: Int
    var rawDeltaY: CGFloat
}

private struct DraggingCourseBlockState: Equatable {
    let occurrence: CourseOccurrence
    let mode: TaskBlockDragMode
    let originColIndex: Int
    var targetColIndex: Int
    var targetDayOfWeek: Int
    var targetStartPeriod: Int
    var targetEndPeriod: Int
}

private struct BoxSelectState: Equatable {
    let startDayIndex: Int
    let startPeriod: Int
    var endDayIndex: Int
    var endPeriod: Int
}

private struct BoxSelectTodoDraft: Identifiable, Hashable {
    var id: String {
        "\(dates.first?.description ?? ""):\(startTime.description)-\(endTime.description):\(dates.count)"
    }
    let dates: [LocalDate]
    let startTime: LocalTime
    let endTime: LocalTime
}

private struct DragSnapKey: Equatable {
    let dayOfWeek: Int
    let startPeriod: Int
    let endPeriod: Int
}

private struct ReschedulePickDraft: Identifiable, Hashable {
    var id: String {
        "\(course.id):\(sourceWeek)->\(targetWeek):\(targetDayOfWeek):\(targetStartPeriod)-\(targetEndPeriod)"
    }
    let course: Course
    let sourceWeek: Int
    let initialRoom: String
    let targetWeek: Int
    let targetDayOfWeek: Int
    let targetStartPeriod: Int
    let targetEndPeriod: Int
}

private enum TimetableActiveSheet: Identifiable {
    case weekPicker
    case quickSettings
    case timetableSwitcher
    case export
    case importShift
    case createSemester
    case createReferenceSemester
    case editSemester(Semester)
    case previewCourse(CourseOccurrence)
    case emptySlot(QuickSlotCourseHandoff)
    case todoDraft(TodoEditDraft)
    case boxSelectTodo(BoxSelectTodoDraft)
    case quickSlot(QuickSlotDraft)
    case courseDragConfirm(CourseDragPending)
    case rescheduleConfirm(ReschedulePickDraft)
    case syncDiffDetail
    case cancelledWeek(week: Int)
    case cancelledGhost(CancelledCourseOccurrence)

    var id: String {
        switch self {
        case .weekPicker: "weekPicker"
        case .quickSettings: "quickSettings"
        case .timetableSwitcher: "timetableSwitcher"
        case .export: "export"
        case .importShift: "importShift"
        case .createSemester: "createSemester"
        case .createReferenceSemester: "createReferenceSemester"
        case .editSemester(let sem): "editSemester:\(sem.id)"
        case .previewCourse(let occ): "preview:\(occ.id)"
        case .emptySlot(let handoff): "empty:\(handoff.id)"
        case .todoDraft(let draft): "todoDraft:\(draft.id.uuidString)"
        case .boxSelectTodo(let draft): "box:\(draft.id)"
        case .quickSlot(let draft): "quick:\(draft.id)"
        case .courseDragConfirm(let pending): "courseDrag:\(pending.id)"
        case .rescheduleConfirm(let draft): "reschedule:\(draft.id)"
        case .syncDiffDetail: "syncDiffDetail"
        case .cancelledWeek(let week): "cancelledWeek:\(week)"
        case .cancelledGhost(let item): "cancelledGhost:\(item.id)"
        }
    }
}

private enum PendingTimetableSheetAction {
    case openTask(String)
    case openPeriods(semesterId: String)
    case openEditTimetable
    case openCourseDraft(QuickSlotCourseHandoff)
    case openQuickSlot(QuickSlotDraft)
    case openCourseDetail(courseId: String)
    case openTodoDraft(TodoEditDraft)
    case startReschedule(course: Course, preferredSourceWeek: Int?, initialRoom: String)
}

private struct TimetableCacheBaseKey: Equatable, Sendable {
    let timetableRevision: UInt64
    let semesterId: String?
    let defaultBlockMinutes: Int
    let includeTimedEvents: Bool
    let shiftPreviewToken: String?
    let syncDiffToken: String?
}

private struct TimetableCacheKey: Equatable {
    let base: TimetableCacheBaseKey
    let selectedWeek: Int
    let ready: Bool
}

private struct TimetableTodoCountsKey: Equatable {
    let snapshotRevision: UInt64
    let semesterId: String?
    let ready: Bool
}

private struct TimetableLiveClockKey: Equatable {
    let isVisible: Bool
    let shouldTick: Bool
    let intervalSeconds: Int
}

private struct TimetablePagerReloadToken: Equatable {
    let base: TimetableCacheBaseKey
    let today: LocalDate
    let actualCurrentWeek: Int
    let isLiveCurrentWeekVisible: Bool
    let shouldTick: Bool
    let intervalSeconds: Int
    let showWeekend: Bool
    let showTeacher: Bool
    let cardStyle: TimetableCardStyle
    let sessionTodoCounts: [CourseOccurrenceKey: Int]
    let reschedulePickingCourseId: String?
    let highlightedDiffTarget: TimetableDiffHighlightTarget?
}

@MainActor
private final class WeekLayoutCacheBox {
    private var baseKey: TimetableCacheBaseKey?
    private var layouts: [Int: TimetableWeekLayout] = [:]

    func invalidate() {
        baseKey = nil
        layouts.removeAll(keepingCapacity: true)
    }

    func layout(
        for week: Int,
        semester: Semester,
        key: TimetableCacheBaseKey,
        liveSnapshot: AppSnapshot
    ) -> TimetableWeekLayout {
        if baseKey != key {
            baseKey = key
            layouts.removeAll(keepingCapacity: true)
        }
        if let cached = layouts[week], cached.semesterId == semester.id {
            return cached
        }
        let built =
            TimetableLayout.buildWeek(
                snapshot: liveSnapshot,
                semester: semester,
                week: week,
                defaultBlockMinutes: key.defaultBlockMinutes,
                includeTimedEvents: key.includeTimedEvents
            ) ?? Self.fallbackLayout(week: week, semester: semester)
        layouts[week] = built
        return built
    }

    func missingWeeks(
        around selectedWeek: Int,
        totalWeeks: Int,
        semesterId: String,
        key: TimetableCacheBaseKey
    ) -> [Int] {
        let low = max(1, selectedWeek - 2)
        let high = min(totalWeeks, selectedWeek + 2)
        guard low <= high else { return [] }
        if baseKey != key {
            return Array(low...high)
        }
        return (low...high).filter { layouts[$0]?.semesterId != semesterId }
    }

    func merge(
        _ built: [Int: TimetableWeekLayout],
        for key: TimetableCacheBaseKey,
        around selectedWeek: Int
    ) {
        if baseKey != key {
            baseKey = key
            layouts.removeAll(keepingCapacity: true)
        }
        for (week, layout) in built where layouts[week]?.semesterId != layout.semesterId {
            layouts[week] = layout
        }
        if layouts.count > 12 {
            layouts = layouts.filter { abs($0.key - selectedWeek) <= 4 }
        }
    }

    private static func fallbackLayout(week: Int, semester: Semester) -> TimetableWeekLayout {
        let semCal = SemesterCalendar(semester: semester)
        let fallbackColumns = (1...7).map { dow in
            TimetableColumn(
                dayOfWeek: dow,
                date: semCal.dateOf(week: week, dayOfWeek: dow),
                slots: [],
                flexiblePills: []
            )
        }
        return TimetableWeekLayout(
            semesterId: semester.id,
            week: week,
            startDate: semCal.weekStart(week),
            endDate: semCal.weekEnd(week),
            periods: semester.periods,
            columns: fallbackColumns
        )
    }
}

// MARK: - TimetableView

/// Android 1:1 Clean Paper Grid "课表" tab with 120Hz precomputed `TimetableWeekLayout`,
/// scoped current-week live heartbeat, in-place `CourseQuickPreviewSheet`,
/// `TimetableWeekPickerSheet`, long-press box-select, and `TaskBlock` move/resize gestures.
///
/// Zero ViewModels: derives layout directly from `AppContainer`, routes via `AppRouter`,
/// and commits all mutations through `ActionDispatcher`.
struct TimetableView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage("goke.timetable.showWeekend") private var showWeekend: Bool = true
    /// Local viewed timetable ID decoupled from global `currentSemester` (`nil` follows primary `currentSemester`).
    @State private var viewedSemesterId: String?
    /// `nil` follows the viewed semester's `clampedCurrentWeek` so Frame 1 renders directly on the real week
    /// with zero Week-1 initial layout or `.onChange` jump.
    @State private var selectedWeekOverride: Int?
    @State private var didRenderInitialFrame: Bool = false
    @State private var today: LocalDate = .today()
    @State private var pickerNonEmptyWeeks: Set<Int> = []
    @State private var dismissedEmptyBanner: Bool = false
    @State private var activeSheet: TimetableActiveSheet?
    @State private var reschedulePickingCourse: Course?
    @State private var rescheduleSourceWeek: Int = 1
    @State private var rescheduleInitialRoom: String = ""
    @State private var lastQuickSlotKind: QuickSlotKind = .course
    @State private var quickShiftBrush: QuickShiftBrush?
    @State private var pendingSheetAction: PendingTimetableSheetAction?
    @State private var weekCache = WeekLayoutCacheBox()
    @State private var sessionTodoCounts: [CourseOccurrenceKey: Int] = [:]
    @State private var isGridDragging: Bool = false
    @State private var shiftPreview: ShiftPreviewSession?
    @State private var syncDiffPreview: TimetableSyncDiffSession?
    @State private var highlightedDiffTarget: TimetableDiffHighlightTarget?

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    init() {}

    private var primarySemester: Semester? {
        container.liveSnapshot.currentSemester
    }

    private var viewedSemester: Semester? {
        if let id = viewedSemesterId,
            let found = container.liveSnapshot.semesters.first(where: { $0.id == id })
        {
            return found
        }
        return primarySemester ?? container.liveSnapshot.semesters.first
    }

    private var isViewingPrimary: Bool {
        guard let viewed = viewedSemester, let primary = primarySemester else { return false }
        return viewed.id == primary.id
    }

    private var isViewingReference: Bool {
        viewedSemester?.isReference == true
    }

    private var effectiveShowWeekend: Bool {
        viewedSemester?.showWeekendOverride ?? showWeekend
    }

    private var effectiveSyncDiffPreview: TimetableSyncDiffSession? {
        isViewingPrimary ? syncDiffPreview : nil
    }

    private var effectiveShiftPreview: ShiftPreviewSession? {
        isViewingPrimary ? shiftPreview : nil
    }

    private var effectiveSessionTodoCounts: [CourseOccurrenceKey: Int] {
        isViewingReference ? [:] : sessionTodoCounts
    }

    private var hasSemesterCourses: Bool {
        guard let sem = viewedSemester else { return false }
        return container.liveSnapshot.courses.contains { $0.semesterId == sem.id }
    }

    private var totalWeeks: Int {
        max(1, viewedSemester?.totalWeeks ?? 20)
    }

    /// Unclamped week number relative to `week1Monday` (can be `<= 0` before semester or `> totalWeeks` after semester).
    private var actualCurrentWeek: Int {
        guard let sem = viewedSemester else { return 1 }
        return SemesterCalendar(semester: sem).weekOf(today)
    }

    /// Clamped page index in `1...totalWeeks` for initial page and tab-reselect jump.
    private var clampedCurrentWeek: Int {
        min(max(1, actualCurrentWeek), totalWeeks)
    }

    private var selectedWeek: Int {
        guard let override = selectedWeekOverride else { return clampedCurrentWeek }
        return min(max(1, override), totalWeeks)
    }

    private var selectedWeekBinding: Binding<Int> {
        Binding(
            get: { selectedWeek },
            set: { newValue in
                selectedWeekOverride = min(max(1, newValue), totalWeeks)
            }
        )
    }

    private var selectedWeekDateRangeText: String {
        guard let sem = viewedSemester else { return "" }
        let cal = SemesterCalendar(semester: sem)
        let s = cal.weekStart(selectedWeek)
        let e = cal.weekEnd(selectedWeek)
        return "\(s.month)/\(s.day)–\(e.month)/\(e.day)"
    }

    private var semesterBoundaryStatusText: String? {
        guard let sem = viewedSemester else { return nil }
        if actualCurrentWeek < 1 {
            let daysUntilStart = max(1, today.daysUntil(sem.week1Monday))
            return "未开学 · 距第 1 周还有 \(daysUntilStart) 天"
        } else if actualCurrentWeek > totalWeeks {
            return "已结课"
        }
        return nil
    }

    private var navigationSubtitleText: String {
        guard viewedSemester != nil else { return "" }
        if let boundary = semesterBoundaryStatusText {
            return "\(selectedWeekDateRangeText) · \(boundary)"
        }
        return selectedWeekDateRangeText
    }

    private var effectiveLiveSnapshot: AppSnapshot {
        effectiveSyncDiffPreview?.after ?? effectiveShiftPreview?.previewSnapshot ?? container.liveSnapshot
    }

    private var cacheBaseKey: TimetableCacheBaseKey {
        TimetableCacheBaseKey(
            timetableRevision: container.timetableRevision,
            semesterId: viewedSemester?.id,
            defaultBlockMinutes: settingsStore.settings.defaultBlockMinutes,
            includeTimedEvents: !isViewingReference,
            shiftPreviewToken: effectiveShiftPreview.map { "\($0.selectedPerson)#\($0.plan.changeSet.id)" },
            syncDiffToken: effectiveSyncDiffPreview?.id
        )
    }

    private var cacheKey: TimetableCacheKey {
        TimetableCacheKey(
            base: cacheBaseKey,
            selectedWeek: selectedWeek,
            ready: didRenderInitialFrame
        )
    }

    private var todoCountsKey: TimetableTodoCountsKey {
        TimetableTodoCountsKey(
            snapshotRevision: container.snapshotRevision,
            semesterId: isViewingReference ? nil : viewedSemester?.id,
            ready: didRenderInitialFrame
        )
    }

    private var isLiveTimetableVisible: Bool {
        scenePhase == .active
            && router.selectedTab == .timetable
            && selectedWeek == actualCurrentWeek
    }

    private var shouldTickLiveTimetableClock: Bool {
        !performance.shouldPauseCosmeticTimers
    }

    private var liveClockIntervalSeconds: Int {
        performance.isDegraded ? 60 : 30
    }

    var body: some View {
        VStack(spacing: 0) {
            if let sem = viewedSemester {
                timetableBody(semester: sem)
            } else if let bootstrapError = container.bootstrapError {
                bootstrapErrorView(message: bootstrapError)
            } else if !container.isHydrated {
                hydratingGridShell
            } else {
                emptySemesterView
            }
        }
        .background {
            TimetableWallpaperLayer(
                style: settingsStore.settings.timetableCardStyle,
                scrimColor: theme.paper,
                forWidget: false
            )
            .ignoresSafeArea()
        }
        .gokeRootScreen(background: .plain)
        .navigationTitle(viewedSemester != nil ? "" : "课表")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { timetableToolbar }
        .sheet(item: $activeSheet, onDismiss: flushPendingSheetAction) { sheet in
            switch sheet {
            case .weekPicker:
                TimetableWeekPickerSheet(
                    selectedWeek: selectedWeekBinding,
                    currentWeek: actualCurrentWeek,
                    totalWeeks: totalWeeks,
                    semester: viewedSemester,
                    nonEmptyWeeks: pickerNonEmptyWeeks
                )
                .gokeSheet(detents: Set([.medium]))

            case .timetableSwitcher:
                TimetableSwitcherSheet(
                    viewedSemesterId: viewedSemester?.id,
                    primarySemesterId: primarySemester?.id,
                    onSelect: { sem in
                        withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                            viewedSemesterId = sem.id == primarySemester?.id ? nil : sem.id
                        }
                    },
                    onCreatePersonal: {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            activeSheet = .createSemester
                        }
                    },
                    onCreateReference: {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            activeSheet = .createReferenceSemester
                        }
                    },
                    onEditSemester: { sem in
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            activeSheet = .editSemester(sem)
                        }
                    },
                    onManageAll: {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            router.push(.editTimetable(semesterId: viewedSemester?.id))
                        }
                    }
                )
                .gokeSheet(detents: Set([.medium, .large]))

            case .export:
                TimetableExportSheet(initialWeek: selectedWeek)
                    .gokeSheet(detents: Set([.large]))

            case .importShift:
                if let sem = viewedSemester {
                    ShiftImportSheet(semester: sem) { session in
                        withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                            shiftPreview = session
                            if let firstConflict = session.conflicts.first {
                                selectedWeekOverride = firstConflict.week
                            } else if let range = session.plan.dateRange,
                                let week = TimetableDiff.weekOfDate(in: container.liveSnapshot, date: range.lowerBound),
                                (1...totalWeeks).contains(week)
                            {
                                selectedWeekOverride = week
                            }
                        }
                        refreshShiftJobNameIfNeeded(semester: sem, fallbackTitle: "勤工俭学")
                    }
                    .gokeSheet(detents: Set([.medium, .large]))
                }

            case .createSemester:
                SemesterFormSheet(semester: nil, defaultIsReference: false) { created in
                    if !created.isCurrent {
                        viewedSemesterId = created.id
                    } else {
                        viewedSemesterId = nil
                    }
                }
                .gokeSheet(detents: Set([.medium, .large]))

            case .createReferenceSemester:
                SemesterFormSheet(semester: nil, defaultIsReference: true) { created in
                    viewedSemesterId = created.id
                }
                .gokeSheet(detents: Set([.medium, .large]))

            case .editSemester(let sem):
                SemesterFormSheet(semester: sem)
                    .gokeSheet(detents: Set([.medium, .large]))

            case .quickSettings:
                TimetableQuickSettingsSheet(
                    showWeekend: $showWeekend,
                    currentSemester: viewedSemester,
                    onOpenPeriods: { semesterId in
                        pendingSheetAction = .openPeriods(semesterId: semesterId)
                        activeSheet = nil
                    },
                    onOpenEditTimetable: {
                        pendingSheetAction = .openEditTimetable
                        activeSheet = nil
                    }
                )
                .gokeSheet(detents: Set([.medium, .large]))

            case .previewCourse(let occ):
                CourseQuickPreviewSheet(
                    occurrence: occ,
                    semester: viewedSemester,
                    onCancelWeek: { targetOcc in
                        activeSheet = nil
                        cancelSingleWeek(targetOcc)
                    },
                    onStartReschedule: { targetOcc in
                        pendingSheetAction = .startReschedule(
                            course: targetOcc.course,
                            preferredSourceWeek: targetOcc.originalWeek,
                            initialRoom: targetOcc.room
                        )
                        activeSheet = nil
                    },
                    onRestoreOriginal: { targetOcc in
                        activeSheet = nil
                        restoreOriginalOccurrence(targetOcc)
                    },
                    onOpenTask: { taskId in
                        pendingSheetAction = .openTask(taskId)
                        activeSheet = nil
                    }
                )
                .gokeSheet(detents: Set([.medium, .large]))

            case .emptySlot(let handoff):
                let maxP = viewedSemester?.periods.last?.index ?? 12
                let resolved = QuickSlotHandoffMapper.resolveCourseDraft(
                    handoff,
                    totalWeeks: totalWeeks,
                    maxPeriod: maxP
                )
                CourseEditView(
                    courseId: nil,
                    semesterId: viewedSemester?.id,
                    initialDayOfWeek: resolved.dayOfWeek,
                    initialStartPeriod: resolved.startPeriod,
                    initialEndPeriod: resolved.endPeriod,
                    initialWeek: resolved.week,
                    initialTitle: resolved.title,
                    initialRoom: resolved.room,
                    initialWeeks: resolved.weeks,
                    initialKind: resolved.eventKind,
                    initialColorIndex: resolved.colorIndex,
                    isSheet: true
                )
                .gokeSheet(detents: Set([.large]))

            case .todoDraft(let draft):
                TodoEditView(draft: draft, isSheet: true)
                    .gokeSheet(detents: Set([.large]))

            case .boxSelectTodo(let draft):
                BoxSelectTimedTaskSheet(draft: draft)
                    .gokeSheet(detents: Set([.medium]))

            case .quickSlot(let draft):
                if let sem = viewedSemester {
                    let recentShift = container.liveSnapshot.courses
                        .filter { $0.semesterId == sem.id && $0.isShift && !$0.name.isEmpty }
                        .sorted { $0.updatedAt > $1.updatedAt }
                        .first
                    TimetableQuickSlotSheet(
                        draft: draft,
                        semester: sem,
                        initialKind: lastQuickSlotKind,
                        defaultShiftTitle: settingsStore.settings.shiftPersonName,
                        recentShift: recentShift,
                        defaultColorIndex: container.liveSnapshot.courses.count % 8,
                        onKindChanged: { next in
                            lastQuickSlotKind = next
                        },
                        onOpenFullCourseEditor: { handoff in
                            pendingSheetAction = .openCourseDraft(handoff)
                            activeSheet = nil
                        },
                        onOpenFullTodoEditor: { todoDraft in
                            pendingSheetAction = .openTodoDraft(todoDraft)
                            activeSheet = nil
                        },
                        onStartBrush: { brush in
                            quickShiftBrush = brush
                            lastQuickSlotKind = .shift
                        }
                    )
                    .gokeSheet(detents: Set([.medium, .large]))
                }

            case .courseDragConfirm(let pending):
                CourseDragConfirmSheet(
                    pending: pending,
                    onOnlyThisWeek: { item in
                        commitCourseDragThisWeek(item)
                    },
                    onAllWeeks: { item in
                        commitCourseDragAllWeeks(item)
                    }
                )
                .gokeSheet(detents: Set([.medium]))

            case .rescheduleConfirm(let draft):
                ReschedulePickConfirmSheet(
                    draft: draft,
                    semester: viewedSemester,
                    onPickOnGrid: {
                        pendingSheetAction = .startReschedule(
                            course: draft.course,
                            preferredSourceWeek: draft.sourceWeek,
                            initialRoom: draft.initialRoom
                        )
                        activeSheet = nil
                    },
                    onConfirmed: { targetWeek in
                        withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                            reschedulePickingCourse = nil
                            selectedWeekOverride = min(max(1, targetWeek), totalWeeks)
                        }
                    }
                )
                .gokeSheet(detents: Set([.medium, .large]))

            case .syncDiffDetail:
                if let session = effectiveSyncDiffPreview {
                    TimetableDiffView(
                        before: session.before,
                        after: session.after,
                        report: session.report,
                        onConfirm: {
                            applySyncDiffPreview(session)
                        }
                    )
                    .gokeSheet(detents: Set([.large]))
                }

            case .cancelledWeek(let week):
                let weekItems = cancelledOccurrences(in: week)
                CancelledWeekSheet(
                    week: week,
                    items: weekItems,
                    onRestore: { item in
                        restoreCancelledOccurrence(item)
                        if weekItems.count <= 1 {
                            activeSheet = nil
                        }
                    },
                    onOpenCourseDetail: { item in
                        pendingSheetAction = .openCourseDetail(courseId: item.course.id)
                        activeSheet = nil
                    }
                )
                .gokeSheet(detents: Set([.medium, .large]))

            case .cancelledGhost(let item):
                CancelledGhostSheet(
                    item: item,
                    onRestore: {
                        activeSheet = nil
                        restoreCancelledOccurrence(item)
                    },
                    onOpenCourseDetail: {
                        pendingSheetAction = .openCourseDetail(courseId: item.course.id)
                        activeSheet = nil
                    },
                    onAddNewAtSlot: {
                        let periods = viewedSemester.map { SemesterCalendar(semester: $0).periods } ?? []
                        pendingSheetAction = .openQuickSlot(
                            QuickSlotDraft(
                                week: item.week,
                                days: [item.course.dayOfWeek],
                                dates: [item.date],
                                startPeriod: item.startPeriod,
                                endPeriod: item.endPeriod,
                                periods: periods,
                                fromDrag: false
                            )
                        )
                        activeSheet = nil
                    }
                )
                .gokeSheet(detents: Set([.medium]))
            }
        }
        .task(id: cacheKey) {
            await rebuildVisibleWeekLayouts()
        }
        .task(id: todoCountsKey) {
            await rebuildSessionTodoCounts()
        }
        .onAppear {
            if !didRenderInitialFrame {
                DispatchQueue.main.async {
                    didRenderInitialFrame = true
                }
            }
            consumeRequestedWeekIfNeeded()
            consumePendingRescheduleIfNeeded()
        }
        .onChange(of: router.requestedTimetableWeek) { _, _ in
            consumeRequestedWeekIfNeeded()
        }
        .onChange(of: router.pendingRescheduleCourseId) { _, _ in
            consumePendingRescheduleIfNeeded()
        }
        .onChange(of: router.reselectCount(for: .timetable)) { _, _ in
            withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                selectedWeekOverride = clampedCurrentWeek
            }
        }
        .onChange(of: container.liveSnapshot.semesters.map(\.id)) { _, ids in
            if let id = viewedSemesterId, !ids.contains(id) {
                viewedSemesterId = nil
            }
        }
        .onChange(of: viewedSemester?.id) { oldId, newId in
            guard oldId != newId else { return }
            selectedWeekOverride = nil
            isGridDragging = false
            reschedulePickingCourse = nil
            quickShiftBrush = nil
            weekCache.invalidate()
            dismissedEmptyBanner = false
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                let currentToday = LocalDate.today()
                if today != currentToday {
                    today = currentToday
                }
            }
        }
        .onChange(of: router.selectedTab) { _, tab in
            if tab == .timetable {
                let currentToday = LocalDate.today()
                if today != currentToday {
                    today = currentToday
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .gokeStageTimetableSyncDiff)) { note in
            guard let session = note.object as? TimetableSyncDiffSession else { return }
            stageSyncDiffPreview(session)
        }
    }

    // MARK: - Native Toolbar

    private func openWeekPicker() {
        if let sem = viewedSemester {
            pickerNonEmptyWeeks = TimetableLayout.nonEmptyWeeks(
                snapshot: container.liveSnapshot,
                semester: sem
            )
        } else {
            pickerNonEmptyWeeks = []
        }
        activeSheet = .weekPicker
    }

    private var showsReturnToCurrentWeek: Bool {
        viewedSemester != nil && selectedWeek != actualCurrentWeek
            && actualCurrentWeek >= 1 && actualCurrentWeek <= totalWeeks
    }

    @ToolbarContentBuilder
    private var timetableToolbar: some ToolbarContent {
        if viewedSemester != nil {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    if !selectedWeekDateRangeText.isEmpty {
                        Section(selectedWeekDateRangeText) {
                            Button(action: openWeekPicker) {
                                Label("选择周次…", systemImage: "calendar")
                            }
                        }
                    } else {
                        Button(action: openWeekPicker) {
                            Label("选择周次…", systemImage: "calendar")
                        }
                    }
                    if showsReturnToCurrentWeek {
                        Button {
                            withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                                selectedWeekOverride = actualCurrentWeek
                            }
                        } label: {
                            Label("回到本周（第 \(actualCurrentWeek) 周）", systemImage: "arrow.uturn.backward")
                        }
                    }
                    if selectedWeek > 1 {
                        Button {
                            withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                                selectedWeekOverride = selectedWeek - 1
                            }
                        } label: {
                            Label("上一周（第 \(selectedWeek - 1) 周）", systemImage: "chevron.left")
                        }
                    }
                    if selectedWeek < totalWeeks {
                        Button {
                            withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                                selectedWeekOverride = selectedWeek + 1
                            }
                        } label: {
                            Label("下一周（第 \(selectedWeek + 1) 周）", systemImage: "chevron.right")
                        }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Text("第 \(selectedWeek) 周")
                                .font(GokeTypography.titleLarge.weight(.bold))
                                .foregroundStyle(theme.ink)
                                .monospacedDigit()
                            Image(systemName: "chevron.down")
                                .font(GokeTypography.labelSmall.weight(.semibold))
                                .foregroundStyle(theme.muted)
                        }
                        if !navigationSubtitleText.isEmpty {
                            Text(navigationSubtitleText)
                                .font(GokeTypography.caption)
                                .foregroundStyle(theme.muted)
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                    }
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .accessibilityLabel("第 \(selectedWeek) 周，\(navigationSubtitleText)")
            }
        }
        if showsReturnToCurrentWeek {
            ToolbarItem(placement: .topBarTrailing) {
                Button("回本周") {
                    withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                        selectedWeekOverride = actualCurrentWeek
                    }
                }
                .accessibilityLabel("回到本周")
            }
        }
        if !container.liveSnapshot.semesters.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    activeSheet = .timetableSwitcher
                } label: {
                    Label("切换课表", systemImage: "rectangle.stack")
                }
                .accessibilityLabel("切换课表")
            }
        }
        if viewedSemester != nil {
            GokeAddToolbarItem(label: "添加课程") {
                router.present(.courseEdit(semesterId: viewedSemester?.id))
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    activeSheet = .quickSettings
                } label: {
                    Label("课表设置", systemImage: "slider.horizontal.3")
                }
            }
        }
        if viewedSemester != nil || container.isHydrated {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if viewedSemester != nil {
                        Button {
                            activeSheet = .quickSettings
                        } label: {
                            Label("课表显示与设置", systemImage: "slider.horizontal.3")
                        }
                        Button {
                            router.push(.importFile())
                        } label: {
                            Label("导入课表文件", systemImage: "doc.badge.plus")
                        }
                        Button {
                            router.push(.shareImport())
                        } label: {
                            Label("通过分享链接/口令导入", systemImage: "link.badge.plus")
                        }
                        if isViewingPrimary {
                            Button {
                                activeSheet = .importShift
                            } label: {
                                Label("导入排班表", systemImage: "person.badge.clock")
                            }
                        }
                        Button {
                            activeSheet = .export
                        } label: {
                            Label("导出与分享课表", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button {
                        router.push(.timetableStyle)
                    } label: {
                        Label("课表样式", systemImage: "paintbrush")
                    }
                    Button {
                        router.push(.editTimetable(semesterId: viewedSemester?.id))
                    } label: {
                        Label("编辑课表与学期管理", systemImage: "pencil")
                    }
                } label: {
                    Label("更多", systemImage: "ellipsis")
                }
            }
        }
    }

    private func flushPendingSheetAction() {
        guard let action = pendingSheetAction else { return }
        pendingSheetAction = nil
        switch action {
        case .openTask(let taskId):
            router.present(.todoEdit(taskId: taskId))
        case .openPeriods(let semesterId):
            router.push(.periods(semesterId: semesterId))
        case .openEditTimetable:
            router.push(.editTimetable(semesterId: viewedSemester?.id))
        case .openCourseDraft(let handoff):
            activeSheet = .emptySlot(handoff)
        case .openQuickSlot(let draft):
            activeSheet = .quickSlot(draft)
        case .openCourseDetail(let courseId):
            router.push(.courseDetail(courseId: courseId))
        case .openTodoDraft(let draft):
            activeSheet = .todoDraft(draft)
        case .startReschedule(let course, let preferredSourceWeek, let initialRoom):
            beginReschedulePicking(
                course: course,
                preferredSourceWeek: preferredSourceWeek,
                initialRoom: initialRoom
            )
        }
    }

    // MARK: - Main Paged Timetable Body

    private func timetableBody(semester: Semester) -> some View {
        let currentWeek = actualCurrentWeek
        let liveVisible = isLiveTimetableVisible
        let liveShouldTick = shouldTickLiveTimetableClock
        let liveInterval = liveClockIntervalSeconds
        let currentToday = today

        return VStack(spacing: 0) {
            if !isViewingPrimary {
                viewingTimetableBanner(semester: semester)
            }

            if let boundary = semesterBoundaryStatusText {
                HStack(spacing: 6) {
                    Image(systemName: actualCurrentWeek < 1 ? "clock" : "checkmark.circle")
                        .font(.caption.weight(.semibold))
                    Text(boundary)
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                    Spacer(minLength: 0)
                }
                .foregroundStyle(theme.accent)
                .padding(.horizontal, GokeSpacing.md)
                .padding(.vertical, 6)
                .background(theme.accentContainer.opacity(0.45))
            }

            if let picking = reschedulePickingCourse {
                reschedulePickingBanner(course: picking)
                    .padding(.horizontal, GokeSpacing.md)
                    .padding(.bottom, GokeSpacing.xs)
                    .transition(simplifyMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            } else if let brush = quickShiftBrush {
                quickShiftBrushBanner(brush: brush)
                    .padding(.horizontal, GokeSpacing.md)
                    .padding(.bottom, GokeSpacing.xs)
                    .transition(simplifyMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }

            if let preview = effectiveShiftPreview {
                shiftPreviewBanner(session: preview, semester: semester)
                    .padding(.horizontal, GokeSpacing.md)
                    .padding(.vertical, GokeSpacing.xs)
                    .transition(simplifyMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }

            if let diff = effectiveSyncDiffPreview {
                let targets = diff.changedTargets(totalWeeks: totalWeeks)
                SyncDiffStatusStrip(
                    report: diff.report,
                    canJump: !targets.isEmpty,
                    onJumpNext: {
                        jumpToNextSyncDiff(in: diff, targets: targets)
                    },
                    onOpenDetail: {
                        activeSheet = .syncDiffDetail
                    },
                    onApply: {
                        applySyncDiffPreview(diff)
                    },
                    onDiscard: {
                        withAnimation(GokeMotion.dismiss(reduceMotion: simplifyMotion)) {
                            syncDiffPreview = nil
                            highlightedDiffTarget = nil
                        }
                    }
                )
                .padding(.horizontal, GokeSpacing.md)
                .padding(.vertical, GokeSpacing.xs)
                .transition(simplifyMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }

            if !hasSemesterCourses && !dismissedEmptyBanner && effectiveShiftPreview == nil
                && effectiveSyncDiffPreview == nil
            {
                emptyTimetableBanner
                    .transition(simplifyMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }

            let cancelledInSelectedWeek = CourseExpander.cancelledInWeek(
                semester: semester,
                courses: effectiveLiveSnapshot.courses,
                exceptions: effectiveLiveSnapshot.exceptions,
                week: selectedWeek
            )
            if !cancelledInSelectedWeek.isEmpty && reschedulePickingCourse == nil && quickShiftBrush == nil
                && effectiveShiftPreview == nil && effectiveSyncDiffPreview == nil
            {
                cancelledWeekStrip(count: cancelledInSelectedWeek.count)
                    .padding(.horizontal, GokeSpacing.md)
                    .padding(.vertical, GokeSpacing.xs)
                    .transition(simplifyMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }

            let activeCardStyle = settingsStore.settings.timetableCardStyle.normalized()
            let reloadToken = TimetablePagerReloadToken(
                base: cacheBaseKey,
                today: currentToday,
                actualCurrentWeek: currentWeek,
                isLiveCurrentWeekVisible: liveVisible,
                shouldTick: liveShouldTick,
                intervalSeconds: liveInterval,
                showWeekend: effectiveShowWeekend,
                showTeacher: settingsStore.settings.showTeacher,
                cardStyle: activeCardStyle,
                sessionTodoCounts: effectiveSessionTodoCounts,
                reschedulePickingCourseId: reschedulePickingCourse?.id,
                highlightedDiffTarget: isViewingPrimary ? highlightedDiffTarget : nil
            )
            GokeHorizontalPager(
                selection: selectedWeekBinding,
                bounds: 1...totalWeeks,
                preloadNeighbors: didRenderInitialFrame,
                isScrollEnabled: !isGridDragging,
                reloadToken: reloadToken
            ) { week in
                let layout = layoutForWeek(week, semester: semester)
                let cancelledGhost = cancelledGhostOccurrences(for: week, semester: semester, layout: layout)
                let otherWeek =
                    activeCardStyle.showOtherWeekCourses
                    ? otherWeekCourses(for: week, semester: semester, layout: layout, cancelledGhosts: cancelledGhost)
                    : []
                if week == currentWeek {
                    TimetableCurrentWeekHost(
                        isVisible: liveVisible,
                        shouldTick: liveShouldTick,
                        intervalSeconds: liveInterval,
                        layout: layout,
                        today: currentToday,
                        actualCurrentWeek: currentWeek,
                        showWeekend: effectiveShowWeekend,
                        showTeacher: settingsStore.settings.showTeacher,
                        cardStyle: activeCardStyle,
                        otherWeekCourses: otherWeek,
                        cancelledItems: cancelledGhost,
                        onTapCancelled: { item in
                            activeSheet = .cancelledGhost(item)
                        },
                        sessionTodoCounts: effectiveSessionTodoCounts,
                        reschedulePickingCourse: reschedulePickingCourse,
                        syncDiffPreview: effectiveSyncDiffPreview,
                        highlightedDiffTarget: isViewingPrimary ? highlightedDiffTarget : nil,
                        onDayChanged: { nextDay in
                            if today != nextDay {
                                today = nextDay
                            }
                        },
                        onPreviewCourse: { occ in
                            activeSheet = .previewCourse(occ)
                        },
                        onOpenEvent: { eventId in
                            router.present(.eventEdit(eventId: eventId))
                        },
                        onOpenTask: { taskId in
                            router.present(.todoEdit(taskId: taskId))
                        },
                        onTapEmptySlot: { dayOfWeek, period in
                            let maxPeriod = layout.periods.last?.index ?? 12
                            let ep = min(period + 1, maxPeriod)
                            let date = layout.columns.first(where: { $0.dayOfWeek == dayOfWeek })?.date ?? currentToday
                            if let brush = quickShiftBrush {
                                commitQuickShiftBrush(
                                    brush: brush, semester: semester, week: week, days: [dayOfWeek],
                                    startPeriod: period, endPeriod: ep)
                            } else {
                                activeSheet = .quickSlot(
                                    QuickSlotDraft(
                                        week: week,
                                        days: [dayOfWeek],
                                        dates: [date],
                                        startPeriod: period,
                                        endPeriod: ep,
                                        periods: layout.periods,
                                        fromDrag: false
                                    ))
                            }
                        },
                        onBoxSelectCreate: { days, dates, startPeriod, endPeriod in
                            if let brush = quickShiftBrush {
                                commitQuickShiftBrush(
                                    brush: brush, semester: semester, week: week, days: days, startPeriod: startPeriod,
                                    endPeriod: endPeriod)
                            } else {
                                activeSheet = .quickSlot(
                                    QuickSlotDraft(
                                        week: week,
                                        days: days,
                                        dates: dates,
                                        startPeriod: startPeriod,
                                        endPeriod: endPeriod,
                                        periods: layout.periods,
                                        fromDrag: true
                                    ))
                            }
                        },
                        onPickRescheduleSlot: { dayOfWeek, startPeriod, endPeriod in
                            guard let picking = reschedulePickingCourse else { return }
                            activeSheet = .rescheduleConfirm(
                                ReschedulePickDraft(
                                    course: picking,
                                    sourceWeek: rescheduleSourceWeek,
                                    initialRoom: rescheduleInitialRoom,
                                    targetWeek: week,
                                    targetDayOfWeek: dayOfWeek,
                                    targetStartPeriod: startPeriod,
                                    targetEndPeriod: endPeriod
                                ))
                        },
                        onUpdateTaskBlock: { task, newStart, newMinutes in
                            updateTaskBlock(task, newStart: newStart, newMinutes: newMinutes)
                        },
                        onMoveCourse: { occ, targetDow, targetStart, targetEnd in
                            let pending = CourseDragPending(
                                occurrence: occ,
                                targetWeek: week,
                                targetDayOfWeek: targetDow,
                                targetStartPeriod: targetStart,
                                targetEndPeriod: targetEnd
                            )
                            if occ.course.weeks.count <= 1 {
                                commitCourseDragAllWeeks(pending)
                            } else {
                                activeSheet = .courseDragConfirm(pending)
                            }
                        },
                        onGridDragActiveChanged: { isActive in
                            if isGridDragging != isActive {
                                isGridDragging = isActive
                            }
                        }
                    )
                } else {
                    TimetableWeekPageView(
                        layout: layout,
                        now: nil,
                        today: currentToday,
                        actualCurrentWeek: currentWeek,
                        showWeekend: effectiveShowWeekend,
                        showTeacher: settingsStore.settings.showTeacher,
                        cardStyle: activeCardStyle,
                        otherWeekCourses: otherWeek,
                        cancelledItems: cancelledGhost,
                        onTapCancelled: { item in
                            activeSheet = .cancelledGhost(item)
                        },
                        sessionTodoCounts: effectiveSessionTodoCounts,
                        reschedulePickingCourse: reschedulePickingCourse,
                        syncDiffPreview: effectiveSyncDiffPreview,
                        highlightedDiffTarget: isViewingPrimary ? highlightedDiffTarget : nil,
                        onPreviewCourse: { occ in
                            activeSheet = .previewCourse(occ)
                        },
                        onOpenEvent: { eventId in
                            router.present(.eventEdit(eventId: eventId))
                        },
                        onOpenTask: { taskId in
                            router.present(.todoEdit(taskId: taskId))
                        },
                        onTapEmptySlot: { dayOfWeek, period in
                            let maxPeriod = layout.periods.last?.index ?? 12
                            let ep = min(period + 1, maxPeriod)
                            let date = layout.columns.first(where: { $0.dayOfWeek == dayOfWeek })?.date ?? currentToday
                            if let brush = quickShiftBrush {
                                commitQuickShiftBrush(
                                    brush: brush, semester: semester, week: week, days: [dayOfWeek],
                                    startPeriod: period, endPeriod: ep)
                            } else {
                                activeSheet = .quickSlot(
                                    QuickSlotDraft(
                                        week: week,
                                        days: [dayOfWeek],
                                        dates: [date],
                                        startPeriod: period,
                                        endPeriod: ep,
                                        periods: layout.periods,
                                        fromDrag: false
                                    ))
                            }
                        },
                        onBoxSelectCreate: { days, dates, startPeriod, endPeriod in
                            if let brush = quickShiftBrush {
                                commitQuickShiftBrush(
                                    brush: brush, semester: semester, week: week, days: days, startPeriod: startPeriod,
                                    endPeriod: endPeriod)
                            } else {
                                activeSheet = .quickSlot(
                                    QuickSlotDraft(
                                        week: week,
                                        days: days,
                                        dates: dates,
                                        startPeriod: startPeriod,
                                        endPeriod: endPeriod,
                                        periods: layout.periods,
                                        fromDrag: true
                                    ))
                            }
                        },
                        onPickRescheduleSlot: { dayOfWeek, startPeriod, endPeriod in
                            guard let picking = reschedulePickingCourse else { return }
                            activeSheet = .rescheduleConfirm(
                                ReschedulePickDraft(
                                    course: picking,
                                    sourceWeek: rescheduleSourceWeek,
                                    initialRoom: rescheduleInitialRoom,
                                    targetWeek: week,
                                    targetDayOfWeek: dayOfWeek,
                                    targetStartPeriod: startPeriod,
                                    targetEndPeriod: endPeriod
                                ))
                        },
                        onUpdateTaskBlock: { task, newStart, newMinutes in
                            updateTaskBlock(task, newStart: newStart, newMinutes: newMinutes)
                        },
                        onMoveCourse: { occ, targetDow, targetStart, targetEnd in
                            let pending = CourseDragPending(
                                occurrence: occ,
                                targetWeek: week,
                                targetDayOfWeek: targetDow,
                                targetStartPeriod: targetStart,
                                targetEndPeriod: targetEnd
                            )
                            if occ.course.weeks.count <= 1 {
                                commitCourseDragAllWeeks(pending)
                            } else {
                                activeSheet = .courseDragConfirm(pending)
                            }
                        },
                        onGridDragActiveChanged: { isActive in
                            if isGridDragging != isActive {
                                isGridDragging = isActive
                            }
                        }
                    )
                }
            }
        }
    }

    private func viewingTimetableBanner(semester: Semester) -> some View {
        let dotColor = semester.accentColorIndex.map { theme.courseColor(index: $0).foreground } ?? theme.accent
        let tagText = semester.isReference ? "参考" : "归档"
        return HStack(spacing: GokeSpacing.xs) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)

            Text(tagText)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(semester.isReference ? theme.muted : theme.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule().fill(
                        semester.isReference
                            ? theme.outlineVariant.opacity(0.45)
                            : theme.accentContainer.opacity(0.85)
                    )
                )

            Text("正在查看：\(semester.name)")
                .font(.footnote.weight(.medium))
                .foregroundStyle(theme.ink)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            if primarySemester != nil {
                Button("返回主课表") {
                    withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                        viewedSemesterId = nil
                    }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(theme.accent)
                .buttonBorderShape(.capsule)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, GokeSpacing.md)
        .padding(.vertical, 6)
        .background(theme.surface)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(theme.outlineVariant.opacity(0.6))
                .frame(height: 0.5)
        }
    }

    private var emptyTimetableBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: GokeSpacing.sm) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("本学期还没有课程")
                        .font(GokeTypography.bodyMedium.weight(.semibold))
                        .foregroundStyle(theme.ink)
                    Text("点按空白格添加，或从教务 / 文件 (.xlsx、.wakeup_schedule、.ics) / 分享链接导入")
                        .font(.caption)
                        .foregroundStyle(theme.muted)
                }
                Spacer(minLength: 4)
                Button {
                    withAnimation(GokeMotion.dismiss(reduceMotion: simplifyMotion)) {
                        dismissedEmptyBanner = true
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.muted)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起空课表提示")
            }

            HStack(spacing: GokeSpacing.sm) {
                if !isViewingReference {
                    Button {
                        router.push(.jxfw)
                    } label: {
                        Label("登录教务", systemImage: "arrow.down.doc")
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                }

                Button {
                    router.push(.importFile(targetSemesterId: viewedSemester?.id))
                } label: {
                    Label("导入文件", systemImage: "doc.badge.plus")
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)

                Button {
                    router.push(.shareImport(targetSemesterId: viewedSemester?.id))
                } label: {
                    Label("分享导入", systemImage: "link.badge.plus")
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(
            RoundedRectangle(cornerRadius: GokeRadius.lg, style: .continuous)
                .fill(theme.surface)
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func reschedulePickingBanner(course: Course) -> some View {
        HStack(spacing: GokeSpacing.sm) {
            Image(systemName: "hand.tap")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(theme.accent)

            Text("点按或拖动格子，为「\(course.name)」选新时段")
                .font(.footnote.weight(.medium))
                .foregroundStyle(theme.ink)
                .lineLimit(2)

            Spacer(minLength: GokeSpacing.xs)

            Button("取消") {
                withAnimation(GokeMotion.dismiss(reduceMotion: simplifyMotion)) {
                    reschedulePickingCourse = nil
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        }
        .padding(.horizontal, GokeSpacing.md)
        .padding(.vertical, GokeSpacing.xs)
        .gokeGlassCard(cornerRadius: GokeRadius.lg, tint: theme.accent)
    }

    private func quickShiftBrushBanner(brush: QuickShiftBrush) -> some View {
        HStack(spacing: GokeSpacing.sm) {
            Image(systemName: "paintbrush")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(theme.accent)

            Text("连续排班「\(brush.title)」· 拖动空白格松手即添加")
                .font(.footnote.weight(.medium))
                .foregroundStyle(theme.ink)
                .lineLimit(2)

            Spacer(minLength: GokeSpacing.xs)

            Button("完成") {
                withAnimation(GokeMotion.dismiss(reduceMotion: simplifyMotion)) {
                    quickShiftBrush = nil
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        }
        .padding(.horizontal, GokeSpacing.md)
        .padding(.vertical, GokeSpacing.xs)
        .gokeGlassCard(cornerRadius: GokeRadius.lg, tint: theme.accent)
    }

    private func shiftPreviewBanner(session: ShiftPreviewSession, semester: Semester) -> some View {
        VStack(alignment: .leading, spacing: GokeSpacing.xs) {
            HStack(spacing: GokeSpacing.xs) {
                Image(systemName: "person.badge.clock")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.accent)
                Text("排班预览 · \(session.courseTitle)（共 \(session.plan.shiftCount) 班）")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("放弃") {
                    withAnimation(GokeMotion.dismiss(reduceMotion: simplifyMotion)) {
                        shiftPreview = nil
                    }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.mini)

                Button("应用") {
                    applyShiftPreview(session)
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accent)
                .buttonBorderShape(.capsule)
                .controlSize(.mini)
                .disabled(session.plan.changeSet.isEmpty)
            }

            if session.schedule.people.count > 1 {
                GokeInlineFilterStrip(
                    items: session.schedule.people.map { person in
                        let count = session.schedule.shiftCounts[person] ?? 0
                        return GokeInlineFilterItem(id: person, title: "\(person) (\(count))")
                    },
                    selectedID: session.selectedPerson,
                    font: .caption
                ) { person in
                    switchShiftPreviewPerson(person, in: session, semester: semester)
                }
            }

            if !session.conflicts.isEmpty {
                let idx = session.conflictCursor % session.conflicts.count
                let current = session.conflicts[idx]
                Button {
                    withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                        selectedWeekOverride = max(1, min(totalWeeks, current.week))
                        shiftPreview?.conflictCursor = (idx + 1) % session.conflicts.count
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(theme.secondary)
                        Text("发现 \(session.conflicts.count) 处冲突：第 \(current.week) 周与「\(current.existingName)」重叠（点按跳转）")
                            .font(.caption)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: GokeRadius.sm, style: .continuous)
                            .fill(theme.secondaryContainer)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, GokeSpacing.md)
        .padding(.vertical, GokeSpacing.sm)
        .gokeGlassCard(cornerRadius: GokeRadius.lg, tint: theme.accent)
    }

    private func switchShiftPreviewPerson(
        _ person: String,
        in session: ShiftPreviewSession,
        semester: Semester
    ) {
        guard person != session.selectedPerson else { return }
        let updated = ShiftImportSheet.buildSession(
            schedule: session.schedule,
            fileName: session.fileName,
            courseTitle: session.courseTitle,
            person: person,
            snapshot: container.liveSnapshot,
            semester: semester
        )
        withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
            shiftPreview = updated
            if let firstConflict = updated.conflicts.first {
                selectedWeekOverride = max(1, min(totalWeeks, firstConflict.week))
            }
        }
    }

    private func applyShiftPreview(_ session: ShiftPreviewSession) {
        settingsStore.update { $0.shiftPersonName = session.selectedPerson }
        let cs = session.plan.changeSet
        let count = session.plan.shiftCount
        withAnimation(GokeMotion.dismiss(reduceMotion: simplifyMotion)) {
            shiftPreview = nil
        }
        Task {
            await actions.commit(cs, label: "已导入 \(count) 次排班")
        }
    }

    private func refreshShiftJobNameIfNeeded(semester: Semester, fallbackTitle: String) {
        guard container.workStudyClient.isSupported else { return }
        let cached = WorkStudyPreferencesCache.cachedJobName(defaults: container.appGroup.userDefaults)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cached.isEmpty else { return }

        let monthStr = YearMonth.current().description
        let jobId = settingsStore.settings.workStudyJobId
        Task {
            let user = (((try? await container.keychain.get(.jxfwAccount)) ?? nil) ?? "").trimmingCharacters(
                in: .whitespacesAndNewlines)
            let pass = ((try? await container.keychain.get(.jxfwPassword)) ?? nil) ?? ""
            guard !user.isEmpty, !pass.isEmpty else { return }
            do {
                try await container.workStudyClient.login(username: user, password: pass)
                let res = try await container.workStudyClient.fetchTimesheet(month: monthStr, jobApplicationId: jobId)
                let resolved = res.jobName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !resolved.isEmpty else { return }
                WorkStudyPreferencesCache.saveJobName(resolved, defaults: container.appGroup.userDefaults)
                guard resolved != fallbackTitle else { return }
                if let current = shiftPreview {
                    let rebuilt = ShiftImportSheet.buildSession(
                        schedule: current.schedule,
                        fileName: current.fileName,
                        courseTitle: resolved,
                        person: current.selectedPerson,
                        snapshot: container.liveSnapshot,
                        semester: semester
                    )
                    withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                        shiftPreview = rebuilt
                    }
                } else {
                    let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                    let toRename = container.liveSnapshot.live().courses.filter { c in
                        c.semesterId == semester.id && c.isShift
                            && (c.name == fallbackTitle || c.name == WorkStudyLogic.defaultCourseTitle)
                    }
                    if !toRename.isEmpty {
                        let changes: [Change] = toRename.map { c in
                            var updated = c
                            updated.name = resolved
                            updated.updatedAt = nowMs
                            return .modify(before: .course(c), after: .course(updated))
                        }
                        let cs = ChangeSet(
                            id: UUID().uuidString.lowercased(),
                            description: resolved,
                            source: .IMPORT,
                            createdAt: nowMs,
                            changes: changes
                        )
                        await actions.commit(cs, record: false, undoable: false, showToast: false)
                    }
                }
            } catch {
                // Silent background refresh; fallback title remains usable.
            }
        }
    }

    private func bootstrapErrorView(message: String) -> some View {
        ContentUnavailableView {
            Label("本地数据加载失败", systemImage: "externaldrive.badge.exclamationmark")
        } description: {
            Text(message)
        } actions: {
            Button(container.isBootstrapping ? "重试中..." : "重试") {
                Task { await container.retryBootstrap() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(container.isBootstrapping)

            Button("数据与备份") {
                router.push(.dataManagement)
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptySemesterView: some View {
        ContentUnavailableView {
            Label("还没有课表", systemImage: "calendar.day.timeline.left")
        } description: {
            Text("可登录教务导入、手动新建学期，或从 .xlsx、.wakeup_schedule、.ics 文件及课表分享链接导入")
        } actions: {
            Button("登录教务") { router.push(.jxfw) }
                .buttonStyle(.borderedProminent)
            Button("新建学期") { activeSheet = .createSemester }
                .buttonStyle(.bordered)
            Button("导入文件") { router.push(.importFile()) }
                .buttonStyle(.bordered)
            Button("分享链接导入") { router.push(.shareImport()) }
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Calm Mint Paper grid shell rendered ONLY on a first-ever cold launch before SQLite hydration finishes,
    /// avoiding a jarring `"还没有课表"` flash while maintaining identical visual geometry.
    private var hydratingGridShell: some View {
        let days = showWeekend ? ["一", "二", "三", "四", "五", "六", "日"] : ["一", "二", "三", "四", "五"]
        let periods = GdutPeriods.default
        let boundaries = Set(TimetableLayout.groupBoundaries(periodCount: periods.count))
        let rowHeight: CGFloat = 60
        let groupGap: CGFloat = CGFloat(TimetableLayout.defaultGroupGap)

        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                Color.clear
                    .frame(width: 36, height: 46)
                ForEach(days, id: \.self) { label in
                    Text(label)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.muted.opacity(0.65))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .background { theme.paper }

            ScrollView(.vertical, showsIndicators: false) {
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        ForEach(periods) { period in
                            VStack(spacing: 1) {
                                Text("\(period.index)")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(theme.muted.opacity(0.55))
                                    .monospacedDigit()
                                Text(period.start.description)
                                    .font(.system(size: 9))
                                    .foregroundStyle(theme.muted.opacity(0.4))
                                    .monospacedDigit()
                                Text(period.end.description)
                                    .font(.system(size: 9))
                                    .foregroundStyle(theme.muted.opacity(0.3))
                                    .monospacedDigit()
                            }
                            .padding(.top, 5)
                            .frame(width: 36, height: rowHeight, alignment: .top)

                            if boundaries.contains(period.index) {
                                Color.clear
                                    .frame(width: 36, height: groupGap)
                            }
                        }
                    }

                    VStack(spacing: 0) {
                        ForEach(periods) { period in
                            Color.clear
                                .frame(maxWidth: .infinity)
                                .frame(height: rowHeight)
                            if boundaries.contains(period.index) {
                                Rectangle()
                                    .fill(theme.outlineVariant.opacity(0.45))
                                    .frame(height: 1)
                                    .frame(maxWidth: .infinity, minHeight: groupGap, maxHeight: groupGap)
                            }
                        }
                    }
                }
            }
            .scrollDisabled(true)
            .background { theme.paper }
        }
        .accessibilityHidden(true)
    }

    // MARK: - Layout Cache (120Hz Paging)

    private func layoutForWeek(_ week: Int, semester: Semester) -> TimetableWeekLayout {
        weekCache.layout(
            for: week,
            semester: semester,
            key: cacheBaseKey,
            liveSnapshot: effectiveLiveSnapshot
        )
    }

    private func cancelledWeekStrip(count: Int) -> some View {
        HStack(spacing: GokeSpacing.sm) {
            Image(systemName: "calendar.badge.minus")
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.muted)
            Text("本周已停课 \(count) 节")
                .font(GokeTypography.labelMedium.weight(.medium))
                .foregroundStyle(theme.ink)
                .monospacedDigit()
                .lineLimit(1)
            Spacer(minLength: 0)
            Button("查看恢复") {
                activeSheet = .cancelledWeek(week: selectedWeek)
            }
            .font(GokeTypography.labelMedium.weight(.semibold))
            .tint(theme.accent)
        }
        .padding(.horizontal, GokeSpacing.md)
        .padding(.vertical, 8)
        .background(theme.surfaceHigh, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            activeSheet = .cancelledWeek(week: selectedWeek)
        }
    }

    private func cancelledOccurrences(in week: Int) -> [CancelledCourseOccurrence] {
        guard let semester = viewedSemester else { return [] }
        return CourseExpander.cancelledInWeek(
            semester: semester,
            courses: effectiveLiveSnapshot.courses,
            exceptions: effectiveLiveSnapshot.exceptions,
            week: week
        )
    }

    private func cancelledGhostOccurrences(
        for week: Int,
        semester: Semester,
        layout: TimetableWeekLayout
    ) -> [CancelledCourseOccurrence] {
        let all = CourseExpander.cancelledInWeek(
            semester: semester,
            courses: effectiveLiveSnapshot.courses,
            exceptions: effectiveLiveSnapshot.exceptions,
            week: week
        )
        guard !all.isEmpty else { return [] }
        let slotsByDow: [Int: [TimetableSlotFrame]] = Dictionary(
            uniqueKeysWithValues: layout.columns.map { ($0.dayOfWeek, $0.slots) }
        )
        return all.filter { item in
            let daySlots = slotsByDow[item.course.dayOfWeek] ?? []
            return !daySlots.contains { slot in
                slot.startPeriod <= item.endPeriod && slot.endPeriod >= item.startPeriod
            }
        }
    }

    private func restoreCancelledOccurrence(_ item: CancelledCourseOccurrence) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let cs = ChangeSet(
            description: "恢复第 \(item.week) 周「\(item.course.name)」上课",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.remove(before: .courseException(item.exception))]
        )
        Task {
            _ = await actions.commit(cs, label: "已恢复「\(item.course.name)」上课")
        }
    }

    private func otherWeekCourses(
        for week: Int,
        semester: Semester,
        layout: TimetableWeekLayout,
        cancelledGhosts: [CancelledCourseOccurrence]
    ) -> [Course] {
        let slotsByDow: [Int: [TimetableSlotFrame]] = Dictionary(
            uniqueKeysWithValues: layout.columns.map { ($0.dayOfWeek, $0.slots) }
        )
        return effectiveLiveSnapshot.courses.filter { course in
            guard course.deletedAt == nil,
                course.semesterId == semester.id,
                !course.weeks.contains(week)
            else { return false }
            let daySlots = slotsByDow[course.dayOfWeek] ?? []
            let overlapsActive = daySlots.contains { slot in
                slot.startPeriod <= course.endPeriod && slot.endPeriod >= course.startPeriod
            }
            if overlapsActive { return false }
            return !cancelledGhosts.contains { cancelled in
                cancelled.course.dayOfWeek == course.dayOfWeek
                    && cancelled.startPeriod <= course.endPeriod
                    && cancelled.endPeriod >= course.startPeriod
            }
        }
    }

    private func rebuildVisibleWeekLayouts() async {
        guard didRenderInitialFrame else { return }
        guard let sem = viewedSemester else {
            weekCache.invalidate()
            return
        }
        let key = cacheBaseKey
        let targetWeek = selectedWeek
        let maxWeeks = totalWeeks
        let missing = weekCache.missingWeeks(
            around: targetWeek,
            totalWeeks: maxWeeks,
            semesterId: sem.id,
            key: key
        )
        guard !missing.isEmpty else { return }

        let live = effectiveLiveSnapshot
        let built = await Task.detached(priority: .utility) {
            var results: [Int: TimetableWeekLayout] = [:]
            results.reserveCapacity(missing.count)
            for w in missing {
                if Task.isCancelled { return results }
                if let layout = TimetableLayout.buildWeek(
                    snapshot: live,
                    semester: sem,
                    week: w,
                    defaultBlockMinutes: key.defaultBlockMinutes,
                    includeTimedEvents: key.includeTimedEvents
                ) {
                    results[w] = layout
                }
            }
            return results
        }.value

        guard !Task.isCancelled, cacheBaseKey == key else { return }
        weekCache.merge(built, for: key, around: targetWeek)
    }

    private func rebuildSessionTodoCounts() async {
        guard didRenderInitialFrame else { return }
        guard let sem = viewedSemester, !sem.isReference else {
            if !sessionTodoCounts.isEmpty {
                sessionTodoCounts = [:]
            }
            return
        }
        let live = container.liveSnapshot
        if !live.tasks.contains(where: { $0.courseId != nil && !$0.done }) {
            if !sessionTodoCounts.isEmpty {
                sessionTodoCounts = [:]
            }
            return
        }
        let computed = await Task.detached(priority: .utility) {
            TaskLogic.occurrenceCounts(
                live.tasks,
                semester: sem,
                courses: live.courses,
                exceptions: live.exceptions,
                now: LocalDateTime.now()
            )
        }.value
        guard !Task.isCancelled else { return }
        if sessionTodoCounts != computed {
            sessionTodoCounts = computed
        }
    }

    private func consumeRequestedWeekIfNeeded() {
        if let requested = router.requestedTimetableWeek {
            router.requestedTimetableWeek = nil
            let clamped = min(max(1, requested), totalWeeks)
            selectedWeekOverride = clamped
        }
    }

    private func consumePendingRescheduleIfNeeded() {
        guard let courseId = router.consumePendingRescheduleCourseId(),
            let course = container.liveSnapshot.courses.first(where: { $0.id == courseId })
        else { return }
        beginReschedulePicking(course: course, preferredSourceWeek: nil, initialRoom: course.room)
    }

    private func beginReschedulePicking(course: Course, preferredSourceWeek: Int?, initialRoom: String) {
        let resolvedSourceWeek: Int
        if let preferred = preferredSourceWeek {
            resolvedSourceWeek = preferred
        } else if course.weeks.contains(selectedWeek) {
            resolvedSourceWeek = selectedWeek
        } else if course.weeks.contains(actualCurrentWeek) {
            resolvedSourceWeek = actualCurrentWeek
        } else {
            resolvedSourceWeek = course.weeks.sorted().first ?? selectedWeek
        }
        rescheduleSourceWeek = resolvedSourceWeek
        rescheduleInitialRoom = initialRoom
        withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
            reschedulePickingCourse = course
        }
    }

    // MARK: - Course & Task Mutations via ActionDispatcher

    private func commitQuickShiftBrush(
        brush: QuickShiftBrush,
        semester: Semester,
        week: Int,
        days: [Int],
        startPeriod: Int,
        endPeriod: Int
    ) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let maxP = max(1, semester.periods.count)
        let sp = min(max(1, startPeriod), maxP)
        let ep = min(max(sp, endPeriod), maxP)
        let weeks = brush.weekScope.resolveWeeks(currentWeek: week, totalWeeks: semester.totalWeeks)
        let changes: [Change] = days.map { dow in
            let course = Course(
                id: UUID().uuidString.lowercased(),
                semesterId: semester.id,
                name: brush.title,
                room: brush.room,
                dayOfWeek: min(max(1, dow), 7),
                startPeriod: sp,
                endPeriod: ep,
                weeks: weeks,
                colorIndex: brush.colorIndex,
                source: .MANUAL,
                updatedAt: nowMillis,
                kind: .SHIFT,
                userModified: true
            )
            return .add(after: .course(course))
        }
        let label =
            changes.count > 1
            ? "已添加 \(changes.count) 条「\(brush.title)」"
            : "已添加「\(brush.title)」"
        let cs = ChangeSet(
            description: label,
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            _ = await actions.commit(cs, label: label)
        }
    }

    private func commitCourseDragThisWeek(_ pending: CourseDragPending) {
        let occ = pending.occurrence
        let c = occ.course
        let origW = occ.originalWeek
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let existingEx = container.liveSnapshot.exceptions.first {
            $0.courseId == c.id && $0.week == origW
        }
        let sameAsOriginal =
            pending.targetWeek == origW
            && pending.targetDayOfWeek == c.dayOfWeek
            && pending.targetStartPeriod == c.startPeriod
            && pending.targetEndPeriod == c.endPeriod
            && occ.room == c.room
        if sameAsOriginal {
            if let existingEx {
                let cs = ChangeSet(
                    description: "恢复第 \(origW) 周「\(c.name)」原安排",
                    source: .MANUAL,
                    createdAt: nowMillis,
                    changes: [.remove(before: .courseException(existingEx))]
                )
                Task { _ = await actions.commit(cs, label: "已恢复原安排") }
            }
            return
        }
        let ex = CourseException(
            id: existingEx?.id ?? UUID().uuidString.lowercased(),
            courseId: c.id,
            week: origW,
            type: .RESCHEDULE,
            newWeek: pending.targetWeek,
            newDayOfWeek: pending.targetDayOfWeek,
            newStartPeriod: pending.targetStartPeriod,
            newEndPeriod: pending.targetEndPeriod,
            newRoom: occ.room == c.room ? nil : occ.room,
            updatedAt: nowMillis
        )
        let change: Change =
            if let existingEx {
                .modify(before: .courseException(existingEx), after: .courseException(ex))
            } else {
                .add(after: .courseException(ex))
            }
        let cs = ChangeSet(
            description: "调课「\(c.name)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [change]
        )
        Task {
            _ = await actions.commit(cs, label: "已调整本周「\(c.name)」")
        }
    }

    private func commitCourseDragAllWeeks(_ pending: CourseDragPending) {
        let occ = pending.occurrence
        let c = occ.course
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var updated = c
        updated.dayOfWeek = pending.targetDayOfWeek
        updated.startPeriod = pending.targetStartPeriod
        updated.endPeriod = pending.targetEndPeriod
        if c.weeks.count == 1 && pending.targetWeek != occ.originalWeek {
            updated.weeks = [pending.targetWeek]
        }
        updated.startTime = nil
        updated.endTime = nil
        updated.userModified = true
        updated.updatedAt = nowMillis
        var changes: [Change] = [.modify(before: .course(c), after: .course(updated))]
        if let oldEx = container.liveSnapshot.exceptions.first(where: {
            $0.courseId == c.id && $0.week == occ.originalWeek
        }) {
            changes.append(.remove(before: .courseException(oldEx)))
        }
        let cs = ChangeSet(
            description: "调整「\(c.name)」时间",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            _ = await actions.commit(cs, label: "已调整「\(c.name)」")
        }
    }

    private func cancelSingleWeek(_ occ: CourseOccurrence) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let existingEx = container.liveSnapshot.exceptions.first {
            $0.courseId == occ.course.id && $0.week == occ.originalWeek
        }
        let ex = CourseException(
            id: existingEx?.id ?? UUID().uuidString.lowercased(),
            courseId: occ.course.id,
            week: occ.originalWeek,
            type: .CANCEL,
            updatedAt: nowMillis
        )
        let change: Change =
            if let existingEx {
                .modify(before: .courseException(existingEx), after: .courseException(ex))
            } else {
                .add(after: .courseException(ex))
            }
        let cs = ChangeSet(
            description: "第 \(occ.originalWeek) 周停课「\(occ.course.name)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [change]
        )
        Task {
            _ = await actions.commit(cs, label: "已停课第 \(occ.originalWeek) 周「\(occ.course.name)」")
        }
    }

    private func restoreOriginalOccurrence(_ occ: CourseOccurrence) {
        guard
            let existingEx = container.liveSnapshot.exceptions.first(where: {
                $0.courseId == occ.course.id && $0.week == occ.originalWeek
            })
        else {
            actions.showToast(message: "未找到调课记录")
            return
        }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let cs = ChangeSet(
            description: "恢复第 \(occ.originalWeek) 周「\(occ.course.name)」原安排",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.remove(before: .courseException(existingEx))]
        )
        Task {
            let ok = await actions.commit(cs, label: "已恢复第 \(occ.originalWeek) 周原安排")
            if ok {
                withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                    selectedWeekOverride = min(max(1, occ.originalWeek), totalWeeks)
                }
            }
        }
    }

    private func updateTaskBlock(_ task: GokeTask, newStart: LocalDateTime, newMinutes: Int) {
        let maxDuration = max(180, task.blockMinutes ?? 180)
        let clampedMinutes = max(15, min(maxDuration, newMinutes))
        let endDt = newStart.addingMinutes(clampedMinutes)
        guard
            task.blockStart != newStart || task.blockMinutes != clampedMinutes || task.due != endDt || !task.dueHasTime
        else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var updated = task
        updated.blockStart = newStart
        updated.blockMinutes = clampedMinutes
        updated.due = endDt
        updated.dueHasTime = true
        updated.updatedAt = nowMillis
        let endTime = endDt.time.description
        let cs = ChangeSet(
            description: "调整「\(task.title)」至 \(newStart.time.description)–\(endTime)",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.modify(before: .task(task), after: .task(updated))]
        )
        Task {
            _ = await actions.commit(
                cs,
                label: "已调整「\(task.title)」至 \(newStart.time.description)–\(endTime)"
            )
        }
    }

    private func stageSyncDiffPreview(_ session: TimetableSyncDiffSession) {
        let targets = session.changedTargets(totalWeeks: totalWeeks)
        withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
            viewedSemesterId = nil
            syncDiffPreview = session
            if let first = targets.first {
                selectedWeekOverride = min(max(1, first.week), totalWeeks)
                highlightedDiffTarget = first
            } else if let firstWeek = session.report.affectedWeeks.first {
                selectedWeekOverride = min(max(1, firstWeek), totalWeeks)
                highlightedDiffTarget = nil
            }
        }
    }

    private func jumpToNextSyncDiff(
        in session: TimetableSyncDiffSession,
        targets: [TimetableDiffHighlightTarget]
    ) {
        guard !targets.isEmpty else { return }
        let idx = session.jumpCursor % targets.count
        let target = targets[idx]
        withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
            selectedWeekOverride = min(max(1, target.week), totalWeeks)
            highlightedDiffTarget = target
            syncDiffPreview?.jumpCursor = (idx + 1) % targets.count
        }
    }

    private func applySyncDiffPreview(_ session: TimetableSyncDiffSession) {
        let cs = session.changeSet
        let label = "已应用\(session.label)（\(session.report.notificationSummary)）"
        withAnimation(GokeMotion.dismiss(reduceMotion: simplifyMotion)) {
            syncDiffPreview = nil
            highlightedDiffTarget = nil
        }
        Task {
            _ = await actions.commit(cs, label: label)
        }
    }
}

// MARK: - Scoped Current-Week Live Clock Host

/// Scopes the 30s/60s live `now` tick exclusively to the active current week page so
/// `TimetableView.body` and the other 19 weeks never rebuild on timer ticks, and pauses
/// completely whenever the tab is inactive, backgrounded, or cosmetic timers are paused.
private struct TimetableCurrentWeekHost: View {
    let isVisible: Bool
    let shouldTick: Bool
    let intervalSeconds: Int
    let layout: TimetableWeekLayout
    let today: LocalDate
    let actualCurrentWeek: Int
    let showWeekend: Bool
    let showTeacher: Bool
    let cardStyle: TimetableCardStyle
    let otherWeekCourses: [Course]
    let cancelledItems: [CancelledCourseOccurrence]
    let onTapCancelled: (CancelledCourseOccurrence) -> Void
    let sessionTodoCounts: [CourseOccurrenceKey: Int]
    let reschedulePickingCourse: Course?
    let syncDiffPreview: TimetableSyncDiffSession?
    let highlightedDiffTarget: TimetableDiffHighlightTarget?
    let onDayChanged: (LocalDate) -> Void
    let onPreviewCourse: (CourseOccurrence) -> Void
    let onOpenEvent: (String) -> Void
    let onOpenTask: (String) -> Void
    let onTapEmptySlot: (Int, Int) -> Void
    let onBoxSelectCreate: ([Int], [LocalDate], Int, Int) -> Void
    let onPickRescheduleSlot: (Int, Int, Int) -> Void
    let onUpdateTaskBlock: (GokeTask, LocalDateTime, Int) -> Void
    let onMoveCourse: (CourseOccurrence, Int, Int, Int) -> Void
    let onGridDragActiveChanged: (Bool) -> Void

    @State private var currentNow: LocalDateTime = Self.minuteQuantizedNow()

    private static func minuteQuantizedNow() -> LocalDateTime {
        let raw = LocalDateTime.now()
        return LocalDateTime(
            date: raw.date,
            time: LocalTime(hour: raw.time.hour, minute: raw.time.minute, second: 0)
        )
    }

    private var clockKey: TimetableLiveClockKey {
        TimetableLiveClockKey(
            isVisible: isVisible,
            shouldTick: shouldTick,
            intervalSeconds: intervalSeconds
        )
    }

    var body: some View {
        TimetableWeekPageView(
            layout: layout,
            now: currentNow,
            today: currentNow.date,
            actualCurrentWeek: actualCurrentWeek,
            showWeekend: showWeekend,
            showTeacher: showTeacher,
            cardStyle: cardStyle,
            otherWeekCourses: otherWeekCourses,
            cancelledItems: cancelledItems,
            onTapCancelled: onTapCancelled,
            sessionTodoCounts: sessionTodoCounts,
            reschedulePickingCourse: reschedulePickingCourse,
            syncDiffPreview: syncDiffPreview,
            highlightedDiffTarget: highlightedDiffTarget,
            onPreviewCourse: onPreviewCourse,
            onOpenEvent: onOpenEvent,
            onOpenTask: onOpenTask,
            onTapEmptySlot: onTapEmptySlot,
            onBoxSelectCreate: onBoxSelectCreate,
            onPickRescheduleSlot: onPickRescheduleSlot,
            onUpdateTaskBlock: onUpdateTaskBlock,
            onMoveCourse: onMoveCourse,
            onGridDragActiveChanged: onGridDragActiveChanged
        )
        .task(id: clockKey) {
            guard clockKey.isVisible else { return }
            let freshNow = Self.minuteQuantizedNow()
            if freshNow != currentNow {
                currentNow = freshNow
            }
            if freshNow.date != today {
                onDayChanged(freshNow.date)
            }
            guard clockKey.shouldTick else { return }
            let step = Double(max(60, clockKey.intervalSeconds))
            while !Task.isCancelled {
                let nowEpoch = Date().timeIntervalSince1970
                let delay = max(1.0, step - nowEpoch.truncatingRemainder(dividingBy: step) + 0.1)
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { break }
                let ticked = Self.minuteQuantizedNow()
                if ticked != currentNow {
                    currentNow = ticked
                }
                if ticked.date != today {
                    onDayChanged(ticked.date)
                }
            }
        }
    }
}

// MARK: - Single Week Grid Page (120Hz Clean Paper Grid)

private struct TimetableWeekPageView: View {
    let layout: TimetableWeekLayout
    let now: LocalDateTime?
    let today: LocalDate
    let actualCurrentWeek: Int
    let showWeekend: Bool
    let showTeacher: Bool
    let cardStyle: TimetableCardStyle
    let otherWeekCourses: [Course]
    let cancelledItems: [CancelledCourseOccurrence]
    let onTapCancelled: (CancelledCourseOccurrence) -> Void
    let sessionTodoCounts: [CourseOccurrenceKey: Int]
    let reschedulePickingCourse: Course?
    let syncDiffPreview: TimetableSyncDiffSession?
    let highlightedDiffTarget: TimetableDiffHighlightTarget?
    let onPreviewCourse: (CourseOccurrence) -> Void
    let onOpenEvent: (String) -> Void
    let onOpenTask: (String) -> Void
    let onTapEmptySlot: (Int, Int) -> Void
    let onBoxSelectCreate: ([Int], [LocalDate], Int, Int) -> Void
    let onPickRescheduleSlot: (Int, Int, Int) -> Void
    let onUpdateTaskBlock: (GokeTask, LocalDateTime, Int) -> Void
    let onMoveCourse: (CourseOccurrence, Int, Int, Int) -> Void
    let onGridDragActiveChanged: (Bool) -> Void

    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    @ScaledMetric(relativeTo: .body) private var scaledBaseRow: CGFloat = 60
    @State private var isBoxSelectArmed: Bool = false
    @GestureState private var isTaskDragArmed: Bool = false
    // swiftlint:disable:next implicit_optional_initialization
    @GestureState private var activeTaskDrag: DraggingTaskBlockState? = nil
    @GestureState private var isCourseDragArmed: Bool = false
    // swiftlint:disable:next implicit_optional_initialization
    @GestureState private var activeCourseDrag: DraggingCourseBlockState? = nil
    @State private var activeBoxSelect: BoxSelectState?
    @State private var stackedClusterSlots: [TimetableSlotFrame]?
    @State private var pendingClusterAction: (() -> Void)?
    @State private var suppressNextTaskTapId: String?
    @State private var suppressNextCourseTapId: String?

    private var isBoxSelectSessionActive: Bool {
        isBoxSelectArmed || activeBoxSelect != nil
    }

    private var isTaskDragSessionActive: Bool {
        isTaskDragArmed || activeTaskDrag != nil
    }

    private var isCourseDragSessionActive: Bool {
        isCourseDragArmed || activeCourseDrag != nil
    }

    private var isAnyGridDragActive: Bool {
        isBoxSelectSessionActive || isTaskDragSessionActive || isCourseDragSessionActive
    }

    private let railWidth: CGFloat = 36
    private let groupGap: CGFloat = CGFloat(TimetableLayout.defaultGroupGap)
    private let minLaneWidth: CGFloat = 30
    private let weekdayLabels = ["一", "二", "三", "四", "五", "六", "日"]

    private var blockCornerRadius: CGFloat {
        CGFloat(cardStyle.cornerRadius)
    }

    private var cardOuterInset: CGFloat {
        CGFloat(cardStyle.outerInset)
    }

    private var cardVerticalInset: CGFloat {
        CGFloat(cardStyle.verticalInset)
    }

    private var cardFontScale: CGFloat {
        CGFloat(cardStyle.fontScale)
    }

    /// Respects user's configured `cardStyle.rowHeight` (48–88pt) while gently scaling with Dynamic Type.
    private var rowHeight: CGFloat {
        let base = CGFloat(cardStyle.rowHeight)
        let dynamicScale = min(max(1.0, scaledBaseRow / 60.0), 1.35)
        let scaled = base * dynamicScale
        return min(
            max(CGFloat(TimetableCardStyle.minRowHeight), scaled), CGFloat(TimetableCardStyle.maxRowHeight) * 1.2)
    }

    private func effectiveBlockCornerRadius(width: CGFloat, height: CGFloat) -> CGFloat {
        CGFloat(cardStyle.effectiveCornerRadius(blockHeight: Double(height), blockWidth: Double(width)))
    }

    private var activeSnapKey: DragSnapKey? {
        if let box = activeBoxSelect {
            return DragSnapKey(
                dayOfWeek: box.endDayIndex,
                startPeriod: min(box.startPeriod, box.endPeriod),
                endPeriod: max(box.startPeriod, box.endPeriod)
            )
        }
        if let taskDrag = activeTaskDrag {
            return DragSnapKey(
                dayOfWeek: taskDrag.previewStart.date.dayOfWeek,
                startPeriod: taskDrag.previewStart.time.totalMinutes,
                endPeriod: taskDrag.previewMinutes
            )
        }
        if let courseDrag = activeCourseDrag {
            return DragSnapKey(
                dayOfWeek: courseDrag.targetDayOfWeek,
                startPeriod: courseDrag.targetStartPeriod,
                endPeriod: courseDrag.targetEndPeriod
            )
        }
        return nil
    }

    private var visibleColumns: [TimetableColumn] {
        showWeekend ? layout.columns : layout.columns.filter { $0.dayOfWeek <= 5 }
    }

    private var periodCount: Int {
        max(1, layout.periods.count)
    }

    private var totalGridHeight: CGFloat {
        CGFloat(
            TimetableLayout.totalGridHeight(
                periodCount: periodCount,
                rowHeight: Double(rowHeight),
                groupGap: Double(groupGap)
            )
        )
    }

    private var nowTimeY: CGFloat? {
        guard layout.week == actualCurrentWeek, let now else { return nil }
        guard
            let y = TimetableLayout.calcNowY(
                periods: layout.periods,
                time: now.time,
                rowHeight: Double(rowHeight),
                groupGap: Double(groupGap)
            )
        else { return nil }
        return CGFloat(y)
    }

    private func periodTopY(_ periodIndex: Int) -> CGFloat {
        CGFloat(
            TimetableLayout.periodTop(
                periodIndex: periodIndex,
                periodCount: periodCount,
                rowHeight: Double(rowHeight),
                groupGap: Double(groupGap)
            )
        )
    }

    private func periodIndex(atY y: CGFloat) -> Int {
        guard !layout.periods.isEmpty else { return 1 }
        var best = layout.periods[0].index
        var bestDist = CGFloat.greatestFiniteMagnitude
        for p in layout.periods {
            let centerY = periodTopY(p.index) + rowHeight * 0.5
            let dist = abs(y - centerY)
            if dist < bestDist {
                bestDist = dist
                best = p.index
            }
        }
        return best
    }

    private func periodIndexHit(atY y: CGFloat) -> Int? {
        for p in layout.periods {
            let top = periodTopY(p.index)
            if y >= top && y <= top + rowHeight {
                return p.index
            }
        }
        return nil
    }

    private func slotVerticalBounds(startPeriod: Int, endPeriod: Int) -> (top: CGFloat, height: CGFloat) {
        let clampedStart = min(max(1, startPeriod), periodCount)
        let clampedEnd = min(max(clampedStart, endPeriod), periodCount)
        let top = periodTopY(clampedStart)
        let bottom = periodTopY(clampedEnd) + rowHeight
        return (top, max(rowHeight, bottom - top))
    }

    private func syncedPhase(
        start: LocalDateTime,
        end: LocalDateTime,
        done: Bool,
        cardTop: CGFloat,
        cardHeight: CGFloat
    ) -> TimePhase {
        if done { return .finished }
        if layout.week < actualCurrentWeek { return .finished }
        if layout.week > actualCurrentWeek { return .upcoming }
        guard let now else { return .upcoming }
        let base = CourseProgress.phase(start: start, end: end, now: now)
        if case .ongoing = base, let nowY = nowTimeY, cardHeight > 0 {
            let progress = Double(min(max(0, (nowY - cardTop) / cardHeight), 1))
            return .ongoing(progress: progress)
        }
        return base
    }

    private func phaseForCourse(_ occ: CourseOccurrence, cardTop: CGFloat, cardHeight: CGFloat) -> TimePhase {
        syncedPhase(start: occ.start, end: occ.end, done: false, cardTop: cardTop, cardHeight: cardHeight)
    }

    private func phaseForBlock(
        start: LocalDateTime,
        end: LocalDateTime,
        done: Bool,
        cardTop: CGFloat,
        cardHeight: CGFloat
    ) -> TimePhase {
        syncedPhase(start: start, end: end, done: done, cardTop: cardTop, cardHeight: cardHeight)
    }

    private func stackPeekOffset(depth: Int, maxDepth: Int) -> (dx: CGFloat, dy: CGFloat) {
        if maxDepth <= 1 {
            return (2.5, 2.25)
        }
        return depth == 1 ? (1.5, 1.75) : (2.75, 3.25)
    }

    var body: some View {
        let cols = visibleColumns

        VStack(spacing: 0) {
            weekdayHeader(columns: cols)

            ScrollView(.vertical, showsIndicators: false) {
                GeometryReader { proxy in
                    let dayAreaWidth = max(140, proxy.size.width - railWidth)
                    let colWidth = dayAreaWidth / CGFloat(max(1, cols.count))

                    HStack(alignment: .top, spacing: 0) {
                        periodRail

                        ZStack(alignment: .topLeading) {
                            gridCanvas(columns: cols, colWidth: colWidth)

                            emptyCellTapOverlay(columns: cols, colWidth: colWidth, dayAreaWidth: dayAreaWidth)

                            if let box = activeBoxSelect {
                                boxSelectOverlay(box: box, columns: cols, colWidth: colWidth)
                            }

                            if cardStyle.showOtherWeekCourses && !otherWeekCourses.isEmpty {
                                otherWeekGhostLayer(columns: cols, colWidth: colWidth)
                            }

                            if !cancelledItems.isEmpty {
                                cancelledGhostLayer(columns: cols, colWidth: colWidth)
                            }

                            ForEach(Array(cols.enumerated()), id: \.element.id) { colIndex, column in
                                ForEach(column.slots) { slot in
                                    slotView(
                                        slot: slot,
                                        column: column,
                                        colIndex: colIndex,
                                        colWidth: colWidth,
                                        dayAreaWidth: dayAreaWidth,
                                        columns: cols
                                    )
                                }
                            }

                            currentTimeIndicator(columns: cols, colWidth: colWidth, dayAreaWidth: dayAreaWidth)
                        }
                        .frame(width: dayAreaWidth, height: totalGridHeight, alignment: .topLeading)
                        .coordinateSpace(name: "timetableGrid")
                        .gokeDragSnapFeedback(trigger: activeSnapKey)
                    }
                }
                .frame(height: totalGridHeight)
                .padding(.bottom, 32)
            }
            .scrollDisabled(isAnyGridDragActive)
            .background { cardStyle.hasWallpaper ? Color.clear : theme.paper }
            .onChange(of: isBoxSelectSessionActive) { wasActive, isActive in
                if !wasActive && isActive {
                    GokeHaptics.prepareDragSession()
                    GokeHaptics.longPressStarted()
                }
            }
            .onChange(of: isTaskDragSessionActive) { wasActive, isActive in
                if !wasActive && isActive {
                    GokeHaptics.prepareDragSession()
                    GokeHaptics.longPressStarted()
                }
            }
            .onChange(of: isAnyGridDragActive) { _, isActive in
                onGridDragActiveChanged(isActive)
            }
            .onDisappear {
                onGridDragActiveChanged(false)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { stackedClusterSlots != nil },
                set: { if !$0 { stackedClusterSlots = nil } }
            ),
            onDismiss: {
                let action = pendingClusterAction
                pendingClusterAction = nil
                action?()
            }
        ) {
            if let cluster = stackedClusterSlots {
                TimetableStackedClusterSheet(
                    slots: cluster,
                    onSelectCourse: { occ in
                        pendingClusterAction = { onPreviewCourse(occ) }
                        stackedClusterSlots = nil
                    },
                    onSelectEvent: { eventId in
                        pendingClusterAction = { onOpenEvent(eventId) }
                        stackedClusterSlots = nil
                    },
                    onSelectTask: { taskId in
                        pendingClusterAction = { onOpenTask(taskId) }
                        stackedClusterSlots = nil
                    }
                )
                .gokeSheet(detents: Set([.medium, .large]))
            }
        }
    }

    // MARK: - Day Header

    private func weekdayHeader(columns: [TimetableColumn]) -> some View {
        HStack(spacing: 0) {
            Color.clear
                .frame(width: railWidth, height: 46)

            ForEach(columns) { col in
                let isToday = col.date == today

                VStack(spacing: 2) {
                    Text(weekdayLabels[max(0, min(6, col.dayOfWeek - 1))])
                        .font(.system(size: 11.5, weight: isToday ? .semibold : .medium))
                        .foregroundStyle(isToday ? theme.onAccentDynamic : theme.muted)

                    Text("\(col.date.month)/\(col.date.day)")
                        .font(.system(size: 10.5, weight: isToday ? .semibold : .regular))
                        .monospacedDigit()
                        .foregroundStyle(isToday ? theme.onAccentDynamic : theme.muted)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background {
                    if isToday {
                        RoundedRectangle(cornerRadius: GokeRadius.grouped, style: .continuous)
                            .fill(theme.accent)
                    }
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 3)
            }
        }
        .background {
            if cardStyle.hasWallpaper {
                theme.paper.opacity(0.72)
            } else {
                theme.paper
            }
        }
    }

    // MARK: - Period Rail & Clean Paper Grid Canvas

    private var periodRail: some View {
        let boundaries = Set(TimetableLayout.groupBoundaries(periodCount: periodCount))
        return VStack(spacing: 0) {
            ForEach(layout.periods) { period in
                VStack(spacing: 1) {
                    Text("\(period.index)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(theme.ink)
                        .monospacedDigit()
                    Text(period.start.description)
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                    Text(period.end.description)
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(theme.muted.opacity(0.85))
                        .monospacedDigit()
                }
                .padding(.top, 5)
                .frame(width: railWidth, height: rowHeight, alignment: .top)

                if boundaries.contains(period.index) {
                    Color.clear
                        .frame(width: railWidth, height: groupGap)
                }
            }
        }
        .background {
            if cardStyle.hasWallpaper {
                theme.paper.opacity(0.42)
            } else {
                theme.paper
            }
        }
    }

    private func gridCanvas(columns: [TimetableColumn], colWidth: CGFloat) -> some View {
        let showLines = cardStyle.showGridLines
        let colCount = columns.count
        return Canvas { context, size in
            if showLines {
                let hColor = Color(.separator).opacity(0.45)
                let vColor = Color(.separator).opacity(0.36)
                for p in 1...periodCount {
                    let y = periodTopY(p)
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(path, with: .color(hColor), lineWidth: 0.5)
                }
                var bottomPath = Path()
                bottomPath.move(to: CGPoint(x: 0, y: size.height))
                bottomPath.addLine(to: CGPoint(x: size.width, y: size.height))
                context.stroke(bottomPath, with: .color(hColor), lineWidth: 0.5)

                if colCount > 0 {
                    for d in 0...colCount {
                        let x = CGFloat(d) * colWidth
                        var vPath = Path()
                        vPath.move(to: CGPoint(x: x, y: 0))
                        vPath.addLine(to: CGPoint(x: x, y: size.height))
                        context.stroke(vPath, with: .color(vColor), lineWidth: 0.5)
                    }
                }
            }

            // Group dividers centered inside the 14pt morning/afternoon/evening gaps.
            let boundaries = TimetableLayout.groupBoundaries(periodCount: periodCount)
            for boundary in boundaries {
                let y = periodTopY(boundary) + rowHeight + groupGap * 0.5
                var path = Path()
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(path, with: .color(Color(.separator).opacity(0.5)), lineWidth: 0.5)
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func otherWeekGhostLayer(columns: [TimetableColumn], colWidth: CGFloat) -> some View {
        let dayIndexByDow = Dictionary(
            uniqueKeysWithValues: columns.enumerated().map { ($0.element.dayOfWeek, $0.offset) })
        let ghostAlpha = min(max(cardStyle.cardOpacity * 0.65, 0.18), 0.72)
        ForEach(otherWeekCourses, id: \.id) { course in
            if let colIndex = dayIndexByDow[course.dayOfWeek] {
                let bounds = slotVerticalBounds(startPeriod: course.startPeriod, endPeriod: course.endPeriod)
                let width = max(16, colWidth - cardOuterInset * 2)
                let height = max(16, bounds.height - cardVerticalInset * 2)
                let x = CGFloat(colIndex) * colWidth + cardOuterInset
                let y = bounds.top + cardVerticalInset
                let corner = effectiveBlockCornerRadius(width: width, height: height)
                let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text("[非本周]\(course.name)")
                        .font(.system(size: 10.5 * cardFontScale, weight: .medium))
                        .foregroundStyle(theme.muted.opacity(0.85))
                        .lineLimit(course.endPeriod > course.startPeriod ? 3 : 2)
                        .multilineTextAlignment(.leading)
                    if cardStyle.showRoom && !course.room.isEmpty {
                        Text(course.room)
                            .font(.system(size: 9.5 * cardFontScale, weight: .regular))
                            .foregroundStyle(theme.muted.opacity(0.75))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, width >= 62 ? 6 : 4.5)
                .padding(.vertical, 4.5)
                .frame(width: width, height: height, alignment: .topLeading)
                .background(theme.surfaceHigh.opacity(ghostAlpha), in: shape)
                .overlay {
                    shape.strokeBorder(Color(.separator).opacity(0.55), lineWidth: 0.75)
                }
                .offset(x: x, y: y)
                .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private func cancelledGhostLayer(columns: [TimetableColumn], colWidth: CGFloat) -> some View {
        let dayIndexByDow = Dictionary(
            uniqueKeysWithValues: columns.enumerated().map { ($0.element.dayOfWeek, $0.offset) })
        let ghostAlpha = min(max(cardStyle.cardOpacity * 0.72, 0.24), 0.78)
        ForEach(cancelledItems) { item in
            let course = item.course
            if let colIndex = dayIndexByDow[course.dayOfWeek] {
                let bounds = slotVerticalBounds(startPeriod: item.startPeriod, endPeriod: item.endPeriod)
                let width = max(16, colWidth - cardOuterInset * 2)
                let height = max(16, bounds.height - cardVerticalInset * 2)
                let x = CGFloat(colIndex) * colWidth + cardOuterInset
                let y = bounds.top + cardVerticalInset
                let corner = effectiveBlockCornerRadius(width: width, height: height)
                let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)

                VStack(alignment: .leading, spacing: 2) {
                    Text("已停课")
                        .font(.system(size: 8.5 * cardFontScale, weight: .semibold))
                        .foregroundStyle(theme.muted)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(theme.surfaceHigh, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    Text(course.name)
                        .font(.system(size: 10.5 * cardFontScale, weight: .medium))
                        .strikethrough(true, color: theme.muted.opacity(0.8))
                        .foregroundStyle(theme.muted.opacity(0.9))
                        .lineLimit(item.endPeriod > item.startPeriod ? 2 : 1)
                        .multilineTextAlignment(.leading)
                    if cardStyle.showRoom && !item.room.isEmpty && item.endPeriod > item.startPeriod {
                        Text(item.room)
                            .font(.system(size: 9.5 * cardFontScale, weight: .regular))
                            .foregroundStyle(theme.muted.opacity(0.75))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, width >= 62 ? 6 : 4.5)
                .padding(.vertical, 4)
                .frame(width: width, height: height, alignment: .topLeading)
                .background(theme.surfaceHigh.opacity(ghostAlpha), in: shape)
                .overlay {
                    shape.strokeBorder(
                        Color(.separator).opacity(0.75),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
                }
                .contentShape(shape)
                .onTapGesture {
                    onTapCancelled(item)
                }
                .offset(x: x, y: y)
                .allowsHitTesting(reschedulePickingCourse == nil)
            }
        }
    }

    // MARK: - Empty Cell Tap & Long-Press Box-Select Overlay

    private func computeBoxSelect(
        startLocation: CGPoint,
        location: CGPoint,
        columns: [TimetableColumn],
        colWidth: CGFloat
    ) -> BoxSelectState? {
        guard !columns.isEmpty, !layout.periods.isEmpty else { return nil }
        let startCol = min(max(0, Int(startLocation.x / max(1, colWidth))), columns.count - 1)
        let currentCol = min(max(0, Int(location.x / max(1, colWidth))), columns.count - 1)
        let startP = periodIndex(atY: startLocation.y)
        let currentP = periodIndex(atY: location.y)
        return BoxSelectState(
            startDayIndex: startCol,
            startPeriod: startP,
            endDayIndex: reschedulePickingCourse != nil ? startCol : currentCol,
            endPeriod: currentP
        )
    }

    private func commitBoxSelect(_ box: BoxSelectState, columns: [TimetableColumn]) {
        let minCol = min(box.startDayIndex, box.endDayIndex)
        let maxCol = max(box.startDayIndex, box.endDayIndex)
        let minP = min(box.startPeriod, box.endPeriod)
        let maxP = max(box.startPeriod, box.endPeriod)
        guard minCol >= 0, maxCol < columns.count else { return }

        if reschedulePickingCourse != nil {
            let dayOfWeek = columns[minCol].dayOfWeek
            onPickRescheduleSlot(dayOfWeek, minP, maxP)
        } else {
            let selectedDays = (minCol...maxCol).map { columns[$0].dayOfWeek }
            let selectedDates = (minCol...maxCol).map { columns[$0].date }
            onBoxSelectCreate(selectedDays, selectedDates, minP, maxP)
        }
    }

    @ViewBuilder
    private func emptyCellTapOverlay(
        columns: [TimetableColumn],
        colWidth: CGFloat,
        dayAreaWidth: CGFloat
    ) -> some View {
        // Pure UIKit UITapGestureRecognizer + UILongPressGestureRecognizer overlay with
        // `cancelsTouchesInView = false` and `delaysTouchesBegan = false`.
        // SwiftUI's `.onTapGesture(coordinateSpace:)` + `LongPressGesture.sequenced(before: DragGesture)`
        // installs a `_UIHostingView` gesture recognizer that hijacks horizontal/vertical pans on iOS 17.
        TimetableGridTouchOverlay(
            onTap: { location in
                guard !columns.isEmpty,
                    let periodIdx = periodIndexHit(atY: location.y)
                else { return }
                let colIdx = min(max(0, Int(location.x / max(1, colWidth))), columns.count - 1)
                let col = columns[colIdx]
                if let picking = reschedulePickingCourse {
                    let slot = snappedPickSlot(
                        dayOfWeek: col.dayOfWeek,
                        startPeriod: periodIdx,
                        picking: picking
                    )
                    onPickRescheduleSlot(slot.dayOfWeek, slot.startPeriod, slot.endPeriod)
                } else {
                    onTapEmptySlot(col.dayOfWeek, periodIdx)
                }
            },
            onBoxSelectBegan: { start in
                isBoxSelectArmed = true
                activeBoxSelect = computeBoxSelect(
                    startLocation: start,
                    location: start,
                    columns: columns,
                    colWidth: colWidth
                )
            },
            onBoxSelectChanged: { start, current in
                activeBoxSelect = computeBoxSelect(
                    startLocation: start,
                    location: current,
                    columns: columns,
                    colWidth: colWidth
                )
            },
            onBoxSelectEnded: { start, end in
                let finalBox = computeBoxSelect(
                    startLocation: start,
                    location: end,
                    columns: columns,
                    colWidth: colWidth
                )
                isBoxSelectArmed = false
                activeBoxSelect = nil
                if let finalBox {
                    commitBoxSelect(finalBox, columns: columns)
                }
            },
            onBoxSelectCancelled: {
                isBoxSelectArmed = false
                activeBoxSelect = nil
            }
        )
        .frame(width: dayAreaWidth, height: totalGridHeight)
    }

    private func boxSelectOverlay(box: BoxSelectState, columns: [TimetableColumn], colWidth: CGFloat) -> some View {
        let minCol = min(box.startDayIndex, box.endDayIndex)
        let maxCol = max(box.startDayIndex, box.endDayIndex)
        let minP = min(box.startPeriod, box.endPeriod)
        let maxP = max(box.startPeriod, box.endPeriod)
        let bounds = slotVerticalBounds(startPeriod: minP, endPeriod: maxP)
        let x = CGFloat(minCol) * colWidth + 2
        let w = max(20, CGFloat(maxCol - minCol + 1) * colWidth - 4)
        let h = max(24, bounds.height - 4)

        return RoundedRectangle(cornerRadius: blockCornerRadius, style: .continuous)
            .fill(theme.accent.opacity(0.24))
            .overlay {
                RoundedRectangle(cornerRadius: blockCornerRadius, style: .continuous)
                    .stroke(theme.accent, lineWidth: 2)
            }
            .frame(width: w, height: h)
            .offset(x: x, y: bounds.top + 2)
            .allowsHitTesting(false)
    }

    private func snappedPickSlot(dayOfWeek: Int, startPeriod: Int, picking: Course) -> DragSnapKey {
        let span = max(1, picking.endPeriod - picking.startPeriod + 1)
        let minP = layout.periods.first?.index ?? 1
        let maxP = layout.periods.last?.index ?? 12
        let clampedStart = min(max(minP, startPeriod), max(minP, maxP - span + 1))
        let clampedEnd = min(maxP, clampedStart + span - 1)
        return DragSnapKey(dayOfWeek: dayOfWeek, startPeriod: clampedStart, endPeriod: clampedEnd)
    }

    // MARK: - Slot Card + Connected-Cluster Stack Peeks

    private func shouldStackCluster(_ slot: TimetableSlotFrame, colWidth: CGFloat) -> Bool {
        slot.clusterSize > 1 && ((colWidth - 3.0) / CGFloat(max(1, slot.clusterSize))) < minLaneWidth
    }

    @ViewBuilder
    private func slotView(
        slot: TimetableSlotFrame,
        column: TimetableColumn,
        colIndex: Int,
        colWidth: CGFloat,
        dayAreaWidth: CGFloat,
        columns: [TimetableColumn]
    ) -> some View {
        let shouldStack = shouldStackCluster(slot, colWidth: colWidth)
        let flatten3D = performance.shouldFlatten3DStacking || performance.shouldSimplifyMotion
        let isLastColumn = colIndex == columns.count - 1
        let fullCluster: [TimetableSlotFrame] = shouldStack ? column.cluster(for: slot) : [slot]
        let bounds = slotVerticalBounds(startPeriod: slot.startPeriod, endPeriod: slot.endPeriod)

        if shouldStack && !slot.isStackFront {
            if !flatten3D, let depth = slot.stackDepth, depth >= 1 && depth <= 2 {
                // Render each visible back stack layer at its true vertical span, clamped inside dayAreaWidth so Sunday never clips.
                let maxDepth = max(1, slot.clusterMaxDepth)
                let offset = stackPeekOffset(depth: depth, maxDepth: maxDepth)
                let frontShift: CGFloat = isLastColumn ? -2.0 : -1.0
                let width = max(20, colWidth - cardOuterInset * 2)
                let rawX = CGFloat(colIndex) * colWidth + cardOuterInset + frontShift + offset.dx
                let baseX = min(rawX, max(0, dayAreaWidth - width - 0.5))
                let baseY = bounds.top + cardVerticalInset + offset.dy
                let height = max(24, min(bounds.height - cardVerticalInset * 2, totalGridHeight - baseY))
                let peekCorner = effectiveBlockCornerRadius(width: width, height: height)
                let peekBg = stackBackColor(for: slot, depth: depth, cardTop: baseY, cardHeight: height)

                Button {
                    if let picking = reschedulePickingCourse {
                        let snapped = snappedPickSlot(
                            dayOfWeek: slot.dayOfWeek, startPeriod: slot.startPeriod, picking: picking)
                        onPickRescheduleSlot(snapped.dayOfWeek, snapped.startPeriod, snapped.endPeriod)
                    } else {
                        stackedClusterSlots = fullCluster
                    }
                } label: {
                    RoundedRectangle(cornerRadius: peekCorner, style: .continuous)
                        .fill(peekBg.opacity((depth == 1 ? 0.82 : 0.64) * cardStyle.cardOpacity))
                        .frame(width: width, height: height)
                }
                .buttonStyle(.mintCompact)
                .offset(x: baseX, y: baseY)
                .zIndex(Double(3 - depth) * 0.25)
            } else {
                // Items beyond 2 visible back layers remain 100% reachable via front card's `+N` cluster sheet.
                EmptyView()
            }
        } else {
            let hiddenCount = max(0, fullCluster.count - 1)
            let laneWidth = shouldStack ? colWidth : (colWidth / CGFloat(max(1, slot.laneCount)))
            let frontShiftX: CGFloat = (shouldStack && !flatten3D) ? (isLastColumn ? -2.0 : -1.0) : 0.0
            let baseX = max(
                0,
                CGFloat(colIndex) * colWidth + (shouldStack ? 0 : CGFloat(slot.laneIndex) * laneWidth) + cardOuterInset
                    + frontShiftX)
            let baseY = bounds.top + cardVerticalInset
            let width = max(20, min(laneWidth - cardOuterInset * 2, dayAreaWidth - baseX - 0.5))
            let height = max(24, bounds.height - cardVerticalInset * 2)

            let isBeingDraggedTask: Bool = {
                guard case .taskBlock(let task, _, _) = slot.kind else { return false }
                return activeTaskDrag?.task.id == task.id
            }()
            let isBeingDraggedCourse: Bool = {
                guard case .course(let occ) = slot.kind else { return false }
                return activeCourseDrag?.occurrence.id == occ.id
            }()
            let isBeingDragged = isBeingDraggedTask || isBeingDraggedCourse
            let dragOffsetX: CGFloat = {
                if isBeingDraggedCourse, let drag = activeCourseDrag {
                    return CGFloat(drag.targetColIndex - drag.originColIndex) * colWidth
                }
                return 0
            }()
            let dragOffsetY: CGFloat = {
                if isBeingDraggedTask, let drag = activeTaskDrag {
                    switch drag.mode {
                    case .move:
                        return min(max(-baseY, drag.rawDeltaY), max(0, totalGridHeight - baseY - height))
                    case .resizeTop:
                        return min(height - 24, max(-baseY, drag.rawDeltaY))
                    case .resizeBottom:
                        return 0
                    }
                }
                if isBeingDraggedCourse, let drag = activeCourseDrag {
                    let targetBounds = slotVerticalBounds(
                        startPeriod: drag.targetStartPeriod, endPeriod: drag.targetEndPeriod)
                    return (targetBounds.top + cardVerticalInset) - baseY
                }
                return 0
            }()
            let displayHeight: CGFloat = {
                if isBeingDraggedTask, let drag = activeTaskDrag {
                    switch drag.mode {
                    case .move:
                        return height
                    case .resizeTop:
                        let clampedTopDelta = min(height - 24, max(-baseY, drag.rawDeltaY))
                        return max(24, height - clampedTopDelta)
                    case .resizeBottom:
                        return max(24, min(totalGridHeight - baseY, height + drag.rawDeltaY))
                    }
                }
                if isBeingDraggedCourse, let drag = activeCourseDrag {
                    let targetBounds = slotVerticalBounds(
                        startPeriod: drag.targetStartPeriod, endPeriod: drag.targetEndPeriod)
                    return max(24, targetBounds.height - cardVerticalInset * 2)
                }
                return height
            }()

            let openStackedCluster: (() -> Void)? =
                shouldStack && fullCluster.count > 1
                ? { stackedClusterSlots = fullCluster }
                : nil

            ZStack(alignment: .topLeading) {
                switch slot.kind {
                case .course(let occ):
                    courseSlotCard(
                        occ: occ,
                        colIndex: colIndex,
                        colWidth: colWidth,
                        columns: columns,
                        cardWidth: width,
                        cardTop: baseY,
                        cardHeight: height,
                        isDragging: isBeingDraggedCourse,
                        stackedOverlapCount: shouldStack ? fullCluster.count : 1,
                        onTapStackedOverride: openStackedCluster
                    )

                case .event(let ev):
                    eventSlotCard(
                        ev: ev,
                        slot: slot,
                        cardTop: baseY,
                        cardHeight: height,
                        onTapStackedOverride: openStackedCluster
                    )

                case .taskBlock(let task, let start, let end):
                    taskBlockCard(
                        task: task,
                        start: start,
                        end: end,
                        slot: slot,
                        baseY: baseY,
                        cardHeight: height,
                        isDragging: isBeingDraggedTask,
                        onTapStackedOverride: openStackedCluster
                    )
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if shouldStack && hiddenCount > 0 {
                    let badgeInk: Color = {
                        switch slot.kind {
                        case .course(let occ):
                            return CourseProgressStyle.foreground(
                                activeFg: theme.courseColor(index: occ.course.colorIndex).foreground,
                                phase: phaseForCourse(occ, cardTop: baseY, cardHeight: height),
                                theme: theme
                            )
                        case .event(let ev):
                            return theme.courseColor(index: ev.event.colorIndex).foreground
                        case .taskBlock(let task, let start, let end):
                            let pair = theme.courseColor(index: slot.listColorIndex ?? 1)
                            return CourseProgressStyle.foreground(
                                activeFg: pair.foreground,
                                phase: phaseForBlock(
                                    start: start, end: end, done: task.done, cardTop: baseY, cardHeight: height),
                                theme: theme
                            )
                        }
                    }()
                    Text("+\(hiddenCount)")
                        .font(.system(size: 9.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(badgeInk)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background {
                            Capsule().fill(badgeInk.opacity(0.16))
                        }
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: width, height: displayHeight, alignment: .topLeading)
            .offset(x: baseX + dragOffsetX, y: baseY + dragOffsetY)
            .scaleEffect(
                (isBeingDraggedTask && activeTaskDrag?.mode == .move)
                    || (isBeingDraggedCourse && activeCourseDrag?.mode == .move)
                    ? 1.02
                    : 1.0
            )
            .animation(GokeMotion.interactiveDrag(reduceMotion: simplifyMotion), value: isBeingDragged)
            .zIndex(isBeingDragged ? 20 : (shouldStack ? 2 : 1))
        }
    }

    private func stackBackColor(for slot: TimetableSlotFrame, depth: Int, cardTop: CGFloat, cardHeight: CGFloat)
        -> Color
    {
        let colorIndex: Int
        let finished: Bool
        switch slot.kind {
        case .course(let occ):
            colorIndex = occ.course.colorIndex
            finished = phaseForCourse(occ, cardTop: cardTop, cardHeight: cardHeight).isFinished
        case .event(let ev):
            colorIndex = ev.event.colorIndex
            finished =
                phaseForBlock(start: ev.start, end: ev.end, done: false, cardTop: cardTop, cardHeight: cardHeight)
                .isFinished
        case .taskBlock(let task, let start, let end):
            colorIndex = slot.listColorIndex ?? 1
            finished =
                phaseForBlock(start: start, end: end, done: task.done, cardTop: cardTop, cardHeight: cardHeight)
                .isFinished
        }
        let pair = theme.courseColor(index: colorIndex)
        let baseBg =
            finished ? CourseProgressStyle.mutedBackground(activeBg: pair.background, theme: theme) : pair.background
        if colorScheme == .dark {
            return CourseProgressStyle.lerp(baseBg, theme.surface, fraction: min(0.36, 0.16 * Double(depth)))
        } else {
            let target = finished ? theme.muted : pair.foreground
            return CourseProgressStyle.lerp(baseBg, target, fraction: min(0.20, 0.09 * Double(depth)))
        }
    }

    // MARK: - Event Card

    private func eventSlotCard(
        ev: EventOccurrence,
        slot: TimetableSlotFrame,
        cardTop: CGFloat,
        cardHeight: CGFloat,
        onTapStackedOverride: (() -> Void)?
    ) -> some View {
        let pair = theme.courseColor(index: ev.event.colorIndex)
        let phase = phaseForBlock(start: ev.start, end: ev.end, done: false, cardTop: cardTop, cardHeight: cardHeight)
        let inkColor = CourseProgressStyle.foreground(activeFg: pair.foreground, phase: phase, theme: theme)

        return Button {
            if let picking = reschedulePickingCourse {
                let snapped = snappedPickSlot(
                    dayOfWeek: slot.dayOfWeek, startPeriod: slot.startPeriod, picking: picking)
                onPickRescheduleSlot(snapped.dayOfWeek, snapped.startPeriod, snapped.endPeriod)
            } else if let onTapStackedOverride {
                onTapStackedOverride()
            } else {
                onOpenEvent(ev.event.id)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(ev.event.title)
                    .font(.system(size: 11 * cardFontScale, weight: .bold))
                    .foregroundStyle(inkColor)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                if cardStyle.showRoom && !ev.event.location.isEmpty {
                    Text(ev.event.location)
                        .font(.system(size: 9.5 * cardFontScale, weight: .medium))
                        .foregroundStyle(inkColor.opacity(0.85))
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                TimetableBlockChrome(
                    pair: pair,
                    phase: phase,
                    cornerRadius: effectiveBlockCornerRadius(width: 100, height: cardHeight),
                    cardOpacity: cardStyle.cardOpacity,
                    borderWidth: CGFloat(cardStyle.borderWidth)
                )
            }
        }
        .buttonStyle(.mintCompact)
    }

    // MARK: - TaskBlock Card (Stationary Grid Coordinates + @GestureState + Real Minute-Per-Pt)

    private func ptPerMinute(for start: LocalDateTime, end: LocalDateTime) -> Double {
        let dur = max(15, Int(start.secondsUntil(end) / 60))
        if let y0 = TimetableLayout.calcNowY(
            periods: layout.periods,
            time: start.time,
            rowHeight: Double(rowHeight),
            groupGap: Double(groupGap)
        ),
            let y1 = TimetableLayout.calcNowY(
                periods: layout.periods,
                time: end.time,
                rowHeight: Double(rowHeight),
                groupGap: Double(groupGap)
            ),
            y1 - y0 >= 8.0
        {
            return (y1 - y0) / Double(dur)
        }
        let durations = layout.periods.map { max(15, $0.end.totalMinutes - $0.start.totalMinutes) }
        let avgPeriodMins = durations.isEmpty ? 45.0 : Double(durations.reduce(0, +)) / Double(durations.count)
        return Double(rowHeight) / avgPeriodMins
    }

    private func computeTaskDragState(
        task: GokeTask,
        start: LocalDateTime,
        minutes: Int,
        baseY: CGFloat,
        cardHeight: CGFloat,
        drag: DragGesture.Value
    ) -> DraggingTaskBlockState {
        let localStartY = drag.startLocation.y - baseY
        let edgeZone = min(14.0, cardHeight * 0.25)
        let mode: TaskBlockDragMode
        if localStartY <= edgeZone {
            mode = .resizeTop
        } else if localStartY >= cardHeight - edgeZone {
            mode = .resizeBottom
        } else {
            mode = .move
        }

        let originEnd = start.addingMinutes(minutes)
        let pxPerMin = max(0.25, ptPerMinute(for: start, end: originEnd))
        let rawDeltaMins = Double(drag.translation.height) / pxPerMin
        let snappedDelta = Int((rawDeltaMins / 15.0).rounded()) * 15

        let originStartMin = start.time.totalMinutes
        let originEndMin = min(24 * 60, originStartMin + minutes)

        let nextStart: LocalDateTime
        let nextMinutes: Int

        let maxResizeMinutes = max(180, minutes)

        switch mode {
        case .move:
            let maxStartMin = max(0, 24 * 60 - minutes)
            let clampedStartMin = min(max(0, originStartMin + snappedDelta), maxStartMin)
            nextStart = LocalDateTime(
                date: start.date,
                time: LocalTime(hour: clampedStartMin / 60, minute: clampedStartMin % 60)
            )
            nextMinutes = minutes

        case .resizeTop:
            let minStartMin = max(0, originEndMin - maxResizeMinutes)
            let maxStartMin = max(minStartMin, originEndMin - 15)
            let clampedStartMin = min(max(minStartMin, originStartMin + snappedDelta), maxStartMin)
            nextStart = LocalDateTime(
                date: start.date,
                time: LocalTime(hour: clampedStartMin / 60, minute: clampedStartMin % 60)
            )
            nextMinutes = max(15, min(maxResizeMinutes, originEndMin - clampedStartMin))

        case .resizeBottom:
            let minEndMin = min(24 * 60, originStartMin + 15)
            let maxEndMin = min(24 * 60, originStartMin + maxResizeMinutes)
            let clampedEndMin = min(max(minEndMin, originEndMin + snappedDelta), maxEndMin)
            nextStart = start
            nextMinutes = max(15, min(maxResizeMinutes, clampedEndMin - originStartMin))
        }

        return DraggingTaskBlockState(
            task: task,
            originStart: start,
            originMinutes: minutes,
            mode: mode,
            previewStart: nextStart,
            previewMinutes: nextMinutes,
            rawDeltaY: drag.translation.height
        )
    }

    @ViewBuilder
    private func taskBlockCard(
        task: GokeTask,
        start: LocalDateTime,
        end: LocalDateTime,
        slot: TimetableSlotFrame,
        baseY: CGFloat,
        cardHeight: CGFloat,
        isDragging: Bool,
        onTapStackedOverride: (() -> Void)?
    ) -> some View {
        let pair = theme.courseColor(index: slot.listColorIndex ?? 1)
        let phase =
            isDragging
            ? .upcoming : phaseForBlock(start: start, end: end, done: task.done, cardTop: baseY, cardHeight: cardHeight)
        let inkColor = CourseProgressStyle.foreground(activeFg: pair.foreground, phase: phase, theme: theme)
        let minutes = max(15, Int(start.secondsUntil(end) / 60))
        let displayStart = isDragging ? (activeTaskDrag?.previewStart ?? start) : start
        let displayMinutes = isDragging ? (activeTaskDrag?.previewMinutes ?? minutes) : minutes
        let displayEnd = displayStart.addingMinutes(displayMinutes)
        let allowDrag = reschedulePickingCourse == nil && onTapStackedOverride == nil

        let taskDragGesture = LongPressGesture(minimumDuration: 0.35, maximumDistance: 8)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named("timetableGrid")))
            .updating($isTaskDragArmed) { value, state, _ in
                if allowDrag, case .second(true, _) = value {
                    state = true
                }
            }
            .updating($activeTaskDrag) { value, state, _ in
                guard allowDrag, case .second(true, let drag?) = value else { return }
                state = computeTaskDragState(
                    task: task,
                    start: start,
                    minutes: minutes,
                    baseY: baseY,
                    cardHeight: cardHeight,
                    drag: drag
                )
            }
            .onChanged { value in
                guard allowDrag, case .second(true, _) = value else { return }
                if suppressNextTaskTapId != task.id {
                    suppressNextTaskTapId = task.id
                }
            }
            .onEnded { value in
                guard allowDrag, case .second(true, let drag?) = value else {
                    if suppressNextTaskTapId == task.id {
                        suppressNextTaskTapId = nil
                    }
                    return
                }
                suppressNextTaskTapId = task.id
                let finalState = computeTaskDragState(
                    task: task,
                    start: start,
                    minutes: minutes,
                    baseY: baseY,
                    cardHeight: cardHeight,
                    drag: drag
                )
                onUpdateTaskBlock(finalState.task, finalState.previewStart, finalState.previewMinutes)
                let draggedId = task.id
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    if suppressNextTaskTapId == draggedId {
                        suppressNextTaskTapId = nil
                    }
                }
            }

        let cardButton = Button {
            if suppressNextTaskTapId == task.id {
                suppressNextTaskTapId = nil
                return
            }
            if let picking = reschedulePickingCourse {
                let snapped = snappedPickSlot(
                    dayOfWeek: slot.dayOfWeek, startPeriod: slot.startPeriod, picking: picking)
                onPickRescheduleSlot(snapped.dayOfWeek, snapped.startPeriod, snapped.endPeriod)
            } else if let onTapStackedOverride {
                onTapStackedOverride()
            } else {
                onOpenTask(task.id)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                if task.isExam {
                    Text("考")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(inkColor)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 0.5)
                        .background(inkColor.opacity(0.18), in: Capsule())
                }

                Text(task.title)
                    .font(.system(size: 11 * cardFontScale, weight: .bold))
                    .foregroundStyle(inkColor)
                    .strikethrough(task.done)
                    .lineLimit(minutes >= 75 ? 3 : 2)
                    .multilineTextAlignment(.leading)

                if minutes >= 75, !task.note.isEmpty {
                    Text(task.note)
                        .font(.system(size: 10 * cardFontScale, weight: .regular))
                        .foregroundStyle(inkColor.opacity(0.85))
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                Text(
                    isDragging
                        ? "\(displayStart.time.description)–\(displayEnd.time.description)"
                        : displayStart.time.description
                )
                .font(.system(size: 10 * cardFontScale, weight: isDragging ? .semibold : .medium))
                .foregroundStyle(inkColor.opacity(isDragging ? 1.0 : 0.78))
                .monospacedDigit()
                .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                TimetableBlockChrome(
                    pair: pair,
                    phase: phase,
                    cornerRadius: effectiveBlockCornerRadius(width: 100, height: cardHeight),
                    cardOpacity: cardStyle.cardOpacity,
                    borderWidth: CGFloat(cardStyle.borderWidth),
                    isDragging: isDragging
                )
            }
            .overlay(alignment: .top) {
                if isDragging {
                    Capsule()
                        .fill(inkColor.opacity(0.5))
                        .frame(width: 18, height: 3)
                        .padding(.top, 2)
                }
            }
            .overlay(alignment: .bottom) {
                if isDragging {
                    Capsule()
                        .fill(inkColor.opacity(0.5))
                        .frame(width: 18, height: 3)
                        .padding(.bottom, 2)
                }
            }
        }
        .buttonStyle(.mintCompact)

        if allowDrag {
            cardButton.simultaneousGesture(taskDragGesture)
        } else {
            cardButton
        }
    }

    private func computeCourseDragState(
        occ: CourseOccurrence,
        colIndex: Int,
        colWidth: CGFloat,
        columns: [TimetableColumn],
        baseY: CGFloat,
        cardHeight: CGFloat,
        drag: DragGesture.Value
    ) -> DraggingCourseBlockState {
        let localStartY = drag.startLocation.y - baseY
        let canResize = cardHeight >= 40
        let edgeZone = min(14.0, cardHeight * 0.25)
        let mode: TaskBlockDragMode
        if canResize && localStartY <= edgeZone {
            mode = .resizeTop
        } else if canResize && localStartY >= cardHeight - edgeZone {
            mode = .resizeBottom
        } else {
            mode = .move
        }

        let maxP = max(1, layout.periods.last?.index ?? periodCount)
        let span = max(0, occ.endPeriod - occ.startPeriod)
        let periodDelta = Int((drag.translation.height / max(1, rowHeight)).rounded())

        let targetColIdx: Int
        let targetStart: Int
        let targetEnd: Int
        switch mode {
        case .move:
            let colDelta = Int((drag.translation.width / max(1, colWidth)).rounded())
            targetColIdx = min(max(0, colIndex + colDelta), max(0, columns.count - 1))
            let clampedDelta = min(max(1 - occ.startPeriod, periodDelta), maxP - occ.endPeriod)
            targetStart = occ.startPeriod + clampedDelta
            targetEnd = occ.endPeriod + clampedDelta

        case .resizeTop:
            targetColIdx = colIndex
            let clampedDelta = min(max(1 - occ.startPeriod, periodDelta), span)
            targetStart = occ.startPeriod + clampedDelta
            targetEnd = occ.endPeriod

        case .resizeBottom:
            targetColIdx = colIndex
            let clampedDelta = min(max(-span, periodDelta), maxP - occ.endPeriod)
            targetStart = occ.startPeriod
            targetEnd = occ.endPeriod + clampedDelta
        }

        let targetDow = columns.indices.contains(targetColIdx) ? columns[targetColIdx].dayOfWeek : occ.date.dayOfWeek
        return DraggingCourseBlockState(
            occurrence: occ,
            mode: mode,
            originColIndex: colIndex,
            targetColIndex: targetColIdx,
            targetDayOfWeek: targetDow,
            targetStartPeriod: targetStart,
            targetEndPeriod: targetEnd
        )
    }

    // MARK: - CourseBlock Card (Tap + LongPress Drag/Resize, Smart Title/Room Fitting, Android 1:1 Parity)

    private func courseSlotCard(
        occ: CourseOccurrence,
        colIndex: Int,
        colWidth: CGFloat,
        columns: [TimetableColumn],
        cardWidth: CGFloat,
        cardTop: CGFloat,
        cardHeight: CGFloat,
        isDragging: Bool = false,
        stackedOverlapCount: Int = 1,
        onTapStackedOverride: (() -> Void)? = nil
    ) -> some View {
        let pair = theme.courseColor(index: occ.course.colorIndex)
        let phase = phaseForCourse(occ, cardTop: cardTop, cardHeight: cardHeight)
        let inkColor = CourseProgressStyle.foreground(activeFg: pair.foreground, phase: phase, theme: theme)
        let span = max(1, occ.endPeriod - occ.startPeriod + 1)
        let isWide = cardWidth >= 62
        let leadingPad: CGFloat = isWide ? 6.5 : 5.5
        let trailingPad: CGFloat = isWide ? 6.5 : 5.5
        let vPad: CGFloat = (span == 1 && occ.course.isExam) ? 4 : 5
        let availableTextWidth = max(24, cardWidth - leadingPad - trailingPad)
        let diffKind = syncDiffPreview?.diffKind(for: occ, week: layout.week)
        let isHighlighted = highlightedDiffTarget?.matches(occurrence: occ, week: layout.week) == true
        let todoCount =
            sessionTodoCounts[CourseOccurrenceKey(courseId: occ.course.id, originalWeek: occ.originalWeek)] ?? 0
        let examDisplay = occ.course.isExam ? JxfwSyncMapper.splitExamDisplay(occ.course.name) : nil
        let examSeat = occ.course.isExam ? JxfwSyncMapper.extractExamSeat(from: occ.course.note).map { "\($0)座" } : nil

        let titleMaxLines: Int = {
            if examDisplay != nil {
                return span >= 3 ? 4 : (span == 2 ? 3 : 1)
            }
            if span >= 3 { return 4 }
            if span == 2 { return stackedOverlapCount > 1 ? 3 : 4 }
            return stackedOverlapCount > 1 ? 1 : 2
        }()

        let rawTitle = examDisplay?.title ?? occ.course.name
        let fittedTitle = TimetableTextFitter.fitTitle(
            rawTitle,
            maxWidth: availableTextWidth,
            baseSize: 11 * cardFontScale,
            maxLines: titleMaxLines
        )

        let rawRoomDisplay: String =
            cardStyle.showRoom
            ? TimetableTextFitter.normalizeRoom(
                examDisplay != nil ? TodayFormatters.smartFoldRoom(occ.room) : occ.room
            )
            : ""

        let roomMaxLines: Int = {
            if span >= 3 { return 3 }
            if span == 2 { return 2 }
            // On 1-period blocks, allow 2 room lines only when the title fits on 1 line; otherwise 1 line so title never truncates.
            return fittedTitle.estimatedLines <= 1 ? 2 : 1
        }()

        let fittedRoom = TimetableTextFitter.fitRoom(
            rawRoomDisplay,
            maxWidth: availableTextWidth,
            baseSize: (isWide ? 10 : 9.5) * cardFontScale
        )

        let allowDrag = reschedulePickingCourse == nil && syncDiffPreview == nil && diffKind == nil
        let dragGesture = LongPressGesture(minimumDuration: 0.28)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named("timetableGrid")))
            .updating($isCourseDragArmed) { value, armed, _ in
                guard allowDrag else { return }
                if case .second(true, _) = value {
                    armed = true
                }
            }
            .updating($activeCourseDrag) { value, state, _ in
                guard allowDrag, case .second(true, let drag?) = value else { return }
                state = computeCourseDragState(
                    occ: occ,
                    colIndex: colIndex,
                    colWidth: colWidth,
                    columns: columns,
                    baseY: cardTop,
                    cardHeight: cardHeight,
                    drag: drag
                )
            }
            .onChanged { value in
                guard allowDrag, case .second(true, _) = value else { return }
                if suppressNextCourseTapId != occ.id {
                    suppressNextCourseTapId = occ.id
                }
            }
            .onEnded { value in
                guard allowDrag, case .second(true, let drag?) = value else {
                    if suppressNextCourseTapId == occ.id {
                        suppressNextCourseTapId = nil
                    }
                    return
                }
                suppressNextCourseTapId = occ.id
                let finalState = computeCourseDragState(
                    occ: occ,
                    colIndex: colIndex,
                    colWidth: colWidth,
                    columns: columns,
                    baseY: cardTop,
                    cardHeight: cardHeight,
                    drag: drag
                )
                if finalState.targetDayOfWeek != occ.date.dayOfWeek
                    || finalState.targetStartPeriod != occ.startPeriod
                    || finalState.targetEndPeriod != occ.endPeriod
                {
                    onMoveCourse(
                        occ,
                        finalState.targetDayOfWeek,
                        finalState.targetStartPeriod,
                        finalState.targetEndPeriod
                    )
                }
                let draggedId = occ.id
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    if suppressNextCourseTapId == draggedId {
                        suppressNextCourseTapId = nil
                    }
                }
            }

        let cardButton = Button {
            if suppressNextCourseTapId == occ.id {
                suppressNextCourseTapId = nil
                return
            }
            if let picking = reschedulePickingCourse {
                let snapped = snappedPickSlot(
                    dayOfWeek: occ.date.dayOfWeek, startPeriod: occ.startPeriod, picking: picking)
                onPickRescheduleSlot(snapped.dayOfWeek, snapped.startPeriod, snapped.endPeriod)
            } else if let onTapStackedOverride {
                onTapStackedOverride()
            } else {
                onPreviewCourse(occ)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                if let examDisplay {
                    Text(isWide ? examDisplay.badgeFull : examDisplay.badgeShort)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(inkColor)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background {
                            Capsule().fill(inkColor.opacity(0.18))
                        }
                } else if occ.course.isShift {
                    Text("排班")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(inkColor)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background {
                            Capsule().fill(inkColor.opacity(0.18))
                        }
                }

                Text(fittedTitle.text)
                    .font(.system(size: fittedTitle.fontSize, weight: .semibold))
                    .tracking(0)
                    .foregroundStyle(inkColor)
                    .strikethrough(diffKind == .removed, color: theme.removed)
                    .lineLimit(titleMaxLines)
                    .minimumScaleFactor(0.84)
                    .multilineTextAlignment(.leading)
                    .layoutPriority(1)

                if !fittedRoom.text.isEmpty {
                    Text(fittedRoom.text)
                        .font(.system(size: fittedRoom.fontSize, weight: .medium))
                        .tracking(0)
                        .foregroundStyle(inkColor.opacity(0.85))
                        .lineLimit(roomMaxLines)
                        .minimumScaleFactor(0.78)
                }
                if let examSeat, span >= 2 {
                    Text(examSeat)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(inkColor.opacity(0.8))
                        .lineLimit(1)
                }

                if showTeacher && span >= 2 && !occ.course.teacher.isEmpty {
                    Text(occ.course.teacher)
                        .font(.system(size: 10 * cardFontScale, weight: .regular))
                        .foregroundStyle(inkColor.opacity(0.8))
                        .lineLimit(1)
                }

                if occ.rescheduled {
                    Text("调课")
                        .font(.system(size: 10 * cardFontScale, weight: .bold))
                        .foregroundStyle(inkColor)
                        .lineLimit(1)
                }
            }
            .padding(.leading, leadingPad)
            .padding(.trailing, trailingPad)
            .padding(.vertical, vPad)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                TimetableBlockChrome(
                    pair: pair,
                    phase: phase,
                    cornerRadius: effectiveBlockCornerRadius(width: cardWidth, height: cardHeight),
                    cardOpacity: cardStyle.cardOpacity,
                    borderWidth: CGFloat(cardStyle.borderWidth),
                    isDragging: isDragging,
                    diffKind: diffKind,
                    isHighlighted: isHighlighted
                )
            }
            .overlay(alignment: .top) {
                if isDragging {
                    Capsule()
                        .fill(inkColor.opacity(0.5))
                        .frame(width: 18, height: 3)
                        .padding(.top, 2)
                }
            }
            .overlay(alignment: .topTrailing) {
                if todoCount > 0 {
                    CourseStickyNoteTab(
                        count: todoCount,
                        finished: phase.isFinished,
                        simplifyMotion: performance.shouldSimplifyMotion
                    )
                    .offset(x: 2, y: -2)
                }
            }
        }
        .buttonStyle(.mintCompact)
        .accessibilityLabel(
            [
                occ.course.name,
                TodayFormatters.weekdayLabel(occ.date.dayOfWeek),
                span > 1 ? "第\(occ.startPeriod)至\(occ.startPeriod + span - 1)节" : "第\(occ.startPeriod)节",
                occ.room,
            ].filter { !$0.isEmpty }.joined(separator: "，")
        )

        return
            cardButton
            .simultaneousGesture(dragGesture, isEnabled: allowDrag)
    }

    // MARK: - Current Time Line (Android 1.25pt Rounded Hairline, No Heavy Dot)

    @ViewBuilder
    private func currentTimeIndicator(columns: [TimetableColumn], colWidth: CGFloat, dayAreaWidth: CGFloat) -> some View
    {
        if let colIdx = columns.firstIndex(where: { $0.date == today }),
            let yPos = nowTimeY
        {
            let yPosDouble = Double(yPos)
            let column = columns[colIdx]
            let colStartX = Double(colIdx) * Double(colWidth)
            let colEndX = colStartX + Double(colWidth)
            let outerInset = 3.0
            let flatten3D = performance.shouldFlatten3DStacking || performance.shouldSimplifyMotion
            let isLastColumn = colIdx == columns.count - 1

            let nowBarBlocks: [TimetableNowBarBlock] = column.slots.compactMap { slot in
                let shouldStack = shouldStackCluster(slot, colWidth: colWidth)
                if shouldStack && !slot.isStackFront { return nil }
                let laneWidth = shouldStack ? Double(colWidth) : (Double(colWidth) / Double(max(1, slot.laneCount)))
                let frontShiftX = (shouldStack && !flatten3D) ? (isLastColumn ? -2.0 : -1.0) : 0.0
                let bounds = slotVerticalBounds(startPeriod: slot.startPeriod, endPeriod: slot.endPeriod)
                let left = max(
                    0.0,
                    colStartX + (shouldStack ? 0.0 : Double(slot.laneIndex) * laneWidth) + Double(cardOuterInset)
                        + frontShiftX)
                let top = Double(bounds.top) + Double(cardVerticalInset)
                let right =
                    left + max(20.0, min(laneWidth - Double(cardOuterInset) * 2.0, Double(dayAreaWidth) - left - 0.5))
                let bottom = top + max(24.0, Double(bounds.height) - Double(cardVerticalInset) * 2.0)
                return TimetableNowBarBlock(
                    left: left,
                    top: top,
                    right: right,
                    bottom: bottom,
                    cornerRadius: cardStyle.effectiveCornerRadius(blockHeight: bottom - top, blockWidth: right - left),
                    isStackedFront: shouldStack && slot.isStackFront
                )
            }

            let span = TimetableLayout.calcNowBarSpan(
                defaultStartX: colStartX + outerInset,
                defaultEndX: colEndX - outerInset,
                y: yPosDouble,
                edgeInset: 1.5,
                blocks: nowBarBlocks
            )
            let barWidth = max(4.0, CGFloat(span.endX - span.startX))

            Capsule()
                .fill(theme.accent.opacity(0.85))
                .frame(width: barWidth, height: 1.5)
                .offset(x: CGFloat(span.startX), y: yPos - 0.75)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Smart Timetable Title & Room Fitter (Android Parity)

@MainActor
private enum TimetableTextFitter {
    struct FittedTitle {
        let text: String
        let fontSize: CGFloat
        let estimatedLines: Int
    }

    struct FittedRoom {
        let text: String
        let fontSize: CGFloat
    }

    private struct TitleFitKey: Hashable {
        let text: String
        let widthBucket: Int
        let fontSizeBucket: Int
        let maxLines: Int
    }

    private struct RoomFitKey: Hashable {
        let text: String
        let widthBucket: Int
        let fontSizeBucket: Int
    }

    private static let maxCacheEntries = 512
    private static var titleCache: [TitleFitKey: FittedTitle] = [:]
    private static var roomCache: [RoomFitKey: FittedRoom] = [:]

    #if canImport(UIKit)
        private struct FontKey: Hashable {
            let sizeHalfPt: Int
            let isBold: Bool
        }

        private static var fontCache: [FontKey: UIFont] = [:]

        private static func cachedFont(size: CGFloat, weight: UIFont.Weight) -> UIFont {
            let key = FontKey(sizeHalfPt: Int((size * 2).rounded()), isBold: weight == .bold)
            if let cached = fontCache[key] {
                return cached
            }
            let created = UIFont.systemFont(ofSize: size, weight: weight)
            fontCache[key] = created
            return created
        }
    #endif

    /// Replaces leading single-char prefix + ASCII space (e.g. `"实 4-407A"` -> `"实\u{202F}4-407A"`)
    /// so the building character never orphans on its own line.
    static func glueLeadingSingleChar(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return trimmed }
        let firstIdx = trimmed.startIndex
        let secondIdx = trimmed.index(after: firstIdx)
        if trimmed[firstIdx].isLetter && trimmed[secondIdx] == " " {
            let rest = trimmed[trimmed.index(after: secondIdx)...].drop(while: { $0 == " " })
            if !rest.isEmpty {
                return "\(trimmed[firstIdx])\u{202F}\(rest)"
            }
        }
        return trimmed
    }

    static func normalizeRoom(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let separators = CharacterSet(charactersIn: ",，;；、/")
        let parts =
            trimmed
            .components(separatedBy: separators)
            .map { glueLeadingSingleChar($0) }
            .filter { !$0.isEmpty }
        if parts.isEmpty { return glueLeadingSingleChar(trimmed) }
        if parts.count == 1 { return parts[0] }
        if parts.count == 2 { return "\(parts[0]) / \(parts[1])" }
        return glueLeadingSingleChar(TodayFormatters.smartFoldRoom(trimmed))
    }

    static func fitRoom(_ text: String, maxWidth: CGFloat, baseSize: CGFloat) -> FittedRoom {
        guard !text.isEmpty, maxWidth.isFinite, maxWidth > 0, baseSize.isFinite, baseSize > 0 else {
            return FittedRoom(text: glueLeadingSingleChar(text), fontSize: baseSize.isFinite ? baseSize : 11)
        }
        let widthRounded = (maxWidth * 2).rounded()
        let sizeRounded = (baseSize * 2).rounded()
        guard widthRounded.isFinite, sizeRounded.isFinite,
            widthRounded >= CGFloat(Int.min), widthRounded < CGFloat(Int.max),
            sizeRounded >= CGFloat(Int.min), sizeRounded < CGFloat(Int.max)
        else {
            return FittedRoom(text: glueLeadingSingleChar(text), fontSize: baseSize)
        }
        let key = RoomFitKey(
            text: text,
            widthBucket: Int(widthRounded),
            fontSizeBucket: Int(sizeRounded)
        )
        if let cached = roomCache[key] {
            return cached
        }
        let glued = glueLeadingSingleChar(text)
        let result: FittedRoom
        #if canImport(UIKit)
            if !glued.isEmpty && !glued.contains(" / ") {
                var matched: FittedRoom?
                for step in stride(from: baseSize, through: max(8.0, baseSize - 1.5), by: -0.5) {
                    let w = measureSingleLineWidth(glued, fontSize: step, weight: .regular)
                    if w <= maxWidth {
                        matched = FittedRoom(text: glued, fontSize: step)
                        break
                    }
                }
                result = matched ?? FittedRoom(text: glued, fontSize: max(8.0, baseSize - 1.5))
            } else {
                result = FittedRoom(text: glued, fontSize: baseSize)
            }
        #else
            result = FittedRoom(text: glued, fontSize: baseSize)
        #endif
        if roomCache.count >= maxCacheEntries {
            roomCache.removeAll(keepingCapacity: true)
        }
        roomCache[key] = result
        return result
    }

    static func fitTitle(_ raw: String, maxWidth: CGFloat, baseSize: CGFloat, maxLines: Int) -> FittedTitle {
        guard !raw.isEmpty, maxWidth.isFinite, maxWidth > 0, baseSize.isFinite, baseSize > 0 else {
            return FittedTitle(
                text: glueLeadingSingleChar(raw), fontSize: baseSize.isFinite ? baseSize : 11, estimatedLines: 1)
        }
        let safeMaxLines = max(1, maxLines)
        let widthRounded = (maxWidth * 2).rounded()
        let sizeRounded = (baseSize * 2).rounded()
        guard widthRounded.isFinite, sizeRounded.isFinite,
            widthRounded >= CGFloat(Int.min), widthRounded < CGFloat(Int.max),
            sizeRounded >= CGFloat(Int.min), sizeRounded < CGFloat(Int.max)
        else {
            return FittedTitle(text: glueLeadingSingleChar(raw), fontSize: baseSize, estimatedLines: 1)
        }
        let key = TitleFitKey(
            text: raw,
            widthBucket: Int(widthRounded),
            fontSizeBucket: Int(sizeRounded),
            maxLines: safeMaxLines
        )
        if let cached = titleCache[key] {
            return cached
        }
        let normalized = glueLeadingSingleChar(raw)
        let result = computeFitTitle(
            normalized,
            maxWidth: maxWidth,
            baseSize: baseSize,
            safeMaxLines: safeMaxLines
        )
        if titleCache.count >= maxCacheEntries {
            titleCache.removeAll(keepingCapacity: true)
        }
        titleCache[key] = result
        return result
    }

    private static func computeFitTitle(
        _ normalized: String,
        maxWidth: CGFloat,
        baseSize: CGFloat,
        safeMaxLines: Int
    ) -> FittedTitle {
        guard !normalized.isEmpty else {
            return FittedTitle(text: normalized, fontSize: baseSize, estimatedLines: 1)
        }
        #if canImport(UIKit)
            // Step 1: Try fitting cleanly on 1 line by stepping down up to 1.5pt (e.g. `劳动教育` on 42pt -> 10pt fits 1 line!).
            for step in stride(from: baseSize, through: max(9.5, baseSize - 1.5), by: -0.5)
            where measureSingleLineWidth(normalized, fontSize: step, weight: .bold) <= maxWidth {
                return FittedTitle(text: normalized, fontSize: step, estimatedLines: 1)
            }
            // Step 2: Multi-line fitting — try baseSize down to 9.0pt without truncation or 1-char trailing orphan.
            for step in stride(from: baseSize, through: max(9.0, baseSize - 2.0), by: -0.5) {
                let lines = estimateWrappedLineCount(normalized, fontSize: step, weight: .bold, maxWidth: maxWidth)
                if lines <= safeMaxLines {
                    // Balance 4-char CJK titles (e.g. `劳动教育` -> `劳动\n教育`) when 3+1 would orphan the last char.
                    if lines == 2 && normalized.count == 4 && normalized.allSatisfy({ $0.isLetter }) {
                        let mid = normalized.index(normalized.startIndex, offsetBy: 2)
                        let left = String(normalized[..<mid])
                        let right = String(normalized[mid...])
                        if measureSingleLineWidth(left, fontSize: step, weight: .bold) <= maxWidth,
                            measureSingleLineWidth(right, fontSize: step, weight: .bold) <= maxWidth
                        {
                            return FittedTitle(text: "\(left)\n\(right)", fontSize: step, estimatedLines: 2)
                        }
                    }
                    return FittedTitle(text: normalized, fontSize: step, estimatedLines: lines)
                }
            }
            let fallbackSize = max(9.0, baseSize - 2.0)
            return FittedTitle(
                text: normalized,
                fontSize: fallbackSize,
                estimatedLines: min(
                    safeMaxLines,
                    estimateWrappedLineCount(normalized, fontSize: fallbackSize, weight: .bold, maxWidth: maxWidth))
            )
        #else
            return FittedTitle(text: normalized, fontSize: baseSize, estimatedLines: normalized.count > 4 ? 2 : 1)
        #endif
    }

    #if canImport(UIKit)
        private static func measureSingleLineWidth(_ text: String, fontSize: CGFloat, weight: UIFont.Weight) -> CGFloat
        {
            let font = cachedFont(size: fontSize, weight: weight)
            let size = (text as NSString).size(withAttributes: [.font: font])
            return ceil(size.width)
        }

        private static func estimateWrappedLineCount(
            _ text: String,
            fontSize: CGFloat,
            weight: UIFont.Weight,
            maxWidth: CGFloat
        ) -> Int {
            let font = cachedFont(size: fontSize, weight: weight)
            let rect = (text as NSString).boundingRect(
                with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font],
                context: nil
            )
            return max(1, Int(ceil(rect.height / max(1, font.lineHeight))))
        }
    #endif
}

// MARK: - Course Quick-Preview Sheet (Android CourseSheet 1:1 Parity)

private struct CourseQuickPreviewSheet: View {
    private enum PreviewRoute: Hashable {
        case edit(courseId: String, focusWeek: Int)
        case detail(courseId: String)
        case manageAllSlots(courseId: String)
    }

    let occurrence: CourseOccurrence
    let semester: Semester?
    let onCancelWeek: (CourseOccurrence) -> Void
    let onStartReschedule: (CourseOccurrence) -> Void
    let onRestoreOriginal: (CourseOccurrence) -> Void
    let onOpenTask: (String) -> Void

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    @State private var navPath: [PreviewRoute] = []
    @State private var isBindingTodos: Bool = false
    @State private var bindSearchText: String = ""
    @State private var showQuickAddTodo: Bool = false
    @State private var copiedNoteToast: Bool = false
    @State private var showCancelWeekConfirm: Bool = false
    @State private var showDeleteCourseConfirm: Bool = false
    @State private var isDeletingCourse: Bool = false

    private var live: AppSnapshot { container.liveSnapshot }

    private var currentCourse: Course {
        live.courses.first(where: { $0.id == occurrence.course.id }) ?? occurrence.course
    }

    private var pair: CourseColorPair {
        theme.courseColor(index: currentCourse.colorIndex)
    }

    private func occurrenceTodos(index: CourseOccurrenceIndex?, now: LocalDateTime) -> [GokeTask] {
        TaskLogic.forOccurrence(
            live.tasks,
            index: index,
            occurrence: occurrence,
            now: now,
            includeDone: false
        )
        .sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return lhs.sortOrder < rhs.sortOrder
        }
    }

    private func bindableTaskSnapshot(
        index: CourseOccurrenceIndex?,
        now: LocalDateTime
    ) -> (tasks: [GokeTask], boundIds: Set<String>) {
        let all = TaskLogic.topLevel(live.tasks).filter { !$0.done && $0.source != .PARCEL }
        let q = bindSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered =
            q.isEmpty
            ? all
            : all.filter { $0.title.lowercased().contains(q) || $0.note.lowercased().contains(q) }
        var boundIds: Set<String> = []
        boundIds.reserveCapacity(filtered.count)
        for task in filtered
        where TaskLogic.matchesOccurrence(
            task: task,
            occurrence: occurrence,
            index: index,
            now: now
        ) {
            boundIds.insert(task.id)
        }
        let sorted = filtered.sorted { lhs, rhs in
            let lBound = boundIds.contains(lhs.id)
            let rBound = boundIds.contains(rhs.id)
            if lBound != rBound { return lBound }
            return lhs.sortOrder < rhs.sortOrder
        }
        return (sorted, boundIds)
    }

    private var courseNamesById: [String: String] {
        Dictionary(live.courses.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        let now = LocalDateTime.now()
        let courseIndex = semester.map {
            CourseOccurrenceIndex(semester: $0, courses: live.courses, exceptions: live.exceptions)
        }

        NavigationStack(path: $navPath) {
            Group {
                if isBindingTodos {
                    bindingTodosView(courseIndex: courseIndex, now: now)
                        .transition(.opacity)
                } else {
                    previewContentView(courseIndex: courseIndex, now: now)
                        .transition(.opacity)
                }
            }
            .navigationDestination(for: PreviewRoute.self) { route in
                switch route {
                case .edit(let courseId, let focusWeek):
                    SingleCourseEditView(
                        courseId: courseId,
                        focusWeek: focusWeek,
                        embeddedInNavigationStack: true,
                        onCancel: {
                            if !navPath.isEmpty {
                                navPath.removeLast()
                            }
                        },
                        onComplete: {
                            dismiss()
                        },
                        onManageAllSlots: { id in
                            navPath.append(.manageAllSlots(courseId: id))
                        }
                    )
                case .detail(let courseId):
                    CourseDetailView(courseId: courseId)
                case .manageAllSlots(let courseId):
                    CourseEditView(courseId: courseId, isSheet: false)
                }
            }
        }
        .sheet(isPresented: $showQuickAddTodo) {
            TodoEditView(
                taskId: nil,
                initialTitle: nil,
                initialDate: occurrence.date,
                courseId: currentCourse.id,
                courseWeek: occurrence.originalWeek,
                isSheet: true
            )
            .gokeSheet(detents: [.large])
        }
    }

    @ViewBuilder
    private var previewCloseButton: some View {
        if #available(iOS 26, *) {
            Button(role: .close) {
                dismiss()
            }
        } else {
            Button("关闭") {
                dismiss()
            }
        }
    }

    private func previewContentView(courseIndex: CourseOccurrenceIndex?, now: LocalDateTime) -> some View {
        let todos = occurrenceTodos(index: courseIndex, now: now)
        let examDisplay = currentCourse.isExam ? JxfwSyncMapper.splitExamDisplay(currentCourse.name) : nil
        let periodRangeText =
            occurrence.startPeriod == occurrence.endPeriod
            ? "第\(occurrence.startPeriod)节"
            : "第\(occurrence.startPeriod)–\(occurrence.endPeriod)节"
        let timeSummary =
            "\(TodayFormatters.weekdayLabel(occurrence.date.dayOfWeek)) \(occurrence.start.time.description)–\(occurrence.end.time.description) · \(periodRangeText)"
        let maxW = semester?.totalWeeks ?? CourseNotes.defaultMaxWeeks
        let primaryNotes = CourseNotes.parse(currentCourse.note, week: occurrence.originalWeek, maxWeeks: maxW)
        let parsedNotes: CourseNotes.Parsed = {
            if !primaryNotes.focusedNotes.isEmpty || occurrence.week == occurrence.originalWeek {
                return primaryNotes
            }
            return CourseNotes.parse(currentCourse.note, week: occurrence.week, maxWeeks: maxW)
        }()
        let weeksSummary = WeekSets.format(currentCourse.weeks)

        return List {
            // Section 1: Borderless Apple Calendar-style event header
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "circle.fill")
                            .font(GokeTypography.caption)
                            .foregroundStyle(pair.foreground)
                            .baselineOffset(2)

                        if let examDisplay {
                            Text(examDisplay.badgeFull)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(pair.foreground)
                        }

                        Text(examDisplay?.title ?? currentCourse.name)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Text("第 \(occurrence.week) 周 · \(timeSummary)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()

                    if occurrence.rescheduled {
                        let origSpan =
                            currentCourse.startPeriod == currentCourse.endPeriod
                            ? "第\(currentCourse.startPeriod)节"
                            : "第\(currentCourse.startPeriod)–\(currentCourse.endPeriod)节"
                        Text(
                            "原安排：第 \(occurrence.originalWeek) 周 \(TodayFormatters.weekdayLabel(currentCourse.dayOfWeek)) \(origSpan)"
                        )
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme.accent)
                        .monospacedDigit()
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
                .listRowSeparator(.hidden)
            }

            // Section 2: Course metadata (native LabeledContent rows)
            if !occurrence.room.isEmpty || !currentCourse.teacher.isEmpty || !weeksSummary.isEmpty {
                Section {
                    if !occurrence.room.isEmpty {
                        LabeledContent {
                            Text(occurrence.room)
                                .foregroundStyle(.primary)
                        } label: {
                            Label("教室", systemImage: "mappin.and.ellipse")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !currentCourse.teacher.isEmpty {
                        LabeledContent {
                            Text(currentCourse.teacher)
                                .foregroundStyle(.primary)
                        } label: {
                            Label("教师", systemImage: "person")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !weeksSummary.isEmpty {
                        LabeledContent {
                            Text("第 \(weeksSummary) 周")
                                .monospacedDigit()
                                .foregroundStyle(.primary)
                        } label: {
                            Label("周次", systemImage: "calendar")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            // Section 3: Linked todos + native inline actions
            Section(todos.isEmpty ? "本节待办" : "本节待办（\(todos.count)）") {
                ForEach(todos) { task in
                    HStack(spacing: 10) {
                        GokeReminderCheck(
                            isDone: task.done,
                            tint: theme.accent,
                            label: task.title,
                            simplifyMotion: simplifyMotion
                        ) {
                            Task { _ = await actions.completeTask(id: task.id) }
                        }
                        Button {
                            onOpenTask(task.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(task.title)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                if task.dueBeforeNextClass {
                                    Text("下节课前截止")
                                        .font(.caption)
                                        .foregroundStyle(theme.accent)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button {
                    showQuickAddTodo = true
                } label: {
                    Label("新建待办", systemImage: "plus")
                }
                .tint(theme.accent)

                Button {
                    withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                        isBindingTodos = true
                    }
                } label: {
                    Label("关联已有待办", systemImage: "link")
                }
                .tint(theme.accent)
            }

            // Section 4: Course note (native Section header, no fake inner header)
            if !parsedNotes.focusedNotes.isEmpty {
                let noteText = parsedNotes.focusedNotes.joined(separator: "\n")
                Section {
                    Text(noteText)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .textSelection(.enabled)
                        .contextMenu {
                            Button {
                                copyCourseNote(noteText)
                            } label: {
                                Label("复制备注", systemImage: "doc.on.doc")
                            }
                        }
                } header: {
                    HStack {
                        Text("备注")
                        Spacer()
                        Button {
                            copyCourseNote(noteText)
                        } label: {
                            Text(copiedNoteToast ? "已复制" : "复制")
                                .font(.footnote)
                                .textCase(nil)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(theme.accent)
                    }
                }
            }

            // Section 5: Native full-width schedule action rows
            Section {
                Button {
                    navPath.append(.detail(courseId: currentCourse.id))
                } label: {
                    Label("课程详情", systemImage: "info.circle")
                }
                .tint(theme.accent)

                Button {
                    onStartReschedule(occurrence)
                } label: {
                    Label("调课", systemImage: "arrow.left.arrow.right")
                }
                .tint(theme.accent)

                if occurrence.rescheduled {
                    Button {
                        onRestoreOriginal(occurrence)
                    } label: {
                        Label("恢复第 \(occurrence.originalWeek) 周原安排", systemImage: "arrow.uturn.backward")
                            .monospacedDigit()
                    }
                    .tint(theme.accent)
                }

                Button(role: .destructive) {
                    showCancelWeekConfirm = true
                } label: {
                    Label("本周停课", systemImage: "calendar.badge.minus")
                }

                Button(role: .destructive) {
                    showDeleteCourseConfirm = true
                } label: {
                    Label("删除课程", systemImage: "trash")
                }
                .disabled(isDeletingCourse)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(currentCourse.name)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "确认第 \(occurrence.originalWeek) 周停课？",
            isPresented: $showCancelWeekConfirm,
            titleVisibility: .visible
        ) {
            Button("停课", role: .destructive) {
                onCancelWeek(occurrence)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("可在已停课节次或本周停课条中随时恢复。")
        }
        .confirmationDialog(
            "删除「\(currentCourse.name)」？",
            isPresented: $showDeleteCourseConfirm,
            titleVisibility: .visible
        ) {
            Button("确认删除", role: .destructive) {
                deleteCourse()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将移除该课程本时段全部同类周次及调停课记录，可通过撤销恢复。")
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                previewCloseButton
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("编辑") {
                    navPath.append(.edit(courseId: currentCourse.id, focusWeek: occurrence.originalWeek))
                }
                .fontWeight(.semibold)
            }
        }
    }

    private func deleteCourse() {
        guard !isDeletingCourse else { return }
        let target = currentCourse
        let maxW = semester?.totalWeeks ?? CourseNotes.defaultMaxWeeks
        let changes = CourseEditPlanner.planDelete(
            snapshot: live,
            targetId: target.id,
            focusWeek: occurrence.originalWeek,
            scope: .allSimilar,
            maxWeeks: maxW
        )
        guard !changes.isEmpty else {
            dismiss()
            return
        }
        isDeletingCourse = true
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let cs = ChangeSet(
            description: "删除课程「\(target.name)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: "已删除「\(target.name)」")
            isDeletingCourse = false
            if ok {
                dismiss()
            }
        }
    }

    private func copyCourseNote(_ noteText: String) {
        #if canImport(UIKit)
            UIPasteboard.general.string = noteText
        #endif
        copiedNoteToast = true
        actions.showToast(message: "已复制课程备注")
    }

    private func bindingTodosView(courseIndex: CourseOccurrenceIndex?, now: LocalDateTime) -> some View {
        let bindable = bindableTaskSnapshot(index: courseIndex, now: now)
        let tasks = bindable.tasks
        let boundIds = bindable.boundIds
        let namesById = courseNamesById

        return Group {
            if tasks.isEmpty {
                if bindSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("暂无可关联待办", systemImage: "checklist")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView.search(text: bindSearchText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                List {
                    ForEach(tasks) { task in
                        let bound = boundIds.contains(task.id)
                        let otherCourseHint: String? = {
                            guard let cid = task.courseId, !bound else { return nil }
                            let cname = namesById[cid] ?? "其他课程"
                            if let cw = task.courseWeek {
                                return "已关联：\(cname) 第\(cw)周"
                            }
                            return "已关联：\(cname)"
                        }()

                        Button {
                            toggleBind(task: task, bind: !bound)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: bound ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(bound ? theme.accent : .secondary)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(task.title)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    if let otherCourseHint {
                                        Text(otherCourseHint)
                                            .font(.caption)
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .contentShape(Rectangle())
                        }
                        .tint(.primary)
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .searchable(text: $bindSearchText, prompt: "搜索待办标题…")
        .navigationTitle("关联已有待办")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("返回") {
                    withAnimation(GokeMotion.dismiss(reduceMotion: simplifyMotion)) {
                        isBindingTodos = false
                    }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") {
                    dismiss()
                }
                .fontWeight(.semibold)
            }
        }
    }

    private func toggleBind(task: GokeTask, bind: Bool) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var updated: GokeTask
        if bind {
            let autoBeforeNext = task.due == nil && task.blockStart == nil
            updated = task.withCourseLink(
                courseId: currentCourse.id,
                courseWeek: occurrence.originalWeek,
                dueBeforeNextClass: task.dueBeforeNextClass || autoBeforeNext
            )
        } else {
            updated = task.withCourseLink(courseId: nil, courseWeek: nil, dueBeforeNextClass: false)
        }
        updated.updatedAt = nowMillis
        let desc =
            bind
            ? "关联待办「\(task.title)」到第 \(occurrence.originalWeek) 周「\(currentCourse.name)」"
            : "取消关联待办「\(task.title)」"
        let cs = ChangeSet(
            description: desc,
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.modify(before: .task(task), after: .task(updated))]
        )
        Task {
            _ = await actions.commit(cs, label: bind ? "已关联到本节课" : "已取消关联")
        }
    }
}

// MARK: - Box-Select Timed Task Creator Sheet

private struct BoxSelectTimedTaskSheet: View {
    let draft: BoxSelectTodoDraft

    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var title: String = ""
    @State private var note: String = ""

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isDirty: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var durationMinutes: Int {
        max(15, min(720, (draft.endTime.totalSeconds - draft.startTime.totalSeconds) / 60))
    }

    private var displayEndTime: LocalTime {
        LocalDateTime(date: draft.dates.first ?? .today(), time: draft.startTime)
            .addingMinutes(durationMinutes)
            .time
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("待办标题", text: $title)
                    TextField("备注 / 地点（可选）", text: $note)
                }

                Section("时间") {
                    LabeledContent("日期") {
                        if draft.dates.count == 1, let d = draft.dates.first {
                            Text("\(d.month)月\(d.day)日 \(TodayFormatters.weekdayLabel(d.dayOfWeek))")
                                .monospacedDigit()
                        } else if let first = draft.dates.first, let last = draft.dates.last {
                            Text("\(first.month)/\(first.day)–\(last.month)/\(last.day)（共 \(draft.dates.count) 天）")
                                .monospacedDigit()
                        }
                    }

                    LabeledContent("时间") {
                        Text("\(draft.startTime.description)–\(displayEndTime.description)（\(durationMinutes) 分钟）")
                            .monospacedDigit()
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .gokeKeyboardDoneToolbar()
            .gokeEditorToolbar(
                title: "新建待办",
                canSave: canSave,
                isDirty: isDirty,
                saveLabel: "创建",
                onCancel: { dismiss() },
                onSave: { createTimedTasks() }
            )
        }
    }

    private func createTimedTasks() {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var changes: [Change] = []
        for date in draft.dates {
            let startDt = LocalDateTime(date: date, time: draft.startTime)
            let task = GokeTask(
                title: trimmedTitle,
                note: trimmedNote,
                blockStart: startDt,
                blockMinutes: durationMinutes,
                updatedAt: nowMillis
            )
            changes.append(.add(after: .task(task)))
        }
        let label =
            draft.dates.count > 1
            ? "已创建 \(draft.dates.count) 个时间块「\(trimmedTitle)」"
            : "已创建「\(trimmedTitle)」"
        let cs = ChangeSet(
            description: label,
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: label)
            if ok { dismiss() }
        }
    }
}

// MARK: - Week Picker Sheet (Empty-Week Dimming + M/d Start Dates)

private struct TimetableWeekPickerSheet: View {
    @Binding var selectedWeek: Int
    let currentWeek: Int
    let totalWeeks: Int
    let semester: Semester?
    let nonEmptyWeeks: Set<Int>

    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    private var semesterSubtitle: String {
        let name = semester?.name ?? "当前学期"
        return "\(name) · 共 \(totalWeeks) 周"
    }

    private func weekSubtitle(_ week: Int) -> String {
        let dateText = weekStartLabel(week)
        if week == currentWeek {
            return dateText.isEmpty ? "本周" : "本周 · \(dateText)"
        }
        return dateText
    }

    private func weekStartLabel(_ week: Int) -> String {
        guard let sem = semester else { return "" }
        let start = SemesterCalendar(semester: sem).weekStart(week)
        return "\(start.month)/\(start.day)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: GokeSpacing.md) {
                    Text(semesterSubtitle)
                        .font(GokeTypography.bodyMedium)
                        .monospacedDigit()
                        .foregroundStyle(theme.muted)

                    WeekScrubberBar(
                        selectedWeek: selectedWeek,
                        currentWeek: currentWeek,
                        totalWeeks: totalWeeks,
                        nonEmptyWeeks: nonEmptyWeeks,
                        weekTitle: { "第 \($0) 周" },
                        weekSubtitle: weekSubtitle,
                        jumpToCurrentLabel: "回本周",
                        onSelect: { week in
                            withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                                selectedWeek = week
                            }
                        },
                        onJumpToCurrent: {
                            withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                                selectedWeek = currentWeek
                            }
                            dismiss()
                        }
                    )
                    .padding(.top, GokeSpacing.sm)
                }
                .padding(GokeSpacing.lg)
            }
            .navigationTitle("切换周次")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }
}

// MARK: - Cross-Week Reschedule Confirmation Sheet (with Conflict Section + Re-Pick + Restore)

private struct ReschedulePickConfirmSheet: View {
    let draft: ReschedulePickDraft
    let semester: Semester?
    let onPickOnGrid: () -> Void
    let onConfirmed: (Int) -> Void

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var sourceWeek: Int = 1
    @State private var newRoom: String = ""
    @State private var didInit: Bool = false

    private var selectableSourceWeeks: [Int] {
        let sorted = draft.course.weeks.sorted()
        if !sorted.isEmpty {
            return sorted
        }
        return Array(1...max(1, semester?.totalWeeks ?? 20))
    }

    private var sameSlotAsOriginal: Bool {
        draft.targetWeek == sourceWeek
            && draft.targetDayOfWeek == draft.course.dayOfWeek
            && draft.targetStartPeriod == draft.course.startPeriod
            && draft.targetEndPeriod == draft.course.endPeriod
    }

    private var clashes: [CourseOccurrence] {
        guard let sem = semester else { return [] }
        let live = container.liveSnapshot
        return
            CourseExpander
            .occurrencesInWeek(
                semester: sem, courses: live.courses, exceptions: live.exceptions, week: draft.targetWeek
            )
            .filter { other in
                other.date.dayOfWeek == draft.targetDayOfWeek
                    && other.startPeriod <= draft.targetEndPeriod
                    && other.endPeriod >= draft.targetStartPeriod
                    && !(other.course.id == draft.course.id && other.originalWeek == sourceWeek)
                    && !(draft.course.isExam && !other.course.isExam
                        && JxfwSyncMapper.isSameCourseForExam(draft.course.name, other.course.name))
            }
    }

    private var targetDateText: String {
        guard let sem = semester else { return "" }
        let d = SemesterCalendar(semester: sem).dateOf(week: draft.targetWeek, dayOfWeek: draft.targetDayOfWeek)
        return "\(d.month)/\(d.day)"
    }

    private var targetClockText: String {
        guard let sem = semester else { return "" }
        let s = sem.periods.first(where: { $0.index == draft.targetStartPeriod })?.start.description
        let e = sem.periods.first(where: { $0.index == draft.targetEndPeriod })?.end.description
        if let s, let e { return "\(s)–\(e)" }
        return ""
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button(action: onPickOnGrid) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(
                                    "第 \(draft.targetWeek) 周 · \(TodayFormatters.weekdayLabel(draft.targetDayOfWeek)) \(targetDateText)"
                                )
                                .font(.headline)
                                .foregroundStyle(theme.accent)
                                .monospacedDigit()
                                Spacer()
                                Label("重选格", systemImage: "square.grid.2x2")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(theme.accent)
                            }

                            let spanText =
                                draft.targetStartPeriod == draft.targetEndPeriod
                                ? "第\(draft.targetStartPeriod)节"
                                : "第\(draft.targetStartPeriod)–\(draft.targetEndPeriod)节"
                            Text(targetClockText.isEmpty ? spanText : "\(spanText) · \(targetClockText)")
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .monospacedDigit()

                            if !sameSlotAsOriginal {
                                let origSpan =
                                    draft.course.startPeriod == draft.course.endPeriod
                                    ? "第\(draft.course.startPeriod)节"
                                    : "第\(draft.course.startPeriod)–\(draft.course.endPeriod)节"
                                Text(
                                    "原安排：第 \(sourceWeek) 周 \(TodayFormatters.weekdayLabel(draft.course.dayOfWeek)) \(origSpan)"
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .tint(.primary)
                }

                Section {
                    Picker("原周次", selection: $sourceWeek) {
                        ForEach(selectableSourceWeeks, id: \.self) { w in
                            Text("第 \(w) 周").tag(w)
                        }
                    }

                    LabeledContent("教室") {
                        TextField("留空沿用原教室", text: $newRoom)
                            .multilineTextAlignment(.trailing)
                    }
                }

                if !clashes.isEmpty {
                    Section {
                        ForEach(clashes.prefix(4)) { other in
                            let otherSpan =
                                other.startPeriod == other.endPeriod
                                ? "第\(other.startPeriod)节"
                                : "第\(other.startPeriod)–\(other.endPeriod)节"
                            Text("\(other.course.name)（\(otherSpan)）")
                                .font(.subheadline)
                                .monospacedDigit()
                        }
                    } header: {
                        Label("与已有课程时间冲突", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(theme.error)
                            .textCase(nil)
                    }
                }

                Section {
                    Button {
                        commitReschedule()
                    } label: {
                        Text(sameSlotAsOriginal ? "恢复原安排" : "确认调课")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("调课 · \(draft.course.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                guard !didInit else { return }
                didInit = true
                sourceWeek = draft.sourceWeek
                newRoom = draft.initialRoom.isEmpty ? draft.course.room : draft.initialRoom
            }
        }
    }

    private func commitReschedule() {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let existing = container.liveSnapshot.exceptions.first {
            $0.courseId == draft.course.id && $0.week == sourceWeek
        }
        let trimmedRoom = newRoom.trimmingCharacters(in: .whitespacesAndNewlines)
        let roomUnchanged = trimmedRoom.isEmpty || trimmedRoom == draft.course.room

        // Smart same-as-original handling matching Android ReschedulePanel
        if sameSlotAsOriginal && roomUnchanged {
            if let existing {
                let cs = ChangeSet(
                    description: "恢复第 \(sourceWeek) 周「\(draft.course.name)」原安排",
                    source: .MANUAL,
                    createdAt: nowMillis,
                    changes: [.remove(before: .courseException(existing))]
                )
                Task {
                    let ok = await actions.commit(cs, label: "已恢复原安排")
                    if ok {
                        onConfirmed(sourceWeek)
                        dismiss()
                    }
                }
            } else {
                actions.showToast(message: "与原安排相同，未作修改")
                onConfirmed(sourceWeek)
                dismiss()
            }
            return
        }

        let ex = CourseException(
            id: existing?.id ?? UUID().uuidString.lowercased(),
            courseId: draft.course.id,
            week: sourceWeek,
            type: .RESCHEDULE,
            newWeek: draft.targetWeek,
            newDayOfWeek: draft.targetDayOfWeek,
            newStartPeriod: draft.targetStartPeriod,
            newEndPeriod: draft.targetEndPeriod,
            newRoom: trimmedRoom.isEmpty || trimmedRoom == draft.course.room ? nil : trimmedRoom,
            updatedAt: nowMillis
        )
        let change: Change =
            if let existing {
                .modify(before: .courseException(existing), after: .courseException(ex))
            } else {
                .add(after: .courseException(ex))
            }
        let summary =
            "第 \(draft.targetWeek) 周 \(TodayFormatters.weekdayLabel(draft.targetDayOfWeek)) 第\(draft.targetStartPeriod)–\(draft.targetEndPeriod)节"
        let cs = ChangeSet(
            description: "跨周调课「\(draft.course.name)」至\(summary)",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [change]
        )
        Task {
            let ok = await actions.commit(cs, label: "已调至\(summary)")
            if ok {
                onConfirmed(draft.targetWeek)
                dismiss()
            }
        }
    }
}

// MARK: - Sticky-Note Course Todo Badge (Wave 1 Theme Tokens)

private struct CourseStickyNoteTab: View {
    let count: Int
    let finished: Bool
    let simplifyMotion: Bool

    @Environment(\.gokeTheme) private var theme

    var body: some View {
        HStack(spacing: 1.5) {
            Image(systemName: "note.text")
                .font(.caption2.weight(.bold))
            Text("\(count)")
                .font(.caption2.weight(.bold))
                .monospacedDigit()
        }
        .dynamicTypeSize(...DynamicTypeSize.medium)
        .foregroundStyle(theme.stickyFg)
        .padding(.horizontal, 4)
        .padding(.vertical, 1.5)
        .background {
            RoundedRectangle(cornerRadius: GokeRadius.xs, style: .continuous)
                .fill(theme.stickyBg)
                .overlay {
                    RoundedRectangle(cornerRadius: GokeRadius.xs, style: .continuous)
                        .stroke(theme.stickyBorder, lineWidth: 0.5)
                }
        }
        .opacity(finished ? 0.78 : 1.0)
        .rotationEffect(.degrees(simplifyMotion ? 0 : -4))
        .accessibilityLabel("本节课关联 \(count) 项待办")
        .allowsHitTesting(false)
    }
}

// MARK: - Stacked Conflict Cluster Sheet (Android SlotSheet 1:1 Parity)

private struct TimetableStackedClusterSheet: View {
    let slots: [TimetableSlotFrame]
    let onSelectCourse: (CourseOccurrence) -> Void
    let onSelectEvent: (String) -> Void
    let onSelectTask: (String) -> Void

    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    private var sortedSlots: [TimetableSlotFrame] {
        slots.sorted { lhs, rhs in
            if lhs.startPeriod != rhs.startPeriod { return lhs.startPeriod < rhs.startPeriod }
            return lhs.laneIndex < rhs.laneIndex
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(sortedSlots) { slot in
                    switch slot.kind {
                    case .course(let occ):
                        let pair = theme.courseColor(index: occ.course.colorIndex)
                        let examDisplay = occ.course.isExam ? JxfwSyncMapper.splitExamDisplay(occ.course.name) : nil
                        let kindLabel = occ.course.isExam ? "考试" : (occ.course.isShift ? "排班" : "课程")
                        Button {
                            onSelectCourse(occ)
                        } label: {
                            HStack(spacing: GokeSpacing.sm) {
                                Image(systemName: "circle.fill")
                                    .font(GokeTypography.caption)
                                    .foregroundStyle(pair.foreground)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        if let examDisplay {
                                            Text(examDisplay.badgeShort)
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(pair.foreground)
                                        }
                                        Text(examDisplay?.title ?? occ.course.name)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(.primary)
                                    }
                                    Text(
                                        "\(occ.start.time.description)–\(occ.end.time.description) · \(kindLabel)\(occ.room.isEmpty ? "" : " · \(occ.room)")"
                                    )
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                }
                            }
                        }
                        .tint(.primary)

                    case .event(let ev):
                        let pair = theme.courseColor(index: ev.event.colorIndex)
                        Button {
                            onSelectEvent(ev.event.id)
                        } label: {
                            HStack(spacing: GokeSpacing.sm) {
                                Image(systemName: "circle.fill")
                                    .font(GokeTypography.caption)
                                    .foregroundStyle(pair.foreground)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ev.event.title)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(
                                        "\(ev.start.time.description)–\(ev.end.time.description) · 日程\(ev.event.location.isEmpty ? "" : " · \(ev.event.location)")"
                                    )
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                }
                            }
                        }
                        .tint(.primary)

                    case .taskBlock(let task, let start, let end):
                        let pair = theme.courseColor(index: slot.listColorIndex ?? 1)
                        Button {
                            onSelectTask(task.id)
                        } label: {
                            HStack(spacing: GokeSpacing.sm) {
                                Image(systemName: "circle.fill")
                                    .font(GokeTypography.caption)
                                    .foregroundStyle(pair.foreground)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(task.title)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .strikethrough(task.done)
                                    Text("\(start.time.description)–\(end.time.description) · 待办")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                        }
                        .tint(.primary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("同时段安排（\(slots.count) 项）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .gokeSheet(detents: Set([.medium, .large]))
    }
}

// MARK: - Scroll-Transparent Grid Touch Overlay

/// Pure UIKit tap + long-press-drag overlay for empty timetable grid slots.
///
/// SwiftUI's `.onTapGesture(coordinateSpace:)` + `LongPressGesture().sequenced(before: DragGesture())`
/// installs a `_UIHostingView` gesture recognizer (`cancelsTouchesInView = true`) that steals
/// horizontal/vertical pans from enclosing scroll views and pagers on iOS 17.
/// Native `UITapGestureRecognizer` and `UILongPressGestureRecognizer` with
/// `cancelsTouchesInView = false` and `delaysTouchesBegan = false` fail silently on any pan,
/// keeping grid scrolling and horizontal week swiping identical to the period rail.
private struct TimetableGridTouchOverlay: UIViewRepresentable {
    let onTap: (CGPoint) -> Void
    let onBoxSelectBegan: (CGPoint) -> Void
    let onBoxSelectChanged: (CGPoint, CGPoint) -> Void
    let onBoxSelectEnded: (CGPoint, CGPoint) -> Void
    let onBoxSelectCancelled: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = false

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = context.coordinator

        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPress.minimumPressDuration = 0.35
        longPress.allowableMovement = 8
        longPress.cancelsTouchesInView = false
        longPress.delaysTouchesBegan = false
        longPress.delaysTouchesEnded = false
        longPress.delegate = context.coordinator

        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(longPress)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: TimetableGridTouchOverlay
        private var boxStartPoint: CGPoint?
        private var didJustLongPress: Bool = false

        init(parent: TimetableGridTouchOverlay) {
            self.parent = parent
        }

        @objc func handleTap(_ gr: UITapGestureRecognizer) {
            guard gr.state == .ended else { return }
            if didJustLongPress {
                didJustLongPress = false
                return
            }
            parent.onTap(gr.location(in: gr.view))
        }

        @objc func handleLongPress(_ gr: UILongPressGestureRecognizer) {
            let point = gr.location(in: gr.view)
            switch gr.state {
            case .began:
                didJustLongPress = true
                boxStartPoint = point
                parent.onBoxSelectBegan(point)
            case .changed:
                let start = boxStartPoint ?? point
                parent.onBoxSelectChanged(start, point)
            case .ended:
                let start = boxStartPoint ?? point
                boxStartPoint = nil
                parent.onBoxSelectEnded(start, point)
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(250))
                    self?.didJustLongPress = false
                }
            case .cancelled, .failed:
                boxStartPoint = nil
                didJustLongPress = false
                parent.onBoxSelectCancelled()
            default:
                break
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}

// MARK: - TimetableQuickSettingsSheet

private struct TimetableQuickSettingsSheet: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.dismiss) private var dismiss

    @Binding var showWeekend: Bool
    let currentSemester: Semester?
    let onOpenPeriods: (String) -> Void
    let onOpenEditTimetable: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("显示选项") {
                    Toggle("显示周末", isOn: $showWeekend)

                    Toggle(
                        "显示教师",
                        isOn: Binding(
                            get: { settingsStore.settings.showTeacher },
                            set: { val in settingsStore.update { $0.showTeacher = val } }
                        )
                    )

                    Toggle(
                        "周一开头",
                        isOn: Binding(
                            get: { settingsStore.settings.weekStartsMonday },
                            set: { val in settingsStore.update { $0.weekStartsMonday = val } }
                        )
                    )
                }

                Section("课表与作息") {
                    if let current = currentSemester {
                        Button {
                            onOpenPeriods(current.id)
                        } label: {
                            LabeledContent {
                                Text("\(current.periods.count) 节")
                                    .monospacedDigit()
                            } label: {
                                Label("节次时间", systemImage: "clock")
                            }
                        }
                    }

                    Button {
                        onOpenEditTimetable()
                    } label: {
                        Label("编辑课表与学期管理", systemImage: "pencil")
                    }
                }
            }
            .navigationTitle("课表设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
            .onChange(of: settingsStore.settings) { _, _ in
                actions.refreshSideEffects(snapshot: container.liveSnapshot, triggerSync: false)
            }
        }
    }
}

// MARK: - TimetableSwitcherSheet

private struct TimetableSwitcherSheet: View {
    let viewedSemesterId: String?
    let primarySemesterId: String?
    let onSelect: (Semester) -> Void
    let onCreatePersonal: () -> Void
    let onCreateReference: () -> Void
    let onEditSemester: (Semester) -> Void
    let onManageAll: () -> Void

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var promoteTarget: Semester?
    @State private var deleteTarget: Semester?

    private var live: AppSnapshot {
        container.liveSnapshot
    }

    private var sortedSemesters: [Semester] {
        live.semesters.sorted { lhs, rhs in
            let lRank = lhs.id == primarySemesterId ? 0 : (lhs.isReference ? 2 : 1)
            let rRank = rhs.id == primarySemesterId ? 0 : (rhs.isReference ? 2 : 1)
            if lRank != rRank { return lRank < rRank }
            if lhs.week1Monday != rhs.week1Monday { return lhs.week1Monday > rhs.week1Monday }
            return lhs.name < rhs.name
        }
    }

    private func courseCount(for semesterId: String) -> Int {
        Set(live.courses.filter { $0.semesterId == semesterId }.map(\.name)).count
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(sortedSemesters) { sem in
                        switcherRow(sem)
                    }
                } footer: {
                    Text("点按任意课表立即切换查看，不会修改全局主课表。参考课表仅用于对照浏览，不影响今日、提醒、小组件与教务同步。")
                }

                Section {
                    Button {
                        dismiss()
                        onCreateReference()
                    } label: {
                        Label("新建参考课表", systemImage: "person.2.crop.square.stack")
                    }

                    Button {
                        dismiss()
                        onCreatePersonal()
                    } label: {
                        Label("新建个人课表", systemImage: "calendar.badge.plus")
                    }

                    Button {
                        dismiss()
                        onManageAll()
                    } label: {
                        Label("管理全部学期与课程", systemImage: "slider.horizontal.3")
                    }
                }
            }
            .navigationTitle("切换课表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .confirmationDialog(
                "将「\(promoteTarget?.name ?? "")」设为主课表？",
                isPresented: Binding(
                    get: { promoteTarget != nil },
                    set: { if !$0 { promoteTarget = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("设为主课表") {
                    if let target = promoteTarget {
                        promoteToPrimary(target)
                    }
                    promoteTarget = nil
                }
                Button("取消", role: .cancel) {
                    promoteTarget = nil
                }
            } message: {
                Text("今日视图、提醒、小组件与教务同步将跟随此主课表。")
            }
            .confirmationDialog(
                "删除课表「\(deleteTarget?.name ?? "")」？",
                isPresented: Binding(
                    get: { deleteTarget != nil },
                    set: { if !$0 { deleteTarget = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("移入回收站", role: .destructive) {
                    if let target = deleteTarget {
                        Task { _ = await actions.deleteSemester(target) }
                    }
                    deleteTarget = nil
                }
                Button("取消", role: .cancel) {
                    deleteTarget = nil
                }
            } message: {
                Text("该课表及其下所有课程记录将一并移入回收站，可在回收站恢复。")
            }
        }
    }

    private func switcherRow(_ sem: Semester) -> some View {
        let isPrimary = sem.id == primarySemesterId && !sem.isReference
        let isViewed = sem.id == viewedSemesterId
        let count = courseCount(for: sem.id)
        let dotColor =
            sem.accentColorIndex.map { theme.courseColor(index: $0).foreground }
            ?? (sem.isReference ? theme.muted : theme.accent)

        return HStack(spacing: GokeSpacing.sm) {
            Button {
                onSelect(sem)
                dismiss()
            } label: {
                HStack(spacing: GokeSpacing.sm) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 10, height: 10)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(sem.name)
                                .font(.body.weight(isViewed ? .semibold : .regular))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            if isPrimary {
                                Text("主课表")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(theme.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(theme.accentContainer.opacity(0.85)))
                            } else if sem.isReference {
                                Text("参考")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(theme.muted)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(theme.outlineVariant.opacity(0.45)))
                            } else {
                                Text("归档")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(theme.outlineVariant.opacity(0.3)))
                            }
                        }

                        Text("第 1 周起 \(sem.week1Monday.description) · 共 \(sem.totalWeeks) 周 · \(count) 门课")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if isViewed {
                        Image(systemName: "checkmark")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(theme.accent)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                if !sem.isReference && !isPrimary {
                    Button("设为主课表", systemImage: "star.circle") {
                        promoteTarget = sem
                    }
                }
                if sem.isReference {
                    Button("转为个人课表", systemImage: "person.crop.circle") {
                        toggleReference(sem, toReference: false)
                    }
                } else if !isPrimary {
                    Button("标记为参考课表", systemImage: "person.2") {
                        toggleReference(sem, toReference: true)
                    }
                }
                Button("编辑课表", systemImage: "pencil") {
                    dismiss()
                    onEditSemester(sem)
                }
                if sortedSemesters.count > 1 {
                    Divider()
                    Button("删除课表", systemImage: "trash", role: .destructive) {
                        deleteTarget = sem
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多操作")
        }
    }

    private func promoteToPrimary(_ target: Semester) {
        guard !target.isReference else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var changes: [Change] = []
        for sem in live.semesters {
            let shouldBeCurrent = sem.id == target.id
            if sem.isCurrent != shouldBeCurrent {
                var updated = sem
                updated.isCurrent = shouldBeCurrent
                updated.updatedAt = nowMillis
                changes.append(.modify(before: .semester(sem), after: .semester(updated)))
            }
        }
        guard !changes.isEmpty else { return }
        let cs = ChangeSet(
            description: "设「\(target.name)」为主课表",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task { _ = await actions.commit(cs, label: "已设「\(target.name)」为主课表") }
    }

    private func toggleReference(_ target: Semester, toReference: Bool) {
        guard target.isReference != toReference else { return }
        if toReference && target.id == primarySemesterId { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var updated = target
        updated.isReference = toReference
        if toReference {
            updated.isCurrent = false
        }
        updated.updatedAt = nowMillis
        let label = toReference ? "已将「\(target.name)」标记为参考课表" : "已将「\(target.name)」转为个人课表"
        let cs = ChangeSet(
            description: label,
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.modify(before: .semester(target), after: .semester(updated))]
        )
        Task { _ = await actions.commit(cs, label: label) }
    }
}

// MARK: - Cancelled Week & Ghost Recovery Sheets

private func cancelledSlotMetaText(_ item: CancelledCourseOccurrence) -> String {
    let dayNames = ["", "周一", "周二", "周三", "周四", "周五", "周六", "周日"]
    let dayText = (1...7).contains(item.course.dayOfWeek) ? dayNames[item.course.dayOfWeek] : ""
    let periodText =
        item.startPeriod == item.endPeriod
        ? "第 \(item.startPeriod) 节"
        : "第 \(item.startPeriod)-\(item.endPeriod) 节"
    let base = dayText.isEmpty ? periodText : "\(dayText) \(periodText)"
    return item.room.isEmpty ? base : "\(base) · \(item.room)"
}

private struct CancelledWeekSheet: View {
    let week: Int
    let items: [CancelledCourseOccurrence]
    let onRestore: (CancelledCourseOccurrence) -> Void
    let onOpenCourseDetail: (CancelledCourseOccurrence) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.gokeTheme) private var theme

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.course.name)
                                    .font(.headline)
                                    .foregroundStyle(theme.ink)
                                Text(cancelledSlotMetaText(item))
                                    .font(.subheadline)
                                    .foregroundStyle(theme.muted)
                                    .monospacedDigit()
                            }
                            HStack(spacing: 10) {
                                Button("恢复上课") {
                                    onRestore(item)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                Button("课程详情") {
                                    onOpenCourseDetail(item)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                } footer: {
                    Text("点击即可一键恢复原排课，恢复后仍可撤销。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("第 \(week) 周已停课")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

private struct CancelledGhostSheet: View {
    let item: CancelledCourseOccurrence
    let onRestore: () -> Void
    let onOpenCourseDetail: () -> Void
    let onAddNewAtSlot: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.gokeTheme) private var theme

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.course.name)
                            .font(.headline)
                            .foregroundStyle(theme.ink)
                        Text("第 \(item.week) 周已停课 · \(cancelledSlotMetaText(item))")
                            .font(.subheadline)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    Button {
                        onRestore()
                    } label: {
                        Label("恢复第 \(item.week) 周上课", systemImage: "arrow.uturn.backward")
                            .monospacedDigit()
                    }
                    .tint(theme.accent)

                    Button {
                        onOpenCourseDetail()
                    } label: {
                        Label("课程详情", systemImage: "info.circle")
                    }

                    Button {
                        onAddNewAtSlot()
                    } label: {
                        Label("在此节次新建", systemImage: "plus.circle")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("已停课节次")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
