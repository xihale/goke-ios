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
    var note: String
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
        note: String = "",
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
        self.note = note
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
        let spans =
            isUntouchedDatelessExisting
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
                            timeRange:
                                "\(TodoDateFormatter.hhmm(occ.start.time))–\(TodoDateFormatter.hhmm(occ.end.time))",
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

/// Native Reminders-style task editor: a calm 4-section inset-grouped `Form` with
/// Title & Notes, Schedule, Organize, and Subtasks & progressive-disclosure Extras
/// (+ edit-only bottom Delete). Uses explicit Cancel/Save via `gokeEditorToolbar`.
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
    @State private var showTimePicker: Bool = false
    @State private var preservedStartDate: LocalDate?
    @State private var estimateMinutes: Int?

    // Progressive-disclosure flags for secondary fields in Section 4
    @State private var revealLocation: Bool = false
    @State private var revealTags: Bool = false
    @State private var revealAttachments: Bool = false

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
    @State private var showDeleteConfirm: Bool = false
    @State private var showCustomRepeatSheet: Bool = false
    @State private var showMultiRemindSheet: Bool = false
    @State private var pendingConflictJumpDate: LocalDate?
    @State private var didCommitOrDiscard: Bool = false
    @State private var cachedCourseSessions: [CourseOccurrence] = []

    // 1-tap bottom bar attachment pickers
    @State private var photoPickerItems: [PhotosPickerItem] = []
    @State private var showFileImporter: Bool = false
    @State private var isImportingAttachments: Bool = false
    @State private var existingFiles: Set<String> = []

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
            newTagText,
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
        if existingTask == nil {
            return !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isDirty
        }
        return isDirty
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
            scheduleSection(ctx)
            organizeSection(ctx)
            subtasksAndExtrasSection(ctx)
            if let existing = existingTask {
                existingTaskFooterSection(existing)
            }
        }
        .tint(theme.accent)
        .scrollDismissesKeyboard(.interactively)
        .navigationBarBackButtonHidden(!isSheet)
        .gokeEditorToolbar(
            title: existingTask == nil ? "新建待办" : "编辑待办",
            canSave: !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            isDirty: needsDiscardConfirm,
            onCancel: {
                didCommitOrDiscard = true
                dismiss()
            },
            onSave: { saveTask(shouldDismiss: true) }
        )
        .gokeKeyboardDoneToolbar()
        .toolbar {
            if existingTask != nil {
                ToolbarItem(placement: .topBarTrailing) {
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
                    } label: {
                        Image(systemName: "ellipsis.circle")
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
            switch result {
            case .failure:
                actions.showToast(message: "无法打开所选文件，请检查权限")
            case .success(let urls):
                guard !urls.isEmpty, !isImportingAttachments else { return }
                isImportingAttachments = true
                Task {
                    defer { isImportingAttachments = false }
                    var imported: [Attachment] = []
                    var failedCount = 0
                    for url in urls {
                        if let att = await TodoAttachmentStore.importFileURLAsync(url) {
                            imported.append(att)
                        } else {
                            failedCount += 1
                        }
                    }
                    if !imported.isEmpty {
                        for att in imported where !att.isImage {
                            existingFiles.insert(att.file)
                        }
                        withAnimation(GokeMotion.snappy(policy: performance)) {
                            attachments.append(contentsOf: imported)
                        }
                    }
                    if failedCount > 0 {
                        actions.showToast(
                            message: imported.isEmpty
                                ? "附件导入失败，请检查文件权限或格式"
                                : "已导入 \(imported.count) 个附件，\(failedCount) 个失败"
                        )
                    }
                }
            }
        }
        .onChange(of: photoPickerItems) { _, newItems in
            guard !newItems.isEmpty else { return }
            let itemsToLoad = newItems
            photoPickerItems = []
            guard !isImportingAttachments else { return }
            isImportingAttachments = true
            Task {
                defer { isImportingAttachments = false }
                var imported: [Attachment] = []
                var failedCount = 0
                for item in itemsToLoad {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        let contentType = item.supportedContentTypes.first(where: { $0.conforms(to: .image) })
                        if let attachment = await TodoAttachmentStore.importImageDataAsync(
                            data, contentType: contentType)
                        {
                            imported.append(attachment)
                        } else {
                            failedCount += 1
                        }
                    } else {
                        failedCount += 1
                    }
                }
                if !imported.isEmpty {
                    withAnimation(GokeMotion.snappy(policy: performance)) {
                        attachments.append(contentsOf: imported)
                    }
                }
                if failedCount > 0 {
                    actions.showToast(
                        message: imported.isEmpty
                            ? "图片导入失败，请重试"
                            : "已导入 \(imported.count) 张图片，\(failedCount) 张失败"
                    )
                }
            }
        }
        .confirmationDialog("放弃未保存的更改？", isPresented: $showDiscardConfirm, titleVisibility: .visible) {
            Button("放弃更改", role: .destructive) {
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
        .confirmationDialog("删除这条待办？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除待办", role: .destructive) {
                deleteExistingTask()
            }
            Button("取消", role: .cancel) {}
        } message: {
            if let existingTask {
                let subCount = TaskLogic.subtasks(ctx.live.tasks, parentId: existingTask.id).count
                if subCount > 0 {
                    Text("将同时移除 \(subCount) 条子任务，可在回收站恢复。")
                } else {
                    Text("可在回收站恢复。")
                }
            }
        }
        .sheet(isPresented: $showMultiRemindSheet) {
            TodoMultiRemindSheet(
                hasTime: ctx.effectiveWhen?.start != nil || dueBeforeNextClass,
                selectedMinutes: Binding(
                    get: { Set(ctx.effectiveRemind) },
                    set: { next in
                        let sorted = Reminders.normalize(Array(next))
                        if !sorted.isEmpty && ctx.effectiveWhen == nil && !dueBeforeNextClass {
                            updateWhen(ctx) { _ in }
                        }
                        remindMinutesList = sorted
                        if sorted.isEmpty { remindPersistent = false }
                        stripTokens([.remind], from: ctx.tokens)
                    }
                )
            )
            .gokeSheet(detents: [.medium, .large])
        }
        .sheet(isPresented: $showCustomRepeatSheet) {
            TodoCustomRepeatSheet(
                freq: $repeatFreq,
                interval: $repeatInterval,
                byDays: $repeatByDays,
                until: $repeatUntil,
                semesterEnd: ctx.semesterEnd,
                onEnsureDate: {
                    if ctx.effectiveWhen == nil {
                        updateWhen(ctx) { _ in }
                    }
                }
            )
            .gokeSheet(detents: [.medium, .large])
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
        .task(id: attachments.filter { !$0.isImage }.map(\.file)) {
            let currentFiles = attachments.filter { !$0.isImage }
            guard !currentFiles.isEmpty else {
                existingFiles = []
                return
            }
            let resolved = await TodoAttachmentStore.existingFilesAsync(for: currentFiles)
            guard !Task.isCancelled else { return }
            existingFiles = resolved
        }
    }

    // MARK: - Shared row chrome (native SF Symbols)

    private func nativeRowLabel(
        _ title: String,
        systemImage: String,
        isActive: Bool = false,
        activeTint: Color? = nil
    ) -> some View {
        Label {
            Text(title)
                .foregroundStyle(theme.ink)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(isActive ? (activeTint ?? theme.accent) : Color.secondary)
        }
    }

    // MARK: - Section 1: Title & Notes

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
                            let ringColor =
                                isDone
                                ? theme.accent
                                : (theme.priorityColor(priority) ?? theme.muted)
                            Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                                .font(GokeTypography.title.weight(.medium))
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
                    Label("已识别：\(smartSummary)", systemImage: "sparkles")
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(theme.accent)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 2)

            TextField("添加备注…", text: $note, axis: .vertical)
                .font(.body)
                .foregroundStyle(theme.ink)
                .lineLimit(2...8)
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

    // MARK: - Section 2: Schedule (Date, Time, Reminder, Repeat, Conflicts)

    @ViewBuilder
    private func scheduleSection(_ ctx: EditContext) -> some View {
        let overdue = isOverdue(ctx)
        let hasDate = ctx.effectiveWhen != nil
        let hasTime = ctx.effectiveWhen?.start != nil

        Section("时间与提醒") {
            // Date direct-tap row (1 tap enables today & opens inline graphical calendar)
            HStack(spacing: GokeSpacing.sm) {
                Button {
                    withAnimation(GokeMotion.snappy(policy: performance)) {
                        if !hasDate {
                            updateWhen(ctx) { _ in }
                            showDatePicker = true
                            showTimePicker = false
                        } else {
                            showDatePicker.toggle()
                            if showDatePicker { showTimePicker = false }
                        }
                    }
                } label: {
                    HStack(spacing: GokeSpacing.sm) {
                        nativeRowLabel(
                            "日期",
                            systemImage: "calendar",
                            isActive: hasDate,
                            activeTint: overdue ? theme.removed : theme.accent
                        )
                        Spacer(minLength: 8)
                        if let when = ctx.effectiveWhen {
                            HStack(spacing: 6) {
                                if overdue {
                                    Text("已逾期")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(theme.removed)
                                }
                                Text(dateRowSummary(when.date, today: ctx.today))
                                    .font(.subheadline.weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(overdue ? theme.removed : theme.accent)
                            }
                        } else {
                            Text("无")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if hasDate {
                    Button {
                        withAnimation(GokeMotion.snappy(policy: performance)) {
                            showDatePicker = false
                            showTimePicker = false
                            clearWhenAndTokens(parsedTokens: ctx.tokens)
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                            .gokeMinTapTarget(44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("清除日期")
                }
            }

            if showDatePicker, let when = ctx.effectiveWhen {
                DatePicker(
                    "日期",
                    selection: dateBinding(ctx, current: when.date),
                    displayedComponents: .date
                )
                .datePickerStyle(.graphical)
                .labelsHidden()
                .tint(theme.accent)
            }

            // Time direct-tap row (1 tap auto-enables Date + default time & opens inline wheel picker)
            HStack(spacing: GokeSpacing.sm) {
                Button {
                    withAnimation(GokeMotion.snappy(policy: performance)) {
                        if !hasTime {
                            updateWhen(ctx) { pick in
                                let isToday = pick.date == ctx.today
                                let hour = isToday ? min(ctx.nowMinute.time.hour + 1, 23) : 9
                                pick = WhenPick(date: pick.date, start: LocalTime(hour: hour, minute: 0), minutes: nil)
                            }
                            showTimePicker = true
                            showDatePicker = false
                        } else {
                            showTimePicker.toggle()
                            if showTimePicker { showDatePicker = false }
                        }
                    }
                } label: {
                    HStack(spacing: GokeSpacing.sm) {
                        nativeRowLabel("时间", systemImage: "clock", isActive: hasTime)
                        Spacer(minLength: 8)
                        if let start = ctx.effectiveWhen?.start {
                            Text(TodoDateFormatter.hhmm(start))
                                .font(.subheadline.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(theme.accent)
                        } else {
                            Text(hasDate ? "全天" : "无")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if hasTime {
                    Button {
                        withAnimation(GokeMotion.snappy(policy: performance)) {
                            showTimePicker = false
                            updateWhen(ctx) { pick in
                                pick = WhenPick(date: pick.date)
                            }
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                            .gokeMinTapTarget(44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("清除时间")
                }
            }

            if let when = ctx.effectiveWhen, let start = when.start {
                if showTimePicker {
                    DatePicker(
                        "开始时间",
                        selection: timeBinding(ctx, start),
                        displayedComponents: .hourAndMinute
                    )
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                }

                Picker(selection: durationBinding(ctx, when)) {
                    ForEach(durationOptions(current: when.minutes ?? 0), id: \.self) { mins in
                        Text(GokeWhenFormatter.formatShortDuration(mins)).tag(mins)
                    }
                } label: {
                    nativeRowLabel("时长", systemImage: "timer", isActive: (when.minutes ?? 0) > 0)
                }
                .pickerStyle(.menu)
                .tint(theme.muted)
            } else if !hasDate, dueBeforeNextClass {
                Label {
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
                            .foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: "bell.badge")
                        .foregroundStyle(theme.accent)
                }
            } else if !hasDate, let start = preservedStartDate {
                HStack {
                    nativeRowLabel(
                        start == ctx.today ? "计划今天" : "开始于 \(TodoDateFormatter.shortDate(start))",
                        systemImage: "play.circle",
                        isActive: true
                    )
                    Spacer()
                    Button("清除") {
                        withAnimation(GokeMotion.snappy(policy: performance)) {
                            preservedStartDate = nil
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.borderless)
                }
            }

            // Reminder (always visible; picking a reminder auto-enables today if Date is unset)
            Picker(selection: remindBinding(ctx)) {
                ForEach(remindOptions(ctx), id: \.minutes) { option in
                    Text(option.label).tag(option.minutes)
                }
                Text("多条提醒…").tag(-3)
            } label: {
                nativeRowLabel("提醒", systemImage: "bell", isActive: !ctx.effectiveRemind.isEmpty)
            }
            .pickerStyle(.menu)
            .tint(theme.muted)

            if !ctx.effectiveRemind.isEmpty {
                Toggle(isOn: remindPersistentBinding(ctx)) {
                    nativeRowLabel("持续提醒", systemImage: "bell.badge", isActive: ctx.effectivePersistent)
                }
                .tint(theme.accent)
            }

            // Repeat (always visible; picking a repeat rule auto-enables today if Date is unset)
            let choice = currentRepeatChoice(ctx)
            Picker(selection: repeatBinding(ctx)) {
                Text("不重复").tag(RepeatChoice.off)
                Text("每天").tag(RepeatChoice.daily)
                Text("工作日").tag(RepeatChoice.weekdays)
                Text("每周").tag(RepeatChoice.weekly)
                Text("每月").tag(RepeatChoice.monthly)
                Text("每年").tag(RepeatChoice.yearly)
                Text(choice == .custom ? customRepeatText(ctx) : "自定义…").tag(RepeatChoice.custom)
            } label: {
                nativeRowLabel("重复", systemImage: "repeat", isActive: choice != .off)
            }
            .pickerStyle(.menu)
            .tint(theme.muted)

            if !ctx.conflicts.isEmpty {
                ForEach(ctx.conflicts.prefix(4)) { item in
                    Button {
                        handleConflictTap(date: item.date, live: ctx.live)
                    } label: {
                        HStack(spacing: GokeSpacing.md) {
                            Image(systemName: item.isCourse ? "graduationcap" : "exclamationmark.triangle")
                                .foregroundStyle(theme.modified)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("冲突：\(item.title)")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(theme.ink)
                                    .lineLimit(1)
                                Text("\(TodoDateFormatter.shortDate(item.date)) · \(item.timeRange)")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .foregroundStyle(theme.ink)
                }
            }
        }
    }

    private func dateBinding(_ ctx: EditContext, current: LocalDate) -> Binding<Date> {
        Binding(
            get: { current.atTime(LocalTime(hour: 12, minute: 0)).toDate() },
            set: { next in
                let d = LocalDateTime.fromDate(next).date
                withAnimation(GokeMotion.snappy(policy: performance)) {
                    updateWhen(ctx) { $0.date = d }
                }
            }
        )
    }

    private func dateRowSummary(_ date: LocalDate, today: LocalDate) -> String {
        let weekday = "周\(GokeWhenFormatter.weekdayChar(date.dayOfWeek))"
        let diff = today.daysUntil(date)
        switch diff {
        case 0: return "今天 · \(date.month)月\(date.day)日"
        case 1: return "明天 · \(date.month)月\(date.day)日"
        case 2: return "后天 · \(date.month)月\(date.day)日"
        default:
            let base =
                date.year == today.year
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
                if choice == .custom {
                    showCustomRepeatSheet = true
                    return
                }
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
                withAnimation(GokeMotion.snappy(policy: performance)) {
                    if freq != nil, ctx.effectiveWhen == nil {
                        updateWhen(ctx) { _ in }
                    }
                    repeatFreq = freq
                    repeatInterval = 1
                    repeatByDays = days
                    repeatByMonths = []
                    repeatUntil = nil
                }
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
        let presets: [Int] =
            hasTime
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
                if value == -3 {
                    showMultiRemindSheet = true
                    return
                }
                if value == -2 {
                    showMultiRemindSheet = true
                    return
                }
                withAnimation(GokeMotion.snappy(policy: performance)) {
                    if value == -1 {
                        remindMinutesList = []
                        remindPersistent = false
                    } else {
                        if ctx.effectiveWhen == nil && !dueBeforeNextClass {
                            updateWhen(ctx) { _ in }
                        }
                        remindMinutesList = [value]
                    }
                    stripTokens([.remind], from: ctx.tokens)
                }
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

    // MARK: - Section 3: Organize (List, Course, Priority)

    private static let pendingListTag = "\u{0}pending"

    @ViewBuilder
    private func organizeSection(_ ctx: EditContext) -> some View {
        Section("分类与组织") {
            Picker(selection: listBinding(ctx)) {
                Text("收集箱").tag("")
                if let pending = pendingListName, listId == nil {
                    Text("#\(pending)（新建）").tag(Self.pendingListTag)
                }
                ForEach(ctx.lists) { list in
                    Text(list.name).tag(list.id)
                }
            } label: {
                nativeRowLabel(
                    "清单",
                    systemImage: "tray",
                    isActive: listId != nil || pendingListName != nil
                )
            }
            .pickerStyle(.menu)
            .tint(theme.muted)

            if !ctx.courses.isEmpty || courseId != nil {
                Picker(selection: courseBinding(ctx)) {
                    Text("无").tag("")
                    if let id = courseId, ctx.selectedCourse == nil,
                        let course = ctx.live.courses.first(where: { $0.id == id })
                    {
                        Text(course.name).tag(id)
                    }
                    ForEach(ctx.courses) { course in
                        Text(course.name).tag(course.id)
                    }
                } label: {
                    nativeRowLabel("关联课程", systemImage: "graduationcap", isActive: courseId != nil)
                }
                .pickerStyle(.menu)
                .tint(theme.muted)

                if courseId != nil {
                    Toggle(isOn: dueBeforeClassBinding) {
                        nativeRowLabel("下节课前截止", systemImage: "bell.badge", isActive: dueBeforeNextClass)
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
                            nativeRowLabel("课次", systemImage: "calendar.badge.clock", isActive: courseWeek != nil)
                        }
                        .pickerStyle(.menu)
                        .tint(theme.muted)
                    }
                }
            }

            Picker(selection: $priority) {
                Text("无").tag(0)
                Text("低").tag(1)
                Text("中").tag(2)
                Text("高").tag(3)
            } label: {
                nativeRowLabel(
                    "优先级",
                    systemImage: priority > 0 ? "flag.fill" : "flag",
                    isActive: priority > 0,
                    activeTint: theme.priorityColor(priority)
                )
            }
            .pickerStyle(.menu)
            .tint(priority > 0 ? (theme.priorityColor(priority) ?? theme.accent) : theme.muted)
        }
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

    // MARK: - Section 4: Subtasks & Progressive-Disclosure Extras

    @ViewBuilder
    private func subtasksAndExtrasSection(_ ctx: EditContext) -> some View {
        let doneCount = subtasks.filter(\.done).count
        let totalCount = subtasks.count
        let canAddSub = !newSubtaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let showLocation = revealLocation || !locationText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let showTags = revealTags || !tags.isEmpty
        let showAttachments = revealAttachments || !attachments.isEmpty || isImportingAttachments

        let availableTags = ctx.existingTagPool.filter { tag in
            !tags.contains { $0.localizedCaseInsensitiveCompare(tag) == .orderedSame }
        }
        let canAddNewTag =
            !newTagText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^@+", with: "", options: .regularExpression)
            .isEmpty
        let files = attachments.filter { !$0.isImage }

        Section {
            // Subtasks
            ForEach($subtasks) { $sub in
                HStack(spacing: GokeSpacing.md) {
                    Button {
                        withAnimation(GokeMotion.press(policy: performance)) {
                            sub.done.toggle()
                        }
                    } label: {
                        Image(systemName: sub.done ? "checkmark.circle.fill" : "circle")
                            .font(GokeTypography.titleLarge.weight(.medium))
                            .foregroundStyle(sub.done ? theme.accent : Color.secondary)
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
                Image(systemName: "plus.circle")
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
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                    .tint(theme.accent)
                }
            }

            // Location (auto-shown if populated or revealed)
            if showLocation {
                HStack(spacing: GokeSpacing.md) {
                    Image(systemName: "mappin.and.ellipse")
                        .foregroundStyle(locationText.isEmpty ? Color.secondary : theme.accent)
                        .accessibilityHidden(true)
                    TextField("位置", text: $locationText)
                        .foregroundStyle(theme.ink)
                        .focused($focusedField, equals: .location)
                        .submitLabel(.done)
                        .accessibilityLabel("位置")
                    if !locationText.isEmpty {
                        Button {
                            locationText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .gokeMinTapTarget(44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除位置")
                    }
                }
            }

            // Tags (auto-shown if populated or revealed; suggestions ONLY while focused)
            if showTags {
                if !tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: GokeSpacing.sm) {
                            ForEach(tags, id: \.self) { tag in
                                Button {
                                    withAnimation(GokeMotion.snappy(policy: performance)) {
                                        tags.removeAll { $0 == tag }
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Text("@\(tag)")
                                        Image(systemName: "xmark.circle.fill")
                                    }
                                }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .controlSize(.mini)
                                .tint(theme.accent)
                                .accessibilityLabel("移除标签 \(tag)")
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                HStack(spacing: GokeSpacing.md) {
                    Image(systemName: "tag")
                        .foregroundStyle(tags.isEmpty ? Color.secondary : theme.accent)
                        .accessibilityHidden(true)
                    TextField("添加标签", text: $newTagText)
                        .foregroundStyle(theme.ink)
                        .focused($focusedField, equals: .newTag)
                        .submitLabel(.done)
                        .onSubmit { addTag() }
                    if canAddNewTag {
                        Button("添加") {
                            addTag()
                        }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderless)
                        .tint(theme.accent)
                    }
                }

                if focusedField == .newTag, !availableTags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: GokeSpacing.xs) {
                            ForEach(availableTags.prefix(12), id: \.self) { tag in
                                Button("+ @\(tag)") {
                                    withAnimation(GokeMotion.snappy(policy: performance)) {
                                        tags.append(tag)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .controlSize(.mini)
                                .tint(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            // Attachments (auto-shown if populated or revealed; native Label rows)
            if showAttachments {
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
                        Image(systemName: "doc")
                            .foregroundStyle(.secondary)
                        Text(file.name)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                        Spacer()
                        if existingFiles.contains(file.file),
                            let fileURL = TodoAttachmentStore.fileURL(for: file)
                        {
                            ShareLink(item: fileURL) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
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

                PhotosPicker(
                    selection: $photoPickerItems,
                    maxSelectionCount: 9,
                    matching: .images,
                    photoLibrary: .shared()
                ) {
                    Label("添加图片", systemImage: "photo")
                        .foregroundStyle(theme.accent)
                }
                .disabled(isImportingAttachments)
                .accessibilityLabel("添加图片附件")

                Button {
                    showFileImporter = true
                } label: {
                    HStack {
                        Label("添加文件", systemImage: "doc.badge.plus")
                            .foregroundStyle(theme.accent)
                        if isImportingAttachments {
                            Spacer()
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(isImportingAttachments)
                .accessibilityLabel("添加文件附件")
            }

            // Collapsed progressive-disclosure trigger for any remaining hidden extras
            if !showLocation || !showTags || !showAttachments {
                let remainingLabels: [String] = [
                    showLocation ? nil : "位置",
                    showTags ? nil : "标签",
                    showAttachments ? nil : "附件",
                ].compactMap { $0 }

                Menu {
                    if !showLocation {
                        Button {
                            withAnimation(GokeMotion.snappy(policy: performance)) {
                                revealLocation = true
                            }
                            focusedField = .location
                        } label: {
                            Label("位置", systemImage: "mappin.and.ellipse")
                        }
                    }
                    if !showTags {
                        Button {
                            withAnimation(GokeMotion.snappy(policy: performance)) {
                                revealTags = true
                            }
                            focusedField = .newTag
                        } label: {
                            Label("标签", systemImage: "tag")
                        }
                    }
                    if !showAttachments {
                        Button {
                            withAnimation(GokeMotion.snappy(policy: performance)) {
                                revealAttachments = true
                            }
                        } label: {
                            Label("图片与文件", systemImage: "paperclip")
                        }
                    }
                } label: {
                    HStack {
                        Label("添加更多（\(remainingLabels.joined(separator: "、"))）", systemImage: "plus")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            HStack {
                Text("子任务与附加")
                Spacer()
                if totalCount > 0 {
                    Text("\(doneCount)/\(totalCount)")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(doneCount == totalCount ? theme.accent : .secondary)
                        .accessibilityLabel("已完成 \(doneCount) 项，共 \(totalCount) 项")
                }
            }
        }
    }

    // MARK: - Quiet provenance footer & destructive delete

    @ViewBuilder
    private func existingTaskFooterSection(_ task: GokeTask) -> some View {
        Section {
            Button(role: .destructive) {
                showDeleteConfirm = true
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
        let wasDirty = isDirty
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
        if !wasDirty {
            initialSignature = currentSignature
        }
        Task {
            let ok = await actions.commit(cs, label: label)
            if ok && !wasDirty {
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
        actions.showToast(message: "已调整为明天，记得点保存")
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
            note = draft.note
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

        if let cid = courseId {
            cachedCourseSessions = courseSessionOptions(courseId: cid, live: container.liveSnapshot)
        }
        initialSignature = currentSignature
    }

    private func addTag() {
        let trimmed =
            newTagText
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
        // Flush any uncommitted newTagText automatically before saving!
        let pendingTag =
            newTagText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !pendingTag.isEmpty {
            if !tags.contains(pendingTag) {
                tags.append(pendingTag)
            }
            newTagText = ""
        }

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
            newSubtaskTitle = ""
        }
        // Drop subtasks whose titles were cleared so they are deleted cleanly rather than resurrected.
        finalSubtasks = finalSubtasks.filter {
            !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        subtasks = finalSubtasks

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
            !rawListName.isEmpty
        {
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
        let existingSubtasks =
            existingTask.map { TaskLogic.subtasks(container.liveSnapshot.tasks, parentId: $0.id) } ?? []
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
    @State private var showDropAllConfirm: Bool = false

    init() {}

    private func overdueSnapshot(
        live: AppSnapshot,
        now: LocalDateTime
    ) -> (tasks: [GokeTask], effectiveDueByTaskId: [String: LocalDateTime]) {
        let topLevelTasks = TaskLogic.topLevel(live.tasks)
        let courseIndex = live.currentSemester.map {
            CourseOccurrenceIndex(semester: $0, courses: live.courses, exceptions: live.exceptions)
        }
        var effectiveDueByTaskId: [String: LocalDateTime] = [:]
        effectiveDueByTaskId.reserveCapacity(topLevelTasks.count)
        for task in topLevelTasks {
            if let due = TaskLogic.effectiveDue(task: task, index: courseIndex, now: now) {
                effectiveDueByTaskId[task.id] = due
            }
        }
        let sections = TaskLogic.timeline(live.tasks, now: now) { effectiveDueByTaskId[$0.id] }
        let overdue = sections.first(where: { $0.bucket == .OVERDUE })?.tasks ?? []
        return (overdue, effectiveDueByTaskId)
    }

    var body: some View {
        let now = LocalDateTime.now()
        let live = container.liveSnapshot
        let overdueData = overdueSnapshot(live: live, now: now)
        let overdue = overdueData.tasks
        let effectiveDueByTaskId = overdueData.effectiveDueByTaskId

        NavigationStack {
            Group {
                if overdue.isEmpty {
                    ContentUnavailableView {
                        Label("逾期已清空", systemImage: "sparkles")
                    } actions: {
                        Button("完成") { dismiss() }
                            .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            Button {
                                deferAll(overdue, to: now.date, now: now, baseLabel: "已全部移至今日")
                            } label: {
                                Label("全部改到今天", systemImage: "sun.max")
                            }

                            Button {
                                deferAll(overdue, to: now.date.addingDays(1), now: now, baseLabel: "已全部顺延至明日")
                            } label: {
                                Label("全部改到明天", systemImage: "sunrise")
                            }

                            Button(role: .destructive) {
                                showDropAllConfirm = true
                            } label: {
                                Label("全部不做了", systemImage: "xmark.circle")
                            }
                        }

                        Section {
                            ForEach(overdue, id: \.id) { task in
                                tidyTaskRow(task, effDue: effectiveDueByTaskId[task.id], now: now)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .animation(GokeMotion.snappy(reduceMotion: reduceMotion), value: overdue.map(\.id))
                }
            }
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
            .confirmationDialog(
                "放弃全部 \(overdue.count) 条逾期待办？", isPresented: $showDropAllConfirm, titleVisibility: .visible
            ) {
                Button("全部不做了", role: .destructive) {
                    dropAll(overdue)
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这些待办将被标记为已放弃，可在历史记录中撤销。")
            }
        }
        .gokeSheet(detents: [.medium, .large])
    }

    private func tidyTaskRow(_ task: GokeTask, effDue: LocalDateTime?, now: LocalDateTime) -> some View {
        let disabled = handledIds.contains(task.id)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                let targetId = task.id
                let routerRef = router
                dismiss()
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(280))
                    routerRef.present(.todoEdit(taskId: targetId))
                }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if let due = effDue {
                        Label(
                            "原定 \(TodoDateFormatter.dueLabel(due: due, hasTime: task.dueHasTime || task.dueBeforeNextClass, now: now, dueBeforeNextClass: task.dueBeforeNextClass))",
                            systemImage: "clock"
                        )
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(theme.error)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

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
                tidyInlineAction("不做了", tint: .secondary, disabled: disabled) {
                    dropTask(task)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func tidyInlineAction(_ title: String, tint: Color, disabled: Bool, action: @escaping () -> Void)
        -> some View
    {
        Button(title, action: action)
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .tint(tint)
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
    @State private var preserveTime: Bool = true
    @State private var isSubmitting: Bool = false
    @State private var showDeleteConfirm: Bool = false
    @State private var didInit: Bool = false

    private var dateSelectionBinding: Binding<Date> {
        Binding(
            get: {
                var comps = DateComponents()
                comps.year = selectedDate.year
                comps.month = selectedDate.month
                comps.day = selectedDate.day
                return Calendar.current.date(from: comps) ?? Date()
            },
            set: { newDate in
                let comps = Calendar.current.dateComponents([.year, .month, .day], from: newDate)
                guard let y = comps.year, let m = comps.month, let d = comps.day else { return }
                selectedDate = LocalDate(year: y, month: m, day: d)
            }
        )
    }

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
                    ContentUnavailableView("未找到该待办", systemImage: "questionmark.circle")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            if tasks.count == 1, let single = tasks.first {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(single.title)
                                        .font(.headline)
                                        .lineLimit(2)
                                    if let due = single.due {
                                        Text(
                                            "当前：\(TodoDateFormatter.dueLabel(due: due, hasTime: single.dueHasTime, now: now))"
                                        )
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                    }
                                }
                            } else {
                                Text("已选 \(tasks.count) 项")
                                    .font(.headline)
                                    .monospacedDigit()
                            }
                        }

                        Section {
                            if tasks.contains(where: \.dueHasTime) {
                                Toggle("保留时间", isOn: $preserveTime)
                            }
                            presetRow(
                                tasks: tasks, title: "今天", subtitle: TodoDateFormatter.shortDate(today),
                                icon: "sun.max", date: today, now: now)
                            presetRow(
                                tasks: tasks, title: "明天", subtitle: TodoDateFormatter.shortDate(today.addingDays(1)),
                                icon: "sunrise", date: today.addingDays(1), now: now)
                            presetRow(
                                tasks: tasks, title: "本周末", subtitle: TodoDateFormatter.shortDate(saturday),
                                icon: "calendar", date: saturday, now: now)
                            presetRow(
                                tasks: tasks, title: "下周一", subtitle: TodoDateFormatter.shortDate(nextMonday),
                                icon: "arrow.right.circle", date: nextMonday, now: now)
                            Button {
                                applyDate(tasks: tasks, targetDate: nil, now: now)
                            } label: {
                                Label("无日期（收集箱）", systemImage: "calendar.badge.minus")
                                    .foregroundStyle(.secondary)
                            }
                            .disabled(isSubmitting)
                        }

                        Section {
                            DatePicker(
                                "选择日期",
                                selection: dateSelectionBinding,
                                displayedComponents: .date
                            )
                            .datePickerStyle(.graphical)
                            .labelsHidden()
                            .tint(theme.accent)
                        }

                        Section {
                            Button {
                                applyDate(tasks: tasks, targetDate: selectedDate, now: now)
                            } label: {
                                Text("应用 \(TodoDateFormatter.shortDate(selectedDate))")
                                    .font(.body.weight(.semibold))
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity)
                            }
                            .disabled(isSubmitting)
                        }

                        Section {
                            if tasks.count == 1, let single = tasks.first {
                                Button {
                                    let targetId = single.id
                                    let routerRef = router
                                    dismiss()
                                    Task { @MainActor in
                                        try? await Task.sleep(for: .milliseconds(280))
                                        routerRef.present(.todoEdit(taskId: targetId))
                                    }
                                } label: {
                                    Label("编辑详情", systemImage: "pencil")
                                }
                            }

                            Button {
                                dropTasks(tasks)
                            } label: {
                                Label("不做了", systemImage: "xmark.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .disabled(isSubmitting)

                            Button(role: .destructive) {
                                showDeleteConfirm = true
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                            .disabled(isSubmitting)
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle(tasks.count > 1 ? "批量改期" : "改期")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .confirmationDialog(
                tasks.count > 1 ? "删除所选 \(tasks.count) 条待办？" : "删除这条待办？",
                isPresented: $showDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) {
                    deleteTasks(tasks)
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除后可在回收站恢复。")
            }
            .onAppear {
                if !didInit {
                    didInit = true
                    if let due = tasks.first?.due {
                        selectedDate = due.date
                    }
                }
            }
        }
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
            LabeledContent {
                Text(subtitle)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            } label: {
                Label(title, systemImage: icon)
                    .foregroundStyle(.primary)
            }
        }
        .disabled(isSubmitting)
    }

    private func applyDate(tasks: [GokeTask], targetDate: LocalDate?, now: LocalDateTime) {
        guard !isSubmitting, !tasks.isEmpty else { return }
        isSubmitting = true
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

        let desc =
            tasks.count == 1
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
            } else {
                isSubmitting = false
            }
        }
    }

    private func dropTasks(_ tasks: [GokeTask]) {
        guard !isSubmitting, !tasks.isEmpty else { return }
        isSubmitting = true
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
            let ok = await actions.commit(
                cs, label: tasks.count == 1 ? "已放弃「\(tasks[0].title)」" : "已放弃 \(tasks.count) 项待办")
            if ok {
                onCompleted?()
                dismiss()
            } else {
                isSubmitting = false
            }
        }
    }

    private func deleteTasks(_ tasks: [GokeTask]) {
        guard !isSubmitting, !tasks.isEmpty else { return }
        isSubmitting = true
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
            } else {
                isSubmitting = false
            }
        }
    }
}

// MARK: - Multi-Reminder & Custom Repeat Sheets

private struct TodoMultiRemindSheet: View {
    let hasTime: Bool
    @Binding var selectedMinutes: Set<Int>

    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    private var presets: [Int] {
        hasTime
            ? [0, 5, 10, 15, 30, 60, 120, 1440]
            : [0, 780, 1440, 2880, 4320, 10080]
    }

    var body: some View {
        let allOptions = Array(Set(presets).union(selectedMinutes)).sorted()
        NavigationStack {
            List {
                Section {
                    ForEach(allOptions, id: \.self) { mins in
                        let checked = selectedMinutes.contains(mins)
                        Button {
                            if checked {
                                selectedMinutes.remove(mins)
                            } else {
                                selectedMinutes.insert(mins)
                            }
                        } label: {
                            HStack {
                                Text(GokeWhenFormatter.formatRemindOffset(mins, hasTime: hasTime))
                                    .foregroundStyle(.primary)
                                Spacer()
                                if checked {
                                    Image(systemName: "checkmark")
                                        .fontWeight(.semibold)
                                        .foregroundStyle(theme.accent)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } footer: {
                    Text("可同时选择多个提醒时间。")
                }

                if !selectedMinutes.isEmpty {
                    Section {
                        Button(role: .destructive) {
                            selectedMinutes.removeAll()
                        } label: {
                            Text("清除全部提醒")
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .navigationTitle("多条提醒")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .tint(theme.accent)
    }
}

private struct TodoCustomRepeatSheet: View {
    @Binding var freq: Freq?
    @Binding var interval: Int
    @Binding var byDays: Set<Int>
    @Binding var until: LocalDate?
    let semesterEnd: LocalDate?
    let onEnsureDate: () -> Void

    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var draftFreq: Freq = .WEEKLY
    @State private var draftInterval: Int = 1
    @State private var draftByDays: Set<Int> = []
    @State private var useUntil: Bool = false
    @State private var draftUntil: Date = Date()
    @State private var didInit: Bool = false

    private var unitLabel: String {
        switch draftFreq {
        case .DAILY: return "天"
        case .WEEKLY: return "周"
        case .MONTHLY: return "月"
        case .YEARLY: return "年"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("频率与间隔") {
                    Picker("频率", selection: $draftFreq) {
                        Text("按天").tag(Freq.DAILY)
                        Text("按周").tag(Freq.WEEKLY)
                        Text("按月").tag(Freq.MONTHLY)
                        Text("按年").tag(Freq.YEARLY)
                    }
                    Stepper("每 \(draftInterval) \(unitLabel)", value: $draftInterval, in: 1...99)
                }

                if draftFreq == .WEEKLY {
                    Section("重复星期") {
                        HStack(spacing: 6) {
                            ForEach(1...7, id: \.self) { day in
                                let selected = draftByDays.contains(day)
                                Button {
                                    if selected {
                                        draftByDays.remove(day)
                                    } else {
                                        draftByDays.insert(day)
                                    }
                                } label: {
                                    Text(GokeWhenFormatter.weekdayChar(day))
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity, minHeight: 36)
                                        .background(selected ? theme.accent : Color(.secondarySystemFill))
                                        .foregroundStyle(selected ? theme.onAccent : .primary)
                                        .clipShape(
                                            RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("结束条件") {
                    Toggle("设置截止日期", isOn: $useUntil.animation(.snappy))
                    if useUntil {
                        if let semesterEnd {
                            Button {
                                draftUntil = semesterEnd.atTime(LocalTime(hour: 12, minute: 0)).toDate()
                            } label: {
                                Label(
                                    "至本学期末（\(TodoDateFormatter.shortDate(semesterEnd))）", systemImage: "graduationcap")
                            }
                        }
                        DatePicker("截止日期", selection: $draftUntil, displayedComponents: .date)
                    }
                }

                Section {
                    Button(role: .destructive) {
                        freq = nil
                        interval = 1
                        byDays = []
                        until = nil
                        dismiss()
                    } label: {
                        Text("关闭重复")
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationTitle("自定义重复")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        onEnsureDate()
                        freq = draftFreq
                        interval = max(1, draftInterval)
                        byDays = draftFreq == .WEEKLY ? draftByDays : []
                        until = useUntil ? LocalDateTime.fromDate(draftUntil).date : nil
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                guard !didInit else { return }
                didInit = true
                draftFreq = freq ?? .WEEKLY
                draftInterval = max(1, interval)
                draftByDays = byDays
                if let until {
                    useUntil = true
                    draftUntil = until.atTime(LocalTime(hour: 12, minute: 0)).toDate()
                } else if let semesterEnd {
                    draftUntil = semesterEnd.atTime(LocalTime(hour: 12, minute: 0)).toDate()
                }
            }
        }
        .tint(theme.accent)
    }
}
