import GokeCore
import GokeShared
import SwiftUI

// MARK: - Borderless Week Preset Strip

/// A single preset option displayed in `WeekPresetStrip`.
struct WeekPresetOption: Identifiable, Sendable, Equatable {
    let id: String
    let title: String
    let weeks: Set<Int>

    init(id: String? = nil, title: String, weeks: Set<Int>) {
        self.id = id ?? title
        self.title = title
        self.weeks = weeks
    }
}

/// Borderless horizontal preset strip modeled on `InlineTabStrip` in `DESIGN.md`.
/// Uses native semantic accent ink, semibold weight, and a 2pt underline for the active preset,
/// with zero capsule backgrounds and zero tap haptics.
struct WeekPresetStrip: View {
    let options: [WeekPresetOption]
    let selectedWeeks: Set<Int>
    let onSelect: (Set<Int>) -> Void

    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    var body: some View {
        HStack(spacing: GokeSpacing.md) {
            ForEach(options) { option in
                let isActive = selectedWeeks == option.weeks
                Button {
                    withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                        onSelect(option.weeks)
                    }
                } label: {
                    VStack(spacing: 4) {
                        Text(option.title)
                            .font(GokeTypography.labelLarge.weight(isActive ? .semibold : .medium))
                            .monospacedDigit()
                            .foregroundStyle(isActive ? theme.accent : theme.muted)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Capsule()
                            .fill(isActive ? theme.accent : .clear)
                            .frame(height: 2)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isActive ? .isSelected : [])
            }
        }
    }
}

// MARK: - Continuous Single-Week Scrubber

/// Continuous horizontal single-week scrubber mirroring Android `WeekScrubberBar`.
/// Supports tap, magnetic-detent horizontal drag with edge rubber-banding, a floating indicator
/// while scrubbing, current-week dot marker, borderless jump-to-current action, and VoiceOver
/// adjustable actions. Haptics fire only when dragging snaps across week ticks, never on plain taps.
struct WeekScrubberBar: View {
    let selectedWeek: Int
    let currentWeek: Int
    let totalWeeks: Int
    var nonEmptyWeeks: Set<Int> = []
    var weekTitle: (Int) -> String = { "第 \($0) 周" }
    var weekSubtitle: ((Int) -> String)?
    var jumpToCurrentLabel: String = "回本周"
    let onSelect: (Int) -> Void
    var onJumpToCurrent: (() -> Void)?

    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isDragging = false
    @State private var dragStartX: CGFloat?
    @State private var visualWeek: Double = 1
    @State private var snappedWeek: Int = 1
    @State private var edgeOvershoot: CGFloat = 0
    @State private var gestureCancelled = false

    private let trackInset: CGFloat = 14
    private let maxOvershoot: CGFloat = 10

    private var safeTotal: Int { max(1, totalWeeks) }
    private var clampedSelected: Int { min(max(selectedWeek, 1), safeTotal) }
    private var clampedCurrent: Int { min(max(currentWeek, 1), safeTotal) }
    private var displayWeek: Int { isDragging ? snappedWeek : clampedSelected }

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: GokeSpacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: GokeSpacing.sm) {
                Text(weekTitle(displayWeek))
                    .font(GokeTypography.titleMedium.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(theme.ink)

                if let subtitle = weekSubtitle?(displayWeek), !subtitle.isEmpty {
                    Text(subtitle)
                        .font(GokeTypography.footnote)
                        .monospacedDigit()
                        .foregroundStyle(displayWeek == clampedCurrent ? theme.accent : theme.muted)
                }

                Spacer(minLength: GokeSpacing.sm)

                if displayWeek != clampedCurrent {
                    Button {
                        withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                            if let onJumpToCurrent {
                                onJumpToCurrent()
                            } else {
                                onSelect(clampedCurrent)
                            }
                        }
                    } label: {
                        Text(jumpToCurrentLabel)
                            .font(GokeTypography.labelLarge.weight(.semibold))
                            .foregroundStyle(theme.accent)
                            .frame(minHeight: 44)
                            .padding(.horizontal, GokeSpacing.xs)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            GeometryReader { proxy in
                let width = max(1, proxy.size.width)
                let startX = Double(trackInset)
                let endX = max(startX, Double(width - trackInset))
                let activeWeek = isDragging ? visualWeek : Double(clampedSelected)
                let thumbX =
                    CGFloat(
                        WeekTrackMath.weekToXFloat(
                            week: activeWeek,
                            trackStartX: startX,
                            trackEndX: endX,
                            minWeek: 1,
                            maxWeek: Double(safeTotal)
                        )
                    ) + edgeOvershoot

                ZStack(alignment: .topLeading) {
                    Canvas { context, size in
                        let cy = size.height * 0.5
                        let cStartX = Double(trackInset)
                        let cEndX = max(cStartX, Double(size.width - trackInset))
                        let cThumbX =
                            CGFloat(
                                WeekTrackMath.weekToXFloat(
                                    week: activeWeek,
                                    trackStartX: cStartX,
                                    trackEndX: cEndX,
                                    minWeek: 1,
                                    maxWeek: Double(safeTotal)
                                )
                            ) + edgeOvershoot

                        // Base track
                        var basePath = Path()
                        basePath.move(to: CGPoint(x: cStartX, y: cy))
                        basePath.addLine(to: CGPoint(x: cEndX, y: cy))
                        context.stroke(
                            basePath,
                            with: .color(theme.surfaceHighest),
                            style: StrokeStyle(lineWidth: 4, lineCap: .round)
                        )

                        // Progress trace
                        let clampedThumbX = min(max(Double(cThumbX), cStartX), cEndX)
                        if clampedThumbX > cStartX {
                            var progressPath = Path()
                            progressPath.move(to: CGPoint(x: cStartX, y: cy))
                            progressPath.addLine(to: CGPoint(x: clampedThumbX, y: cy))
                            context.stroke(
                                progressPath,
                                with: .color(theme.accent.opacity(0.28)),
                                style: StrokeStyle(lineWidth: 4, lineCap: .round)
                            )
                        }

                        // Week tick dots with proximity emphasis
                        for w in 1...safeTotal {
                            let x = WeekTrackMath.weekToX(
                                week: w,
                                trackStartX: cStartX,
                                trackEndX: cEndX,
                                minWeek: 1,
                                maxWeek: safeTotal
                            )
                            let proximity = max(0.0, min(1.0, 1.0 - abs(Double(w) - activeWeek) / 1.5))
                            let isEmpty = !nonEmptyWeeks.isEmpty && !nonEmptyWeeks.contains(w)
                            let baseAlpha = isEmpty ? 0.16 : 0.30
                            let radius = 2.0 * (1.0 + 0.35 * proximity)
                            let dotColor =
                                proximity > 0.05
                                ? theme.accent.opacity(baseAlpha + 0.36 * proximity)
                                : theme.muted.opacity(baseAlpha)
                            let rect = CGRect(x: x - radius, y: cy - radius, width: radius * 2, height: radius * 2)
                            context.fill(Path(ellipseIn: rect), with: .color(dotColor))
                        }

                        // Current week marker dot when browsing another week
                        if clampedCurrent != displayWeek {
                            let currentX = WeekTrackMath.weekToX(
                                week: clampedCurrent,
                                trackStartX: cStartX,
                                trackEndX: cEndX,
                                minWeek: 1,
                                maxWeek: safeTotal
                            )
                            let r = 4.0
                            let rect = CGRect(x: currentX - r, y: cy - r, width: r * 2, height: r * 2)
                            context.fill(Path(ellipseIn: rect), with: .color(theme.accent.opacity(0.45)))
                        }

                        // Active thumb + halo
                        let thumbRadius: CGFloat = isDragging ? 11 : 8
                        let haloRadius: CGFloat = thumbRadius + (isDragging ? 8 : 4)
                        let haloAlpha: Double = isDragging ? 0.24 : 0.14
                        let haloRect = CGRect(
                            x: cThumbX - haloRadius,
                            y: cy - haloRadius,
                            width: haloRadius * 2,
                            height: haloRadius * 2
                        )
                        context.fill(Path(ellipseIn: haloRect), with: .color(theme.accent.opacity(haloAlpha)))

                        let thumbRect = CGRect(
                            x: cThumbX - thumbRadius,
                            y: cy - thumbRadius,
                            width: thumbRadius * 2,
                            height: thumbRadius * 2
                        )
                        context.fill(Path(ellipseIn: thumbRect), with: .color(theme.accent))

                        let innerR: CGFloat = 3
                        let innerRect = CGRect(
                            x: cThumbX - innerR,
                            y: cy - innerR,
                            width: innerR * 2,
                            height: innerR * 2
                        )
                        context.fill(Path(ellipseIn: innerRect), with: .color(theme.onAccent))
                    }
                    .frame(height: 48)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .local)
                            .onChanged { value in
                                handleDragChanged(value, startX: startX, endX: endX)
                            }
                            .onEnded { value in
                                handleDragEnded(value, startX: startX, endX: endX)
                            }
                    )

                    if isDragging {
                        let bubbleHalfWidth: CGFloat = 34
                        let clampedBubbleX = min(
                            max(thumbX, bubbleHalfWidth),
                            max(bubbleHalfWidth, width - bubbleHalfWidth)
                        )
                        Text(weekTitle(snappedWeek))
                            .font(GokeTypography.labelMedium.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(theme.onAccent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(theme.accent))
                            .position(x: clampedBubbleX, y: -12)
                            .transition(simplifyMotion ? .opacity : .scale(scale: 0.78).combined(with: .opacity))
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(height: 48)

            HStack {
                Text("1")
                Spacer()
                Text("\(safeTotal)")
            }
            .font(GokeTypography.caption)
            .monospacedDigit()
            .foregroundStyle(theme.muted)
            .padding(.horizontal, GokeSpacing.xs)
        }
        .onAppear {
            visualWeek = Double(clampedSelected)
            snappedWeek = clampedSelected
        }
        .onChange(of: selectedWeek) { _, newValue in
            guard !isDragging else { return }
            let clamped = min(max(newValue, 1), safeTotal)
            snappedWeek = clamped
            withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                visualWeek = Double(clamped)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("切换周次")
        .accessibilityValue(
            displayWeek == clampedCurrent
                ? "\(weekTitle(displayWeek))，本周"
                : weekTitle(displayWeek)
        )
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                if clampedSelected < safeTotal {
                    onSelect(clampedSelected + 1)
                }
            case .decrement:
                if clampedSelected > 1 {
                    onSelect(clampedSelected - 1)
                }
            @unknown default:
                break
            }
        }
    }

    private func handleDragChanged(_ value: DragGesture.Value, startX: Double, endX: Double) {
        if gestureCancelled { return }
        if dragStartX == nil {
            dragStartX = value.startLocation.x
        }
        let dx = abs(value.translation.width)
        let dy = abs(value.translation.height)
        if !isDragging {
            if dy > 12 && dy > dx {
                gestureCancelled = true
                return
            }
            guard dx >= 6 && dx >= dy else { return }
            isDragging = true
            GokeHaptics.prepareDragSession()
            snappedWeek = clampedSelected
        }

        let x = Double(value.location.x)
        let rawWeek = WeekTrackMath.xToWeekFloat(
            x: x,
            trackStartX: startX,
            trackEndX: endX,
            minWeek: 1,
            maxWeek: safeTotal
        )
        let detented = WeekTrackMath.applyMagneticDetent(
            rawWeek: rawWeek,
            minWeek: 1,
            maxWeek: safeTotal,
            strength: 0.28
        )
        let nextWeek = min(max(Int(rawWeek.rounded()), 1), safeTotal)
        let overshoot = WeekTrackMath.rubberBandOffset(
            x: x,
            minX: startX,
            maxX: endX,
            maxOvershoot: Double(maxOvershoot)
        )

        visualWeek = detented
        edgeOvershoot = CGFloat(overshoot)
        if nextWeek != snappedWeek {
            snappedWeek = nextWeek
            GokeHaptics.wheelTick()
            onSelect(nextWeek)
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value, startX: Double, endX: Double) {
        let wasDragging = isDragging
        let wasCancelled = gestureCancelled
        let finalWeek = snappedWeek

        dragStartX = nil
        gestureCancelled = false

        if wasDragging {
            withAnimation(GokeMotion.interactiveDrag(reduceMotion: simplifyMotion)) {
                isDragging = false
                visualWeek = Double(finalWeek)
                edgeOvershoot = 0
            }
            if finalWeek != clampedSelected {
                onSelect(finalWeek)
            }
        } else if !wasCancelled {
            // Plain tap: jump directly with ZERO haptics
            let tappedWeek = WeekTrackMath.xToWeek(
                x: Double(value.location.x),
                trackStartX: startX,
                trackEndX: endX,
                minWeek: 1,
                maxWeek: safeTotal
            )
            snappedWeek = tappedWeek
            withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                visualWeek = Double(tappedWeek)
            }
            onSelect(tappedWeek)
        }
    }
}

// MARK: - Interactive Multi-Segment Week Range Track

/// Interactive multi-segment week-range timeline mirroring Android `WeekRangeTrack`.
/// - Tap any week tick to toggle it on or off (zero haptics).
/// - Drag horizontally from empty space or a single point to paint a contiguous range.
/// - Drag horizontally from inside a multi-week segment to erase a range.
/// - Drag a multi-week segment's start or end handle to resize or merge with neighbors.
/// - Haptics fire only when dragging snaps across a week tick.
struct WeekRangeTrack: View {
    let selectedWeeks: Set<Int>
    let totalWeeks: Int
    var currentWeek: Int?
    let onChange: (Set<Int>) -> Void

    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isDragging = false
    @State private var gestureCancelled = false
    @State private var dragBaseWeeks: Set<Int> = []
    @State private var dragStartWeek: Int = 1
    @State private var dragAdding: Bool = true
    @State private var dragEndpoint: WeekSegmentHandle?
    @State private var activeHoveredWeek: Int = 1
    @State private var activeDragWeekFloat: Double = 1

    private let trackInset: CGFloat = 14
    private let handleHitRadius: Double = 22

    private var safeTotal: Int { max(1, totalWeeks) }

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    var body: some View {
        let segments = WeekTrackMath.weeksToSegments(selectedWeeks)
        VStack(alignment: .leading, spacing: GokeSpacing.xs) {
            GeometryReader { proxy in
                let width = max(1, proxy.size.width)
                let startX = Double(trackInset)
                let endX = max(startX, Double(width - trackInset))
                let bubbleX = CGFloat(
                    WeekTrackMath.weekToXFloat(
                        week: activeDragWeekFloat,
                        trackStartX: startX,
                        trackEndX: endX,
                        minWeek: 1,
                        maxWeek: Double(safeTotal)
                    )
                )

                ZStack(alignment: .topLeading) {
                    Canvas { context, size in
                        let cy = size.height * 0.5
                        let cStartX = Double(trackInset)
                        let cEndX = max(cStartX, Double(size.width - trackInset))

                        // Base track
                        var basePath = Path()
                        basePath.move(to: CGPoint(x: cStartX, y: cy))
                        basePath.addLine(to: CGPoint(x: cEndX, y: cy))
                        context.stroke(
                            basePath,
                            with: .color(theme.surfaceHighest),
                            style: StrokeStyle(lineWidth: 4, lineCap: .round)
                        )

                        // Tick dots
                        for w in 1...safeTotal {
                            let x = WeekTrackMath.weekToX(
                                week: w,
                                trackStartX: cStartX,
                                trackEndX: cEndX,
                                minWeek: 1,
                                maxWeek: safeTotal
                            )
                            let r: Double = 2
                            let rect = CGRect(x: x - r, y: cy - r, width: r * 2, height: r * 2)
                            context.fill(Path(ellipseIn: rect), with: .color(theme.muted.opacity(0.32)))
                        }

                        // Subtle current-week ring if provided and not selected
                        if let currentWeek,
                            (1...safeTotal).contains(currentWeek),
                            !selectedWeeks.contains(currentWeek)
                        {
                            let cx = WeekTrackMath.weekToX(
                                week: currentWeek,
                                trackStartX: cStartX,
                                trackEndX: cEndX,
                                minWeek: 1,
                                maxWeek: safeTotal
                            )
                            let r: Double = 4.5
                            let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                            context.stroke(
                                Path(ellipseIn: rect),
                                with: .color(theme.accent.opacity(0.45)),
                                lineWidth: 1.5
                            )
                        }

                        // Selected segments & points
                        for seg in segments {
                            let clampedLo = min(max(seg.lowerBound, 1), safeTotal)
                            let clampedHi = min(max(seg.upperBound, 1), safeTotal)
                            let x1 = WeekTrackMath.weekToX(
                                week: clampedLo,
                                trackStartX: cStartX,
                                trackEndX: cEndX,
                                minWeek: 1,
                                maxWeek: safeTotal
                            )
                            let x2 = WeekTrackMath.weekToX(
                                week: clampedHi,
                                trackStartX: cStartX,
                                trackEndX: cEndX,
                                minWeek: 1,
                                maxWeek: safeTotal
                            )

                            if clampedLo == clampedHi {
                                // Single-week point
                                let r: Double = 6
                                let rect = CGRect(x: x1 - r, y: cy - r, width: r * 2, height: r * 2)
                                context.fill(Path(ellipseIn: rect), with: .color(theme.accent))
                                let ir: Double = 2.2
                                let innerRect = CGRect(x: x1 - ir, y: cy - ir, width: ir * 2, height: ir * 2)
                                context.fill(Path(ellipseIn: innerRect), with: .color(theme.onAccent))
                            } else {
                                // Multi-week segment bar
                                var segPath = Path()
                                segPath.move(to: CGPoint(x: x1, y: cy))
                                segPath.addLine(to: CGPoint(x: x2, y: cy))
                                context.stroke(
                                    segPath,
                                    with: .color(theme.accent),
                                    style: StrokeStyle(lineWidth: 6, lineCap: .round)
                                )

                                // Start and end handles
                                for (hx, isStartHandle) in [(x1, true), (x2, false)] {
                                    let isGrabbed =
                                        isDragging
                                        && dragEndpoint != nil
                                        && dragEndpoint?.isStart == isStartHandle
                                        && ((isStartHandle && clampedLo == activeHoveredWeek)
                                            || (!isStartHandle && clampedHi == activeHoveredWeek))
                                    if isGrabbed {
                                        let haloR: Double = 14
                                        let haloRect = CGRect(
                                            x: hx - haloR,
                                            y: cy - haloR,
                                            width: haloR * 2,
                                            height: haloR * 2
                                        )
                                        context.fill(
                                            Path(ellipseIn: haloRect),
                                            with: .color(theme.accent.opacity(0.22))
                                        )
                                    }
                                    let r: Double = isGrabbed ? 8.5 : 7
                                    let rect = CGRect(x: hx - r, y: cy - r, width: r * 2, height: r * 2)
                                    context.fill(Path(ellipseIn: rect), with: .color(theme.accent))
                                    let ir: Double = 2.5
                                    let innerRect = CGRect(x: hx - ir, y: cy - ir, width: ir * 2, height: ir * 2)
                                    context.fill(Path(ellipseIn: innerRect), with: .color(theme.onAccent))
                                }
                            }
                        }

                        // Active drag cursor halo when painting/erasing
                        if isDragging && dragEndpoint == nil {
                            let cx = WeekTrackMath.weekToXFloat(
                                week: activeDragWeekFloat,
                                trackStartX: cStartX,
                                trackEndX: cEndX,
                                minWeek: 1,
                                maxWeek: Double(safeTotal)
                            )
                            let haloR: Double = 13
                            let haloRect = CGRect(
                                x: cx - haloR,
                                y: cy - haloR,
                                width: haloR * 2,
                                height: haloR * 2
                            )
                            context.fill(
                                Path(ellipseIn: haloRect),
                                with: .color((dragAdding ? theme.accent : theme.error).opacity(0.2))
                            )
                        }
                    }
                    .frame(height: 52)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .local)
                            .onChanged { value in
                                handleDragChanged(value, segments: segments, startX: startX, endX: endX)
                            }
                            .onEnded { value in
                                handleDragEnded(value, startX: startX, endX: endX)
                            }
                    )

                    if isDragging {
                        let bubbleHalfWidth: CGFloat = 34
                        let clampedBubbleX = min(
                            max(bubbleX, bubbleHalfWidth),
                            max(bubbleHalfWidth, width - bubbleHalfWidth)
                        )
                        Text("第 \(activeHoveredWeek) 周")
                            .font(GokeTypography.labelMedium.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(theme.onAccent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(dragAdding || dragEndpoint != nil ? theme.accent : theme.error))
                            .position(x: clampedBubbleX, y: -10)
                            .transition(simplifyMotion ? .opacity : .scale(scale: 0.78).combined(with: .opacity))
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(height: 52)

            HStack {
                Text("1")
                Spacer()
                Text("\(safeTotal)")
            }
            .font(GokeTypography.caption)
            .monospacedDigit()
            .foregroundStyle(theme.muted)
            .padding(.horizontal, GokeSpacing.xs)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("上课周次时间轴")
        .accessibilityValue(
            selectedWeeks.isEmpty
                ? "未选择周次"
                : "第 \(WeekSets.format(selectedWeeks)) 周，共 \(selectedWeeks.count) 周"
        )
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                if let maxW = selectedWeeks.max(), maxW < safeTotal {
                    onChange(selectedWeeks.union([maxW + 1]))
                } else if selectedWeeks.isEmpty {
                    onChange([1])
                }
            case .decrement:
                if let maxW = selectedWeeks.max() {
                    var next = selectedWeeks
                    next.remove(maxW)
                    onChange(next)
                }
            @unknown default:
                break
            }
        }
    }

    private func handleDragChanged(
        _ value: DragGesture.Value,
        segments: [ClosedRange<Int>],
        startX: Double,
        endX: Double
    ) {
        if gestureCancelled { return }
        let dx = abs(value.translation.width)
        let dy = abs(value.translation.height)
        if !isDragging {
            if dy > 12 && dy > dx {
                gestureCancelled = true
                return
            }
            guard dx >= 6 && dx >= dy else { return }

            let downX = Double(value.startLocation.x)
            let startW = WeekTrackMath.xToWeek(
                x: downX,
                trackStartX: startX,
                trackEndX: endX,
                minWeek: 1,
                maxWeek: safeTotal
            )
            let hit = WeekTrackMath.hitTestEndpoint(
                x: downX,
                segments: segments,
                trackStartX: startX,
                trackEndX: endX,
                minWeek: 1,
                maxWeek: safeTotal,
                hitRadius: handleHitRadius
            )
            let adding: Bool
            if hit != nil {
                adding = true
            } else {
                let containing = segments.first { $0.contains(startW) }
                adding = containing == nil || containing?.lowerBound == containing?.upperBound
            }

            isDragging = true
            dragBaseWeeks = selectedWeeks
            dragStartWeek = startW
            dragEndpoint = hit
            dragAdding = adding
            activeHoveredWeek = startW
            activeDragWeekFloat = Double(startW)
            GokeHaptics.prepareDragSession()
        }

        let x = Double(value.location.x)
        let rawWeek = WeekTrackMath.xToWeekFloat(
            x: x,
            trackStartX: startX,
            trackEndX: endX,
            minWeek: 1,
            maxWeek: safeTotal
        )
        let detented = WeekTrackMath.applyMagneticDetent(
            rawWeek: rawWeek,
            minWeek: 1,
            maxWeek: safeTotal,
            strength: 0.35
        )
        let curWeek = min(max(Int(rawWeek.rounded()), 1), safeTotal)
        activeDragWeekFloat = detented

        if curWeek != activeHoveredWeek {
            activeHoveredWeek = curWeek
            GokeHaptics.wheelTick()
            applyDraggedWeeks(targetWeek: curWeek)
        } else if dragBaseWeeks == selectedWeeks {
            applyDraggedWeeks(targetWeek: curWeek)
        }
    }

    private func applyDraggedWeeks(targetWeek: Int) {
        let next: Set<Int>
        if let endpoint = dragEndpoint {
            next = WeekTrackMath.adjustSegmentEndpoint(
                weeks: dragBaseWeeks,
                segment: endpoint.segment,
                draggingStart: endpoint.isStart,
                targetWeek: targetWeek
            )
        } else {
            next = WeekTrackMath.applyDragRange(
                baseWeeks: dragBaseWeeks,
                startWeek: dragStartWeek,
                endWeek: targetWeek,
                adding: dragAdding
            )
        }
        if next != selectedWeeks {
            onChange(next)
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value, startX: Double, endX: Double) {
        let wasDragging = isDragging
        let wasCancelled = gestureCancelled

        isDragging = false
        gestureCancelled = false
        dragEndpoint = nil

        if !wasDragging && !wasCancelled {
            // Plain tap: toggle single week with ZERO haptics
            let tappedWeek = WeekTrackMath.xToWeek(
                x: Double(value.location.x),
                trackStartX: startX,
                trackEndX: endX,
                minWeek: 1,
                maxWeek: safeTotal
            )
            onChange(WeekTrackMath.toggleWeekPoint(selectedWeeks, week: tappedWeek))
        }
    }
}
