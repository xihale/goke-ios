import Foundation
import GokeCore
import GokeShared
import SwiftUI

/// Interactive 2x2 Eisenhower Matrix view for open tasks.
/// - Displays all four quadrants (`Q1`–`Q4`) in a responsive 2x2 grid of scrollable cards.
/// - Supports inline completion, per-quadrant quick-add, drag-and-drop between quadrants
///   (`.draggable` / `.dropDestination`, never blocking vertical scroll), and an accessible
///   move-to-quadrant menu on every task.
struct TodoMatrixView: View {
    let sections: [MatrixSection]
    let effectiveDueByTaskId: [String: LocalDateTime]
    let now: LocalDateTime
    let simplifyMotion: Bool
    let onToggleDone: (GokeTask) -> Void
    let onTapTask: (GokeTask) -> Void
    let onQuickAdd: (MatrixQuadrant) -> Void
    let onMoveToQuadrant: (String, MatrixQuadrant) -> Void

    @Environment(\.gokeTheme) private var theme

    private func section(for quadrant: MatrixQuadrant) -> MatrixSection {
        sections.first(where: { $0.quadrant == quadrant })
            ?? MatrixSection(quadrant: quadrant, tasks: [])
    }

    var body: some View {
        GeometryReader { proxy in
            let rowSpacing: CGFloat = 10
            let colSpacing: CGFloat = 10
            let padding: CGFloat = 12
            let availableHeight = max(proxy.size.height - padding * 2 - rowSpacing, 360)
            let rowHeight = availableHeight / 2

            VStack(spacing: rowSpacing) {
                HStack(spacing: colSpacing) {
                    QuadrantCardView(
                        section: section(for: .Q1),
                        effectiveDueByTaskId: effectiveDueByTaskId,
                        now: now,
                        simplifyMotion: simplifyMotion,
                        accentColor: quadrantColor(.Q1),
                        onToggleDone: onToggleDone,
                        onTapTask: onTapTask,
                        onQuickAdd: { onQuickAdd(.Q1) },
                        onMoveToQuadrant: onMoveToQuadrant
                    )
                    QuadrantCardView(
                        section: section(for: .Q2),
                        effectiveDueByTaskId: effectiveDueByTaskId,
                        now: now,
                        simplifyMotion: simplifyMotion,
                        accentColor: quadrantColor(.Q2),
                        onToggleDone: onToggleDone,
                        onTapTask: onTapTask,
                        onQuickAdd: { onQuickAdd(.Q2) },
                        onMoveToQuadrant: onMoveToQuadrant
                    )
                }
                .frame(height: rowHeight)

                HStack(spacing: colSpacing) {
                    QuadrantCardView(
                        section: section(for: .Q3),
                        effectiveDueByTaskId: effectiveDueByTaskId,
                        now: now,
                        simplifyMotion: simplifyMotion,
                        accentColor: quadrantColor(.Q3),
                        onToggleDone: onToggleDone,
                        onTapTask: onTapTask,
                        onQuickAdd: { onQuickAdd(.Q3) },
                        onMoveToQuadrant: onMoveToQuadrant
                    )
                    QuadrantCardView(
                        section: section(for: .Q4),
                        effectiveDueByTaskId: effectiveDueByTaskId,
                        now: now,
                        simplifyMotion: simplifyMotion,
                        accentColor: quadrantColor(.Q4),
                        onToggleDone: onToggleDone,
                        onTapTask: onTapTask,
                        onQuickAdd: { onQuickAdd(.Q4) },
                        onMoveToQuadrant: onMoveToQuadrant
                    )
                }
                .frame(height: rowHeight)
            }
            .padding(padding)
        }
    }

    private func quadrantColor(_ quadrant: MatrixQuadrant) -> Color {
        switch quadrant {
        case .Q1: theme.error
        case .Q2: theme.accent
        case .Q3: theme.priorityMedium
        case .Q4: theme.muted
        }
    }
}

// MARK: - Quadrant Card

private struct QuadrantCardView: View {
    let section: MatrixSection
    let effectiveDueByTaskId: [String: LocalDateTime]
    let now: LocalDateTime
    let simplifyMotion: Bool
    let accentColor: Color
    let onToggleDone: (GokeTask) -> Void
    let onTapTask: (GokeTask) -> Void
    let onQuickAdd: () -> Void
    let onMoveToQuadrant: (String, MatrixQuadrant) -> Void

    @Environment(\.gokeTheme) private var theme
    @State private var isDropTargeted: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
                .overlay(theme.outlineVariant)

            if section.tasks.isEmpty {
                VStack {
                    Spacer(minLength: 0)
                    Text("暂无待办")
                        .font(.caption)
                        .foregroundStyle(theme.muted)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(section.tasks) { task in
                            MatrixTaskCardView(
                                task: task,
                                currentQuadrant: section.quadrant,
                                effectiveDue: effectiveDueByTaskId[task.id] ?? task.due,
                                now: now,
                                onToggleDone: { onToggleDone(task) },
                                onTapTask: { onTapTask(task) },
                                onMoveToQuadrant: { target in
                                    onMoveToQuadrant(task.id, target)
                                }
                            )
                        }
                    }
                    .padding(8)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isDropTargeted ? accentColor.opacity(0.08) : theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(
                    isDropTargeted ? accentColor : theme.outlineVariant,
                    lineWidth: isDropTargeted ? 1.5 : 0.5
                )
        )
        .dropDestination(for: String.self) { items, _ in
            guard let taskId = items.first, !taskId.isEmpty else { return false }
            onMoveToQuadrant(taskId, section.quadrant)
            return true
        } isTargeted: { targeted in
            if simplifyMotion {
                isDropTargeted = targeted
            } else {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isDropTargeted = targeted
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(section.quadrant.title)，\(section.tasks.count) 项待办")
    }

    private var header: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(accentColor)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)

            Text(section.quadrant.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(accentColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Spacer(minLength: 2)

            Text("\(section.tasks.count)")
                .font(.caption2.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(theme.muted)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule(style: .continuous)
                        .fill(theme.surfaceHigh)
                )

            Button(action: onQuickAdd) {
                Image(systemName: "plus.circle")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(accentColor)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("添加到\(section.quadrant.title)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
    }
}

// MARK: - Matrix Task Card

private struct MatrixTaskCardView: View {
    let task: GokeTask
    let currentQuadrant: MatrixQuadrant
    let effectiveDue: LocalDateTime?
    let now: LocalDateTime
    let onToggleDone: () -> Void
    let onTapTask: () -> Void
    let onMoveToQuadrant: (MatrixQuadrant) -> Void

    @Environment(\.gokeTheme) private var theme

    private var isOverdue: Bool {
        TaskLogic.isOverdue(task, due: effectiveDue, now: now)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button(action: onToggleDone) {
                Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17))
                    .foregroundStyle(task.done ? theme.accent : theme.muted)
            }
            .buttonStyle(.plain)
            .padding(.top, 1)
            .accessibilityLabel(task.done ? "取消完成「\(task.title)」" : "完成「\(task.title)」")

            VStack(alignment: .leading, spacing: 3) {
                Text(task.title)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(theme.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 4) {
                    if task.isExam {
                        Text("考试")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(theme.onError)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(theme.error))
                    }
                    if let due = effectiveDue {
                        Text(
                            TodoDateFormatter.dueLabel(
                                due: due,
                                hasTime: task.dueHasTime || task.dueBeforeNextClass,
                                now: now,
                                dueBeforeNextClass: task.dueBeforeNextClass
                            )
                        )
                        .font(.caption2)
                        .foregroundStyle(isOverdue ? theme.error : theme.muted)
                        .lineLimit(1)
                    } else if let start = task.startDate {
                        Text(TodoDateFormatter.shortDate(start))
                            .font(.caption2)
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onTapTask)

            Menu {
                ForEach(MatrixQuadrant.allCases.filter { $0 != currentQuadrant }) { target in
                    Button("移至 \(target.title)") {
                        onMoveToQuadrant(target)
                    }
                }
                Divider()
                Button("编辑详情", action: onTapTask)
                Button(task.done ? "取消完成" : "标记完成", action: onToggleDone)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.caption)
                    .foregroundStyle(theme.muted)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("移动「\(task.title)」到其他象限")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(theme.surfaceHigh)
        )
        .draggable(task.id)
        .contextMenu {
            Menu("移至象限") {
                ForEach(MatrixQuadrant.allCases.filter { $0 != currentQuadrant }) { target in
                    Button(target.title) {
                        onMoveToQuadrant(target)
                    }
                }
            }
            Button("编辑详情", action: onTapTask)
            Button(task.done ? "取消完成" : "标记完成", action: onToggleDone)
        }
    }
}
