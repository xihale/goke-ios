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
        for c in preferred.sorted(by: { $0.name < $1.name }) where seen.insert(c.name).inserted {
            out.append(c)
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
        let ignoredTokens: Set<QuickToken>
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
        config: QuickAddConfig,
        ignoredTokens: Set<QuickToken> = []
    ) -> (parsed: QuickAddResult, tokenSpans: [QuickTokenSpan]) {
        let key = ParseKey(text: text, nowMinute: nowMinute, config: config, ignoredTokens: ignoredTokens)
        if key == cachedParseKey, let cachedParsed {
            return (cachedParsed, cachedTokenSpans)
        }
        let parsed = QuickAddParser.parse(text, now: nowMinute, config: config, ignoredTokens: ignoredTokens)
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

// MARK: - QuickAddSheet (Compact Keyboard-Docked Capture)

/// Compact keyboard-docked quick-add sheet (~210pt, zero scroll in default state).
/// - Auto-focused Title + subtle Notes + conditional NLP/batch banner.
/// - Single compact horizontal trigger strip (Date `Menu` with presets + custom calendar expand,
///   Course/List `Menu`, Priority `Menu`, `"详细"` handoff passing `TodoEditDraft`) + mint circular Submit button.
struct QuickAddSheet: View {
    let initialText: String?
    let initialDate: LocalDate?
    let defaultBucket: TaskBucket?
    let defaultListId: String?
    let selectedDetent: Binding<PresentationDetent>?
    let onOpenDetail: ((TodoEditDraft) -> Void)?
    let onSwitchToEventEdit: ((EventEditDraft) -> Void)?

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
    @State private var clearedDefaultDate: Bool = false
    @State private var dueDate: Date = Date()
    @State private var dueTime: Date = QuickAddSheet.defaultTime()
    @State private var blockStart: LocalDateTime?
    @State private var blockMinutes: Int?
    @State private var showCustomDatePicker: Bool = false
    @State private var repeatFreq: Freq?
    @State private var appliedRepeatRule: Recurrence?
    @State private var remindList: [Int] = []
    @State private var remindPersistent: Bool = false
    @State private var priority: Int = 0
    @State private var listId: String?
    @State private var pendingListName: String?
    @State private var courseId: String?
    @State private var courseWeek: Int?
    @State private var tags: [String] = []
    @State private var batchLines: [String] = []
    @State private var ignoreParsed: Bool = false
    @State private var dismissedTokens: Set<QuickToken> = []
    @State private var manualPriorityOverride: Bool = false
    @State private var manualListOverride: Bool = false
    @State private var manualCourseOverride: Bool = false
    @State private var isSubmitting: Bool = false
    @State private var didInit: Bool = false
    @State private var seededDueDate: LocalDate?
    @State private var seededBlockStart: LocalDateTime?
    @State private var hasManualDateOverride: Bool = false
    @State private var bypassDismissGuard: Bool = false
    @State private var showDiscardConfirm: Bool = false
    @FocusState private var titleFocused: Bool

    init(
        initialText: String? = nil,
        initialDate: LocalDate? = nil,
        defaultBucket: TaskBucket? = nil,
        defaultListId: String? = nil,
        selectedDetent: Binding<PresentationDetent>? = nil,
        onOpenDetail: ((TodoEditDraft) -> Void)? = nil,
        onSwitchToEventEdit: ((EventEditDraft) -> Void)? = nil
    ) {
        self.initialText = initialText
        self.initialDate = initialDate
        self.defaultBucket = defaultBucket
        self.defaultListId = defaultListId
        self.selectedDetent = selectedDetent
        self.onOpenDetail = onOpenDetail
        self.onSwitchToEventEdit = onSwitchToEventEdit
    }

    // MARK: Resolved model

    private struct Resolved {
        var title: String
        var due: LocalDateTime?
        var dueHasTime: Bool
        var startDate: LocalDate?
        var blockStart: LocalDateTime?
        var blockMinutes: Int?
        var priority: Int
        var important: Bool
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
        var blockStart: LocalDateTime?
        var blockMinutes: Int?
        var priority: Int?
        var important: Bool
    }

    // MARK: Derived state

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasDraft: Bool {
        QuickAddDraftGuard.hasDraft(
            title: title,
            note: note,
            hasManualDateTimeOverride: hasManualDateOverride,
            tags: tags,
            remindMinutesList: remindList,
            hasRecurrence: repeatFreq != nil || appliedRepeatRule != nil,
            bypassGuard: bypassDismissGuard
        )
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
        let quadrant = ctx?.defaultQuadrant
        let listId = defaultListId ?? ctx?.defaultListId
        let start = ctx?.defaultStartDate ?? (bucket == .TODAY ? today : nil)
        let blockStart = ctx?.defaultBlockStart
        let blockMinutes = ctx?.defaultBlockMinutes
        let due: LocalDate? = {
            if let d = ctx?.defaultDueDate { return d }
            if blockStart != nil { return nil }
            if start != nil || bucket == .TODAY { return nil }
            if let d = initialDate { return d }
            if let quadrant, quadrant.isUrgent { return today }
            switch bucket {
            case .TOMORROW: return today.addingDays(1)
            case .THIS_WEEK: return today.addingDays(2)
            case .LATER: return today.addingDays(7)
            default: return nil
            }
        }()
        let defaultPriority: Int? = {
            guard let quadrant else { return nil }
            switch quadrant {
            case .Q1: return 3
            case .Q2: return 2
            case .Q3: return 1
            case .Q4: return 0
            }
        }()
        return ContextDefaults(
            listId: listId,
            dueDate: due,
            startDate: start,
            blockStart: blockStart,
            blockMinutes: blockMinutes,
            priority: defaultPriority,
            important: quadrant?.isImportant ?? false
        )
    }

    private func resolve(
        parsed: QuickAddResult,
        sortedLists: [TaskList],
        live: AppSnapshot,
        defaults: ContextDefaults
    ) -> Resolved {
        let useParsed = !ignoreParsed && parsed.hasBodyText(in: title)
        let resolvedTitle = useParsed ? parsed.title.trimmingCharacters(in: .whitespacesAndNewlines) : trimmedTitle

        // List: typed `#name` wins unless user explicitly chose a list/inbox via menu.
        var resolvedListId = listId
        var resolvedPending = pendingListName
        if useParsed, !manualListOverride, let name = parsed.listName {
            if let match = sortedLists.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                resolvedListId = match.id
                resolvedPending = nil
            } else {
                resolvedListId = nil
                resolvedPending = name
            }
        }

        // Course: picker value (including explicit "无") wins, otherwise typed `/name`.
        var resolvedCourseId = courseId
        if resolvedCourseId == nil, !manualCourseOverride, useParsed, let name = parsed.courseName {
            resolvedCourseId =
                TodoQuickHelpers.matchCourse(
                    name: name,
                    courses: live.courses,
                    currentSemesterId: live.currentSemester?.id
                )?.id
        }

        // Date: manual toggle / pre-filled time block wins, otherwise typed date, otherwise "Today" context start date.
        var due: LocalDateTime?
        var dueHasTime = false
        var start: LocalDate?
        var resolvedBlockStart: LocalDateTime?
        var resolvedBlockMinutes: Int?
        if let bs = blockStart, let bm = blockMinutes, bm > 0, hasDate, hasTime {
            let pick = WhenPick(date: bs.date, start: bs.time, minutes: bm)
            due = pick.resolvedDue
            dueHasTime = true
            resolvedBlockStart = pick.resolvedBlockStart
            resolvedBlockMinutes = pick.resolvedBlockMinutes
        } else if hasDate {
            let d = Self.localDate(dueDate)
            if hasTime {
                due = d.atTime(Self.localTime(dueTime))
                dueHasTime = true
            } else {
                due = d.atTime(.endOfDay)
            }
        } else if useParsed, let bs = parsed.blockStart, let bm = parsed.blockMinutes, bm > 0 {
            let pick = WhenPick(date: bs.date, start: bs.time, minutes: bm)
            due = pick.resolvedDue
            dueHasTime = pick.resolvedDueHasTime
            resolvedBlockStart = pick.resolvedBlockStart
            resolvedBlockMinutes = pick.resolvedBlockMinutes
        } else if useParsed, let pd = parsed.due {
            due = parsed.dueHasTime ? pd : pd.date.atTime(.endOfDay)
            dueHasTime = parsed.dueHasTime
        } else if resolvedCourseId == nil {
            start = clearedDefaultDate ? nil : defaults.startDate
        }

        let reminders =
            !remindList.isEmpty
            ? Reminders.normalize(remindList)
            : (useParsed ? Reminders.normalize(parsed.remindMinutesList) : [])
        let persistent =
            !remindList.isEmpty
            ? remindPersistent
            : (useParsed && parsed.remindPersistent)

        var mergedTags = tags
        if useParsed {
            for tag in parsed.tags where !mergedTags.contains(tag) { mergedTags.append(tag) }
        }

        let parsedRepeat = useParsed ? parsed.repeatRule : nil
        let rule: Recurrence? = {
            guard due != nil else { return nil }
            if let freq = repeatFreq {
                return Recurrence(freq: freq)
            }
            return appliedRepeatRule ?? parsedRepeat
        }()

        let resolvedPriority =
            manualPriorityOverride
            ? priority : (priority != 0 ? priority : (useParsed ? parsed.priority : 0))
        return Resolved(
            title: resolvedTitle,
            due: due,
            dueHasTime: dueHasTime,
            startDate: start,
            blockStart: resolvedBlockStart,
            blockMinutes: resolvedBlockMinutes,
            priority: resolvedPriority,
            important: defaults.important && (!manualPriorityOverride || resolvedPriority >= 2),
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
        let (parsed, _) = derivedCache.parse(title, nowMinute: nowMin, config: config, ignoredTokens: dismissedTokens)
        let live = container.liveSnapshot
        let (sortedLists, courses, _) = derivedCache.snapshotIndices(
            revision: container.snapshotRevision,
            live: live
        )
        let resolved = resolve(parsed: parsed, sortedLists: sortedLists, live: live, defaults: defaults)
        let suggestion = suggestionSummary(parsed: parsed, resolved: resolved, live: live, today: today)
        let canSubmit = !resolved.title.isEmpty && !isSubmitting

        ScrollView {
            compactContent(
                parsed: parsed,
                resolved: resolved,
                suggestion: suggestion,
                sortedLists: sortedLists,
                courses: courses,
                defaults: defaults,
                today: today,
                nowTime: nowMin.time,
                canSubmit: canSubmit
            )
            if showCustomDatePicker {
                customDatePickerSection
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .interactiveDismissDisabled(hasDraft)
        .confirmationDialog("放弃未添加的内容？", isPresented: $showDiscardConfirm, titleVisibility: .visible) {
            Button("放弃草稿", role: .destructive) {
                bypassDismissGuard = true
                titleFocused = false
                dismiss()
            }
            Button("继续编辑", role: .cancel) {}
        }
        .tint(theme.accent)
        .gokeKeyboardDoneToolbar()
        .onAppear {
            selectedDetent?.wrappedValue = .height(210)
            seedIfNeeded(defaults: defaults)
            titleFocused = true
        }
        .task {
            try? await Task.sleep(for: .milliseconds(120))
            if !showCustomDatePicker {
                titleFocused = true
            }
        }
        .onChange(of: title) { _, newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ignoreParsed = false
                dismissedTokens.removeAll()
            } else if !dismissedTokens.isEmpty {
                dismissedTokens = dismissedTokens.filter { newValue.contains($0.text) }
            }
            splitPastedLines(newValue)
        }
        .onChange(of: courseId) { _, _ in courseWeek = nil }
        .onChange(of: hasDate) { _, on in
            if !on {
                hasTime = false
                blockStart = nil
                blockMinutes = nil
                repeatFreq = nil
                appliedRepeatRule = nil
                remindList = []
                remindPersistent = false
            }
        }
        .onChange(of: hasTime) { _, on in
            if !on {
                blockStart = nil
                blockMinutes = nil
            }
        }
        .onChange(of: dueDate) { _, newValue in
            guard didInit else { return }
            if hasDate, Self.localDate(newValue) != seededDueDate {
                hasManualDateOverride = true
            }
            guard let bs = blockStart else { return }
            if Self.localDate(newValue) != bs.date {
                blockStart = nil
                blockMinutes = nil
            }
        }
        .onChange(of: dueTime) { _, newValue in
            guard didInit else { return }
            let picked = Self.localTime(newValue)
            if hasTime, seededBlockStart?.time != picked {
                hasManualDateOverride = true
            }
            guard let bs = blockStart else { return }
            if picked.hour != bs.time.hour || picked.minute != bs.time.minute {
                blockStart = nil
                blockMinutes = nil
            }
        }
    }

    // MARK: Compact capture layout

    @ViewBuilder
    private func compactContent(
        parsed: QuickAddResult,
        resolved: Resolved,
        suggestion: String?,
        sortedLists: [TaskList],
        courses: [Course],
        defaults: ContextDefaults,
        today: LocalDate,
        nowTime: LocalTime,
        canSubmit: Bool
    ) -> some View {
        let activeAnchorDate: LocalDate? =
            hasDate ? Self.localDate(dueDate) : (defaults.dueDate ?? defaults.startDate ?? initialDate)

        VStack(alignment: .leading, spacing: GokeSpacing.sm) {
            HStack(alignment: .center, spacing: GokeSpacing.sm) {
                TextField("新待办", text: $title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(theme.ink)
                    .focused($titleFocused)
                    .submitLabel(.done)
                    .onSubmit {
                        if canSubmit { submit(resolved, today: today) }
                    }
                    .accessibilityLabel("待办标题")

                Button {
                    requestDismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                        .frame(minWidth: 32, minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭快速添加")
            }

            TextField("备注（可选）", text: $note, axis: .vertical)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1...3)
                .accessibilityLabel("备注")

            if batchLines.count > 1 {
                Button {
                    handOffToBatch()
                } label: {
                    Label("转为批量添加（\(batchLines.count) 条）", systemImage: "text.badge.plus")
                        .font(.footnote.weight(.medium))
                }
                .buttonStyle(.borderless)
                .tint(theme.accent)
            } else if let suggestion {
                HStack(spacing: GokeSpacing.xs) {
                    Label("识别到：\(suggestion)", systemImage: "sparkles")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button("忽略") {
                        withAnimation(.snappy) { ignoreParsed = true }
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .tint(.secondary)
                    Button("应用") {
                        withAnimation(.snappy) { apply(resolved) }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .tint(theme.accent)
                }
            }

            HStack(spacing: GokeSpacing.sm) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: GokeSpacing.xs) {
                        dateMenu(parsed: parsed, resolved: resolved, defaults: defaults, today: today)
                        if let rule = resolved.repeatRule {
                            recurrenceChip(rule: rule, parsed: parsed, anchor: resolved.due?.date ?? today)
                        }
                        contextMenu(resolved: resolved, sortedLists: sortedLists, courses: courses)
                        priorityMenu(resolved: resolved)
                        Button {
                            openDetail(resolved: resolved)
                        } label: {
                            Label("详细", systemImage: "slider.horizontal.3")
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .tint(.secondary)
                        .accessibilityLabel("打开详细编辑器")

                        Button {
                            switchToEventEdit(
                                kind: .NORMAL,
                                resolved: resolved,
                                anchorDate: activeAnchorDate,
                                nowTime: nowTime
                            )
                        } label: {
                            Label("新建日程", systemImage: "calendar.badge.plus")
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .tint(.secondary)
                        .accessibilityLabel("切换到新建日程")

                        Button {
                            switchToEventEdit(
                                kind: .EXAM,
                                resolved: resolved,
                                anchorDate: activeAnchorDate,
                                nowTime: nowTime
                            )
                        } label: {
                            Label("手动添加考试", systemImage: "graduationcap")
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .tint(.secondary)
                        .accessibilityLabel("切换到手动添加考试")
                    }
                    .padding(.vertical, 2)
                }

                Button {
                    submit(resolved, today: today)
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title)
                        .foregroundStyle(canSubmit ? theme.accent : theme.muted.opacity(0.35))
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)
                .accessibilityLabel("添加待办")
            }
        }
        .padding(.horizontal, GokeSpacing.lg)
        .padding(.top, GokeSpacing.lg)
        .padding(.bottom, GokeSpacing.md)
    }

    @ViewBuilder
    private func dateMenu(
        parsed: QuickAddResult,
        resolved: Resolved,
        defaults: ContextDefaults,
        today: LocalDate
    ) -> some View {
        let tomorrow = today.addingDays(1)
        let weekend = TodoQuickHelpers.nextOrSameSaturday(from: today)
        let nextMonday = GokeWhenFormatter.nextMonday(after: today)
        let isDateSet = hasDate || resolved.due != nil || resolved.startDate != nil

        Menu {
            Button {
                selectPresetDate(today)
            } label: {
                Label("今天", systemImage: "sun.max")
            }
            Button {
                selectPresetDate(tomorrow)
            } label: {
                Label("明天", systemImage: "sunrise")
            }
            if weekend != today && weekend != tomorrow {
                Button {
                    selectPresetDate(weekend)
                } label: {
                    Label("本周末", systemImage: "calendar")
                }
            }
            Button {
                selectPresetDate(nextMonday)
            } label: {
                Label("下周一", systemImage: "calendar.badge.clock")
            }

            Divider()

            Button {
                withAnimation(.snappy) {
                    ensureDateSeed(defaults: defaults)
                    clearedDefaultDate = false
                    hasDate = true
                    if seededDueDate == nil {
                        hasManualDateOverride = true
                    }
                    showCustomDatePicker = true
                    titleFocused = false
                    selectedDetent?.wrappedValue = .large
                }
            } label: {
                Label("自定义日期…", systemImage: "calendar.badge.plus")
            }

            if isDateSet {
                Divider()
                Button(role: .destructive) {
                    withAnimation(.snappy) {
                        let hadParsedDate = !hasDate && parsed.due != nil
                        hasDate = false
                        hasTime = false
                        hasManualDateOverride = false
                        blockStart = nil
                        blockMinutes = nil
                        clearedDefaultDate = true
                        showCustomDatePicker = false
                        selectedDetent?.wrappedValue = .height(210)
                        if hadParsedDate {
                            let rewritten = QuickAddParser.rewriteQuickField(
                                current: title,
                                tokens: parsed.tokens,
                                kinds: [.date, .time],
                                add: nil
                            ).text.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !rewritten.isEmpty {
                                title = rewritten
                            }
                        }
                    }
                } label: {
                    Label("清除日期", systemImage: "xmark.circle")
                }
            }
        } label: {
            Label(dateChipTitle(resolved: resolved, today: today), systemImage: "calendar")
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .tint((isDateSet || resolved.dueBeforeNextClass) ? theme.accent : .secondary)
        .accessibilityLabel("选择日期")
    }

    private func dateChipTitle(resolved: Resolved, today: LocalDate) -> String {
        if let bs = resolved.blockStart, let bm = resolved.blockMinutes, bm > 0 {
            let pick = WhenPick(date: bs.date, start: bs.time, minutes: bm)
            return GokeWhenFormatter.formatWhenPick(pick, today: today)
        }
        if let due = resolved.due {
            let pick = WhenPick(date: due.date, start: resolved.dueHasTime ? due.time : nil)
            return GokeWhenFormatter.formatWhenPick(pick, today: today)
        }
        if let start = resolved.startDate {
            return start == today ? "今天" : TodoDateFormatter.shortDate(start)
        }
        if resolved.dueBeforeNextClass {
            return "下节课前"
        }
        return "日期"
    }

    private func selectPresetDate(_ date: LocalDate) {
        withAnimation(.snappy) {
            dueDate = Self.date(from: date)
            blockStart = nil
            blockMinutes = nil
            hasTime = false
            clearedDefaultDate = false
            hasDate = true
            hasManualDateOverride = true
            showCustomDatePicker = false
            selectedDetent?.wrappedValue = .height(210)
        }
    }

    @ViewBuilder
    private func recurrenceChip(
        rule: Recurrence,
        parsed: QuickAddResult,
        anchor: LocalDate
    ) -> some View {
        let label = TodoQuickHelpers.recurrenceSummary(rule, anchor: anchor)
        let parsedRepeatToken = parsed.tokens.first(where: { $0.kind == .repeat })
        Button {
            withAnimation(.snappy) {
                if repeatFreq != nil || appliedRepeatRule != nil {
                    repeatFreq = nil
                    appliedRepeatRule = nil
                } else if let tok = parsedRepeatToken {
                    dismissedTokens.insert(tok)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "repeat")
                Text(label)
                    .lineLimit(1)
                Image(systemName: "xmark.circle.fill")
                    .font(.caption2)
                    .opacity(0.7)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .tint(theme.accent)
        .accessibilityLabel("取消重复：\(label)")
    }

    @ViewBuilder
    private func contextMenu(
        resolved: Resolved,
        sortedLists: [TaskList],
        courses: [Course]
    ) -> some View {
        let selectedListName: String? = {
            if let pending = resolved.pendingListName { return "#\(pending)" }
            if let lid = resolved.listId {
                return sortedLists.first(where: { $0.id == lid })?.name
            }
            return nil
        }()
        let selectedCourseName: String? = resolved.courseId.flatMap { cid in
            courses.first(where: { $0.id == cid })?.name
        }
        let chipTitle: String = {
            if let list = selectedListName, let course = selectedCourseName {
                return "\(list) · \(course)"
            }
            return selectedCourseName ?? selectedListName ?? "收集箱"
        }()
        let chipIcon = selectedCourseName != nil ? "graduationcap" : "tray"
        let isActive = selectedCourseName != nil || selectedListName != nil

        Menu {
            Section("清单") {
                Button {
                    listId = nil
                    pendingListName = nil
                    manualListOverride = true
                } label: {
                    if resolved.listId == nil && resolved.pendingListName == nil {
                        Label("收集箱", systemImage: "checkmark")
                    } else {
                        Text("收集箱")
                    }
                }
                ForEach(sortedLists) { list in
                    Button {
                        listId = list.id
                        pendingListName = nil
                        manualListOverride = true
                    } label: {
                        if resolved.listId == list.id {
                            Label(list.name, systemImage: "checkmark")
                        } else {
                            Text(list.name)
                        }
                    }
                }
            }

            if !courses.isEmpty {
                Section("关联课程") {
                    Button {
                        courseId = nil
                        manualCourseOverride = true
                    } label: {
                        if resolved.courseId == nil {
                            Label("无", systemImage: "checkmark")
                        } else {
                            Text("无")
                        }
                    }
                    ForEach(courses) { course in
                        Button {
                            courseId = course.id
                            manualCourseOverride = true
                        } label: {
                            if resolved.courseId == course.id {
                                Label(course.name, systemImage: "checkmark")
                            } else {
                                Text(course.name)
                            }
                        }
                    }
                }
            }
        } label: {
            Label(chipTitle, systemImage: chipIcon)
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .tint(isActive ? theme.accent : .secondary)
        .accessibilityLabel("选择清单或关联课程")
    }

    @ViewBuilder
    private func priorityMenu(resolved: Resolved) -> some View {
        let p = resolved.priority
        let activeTint = theme.priorityColor(p) ?? theme.accent
        let shortLabel: String? = {
            switch p {
            case 1: return "低"
            case 2: return "中"
            case 3...: return "高"
            default: return nil
            }
        }()

        Menu {
            ForEach([(0, "无"), (1, "低"), (2, "中"), (3, "高")], id: \.0) { level, label in
                Button {
                    priority = level
                    manualPriorityOverride = true
                } label: {
                    if p == level {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
            }
        } label: {
            if let shortLabel {
                Label(shortLabel, systemImage: "flag.fill")
                    .lineLimit(1)
            } else {
                Image(systemName: "flag")
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .tint(p > 0 ? activeTint : .secondary)
        .accessibilityLabel("选择优先级")
    }

    @ViewBuilder
    private var customDatePickerSection: some View {
        VStack(alignment: .leading, spacing: GokeSpacing.sm) {
            Divider()
            DatePicker("日期", selection: $dueDate, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .tint(theme.accent)

            if hasTime {
                HStack(spacing: GokeSpacing.sm) {
                    DatePicker(selection: $dueTime, displayedComponents: .hourAndMinute) {
                        Label {
                            Text("时间")
                                .foregroundStyle(theme.ink)
                        } icon: {
                            Image(systemName: "clock")
                                .foregroundStyle(theme.accent)
                        }
                    }
                    .tint(theme.accent)

                    Button {
                        withAnimation(.snappy) {
                            hasTime = false
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除时间")
                }
            } else {
                Button {
                    withAnimation(.snappy) {
                        dueTime = Self.defaultTime()
                        hasTime = true
                        hasManualDateOverride = true
                    }
                } label: {
                    HStack {
                        Label {
                            Text("时间")
                                .foregroundStyle(theme.ink)
                        } icon: {
                            Image(systemName: "clock")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("全天")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            HStack {
                Spacer()
                Button("收起日历") {
                    withAnimation(.snappy) {
                        showCustomDatePicker = false
                        selectedDetent?.wrappedValue = .height(210)
                    }
                }
                .font(.subheadline.weight(.medium))
                .tint(theme.accent)
            }
        }
        .padding(.horizontal, GokeSpacing.lg)
        .padding(.bottom, GokeSpacing.lg)
    }

    private func openDetail(resolved: Resolved) {
        let draft = TodoEditDraft(
            title: resolved.title.isEmpty ? trimmedTitle : resolved.title,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            due: resolved.due,
            dueHasTime: resolved.dueHasTime,
            startDate: resolved.startDate,
            priority: resolved.priority,
            listId: resolved.listId,
            pendingListName: resolved.pendingListName,
            courseId: resolved.courseId,
            courseWeek: courseWeek,
            dueBeforeNextClass: resolved.dueBeforeNextClass,
            tags: resolved.tags,
            remindMinutesList: resolved.remindList,
            remindPersistent: resolved.persistent,
            repeatRule: resolved.repeatRule,
            blockStart: resolved.blockStart,
            blockMinutes: resolved.blockMinutes
        )
        bypassDismissGuard = true
        titleFocused = false
        if let onOpenDetail {
            onOpenDetail(draft)
        } else {
            dismiss()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                router.present(.todoEdit(draft: draft))
            }
        }
    }

    // MARK: Suggestion

    private func suggestionSummary(
        parsed: QuickAddResult,
        resolved: Resolved,
        live: AppSnapshot,
        today: LocalDate
    ) -> String? {
        guard !ignoreParsed, parsed.hasBodyText(in: title), !parsed.tokens.isEmpty else { return nil }
        var parts: [String] = []
        if let bs = parsed.blockStart, let bm = parsed.blockMinutes, bm > 0 {
            let pick = WhenPick(date: bs.date, start: bs.time, minutes: bm)
            parts.append(GokeWhenFormatter.formatWhenPick(pick, today: today))
        } else if let due = parsed.due {
            let pick = WhenPick(date: due.date, start: parsed.dueHasTime ? due.time : nil)
            parts.append(GokeWhenFormatter.formatWhenPick(pick, today: today))
        }
        if let rule = parsed.repeatRule {
            parts.append(TodoQuickHelpers.recurrenceSummary(rule, anchor: parsed.due?.date ?? today))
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
        if let bs = r.blockStart, let bm = r.blockMinutes, bm > 0 {
            hasDate = true
            dueDate = Self.date(from: bs.date)
            hasTime = true
            dueTime = Self.date(from: bs.time)
            blockStart = bs
            blockMinutes = bm
        } else if let due = r.due {
            hasDate = true
            dueDate = Self.date(from: due.date)
            hasTime = r.dueHasTime
            if r.dueHasTime { dueTime = Self.date(from: due.time) }
            blockStart = nil
            blockMinutes = nil
        }
        priority = r.priority
        listId = r.listId
        pendingListName = r.pendingListName
        courseId = r.courseId
        tags = r.tags
        remindList = r.remindList
        remindPersistent = r.persistent
        appliedRepeatRule = r.repeatRule
        repeatFreq = nil
    }

    // MARK: Lifecycle helpers

    private func seedIfNeeded(defaults: ContextDefaults) {
        guard !didInit else { return }
        didInit = true
        listId = defaults.listId
        if let defaultPriority = defaults.priority {
            priority = defaultPriority
        }
        seededDueDate = defaults.blockStart?.date ?? defaults.dueDate
        seededBlockStart = defaults.blockStart
        hasManualDateOverride = false
        if let bs = defaults.blockStart, let bm = defaults.blockMinutes, bm > 0 {
            blockStart = bs
            blockMinutes = bm
            dueDate = Self.date(from: bs.date)
            dueTime = Self.date(from: bs.time)
            hasDate = true
            hasTime = true
        } else if let d = defaults.dueDate {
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

    private func requestDismiss() {
        if hasDraft {
            titleFocused = false
            showDiscardConfirm = true
        } else {
            titleFocused = false
            dismiss()
        }
    }

    private func handOffToBatch() {
        let lines = batchLines
        bypassDismissGuard = true
        titleFocused = false
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            router.present(.batchAdd(lines: lines))
        }
    }

    private func switchToEventEdit(
        kind: EventKind,
        resolved: Resolved,
        anchorDate: LocalDate?,
        nowTime: LocalTime
    ) {
        let draft = QuickAddEventHandoffMapper.makeEventDraft(
            title: resolved.title.isEmpty ? trimmedTitle : resolved.title,
            note: note,
            kind: kind,
            due: resolved.due,
            dueHasTime: resolved.dueHasTime,
            startDate: resolved.startDate,
            blockStart: resolved.blockStart,
            blockMinutes: resolved.blockMinutes,
            anchorDate: anchorDate,
            remindMinutesList: resolved.remindList,
            recurrence: resolved.repeatRule,
            nowTime: nowTime
        )
        bypassDismissGuard = true
        titleFocused = false
        if let onSwitchToEventEdit {
            onSwitchToEventEdit(draft)
        } else {
            dismiss()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                router.present(
                    .eventEdit(
                        initialDate: draft.start?.date ?? anchorDate,
                        initialKind: kind,
                        draft: draft
                    )
                )
            }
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
            !rawName.isEmpty
        {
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
            blockStart: r.blockStart,
            blockMinutes: r.blockMinutes,
            sortOrder: maxSort + 1,
            source: .MANUAL,
            updatedAt: nowMillis,
            remindMinutesList: r.remindList,
            important: r.important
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
            if let bs = r.blockStart, let bm = r.blockMinutes, bm > 0 {
                let pick = WhenPick(date: bs.date, start: bs.time, minutes: bm)
                return " · \(GokeWhenFormatter.formatWhenPick(pick, today: today))"
            }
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
                bypassDismissGuard = true
                titleFocused = false
                dismiss()
            }
        }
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
    @State private var isSubmitting: Bool = false
    @State private var didInit: Bool = false
    @FocusState private var editorFocused: Bool

    init(lines: [String] = []) {
        self.initialLines = lines
    }

    private var isDirty: Bool {
        !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
                    ZStack(alignment: .topLeading) {
                        if rawText.isEmpty {
                            Text("每行输入一条待办，例如：\n明天 18:00 交作业 /高数 !高")
                                .font(.body)
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                                .padding(.leading, 4)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $rawText)
                            .focused($editorFocused)
                            .frame(minHeight: 110)
                    }
                } header: {
                    Text("待办内容")
                } footer: {
                    Text("每行一条，缩进为子任务。支持日期、!高、#清单、@标签、/课程。")
                }

                Section("默认设置") {
                    Picker("清单", selection: $selectedListId) {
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
            .gokeKeyboardDoneToolbar()
            .gokeEditorToolbar(
                title: "批量添加",
                canSave: !parsedItems.isEmpty,
                isDirty: isDirty,
                saveLabel: "添加 \(parsedItems.count) 条",
                isSaving: isSubmitting,
                discardTitle: "放弃未添加的内容？",
                discardActionTitle: "放弃",
                onCancel: { dismiss() },
                onSave: { commitBatch(parsedItems, sharedDueDate: sharedDueDate) }
            )
            .onAppear {
                if !didInit {
                    didInit = true
                    if !initialLines.isEmpty {
                        rawText = initialLines.joined(separator: "\n")
                    }
                    editorFocused = true
                }
            }
        }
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
        if let rule = item.repeatRule {
            caption.append(TodoQuickHelpers.recurrenceSummary(rule, anchor: item.due?.date ?? now.date))
        }
        if let course = matchedCourse {
            caption.append("/\(course.name)")
        } else if let cname = item.courseName {
            caption.append("/\(cname)（未匹配）")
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
        guard !isSubmitting, !items.isEmpty else { return }
        isSubmitting = true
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
            if let existing = existingLists.first(where: {
                $0.name.localizedCaseInsensitiveCompare(raw) == .orderedSame
            }) {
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
            let itemBlockStart: LocalDateTime?
            let itemBlockMinutes: Int?
            if let bs = item.blockStart, let bm = item.blockMinutes, bm > 0 {
                let pick = WhenPick(date: bs.date, start: bs.time, minutes: bm)
                due = pick.resolvedDue
                dueHasTime = pick.resolvedDueHasTime
                itemBlockStart = pick.resolvedBlockStart
                itemBlockMinutes = pick.resolvedBlockMinutes
            } else if let parsedDue = item.due {
                due = item.dueHasTime ? parsedDue : parsedDue.date.atTime(.endOfDay)
                dueHasTime = item.dueHasTime
                itemBlockStart = nil
                itemBlockMinutes = nil
            } else if let sharedDueDate {
                due = sharedDueDate.atTime(.endOfDay)
                dueHasTime = false
                itemBlockStart = nil
                itemBlockMinutes = nil
            } else {
                due = nil
                dueHasTime = false
                itemBlockStart = nil
                itemBlockMinutes = nil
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
                repeat: item.repeatRule,
                remindMinutes: reminders.first,
                remindPersistent: item.remindPersistent && !reminders.isEmpty,
                courseId: matchedCourseId,
                dueBeforeNextClass: matchedCourseId != nil && due == nil,
                blockStart: itemBlockStart,
                blockMinutes: itemBlockMinutes,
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
            if ok {
                dismiss()
            } else {
                isSubmitting = false
            }
        }
    }
}
