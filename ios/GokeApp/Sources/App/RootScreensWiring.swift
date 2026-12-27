import Foundation
import GokeCore
import GokeShared
import SwiftUI

/// Concrete screen factory wiring all 5 root tabs, 25 `GokeRoute` destinations,
/// and 9 `GokeSheet` modals directly into `RootTabView` with zero `AnyView` type erasure
/// and named destination/sheet wrapper views to avoid leaking huge `_ConditionalContent` typerefs.
@MainActor
struct GokeRootScreensWiring {
    init() {}

    // MARK: - 5 Root Tabs

    @ViewBuilder
    func makeTodayView() -> TodayView {
        TodayView()
    }

    @ViewBuilder
    func makeTimetableView() -> TimetableView {
        TimetableView()
    }

    @ViewBuilder
    func makeCalendarView() -> CalendarView {
        CalendarView()
    }

    @ViewBuilder
    func makeTodoView() -> TodoView {
        TodoView()
    }

    @ViewBuilder
    func makeMeView() -> MeView {
        MeView()
    }

    // MARK: - Typed Navigation Destinations & Global Modal Sheets

    func makeRouteDestination(for route: GokeRoute) -> GokeRouteDestinationView {
        GokeRouteDestinationView(route: route)
    }

    func makeSheetContent(for sheet: GokeSheet) -> GokeSheetContentView {
        GokeSheetContentView(sheet: sheet)
    }
}

struct GokeRouteDestinationView: View {
    let route: GokeRoute

    /// Matched-transition source id for this route (features opt in with `gokeZoomSource(id:)`):
    /// `courseDetail` → explicit `zoomSourceId`, `todoEdit` → `"todo-<id>"`, `eventEdit` → `"event-<id>"`.
    private var zoomSourceId: String? {
        switch route {
        case .courseDetail(_, let zoomSourceId): zoomSourceId
        case .todoEdit(let taskId?, _, _, _): "todo-\(taskId)"
        case .eventEdit(let eventId?, _, _): "event-\(eventId)"
        default: nil
        }
    }

    var body: some View {
        destination
            .modifier(GokeZoomDestinationModifier(sourceId: zoomSourceId))
    }

    @ViewBuilder
    private var destination: some View {
        switch route {
        case .editTimetable(let semesterId):
            EditTimetableView(semesterId: semesterId)
        case .periods(let semesterId):
            PeriodsEditView(semesterId: semesterId)
        case .courseDetail(let courseId, _):
            CourseDetailView(courseId: courseId)
        case .courseEdit(let courseId, let semesterId):
            CourseEditView(courseId: courseId, semesterId: semesterId, isSheet: false)
        case .todoEdit(let taskId, let initialTitle, let initialDate, let courseId):
            TodoEditView(
                taskId: taskId,
                initialTitle: initialTitle,
                initialDate: initialDate,
                courseId: courseId,
                isSheet: false
            )
        case .eventEdit(let eventId, let initialDate, let initialKind):
            EventEditView(eventId: eventId, initialDate: initialDate, initialKind: initialKind, isSheet: false)
        case .jxfw(let returnToCaller):
            JxfwImportView(returnToCaller: returnToCaller)
        case .jxfwNotices:
            JxfwNoticesView()
        case .courseSelection:
            CourseSelectionView()
        case .exams:
            ExamsView()
        case .countdowns(let openCreate):
            CountdownsView(openCreateOnAppear: openCreate)
        case .grades:
            GradesView()
        case .evaluation(let courseName):
            JxfwEvaluationView(targetCourseName: courseName)
        case .physicalTest:
            PhysicalTestHubView()
        case .erke:
            ErkeView()
        case .classrooms:
            EmptyClassroomsView()
        case .hotWater(let autoToggle):
            HotWaterView(autoToggle: autoToggle)
        case .hotWaterBills:
            HotWaterBillsView()
        case .workStudy:
            WorkStudyView()
        case .repair:
            RepairView()
        case .showSms:
            ShowSmsView()
        case .calendarSync:
            CalendarSyncView()
        case .dataManagement:
            DataManagementView()
        case .importFile(let url, let targetSemesterId):
            ImportFileView(initialURL: url, targetSemesterId: targetSemesterId)
        case .shareImport(let initialInput, let targetSemesterId):
            ShareImportView(initialInput: initialInput, targetSemesterId: targetSemesterId)
        case .trash:
            TrashView()
        case .history:
            ChangeHistoryView()
        case .reliability:
            ReliabilityView()
        case .appearance, .preferences:
            PreferencesSettingsView()
        case .timetableStyle:
            TimetableStyleView()
        case .reminders:
            ReminderSettingsView()
        case .faq(let initialArticleId, let initialCategory):
            FaqView(initialArticleId: initialArticleId, initialCategory: initialCategory)
        case .about:
            AboutView()
        case .focusTimer(let taskId):
            FocusTimerView(initialTaskId: taskId)
        case .focusStats:
            FocusStatsView()
        }
    }
}

struct GokeSheetContentView: View {
    let sheet: GokeSheet

    @Environment(AppRouter.self) private var router

    var body: some View {
        switch sheet {
        case .quickAdd(let initialText, let initialDate):
            // Detents are owned by QuickAddSheet itself (hosted in the keyboard-docked overlay until Phase 2).
            QuickAddSheet(
                initialText: initialText,
                initialDate: initialDate,
                onOpenDetail: { draft in
                    router.present(.todoEdit(draft: draft))
                },
                onSwitchToEventEdit: { draft in
                    router.present(
                        .eventEdit(
                            initialDate: draft.start?.date,
                            initialKind: draft.kind,
                            draft: draft
                        )
                    )
                }
            )
        case .batchAdd(let lines):
            BatchAddSheet(lines: lines)
                .gokeSheet(detents: [.large])
        case .courseEdit(let courseId, let semesterId):
            CourseEditView(courseId: courseId, semesterId: semesterId, isSheet: true)
                .gokeSheet(detents: [.large])
        case .todoEdit(let taskId, let initialTitle, let initialDate, let courseId, let draft):
            TodoEditView(
                taskId: taskId,
                initialTitle: initialTitle,
                initialDate: initialDate,
                courseId: courseId,
                draft: draft,
                isSheet: true
            )
            .gokeSheet(detents: [.large])
        case .eventEdit(let eventId, let initialDate, let initialKind, let draft):
            EventEditView(
                eventId: eventId,
                initialDate: initialDate,
                initialKind: initialKind,
                draft: draft,
                isSheet: true
            )
            .gokeSheet(detents: [.large])
        case .morningTidy:
            MorningTidySheet()
                .gokeSheet(detents: [.medium, .large])
        case .rescheduleTask(let taskId):
            RescheduleTaskSheet(taskId: taskId)
                .gokeSheet(detents: [.medium, .large])
        case .importFile(let url):
            ImportFileSheetHost(url: url)
                .gokeSheet(detents: [.large])
        case .shareImport(let initialInput):
            ShareImportSheetHost(initialInput: initialInput)
                .gokeSheet(detents: [.large])
        case .timetableExport(let semesterId):
            TimetableExportSheet(semesterId: semesterId)
                .gokeSheet(detents: [.medium, .large])
        case .globalSearch:
            GlobalSearchSheet()
                .gokeSheet(detents: [.large])
        }
    }
}

private struct ImportFileSheetHost: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ImportFileView(initialURL: url)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") {
                            dismiss()
                        }
                    }
                }
        }
    }
}

private struct ShareImportSheetHost: View {
    let initialInput: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ShareImportView(initialInput: initialInput)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") {
                            dismiss()
                        }
                    }
                }
        }
    }
}

/// Applies `.navigationTransition(.zoom)` (iOS 18+) when a matching `gokeZoomSource(id:)` namespace exists.
/// Skipped under Reduce Motion / degraded performance / missing source id.
private struct GokeZoomDestinationModifier: ViewModifier {
    let sourceId: String?

    @Environment(\.gokeZoomNamespace) private var zoomNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.gokePerformance) private var performance

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *),
            let sourceId,
            let zoomNamespace,
            !reduceMotion,
            !performance.shouldDisableZoomTransitions
        {
            content.navigationTransition(.zoom(sourceID: sourceId, in: zoomNamespace))
        } else {
            content
        }
    }
}
