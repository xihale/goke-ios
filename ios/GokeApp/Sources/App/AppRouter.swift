import Foundation
import GokeCore
import Observation
import SwiftUI

/// Persistent root tabs matching Android's 5-tab navigation shell.
enum GokeTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case today
    case timetable
    case calendar
    case todo
    case me

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: "今日"
        case .timetable: "课表"
        case .calendar: "日历"
        case .todo: "待办"
        case .me: "我的"
        }
    }

    var systemImage: String {
        switch self {
        case .today: "sun.max"
        case .timetable: "tablecells"
        case .calendar: "calendar"
        case .todo: "checkmark.circle"
        case .me: "person"
        }
    }
}

/// Typed navigation destinations pushed onto each tab's `NavigationPath`.
enum GokeRoute: Hashable, Sendable {
    case editTimetable(semesterId: String? = nil)
    case periods(semesterId: String? = nil)
    case courseDetail(courseId: String, zoomSourceId: String? = nil)
    case courseEdit(courseId: String? = nil, semesterId: String? = nil)
    case todoEdit(
        taskId: String? = nil,
        initialTitle: String? = nil,
        initialDate: LocalDate? = nil,
        courseId: String? = nil
    )
    case eventEdit(eventId: String? = nil, initialDate: LocalDate? = nil, initialKind: EventKind = .NORMAL)
    /// `returnToCaller` 为 true 时仅登录教务并返回调用页，不拉取课表或切换到课表 Tab。
    case jxfw(returnToCaller: Bool = false)
    case jxfwNotices
    case courseSelection
    case exams
    case countdowns(openCreate: Bool = false)
    case grades
    /// 教评页；`courseName` 非空表示从成绩页「去评教」跳进来，命中唯一同名课程时由教评页直接打开问卷。
    case evaluation(courseName: String? = nil)
    case physicalTest
    case erke
    case classrooms
    case hotWater(autoToggle: Bool = false)
    case hotWaterBills
    case workStudy
    case repair
    case showSms
    case calendarSync
    case dataManagement
    case importFile(url: URL? = nil, targetSemesterId: String? = nil)
    case shareImport(initialInput: String? = nil, targetSemesterId: String? = nil)
    case trash
    case history
    case reliability
    case appearance
    case timetableStyle
    case preferences
    case reminders
    case faq(initialArticleId: String? = nil, initialCategory: String? = nil)
    case about
    case focusTimer(taskId: String? = nil)
    case focusStats
}

/// Modal sheets presented from the root shell regardless of active tab.
enum GokeSheet: Identifiable, Hashable, Sendable {
    case quickAdd(initialText: String? = nil, initialDate: LocalDate? = nil)
    case batchAdd(lines: [String])
    case courseEdit(courseId: String? = nil, semesterId: String? = nil)
    case todoEdit(
        taskId: String? = nil,
        initialTitle: String? = nil,
        initialDate: LocalDate? = nil,
        courseId: String? = nil,
        draft: TodoEditDraft? = nil
    )
    case eventEdit(
        eventId: String? = nil,
        initialDate: LocalDate? = nil,
        initialKind: EventKind = .NORMAL,
        draft: EventEditDraft? = nil
    )
    case morningTidy
    case rescheduleTask(taskId: String)
    case importFile(url: URL)
    case shareImport(initialInput: String? = nil)
    case timetableExport(semesterId: String? = nil)
    case globalSearch

    var id: String {
        switch self {
        case .quickAdd(let text, let date):
            "quickAdd:\(text ?? ""):\(date?.description ?? "")"
        case .batchAdd(let lines):
            "batchAdd:\(lines.count):\(lines.first ?? "")"
        case .courseEdit(let courseId, let semesterId):
            "courseEdit:\(courseId ?? "new"):\(semesterId ?? "")"
        case .todoEdit(let taskId, let title, let date, let courseId, let draft):
            "todoEdit:\(taskId ?? "new"):\(title ?? ""):\(date?.description ?? ""):\(courseId ?? ""):\(draft?.id.uuidString ?? "")"
        case .eventEdit(let eventId, let date, let initialKind, let draft):
            "eventEdit:\(eventId ?? "new"):\(date?.description ?? ""):\(initialKind.rawValue):\(draft?.id.uuidString ?? "")"
        case .morningTidy:
            "morningTidy"
        case .rescheduleTask(let taskId):
            "rescheduleTask:\(taskId)"
        case .importFile(let url):
            "importFile:\(url.absoluteString)"
        case .shareImport(let initialInput):
            "shareImport:\(initialInput ?? "")"
        case .timetableExport(let semesterId):
            "timetableExport:\(semesterId ?? "")"
        case .globalSearch:
            "globalSearch"
        }
    }
}

/// Optional placement context carried alongside `GokeSheet.quickAdd` without changing
/// the `.quickAdd(initialText:initialDate:)` enum arity.
struct QuickAddContext: Equatable, Hashable, Sendable {
    var defaultStartDate: LocalDate?
    var defaultDueDate: LocalDate?
    var defaultBucket: TaskBucket?
    var defaultQuadrant: MatrixQuadrant?
    var defaultListId: String?
    var defaultBlockStart: LocalDateTime?
    var defaultBlockMinutes: Int?

    init(
        defaultStartDate: LocalDate? = nil,
        defaultDueDate: LocalDate? = nil,
        defaultBucket: TaskBucket? = nil,
        defaultQuadrant: MatrixQuadrant? = nil,
        defaultListId: String? = nil,
        defaultBlockStart: LocalDateTime? = nil,
        defaultBlockMinutes: Int? = nil
    ) {
        self.defaultStartDate = defaultStartDate
        self.defaultDueDate = defaultDueDate
        self.defaultBucket = defaultBucket
        self.defaultQuadrant = defaultQuadrant
        self.defaultListId = defaultListId
        self.defaultBlockStart = defaultBlockStart
        self.defaultBlockMinutes = defaultBlockMinutes
    }
}

/// Main-actor observable navigation router owning the 5 root tabs, per-tab `NavigationPath`s,
/// global modal sheet presentation, `goke://` deep-link routing, and `GokeIntentBridge` observation.
@MainActor
@Observable
public final class AppRouter {
    var selectedTab: GokeTab

    /// 仅登录模式教务认证成功返回后自增，供原校园工具页重新获得焦点时自动刷新。
    var jxfwAuthTick: Int = 0

    var todayPath = NavigationPath()
    var timetablePath = NavigationPath()
    var calendarPath = NavigationPath()
    var todoPath = NavigationPath()
    var mePath = NavigationPath()

    var activeSheet: GokeSheet?
    var pendingSheetAfterDismiss: GokeSheet?
    var quickAddContext: QuickAddContext?

    /// Incremented whenever the user re-taps an already-selected root tab at depth 0 (scroll-to-top / jump-to-today).
    private(set) var reselectCounts: [GokeTab: Int] = [:]

    /// Deep-link hints consumed by Timetable / Calendar screens when opened with explicit query parameters.
    var requestedTimetableWeek: Int?
    var requestedCalendarDate: LocalDate?

    /// Course ID and optional source week handed off to `TimetableView` to enter cross-week grid reschedule-picking mode.
    var pendingRescheduleCourseId: String?
    var pendingRescheduleSourceWeek: Int?

    /// Parsed shift preview session handed off to `TimetableView` to enter live shift preview mode.
    var pendingShiftPreview: ShiftPreviewSession?

    @ObservationIgnored private nonisolated(unsafe) var intentObserverTask: Task<Void, Never>?

    init(initialTab: GokeTab = .timetable) {
        self.selectedTab = initialTab
    }

    deinit {
        intentObserverTask?.cancel()
    }

    // MARK: - Tab & Path Operations

    func path(for tab: GokeTab) -> NavigationPath {
        switch tab {
        case .today: todayPath
        case .timetable: timetablePath
        case .calendar: calendarPath
        case .todo: todoPath
        case .me: mePath
        }
    }

    func setPath(_ path: NavigationPath, for tab: GokeTab) {
        switch tab {
        case .today: todayPath = path
        case .timetable: timetablePath = path
        case .calendar: calendarPath = path
        case .todo: todoPath = path
        case .me: mePath = path
        }
    }

    func pathBinding(for tab: GokeTab) -> Binding<NavigationPath> {
        Binding(
            get: { self.path(for: tab) },
            set: { self.setPath($0, for: tab) }
        )
    }

    func isAtRoot(_ tab: GokeTab) -> Bool {
        path(for: tab).isEmpty
    }

    func reselectCount(for tab: GokeTab) -> Int {
        reselectCounts[tab, default: 0]
    }

    func selectTab(_ tab: GokeTab, popToRoot shouldPopToRoot: Bool = false) {
        if selectedTab == tab {
            if !isAtRoot(tab) {
                popToRoot(in: tab)
            } else {
                reselectCounts[tab, default: 0] += 1
            }
            return
        }
        selectedTab = tab
        if shouldPopToRoot {
            popToRoot(in: tab)
        }
    }

    func handleTabReselect(_ tab: GokeTab) {
        if !isAtRoot(tab) {
            popToRoot(in: tab)
        } else {
            reselectCounts[tab, default: 0] += 1
        }
    }

    func push(_ route: GokeRoute, in tab: GokeTab? = nil) {
        let targetTab = tab ?? selectedTab
        if selectedTab != targetTab {
            selectedTab = targetTab
        }
        var current = path(for: targetTab)
        current.append(route)
        setPath(current, for: targetTab)
    }

    /// Atomically replaces the navigation stack for `tab` with `routes` in a single `NavigationPath`
    /// update, avoiding SwiftUI/UIKit pop-then-push transition races during deep-link routing.
    func setRoutes(_ routes: [GokeRoute], in tab: GokeTab) {
        if selectedTab != tab {
            selectedTab = tab
        }
        var next = NavigationPath()
        for route in routes {
            next.append(route)
        }
        setPath(next, for: tab)
    }

    /// Pushes `CourseDetailView` onto `tab` (or `selectedTab`) with an optional disambiguated
    /// `zoomSourceId` for `.matchedTransitionSource` -> `.navigationTransition(.zoom)` handoff.
    func pushCourseDetail(id: String, zoomSourceId: String? = nil, in tab: GokeTab? = nil) {
        push(.courseDetail(courseId: id, zoomSourceId: zoomSourceId), in: tab)
    }

    func pop(in tab: GokeTab? = nil) {
        let targetTab = tab ?? selectedTab
        var current = path(for: targetTab)
        guard !current.isEmpty else { return }
        current.removeLast()
        setPath(current, for: targetTab)
    }

    func popToRoot(in tab: GokeTab? = nil) {
        let targetTab = tab ?? selectedTab
        var current = path(for: targetTab)
        guard !current.isEmpty else { return }
        current.removeLast(current.count)
        setPath(current, for: targetTab)
    }

    /// Switches to the Timetable tab (popping to root so the grid is visible) and queues `courseId`
    /// (with optional `preferredSourceWeek`) for interactive cross-week reschedule slot picking.
    func startTimetableReschedulePicking(courseId: String, preferredSourceWeek: Int? = nil) {
        pendingRescheduleCourseId = courseId
        pendingRescheduleSourceWeek = preferredSourceWeek
        if let preferredSourceWeek {
            requestedTimetableWeek = preferredSourceWeek
        }
        activeSheet = nil
        selectTab(.timetable, popToRoot: true)
    }

    /// Consumes and clears pending reschedule picking parameters once `TimetableView` enters picking mode.
    @discardableResult
    func consumePendingRescheduleRequest() -> (courseId: String, preferredSourceWeek: Int?)? {
        guard let id = pendingRescheduleCourseId else { return nil }
        let week = pendingRescheduleSourceWeek
        pendingRescheduleCourseId = nil
        pendingRescheduleSourceWeek = nil
        return (id, week)
    }

    /// Consumes and clears `pendingRescheduleCourseId` once `TimetableView` enters picking mode.
    @discardableResult
    func consumePendingRescheduleCourseId() -> String? {
        consumePendingRescheduleRequest()?.courseId
    }

    /// Switches to the Timetable tab (popping to root so the grid is visible) and queues `session`
    /// for live shift import preview on `TimetableView`.
    func startTimetableShiftPreview(_ session: ShiftPreviewSession) {
        pendingShiftPreview = session
        activeSheet = nil
        selectTab(.timetable, popToRoot: true)
    }

    /// Consumes and clears `pendingShiftPreview` once `TimetableView` activates live shift preview.
    @discardableResult
    func consumePendingShiftPreview() -> ShiftPreviewSession? {
        guard let session = pendingShiftPreview else { return nil }
        pendingShiftPreview = nil
        return session
    }

    // MARK: - Sheet Presentation

    func present(_ sheet: GokeSheet) {
        quickAddContext = nil
        activeSheet = sheet
    }

    func presentGlobalSearch() {
        present(.globalSearch)
    }

    func dismissAndPresent(_ sheet: GokeSheet) {
        pendingSheetAfterDismiss = sheet
        dismissSheet()
    }

    /// Presents the native QuickAdd sheet with rich default placement context.
    func presentQuickAdd(
        initialText: String? = nil,
        anchorDate: LocalDate? = nil,
        defaultStartDate: LocalDate? = nil,
        defaultDueDate: LocalDate? = nil,
        defaultBucket: TaskBucket? = nil,
        defaultQuadrant: MatrixQuadrant? = nil,
        defaultListId: String? = nil,
        defaultBlockStart: LocalDateTime? = nil,
        defaultBlockMinutes: Int? = nil
    ) {
        quickAddContext = QuickAddContext(
            defaultStartDate: defaultStartDate,
            defaultDueDate: defaultDueDate,
            defaultBucket: defaultBucket,
            defaultQuadrant: defaultQuadrant,
            defaultListId: defaultListId,
            defaultBlockStart: defaultBlockStart,
            defaultBlockMinutes: defaultBlockMinutes
        )
        activeSheet = .quickAdd(
            initialText: initialText,
            initialDate: defaultDueDate ?? defaultBlockStart?.date ?? anchorDate ?? defaultStartDate
        )
    }

    func dismissSheet() {
        activeSheet = nil
        quickAddContext = nil
    }

    /// Dismisses any active import sheet, clears the source navigation stack, and lands on the Timetable tab root.
    func finishTimetableImport() {
        let sourceTab = selectedTab
        dismissSheet()
        if sourceTab != .timetable {
            popToRoot(in: sourceTab)
        }
        selectTab(.timetable, popToRoot: true)
    }

    var sheetBinding: Binding<GokeSheet?> {
        Binding(
            get: { self.activeSheet },
            set: { next in
                self.activeSheet = next
                if next == nil {
                    self.quickAddContext = nil
                }
            }
        )
    }

    // MARK: - Deep-Link & Shortcut Routing

    /// Routes `goke://` custom URLs and local file URLs (`.ics`, `.json`, `.xlsx`) to the right tab, route, or sheet.
    @discardableResult
    func handleDeepLink(_ url: URL) -> Bool {
        if url.isFileURL {
            present(.importFile(url: url))
            return true
        }

        guard url.scheme?.lowercased() == "goke" else {
            return false
        }

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let host = (url.host ?? "").lowercased()
        let pathSegments = url.pathComponents.filter { $0 != "/" }

        func queryValue(_ name: String) -> String? {
            components?.queryItems?
                .first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?
                .value
        }

        let targetId = queryValue("id") ?? pathSegments.first

        switch host {
        case "today", "":
            selectTab(.today, popToRoot: true)
            return true

        case "timetable", "schedule":
            selectTab(.timetable, popToRoot: true)
            if let weekStr = queryValue("week"), let week = Int(weekStr), week > 0 {
                requestedTimetableWeek = week
            }
            return true

        case "share":
            selectTab(.timetable, popToRoot: false)
            present(.shareImport(initialInput: url.absoluteString))
            return true

        case "timetable-style", "timetablestyle":
            setRoutes([.timetableStyle], in: .timetable)
            return true

        case "calendar":
            selectTab(.calendar, popToRoot: true)
            if let dateStr = queryValue("date"), let date = LocalDate.parse(dateStr) {
                requestedCalendarDate = date
            }
            return true

        case "todo":
            selectTab(.todo, popToRoot: true)
            if let id = targetId, !id.isEmpty {
                if id.lowercased() == "new" {
                    let parsedDate = queryValue("date").flatMap(LocalDate.parse)
                    present(
                        .todoEdit(
                            taskId: nil,
                            initialTitle: queryValue("title"),
                            initialDate: parsedDate,
                            courseId: queryValue("courseId")
                        ))
                } else {
                    present(.todoEdit(taskId: id))
                }
            }
            return true

        case "task":
            selectTab(.todo, popToRoot: false)
            if let id = targetId, !id.isEmpty {
                if id.lowercased() == "new" {
                    let parsedDate = queryValue("date").flatMap(LocalDate.parse)
                    present(
                        .todoEdit(
                            taskId: nil,
                            initialTitle: queryValue("title"),
                            initialDate: parsedDate,
                            courseId: queryValue("courseId")
                        ))
                } else {
                    present(.todoEdit(taskId: id))
                }
            } else {
                present(.quickAdd())
            }
            return true

        case "course":
            selectTab(.timetable, popToRoot: false)
            if let id = targetId, !id.isEmpty {
                push(.courseDetail(courseId: id), in: .timetable)
            }
            return true

        case "event":
            selectTab(.calendar, popToRoot: false)
            present(.eventEdit(eventId: targetId))
            return true

        case "focus":
            selectTab(.todo, popToRoot: false)
            push(.focusTimer(taskId: targetId), in: .todo)
            return true

        case "add", "quickadd":
            let parsedDate = queryValue("date").flatMap(LocalDate.parse)
            if let rawText = queryValue("text") {
                let rawLines =
                    rawText
                    .components(separatedBy: .newlines)
                    .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                if rawLines.count > 1 {
                    selectTab(.todo, popToRoot: false)
                    present(.batchAdd(lines: rawLines))
                } else {
                    present(
                        .quickAdd(
                            initialText: rawLines.first?.trimmingCharacters(in: .whitespacesAndNewlines),
                            initialDate: parsedDate
                        ))
                }
            } else {
                present(.quickAdd(initialDate: parsedDate))
            }
            return true

        case "jxfw":
            setRoutes([.jxfw()], in: .me)
            return true

        case "notices", "jxfwnotices":
            setRoutes([.jxfwNotices], in: .me)
            return true

        case "xsxk", "courseselection":
            setRoutes([.courseSelection], in: .me)
            return true

        case "exams", "exam":
            setRoutes([.exams], in: .me)
            return true

        case "countdowns", "countdown":
            let createRaw = queryValue("create")?.lowercased()
            let shouldCreate = createRaw == "1" || createRaw == "true"
            setRoutes([.countdowns(openCreate: shouldCreate)], in: .me)
            return true

        case "grades":
            setRoutes([.grades], in: .me)
            return true

        case "tzcs", "physicaltest":
            setRoutes([.physicalTest], in: .me)
            return true

        case "erke", "secondclassroom":
            setRoutes([.erke], in: .me)
            return true

        case "repair", "hqgl":
            setRoutes([.repair], in: .me)
            return true

        case "show", "showsms", "show-sms":
            setRoutes([.showSms], in: .me)
            return true

        case "classrooms", "jwcwx":
            setRoutes([.classrooms], in: .me)
            return true

        case "hotwater":
            let isBills = pathSegments.first?.lowercased() == "bills"
            let shouldToggle = queryValue("action")?.lowercased() == "toggle"
            if isBills {
                setRoutes([.hotWater(autoToggle: false), .hotWaterBills], in: .me)
            } else {
                setRoutes([.hotWater(autoToggle: shouldToggle)], in: .me)
            }
            return true

        case "appearance", "preferences", "prefs":
            setRoutes([.preferences], in: .me)
            return true

        case "me", "settings":
            selectTab(.me, popToRoot: true)
            return true

        case "search":
            presentGlobalSearch()
            return true

        default:
            return false
        }
    }

    /// Handles iOS Home Screen Quick Action shortcut item identifiers declared in `Info.plist`.
    @discardableResult
    func handleShortcutItemType(_ type: String) -> Bool {
        switch type {
        case "app.goke.ios.shortcut.add":
            present(.quickAdd())
            return true
        case "app.goke.ios.shortcut.today":
            selectTab(.today, popToRoot: true)
            return true
        default:
            return false
        }
    }

    // MARK: - AppIntents Bridge Observation

    /// Consumes any queued tab request from `GokeIntentBridge` and observes future `.gokeIntentDidRequestTab` posts.
    func startObservingIntentBridge(_ bridge: GokeIntentBridge = .shared) {
        consumePendingIntentTab(from: bridge)
        intentObserverTask?.cancel()
        intentObserverTask = Task.detached(priority: .userInitiated) { [weak self, weak bridge] in
            for await _ in NotificationCenter.default.notifications(named: .gokeIntentDidRequestTab) {
                guard !Task.isCancelled else { break }
                await MainActor.run {
                    if let bridge {
                        self?.consumePendingIntentTab(from: bridge)
                    }
                }
            }
        }
    }

    func stopObservingIntentBridge() {
        intentObserverTask?.cancel()
        intentObserverTask = nil
    }

    func consumePendingIntentTab(from bridge: GokeIntentBridge = .shared) {
        guard let rawTab = bridge.consumePendingTab() else { return }
        applyIntentTab(rawTab)
    }

    private func applyIntentTab(_ rawValue: String) {
        guard let tab = GokeTab(rawValue: rawValue.lowercased()) else { return }
        selectTab(tab, popToRoot: false)
    }
}

// MARK: - Zoom Transition Environment Key

private struct GokeZoomNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    /// Per-tab `NavigationStack` namespace used by `.matchedTransitionSource` and `.navigationTransition(.zoom)`.
    var gokeZoomNamespace: Namespace.ID? {
        get { self[GokeZoomNamespaceKey.self] }
        set { self[GokeZoomNamespaceKey.self] = newValue }
    }
}
