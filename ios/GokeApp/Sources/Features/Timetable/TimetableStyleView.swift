import Foundation
import GokeCore
import GokeCoreModel
import GokeShared
import PhotosUI
import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

/// Full-featured iOS Timetable Style Studio (`GokeRoute.timetableStyle`):
/// - Live non-interactive weekly grid preview at the top
/// - 4-tab docked control panel at the bottom (背景 / 卡片 / 排版 / 显示)
/// - `PhotosPicker` wallpaper import with downsampled App Group persistence (app + widget)
/// - Pinch-to-zoom & drag-to-pan wallpaper adjustment mode with one-tap transform reset
/// - Toolbar Reset action restoring default Mint paper styling and deleting stored wallpaper files
public struct TimetableStyleView: View {
    private enum StudioTab: Int, CaseIterable, Identifiable {
        case background = 0
        case card = 1
        case layout = 2
        case display = 3

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .background: "背景"
            case .card: "卡片"
            case .layout: "排版"
            case .display: "显示"
            }
        }

        var systemImage: String {
            switch self {
            case .background: "photo"
            case .card: "square.grid.2x2"
            case .layout: "arrow.up.and.down"
            case .display: "eye"
            }
        }
    }

    @Environment(AppContainer.self) private var container
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var draftStyle: TimetableCardStyle = .default
    @State private var didInitializeDraft = false
    @State private var selectedTab: StudioTab = .background
    @State private var panelExpanded = true
    @State private var adjustingWallpaper = false
    @State private var adjustDraft: TimetableCardStyle = .default
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isImportingWallpaper = false
    @State private var importErrorMessage: String?
    @State private var showResetAllConfirm = false
    @State private var showRemoveWallpaperConfirm = false

    @State private var gestureBaseScale: Double?
    @State private var gestureBaseOffset: CGSize?
    @State private var previewSize: CGSize = .zero
    #if canImport(UIKit)
        @State private var thumbnailImage: UIImage?
        @State private var thumbnailUpdatedAt: Int64 = 0
    #endif

    public init() {}

    private var activeStyle: TimetableCardStyle {
        (adjustingWallpaper ? adjustDraft : draftStyle).normalized()
    }

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    private var disableBlur: Bool {
        performance.shouldDisableGlassAndBlur || reduceTransparency
    }

    private var showResetButton: Bool {
        !draftStyle.isDefault || draftStyle.hasWallpaper
    }

    private var previewModel: StudioPreviewModel {
        StudioPreviewModel.build(
            snapshot: container.liveSnapshot,
            defaultBlockMinutes: settingsStore.settings.defaultBlockMinutes
        )
    }

    public var body: some View {
        let model = previewModel
        let style = activeStyle

        ZStack {
            theme.paper.ignoresSafeArea()

            TimetableWallpaperLayer(
                style: style,
                scrimColor: theme.paper,
                forWidget: false
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                previewArea(model: model, style: style)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if adjustingWallpaper {
                    wallpaperAdjustPanel
                } else {
                    dockedStudioPanel
                }
            }
        }
        .gokeDetailScreen(title: adjustingWallpaper ? "调整壁纸" : "课表样式")
        .toolbar {
            studioToolbar(isSample: model.isSample, week: model.week)
        }
        .onAppear {
            if !didInitializeDraft {
                draftStyle = settingsStore.settings.timetableCardStyle.normalized()
                adjustDraft = draftStyle
                didInitializeDraft = true
            }
        }
        .onChange(of: settingsStore.settings.timetableCardStyle) { _, updated in
            let normalized = updated.normalized()
            if !adjustingWallpaper && draftStyle != normalized {
                draftStyle = normalized
            }
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            importWallpaper(from: newItem)
        }
        .alert(
            "导入壁纸失败",
            isPresented: Binding(
                get: { importErrorMessage != nil },
                set: { if !$0 { importErrorMessage = nil } }
            )
        ) {
            Button("好", role: .cancel) {
                importErrorMessage = nil
            }
        } message: {
            Text(importErrorMessage ?? "")
        }
        .confirmationDialog(
            "恢复默认课表样式？",
            isPresented: $showResetAllConfirm,
            titleVisibility: .visible
        ) {
            Button("恢复默认", role: .destructive) {
                resetAllStyles()
            }
            Button("取消", role: .cancel) {}
        } message: {
            if draftStyle.hasWallpaper {
                Text("将恢复所有课表样式为默认设置，并删除当前自定义壁纸，且无法撤销。")
            } else {
                Text("将恢复所有课表样式为默认设置，且无法撤销。")
            }
        }
        .confirmationDialog(
            "移除当前壁纸？",
            isPresented: $showRemoveWallpaperConfirm,
            titleVisibility: .visible
        ) {
            Button("移除壁纸", role: .destructive) {
                removeWallpaper()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除已保存的课表背景图并恢复默认系统背景，其他样式设置将保留。")
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private func studioToolbar(isSample: Bool, week: Int) -> some ToolbarContent {
        if adjustingWallpaper {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 12) {
                    if adjustDraft.hasWallpaperTransform {
                        Button {
                            withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                                adjustDraft = adjustDraft.resetWallpaperTransform()
                            }
                        } label: {
                            Label("重置位置", systemImage: "arrow.counterclockwise")
                        }
                        .accessibilityLabel("重置壁纸位置")
                    }

                    Button("取消") {
                        withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                            adjustingWallpaper = false
                            gestureBaseScale = nil
                            gestureBaseOffset = nil
                        }
                    }

                    Button("完成") {
                        commitStyle(adjustDraft)
                        withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                            adjustingWallpaper = false
                            gestureBaseScale = nil
                            gestureBaseOffset = nil
                        }
                    }
                    .fontWeight(.semibold)
                }
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 10) {
                    Text(isSample ? "示例课表" : "第 \(week) 周")
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(theme.muted)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(theme.surfaceHigh.opacity(0.88), in: Capsule())

                    if showResetButton {
                        Button {
                            showResetAllConfirm = true
                        } label: {
                            Text("重置")
                        }
                        .disabled(isImportingWallpaper)
                        .accessibilityLabel("恢复默认课表样式")
                    }
                }
            }
        }
    }

    // MARK: - Live Preview Area

    @ViewBuilder
    private func previewArea(model: StudioPreviewModel, style: TimetableCardStyle) -> some View {
        ZStack {
            TimetableStylePreviewGrid(
                model: model,
                style: style,
                showTeacher: settingsStore.settings.showTeacher,
                scrollDisabled: adjustingWallpaper
            )
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { previewSize = proxy.size }
                        .onChange(of: proxy.size) { _, next in previewSize = next }
                }
            }

            if adjustingWallpaper {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(wallpaperTransformGesture)
                    .accessibilityLabel("双指缩放或拖动调整壁纸位置")
            }
        }
    }

    private var wallpaperTransformGesture: some Gesture {
        let drag = DragGesture(minimumDistance: 0)
            .onChanged { value in
                let baseOffset =
                    gestureBaseOffset
                    ?? CGSize(
                        width: adjustDraft.wallpaperOffsetX,
                        height: adjustDraft.wallpaperOffsetY
                    )
                if gestureBaseOffset == nil {
                    gestureBaseOffset = baseOffset
                }
                let w = max(1, Double(previewSize.width))
                let h = max(1, Double(previewSize.height))
                let nextX = baseOffset.width + Double(value.translation.width) / w
                let nextY = baseOffset.height + Double(value.translation.height) / h
                var updated = adjustDraft
                updated.wallpaperOffsetX = min(
                    max(nextX, TimetableCardStyle.minWallpaperOffset),
                    TimetableCardStyle.maxWallpaperOffset
                )
                updated.wallpaperOffsetY = min(
                    max(nextY, TimetableCardStyle.minWallpaperOffset),
                    TimetableCardStyle.maxWallpaperOffset
                )
                adjustDraft = updated
            }
            .onEnded { _ in
                gestureBaseOffset = nil
            }

        let magnify = MagnifyGesture()
            .onChanged { value in
                let baseScale = gestureBaseScale ?? adjustDraft.wallpaperScale
                if gestureBaseScale == nil {
                    gestureBaseScale = baseScale
                }
                let nextScale = min(
                    max(baseScale * Double(value.magnification), TimetableCardStyle.minWallpaperScale),
                    TimetableCardStyle.maxWallpaperScale
                )
                var updated = adjustDraft
                updated.wallpaperScale = nextScale
                adjustDraft = updated
            }
            .onEnded { _ in
                gestureBaseScale = nil
            }

        return drag.simultaneously(with: magnify)
    }

    // MARK: - Bottom Docked 4-Tab Panel

    private var dockedStudioPanel: some View {
        VStack(spacing: 0) {
            // Grabber handle to expand/collapse the bottom panel
            Button {
                withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                    panelExpanded.toggle()
                }
            } label: {
                Capsule()
                    .fill(theme.muted.opacity(0.4))
                    .frame(width: 36, height: 4)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 10)
                    .padding(.bottom, 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(panelExpanded ? "收起调节面板" : "展开调节面板")

            // 4-tab switcher
            HStack(spacing: 6) {
                ForEach(StudioTab.allCases) { tab in
                    let isSelected = selectedTab == tab
                    Button {
                        withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                            selectedTab = tab
                            if !panelExpanded {
                                panelExpanded = true
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: tab.systemImage)
                                .font(GokeTypography.caption.weight(isSelected ? .semibold : .medium))
                            Text(tab.title)
                                .font(.caption.weight(isSelected ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isSelected ? theme.onAccentDynamic : theme.muted)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 36)
                        .background {
                            if isSelected {
                                Capsule().fill(theme.accent)
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)

            if panelExpanded {
                VStack(spacing: 12) {
                    switch selectedTab {
                    case .background:
                        backgroundTabContent
                    case .card:
                        cardTabContent
                    case .layout:
                        layoutTabContent
                    case .display:
                        displayTabContent
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .transition(simplifyMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background {
            panelBackgroundShape
        }
        .overlay(alignment: .top) {
            Divider().opacity(0.45)
        }
    }

    private var panelBackgroundShape: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 24,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: 24,
            style: .continuous
        )
        return Color.clear
            .gokeGlassSurface(in: shape)
            .ignoresSafeArea(edges: .bottom)
    }

    // MARK: - Wallpaper Adjust Panel

    private var wallpaperAdjustPanel: some View {
        VStack(spacing: 12) {
            HStack {
                Text("双指缩放、单指拖动调整壁纸位置")
                    .font(.caption)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("\(Int((adjustDraft.wallpaperScale * 100).rounded()))%")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(theme.ink)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(theme.surfaceHigh, in: Capsule())
            }

            Picker(
                "缩放模式",
                selection: Binding(
                    get: { adjustDraft.wallpaperScaleMode },
                    set: { mode in
                        var updated = adjustDraft
                        updated.wallpaperScaleMode = mode
                        updated.wallpaperScale = TimetableCardStyle.defaultWallpaperScale
                        updated.wallpaperOffsetX = 0
                        updated.wallpaperOffsetY = 0
                        adjustDraft = updated
                    }
                )
            ) {
                Text("填充").tag(WallpaperScaleMode.crop)
                Text("适应").tag(WallpaperScaleMode.fit)
                Text("拉伸").tag(WallpaperScaleMode.stretch)
            }
            .pickerStyle(.segmented)

            if adjustDraft.hasWallpaperTransform {
                Button {
                    withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                        adjustDraft = adjustDraft.resetWallpaperTransform()
                    }
                } label: {
                    Label("重置位置与缩放", systemImage: "arrow.counterclockwise")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .background { panelBackgroundShape }
        .overlay(alignment: .top) {
            Divider().opacity(0.45)
        }
    }

    // MARK: - Tab 1: Background

    private var backgroundTabContent: some View {
        VStack(spacing: 12) {
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    wallpaperThumbnail

                    VStack(alignment: .leading, spacing: 2) {
                        Text("课表背景图")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(theme.ink)
                        if draftStyle.hasWallpaper {
                            Text(
                                "\(scaleModeTitle(draftStyle.wallpaperScaleMode)) · \(Int((draftStyle.wallpaperScale * 100).rounded()))%"
                            )
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(theme.muted)
                        } else {
                            Text("未设置，使用系统背景")
                                .font(.caption)
                                .foregroundStyle(theme.muted)
                        }
                    }

                    Spacer(minLength: 4)

                    if isImportingWallpaper {
                        ProgressView()
                            .controlSize(.small)
                    } else if draftStyle.hasWallpaper {
                        Button(role: .destructive) {
                            showRemoveWallpaperConfirm = true
                        } label: {
                            Image(systemName: "trash")
                                .font(.body)
                                .frame(minWidth: 36, minHeight: 36)
                        }
                        .accessibilityLabel("移除壁纸")
                    } else {
                        PhotosPicker(
                            selection: $selectedPhotoItem,
                            matching: .images
                        ) {
                            Text("选择图片")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                if draftStyle.hasWallpaper {
                    HStack(spacing: 8) {
                        Button {
                            adjustDraft = draftStyle
                            withAnimation(GokeMotion.snappy(reduceMotion: simplifyMotion)) {
                                adjustingWallpaper = true
                            }
                        } label: {
                            Label("调整位置", systemImage: "slider.horizontal.3")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        PhotosPicker(
                            selection: $selectedPhotoItem,
                            matching: .images
                        ) {
                            Text("更换图片")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
            .padding(12)
            .background(
                theme.surface.opacity(disableBlur ? 1.0 : 0.72),
                in: RoundedRectangle(cornerRadius: GokeRadius.card, style: .continuous))

            if draftStyle.hasWallpaper {
                studioSliderRow(
                    title: "背景遮罩",
                    valueText: "\(Int((draftStyle.wallpaperDim * 100).rounded()))%",
                    value: Binding(
                        get: { draftStyle.wallpaperDim },
                        set: { draftStyle.wallpaperDim = $0 }
                    ),
                    range: TimetableCardStyle.minWallpaperDim...TimetableCardStyle.maxWallpaperDim
                )
            }

            studioSliderRow(
                title: "卡片不透明度",
                valueText: "\(Int((draftStyle.cardOpacity * 100).rounded()))%",
                value: Binding(
                    get: { draftStyle.cardOpacity },
                    set: { draftStyle.cardOpacity = $0 }
                ),
                range: TimetableCardStyle.minCardOpacity...TimetableCardStyle.maxCardOpacity
            )
        }
    }

    #if canImport(UIKit)
        private var resolvedWallpaperThumbnail: UIImage? {
            guard draftStyle.hasWallpaper else { return nil }
            if let cached = TimetableWallpaperStore.cachedImage(
                updatedAt: draftStyle.wallpaperUpdatedAt,
                forWidget: true
            ) {
                return cached
            }
            return thumbnailUpdatedAt == draftStyle.wallpaperUpdatedAt ? thumbnailImage : nil
        }
    #endif

    @ViewBuilder
    private var wallpaperThumbnail: some View {
        let shape = RoundedRectangle(cornerRadius: GokeRadius.grouped, style: .continuous)
        #if canImport(UIKit)
            Group {
                if let img = resolvedWallpaperThumbnail {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 40, height: 40)
                        .clipShape(shape)
                        .overlay {
                            shape.strokeBorder(Color(.separator).opacity(0.5), lineWidth: 0.5)
                        }
                } else {
                    placeholderThumbnail(shape: shape)
                }
            }
            .task(id: draftStyle.wallpaperUpdatedAt) {
                guard draftStyle.hasWallpaper else {
                    thumbnailImage = nil
                    thumbnailUpdatedAt = 0
                    return
                }
                let targetUpdatedAt = draftStyle.wallpaperUpdatedAt
                if let cached = TimetableWallpaperStore.cachedImage(
                    updatedAt: targetUpdatedAt,
                    forWidget: true
                ) {
                    thumbnailImage = cached
                    thumbnailUpdatedAt = targetUpdatedAt
                    return
                }
                let loaded = await TimetableWallpaperStore.loadImage(
                    updatedAt: targetUpdatedAt,
                    forWidget: true
                )
                guard !Task.isCancelled else { return }
                thumbnailImage = loaded
                thumbnailUpdatedAt = loaded == nil ? 0 : targetUpdatedAt
            }
        #else
            placeholderThumbnail(shape: shape)
        #endif
    }

    private func placeholderThumbnail(shape: RoundedRectangle) -> some View {
        ZStack {
            shape.fill(theme.accentContainer)
            Image(systemName: "photo")
                .font(.body.weight(.medium))
                .foregroundStyle(theme.accent)
        }
        .frame(width: 40, height: 40)
    }

    // MARK: - Tab 2: Card

    private var cardTabContent: some View {
        VStack(spacing: 12) {
            studioSliderRow(
                title: "卡片圆角",
                valueText: "\(Int(draftStyle.cornerRadius.rounded())) pt",
                value: Binding(
                    get: { draftStyle.cornerRadius },
                    set: { draftStyle.cornerRadius = $0 }
                ),
                range: TimetableCardStyle.minCornerRadius...TimetableCardStyle.maxCornerRadius
            )

            studioSliderRow(
                title: "卡片间距",
                valueText: String(format: "%.1f pt", draftStyle.cardInset),
                value: Binding(
                    get: { draftStyle.cardInset },
                    set: { draftStyle.cardInset = $0 }
                ),
                range: TimetableCardStyle.minCardInset...TimetableCardStyle.maxCardInset
            )

            studioSliderRow(
                title: "边框宽度",
                valueText: draftStyle.borderWidth < 0.1 ? "无" : String(format: "%.1f pt", draftStyle.borderWidth),
                value: Binding(
                    get: { draftStyle.borderWidth },
                    set: { draftStyle.borderWidth = $0 }
                ),
                range: TimetableCardStyle.minBorderWidth...TimetableCardStyle.maxBorderWidth
            )
        }
    }

    // MARK: - Tab 3: Layout

    private var layoutTabContent: some View {
        VStack(spacing: 12) {
            studioSliderRow(
                title: "单节行高",
                valueText: "\(Int(draftStyle.rowHeight.rounded())) pt",
                value: Binding(
                    get: { draftStyle.rowHeight },
                    set: { draftStyle.rowHeight = $0 }
                ),
                range: TimetableCardStyle.minRowHeight...TimetableCardStyle.maxRowHeight
            )

            studioSliderRow(
                title: "字号缩放",
                valueText: "\(Int((draftStyle.fontScale * 100).rounded()))%",
                value: Binding(
                    get: { draftStyle.fontScale },
                    set: { draftStyle.fontScale = $0 }
                ),
                range: TimetableCardStyle.minFontScale...TimetableCardStyle.maxFontScale
            )
        }
    }

    // MARK: - Tab 4: Display

    private var displayTabContent: some View {
        VStack(spacing: 0) {
            studioToggleRow(
                title: "显示教室",
                isOn: Binding(
                    get: { draftStyle.showRoom },
                    set: { val in
                        draftStyle.showRoom = val
                        commitStyle(draftStyle)
                    }
                )
            )
            Divider().padding(.leading, 12)
            studioToggleRow(
                title: "显示教师",
                isOn: Binding(
                    get: { settingsStore.settings.showTeacher },
                    set: { val in
                        settingsStore.update { $0.showTeacher = val }
                        notifyWidgets()
                    }
                )
            )
            Divider().padding(.leading, 12)
            studioToggleRow(
                title: "显示网格线",
                isOn: Binding(
                    get: { draftStyle.showGridLines },
                    set: { val in
                        draftStyle.showGridLines = val
                        commitStyle(draftStyle)
                    }
                )
            )
            Divider().padding(.leading, 12)
            studioToggleRow(
                title: "显示非本周课程",
                isOn: Binding(
                    get: { draftStyle.showOtherWeekCourses },
                    set: { val in
                        draftStyle.showOtherWeekCourses = val
                        commitStyle(draftStyle)
                    }
                )
            )
        }
        .background(
            theme.surface.opacity(disableBlur ? 1.0 : 0.72),
            in: RoundedRectangle(cornerRadius: GokeRadius.card, style: .continuous))
    }

    // MARK: - Reusable Controls

    private func studioSliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>
    ) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(theme.ink)
                Spacer(minLength: 8)
                Text(valueText)
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(theme.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(theme.accentContainer.opacity(0.72), in: Capsule())
            }
            Slider(value: value, in: range) { editing in
                if !editing {
                    commitStyle(draftStyle)
                }
            }
        }
    }

    private func studioToggleRow(title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
    }

    private func scaleModeTitle(_ mode: WallpaperScaleMode) -> String {
        switch mode {
        case .crop: "填充"
        case .fit: "适应"
        case .stretch: "拉伸"
        }
    }

    // MARK: - Persistence & Wallpaper Actions

    private func commitStyle(_ next: TimetableCardStyle) {
        let normalized = next.normalized()
        draftStyle = normalized
        settingsStore.update { $0.timetableCardStyle = normalized }
        notifyWidgets()
    }

    private func notifyWidgets() {
        actions.refreshSideEffects(snapshot: container.liveSnapshot, triggerSync: false)
        WidgetReloadCoordinator.shared.reload(.weeklyTimetable, source: .settingsChanged)
    }

    private func importWallpaper(from item: PhotosPickerItem) {
        isImportingWallpaper = true
        Task {
            defer {
                isImportingWallpaper = false
                selectedPhotoItem = nil
            }
            do {
                guard let data = try await item.loadTransferable(type: Data.self), !data.isEmpty else {
                    importErrorMessage = TimetableWallpaperError.invalidImageData.localizedDescription
                    return
                }
                let updatedAt = try await TimetableWallpaperStore.saveWallpaper(from: data)
                var next = draftStyle.resetWallpaperTransform()
                next.wallpaperUpdatedAt = updatedAt
                commitStyle(next)
            } catch {
                importErrorMessage = error.localizedDescription
            }
        }
    }

    private func removeWallpaper() {
        var next = draftStyle.resetWallpaperTransform()
        next.wallpaperUpdatedAt = 0
        TimetableWallpaperStore.clearWallpaper()
        commitStyle(next)
    }

    private func resetAllStyles() {
        let hadWallpaper = draftStyle.hasWallpaper
        if hadWallpaper {
            TimetableWallpaperStore.clearWallpaper()
        }
        commitStyle(.default)
        actions.showToast(message: "已恢复默认课表样式")
    }
}

// MARK: - Live Preview Data & Non-Interactive Grid

private struct StudioPreviewModel {
    let layout: TimetableWeekLayout
    let otherWeekCourses: [Course]
    let today: LocalDate
    let week: Int
    let isSample: Bool

    static func build(snapshot: AppSnapshot, defaultBlockMinutes: Int) -> StudioPreviewModel {
        let today = LocalDate.today()
        let live = snapshot.live()
        if let sem = live.currentSemester {
            let activeCourses = live.courses.filter { $0.semesterId == sem.id && $0.deletedAt == nil }
            if !activeCourses.isEmpty {
                let cal = SemesterCalendar(semester: sem)
                let currentWeek = min(max(1, cal.currentWeek(today: today)), max(1, sem.totalWeeks))
                var chosenWeek = currentWeek
                var chosenLayout = TimetableLayout.buildWeek(
                    snapshot: live,
                    semester: sem,
                    week: currentWeek,
                    defaultBlockMinutes: defaultBlockMinutes,
                    includeTimedEvents: false
                )
                let hasSlots = chosenLayout?.columns.contains(where: { !$0.slots.isEmpty }) ?? false
                if !hasSlots {
                    let nonEmpty = TimetableLayout.nonEmptyWeeks(snapshot: live, semester: sem)
                    if let firstWeek = nonEmpty.min(),
                        let fallback = TimetableLayout.buildWeek(
                            snapshot: live,
                            semester: sem,
                            week: firstWeek,
                            defaultBlockMinutes: defaultBlockMinutes,
                            includeTimedEvents: false
                        )
                    {
                        chosenWeek = firstWeek
                        chosenLayout = fallback
                    }
                }
                if let layout = chosenLayout {
                    let slotsByDow = Dictionary(uniqueKeysWithValues: layout.columns.map { ($0.dayOfWeek, $0.slots) })
                    let otherWeek = activeCourses.filter { course in
                        guard !course.weeks.contains(chosenWeek) else { return false }
                        let daySlots = slotsByDow[course.dayOfWeek] ?? []
                        return !daySlots.contains {
                            $0.startPeriod <= course.endPeriod && $0.endPeriod >= course.startPeriod
                        }
                    }
                    return StudioPreviewModel(
                        layout: layout,
                        otherWeekCourses: otherWeek,
                        today: today,
                        week: chosenWeek,
                        isSample: false
                    )
                }
            }
        }
        return buildSample(today: today)
    }

    private static func buildSample(today: LocalDate) -> StudioPreviewModel {
        let week1Monday = today.addingDays(-(today.dayOfWeek - 1))
        let sem = Semester(
            id: "studio-sample-sem",
            name: "示例学期",
            week1Monday: week1Monday,
            totalWeeks: 16,
            periods: GdutPeriods.default,
            isCurrent: true
        )
        let allWeeks = Set(1...16)
        let otherWeeks: Set<Int> = [2, 4, 6, 8]
        let courses: [Course] = [
            Course(
                id: "s1", semesterId: sem.id, name: "高等数学", teacher: "陈教授", room: "教3-204", dayOfWeek: 1,
                startPeriod: 1, endPeriod: 2, weeks: allWeeks, colorIndex: 0),
            Course(
                id: "s2", semesterId: sem.id, name: "数据结构与算法", teacher: "林老师", room: "实2-408", dayOfWeek: 1,
                startPeriod: 5, endPeriod: 7, weeks: allWeeks, colorIndex: 1),
            Course(
                id: "s3", semesterId: sem.id, name: "大学英语", teacher: "周老师", room: "教1-305", dayOfWeek: 2,
                startPeriod: 3, endPeriod: 4, weeks: allWeeks, colorIndex: 2),
            Course(
                id: "s4", semesterId: sem.id, name: "线性代数", teacher: "吴教授", room: "教2-108", dayOfWeek: 3,
                startPeriod: 1, endPeriod: 2, weeks: allWeeks, colorIndex: 3),
            Course(
                id: "s5", semesterId: sem.id, name: "计算机组成原理", teacher: "郑老师", room: "教4-502", dayOfWeek: 4,
                startPeriod: 5, endPeriod: 6, weeks: allWeeks, colorIndex: 5),
            Course(
                id: "s6", semesterId: sem.id, name: "数字逻辑实验", teacher: "黄老师", room: "实1-201", dayOfWeek: 5,
                startPeriod: 1, endPeriod: 2, weeks: allWeeks, colorIndex: 6),
            Course(
                id: "s7", semesterId: sem.id, name: "形势与政策", teacher: "张老师", room: "教3-101", dayOfWeek: 3,
                startPeriod: 5, endPeriod: 6, weeks: otherWeeks, colorIndex: 7),
        ]
        let snap = AppSnapshot(semesters: [sem], courses: courses)
        let layout =
            TimetableLayout.buildWeek(
                snapshot: snap,
                semester: sem,
                week: 1,
                defaultBlockMinutes: 30,
                includeTimedEvents: false
            )
            ?? TimetableWeekLayout(
                semesterId: sem.id,
                week: 1,
                startDate: week1Monday,
                endDate: week1Monday.addingDays(6),
                periods: GdutPeriods.default,
                columns: []
            )
        let otherWeek = courses.filter { !$0.weeks.contains(1) }
        return StudioPreviewModel(
            layout: layout,
            otherWeekCourses: otherWeek,
            today: today,
            week: 1,
            isSample: true
        )
    }
}

private struct TimetableStylePreviewGrid: View {
    let model: StudioPreviewModel
    let style: TimetableCardStyle
    let showTeacher: Bool
    let scrollDisabled: Bool

    @Environment(\.gokeTheme) private var theme

    private let railWidth: CGFloat = 34
    private let groupGap: CGFloat = CGFloat(TimetableLayout.defaultGroupGap)
    private let weekdayLabels = ["一", "二", "三", "四", "五", "六", "日"]

    private var visibleColumns: [TimetableColumn] {
        let hasWeekend = model.layout.columns.filter { $0.dayOfWeek >= 6 }.contains { !$0.slots.isEmpty }
        return hasWeekend ? model.layout.columns : model.layout.columns.filter { $0.dayOfWeek <= 5 }
    }

    private var periodCount: Int {
        max(1, model.layout.periods.count)
    }

    private var rowHeight: CGFloat {
        CGFloat(style.rowHeight)
    }

    private var outerInset: CGFloat {
        CGFloat(style.outerInset)
    }

    private var verticalInset: CGFloat {
        CGFloat(style.verticalInset)
    }

    private var fontScale: CGFloat {
        CGFloat(style.fontScale)
    }

    private var totalGridHeight: CGFloat {
        CGFloat(
            TimetableLayout.totalGridHeight(
                periodCount: periodCount,
                rowHeight: Double(rowHeight),
                groupGap: Double(groupGap)
            )
        )
    }

    private func periodTopY(_ periodIndex: Int) -> CGFloat {
        CGFloat(
            TimetableLayout.periodTop(
                periodIndex: periodIndex,
                periodCount: periodCount,
                rowHeight: Double(rowHeight),
                groupGap: Double(groupGap)
            )
        )
    }

    private func slotVerticalBounds(startPeriod: Int, endPeriod: Int) -> (top: CGFloat, height: CGFloat) {
        let clampedStart = min(max(1, startPeriod), periodCount)
        let clampedEnd = min(max(clampedStart, endPeriod), periodCount)
        let top = periodTopY(clampedStart)
        let bottom = periodTopY(clampedEnd) + rowHeight
        return (top, max(rowHeight, bottom - top))
    }

    var body: some View {
        let cols = visibleColumns

        VStack(spacing: 0) {
            // Weekday header
            HStack(spacing: 0) {
                Color.clear.frame(width: railWidth, height: 42)
                ForEach(cols) { col in
                    let isToday = col.date == model.today
                    VStack(spacing: 2) {
                        Text(weekdayLabels[max(0, min(6, col.dayOfWeek - 1))])
                            .font(.system(size: 11, weight: isToday ? .semibold : .medium))
                            .foregroundStyle(isToday ? theme.onAccentDynamic : theme.muted)
                        Text("\(col.date.month)/\(col.date.day)")
                            .font(.system(size: 10, weight: isToday ? .semibold : .regular))
                            .monospacedDigit()
                            .foregroundStyle(isToday ? theme.onAccentDynamic : theme.muted)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background {
                        if isToday {
                            RoundedRectangle(cornerRadius: GokeRadius.grouped, style: .continuous)
                                .fill(theme.accent)
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.vertical, 2)
                }
            }
            .background(style.hasWallpaper ? theme.paper.opacity(0.68) : theme.paper)

            ScrollView(.vertical, showsIndicators: false) {
                GeometryReader { proxy in
                    let dayAreaWidth = max(140, proxy.size.width - railWidth)
                    let colWidth = dayAreaWidth / CGFloat(max(1, cols.count))

                    HStack(alignment: .top, spacing: 0) {
                        periodRail

                        ZStack(alignment: .topLeading) {
                            gridCanvas(colCount: cols.count, colWidth: colWidth)

                            if style.showOtherWeekCourses && !model.otherWeekCourses.isEmpty {
                                otherWeekLayer(columns: cols, colWidth: colWidth)
                            }

                            ForEach(Array(cols.enumerated()), id: \.element.id) { colIndex, column in
                                ForEach(column.slots) { slot in
                                    previewSlotCard(slot: slot, colIndex: colIndex, colWidth: colWidth)
                                }
                            }
                        }
                        .frame(width: dayAreaWidth, height: totalGridHeight, alignment: .topLeading)
                    }
                }
                .frame(height: totalGridHeight)
                .padding(.bottom, 16)
            }
            .scrollDisabled(scrollDisabled)
            .allowsHitTesting(!scrollDisabled)
        }
    }

    private var periodRail: some View {
        let boundaries = Set(TimetableLayout.groupBoundaries(periodCount: periodCount))
        return VStack(spacing: 0) {
            ForEach(model.layout.periods) { period in
                VStack(spacing: 1) {
                    Text("\(period.index)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.ink)
                        .monospacedDigit()
                    Text(period.start.description)
                        .font(.system(size: 9.5, weight: .regular))
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
                .padding(.top, 5)
                .frame(width: railWidth, height: rowHeight, alignment: .top)

                if boundaries.contains(period.index) {
                    Color.clear.frame(width: railWidth, height: groupGap)
                }
            }
        }
        .background(style.hasWallpaper ? theme.paper.opacity(0.38) : Color.clear)
    }

    private func gridCanvas(colCount: Int, colWidth: CGFloat) -> some View {
        Canvas { context, size in
            if style.showGridLines {
                let hColor = Color(.separator).opacity(0.45)
                let vColor = Color(.separator).opacity(0.36)
                for p in 1...periodCount {
                    let y = periodTopY(p)
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(path, with: .color(hColor), lineWidth: 0.5)
                }
                var bottom = Path()
                bottom.move(to: CGPoint(x: 0, y: size.height))
                bottom.addLine(to: CGPoint(x: size.width, y: size.height))
                context.stroke(bottom, with: .color(hColor), lineWidth: 0.5)

                if colCount > 0 {
                    for d in 0...colCount {
                        let x = CGFloat(d) * colWidth
                        var vPath = Path()
                        vPath.move(to: CGPoint(x: x, y: 0))
                        vPath.addLine(to: CGPoint(x: x, y: size.height))
                        context.stroke(vPath, with: .color(vColor), lineWidth: 0.5)
                    }
                }
            }

            let boundaries = TimetableLayout.groupBoundaries(periodCount: periodCount)
            for boundary in boundaries {
                let y = periodTopY(boundary) + rowHeight + groupGap * 0.5
                var path = Path()
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(path, with: .color(Color(.separator).opacity(0.5)), lineWidth: 0.5)
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func otherWeekLayer(columns: [TimetableColumn], colWidth: CGFloat) -> some View {
        let dayIndexByDow = Dictionary(
            uniqueKeysWithValues: columns.enumerated().map { ($0.element.dayOfWeek, $0.offset) })
        let ghostAlpha = min(max(style.cardOpacity * 0.65, 0.18), 0.72)
        ForEach(model.otherWeekCourses, id: \.id) { course in
            if let colIndex = dayIndexByDow[course.dayOfWeek] {
                let bounds = slotVerticalBounds(startPeriod: course.startPeriod, endPeriod: course.endPeriod)
                let width = max(16, colWidth - outerInset * 2)
                let height = max(16, bounds.height - verticalInset * 2)
                let corner = CGFloat(
                    style.effectiveCornerRadius(blockHeight: Double(height), blockWidth: Double(width)))
                let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text("[非本周]\(course.name)")
                        .font(.system(size: 10.5 * fontScale, weight: .medium))
                        .foregroundStyle(theme.muted.opacity(0.85))
                        .lineLimit(course.endPeriod > course.startPeriod ? 3 : 2)
                    if style.showRoom && !course.room.isEmpty {
                        Text(course.room)
                            .font(.system(size: 9.5 * fontScale, weight: .regular))
                            .foregroundStyle(theme.muted.opacity(0.75))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 4.5)
                .frame(width: width, height: height, alignment: .topLeading)
                .background(theme.surfaceHigh.opacity(ghostAlpha), in: shape)
                .overlay {
                    shape.strokeBorder(Color(.separator).opacity(0.55), lineWidth: 0.75)
                }
                .offset(x: CGFloat(colIndex) * colWidth + outerInset, y: bounds.top + verticalInset)
                .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private func previewSlotCard(slot: TimetableSlotFrame, colIndex: Int, colWidth: CGFloat) -> some View {
        if case .course(let occ) = slot.kind {
            let bounds = slotVerticalBounds(startPeriod: slot.startPeriod, endPeriod: slot.endPeriod)
            let laneWidth = colWidth / CGFloat(max(1, slot.laneCount))
            let width = max(18, laneWidth - outerInset * 2)
            let height = max(20, bounds.height - verticalInset * 2)
            let x = CGFloat(colIndex) * colWidth + CGFloat(slot.laneIndex) * laneWidth + outerInset
            let y = bounds.top + verticalInset
            let corner = CGFloat(style.effectiveCornerRadius(blockHeight: Double(height), blockWidth: Double(width)))
            let pair = theme.courseColor(index: occ.course.colorIndex)
            let span = max(1, occ.endPeriod - occ.startPeriod + 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(occ.course.name)
                    .font(.system(size: 11 * fontScale, weight: .semibold))
                    .foregroundStyle(pair.foreground)
                    .lineLimit(span >= 2 ? 3 : 2)
                    .multilineTextAlignment(.leading)
                if style.showRoom && !occ.room.isEmpty {
                    Text(occ.room)
                        .font(.system(size: 9.5 * fontScale, weight: .medium))
                        .foregroundStyle(pair.foreground.opacity(0.85))
                        .lineLimit(span >= 2 ? 2 : 1)
                }
                if showTeacher && span >= 2 && !occ.course.teacher.isEmpty {
                    Text(occ.course.teacher)
                        .font(.system(size: 9.5 * fontScale, weight: .regular))
                        .foregroundStyle(pair.foreground.opacity(0.8))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 5.5)
            .padding(.vertical, 4.5)
            .frame(width: width, height: height, alignment: .topLeading)
            .background {
                TimetableBlockChrome(
                    pair: pair,
                    phase: .upcoming,
                    cornerRadius: corner,
                    cardOpacity: style.cardOpacity,
                    borderWidth: CGFloat(style.borderWidth)
                )
            }
            .offset(x: x, y: y)
            .allowsHitTesting(false)
        }
    }
}
