import Foundation
import GokeCore
import GokeShared
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Shared Todo Quick Helpers

enum TodoQuickHelpers {
    /// Maps "本周末" to the upcoming (or current) Saturday, matching Android `nextOrSame(SATURDAY)`.
    static func nextOrSameSaturday(from date: LocalDate) -> LocalDate {
        let delta = (6 - date.dayOfWeek + 7) % 7
        return date.addingDays(delta)
    }

    /// Short token name suitable for `/课程名` insertion (strips spaces so parser consumes the full token).
    static func shortCourseToken(for course: Course) -> String {
        let cleaned = course.name
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? course.name : cleaned
    }

    /// Matches a `/courseName` token against live courses:
    /// prefers `currentSemester` first, excludes exams (`!isExam`), and prefers exact normalized match over substring.
    static func matchCourse(
        name rawName: String,
        courses: [Course],
        currentSemesterId: String?
    ) -> Course? {
        let needle = rawName.replacingOccurrences(of: " ", with: "").lowercased()
        guard !needle.isEmpty else { return nil }
        let liveNonExam = courses.filter { $0.deletedAt == nil && !$0.isExam }
        let scoped: [[Course]]
        if let currentSemesterId {
            let current = liveNonExam.filter { $0.semesterId == currentSemesterId }
            let others = liveNonExam.filter { $0.semesterId != currentSemesterId }
            scoped = [current, others]
        } else {
            scoped = [liveNonExam]
        }
        for group in scoped {
            if let exact = group.first(where: {
                $0.name.replacingOccurrences(of: " ", with: "").lowercased() == needle
            }) {
                return exact
            }
            if let partial = group.first(where: {
                $0.name.replacingOccurrences(of: " ", with: "").lowercased().contains(needle)
            }) {
                return partial
            }
        }
        return nil
    }

    /// Deduplicates non-exam courses, prioritizing the active semester when present.
    static func pickerCourses(
        from courses: [Course],
        currentSemesterId: String?
    ) -> [Course] {
        let nonExam = courses.filter { $0.deletedAt == nil && !$0.isExam }
        let preferred: [Course]
        if let currentSemesterId {
            let inCurrent = nonExam.filter { $0.semesterId == currentSemesterId }
            preferred = inCurrent.isEmpty ? nonExam : inCurrent
        } else {
            preferred = nonExam
        }
        var seen = Set<String>()
        var out: [Course] = []
        for c in preferred.sorted(by: { $0.name < $1.name }) {
            if seen.insert(c.name).inserted {
                out.append(c)
            }
        }
        return out
    }

    /// Rich recurrence summary delegating to `GokeWhenFormatter`.
    static func recurrenceSummary(
        _ rule: Recurrence,
        anchor: LocalDate = .today(),
        semesterEnd: LocalDate? = nil
    ) -> String {
        GokeWhenFormatter.formatRecurrence(
            freq: rule.freq,
            interval: rule.interval,
            byDays: rule.byDays,
            byMonths: rule.byMonths,
            until: rule.until,
            anchor: anchor,
            semesterEnd: semesterEnd
        )
    }
}


// MARK: - Derived cache

@MainActor
private final class QuickAddDerivedCacheBox {
    private struct ParseKey: Equatable {
        let text: String
        let nowMinute: LocalDateTime
        let config: QuickAddConfig
    }

    private var cachedParseKey: ParseKey?
    private var cachedParsed: QuickAddResult?
    private var cachedTokenSpans: [QuickTokenSpan] = []

    private var cachedSnapshotRevision: UInt64?
    private var cachedSortedLists: [TaskList] = []
    private var cachedCourses: [Course] = []
    private var cachedExistingTags: [String] = []

    func parse(
        _ text: String,
        nowMinute: LocalDateTime,
        config: QuickAddConfig
    ) -> (parsed: QuickAddResult, tokenSpans: [QuickTokenSpan]) {
        let key = ParseKey(text: text, nowMinute: nowMinute, config: config)
        if key == cachedParseKey, let cachedParsed {
            return (cachedParsed, cachedTokenSpans)
        }
        let parsed = QuickAddParser.parse(text, now: nowMinute, config: config)
        let spans = QuickAddParser.tokenRanges(in: text, tokens: parsed.tokens)
        cachedParseKey = key
        cachedParsed = parsed
        cachedTokenSpans = spans
        return (parsed, spans)
    }

    func snapshotIndices(
        revision: UInt64,
        live: AppSnapshot
    ) -> (sortedLists: [TaskList], courses: [Course], existingTags: [String]) {
        if cachedSnapshotRevision == revision {
            return (cachedSortedLists, cachedCourses, cachedExistingTags)
        }
        let sortedLists = live.lists.sorted { $0.sort < $1.sort }
        let courses = TodoQuickHelpers.pickerCourses(
            from: live.courses,
            currentSemesterId: live.currentSemester?.id
        )
        var tagSet = Set<String>()
        for task in live.tasks where task.deletedAt == nil {
            for rawTag in task.tags {
                let trimmed = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    tagSet.insert(trimmed)
                }
            }
        }
        let existingTags = Array(tagSet.sorted().prefix(12))
        cachedSnapshotRevision = revision
        cachedSortedLists = sortedLists
        cachedCourses = courses
        cachedExistingTags = existingTags
        return (sortedLists, courses, existingTags)
    }
}

// MARK: - QuickAddSheet (native Reminders-style Form)

/// Pure native "新建待办" sheet: `NavigationStack` + insetGrouped `Form`, mirroring Apple Reminders.
/// - Title/notes fields on top; natural-language tokens (`明天 15:00`, `!高`, `#清单`, `/课程`, `@标签`)
///   are still parsed by `QuickAddParser` and surfaced as a subtle "识别到" suggestion row
///   (apply with one tap, or auto-applied on submit).
/// - Date / time are native `Toggle` + inline `DatePicker`; repeat, reminder, list, priority and linked
///   course are native `Picker`s. No custom measured heights, borders, shadows or tinted washes.
struct QuickAddSheet: View {
    let initialText: String?
    let initialDate: LocalDate?
    let defaultBucket: TaskBucket?
    let defaultListId: String?

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var derivedCache = QuickAddDerivedCacheBox()
    @State private var title: String = ""
    @State private var note: String = ""
    @State private var hasDate: Bool = false
    @State private var hasTime: Bool = false
    @State private var dueDate: Date = Date()
    @State private var dueTime: Date = QuickAddSheet.defaultTime()
    @State private var repeatFreq: Freq?
    @State private var remindList: [Int] = []
    @State private var remindPersistent: Bool = false
    @State private var priority: Int = 0
    @State private var listId: String?
    @State private var pendingListName: String?
    @State private var courseId: String?
    @State private var courseWeek: Int?
    @State private var tags: [String] = []
    @State private var batchLines: [String] = []
    @State private var showDiscardConfirm: Bool = false
    @State private var isSubmitting: Bool = false
    @State private var didInit: Bool = false
    @FocusState private var titleFocused: Bool

    init(
        initialText: String? = nil,
        initialDate: LocalDate? = nil,
        defaultBucket: TaskBucket? = nil,
        defaultListId: String? = nil
    ) {
        self.initialText = initialText
        self.initialDate = initialDate
        self.defaultBucket = defaultBucket
        self.defaultListId = defaultListId
    }

    // MARK: Resolved model

    private struct Resolved {
        var title: String
        var due: LocalDateTime?
        var dueHasTime: Bool
        var startDate: LocalDate?
        var priority: Int
        var listId: String?
        var pendingListName: String?
        var courseId: String?
        var tags: [String]
        var remindList: [Int]
        var persistent: Bool
        var repeatRule: Recurrence?
        var dueBeforeNextClass: Bool
    }

    private struct ContextDefaults {
        var listId: String?
        var dueDate: LocalDate?
        var startDate: LocalDate?
    }

    // MARK: Derived state

    private static let remindPresets: [Int] = [0, 5, 15, 30, 60, 1440]

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasDraft: Bool {
        !trimmedTitle.isEmpty || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var nowMinute: LocalDateTime {
        let now = LocalDateTime.now()
        return LocalDateTime(
            date: now.date,
            time: LocalTime(hour: now.time.hour, minute: now.time.minute, second: 0)
        )
    }

    private func contextDefaults(today: LocalDate) -> ContextDefaults {
        let ctx = router.quickAddContext
        let bucket = defaultBucket ?? ctx?.defaultBucket
        let listId = defaultListId ?? ctx?.defaultListId
        let start = ctx?.defaultStartDate ?? (bucket == .TODAY ? today : nil)
        let due: LocalDate? = {
            if let d = ctx?.defaultDueDate { return d }
            if start != nil || bucket == .TODAY { return nil }
            if let d = initialDate { return d }
            switch bucket {
            case .TOMORROW: return today.addingDays(1)
            case .THIS_WEEK: return today.addingDays(2)
            case .LATER: return today.addingDays(7)
            default: return nil
            }
        }()
        return ContextDefaults(listId: listId, dueDate: due, startDate: start)
    }

    private func resolve(
        parsed: QuickAddResult,
        sortedLists: [TaskList],
        live: AppSnapshot,
        defaults: ContextDefaults
    ) -> Resolved {
        let useParsed = parsed.hasBodyText(in: title)
        let resolvedTitle = useParsed ? parsed.title.trimmingCharacters(in: .whitespacesAndNewlines) : trimmedTitle

        // List: typed `#name` wins, otherwise the picker value.
        var resolvedListId = listId
        var resolvedPending = pendingListName
        if useParsed, let name = parsed.listName {
            if let match = sortedLists.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                resolvedListId = match.id
                resolvedPending = nil
            } else {
                resolvedListId = nil
                resolvedPending = name
            }
        }

        // Course: picker value, otherwise typed `/name`.
        var resolvedCourseId = courseId
        if resolvedCourseId == nil, useParsed, let name = parsed.courseName {
            resolvedCourseId = TodoQuickHelpers.matchCourse(
                name: name,
                courses: live.courses,
                currentSemesterId: live.currentSemester?.id
            )?.id
        }

        // Date: manual toggle wins, otherwise typed date, otherwise "Today" context start date.
        var due: LocalDateTime?
        var dueHasTime = false
        var start: LocalDate?
        if hasDate {
            let d = Self.localDate(dueDate)
            if hasTime {
                due = d.atTime(Self.localTime(dueTime))
                dueHasTime = true
            } else {
                due = d.atTime(.endOfDay)
            }
        } else if useParsed, let pd = parsed.due {
            due = parsed.dueHasTime ? pd : pd.date.atTime(.endOfDay)
            dueHasTime = parsed.dueHasTime
        } else if resolvedCourseId == nil {
            start = defaults.startDate
        }

        let reminders = !remindList.isEmpty
            ? Reminders.normalize(remindList)
            : (useParsed ? Reminders.normalize(parsed.remindMinutesList) : [])
        let persistent = !remindList.isEmpty
            ? remindPersistent
            : (useParsed && parsed.remindPersistent)

        var mergedTags = tags
        if useParsed {
            for tag in parsed.tags where !mergedTags.contains(tag) { mergedTags.append(tag) }
        }

        let rule: Recurrence? = (due != nil) ? repeatFreq.map { Recurrence(freq: $0) } : nil

        return Resolved(
            title: resolvedTitle,
            due: due,
            dueHasTime: dueHasTime,
            startDate: start,
            priority: priority != 0 ? priority : (useParsed ? parsed.priority : 0),
            listId: resolvedListId,
            pendingListName: resolvedPending,
            courseId: resolvedCourseId,
            tags: mergedTags,
            remindList: reminders,
            persistent: persistent && !reminders.isEmpty,
            repeatRule: rule,
            dueBeforeNextClass: resolvedCourseId != nil && due == nil && start == nil
        )
    }

    // MARK: Body

    var body: some View {
        let nowMin = nowMinute
        let today = nowMin.date
        let defaults = contextDefaults(today: today)
        let config = container.settingsStore.settings.quickAddConfig
        let (parsed, _) = derivedCache.parse(title, nowMinute: nowMin, config: config)
        let live = container.liveSnapshot
        let (sortedLists, courses, _) = derivedCache.snapshotIndices(
            revision: container.snapshotRevision,
            live: live
        )
        let resolved = resolve(parsed: parsed, sortedLists: sortedLists, live: live, defaults: defaults)
        let suggestion = suggestionSummary(parsed: parsed, resolved: resolved, live: live, today: today)
        let canSubmit = !resolved.title.isEmpty && !isSubmitting

        NavigationStack {
            Form {
                Section {
                    TextField("标题", text: $title)
                        .focused($titleFocused)
                        .submitLabel(.done)
                        .onSubmit {
                            if canSubmit { submit(resolved, today: today) }
                        }
                    TextField("备注", text: $note, axis: .vertical)
                        .lineLimit(2...5)
                    if let suggestion {
                        HStack(spacing: 8) {
                            Label("识别到：\(suggestion)", systemImage: "sparkles")
                                .font(.subheadline)
                                .foregroundStyle(theme.muted)
                                .lineLimit(2)
                            Spacer(minLength: 0)
                            Button("应用") {
                                withAnimation(.snappy) { apply(resolved) }
                            }
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(theme.onAccentContainer)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(theme.accentContainer))
                            .buttonStyle(.plain)
                        }
                    }
                }

                if batchLines.count > 1 {
                    Section {
                        Button {
                            handOffToBatch()
                        } label: {
                            Label {
                                Text("转为批量添加（\(batchLines.count) 条）")
                                    .foregroundStyle(theme.ink)
                            } icon: {
                                Image(systemName: "text.badge.plus")
                                    .foregroundStyle(theme.accent)
                            }
                        }
                        .foregroundStyle(theme.ink)
                    }
                }

                Section {
                    dateRows(defaults: defaults, hasCourse: resolved.courseId != nil)
                } footer: {
                    if !hasDate, resolved.due == nil, resolved.startDate != nil {
                        Text("未设置日期的待办会出现在「今天」。")
                    }
                }

                Section {
                    Picker("列表", selection: Binding<String?>(
                        get: { resolved.pendingListName == nil ? resolved.listId : nil },
                        set: { listId = $0; pendingListName = nil }
                    )) {
                        Text("收集箱").tag(String?.none)
                        ForEach(sortedLists) { list in
                            Text(list.name).tag(String?.some(list.id))
                        }
                    }
                    if let pending = resolved.pendingListName {
                        LabeledContent("新建列表", value: pending)
                    }

                    Picker("优先级", selection: $priority) {
                        Text("无").tag(0)
                        Text("低").tag(1)
                        Text("中").tag(2)
                        Text("高").tag(3)
                    }

                    if !courses.isEmpty {
                        Picker("关联课程", selection: Binding<String?>(
                            get: { resolved.courseId },
                            set: { courseId = $0 }
                        )) {
                            Text("无").tag(String?.none)
                            ForEach(courses) { course in
                                Text(course.name).tag(String?.some(course.id))
                            }
                        }
                        if let cid = resolved.courseId {
                            let sessions = courseSessionOptions(courseId: cid, live: live)
                            if !sessions.isEmpty {
                                Picker("课次", selection: $courseWeek) {
                                    Text("下一节课").tag(Int?.none)
                                    ForEach(sessions) { occ in
                                        Text("第\(occ.originalWeek)周 · \(TodoDateFormatter.shortDate(occ.date))")
                                            .tag(Int?.some(occ.originalWeek))
                                    }
                                }
                            }
                        }
                    }

                    if !resolved.tags.isEmpty {
                        LabeledContent("标签", value: resolved.tags.map { "@\($0)" }.joined(separator: " "))
                    }
                } footer: {
                    if resolved.dueBeforeNextClass {
                        Text("未设置日期时，将在下节课前到期。")
                    }
                }
            }
            .tint(theme.accent)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("新建待办")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if hasDraft { showDiscardConfirm = true } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") { submit(resolved, today: today) }
                        .fontWeight(.semibold)
                        .disabled(!canSubmit)
                }
            }
            .confirmationDialog("放弃这条未保存的待办？", isPresented: $showDiscardConfirm, titleVisibility: .visible) {
                Button("放弃", role: .destructive) { dismiss() }
                Button("继续编辑", role: .cancel) {}
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(hasDraft)
        .onAppear { seedIfNeeded(defaults: defaults) }
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            titleFocused = true
        }
        .onChange(of: title) { _, newValue in
            splitPastedLines(newValue)
        }
        .onChange(of: courseId) { _, _ in courseWeek = nil }
        .onChange(of: hasDate) { _, on in
            if !on {
                hasTime = false
                repeatFreq = nil
                remindList = []
                remindPersistent = false
            }
        }
    }

    // MARK: Date rows

    @ViewBuilder
    private func dateRows(defaults: ContextDefaults, hasCourse: Bool) -> some View {
        Toggle(isOn: Binding(
            get: { hasDate },
            set: { on in
                withAnimation(.snappy) {
                    if on { ensureDateSeed(defaults: defaults) }
                    hasDate = on
                }
            }
        )) {
            Label("日期", systemImage: "calendar")
        }
        if hasDate {
            DatePicker("日期", selection: $dueDate, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
        }

        Toggle(isOn: Binding(
            get: { hasTime },
            set: { on in
                withAnimation(.snappy) {
                    hasTime = on
                    if on {
                        if !hasDate { ensureDateSeed(defaults: defaults) }
                        hasDate = true
                    }
                }
            }
        )) {
            Label("时间", systemImage: "clock")
        }
        if hasTime {
            DatePicker("时间", selection: $dueTime, displayedComponents: .hourAndMinute)
        }

        if hasDate {
            Picker(selection: $repeatFreq) {
                Text("永不").tag(Freq?.none)
                Text("每天").tag(Freq?.some(.DAILY))
                Text("每周").tag(Freq?.some(.WEEKLY))
                Text("每月").tag(Freq?.some(.MONTHLY))
                Text("每年").tag(Freq?.some(.YEARLY))
            } label: {
                Label("重复", systemImage: "repeat")
            }
        }

        if hasDate || !remindList.isEmpty || hasCourse {
            Picker(selection: Binding<Int?>(
                get: { remindList.first },
                set: { remindList = $0.map { [$0] } ?? [] }
            )) {
                Text("无").tag(Int?.none)
                ForEach(remindOptions, id: \.self) { minutes in
                    Text(Self.remindLabel(minutes)).tag(Int?.some(minutes))
                }
            } label: {
                Label("提醒", systemImage: "bell")
            }
            if !remindList.isEmpty {
                Toggle(isOn: $remindPersistent) {
                    Label("持续提醒", systemImage: "bell.badge")
                }
            }
        }
    }

    private var remindOptions: [Int] {
        var all = Self.remindPresets
        for m in remindList where !all.contains(m) { all.append(m) }
        return all.sorted()
    }

    private static func remindLabel(_ minutes: Int) -> String {
        switch minutes {
        case 0: return "准时"
        case 1440: return "1 天前"
        case 60: return "1 小时前"
        case let m where m > 60 && m % 60 == 0: return "\(m / 60) 小时前"
        default: return "\(minutes) 分钟前"
        }
    }

    // MARK: Suggestion

    private func suggestionSummary(
        parsed: QuickAddResult,
        resolved: Resolved,
        live: AppSnapshot,
        today: LocalDate
    ) -> String? {
        guard parsed.hasBodyText(in: title), !parsed.tokens.isEmpty else { return nil }
        var parts: [String] = []
        if let due = parsed.due {
            let pick = WhenPick(date: due.date, start: parsed.dueHasTime ? due.time : nil)
            parts.append(GokeWhenFormatter.formatWhenPick(pick, today: today))
        }
        if parsed.priority > 0 {
            parts.append(Self.priorityLabel(parsed.priority))
        }
        if let name = parsed.listName { parts.append("#\(name)") }
        if let name = parsed.courseName { parts.append("/\(name)") }
        for tag in parsed.tags { parts.append("@\(tag)") }
        if !parsed.remindMinutesList.isEmpty { parts.append("提醒") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func priorityLabel(_ p: Int) -> String {
        switch p {
        case 3...: return "高优先级"
        case 2: return "中优先级"
        default: return "低优先级"
        }
    }

    /// Writes every resolved field back into the form and strips recognised tokens from the title.
    private func apply(_ r: Resolved) {
        title = r.title
        if let due = r.due {
            hasDate = true
            dueDate = Self.date(from: due.date)
            hasTime = r.dueHasTime
            if r.dueHasTime { dueTime = Self.date(from: due.time) }
        }
        priority = r.priority
        listId = r.listId
        pendingListName = r.pendingListName
        courseId = r.courseId
        tags = r.tags
        remindList = r.remindList
        remindPersistent = r.persistent
    }

    // MARK: Lifecycle helpers

    private func seedIfNeeded(defaults: ContextDefaults) {
        guard !didInit else { return }
        didInit = true
        listId = defaults.listId
        if let d = defaults.dueDate {
            dueDate = Self.date(from: d)
            hasDate = true
        }
        if let initialText {
            let lines = initialText.components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if lines.count > 1 {
                batchLines = lines
                title = lines[0].trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                title = initialText.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    private func ensureDateSeed(defaults: ContextDefaults) {
        if !hasDate, let d = defaults.dueDate ?? defaults.startDate {
            dueDate = Self.date(from: d)
        } else if !hasDate {
            dueDate = Date()
        }
    }

    private func splitPastedLines(_ value: String) {
        guard value.contains(where: \.isNewline) else { return }
        let lines = value.components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        title = (lines.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if lines.count > 1 { batchLines = lines }
    }

    private func handOffToBatch() {
        let lines = batchLines
        titleFocused = false
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            router.present(.batchAdd(lines: lines))
        }
    }

    // MARK: Commit

    private func submit(_ r: Resolved, today: LocalDate) {
        guard !isSubmitting, !r.title.isEmpty else { return }
        isSubmitting = true

        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var changes: [Change] = []
        var resolvedListId = r.listId

        // Auto-create unknown #listName atomically.
        if resolvedListId == nil,
           let rawName = r.pendingListName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawName.isEmpty {
            let newList = TaskList(
                name: rawName,
                colorIndex: (container.liveSnapshot.lists.count + 1) % max(theme.courseColors.count, 1),
                sort: container.liveSnapshot.lists.count,
                updatedAt: nowMillis
            )
            changes.append(.add(after: .taskList(newList)))
            resolvedListId = newList.id
        }

        let maxSort = container.liveSnapshot.tasks.filter { $0.deletedAt == nil }.map(\.sortOrder).max() ?? 0
        let baseTask = GokeTask(
            title: r.title,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            listId: resolvedListId,
            tags: r.tags,
            priority: r.priority,
            startDate: r.startDate,
            due: r.due,
            dueHasTime: r.dueHasTime,
            repeat: r.repeatRule,
            remindMinutes: r.remindList.first,
            remindPersistent: r.persistent,
            courseId: r.courseId,
            dueBeforeNextClass: r.dueBeforeNextClass,
            sortOrder: maxSort + 1,
            source: .MANUAL,
            updatedAt: nowMillis,
            remindMinutesList: r.remindList
        )
        let task = baseTask.withCourseLink(
            courseId: r.courseId,
            courseWeek: courseWeek,
            dueBeforeNextClass: r.dueBeforeNextClass
        )
        changes.append(.add(after: .task(task)))

        let cs = ChangeSet(
            description: "快速添加「\(r.title)」",
            source: .MANUAL,
            createdAt: nowMillis,
            changes: changes
        )

        let toastSuffix: String = {
            if let due = r.due {
                let pick = WhenPick(date: due.date, start: r.dueHasTime ? due.time : nil)
                return " · \(GokeWhenFormatter.formatWhenPick(pick, today: today))"
            }
            if let s = r.startDate {
                return s == today ? " · 今天" : " · \(TodoDateFormatter.shortDate(s))"
            }
            return ""
        }()

        let title = r.title
        Task {
            let ok = await actions.commit(cs, label: "已添加「\(title)」\(toastSuffix)")
            isSubmitting = false
            if ok {
                titleFocused = false
                dismiss()
            }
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

    // MARK: Date conversion

    private static func defaultTime() -> Date {
        let cal = Calendar.current
        let next = cal.date(byAdding: .hour, value: 1, to: Date()) ?? Date()
        return cal.date(bySetting: .minute, value: 0, of: next) ?? next
    }

    private static func date(from d: LocalDate) -> Date {
        var c = DateComponents()
        c.year = d.year
        c.month = d.month
        c.day = d.day
        c.hour = 12
        return Calendar.current.date(from: c) ?? Date()
    }

    private static func date(from t: LocalTime) -> Date {
        let cal = Calendar.current
        var c = cal.dateComponents([.year, .month, .day], from: Date())
        c.hour = t.hour
        c.minute = t.minute
        return cal.date(from: c) ?? Date()
    }

    private static func localDate(_ d: Date) -> LocalDate {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return LocalDate(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1)
    }

    private static func localTime(_ d: Date) -> LocalTime {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return LocalTime(hour: c.hour ?? 0, minute: c.minute ?? 0, second: 0)
    }
}

// MARK: - BatchAddSheet (native Form)

struct BatchAddSheet: View {
    let initialLines: [String]

    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var rawText: String = ""
    @State private var selectedListId: String?
    @State private var useSharedDueDate: Bool = false
    @State private var sharedDueDateValue: Date = Date()
    @State private var didInit: Bool = false

    init(lines: [String] = []) {
        self.initialLines = lines
    }

    var body: some View {
        let now = LocalDateTime.now()
        let live = container.liveSnapshot
        let quickAddConfig = container.settingsStore.settings.quickAddConfig
        let parsedItems = QuickAddParser.parseLines(rawText, now: now, config: quickAddConfig)
        let sharedDueDate: LocalDate? = useSharedDueDate ? LocalDateTime.fromDate(sharedDueDateValue).date : nil
        let sortedLists = live.lists.sorted { $0.sort < $1.sort }

        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $rawText)
                        .frame(minHeight: 110)
                } header: {
                    Text("待办列表")
                } footer: {
                    Text("每行一条，缩进为子任务。支持日期、!高、#列表、@标签。")
                }

                Section("默认设置") {
                    Picker("列表", selection: $selectedListId) {
                        Text("收集箱").tag(String?.none)
                        ForEach(sortedLists) { list in
                            Text(list.name).tag(String?.some(list.id))
                        }
                    }
                    Toggle("统一截止日期", isOn: $useSharedDueDate.animation(.snappy))
                    if useSharedDueDate {
                        DatePicker("日期", selection: $sharedDueDateValue, displayedComponents: .date)
                    }
                }

                Section {
                    if parsedItems.isEmpty {
                        ContentUnavailableView(
                            "输入或粘贴多行待办",
                            systemImage: "text.badge.plus",
                            description: Text("每行会生成一条待办")
                        )
                    } else {
                        ForEach(Array(parsedItems.enumerated()), id: \.offset) { _, item in
                            batchPreviewRow(batchItem: item, live: live, sharedDueDate: sharedDueDate, now: now)
                        }
                    }
                } header: {
                    HStack {
                        Text("预览")
                        Spacer()
                        Text("\(parsedItems.count) 项")
                            .monospacedDigit()
                    }
                }
            }
            .tint(theme.accent)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("批量添加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加 \(parsedItems.count) 条") {
                        commitBatch(parsedItems, sharedDueDate: sharedDueDate)
                    }
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .disabled(parsedItems.isEmpty)
                }
            }
            .onAppear {
                if !didInit {
                    didInit = true
                    if !initialLines.isEmpty {
                        rawText = initialLines.joined(separator: "\n")
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func batchPreviewRow(
        batchItem: QuickBatchItem,
        live: AppSnapshot,
        sharedDueDate: LocalDate?,
        now: LocalDateTime
    ) -> some View {
        let item = batchItem.result
        let matchedCourse = item.courseName.flatMap {
            TodoQuickHelpers.matchCourse(name: $0, courses: live.courses, currentSemesterId: live.currentSemester?.id)
        }
        var caption: [String] = []
        if let d = item.due {
            caption.append(TodoDateFormatter.dueLabel(due: d, hasTime: item.dueHasTime, now: now))
        } else if let d = sharedDueDate {
            caption.append(TodoDateFormatter.shortDate(d))
        }
        if let course = matchedCourse {
            caption.append("/\(course.name)")
        } else if let cname = item.courseName {
            caption.append("/\(cname)")
        }
        if let listName = item.listName { caption.append("#\(listName)") }
        for tag in item.tags.prefix(2) { caption.append("@\(tag)") }
        if item.priority > 0 { caption.append(item.priority >= 3 ? "!高" : (item.priority == 2 ? "!中" : "!低")) }
        if !item.remindMinutesList.isEmpty { caption.append("提醒") }

        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            if batchItem.parentIndex != nil {
                Image(systemName: "arrow.turn.down.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 8)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .lineLimit(2)
                if !caption.isEmpty {
                    Text(caption.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
        }
    }

    private func commitBatch(_ items: [QuickBatchItem], sharedDueDate: LocalDate?) {
        guard !items.isEmpty else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let live = container.liveSnapshot
        let existingLists = live.lists
        let maxSortOrder = live.tasks.filter { $0.deletedAt == nil }.map(\.sortOrder).max() ?? 0
        var newListsByKey: [String: TaskList] = [:]
        var nextListSort = existingLists.count
        var changes: [Change] = []

        func resolveListId(for listName: String?) -> String? {
            guard let raw = listName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                return nil
            }
            if let existing = existingLists.first(where: { $0.name.localizedCaseInsensitiveCompare(raw) == .orderedSame }) {
                return existing.id
            }
            let key = raw.lowercased()
            if let created = newListsByKey[key] {
                return created.id
            }
            let created = TaskList(
                name: raw,
                colorIndex: (nextListSort + 1) % max(theme.courseColors.count, 1),
                sort: nextListSort,
                updatedAt: nowMillis
            )
            nextListSort += 1
            newListsByKey[key] = created
            changes.append(.add(after: .taskList(created)))
            return created.id
        }

        let generatedIds = items.map { _ in UUID().uuidString.lowercased() }
        var resolvedListIdsByIndex: [Int: String] = [:]

        for (idx, batchItem) in items.enumerated() {
            let item = batchItem.result
            let due: LocalDateTime?
            let dueHasTime: Bool
            if let parsedDue = item.due {
                due = item.dueHasTime ? parsedDue : parsedDue.date.atTime(.endOfDay)
                dueHasTime = item.dueHasTime
            } else if let sharedDueDate {
                due = sharedDueDate.atTime(.endOfDay)
                dueHasTime = false
            } else {
                due = nil
                dueHasTime = false
            }

            let parentId = batchItem.parentIndex.flatMap { pIdx in
                generatedIds.indices.contains(pIdx) ? generatedIds[pIdx] : nil
            }
            let parentListId = batchItem.parentIndex.flatMap { resolvedListIdsByIndex[$0] }
            let matchedListId = resolveListId(for: item.listName) ?? (parentId == nil ? selectedListId : parentListId)
            if let matchedListId {
                resolvedListIdsByIndex[idx] = matchedListId
            }

            let matchedCourseId = item.courseName.flatMap { name in
                TodoQuickHelpers.matchCourse(
                    name: name,
                    courses: live.courses,
                    currentSemesterId: live.currentSemester?.id
                )?.id
            }
            let reminders = Reminders.normalize(item.remindMinutesList)
            let task = GokeTask(
                id: generatedIds[idx],
                title: item.title,
                listId: matchedListId,
                tags: item.tags,
                priority: item.priority,
                due: due,
                dueHasTime: dueHasTime,
                parentId: parentId,
                remindMinutes: reminders.first,
                remindPersistent: item.remindPersistent && !reminders.isEmpty,
                courseId: matchedCourseId,
                dueBeforeNextClass: matchedCourseId != nil && due == nil,
                sortOrder: maxSortOrder + idx + 1,
                source: .IMPORT,
                updatedAt: nowMillis,
                remindMinutesList: reminders
            )
            changes.append(.add(after: .task(task)))
        }

        let cs = ChangeSet(
            description: "批量导入 \(items.count) 条待办",
            source: .IMPORT,
            createdAt: nowMillis,
            changes: changes
        )
        Task {
            let ok = await actions.commit(cs, label: "已导入 \(items.count) 条待办")
            if ok { dismiss() }
        }
    }
}
