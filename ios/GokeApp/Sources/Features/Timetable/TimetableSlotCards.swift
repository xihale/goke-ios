import Foundation
import GokeCore
import GokeCoreModel
import GokeShared
import SwiftUI

// MARK: - Live Sync Diff Preview Session & Notification

extension Notification.Name {
    /// Posted with `object` set to a `TimetableSyncDiffSession` to stage an inline academic sync diff
    /// directly onto `TimetableView` (Android `1ebf2fb` live diff preview parity).
    static let gokeStageTimetableSyncDiff = Notification.Name("app.goke.stageTimetableSyncDiff")
}

/// Identifies a specific changed timetable slot for tap-to-jump highlight during live sync diff preview.
struct TimetableDiffHighlightTarget: Equatable, Hashable, Sendable {
    let week: Int
    let courseId: String
    let dayOfWeek: Int
    let startPeriod: Int
    let endPeriod: Int
    let kind: TimetableDiffCellKind

    func matches(occurrence occ: CourseOccurrence, week: Int) -> Bool {
        self.week == week
            && courseId == occ.course.id
            && dayOfWeek == occ.date.dayOfWeek
            && startPeriod == occ.startPeriod
            && endPeriod == occ.endPeriod
    }
}

/// Staged live sync diff preview session shown inline on `TimetableView`.
struct TimetableSyncDiffSession: Equatable, Sendable {
    let id: String
    let before: AppSnapshot
    let after: AppSnapshot
    let changeSet: ChangeSet
    let report: TimetableSyncDiffReport
    let label: String
    var jumpCursor: Int = 0

    static func == (lhs: TimetableSyncDiffSession, rhs: TimetableSyncDiffSession) -> Bool {
        lhs.id == rhs.id && lhs.jumpCursor == rhs.jumpCursor && lhs.report == rhs.report
    }

    static func make(
        before: AppSnapshot,
        changeSet: ChangeSet,
        label: String = "教务课表同步"
    ) -> TimetableSyncDiffSession? {
        let report = TimetableDiff.fromChangeSet(before: before, changeSet: changeSet)
        guard !report.isEmpty else { return nil }
        let after = before.applying(changeSet, at: changeSet.createdAt)
        return TimetableSyncDiffSession(
            id: changeSet.id,
            before: before,
            after: after,
            changeSet: changeSet,
            report: report,
            label: label
        )
    }

    /// Computes ordered changed slots across all affected weeks for tap-to-jump cycling.
    func changedTargets(totalWeeks: Int) -> [TimetableDiffHighlightTarget] {
        let weeks = report.affectedWeeks.filter { (1...max(1, totalWeeks)).contains($0) }
        var out: [TimetableDiffHighlightTarget] = []
        var seen = Set<TimetableDiffHighlightTarget>()
        for week in weeks {
            let cells = TimetableDiff.week(before: before, after: after, week: week)
                .filter { $0.kind != .normal }
                .sorted { lhs, rhs in
                    if lhs.occ.date != rhs.occ.date { return lhs.occ.date < rhs.occ.date }
                    if lhs.occ.startPeriod != rhs.occ.startPeriod { return lhs.occ.startPeriod < rhs.occ.startPeriod }
                    return lhs.occ.course.id < rhs.occ.course.id
                }
            for cell in cells {
                let target = TimetableDiffHighlightTarget(
                    week: week,
                    courseId: cell.occ.course.id,
                    dayOfWeek: cell.occ.date.dayOfWeek,
                    startPeriod: cell.occ.startPeriod,
                    endPeriod: cell.occ.endPeriod,
                    kind: cell.kind
                )
                if seen.insert(target).inserted {
                    out.append(target)
                }
            }
        }
        return out
    }

    /// Resolves diff status for a given course occurrence on `week` (`nil` when unchanged).
    func diffKind(for occurrence: CourseOccurrence, week: Int) -> TimetableDiffCellKind? {
        guard report.affectedWeeks.contains(week) else { return nil }
        let cells = TimetableDiff.week(before: before, after: after, week: week)
        return cells.first(where: {
            $0.kind != .normal
                && $0.occ.course.id == occurrence.course.id
                && $0.occ.date == occurrence.date
                && $0.occ.startPeriod == occurrence.startPeriod
                && $0.occ.endPeriod == occurrence.endPeriod
        })?.kind
    }
}

// MARK: - Apple Calendar-Style Block Chrome

/// Clean rounded-rectangle surface for `TimetableView` course, event, and task blocks:
/// - `10pt` continuous corners (`GokeRadius.grouped`)
/// - Pure soft tonal fill with no leading vertical stripe bar
/// - Feathered vertical elapsed progress wipe (`14%` tint, zero hard frontier line) for ongoing items
/// - Resting borderless look (subtle border only for sync-diff states, dragging, or highlight)
struct TimetableBlockChrome: View {
    let pair: CourseColorPair
    let phase: TimePhase
    var cornerRadius: CGFloat = GokeRadius.grouped
    var cardOpacity: Double = TimetableCardStyle.defaultCardOpacity
    var borderWidth: CGFloat = 0
    var customBorderColor: Color? = nil
    var isDragging: Bool = false
    var diffKind: TimetableDiffCellKind? = nil
    var isHighlighted: Bool = false

    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.colorScheme) private var colorScheme

    private func diffAccentColor(for kind: TimetableDiffCellKind) -> Color {
        switch kind {
        case .added: theme.added
        case .modified: CourseColorPair.botanical[0].barColor
        case .removed: theme.removed
        case .normal: pair.barColor
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let clampedOpacity = min(max(cardOpacity, TimetableCardStyle.minCardOpacity), TimetableCardStyle.maxCardOpacity)
        let baseFill: Color =
            phase.isFinished
            ? CourseProgressStyle.finishedBackground(activeBg: pair.background, theme: theme)
            : pair.background

        ZStack(alignment: .leading) {
            baseFill.opacity(clampedOpacity)

            if case .ongoing(let progress) = phase {
                pair.progressWipeGradient(progress: progress)
                    .opacity(clampedOpacity)
            }
        }
        .clipShape(shape)
        .overlay {
            if isDragging {
                shape.stroke(theme.accent, lineWidth: 1.5)
            } else if isHighlighted, let diffKind {
                shape.stroke(diffAccentColor(for: diffKind), lineWidth: 2)
            } else if let diffKind, diffKind != .normal {
                shape.stroke(diffAccentColor(for: diffKind).opacity(0.75), lineWidth: 1.25)
            } else if borderWidth >= 0.1 {
                let defaultStroke = pair.foreground.opacity(colorScheme == .dark ? 0.42 : 0.32)
                shape.strokeBorder(customBorderColor ?? defaultStroke, lineWidth: borderWidth)
            }
        }
        .shadow(
            color: (isDragging && !performance.shouldDisableGlassAndBlur)
                ? Color.black.opacity(0.16)
                : .clear,
            radius: isDragging ? 8 : 0,
            y: isDragging ? 4 : 0
        )
    }
}

// MARK: - Inline Live Sync Diff Status Strip (Android 1ebf2fb Parity)

/// Translucent status strip docked above the weekday header when a live academic sync diff preview
/// is staged on `TimetableView`. Supports tap-to-jump cycling across changed slots, opening the
/// full `TimetableDiffView` detail sheet, and committing/discarding the staged `ChangeSet`.
struct SyncDiffStatusStrip: View {
    let report: TimetableSyncDiffReport
    let canJump: Bool
    let onJumpNext: () -> Void
    let onOpenDetail: () -> Void
    let onApply: () -> Void
    let onDiscard: () -> Void

    @Environment(\.gokeTheme) private var theme

    private var modifiedColor: Color {
        CourseColorPair.botanical[0].barColor
    }

    var body: some View {
        HStack(spacing: GokeSpacing.sm) {
            Button(action: onJumpNext) {
                HStack(spacing: 10) {
                    if report.addedCount > 0 {
                        dotStat(color: theme.added, label: "新增 \(report.addedCount)")
                    }
                    if report.modifiedCount > 0 {
                        dotStat(color: modifiedColor, label: "修改 \(report.modifiedCount)")
                    }
                    if report.removedCount > 0 {
                        dotStat(color: theme.removed, label: "删除 \(report.removedCount)")
                    }
                    if canJump {
                        Image(systemName: "arrow.right.circle")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canJump)
            .accessibilityLabel("跳转到下一个变更课程，\(report.notificationSummary)")

            Spacer(minLength: GokeSpacing.xs)

            Button("详情", action: onOpenDetail)
                .font(.caption.weight(.medium))
                .buttonStyle(.plain)
                .foregroundStyle(theme.accent)
                .padding(.horizontal, 4)

            Button("取消", action: onDiscard)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.mini)

            Button("应用", action: onApply)
                .buttonStyle(.borderedProminent)
                .tint(theme.accent)
                .buttonBorderShape(.capsule)
                .controlSize(.mini)
        }
        .padding(.horizontal, GokeSpacing.md)
        .padding(.vertical, 6)
        .gokeGlassCard(cornerRadius: GokeRadius.card)
    }

    private func dotStat(color: Color, label: String) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }
}
