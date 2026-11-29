import Foundation
import GokeCore
import GokeShared
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

// MARK: - TodoEditDraft

/// Complete prefill draft transferred from `QuickAddSheet` ("打开详细编辑器") to `TodoEditView`.
struct TodoEditDraft: Identifiable, Sendable, Hashable {
    let id: UUID
    var title: String
    var due: LocalDateTime?
    var dueHasTime: Bool
    var startDate: LocalDate?
    var priority: Int
    var listId: String?
    var pendingListName: String?
    var courseId: String?
    var courseWeek: Int?
    var dueBeforeNextClass: Bool
    var tags: [String]
    var remindMinutesList: [Int]
    var remindPersistent: Bool
    var repeatRule: Recurrence?
    var blockStart: LocalDateTime?
    var blockMinutes: Int?

    init(
        id: UUID = UUID(),
        title: String = "",
        due: LocalDateTime? = nil,
        dueHasTime: Bool = false,
        startDate: LocalDate? = nil,
        priority: Int = 0,
        listId: String? = nil,
        pendingListName: String? = nil,
        courseId: String? = nil,
        courseWeek: Int? = nil,
        dueBeforeNextClass: Bool = false,
        tags: [String] = [],
        remindMinutesList: [Int] = [],
        remindPersistent: Bool = false,
        repeatRule: Recurrence? = nil,
        blockStart: LocalDateTime? = nil,
        blockMinutes: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.due = due
        self.dueHasTime = dueHasTime
        self.startDate = startDate
        self.priority = priority
        self.listId = listId
        self.pendingListName = pendingListName
        self.courseId = courseId
        self.courseWeek = courseWeek
        self.dueBeforeNextClass = dueBeforeNextClass
        self.tags = tags
        self.remindMinutesList = remindMinutesList
        self.remindPersistent = remindPersistent
        self.repeatRule = repeatRule
        self.blockStart = blockStart
        self.blockMinutes = blockMinutes
    }
}

// MARK: - Editor enums

private enum RepeatChoice: Hashable {
    case off
    case daily
    case weekdays
    case weekly
    case monthly
    case yearly
    case custom
}

private enum TodoEditFocusField: Hashable {
    case title
    case location
    case note
    case newSubtask
    case newTag
}

private struct ScheduleConflictItem: Identifiable, Hashable, Sendable {
    let id: String
    let date: LocalDate
    let title: String
    let timeRange: String
    let isCourse: Bool
}

// MARK: - Derived cache

/// Caches smart-title parsing, snapshot indices and 6-month conflict expansion between renders.
@MainActor
private final class TodoEditDerivedCacheBox {
    private struct ParseKey: Equatable {
        let title: String
        let nowMinute: LocalDateTime
        let config: QuickAddConfig
        let isUntouchedDatelessExisting: Bool
    }

    private struct ConflictKey: Equatable {
        let snapshotRevision: UInt64
        let taskId: String?
        let blockStart: LocalDateTime?
        let blockMinutes: Int?
        let repeatFreq: Freq?
        let repeatInterval: Int
        let repeatByDays: Set<Int>
        let repeatByMonths: Set<Int>
        let repeatUntil: LocalDate?
        let repeatCount: Int?
        let repeatExDates: Set<LocalDate>
    }

    private var cachedParseKey: ParseKey?
    private var cachedParsedTitle: QuickAddResult?
    private var cachedTokenSpans: [QuickTokenSpan] = []

    private var cachedSnapshotRevision: UInt64?
    private var cachedLists: [TaskList] = []
    private var cachedCourses: [Course] = []
    private var cachedExistingTags: [String] = []

    private var cachedConflictKey: ConflictKey?
    private var cachedConflicts: [ScheduleConflictItem] = []

    func parseTitle(
        _ title: String,
        nowMinute: LocalDateTime,
        config: QuickAddConfig,
        isUntouchedDatelessExisting: Bool
    ) -> (parsed: QuickAddResult, tokenSpans: [QuickTokenSpan]) {
        let key = ParseKey(
            title: title,
            nowMinute: nowMinute,
            config: config,
            isUntouchedDatelessExisting: isUntouchedDatelessExisting
        )
        if key == cachedParseKey, let cachedParsedTitle {
            return (cachedParsedTitle, cachedTokenSpans)
        }
        let parsed = QuickAddParser.parse(title, now: nowMinute, config: config)
        let spans = isUntouchedDatelessExisting
            ? []
            : QuickAddParser.tokenRanges(in: title, tokens: parsed.tokens)
        cachedParseKey = key
        cachedParsedTitle = parsed
        cachedTokenSpans = spans
        return (parsed, spans)
    }

    func snapshotIndices(
        revision: UInt64,
        live: AppSnapshot
    ) -> (lists: [TaskList], courses: [Course], existingTags: [String]) {
        if cachedSnapshotRevision == revision {
            return (cachedLists, cachedCourses, cachedExistingTags)
        }
        let lists = live.lists.sorted { $0.sort < $1.sort }
        let courses = TodoQuickHelpers.pickerCourses(
            from: live.courses,
            currentSemesterId: live.currentSemester?.id
        )
        let existingTags = Array(
            Set(
                live.tasks
                    .filter { $0.deletedAt == nil }
                    .flatMap(\.tags)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            )
        ).sorted().prefix(16).map { $0 }
        cachedSnapshotRevision = revision
        cachedLists = lists
        cachedCourses = courses
        cachedExistingTags = existingTags
        return (lists, courses, existingTags)
    }

    func conflicts(
        snapshotRevision: UInt64,
        taskId: String?,
        live: AppSnapshot,
        effectiveWhen: WhenPick?,
        repeatFreq: Freq?,
        repeatInterval: Int,
        repeatByDays: Set<Int>,
        repeatByMonths: Set<Int>,
        repeatUntil: LocalDate?,
        preservedRepeatCount: Int?,
        preservedRepeatExDates: Set<LocalDate>
    ) -> [ScheduleConflictItem] {
        guard let wp = effectiveWhen,
              let blockStartDT = wp.resolvedBlockStart,
              let duration = wp.resolvedBlockMinutes,
              duration > 0
        else {
            cachedConflictKey = nil
            cachedConflicts = []
            return []
        }

        let key = ConflictKey(
            snapshotRevision: snapshotRevision,
            taskId: taskId,
            blockStart: blockStartDT,
            blockMinutes: duration,
            repeatFreq: repeatFreq,
            repeatInterval: repeatInterval,
            repeatByDays: repeatByDays,
            repeatByMonths: repeatByMonths,
            repeatUntil: repeatUntil,
            repeatCount: preservedRepeatCount,
            repeatExDates: preservedRepeatExDates
        )
        if key == cachedConflictKey {
            return cachedConflicts
        }

        let anchor = blockStartDT.date
        let horizonEnd = repeatUntil ?? anchor.addingMonths(6)
        let myDates: [LocalDate]
        if let freq = repeatFreq {
            let rule = Recurrence(
                freq: freq,
                interval: max(1, repeatInterval),
                byDays: (freq == .WEEKLY || freq == .MONTHLY || freq == .YEARLY) ? repeatByDays : [],
                until: repeatUntil,
                count: preservedRepeatCount,
                exDates: preservedRepeatExDates,
                byMonths: freq == .YEARLY ? repeatByMonths : []
            )
            myDates = RecurrenceEngine.dates(rule: rule, anchor: anchor, from: anchor, to: horizonEnd)
        } else {
            myDates = [anchor]
        }

        guard let minDate = myDates.min(), let maxDate = myDates.max() else {
            cachedConflictKey = key
            cachedConflicts = []
            return []
        }

        let startMins = blockStartDT.time.hour * 60 + blockStartDT.time.minute
        let endMins = startMins + max(5, duration)
        let dateSet = Set(myDates)
        var results: [ScheduleConflictItem] = []

        if let semester = live.currentSemester {
            let occs = CourseExpander.occurrences(
                semester: semester,
                courses: live.courses,
                exceptions: live.exceptions,
                from: minDate,
                to: maxDate
            )
            for occ in occs where dateSet.contains(occ.date) {
                let cStart = occ.start.time.hour * 60 + occ.start.time.minute
                let cEnd = occ.end.time.hour * 60 + occ.end.time.minute
                if startMins < cEnd && endMins > cStart {
                    results.append(
                        ScheduleConflictItem(
                            id: "c:\(occ.id)",
                            date: occ.date,
                            title: occ.course.name,
                            timeRange: "\(TodoDateFormatter.hhmm(occ.start.time))–\(TodoDateFormatter.hhmm(occ.end.time))",
                            isCourse: true
                        )
                    )
                }
            }
        }

        for other in live.tasks where other.deletedAt == nil && !other.done && other.id != taskId {
            guard let bs = other.blockStart else { continue }
            let oStart = bs.time.hour * 60 + bs.time.minute
            let oEnd = oStart + max(5, other.blockMinutes ?? 30)
            guard startMins < oEnd && endMins > oStart else { continue }

            let otherDates: [LocalDate]
            if let otherRule = other.`repeat` {
                otherDates = RecurrenceEngine.dates(
                    rule: otherRule,
                    anchor: bs.date,
                    from: minDate,
                    to: maxDate
                )
            } else {
                otherDates = [bs.date]
            }

            let endTime = bs.addingMinutes(max(5, other.blockMinutes ?? 30)).time
            let rangeText = "\(TodoDateFormatter.hhmm(bs.time))–\(TodoDateFormatter.hhmm(endTime))"
            for od in otherDates where dateSet.contains(od) {
                results.append(
                    ScheduleConflictItem(
                        id: "t:\(other.id):\(od.description)",
                        date: od,
                        title: other.title,
                        timeRange: rangeText,
                        isCourse: false
                    )
                )
            }
        }

        let sorted = results.sorted { $0.date < $1.date }
        cachedConflictKey = key
        cachedConflicts = sorted
        return sorted
    }
}

/// New-task chrome: native Cancel/Save + discard confirmation via `gokeEditorToolbar`.
/// Existing tasks auto-save on dismiss, so they keep their own toolbar and get no wrapper.
private struct TodoEditNewTaskChrome: ViewModifier {
    let enabled: Bool
    let canSave: Bool
    let isDirty: Bool
    let onCancel: () -> Void
    let onSave: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.gokeEditorToolbar(
                title: nil,
                canSave: canSave,
                isDirty: isDirty,
                onCancel: onCancel,
                onSave: onSave
            )
        } else {
            content
        }
    }
}

/// Native Reminders-style task editor: an inset-grouped `Form` with title/notes, date & time
/// (toggle + inline pickers), repeat/reminder, list/priority/course pickers, tags, subtasks and
/// attachments. Smart-title DATE/TIME/REMIND tokens still derive live values; explicit edits win.
struct TodoEditView: View {
    let taskId: String?
    let initialTitle: String?
    let initialDate: LocalDate?
    let initialCourseId: String?
    let initialCourseWeek: Int?
    let draft: TodoEditDraft?
    let isSheet: Bool
    let onCommitted: (() -> Void)?

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.dismiss) private var dismiss

    @State private var derivedCache = TodoEditDerivedCacheBox()
    @State private var didLoad: Bool = false
    @State private var initialSignature: String = ""
    @State private var title: String = ""
    @State private var locationText: String = ""
    @State private var note: String = ""
    @State private var priority: Int = 0
    @State private var listId: String?
    @State private var pendingListName: String?
    @State private var courseId: String?
    @State private var courseWeek: Int?
    @State private var dueBeforeNextClass: Bool = false
    @State private var isDone: Bool = false

    // Unified WhenPick state (nil = unset unless SmartTitle derives a live date/time)
    @State private var whenPick: WhenPick?
    @State private var showDatePicker: Bool = false
    @State private var displayedMonthStart: LocalDate = LocalDate.today().withDayOfMonth(1)
    @State private var preservedStartDate: LocalDate?
    @State private var estimateMinutes: Int?

    @State private var repeatFreq: Freq?
    @State private var repeatInterval: Int = 1
    @State private var repeatByDays: Set<Int> = []
    @State private var repeatByMonths: Set<Int> = []
    @State private var repeatUntil: LocalDate?
    @State private var preservedRepeatCount: Int?
    @State private var preservedRepeatExDates: Set<LocalDate> = []

    @State private var remindMinutesList: [Int] = []
    @State private var remindPersistent: Bool = false

    @State private var tags: [String] = []
    @State private var newTagText: String = ""
    @State private var attachments: [Attachment] = []
    @State private var imageCols: Int?

    @State private var subtasks: [SubtaskDraft] = []
    @State private var newSubtaskTitle: String = ""

    @State private var showDiscardConfirm: Bool = false
    @State private var pendingConflictJumpDate: LocalDate?
    @State private var didCommitOrDiscard: Bool = false
    @State private var cachedCourseSessions: [CourseOccurrence] = []

    // 1-tap bottom bar attachment pickers
    @State private var photoPickerItems: [PhotosPickerItem] = []
    @State private var showFileImporter: Bool = false
    @State private var isImportingAttachments: Bool = false

    @FocusState private var focusedField: TodoEditFocusField?

    private struct SubtaskDraft: Identifiable, Hashable {
        let id: String
        var title: String
        var done: Bool
        var existing: GokeTask?
    }

    init(
        taskId: String? = nil,
        initialTitle: String? = nil,
        initialDate: LocalDate? = nil,
        courseId: String? = nil,
        courseWeek: Int? = nil,
        draft: TodoEditDraft? = nil,
        isSheet: Bool = true,
        onCommitted: (() -> Void)? = nil
    ) {
        self.taskId = taskId
        self.initialTitle = initialTitle
        self.initialDate = initialDate
        self.initialCourseId = courseId
        self.initialCourseWeek = courseWeek
        self.draft = draft
        self.isSheet = isSheet
        self.onCommitted = onCommitted
    }

    private var existingTask: GokeTask? {
        guard let taskId else { return nil }
        return container.liveSnapshot.tasks.first { $0.id == taskId }
    }

    private var currentSignature: String {
        let subSig = subtasks.map { "\($0.id):\($0.title):\($0.done)" }.joined(separator: "|")
        let attSig = attachments.map(\.file).joined(separator: ",")
        let whenSig: String
        if let wp = whenPick {
            whenSig = "\(wp.date.description):\(wp.start?.description ?? ""):\(wp.minutes ?? 0)"
        } else {
            whenSig = ""
        }
        let repeatDaysSig = repeatByDays.sorted().map(String.init).joined(separator: ",")
        let repeatMonthsSig = repeatByMonths.sorted().map(String.init).joined(separator: ",")
        let remindSig = remindMinutesList.map(String.init).joined(separator: ",")
        let tagsSig = tags.joined(separator: ",")
        let parts: [String] = [
            title,
            locationText,
            note,
            "\(priority)",
            listId ?? "",
            pendingListName ?? "",
            courseId ?? "",
            courseWeek.map(String.init) ?? "",
            "\(dueBeforeNextClass)",
            "\(isDone)",
            whenSig,
            preservedStartDate?.description ?? "",
            repeatFreq?.rawValue ?? "",
            "\(repeatInterval)",
            repeatDaysSig,
            repeatMonthsSig,
            repeatUntil?.description ?? "",
            remindSig,
            "\(remindPersistent)",
            tagsSig,
            attSig,
            imageCols.map(String.init) ?? "",
            subSig,
            newSubtaskTitle,
        ]
        return parts.joined(separator: "§")
    }

    /// Expanded QuickAdd `draft` is ALWAYS treated as dirty so backing out never silently drops it!
    private var isDirty: Bool {
        guard didLoad else { return false }
        if existingTask == nil && draft != nil {
            return true
        }
        return currentSignature != initialSignature
    }

    private var needsDiscardConfirm: Bool {
        guard existingTask == nil else { return false }
        return !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isDirty
    }

    /// Android untouched-existing guard: an existing dateless task whose title was not edited keeps no auto-derived date.
    private var isUntouchedDatelessExisting: Bool {
        guard let existing = existingTask else { return false }
        return existing.due == nil
            && existing.blockStart == nil
            && title == existing.title
    }

    private func smartTitleParse(now: LocalDateTime) -> QuickAddResult {
        let cfg = container.settingsStore.settings.quickAddConfig
        return QuickAddParser.parse(title, now: now, config: cfg)
    }

    private func resolvedWhenPick(from parsed: QuickAddResult) -> WhenPick? {
        if dueBeforeNextClass { return nil }
        if let whenPick { return whenPick }
        guard !isUntouchedDatelessExisting, let due = parsed.due else { return nil }
        return WhenPick(date: due.date, start: parsed.dueHasTime ? due.time : nil, minutes: nil)
    }

    private func resolvedRemindList(from parsed: QuickAddResult) -> [Int] {
        if !remindMinutesList.isEmpty {
            return Reminders.normalize(remindMinutesList)
        }
        guard !isUntouchedDatelessExisting else { return [] }
        return Reminders.normalize(parsed.remindMinutesList)
    }

    private func resolvedRemindPersistent(from parsed: QuickAddResult, effectiveList: [Int]) -> Bool {
        guard !effectiveList.isEmpty else { return false }
        if !remindMinutesList.isEmpty {
            return remindPersistent
        }
        return !isUntouchedDatelessExisting && parsed.remindPersistent
    }


    var body: some View {
        if isSheet {
            NavigationStack {
                editorContent
            }
            .gokeSheet()
        } else {
            editorContent
                .gokeHidesTabBar()
        }
    }

    // MARK: - Derived context

    /// Per-render derived values shared by the form sections.
    private struct EditContext {
        let now: LocalDateTime
        let nowMinute: LocalDateTime
        let today: LocalDate
        let live: AppSnapshot
        let semesterEnd: LocalDate?
        let lists: [TaskList]
        let courses: [Course]
        let existingTagPool: [String]
        let selectedList: TaskList?
        let selectedCourse: Course?
        let tokens: [QuickToken]
        let effectiveWhen: WhenPick?
        let effectiveRemind: [Int]
        let effectivePersistent: Bool
        let conflicts: [ScheduleConflictItem]
        let targetCourseOcc: CourseOccurrence?
    }

    private func makeContext() -> EditContext {
        let now = LocalDateTime.now()
        let nowMinute = LocalDateTime(
            date: now.date,
            time: LocalTime(hour: now.time.hour, minute: now.time.minute, second: 0)
        )
        let live = container.liveSnapshot
        let (lists, courses, existingTagPool) = derivedCache.snapshotIndices(
            revision: container.snapshotRevision,
            live: live
        )
        let (parsedTitle, _) = derivedCache.parseTitle(
            title,
            nowMinute: nowMinute,
            config: container.settingsStore.settings.quickAddConfig,
            isUntouchedDatelessExisting: isUntouchedDatelessExisting
        )
        let effectiveWhen = resolvedWhenPick(from: parsedTitle)
        let effectiveRemind = resolvedRemindList(from: parsedTitle)
        let effectivePersistent = resolvedRemindPersistent(from: parsedTitle, effectiveList: effectiveRemind)
        let conflicts = derivedCache.conflicts(
            snapshotRevision: container.snapshotRevision,
            taskId: taskId,
            live: live,
            effectiveWhen: effectiveWhen,
            repeatFreq: repeatFreq,
            repeatInterval: repeatInterval,
            repeatByDays: repeatByDays,
            repeatByMonths: repeatByMonths,
            repeatUntil: repeatUntil,
            preservedRepeatCount: preservedRepeatCount,
            preservedRepeatExDates: preservedRepeatExDates
        )
        let targetCourseOcc: CourseOccurrence? = {
            guard dueBeforeNextClass, courseId != nil else { return nil }
            if let cw = courseWeek {
                return cachedCourseSessions.first(where: { $0.originalWeek == cw })
            }
            return cachedCourseSessions.first(where: { $0.start >= nowMinute }) ?? cachedCourseSessions.last
        }()
        return EditContext(
            now: now,
            nowMinute: nowMinute,
            today: nowMinute.date,
            live: live,
            semesterEnd: GokeWhenFormatter.semesterEndDate(live.currentSemester),
            lists: lists,
            courses: courses,
            existingTagPool: existingTagPool,
            selectedList: listId.flatMap { id in lists.first(where: { $0.id == id }) },
            selectedCourse: courseId.flatMap { id in courses.first(where: { $0.id == id }) },
            tokens: parsedTitle.tokens,
            effectiveWhen: effectiveWhen,
            effectiveRemind: effectiveRemind,
            effectivePersistent: effectivePersistent,
            conflicts: conflicts,
            targetCourseOcc: targetCourseOcc
        )
    }

    // MARK: - Form

    @ViewBuilder
    private var editorContent: some View {
        let ctx = makeContext()
        Form {
            titleSection(ctx)
            dateSection(ctx)
            conflictSection(ctx)
            repeatRemindSection(ctx)
            organizeSection(ctx)
            subtasksSection
            tagsSection(ctx)
            attachmentsSection
            if let existing = existingTask {
                existingTaskFooterSection(existing)
            }
        }
        .tint(theme.accent)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(existingTask == nil ? "新建待办" : "")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(!isSheet && existingTask == nil)
        .modifier(
            TodoEditNewTaskChrome(
                enabled: existingTask == nil,
                canSave: !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                isDirty: needsDiscardConfirm,
                onCancel: {
                    didCommitOrDiscard = true
                    dismiss()
                },
                onSave: { saveTask(shouldDismiss: true) }
            )
        )
        .gokeKeyboardDoneToolbar()
        .toolbar {
            if let existing = existingTask {
                if isSheet {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(isDirty ? "完成" : "关闭") {
                            handleBackOrClose()
                        }
                        .fontWeight(isDirty ? .semibold : .regular)
                        .foregroundStyle(isDirty ? theme.accent : theme.ink)
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        toggleExistingCompletionImmediately(task: existing, now: ctx.now)
                    } label: {
                        Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isDone ? theme.accent : theme.ink)
                    }
                    .accessibilityLabel(isDone ? "标记为未完成" : "标记为已完成")

                    Menu {
                        Button {
                            deferToTomorrow(today: ctx.today)
                        } label: {
                            Label("延期到明天", systemImage: "calendar.badge.clock")
                        }

                        Button {
                            copyTitleToPasteboard()
                        } label: {
                            Label("复制标题", systemImage: "doc.on.doc")
                        }

                        Divider()

                        Button(role: .destructive) {
                            deleteExistingTask()
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(theme.ink)
                    }
                    .accessibilityLabel("更多操作")
                }
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            isImportingAttachments = true
            Task {
                var imported: [Attachment] = []
                for url in urls {
                    if let att = TodoAttachmentStore.importFileURL(url) {
                        imported.append(att)
                    }
                }
                if !imported.isEmpty {
                    withAnimation(GokeMotion.snappy(policy: performance)) {
                        attachments.append(contentsOf: imported)
                    }
                }
                isImportingAttachments = false
            }
        }
        .onChange(of: photoPickerItems) { _, newItems in
            guard !newItems.isEmpty else { return }
            let itemsToLoad = newItems
            photoPickerItems = []
            isImportingAttachments = true
            Task {
                var imported: [Attachment] = []
                for item in itemsToLoad {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        let contentType = item.supportedContentTypes.first(where: { $0.conforms(to: .image) })
                        if let attachment = TodoAttachmentStore.importImageData(data, contentType: contentType) {
                            imported.append(attachment)
                        }
                    }
                }
                if !imported.isEmpty {
                    withAnimation(GokeMotion.snappy(policy: performance)) {
                        attachments.append(contentsOf: imported)
                    }
                }
                isImportingAttachments = false
            }
        }
        .confirmationDialog("放弃这条新待办？", isPresented: $showDiscardConfirm, titleVisibility: .visible) {
            Button("放弃", role: .destructive) {
                didCommitOrDiscard = true
                if let jumpDate = pendingConflictJumpDate {
                    pendingConflictJumpDate = nil
                    jumpToTimetable(date: jumpDate, live: ctx.live)
                } else {
                    dismiss()
                }
            }
            Button("继续编辑", role: .cancel) {
                pendingConflictJumpDate = nil
            }
        }
        .onAppear {
            loadInitialStateIfNeeded()
            if existingTask == nil && draft == nil && (initialTitle?.isEmpty ?? true) {
                focusedField = .title
            }
        }
        .onChange(of: courseId, initial: true) { _, newCourseId in
            if let cid = newCourseId {
                cachedCourseSessions = courseSessionOptions(courseId: cid, live: container.liveSnapshot)
                if let w = courseWeek, !cachedCourseSessions.contains(where: { $0.originalWeek == w }) {
                    courseWeek = nil
                }
            } else {
                cachedCourseSessions = []
                courseWeek = nil
            }
        }
        .onDisappear {
            // Auto-save edits silently on back/swipe-dismiss (matching Android TodoEditScreen)
            if existingTask != nil,
               !didCommitOrDiscard,
               isDirty,
               !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                saveTask(shouldDismiss: false)
            }
        }
    }

    // MARK: - Shared row chrome

    private func editorRowIcon(_ systemName: String, tint: Color) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 28, height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(tint.opacity(0.14))
            )
            .accessibilityHidden(true)
    }

    private func editorRowLabel(_ title: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: GokeSpacing.md) {
            editorRowIcon(systemImage, tint: tint)
            Text(title)
                .foregroundStyle(theme.ink)
        }
    }

    // MARK: - Section: title + notes

    @ViewBuilder
    private func titleSection(_ ctx: EditContext) -> some View {
        let smartSummary = smartDerivedSummary(ctx)
        Section {
            VStack(alignment: .leading, spacing: GokeSpacing.sm) {
                HStack(alignment: .top, spacing: GokeSpacing.md) {
                    if let existing = existingTask {
                        Button {
                            toggleExistingCompletionImmediately(task: existing, now: ctx.now)
                        } label: {
                            let ringColor = isDone
                                ? theme.accent
                                : (theme.priorityColor(priority) ?? theme.muted)
                            Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 22, weight: .medium))
                                .foregroundStyle(ringColor)
                                .padding(.top, 2)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isDone ? "标记为未完成" : "标记为已完成")
                    }

                    TextField("标题", text: $title, axis: .vertical)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(isDone ? theme.muted : theme.ink)
                        .strikethrough(isDone)
                        .lineLimit(1...5)
                        .focused($focusedField, equals: .title)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .note }
                        .accessibilityLabel("标题")
                }

                if let smartSummary {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.semibold))
                        Text("已识别：\(smartSummary)")
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .foregroundStyle(theme.onAccentContainer)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(theme.accentContainer)
                    )
                }
            }
            .padding(.vertical, 4)

            TextField("添加备注…", text: $note, axis: .vertical)
                .font(.body)
                .foregroundStyle(theme.ink)
                .lineLimit(3...12)
                .focused($focusedField, equals: .note)
                .padding(.vertical, 2)
                .accessibilityLabel("备注")
        }
    }

    private func smartDerivedSummary(_ ctx: EditContext) -> String? {
        var parts: [String] = []
        if whenPick == nil, !dueBeforeNextClass, let w = ctx.effectiveWhen {
            parts.append(GokeWhenFormatter.formatWhenPick(w, today: ctx.today))
        }
        if remindMinutesList.isEmpty, !ctx.effectiveRemind.isEmpty {
            parts.append(
                GokeWhenFormatter.formatRemindSummary(
                    list: ctx.effectiveRemind,
                    persistent: ctx.effectivePersistent,
                    hasTime: ctx.effectiveWhen?.start != nil
                )
            )
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - Section: date & time

    @ViewBuilder
    private func dateSection(_ ctx: EditContext) -> some View {
        let overdue = isOverdue(ctx)
        let tomorrow = ctx.today.addingDays(1)
        let weekend = TodoQuickHelpers.nextOrSameSaturday(from: ctx.today)
        let nextMon = GokeWhenFormatter.nextMonday(after: ctx.today)
        let selectedDate = ctx.effectiveWhen?.date

        Section {
            // 1-tap date preset pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: GokeSpacing.sm) {
                    quickDatePill("今天", date: ctx.today, selectedDate: selectedDate, ctx: ctx)
                    quickDatePill("明天", date: tomorrow, selectedDate: selectedDate, ctx: ctx)
                    if weekend != ctx.today && weekend != tomorrow {
                        quickDatePill("本周末", date: weekend, selectedDate: selectedDate, ctx: ctx)
                    }
                    quickDatePill("下周一", date: nextMon, selectedDate: selectedDate, ctx: ctx)
                    if ctx.effectiveWhen != nil {
                        Button {
                            withAnimation(GokeMotion.snappy(policy: performance)) {
                                showDatePicker = false
                                clearWhenAndTokens(parsedTokens: ctx.tokens)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.bold))
                                Text("清除")
                                    .font(.footnote.weight(.medium))
                            }
                            .foregroundStyle(theme.muted)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(theme.tertiaryFill))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))

            // Collapsible date summary row
            Button {
                withAnimation(GokeMotion.snappy(policy: performance)) {
                    if !showDatePicker {
                        let anchor = ctx.effectiveWhen?.date ?? ctx.today
                        displayedMonthStart = anchor.withDayOfMonth(1)
                        if ctx.effectiveWhen == nil {
                            updateWhen(ctx) { _ in }
                        }
                    }
                    showDatePicker.toggle()
                }
            } label: {
                HStack(spacing: GokeSpacing.md) {
                    editorRowIcon("calendar", tint: overdue ? theme.removed : theme.accent)
                    Text("日期")
                        .foregroundStyle(theme.ink)
                    Spacer(minLength: GokeSpacing.sm)
                    if let when = ctx.effectiveWhen {
                        HStack(spacing: 6) {
                            if overdue {
                                Text("已逾期")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(theme.onErrorContainer)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(theme.errorContainer))
                            }
                            Text(dateRowSummary(when.date, today: ctx.today))
                                .font(.subheadline.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(overdue ? theme.removed : theme.accent)
                        }
                    } else {
                        Text("未设置")
                            .font(.subheadline)
                            .foregroundStyle(theme.muted)
                    }
                    Image(systemName: showDatePicker ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.muted)
                }
                .contentShape(Rectangle())
            }
            .foregroundStyle(theme.ink)

            if showDatePicker {
                GokeCompactMonthGrid(
                    displayedMonthStart: $displayedMonthStart,
                    selectedDate: ctx.effectiveWhen?.date,
                    today: ctx.today,
                    showCardBackground: false
                ) { picked in
                    withAnimation(GokeMotion.snappy(policy: performance)) {
                        updateWhen(ctx) { $0.date = picked }
                        displayedMonthStart = picked.withDayOfMonth(1)
                    }
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 10, bottom: 8, trailing: 10))
            }

            if let when = ctx.effectiveWhen {
                Toggle(isOn: timeToggleBinding(ctx, when)) {
                    editorRowLabel("时间", systemImage: "clock", tint: theme.secondary)
                }
                .tint(theme.accent)

                if let start = when.start {
                    DatePicker(
                        selection: timeBinding(ctx, start),
                        displayedComponents: .hourAndMinute
                    ) {
                        editorRowLabel("开始时间", systemImage: "clock.badge.checkmark", tint: theme.secondary)
                    }
                    .tint(theme.accent)

                    Picker(selection: durationBinding(ctx, when)) {
                        ForEach(durationOptions(current: when.minutes ?? 0), id: \.self) { mins in
                            Text(GokeWhenFormatter.formatShortDuration(mins)).tag(mins)
                        }
                    } label: {
                        editorRowLabel("时长", systemImage: "timer", tint: theme.tertiary)
                    }
                    .tint(theme.muted)
                }
            } else if dueBeforeNextClass {
                HStack(spacing: GokeSpacing.md) {
                    editorRowIcon("bell.badge", tint: theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(dueBeforeClassText(ctx))
                            .foregroundStyle(theme.ink)
                        if let occ = ctx.targetCourseOcc {
                            Text(
                                "周\(GokeWhenFormatter.weekdayChar(occ.date.dayOfWeek)) "
                                    + "\(occ.date.month)月\(occ.date.day)日 \(TodoDateFormatter.hhmm(occ.start.time))"
                            )
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(theme.muted)
                        }
                    }
                }
            } else if let start = preservedStartDate {
                HStack(spacing: GokeSpacing.md) {
                    editorRowIcon("play.circle", tint: theme.accent)
                    Text(start == ctx.today ? "计划今天" : "开始于 \(TodoDateFormatter.shortDate(start))")
                        .foregroundStyle(theme.ink)
                    Spacer()
                    Button("清除") {
                        withAnimation(GokeMotion.snappy(policy: performance)) {
                            preservedStartDate = nil
                        }
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(theme.muted)
                    .buttonStyle(.plain)
                }
            }
        } header: {
            Text("时间")
        }
    }

    private func quickDatePill(
        _ label: String,
        date: LocalDate,
        selectedDate: LocalDate?,
        ctx: EditContext
    ) -> some View {
        let isSelected = selectedDate == date
        return Button {
            withAnimation(GokeMotion.snappy(policy: performance)) {
                updateWhen(ctx) { $0.date = date }
                displayedMonthStart = date.withDayOfMonth(1)
            }
        } label: {
            Text(label)
                .font(.footnote.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? theme.onAccentContainer : theme.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(isSelected ? theme.accentContainer : theme.tertiaryFill)
                )
        }
        .buttonStyle(.plain)
    }

    private func dateRowSummary(_ date: LocalDate, today: LocalDate) -> String {
        let weekday = "周\(GokeWhenFormatter.weekdayChar(date.dayOfWeek))"
        let diff = today.daysUntil(date)
        switch diff {
        case 0: return "今天 · \(date.month)月\(date.day)日"
        case 1: return "明天 · \(date.month)月\(date.day)日"
        case 2: return "后天 · \(date.month)月\(date.day)日"
        default:
            let base = date.year == today.year
                ? "\(date.month)月\(date.day)日"
                : "\(date.year)/\(date.month)/\(date.day)"
            return "\(base) · \(weekday)"
        }
    }

    private func isOverdue(_ ctx: EditContext) -> Bool {
        guard !isDone else { return false }
        if dueBeforeNextClass {
            if let occ = ctx.targetCourseOcc {
                return occ.start < ctx.nowMinute
            }
            return false
        }
        if let wp = ctx.effectiveWhen {
            if wp.start != nil {
                return wp.resolvedDue < ctx.nowMinute
            }
            return wp.date < ctx.today
        }
        return false
    }

    private func dueBeforeClassText(_ ctx: EditContext) -> String {
        if let w = courseWeek {
            return "第 \(w) 周课前截止"
        }
        return ctx.selectedCourse.map { "「\($0.name)」下节课前截止" } ?? "下节课前截止"
    }

    private func durationOptions(current: Int) -> [Int] {
        var options = [0, 15, 30, 45, 60, 90, 120, 180, 240]
        if !options.contains(current) {
            options.append(current)
            options.sort()
        }
        return options
    }

    private func timeToggleBinding(_ ctx: EditContext, _ when: WhenPick) -> Binding<Bool> {
        Binding(
            get: { when.start != nil },
            set: { enabled in
                withAnimation(GokeMotion.snappy(policy: performance)) {
                    updateWhen(ctx) { pick in
                        if enabled {
                            let isToday = pick.date == ctx.today
                            let hour = isToday ? min(ctx.nowMinute.time.hour + 1, 23) : 9
                            pick = WhenPick(date: pick.date, start: LocalTime(hour: hour, minute: 0), minutes: nil)
                        } else {
                            pick = WhenPick(date: pick.date)
                        }
                    }
                }
            }
        )
    }

    private func timeBinding(_ ctx: EditContext, _ start: LocalTime) -> Binding<Date> {
        Binding(
            get: { LocalDate.today().atTime(start).toDate() },
            set: { next in
                let t = LocalDateTime.fromDate(next).time
                updateWhen(ctx) { pick in
                    pick = WhenPick(
                        date: pick.date,
                        start: LocalTime(hour: t.hour, minute: t.minute),
                        minutes: pick.minutes
                    )
                }
            }
        )
    }

    private func durationBinding(_ ctx: EditContext, _ when: WhenPick) -> Binding<Int> {
        Binding(
            get: { when.minutes ?? 0 },
            set: { mins in
                updateWhen(ctx) { $0.minutes = mins > 0 ? mins : nil }
            }
        )
    }

    /// Applies an explicit user edit to the date/time pick, stripping now-redundant DATE/TIME
    /// tokens from the title so the smart-title parse stays in sync.
    private func updateWhen(_ ctx: EditContext, _ mutate: (inout WhenPick) -> Void) {
        var pick = ctx.effectiveWhen ?? WhenPick(date: ctx.today)
        mutate(&pick)
        dueBeforeNextClass = false
        preservedStartDate = nil
        whenPick = pick
        stripTokens([.date, .time], from: ctx.tokens)
    }

    private func stripTokens(_ kinds: Set<QuickTokenKind>, from tokens: [QuickToken]) {
        guard tokens.contains(where: { kinds.contains($0.kind) }) else { return }
        let rewrite = QuickAddParser.rewriteQuickField(
            current: title,
            tokens: tokens,
            kinds: kinds,
            add: nil
        )
        if !rewrite.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            title = rewrite.text
        }
    }

    // MARK: - Section: schedule conflicts

    @ViewBuilder
    private func conflictSection(_ ctx: EditContext) -> some View {
        if !ctx.conflicts.isEmpty {
            Section {
                ForEach(ctx.conflicts.prefix(4)) { item in
                    Button {
                        handleConflictTap(date: item.date, live: ctx.live)
                    } label: {
                        HStack(spacing: GokeSpacing.md) {
                            editorRowIcon(
                                item.isCourse ? "graduationcap.fill" : "clock.fill",
                                tint: theme.modified
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(theme.ink)
                                    .lineLimit(1)
                                Text("\(TodoDateFormatter.shortDate(item.date)) · \(item.timeRange)")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(theme.muted)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(theme.muted)
                        }
                        .contentShape(Rectangle())
                    }
                    .foregroundStyle(theme.ink)
                }
            } header: {
                Text("时间冲突（\(ctx.conflicts.count) 处）")
            }
        }
    }

    // MARK: - Section: repeat & reminder

    @ViewBuilder
    private func repeatRemindSection(_ ctx: EditContext) -> some View {
        let showRepeat = ctx.effectiveWhen != nil || repeatFreq != nil
        let showRemind = ctx.effectiveWhen != nil || dueBeforeNextClass || !ctx.effectiveRemind.isEmpty
        if showRepeat || showRemind {
            Section {
                if showRepeat {
                    let choice = currentRepeatChoice(ctx)
                    Picker(selection: repeatBinding(ctx)) {
                        Text("不重复").tag(RepeatChoice.off)
                        Text("每天").tag(RepeatChoice.daily)
                        Text("工作日").tag(RepeatChoice.weekdays)
                        Text("每周").tag(RepeatChoice.weekly)
                        Text("每月").tag(RepeatChoice.monthly)
                        Text("每年").tag(RepeatChoice.yearly)
                        if choice == .custom {
                            Text(customRepeatText(ctx)).tag(RepeatChoice.custom)
                        }
                    } label: {
                        editorRowLabel("重复", systemImage: "repeat", tint: theme.tertiary)
                    }
                    .tint(theme.muted)
                }

                if showRemind {
                    Picker(selection: remindBinding(ctx)) {
                        ForEach(remindOptions(ctx), id: \.minutes) { option in
                            Text(option.label).tag(option.minutes)
                        }
                    } label: {
                        editorRowLabel("提醒", systemImage: "bell", tint: theme.secondary)
                    }
                    .tint(theme.muted)

                    if !ctx.effectiveRemind.isEmpty {
                        Toggle(isOn: remindPersistentBinding(ctx)) {
                            editorRowLabel("持续提醒", systemImage: "bell.badge", tint: theme.secondary)
                        }
                        .tint(theme.accent)
                    }
                }
            } header: {
                Text("重复与提醒")
            }
        }
    }

    private func repeatAnchor(_ ctx: EditContext) -> LocalDate {
        ctx.effectiveWhen?.date ?? ctx.today
    }

    private func currentRepeatChoice(_ ctx: EditContext) -> RepeatChoice {
        guard let freq = repeatFreq else { return .off }
        let anchor = repeatAnchor(ctx)
        guard repeatInterval == 1, repeatUntil == nil else { return .custom }
        func isDefault(_ set: Set<Int>, _ value: Int) -> Bool {
            set.isEmpty || set == [value]
        }
        switch freq {
        case .DAILY:
            return repeatByDays.isEmpty && repeatByMonths.isEmpty ? .daily : .custom
        case .WEEKLY:
            guard repeatByMonths.isEmpty else { return .custom }
            if repeatByDays == [1, 2, 3, 4, 5] { return .weekdays }
            return isDefault(repeatByDays, anchor.dayOfWeek) ? .weekly : .custom
        case .MONTHLY:
            guard repeatByMonths.isEmpty else { return .custom }
            return isDefault(repeatByDays, anchor.day) ? .monthly : .custom
        case .YEARLY:
            return isDefault(repeatByMonths, anchor.month) && isDefault(repeatByDays, anchor.day) ? .yearly : .custom
        }
    }

    private func customRepeatText(_ ctx: EditContext) -> String {
        GokeWhenFormatter.formatRecurrence(
            freq: repeatFreq,
            interval: repeatInterval,
            byDays: repeatByDays,
            byMonths: repeatByMonths,
            until: repeatUntil,
            anchor: repeatAnchor(ctx),
            semesterEnd: ctx.semesterEnd
        )
    }

    private func repeatBinding(_ ctx: EditContext) -> Binding<RepeatChoice> {
        Binding(
            get: { currentRepeatChoice(ctx) },
            set: { choice in
                guard choice != .custom else { return }
                let freq: Freq?
                var days: Set<Int> = []
                switch choice {
                case .off, .custom: freq = nil
                case .daily: freq = .DAILY
                case .weekdays:
                    freq = .WEEKLY
                    days = [1, 2, 3, 4, 5]
                case .weekly: freq = .WEEKLY
                case .monthly: freq = .MONTHLY
                case .yearly: freq = .YEARLY
                }
                repeatFreq = freq
                repeatInterval = 1
                repeatByDays = days
                repeatByMonths = []
                repeatUntil = nil
            }
        )
    }

    private struct RemindOption {
        let minutes: Int
        let label: String
    }

    /// `-1` = no reminder, `-2` = several reminders already configured (kept as-is).
    private func remindOptions(_ ctx: EditContext) -> [RemindOption] {
        let hasTime = ctx.effectiveWhen?.start != nil || dueBeforeNextClass
        let presets: [Int] = hasTime
            ? [0, 5, 10, 15, 30, 60, 1440]
            : [0, 780, 1440, 2880, 4320, 10080]
        var options = [RemindOption(minutes: -1, label: "无")]
        let current = ctx.effectiveRemind
        if current.count > 1 {
            options.append(
                RemindOption(
                    minutes: -2,
                    label: GokeWhenFormatter.formatRemindSummary(list: current, persistent: false, hasTime: hasTime)
                )
            )
        }
        var values = presets
        if current.count == 1, !presets.contains(current[0]) {
            values.append(current[0])
            values.sort()
        }
        for mins in values {
            options.append(
                RemindOption(minutes: mins, label: GokeWhenFormatter.formatRemindOffset(mins, hasTime: hasTime))
            )
        }
        return options
    }

    private func remindBinding(_ ctx: EditContext) -> Binding<Int> {
        Binding(
            get: {
                switch ctx.effectiveRemind.count {
                case 0: return -1
                case 1: return ctx.effectiveRemind[0]
                default: return -2
                }
            },
            set: { value in
                guard value != -2 else { return }
                if value == -1 {
                    remindMinutesList = []
                    remindPersistent = false
                } else {
                    remindMinutesList = [value]
                }
                stripTokens([.remind], from: ctx.tokens)
            }
        )
    }

    private func remindPersistentBinding(_ ctx: EditContext) -> Binding<Bool> {
        Binding(
            get: { ctx.effectivePersistent },
            set: { enabled in
                if remindMinutesList.isEmpty {
                    remindMinutesList = ctx.effectiveRemind
                    stripTokens([.remind], from: ctx.tokens)
                }
                remindPersistent = enabled
            }
        )
    }

    // MARK: - Section: list, priority, course, location

    private static let pendingListTag = "\u{0}pending"

    @ViewBuilder
    private func organizeSection(_ ctx: EditContext) -> some View {
        Section {
            Picker(selection: listBinding(ctx)) {
                Text("收集箱").tag("")
                if let pending = pendingListName, listId == nil {
                    Text("#\(pending)（新建）").tag(Self.pendingListTag)
                }
                ForEach(ctx.lists) { list in
                    Text(list.name).tag(list.id)
                }
            } label: {
                editorRowLabel("列表", systemImage: "list.bullet", tint: theme.accent)
            }
            .tint(theme.muted)

            HStack(spacing: GokeSpacing.md) {
                editorRowIcon("flag.fill", tint: theme.priorityColor(priority) ?? theme.muted)
                Text("优先级")
                    .foregroundStyle(theme.ink)
                Spacer(minLength: GokeSpacing.sm)
                HStack(spacing: 4) {
                    priorityPill(level: 0, label: "无")
                    priorityPill(level: 1, label: "低")
                    priorityPill(level: 2, label: "中")
                    priorityPill(level: 3, label: "高")
                }
            }

            Picker(selection: courseBinding(ctx)) {
                Text("无").tag("")
                if let id = courseId, ctx.selectedCourse == nil,
                   let course = ctx.live.courses.first(where: { $0.id == id }) {
                    Text(course.name).tag(id)
                }
                ForEach(ctx.courses) { course in
                    Text(course.name).tag(course.id)
                }
            } label: {
                editorRowLabel("关联课程", systemImage: "graduationcap", tint: theme.tertiary)
            }
            .tint(theme.muted)

            if courseId != nil {
                Toggle(isOn: dueBeforeClassBinding) {
                    editorRowLabel("下节课前截止", systemImage: "bell.badge", tint: theme.accent)
                }
                .tint(theme.accent)

                if dueBeforeNextClass, !cachedCourseSessions.isEmpty {
                    Picker(selection: $courseWeek) {
                        Text("自动下节课").tag(Int?.none)
                        ForEach(cachedCourseSessions.prefix(24), id: \.id) { occ in
                            Text("第\(occ.week)周 \(occ.date.month)/\(occ.date.day)")
                                .tag(Int?.some(occ.originalWeek))
                        }
                    } label: {
                        editorRowLabel("课次", systemImage: "calendar.badge.clock", tint: theme.accent)
                    }
                    .tint(theme.muted)
                }
            }

            HStack(spacing: GokeSpacing.md) {
                editorRowIcon("mappin.and.ellipse", tint: theme.muted)
                TextField("位置", text: $locationText)
                    .foregroundStyle(theme.ink)
                    .focused($focusedField, equals: .location)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .note }
                    .accessibilityLabel("位置")
                if !locationText.isEmpty {
                    Button {
                        locationText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(theme.muted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除位置")
                }
            }
        } header: {
            Text("分类与详情")
        }
    }

    private func priorityPill(level: Int, label: String) -> some View {
        let isSelected = priority == level
        let tint = theme.priorityColor(level) ?? theme.ink
        return Button {
            withAnimation(GokeMotion.snappy(policy: performance)) {
                priority = level
            }
        } label: {
            Text(label)
                .font(.caption.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? (level == 0 ? theme.ink : tint) : theme.muted)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(
                            isSelected
                                ? (level == 0 ? theme.secondaryFill : tint.opacity(0.16))
                                : theme.tertiaryFill.opacity(0.6)
                        )
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func listBinding(_ ctx: EditContext) -> Binding<String> {
        Binding(
            get: {
                if let id = listId, ctx.lists.contains(where: { $0.id == id }) { return id }
                if listId == nil, pendingListName != nil { return Self.pendingListTag }
                return ""
            },
            set: { value in
                if value == Self.pendingListTag { return }
                if value.isEmpty {
                    listId = nil
                    pendingListName = nil
                } else {
                    listId = value
                    pendingListName = nil
                }
            }
        )
    }

    private func courseBinding(_ ctx: EditContext) -> Binding<String> {
        Binding(
            get: { courseId ?? "" },
            set: { value in
                if value.isEmpty {
                    courseId = nil
                    courseWeek = nil
                    dueBeforeNextClass = false
                } else if value != courseId {
                    courseId = value
                    courseWeek = nil
                    cachedCourseSessions = courseSessionOptions(courseId: value, live: container.liveSnapshot)
                    // Android parity: auto-enable dueBeforeNextClass when no schedule set
                    if ctx.effectiveWhen == nil && preservedStartDate == nil {
                        dueBeforeNextClass = true
                    }
                }
            }
        )
    }

    private var dueBeforeClassBinding: Binding<Bool> {
        Binding(
            get: { dueBeforeNextClass },
            set: { enabled in
                dueBeforeNextClass = enabled
                if enabled {
                    // Android parity: enabling clears manual due/repeat
                    whenPick = nil
                    preservedStartDate = nil
                    repeatFreq = nil
                    repeatInterval = 1
                    repeatUntil = nil
                    repeatByDays = []
                    repeatByMonths = []
                }
            }
        )
    }

    // MARK: - Section: tags

    @ViewBuilder
    private func tagsSection(_ ctx: EditContext) -> some View {
        let available = ctx.existingTagPool.filter { tag in
            !tags.contains { $0.localizedCaseInsensitiveCompare(tag) == .orderedSame }
        }
        let canAddNewTag = !newTagText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^@+", with: "", options: .regularExpression)
            .isEmpty

        Section {
            if !tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: GokeSpacing.sm) {
                        ForEach(tags, id: \.self) { tag in
                            HStack(spacing: 5) {
                                Text("@\(tag)")
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(theme.onAccentContainer)
                                Button {
                                    withAnimation(GokeMotion.snappy(policy: performance)) {
                                        tags.removeAll { $0 == tag }
                                    }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(theme.onAccentContainer.opacity(0.7))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("移除标签 \(tag)")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(theme.accentContainer))
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }

            HStack(spacing: GokeSpacing.md) {
                editorRowIcon("tag", tint: theme.accent)
                TextField("添加标签", text: $newTagText)
                    .foregroundStyle(theme.ink)
                    .focused($focusedField, equals: .newTag)
                    .submitLabel(.done)
                    .onSubmit { addTag() }
                if canAddNewTag {
                    Button("添加") {
                        addTag()
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.onAccentContainer)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(theme.accentContainer))
                    .buttonStyle(.plain)
                }
            }

            if !available.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: GokeSpacing.xs) {
                        ForEach(available.prefix(12), id: \.self) { tag in
                            Button {
                                withAnimation(GokeMotion.snappy(policy: performance)) {
                                    tags.append(tag)
                                }
                            } label: {
                                Text("+ @\(tag)")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(theme.muted)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Capsule().fill(theme.tertiaryFill))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 8, trailing: 16))
            }
        } header: {
            Text("标签")
        }
    }

    // MARK: - Section: subtasks

    @ViewBuilder
    private var subtasksSection: some View {
        let doneCount = subtasks.filter(\.done).count
        let totalCount = subtasks.count
        let canAddSub = !newSubtaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        Section {
            ForEach($subtasks) { $sub in
                HStack(spacing: GokeSpacing.md) {
                    Button {
                        withAnimation(GokeMotion.press(policy: performance)) {
                            sub.done.toggle()
                        }
                    } label: {
                        Image(systemName: sub.done ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(sub.done ? theme.accent : theme.muted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(sub.done ? "标记子任务未完成" : "标记子任务已完成")

                    TextField("子任务", text: $sub.title)
                        .foregroundStyle(sub.done ? theme.muted : theme.ink)
                        .strikethrough(sub.done)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) {
                        let id = sub.id
                        withAnimation(GokeMotion.snappy(policy: performance)) {
                            subtasks.removeAll { $0.id == id }
                        }
                    } label: {
                        Label("删除子任务", systemImage: "trash")
                    }
                }
            }

            HStack(spacing: GokeSpacing.md) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(theme.accent)
                    .accessibilityHidden(true)
                TextField("添加子任务", text: $newSubtaskTitle)
                    .foregroundStyle(theme.ink)
                    .focused($focusedField, equals: .newSubtask)
                    .submitLabel(.next)
                    .onSubmit {
                        appendSubtask()
                        focusedField = .newSubtask
                    }
                if canAddSub {
                    Button("添加") {
                        appendSubtask()
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.onAccentContainer)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(theme.accentContainer))
                    .buttonStyle(.plain)
                }
            }
        } header: {
            HStack {
                Text("子任务")
                Spacer()
                if totalCount > 0 {
                    let allDone = doneCount == totalCount
                    Text("\(doneCount)/\(totalCount)")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(allDone ? theme.onAccentContainer : theme.muted)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(allDone ? theme.accentContainer : theme.tertiaryFill)
                        )
                        .accessibilityLabel("已完成 \(doneCount) 项，共 \(totalCount) 项")
                }
            }
        }
    }

    // MARK: - Section: attachments

    @ViewBuilder
    private var attachmentsSection: some View {
        let files = attachments.filter { !$0.isImage }
        Section {
            if attachments.contains(where: \.isImage) {
                TodoAttachmentEditorView(
                    attachments: $attachments,
                    imageColumns: $imageCols,
                    allowEditing: true,
                    showPrimaryPickers: false,
                    showFiles: false
                )
                .buttonStyle(.borderless)
            }

            ForEach(files, id: \.file) { file in
                HStack(spacing: GokeSpacing.md) {
                    editorRowIcon("doc.fill", tint: theme.muted)
                    Text(file.name)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    Spacer()
                    if TodoAttachmentStore.fileExists(for: file) {
                        ShareLink(item: TodoAttachmentStore.fileURL(for: file)) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.subheadline)
                                .foregroundStyle(theme.muted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) {
                        withAnimation(GokeMotion.snappy(policy: performance)) {
                            attachments.removeAll { $0.file == file.file }
                        }
                    } label: {
                        Label("移除附件", systemImage: "trash")
                    }
                }
            }

            let accentColor = theme.accent
            let inkColor = theme.ink
            let fillColor = theme.tertiaryFill
            HStack(spacing: GokeSpacing.sm) {
                PhotosPicker(
                    selection: $photoPickerItems,
                    maxSelectionCount: 9,
                    matching: .images,
                    photoLibrary: .shared()
                ) {
                    HStack(spacing: 6) {
                        Image(systemName: "photo")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(accentColor)
                        Text("添加图片")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(inkColor)
                    }
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(
                        RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous)
                            .fill(fillColor)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isImportingAttachments)
                .accessibilityLabel("添加图片附件")

                Button {
                    showFileImporter = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.badge.plus")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(accentColor)
                        Text("添加文件")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(inkColor)
                    }
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(
                        RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous)
                            .fill(fillColor)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isImportingAttachments)
                .accessibilityLabel("添加文件附件")
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        } header: {
            HStack {
                Text("附件")
                if isImportingAttachments {
                    ProgressView()
                        .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Quiet provenance footer & destructive delete

    @ViewBuilder
    private func existingTaskFooterSection(_ task: GokeTask) -> some View {
        Section {
            Button(role: .destructive) {
                deleteExistingTask()
            } label: {
                HStack {
                    Spacer()
                    Label("删除待办", systemImage: "trash")
                        .font(.body.weight(.medium))
                        .foregroundStyle(theme.removed)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .foregroundStyle(theme.removed)
        } footer: {
            quietMetadataFooter(task: task)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 4)
        }
    }

    private func quietMetadataFooter(task: GokeTask) -> some View {
        let updatedText = formatMetaTimestamp(task.updatedAt)
        let doneText: String? = (isDone ? task.doneAt : nil).map { formatMetaTimestamp($0) }
        let line = doneText.map { "更新于 \(updatedText) · 完成于 \($0)" } ?? "更新于 \(updatedText)"

        return Text(line)
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }

    private func formatMetaTimestamp(_ millis: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(millis) / 1000.0)
        let comps = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: date)
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        return String(format: "%d月%d日 %02d:%02d", month, day, hour, minute)
    }

    // MARK: - Immediate Completion & Quick Menu Actions

    private func toggleExistingCompletionImmediately(task: GokeTask, now: LocalDateTime) {
        let nextDone = !isDone
        withAnimation(GokeMotion.press(policy: performance)) {
            isDone = nextDone
        }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let cs: ChangeSet
        let label: String
        if nextDone {
            let (finished, next) = TaskLogic.complete(task, nowMillis: nowMillis, now: now)
            var changes: [Change] = [.modify(before: .task(task), after: .task(finished))]
            if let next {
                changes.append(.add(after: .task(next)))
            }
            cs = ChangeSet(
                description: "完成「\(task.title)」",
                source: .MANUAL,
                createdAt: nowMillis,
                changes: changes
            )
            label = next != nil ? "已完成并生成下一次重复任务" : "已完成「\(task.title)」"
        } else {
            let reopened = TaskLogic.reopen(task, nowMillis: nowMillis)
            cs = ChangeSet(
                description: "重新打开「\(task.title)」",
                source: .MANUAL,
                createdAt: nowMillis,
                changes: [.modify(before: .task(task), after: .task(reopened))]
            )
            label = "已重新打开「\(task.title)」"
        }
        if !isDirty {
            initialSignature = currentSignature
        }
        Task {
            let ok = await actions.commit(cs, label: label)
            if ok && !isDirty {
                initialSignature = currentSignature
            }
        }
    }

    private func deferToTomorrow(today: LocalDate) {
        let tomorrow = today.addingDays(1)
        withAnimation(GokeMotion.snappy(policy: performance)) {
            dueBeforeNextClass = false
            preservedStartDate = nil
            if let wp = whenPick {
                whenPick = WhenPick(date: tomorrow, start: wp.start, minutes: wp.minutes)
            } else {
                whenPick = WhenPick(date: tomorrow)
            }
        }
        actions.showToast(message: "已延期到明天")
    }

    private func copyTitleToPasteboard() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        #if canImport(UIKit)
        UIPasteboard.general.string = trimmed
        #endif
        actions.showToast(message: "已复制标题")
    }

    private func handleConflictTap(date: LocalDate, live: AppSnapshot) {
        if needsDiscardConfirm {
            pendingConflictJumpDate = date
            showDiscardConfirm = true
        } else {
            if existingTask != nil && isDirty && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                saveTask(shouldDismiss: false)
            }
            jumpToTimetable(date: date, live: live)
        }
    }

    private func jumpToTimetable(date: LocalDate, live: AppSnapshot) {
        if let sem = live.currentSemester {
            let week = SemesterCalendar(semester: sem).weekOf(date)
            if week >= 1 && week <= sem.totalWeeks {
                router.requestedTimetableWeek = week
            }
        }
        router.selectedTab = .timetable
        dismiss()
    }

    // MARK: - Lifecycle, When Sync & Persistence

    private func clearWhenAndTokens(parsedTokens: [QuickToken]) {
        dueBeforeNextClass = false
        whenPick = nil
        preservedStartDate = nil
        repeatFreq = nil
        repeatInterval = 1
        repeatUntil = nil
        repeatByDays = []
        repeatByMonths = []
        remindMinutesList = []
        remindPersistent = false
        stripTokens([.date, .time, .remind], from: parsedTokens)
    }

    private func handleBackOrClose() {
        if existingTask != nil {
            if isDirty && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                saveTask(shouldDismiss: true)
            } else {
                didCommitOrDiscard = true
                dismiss()
            }
        } else {
            if needsDiscardConfirm {
                showDiscardConfirm = true
            } else {
                didCommitOrDiscard = true
                dismiss()
            }
        }
    }

    private func loadInitialStateIfNeeded() {
        guard !didLoad else { return }
        didLoad = true

        if let task = existingTask {
            title = task.title
            locationText = task.extra["location"] ?? ""
            note = task.note
            priority = task.priority
            listId = task.listId
            courseId = task.courseId
            courseWeek = task.courseWeek
            dueBeforeNextClass = task.dueBeforeNextClass
            isDone = task.done

            if let block = task.blockStart {
                whenPick = WhenPick(date: block.date, start: block.time, minutes: task.blockMinutes ?? 30)
            } else if let due = task.due {
                whenPick = WhenPick(date: due.date, start: task.dueHasTime ? due.time : nil, minutes: nil)
            }
            preservedStartDate = task.startDate
            estimateMinutes = task.estimateMinutes

            if let rep = task.`repeat` {
                repeatFreq = rep.freq
                repeatInterval = max(1, rep.interval)
                repeatByDays = rep.byDays
                repeatByMonths = rep.byMonths
                repeatUntil = rep.until
                preservedRepeatCount = rep.count
                preservedRepeatExDates = rep.exDates
            }
            remindMinutesList = task.effectiveRemindMinutes
            remindPersistent = task.remindPersistent
            tags = task.tags
            attachments = task.attachments
            if let colsStr = task.extra["imageCols"], let cols = Int(colsStr) {
                imageCols = cols
            }
            subtasks = TaskLogic.subtasks(container.liveSnapshot.tasks, parentId: task.id).map {
                SubtaskDraft(id: $0.id, title: $0.title, done: $0.done, existing: $0)
            }
        } else if let draft {
            title = draft.title
            priority = draft.priority
            listId = draft.listId
            pendingListName = draft.pendingListName
            courseId = draft.courseId
            courseWeek = draft.courseWeek
            dueBeforeNextClass = draft.dueBeforeNextClass
            if let block = draft.blockStart {
                whenPick = WhenPick(date: block.date, start: block.time, minutes: draft.blockMinutes ?? 30)
            } else if let due = draft.due {
                whenPick = WhenPick(date: due.date, start: draft.dueHasTime ? due.time : nil, minutes: nil)
            }
            preservedStartDate = draft.startDate
            if let rep = draft.repeatRule {
                repeatFreq = rep.freq
                repeatInterval = max(1, rep.interval)
                repeatByDays = rep.byDays
                repeatByMonths = rep.byMonths
                repeatUntil = rep.until
            }
            remindMinutesList = draft.remindMinutesList
            remindPersistent = draft.remindPersistent
            tags = draft.tags
        } else {
            if let initialTitle { title = initialTitle }
            if let initialDate {
                whenPick = WhenPick(date: initialDate)
            }
            if let initialCourseId {
                courseId = initialCourseId
                courseWeek = initialCourseWeek
                dueBeforeNextClass = initialDate == nil
            }
        }

        if let w = whenPick {
            displayedMonthStart = w.date.withDayOfMonth(1)
        }
        if let cid = courseId {
            cachedCourseSessions = courseSessionOptions(courseId: cid, live: container.liveSnapshot)
        }
        initialSignature = currentSignature
    }

    private func addTag() {
        let trimmed = newTagText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^@+", with: "", options: .regularExpression)
        guard !trimmed.isEmpty else { return }
        if !tags.contains(where: { $0.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }) {
            withAnimation(GokeMotion.snappy(policy: performance)) {
                tags.append(trimmed)
            }
        }
        newTagText = ""
    }

    private func appendSubtask() {
        let trimmed = newSubtaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        withAnimation(GokeMotion.snappy(policy: performance)) {
            subtasks.append(
                SubtaskDraft(
                    id: UUID().uuidString.lowercased(),
                    title: trimmed,
                    done: false,
                    existing: nil
                )
            )
        }
        newSubtaskTitle = ""
    }

    private func saveTask(shouldDismiss: Bool) {
        // Flush any uncommitted newSubtaskTitle automatically before saving!
        let pendingSub = newSubtaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        var finalSubtasks = subtasks
        if !pendingSub.isEmpty {
            finalSubtasks.append(
                SubtaskDraft(
                    id: UUID().uuidString.lowercased(),
                    title: pendingSub,
                    done: false,
                    existing: nil
                )
            )
            subtasks = finalSubtasks
            newSubtaskTitle = ""
        }

        let now = LocalDateTime.now()
        let parsedTitle = smartTitleParse(now: now)
        let effectiveWhen = resolvedWhenPick(from: parsedTitle)
        let effectiveRemind = resolvedRemindList(from: parsedTitle)
        let effectivePersistent = resolvedRemindPersistent(from: parsedTitle, effectiveList: effectiveRemind)

        // Strip auto-applied DATE/TIME/REMIND tokens cleanly from title if non-empty body remains
        let usedSmartWhen = (whenPick == nil && !dueBeforeNextClass && effectiveWhen != nil)
        let usedSmartRemind = (remindMinutesList.isEmpty && !effectiveRemind.isEmpty)
        let finalTitle: String = {
            if usedSmartWhen || usedSmartRemind {
                var stripKinds: Set<QuickTokenKind> = []
                if usedSmartWhen { stripKinds.formUnion([.date, .time]) }
                if usedSmartRemind { stripKinds.insert(.remind) }
                let rewritten = QuickAddParser.rewriteQuickField(
                    current: title,
                    tokens: parsedTitle.tokens,
                    kinds: stripKinds,
                    add: nil
                ).text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !rewritten.isEmpty {
                    return rewritten
                }
            }
            return title.trimmingCharacters(in: .whitespacesAndNewlines)
        }()

        guard !finalTitle.isEmpty else { return }
        didCommitOrDiscard = true

        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var changes: [Change] = []

        // Auto-create pending #listName if transferred from QuickAdd
        var resolvedListId = listId
        if resolvedListId == nil,
           let rawListName = pendingListName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawListName.isEmpty {
            let newList = TaskList(
                name: rawListName,
                colorIndex: (container.liveSnapshot.lists.count + 1) % max(theme.courseColors.count, 1),
                sort: container.liveSnapshot.lists.count,
                updatedAt: nowMillis
            )
            changes.append(.add(after: .taskList(newList)))
            resolvedListId = newList.id
        }

        let resolvedDue: LocalDateTime?
        let resolvedDueHasTime: Bool
        let resolvedBlockStart: LocalDateTime?
        let resolvedBlockMinutes: Int?
        let resolvedStartDate: LocalDate?

        if dueBeforeNextClass {
            resolvedDue = nil
            resolvedDueHasTime = false
            resolvedBlockStart = nil
            resolvedBlockMinutes = nil
            resolvedStartDate = nil
        } else if let wp = effectiveWhen {
            // Time-block sets due = blockStart + blockMinutes!
            resolvedDue = wp.resolvedDue
            resolvedDueHasTime = wp.resolvedDueHasTime
            resolvedBlockStart = wp.resolvedBlockStart
            resolvedBlockMinutes = wp.resolvedBlockMinutes
            resolvedStartDate = preservedStartDate
        } else {
            resolvedDue = nil
            resolvedDueHasTime = false
            resolvedBlockStart = nil
            resolvedBlockMinutes = nil
            resolvedStartDate = preservedStartDate
        }

        let resolvedRepeat: Recurrence? = repeatFreq.map { freq in
            Recurrence(
                freq: freq,
                interval: max(1, repeatInterval),
                byDays: (freq == .WEEKLY || freq == .MONTHLY || freq == .YEARLY) ? repeatByDays : [],
                until: repeatUntil,
                count: preservedRepeatCount,
                exDates: preservedRepeatExDates,
                byMonths: freq == .YEARLY ? repeatByMonths : []
            )
        }

        var nextExtra = existingTask?.extra ?? [:]
        let trimmedLocation = locationText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedLocation.isEmpty {
            nextExtra.removeValue(forKey: "location")
        } else {
            nextExtra["location"] = trimmedLocation
        }
        if let imageCols {
            nextExtra["imageCols"] = String(min(max(imageCols, 1), 3))
        } else {
            nextExtra.removeValue(forKey: "imageCols")
        }

        let parentIdValue = existingTask?.id ?? UUID().uuidString.lowercased()
        let baseTask = GokeTask(
            id: parentIdValue,
            title: finalTitle,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            listId: resolvedListId,
            tags: tags,
            priority: priority,
            startDate: resolvedStartDate,
            due: resolvedDue,
            dueHasTime: resolvedDueHasTime,
            estimateMinutes: estimateMinutes,
            done: isDone,
            doneAt: isDone ? (existingTask?.doneAt ?? nowMillis) : nil,
            dropped: isDone ? (existingTask?.dropped ?? false) : false,
            parentId: existingTask?.parentId,
            repeat: resolvedRepeat,
            remindMinutes: effectiveRemind.first,
            remindPersistent: effectivePersistent,
            courseId: courseId,
            dueBeforeNextClass: courseId != nil && dueBeforeNextClass,
            blockStart: resolvedBlockStart,
            blockMinutes: resolvedBlockMinutes,
            sortOrder: existingTask?.sortOrder ?? 0,
            source: existingTask?.source ?? .MANUAL,
            extra: nextExtra,
            attachments: attachments,
            updatedAt: nowMillis,
            deletedAt: nil,
            userId: existingTask?.userId,
            remindMinutesList: effectiveRemind
        )
        let updatedTask = baseTask.withCourseLink(
            courseId: courseId,
            courseWeek: courseWeek,
            dueBeforeNextClass: dueBeforeNextClass
        )

        if let existingTask {
            changes.append(.modify(before: .task(existingTask), after: .task(updatedTask)))
        } else {
            changes.append(.add(after: .task(updatedTask)))
        }

        // Reconcile subtasks atomically
        let existingSubtasks = existingTask.map { TaskLogic.subtasks(container.liveSnapshot.tasks, parentId: $0.id) } ?? []
        let keptIds = Set(finalSubtasks.map(\.id))
        for removed in existingSubtasks where !keptIds.contains(removed.id) {
            changes.append(.remove(before: .task(removed)))
        }
        for (idx, subDraft) in finalSubtasks.enumerated() {
            let subTitle = subDraft.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !subTitle.isEmpty else { continue }
            if let oldSub = subDraft.existing {
                var nextSub = oldSub
                nextSub.title = subTitle
                nextSub.done = subDraft.done
                nextSub.doneAt = subDraft.done ? (oldSub.doneAt ?? nowMillis) : nil
                nextSub.listId = resolvedListId
                nextSub.sortOrder = idx
                nextSub.updatedAt = nowMillis
                if !Record.task(oldSub).hasSameContent(as: .task(nextSub)) {
                    changes.append(.modify(before: .task(oldSub), after: .task(nextSub)))
                }
            } else {
                let newSub = GokeTask(
                    id: subDraft.id,
                    title: subTitle,
                    listId: resolvedListId,
                    done: subDraft.done,
                    doneAt: subDraft.done ? nowMillis : nil,
                    parentId: parentIdValue,
                    sortOrder: idx,
                    source: .MANUAL,
                    updatedAt: nowMillis
                )
                changes.append(.add(after: .task(newSub)))
            }
        }

        let cs = ChangeSet(
            description: existingTask == nil ? "新建待办「\(finalTitle)」" : "更新待办「\(finalTitle)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        let label = contextualSaveLabel(
            isNew: existingTask == nil,
            effectiveWhen: effectiveWhen,
            resolvedStartDate: resolvedStartDate,
            today: now.date
        )
        Task {
            let ok = await actions.commit(cs, label: label)
            if ok {
                onCommitted?()
                if shouldDismiss { dismiss() }
            } else {
                didCommitOrDiscard = false
            }
        }
    }

    private func contextualSaveLabel(
        isNew: Bool,
        effectiveWhen: WhenPick?,
        resolvedStartDate: LocalDate?,
        today: LocalDate
    ) -> String {
        guard isNew else { return "已保存更改" }
        let courseName = courseId.flatMap { cid in
            container.liveSnapshot.courses.first(where: { $0.id == cid })?.name
        }
        if dueBeforeNextClass, let courseName {
            return "已加入「\(courseName)」课前待办"
        }
        if let wp = effectiveWhen {
            return "已加入 \(GokeWhenFormatter.formatWhenPick(wp, today: today))"
        }
        if let s = resolvedStartDate {
            return s == today ? "已加入今天" : "已加入 \(TodoDateFormatter.shortDate(s))"
        }
        if let courseName {
            return "已关联至「\(courseName)」"
        }
        return "已加入收集箱"
    }

    private func deleteExistingTask() {
        guard let existingTask else { return }
        didCommitOrDiscard = true
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var changes: [Change] = [.remove(before: .task(existingTask))]
        for sub in TaskLogic.subtasks(container.liveSnapshot.tasks, parentId: existingTask.id) {
            changes.append(.remove(before: .task(sub)))
        }
        let cs = ChangeSet(
            description: "删除待办「\(existingTask.title)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: "已移入回收站")
            if ok { dismiss() }
        }
    }

    private func courseSessionOptions(courseId: String, live: AppSnapshot) -> [CourseOccurrence] {
        guard let semester = live.currentSemester,
              let course = live.courses.first(where: { $0.id == courseId && $0.deletedAt == nil })
        else { return [] }
        return course.weeks.sorted().compactMap { w in
            CourseExpander.occurrence(
                semester: semester,
                courses: live.courses,
                exceptions: live.exceptions,
                courseId: course.id,
                originalWeek: w
            )
        }.sorted { $0.start < $1.start }
    }
}

// MARK: - MorningTidySheet (Frameless Mint Paper)

/// Overdue-task triage sheet matching Android `MorningTidySheet`:
/// uses `effectiveDue` timeline `.OVERDUE` bucket, `TaskLogic.rescheduled(..., clearTimeIfPast:)`
/// when moving to Today, batch Drop ("全部不做了"), double-tap `handledIds` guard, and auto-dismiss.
struct MorningTidySheet: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var handledIds: Set<String> = []
    @State private var sawNonEmpty: Bool = false

    init() {}

    private func overdueTasks(live: AppSnapshot, now: LocalDateTime) -> [GokeTask] {
        let sections = TaskLogic.timeline(live.tasks, now: now) { task in
            TaskLogic.effectiveDue(
                task: task,
                semester: live.currentSemester,
                courses: live.courses,
                exceptions: live.exceptions,
                now: now
            )
        }
        return sections.first(where: { $0.bucket == .OVERDUE })?.tasks ?? []
    }

    var body: some View {
        let now = LocalDateTime.now()
        let live = container.liveSnapshot
        let overdue = overdueTasks(live: live, now: now)

        NavigationStack {
            Group {
                if overdue.isEmpty {
                    GokeEmptyState(
                        systemImage: "sparkles",
                        title: "逾期已清空",
                        primaryActionTitle: "完成",
                        onPrimaryAction: { dismiss() }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.paper)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: GokeSpacing.lg) {
                            // Batch Quick Actions Card
                            GokePaperCard {
                                VStack(alignment: .leading, spacing: GokeSpacing.sm) {
                                    HStack(spacing: 8) {
                                        tidyBatchPill("全部改到今天", icon: "sun.max", tint: theme.accent) {
                                            deferAll(overdue, to: now.date, now: now, baseLabel: "已全部移至今日")
                                        }
                                        tidyBatchPill("全部改到明天", icon: "sunrise", tint: theme.accent) {
                                            deferAll(overdue, to: now.date.addingDays(1), now: now, baseLabel: "已全部顺延至明日")
                                        }
                                    }

                                    Button {
                                        dropAll(overdue)
                                    } label: {
                                        Label("全部不做了", systemImage: "xmark.circle")
                                            .font(GokeTypography.labelLarge)
                                            .foregroundStyle(theme.removed)
                                            .frame(maxWidth: .infinity, minHeight: 38)
                                            .background(
                                                RoundedRectangle(cornerRadius: GokeRadius.sm, style: .continuous)
                                                    .fill(theme.removed.opacity(0.1))
                                            )
                                    }
                                    .buttonStyle(.mintCompact)
                                }
                            }

                            // Per-task rows
                            VStack(spacing: 0) {
                                ForEach(Array(overdue.enumerated()), id: \.element.id) { idx, task in
                                    if idx > 0 {
                                        Rectangle()
                                            .fill(theme.outlineVariant.opacity(0.45))
                                            .frame(height: 0.5)
                                            .padding(.leading, GokeSpacing.md)
                                    }
                                    tidyTaskRow(task, live: live, now: now)
                                }
                            }
                            .background(
                                RoundedRectangle(cornerRadius: GokeRadius.lg, style: .continuous)
                                    .fill(theme.surface)
                            )
                            .animation(GokeMotion.snappy(reduceMotion: reduceMotion), value: overdue.map(\.id))
                        }
                        .padding(.horizontal, GokeSpacing.lg)
                        .padding(.vertical, GokeSpacing.md)
                    }
                    .background(theme.paper)
                }
            }
            .toolbarBackground(theme.paper, for: .navigationBar)
            .navigationTitle(overdue.isEmpty ? "整理逾期" : "整理 \(overdue.count) 条逾期")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                if !overdue.isEmpty { sawNonEmpty = true }
            }
            .onChange(of: overdue.isEmpty) { _, isEmpty in
                if isEmpty && sawNonEmpty { dismiss() }
            }
        }
        .gokeSheet(detents: [.medium, .large])
    }

    private func tidyBatchPill(_ title: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(GokeTypography.labelMedium.weight(.semibold))
                .foregroundStyle(theme.onAccentContainer)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(
                    RoundedRectangle(cornerRadius: GokeRadius.sm, style: .continuous)
                        .fill(theme.accentContainer)
                )
        }
        .buttonStyle(.mintCompact)
    }

    private func tidyTaskRow(_ task: GokeTask, live: AppSnapshot, now: LocalDateTime) -> some View {
        let effDue = TaskLogic.effectiveDue(
            task: task,
            semester: live.currentSemester,
            courses: live.courses,
            exceptions: live.exceptions,
            now: now
        )
        let disabled = handledIds.contains(task.id)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                let targetId = task.id
                let routerRef = router
                dismiss()
                Task { @MainActor in
                    routerRef.present(.todoEdit(taskId: targetId))
                }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title)
                        .font(GokeTypography.bodyLarge)
                        .foregroundStyle(theme.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if let due = effDue {
                        Label(
                            "原定 \(TodoDateFormatter.dueLabel(due: due, hasTime: task.dueHasTime || task.dueBeforeNextClass, now: now, dueBeforeNextClass: task.dueBeforeNextClass))",
                            systemImage: "clock"
                        )
                        .font(GokeTypography.labelMedium)
                        .monospacedDigit()
                        .foregroundStyle(theme.removed)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.mintRow)

            HStack(spacing: 6) {
                tidyInlineAction("今日", tint: theme.accent, disabled: disabled) {
                    reschedule(task, to: now.date, now: now, baseLabel: "已移至今天")
                }
                tidyInlineAction("明日", tint: theme.accent, disabled: disabled) {
                    reschedule(task, to: now.date.addingDays(1), now: now, baseLabel: "已移至明天")
                }
                tidyInlineAction("完成", tint: theme.added, disabled: disabled) {
                    complete(task, now: now)
                }
                Spacer(minLength: 0)
                tidyInlineAction("不做了", tint: theme.muted, disabled: disabled) {
                    dropTask(task)
                }
            }
        }
        .padding(.horizontal, GokeSpacing.md)
        .padding(.vertical, 12)
    }

    private func tidyInlineAction(_ title: String, tint: Color, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(GokeTypography.labelMedium.weight(.semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 11)
                .frame(minHeight: 30)
                .background(Capsule().fill(tint.opacity(0.12)))
        }
        .buttonStyle(.mintCompact)
        .disabled(disabled)
    }

    private func reschedule(_ task: GokeTask, to targetDate: LocalDate, now: LocalDateTime, baseLabel: String) {
        guard handledIds.insert(task.id).inserted else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let result = TaskLogic.rescheduled(
            task,
            to: targetDate,
            nowMillis: nowMillis,
            clearTimeIfPast: targetDate == now.date ? now : nil
        )
        let cs = ChangeSet(
            description: "调整「\(task.title)」日期",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.modify(before: .task(task), after: .task(result.task))]
        )
        let label = result.clearedPastTime ? "\(baseLabel)（已清除过期时间）" : baseLabel
        Task {
            let ok = await actions.commit(cs, label: label)
            if !ok { handledIds.remove(task.id) }
        }
    }

    private func deferAll(_ tasks: [GokeTask], to targetDate: LocalDate, now: LocalDateTime, baseLabel: String) {
        let pending = tasks.filter { !handledIds.contains($0.id) }
        guard !pending.isEmpty else { return }
        for t in pending { handledIds.insert(t.id) }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var anyClearedPastTime = false
        let changes: [Change] = pending.map { task in
            let result = TaskLogic.rescheduled(
                task,
                to: targetDate,
                nowMillis: nowMillis,
                clearTimeIfPast: targetDate == now.date ? now : nil
            )
            if result.clearedPastTime { anyClearedPastTime = true }
            return .modify(before: .task(task), after: .task(result.task))
        }
        let cs = ChangeSet(
            description: "晨间整理：顺延 \(pending.count) 项待办",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        let label = anyClearedPastTime ? "\(baseLabel)（已清除过期时间）" : baseLabel
        Task {
            let ok = await actions.commit(cs, label: label)
            if !ok {
                for t in pending { handledIds.remove(t.id) }
            }
        }
    }

    private func dropAll(_ tasks: [GokeTask]) {
        let pending = tasks.filter { !handledIds.contains($0.id) }
        guard !pending.isEmpty else { return }
        for t in pending { handledIds.insert(t.id) }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let changes: [Change] = pending.map { task in
            var updated = task
            updated.done = true
            updated.dropped = true
            updated.doneAt = nowMillis
            updated.updatedAt = nowMillis
            return .modify(before: .task(task), after: .task(updated))
        }
        let cs = ChangeSet(
            description: "晨间整理：放弃 \(pending.count) 项待办",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: "已放弃 \(pending.count) 项待办")
            if !ok {
                for t in pending { handledIds.remove(t.id) }
            }
        }
    }

    private func complete(_ task: GokeTask, now: LocalDateTime) {
        guard handledIds.insert(task.id).inserted else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let (finished, next) = TaskLogic.complete(task, nowMillis: nowMillis, now: now)
        var changes: [Change] = [.modify(before: .task(task), after: .task(finished))]
        if let next { changes.append(.add(after: .task(next))) }
        let cs = ChangeSet(
            description: "完成「\(task.title)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: "已完成「\(task.title)」")
            if !ok { handledIds.remove(task.id) }
        }
    }

    private func dropTask(_ task: GokeTask) {
        guard handledIds.insert(task.id).inserted else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var updated = task
        updated.done = true
        updated.dropped = true
        updated.doneAt = nowMillis
        updated.updatedAt = nowMillis
        let cs = ChangeSet(
            description: "放弃「\(task.title)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: [.modify(before: .task(task), after: .task(updated))]
        )
        Task {
            let ok = await actions.commit(cs, label: "已放弃「\(task.title)」")
            if !ok { handledIds.remove(task.id) }
        }
    }
}

// MARK: - RescheduleTaskSheet (Frameless Mint Paper)

/// Reschedule sheet supporting single OR multi-task selection, `clearTimeIfPast` when moving to Today,
/// Saturday `"本周末"` preset, compact month calendar, plus Drop ("不做了") and Delete ("删除") actions.
struct RescheduleTaskSheet: View {
    let taskIds: [String]
    let onCompleted: (() -> Void)?

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var selectedDate: LocalDate = LocalDate.today()
    @State private var displayedMonthStart: LocalDate = LocalDate.today().withDayOfMonth(1)
    @State private var preserveTime: Bool = true
    @State private var didInit: Bool = false

    init(taskId: String) {
        self.taskIds = [taskId]
        self.onCompleted = nil
    }

    init(taskIds: [String], onCompleted: (() -> Void)? = nil) {
        self.taskIds = taskIds
        self.onCompleted = onCompleted
    }

    private var targetTasks: [GokeTask] {
        let idSet = Set(taskIds)
        return container.liveSnapshot.tasks.filter { $0.deletedAt == nil && idSet.contains($0.id) }
    }

    var body: some View {
        let now = LocalDateTime.now()
        let today = now.date
        let saturday = TodoQuickHelpers.nextOrSameSaturday(from: today)
        let nextMonday = today.startOfWeekMonday.addingWeeks(1)
        let tasks = targetTasks

        NavigationStack {
            Group {
                if tasks.isEmpty {
                    GokeEmptyState(
                        systemImage: "questionmark.circle",
                        title: "未找到该待办"
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.paper)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: GokeSpacing.lg) {
                            // Task Header Card
                            GokePaperCard {
                                if tasks.count == 1, let single = tasks.first {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(single.title)
                                            .font(GokeTypography.titleMedium.weight(.semibold))
                                            .foregroundStyle(theme.ink)
                                            .lineLimit(2)
                                        if let due = single.due {
                                            Text("当前：\(TodoDateFormatter.dueLabel(due: due, hasTime: single.dueHasTime, now: now))")
                                                .font(GokeTypography.labelMedium)
                                                .monospacedDigit()
                                                .foregroundStyle(theme.muted)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                } else {
                                    Text("已选 \(tasks.count) 项")
                                        .font(GokeTypography.titleMedium.weight(.semibold))
                                        .foregroundStyle(theme.ink)
                                        .monospacedDigit()
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }

                            // Quick Reschedule Presets
                            VStack(spacing: 0) {
                                presetRow(tasks: tasks, title: "今天", subtitle: TodoDateFormatter.shortDate(today), icon: "sun.max", date: today, now: now)
                                rowDivider
                                presetRow(tasks: tasks, title: "明天", subtitle: TodoDateFormatter.shortDate(today.addingDays(1)), icon: "sunrise", date: today.addingDays(1), now: now)
                                rowDivider
                                presetRow(tasks: tasks, title: "本周末", subtitle: TodoDateFormatter.shortDate(saturday), icon: "calendar", date: saturday, now: now)
                                rowDivider
                                presetRow(tasks: tasks, title: "下周一", subtitle: TodoDateFormatter.shortDate(nextMonday), icon: "arrow.right.circle", date: nextMonday, now: now)
                                rowDivider
                                Button {
                                    applyDate(tasks: tasks, targetDate: nil, now: now)
                                } label: {
                                    HStack(spacing: GokeSpacing.md) {
                                        Image(systemName: "calendar.badge.minus")
                                            .font(.system(size: 16, weight: .medium))
                                            .foregroundStyle(theme.muted)
                                            .frame(width: 22)
                                        Text("无日期（收集箱）")
                                            .font(GokeTypography.bodyLarge)
                                            .foregroundStyle(theme.muted)
                                        Spacer()
                                    }
                                    .padding(.horizontal, GokeSpacing.md)
                                    .frame(minHeight: 48)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.mintRow)
                            }
                            .background(
                                RoundedRectangle(cornerRadius: GokeRadius.lg, style: .continuous)
                                    .fill(theme.surface)
                            )

                            // Compact Month Calendar + Apply
                            VStack(spacing: GokeSpacing.sm) {
                                GokeCompactMonthGrid(
                                    displayedMonthStart: $displayedMonthStart,
                                    selectedDate: selectedDate,
                                    today: today
                                ) { picked in
                                    selectedDate = picked
                                    displayedMonthStart = picked.withDayOfMonth(1)
                                }

                                if tasks.contains(where: \.dueHasTime) {
                                    Toggle("保留时间", isOn: $preserveTime)
                                        .font(GokeTypography.bodyMedium)
                                        .foregroundStyle(theme.ink)
                                        .padding(.horizontal, GokeSpacing.md)
                                        .padding(.vertical, 10)
                                        .background(
                                            RoundedRectangle(cornerRadius: GokeRadius.md, style: .continuous)
                                                .fill(theme.surface)
                                        )
                                }

                                Button {
                                    applyDate(tasks: tasks, targetDate: selectedDate, now: now)
                                } label: {
                                    Text("应用 \(TodoDateFormatter.shortDate(selectedDate))")
                                        .font(GokeTypography.labelLarge.weight(.semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(theme.onAccent)
                                        .frame(maxWidth: .infinity, minHeight: 46)
                                        .background(
                                            RoundedRectangle(cornerRadius: GokeRadius.lg, style: .continuous)
                                                .fill(theme.accent)
                                        )
                                }
                                .buttonStyle(.mintCompact)
                            }

                            // More Actions
                            VStack(spacing: 0) {
                                if tasks.count == 1, let single = tasks.first {
                                    Button {
                                        let targetId = single.id
                                        let routerRef = router
                                        dismiss()
                                        Task { @MainActor in
                                            routerRef.present(.todoEdit(taskId: targetId))
                                        }
                                    } label: {
                                        HStack(spacing: GokeSpacing.md) {
                                            Image(systemName: "pencil")
                                                .font(.system(size: 16, weight: .medium))
                                                .foregroundStyle(theme.ink)
                                                .frame(width: 22)
                                            Text("编辑详情")
                                                .font(GokeTypography.bodyLarge)
                                                .foregroundStyle(theme.ink)
                                            Spacer()
                                        }
                                        .padding(.horizontal, GokeSpacing.md)
                                        .frame(minHeight: 48)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.mintRow)
                                    rowDivider
                                }

                                Button {
                                    dropTasks(tasks)
                                } label: {
                                    HStack(spacing: GokeSpacing.md) {
                                        Image(systemName: "xmark.circle")
                                            .font(.system(size: 16, weight: .medium))
                                            .foregroundStyle(theme.muted)
                                            .frame(width: 22)
                                        Text("不做了")
                                            .font(GokeTypography.bodyLarge)
                                            .foregroundStyle(theme.muted)
                                        Spacer()
                                    }
                                    .padding(.horizontal, GokeSpacing.md)
                                    .frame(minHeight: 48)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.mintRow)

                                rowDivider

                                Button(role: .destructive) {
                                    deleteTasks(tasks)
                                } label: {
                                    HStack(spacing: GokeSpacing.md) {
                                        Image(systemName: "trash")
                                            .font(.system(size: 16, weight: .medium))
                                            .foregroundStyle(theme.removed)
                                            .frame(width: 22)
                                        Text("删除")
                                            .font(GokeTypography.bodyLarge)
                                            .foregroundStyle(theme.removed)
                                        Spacer()
                                    }
                                    .padding(.horizontal, GokeSpacing.md)
                                    .frame(minHeight: 48)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.mintRow)
                            }
                            .background(
                                RoundedRectangle(cornerRadius: GokeRadius.lg, style: .continuous)
                                    .fill(theme.surface)
                            )
                        }
                        .padding(.horizontal, GokeSpacing.lg)
                        .padding(.vertical, GokeSpacing.md)
                    }
                    .background(theme.paper)
                }
            }
            .toolbarBackground(theme.paper, for: .navigationBar)
            .navigationTitle(tasks.count > 1 ? "批量改期" : "改期")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                if !didInit {
                    didInit = true
                    if let due = tasks.first?.due {
                        selectedDate = due.date
                        displayedMonthStart = due.date.withDayOfMonth(1)
                    }
                }
            }
        }
        .gokeSheet(detents: [.medium, .large])
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(theme.outlineVariant.opacity(0.45))
            .frame(height: 0.5)
            .padding(.leading, 48)
    }

    private func presetRow(
        tasks: [GokeTask],
        title: String,
        subtitle: String,
        icon: String,
        date: LocalDate,
        now: LocalDateTime
    ) -> some View {
        Button {
            applyDate(tasks: tasks, targetDate: date, now: now)
        } label: {
            HStack(spacing: GokeSpacing.md) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(theme.accent)
                    .frame(width: 22)
                Text(title)
                    .font(GokeTypography.bodyLarge)
                    .foregroundStyle(theme.ink)
                Spacer()
                Text(subtitle)
                    .font(GokeTypography.bodyMedium)
                    .monospacedDigit()
                    .foregroundStyle(theme.muted)
            }
            .padding(.horizontal, GokeSpacing.md)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.mintRow)
    }

    private func applyDate(tasks: [GokeTask], targetDate: LocalDate?, now: LocalDateTime) {
        guard !tasks.isEmpty else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var anyClearedPastTime = false
        let changes: [Change] = tasks.map { task in
            if let targetDate {
                if preserveTime {
                    let result = TaskLogic.rescheduled(
                        task,
                        to: targetDate,
                        nowMillis: nowMillis,
                        clearTimeIfPast: targetDate == now.date ? now : nil
                    )
                    if result.clearedPastTime { anyClearedPastTime = true }
                    return .modify(before: .task(task), after: .task(result.task))
                } else {
                    var updated = task
                    updated.startDate = nil
                    updated.blockStart = nil
                    updated.dueBeforeNextClass = false
                    updated.due = targetDate.atTime(.endOfDay)
                    updated.dueHasTime = false
                    updated.updatedAt = nowMillis
                    return .modify(before: .task(task), after: .task(updated))
                }
            } else {
                let result = TaskLogic.rescheduled(task, to: nil, nowMillis: nowMillis)
                return .modify(before: .task(task), after: .task(result.task))
            }
        }

        let desc = tasks.count == 1
            ? "调整「\(tasks[0].title)」截止日期"
            : "批量调整 \(tasks.count) 项待办日期"
        let cs = ChangeSet(
            description: desc,
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        let baseLabel = targetDate.map { "已改期至 \(TodoDateFormatter.shortDate($0))" } ?? "已清除截止日期"
        let label = anyClearedPastTime ? "\(baseLabel)（已清除过期时间）" : baseLabel
        Task {
            let ok = await actions.commit(cs, label: label)
            if ok {
                onCompleted?()
                dismiss()
            }
        }
    }

    private func dropTasks(_ tasks: [GokeTask]) {
        guard !tasks.isEmpty else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let changes: [Change] = tasks.map { task in
            var updated = task
            updated.done = true
            updated.dropped = true
            updated.doneAt = nowMillis
            updated.updatedAt = nowMillis
            return .modify(before: .task(task), after: .task(updated))
        }
        let cs = ChangeSet(
            description: tasks.count == 1 ? "放弃「\(tasks[0].title)」" : "放弃 \(tasks.count) 项待办",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: tasks.count == 1 ? "已放弃「\(tasks[0].title)」" : "已放弃 \(tasks.count) 项待办")
            if ok {
                onCompleted?()
                dismiss()
            }
        }
    }

    private func deleteTasks(_ tasks: [GokeTask]) {
        guard !tasks.isEmpty else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var changes: [Change] = []
        for task in tasks {
            changes.append(.remove(before: .task(task)))
            for sub in TaskLogic.subtasks(container.liveSnapshot.tasks, parentId: task.id) {
                changes.append(.remove(before: .task(sub)))
            }
        }
        let cs = ChangeSet(
            description: tasks.count == 1 ? "删除「\(tasks[0].title)」" : "删除 \(tasks.count) 项待办",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: "已移入回收站")
            if ok {
                onCompleted?()
                dismiss()
            }
        }
    }
}
