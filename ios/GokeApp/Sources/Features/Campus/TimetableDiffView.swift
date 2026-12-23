import GokeCore
import GokeCoreModel
import GokeShared
import SwiftUI

/// Native SwiftUI sheet previewing academic sync timetable changes:
/// green for added, red for removed, blue for modified (with old → new field diffs),
/// plus a visual weekly diff timetable view.
public struct TimetableDiffView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.gokeTheme) private var theme

    public let before: AppSnapshot
    public let after: AppSnapshot
    public let report: TimetableSyncDiffReport
    public let onConfirm: (() -> Void)?

    private enum PreviewTab: Int, CaseIterable, Identifiable {
        case list = 0
        case grid = 1
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .list: "变更列表"
            case .grid: "课表视图"
            }
        }
    }

    @State private var selectedTab: PreviewTab = .list
    @State private var selectedWeek: Int

    private var totalWeeks: Int {
        max(1, (after.live().currentSemester ?? before.live().currentSemester)?.totalWeeks ?? 20)
    }

    private var modifiedAccent: Color { CourseColorPair.botanical[0].barColor }
    private var modifiedFill: Color { CourseColorPair.botanical[0].background }

    public init(
        before: AppSnapshot,
        after: AppSnapshot,
        report: TimetableSyncDiffReport,
        onConfirm: (() -> Void)? = nil
    ) {
        self.before = before
        self.after = after
        self.report = report
        self.onConfirm = onConfirm
        let maxW = max(1, (after.live().currentSemester ?? before.live().currentSemester)?.totalWeeks ?? 20)
        let firstW = report.affectedWeeks.first ?? 1
        _selectedWeek = State(initialValue: min(max(1, firstW), maxW))
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: GokeSpacing.md) {
                summaryPills
                    .padding(.horizontal, GokeSpacing.md)

                Picker("预览模式", selection: $selectedTab) {
                    ForEach(PreviewTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, GokeSpacing.md)

                if selectedTab == .list {
                    listBody
                } else {
                    gridBody
                }
            }
            .padding(.top, GokeSpacing.sm)
            .navigationTitle("课表变更预览")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                if let onConfirm {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("确认导入") {
                            onConfirm()
                            dismiss()
                        }
                        .fontWeight(.semibold)
                    }
                }
            }
        }
    }

    private var summaryPills: some View {
        HStack(spacing: GokeSpacing.sm) {
            if report.addedCount > 0 {
                countPill("新增 \(report.addedCount)", fg: theme.added, bg: theme.added.opacity(0.14))
            }
            if report.modifiedCount > 0 {
                countPill("修改 \(report.modifiedCount)", fg: modifiedAccent, bg: modifiedFill)
            }
            if report.removedCount > 0 {
                countPill("删除 \(report.removedCount)", fg: theme.removed, bg: theme.removed.opacity(0.14))
            }
            Spacer(minLength: 0)
        }
    }

    private func countPill(_ text: String, fg: Color, bg: Color) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(fg)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(bg, in: RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous))
    }

    private var listBody: some View {
        ScrollView {
            LazyVStack(spacing: GokeSpacing.sm) {
                ForEach(report.entries) { entry in
                    entryCard(entry)
                }
            }
            .padding(.horizontal, GokeSpacing.md)
            .padding(.bottom, GokeSpacing.lg)
        }
    }

    private func entryCard(_ entry: TimetableSyncDiffEntry) -> some View {
        let (accent, bg, badge): (Color, Color, String) = {
            switch entry.kind {
            case .added: (theme.added, theme.added.opacity(0.10), "新增")
            case .modified: (modifiedAccent, modifiedFill.opacity(0.55), "修改")
            case .removed: (theme.removed, theme.removed.opacity(0.10), "删除")
            }
        }()

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(badge)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        accent.opacity(0.16),
                        in: RoundedRectangle(cornerRadius: GokeRadius.xs, style: .continuous)
                    )

                if entry.isExam {
                    Text("考试")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(theme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            theme.accent.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: GokeRadius.xs, style: .continuous)
                        )
                }

                Text(entry.courseName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.ink)
                    .strikethrough(entry.kind == .removed, color: theme.removed)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }

            if !entry.summary.isEmpty {
                Text(entry.summary)
                    .font(.caption)
                    .foregroundStyle(theme.muted)
            }

            ForEach(entry.fieldDiffs) { fd in
                Text("\(fd.field)：\(fd.before) → \(fd.after)")
                    .font(.caption)
                    .foregroundStyle(accent)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bg, in: RoundedRectangle(cornerRadius: GokeRadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: GokeRadius.card, style: .continuous)
                .stroke(accent.opacity(0.35), lineWidth: 1)
        )
    }

    private var gridBody: some View {
        ScrollView {
            VStack(spacing: GokeSpacing.md) {
                Stepper(value: $selectedWeek, in: 1...totalWeeks) {
                    Text("第 \(selectedWeek) 周")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                }
                .padding(.horizontal, GokeSpacing.md)

                if report.affectedWeeks.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(report.affectedWeeks.prefix(12), id: \.self) { w in
                                Button("第\(w)周") {
                                    selectedWeek = w
                                }
                                .font(.caption.weight(w == selectedWeek ? .semibold : .regular))
                                .monospacedDigit()
                                .buttonStyle(.bordered)
                                .tint(w == selectedWeek ? theme.accent : theme.muted)
                                .controlSize(.small)
                            }
                        }
                        .padding(.horizontal, GokeSpacing.md)
                    }
                }

                let cells = TimetableDiff.week(before: before, after: after, week: selectedWeek)
                if cells.isEmpty {
                    Text("第 \(selectedWeek) 周暂无课程或变更")
                        .font(.subheadline)
                        .foregroundStyle(theme.muted)
                        .padding(.vertical, 24)
                } else {
                    weekDayList(cells)
                        .padding(.horizontal, GokeSpacing.md)
                }
            }
            .padding(.bottom, GokeSpacing.lg)
        }
    }

    private func weekDayList(_ cells: [TimetableDiffCell]) -> some View {
        let grouped = Dictionary(grouping: cells, by: { $0.occ.date.dayOfWeek })
        let days = (1...7).filter { !(grouped[$0]?.isEmpty ?? true) }
        let dayNames = ["", "周一", "周二", "周三", "周四", "周五", "周六", "周日"]

        return VStack(spacing: GokeSpacing.sm) {
            ForEach(days, id: \.self) { day in
                let dayCells = (grouped[day] ?? []).sorted { lhs, rhs in
                    if lhs.occ.startPeriod != rhs.occ.startPeriod { return lhs.occ.startPeriod < rhs.occ.startPeriod }
                    return lhs.occ.course.name < rhs.occ.course.name
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(day < dayNames.count ? dayNames[day] : "周\(day)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.muted)

                    ForEach(Array(dayCells.enumerated()), id: \.offset) { _, cell in
                        let (fg, bg, border): (Color, Color, Color) = {
                            switch cell.kind {
                            case .added: (theme.added, theme.added.opacity(0.12), theme.added.opacity(0.45))
                            case .modified: (modifiedAccent, modifiedFill.opacity(0.6), modifiedAccent.opacity(0.45))
                            case .removed: (theme.removed, theme.removed.opacity(0.12), theme.removed.opacity(0.45))
                            case .normal: (theme.ink, theme.surface, theme.muted.opacity(0.25))
                            }
                        }()
                        HStack(spacing: 8) {
                            Text("\(cell.occ.startPeriod)–\(cell.occ.endPeriod)")
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(fg)
                            Text(cell.occ.course.name)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(fg)
                                .strikethrough(cell.kind == .removed, color: theme.removed)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            if !cell.occ.room.isEmpty {
                                Text(cell.occ.room)
                                    .font(.caption2)
                                    .foregroundStyle(fg.opacity(0.85))
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(bg, in: RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: GokeRadius.control, style: .continuous)
                                .stroke(border, lineWidth: 1)
                        )
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: GokeRadius.card, style: .continuous))
            }
        }
    }
}
