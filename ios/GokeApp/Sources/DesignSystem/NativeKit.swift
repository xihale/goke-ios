import GokeShared
import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

// MARK: - NativeKit
//
// Shared Apple-HIG scaffolding for every feature screen. Prefer these over hand-rolled chrome:
// no custom bar backgrounds, no FABs, no fixed-height headers, no per-screen toast code.

/// Canvas flavour for `gokeRootScreen(background:)`.
enum GokeScreenBackground: Sendable {
    /// `systemGroupedBackground` — inset-grouped lists/forms and card screens.
    case grouped
    /// `systemBackground` — timelines and full-bleed grids.
    case plain
}

/// Disciplined SF Symbol tint roles for minimalist native iOS lists (`MeView`, settings, campus tools).
enum GokeIconTint: Sendable, Equatable {
    /// Academic features (timetable sync, grades, exams, second classroom): native iOS system accent.
    case academic
    /// Campus utilities (hot water, library, repair, work-study): calm teal.
    case campusTool
    /// Settings, data management, and about rows: neutral secondary ink.
    case neutral
    /// Urgent alerts, errors, or arrears: system red.
    case alert

    func color(in theme: GokeTheme) -> Color {
        switch self {
        case .academic: theme.accent
        case .campusTool: .teal
        case .neutral: .secondary
        case .alert: theme.error
        }
    }
}

extension GokeTheme {
    /// Foreground ink placed on top of `theme.accent` surfaces:
    /// crisp white on both Light and Dark native iOS system accent tints.
    var onAccentDynamic: Color {
        onAccent
    }
}

extension View {
    /// Native navigation bar subtitle on iOS 26+; clean no-op on iOS 17–25.
    @ViewBuilder
    func gokeNavigationSubtitle(_ subtitle: String) -> some View {
        if !subtitle.isEmpty {
            #if compiler(>=6.2)
                if #available(iOS 26.0, *) {
                    self.navigationSubtitle(subtitle)
                } else {
                    self
                }
            #else
                self
            #endif
        } else {
            self
        }
    }

    /// Standard sheet chrome: drag indicator, detents, automatic modal toast host, and system background.
    func gokeSheet(
        detents: Set<PresentationDetent> = [.large],
        dragIndicator: Visibility = .visible
    ) -> some View {
        modifier(GokeSheetModifier(detents: detents, dragIndicator: dragIndicator))
    }

    /// Root-tab scaffold: system canvas colour + iOS 26 scroll-edge effect. Never hides the navigation bar.
    func gokeRootScreen(background: GokeScreenBackground = .grouped) -> some View {
        modifier(GokeRootScreenModifier(background: background))
    }

    /// Pushed-screen scaffold: navigation title, title display mode, and hidden tab bar.
    func gokeDetailScreen(
        title: String,
        titleDisplayMode: NavigationBarItem.TitleDisplayMode = .inline
    ) -> some View {
        self
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(titleDisplayMode)
            .gokeHidesTabBar()
    }

    /// Hides the tab bar while this pushed screen is visible (single source for the modifier).
    func gokeHidesTabBar() -> some View {
        toolbar(.hidden, for: .tabBar)
    }

    /// Cancel / Save toolbar for editors. When `isDirty` or `isSaving`, swipe-to-dismiss is blocked.
    /// When `isDirty`, tapping cancel asks for confirmation before calling `onCancel`.
    func gokeEditorToolbar(
        title: String?,
        canSave: Bool,
        isDirty: Bool,
        cancelLabel: String = "取消",
        saveLabel: String = "保存",
        isSaving: Bool = false,
        discardTitle: String = "放弃未保存的更改？",
        discardActionTitle: String = "放弃更改",
        onCancel: @escaping () -> Void,
        onSave: @escaping () -> Void
    ) -> some View {
        modifier(
            GokeEditorToolbarModifier(
                title: title,
                canSave: canSave,
                isDirty: isDirty,
                cancelLabel: cancelLabel,
                saveLabel: saveLabel,
                isSaving: isSaving,
                discardTitle: discardTitle,
                discardActionTitle: discardActionTitle,
                onCancel: onCancel,
                onSave: onSave
            )
        )
    }

    /// Keyboard accessory "完成" button that resigns the first responder.
    func gokeKeyboardDoneToolbar() -> some View {
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") {
                    #if canImport(UIKit)
                        UIApplication.shared.sendAction(
                            #selector(UIResponder.resignFirstResponder),
                            to: nil,
                            from: nil,
                            for: nil
                        )
                    #endif
                }
                .fontWeight(.semibold)
            }
        }
    }

    /// Dynamic-Type-safe minimum tap target (grows, never clips).
    func gokeMinTapTarget(_ size: CGFloat = 44) -> some View {
        frame(minWidth: size, minHeight: size)
            .contentShape(Rectangle())
    }
}

// MARK: - Toolbar Components

/// Trailing "plus" toolbar item for use inside `.toolbar` blocks.
struct GokeAddToolbarItem: ToolbarContent {
    let label: String
    let accessibilityLabel: String
    let disabled: Bool
    let action: () -> Void

    init(
        label: String = "快速添加",
        accessibilityLabel: String? = nil,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.label = label
        self.accessibilityLabel = accessibilityLabel ?? label
        self.disabled = disabled
        self.action = action
    }

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(action: action) {
                Label(label, systemImage: "plus")
            }
            .disabled(disabled)
            .accessibilityLabel(accessibilityLabel)
        }
    }
}

/// Trailing "plus" toolbar menu for use inside `.toolbar` blocks.
struct GokeAddToolbarMenu<MenuContent: View>: ToolbarContent {
    let label: String
    let accessibilityLabel: String
    let disabled: Bool
    @ViewBuilder let content: () -> MenuContent

    init(
        label: String = "快速添加",
        accessibilityLabel: String? = nil,
        disabled: Bool = false,
        @ViewBuilder content: @escaping () -> MenuContent
    ) {
        self.label = label
        self.accessibilityLabel = accessibilityLabel ?? label
        self.disabled = disabled
        self.content = content
    }

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                content()
            } label: {
                Label(label, systemImage: "plus")
            }
            .disabled(disabled)
            .accessibilityLabel(accessibilityLabel)
        }
    }
}

// MARK: - Inline Filter Strip

/// Single selectable item rendered inside `GokeInlineFilterStrip`.
struct GokeInlineFilterItem<ID: Hashable>: Identifiable {
    let id: ID
    let title: String
    let systemImage: String?

    init(id: ID, title: String, systemImage: String? = nil) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
    }
}

/// Layout distribution mode for `GokeInlineFilterStrip`.
enum GokeInlineFilterDistribution: Sendable, Equatable {
    /// Horizontally scrollable intrinsic-width items with auto-centering on selection.
    case scrollable
    /// Equal-width items filling the available horizontal width without scrolling.
    case equalWidth
}

/// Borderless horizontal filter strip following `DESIGN.md` (`InlineTabStrip`).
///
/// Renders accent ink, semibold selected text, a 2pt bottom indicator, 44pt minimum touch targets,
/// and `.isSelected` accessibility traits without capsule background fills.
struct GokeInlineFilterStrip<ID: Hashable>: View {
    let items: [GokeInlineFilterItem<ID>]
    let selectedID: ID?
    let font: Font
    let distribution: GokeInlineFilterDistribution
    let onSelect: (ID) -> Void

    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var underlineNamespace

    init(
        items: [GokeInlineFilterItem<ID>],
        selectedID: ID?,
        font: Font = .subheadline,
        distribution: GokeInlineFilterDistribution = .scrollable,
        onSelect: @escaping (ID) -> Void
    ) {
        self.items = items
        self.selectedID = selectedID
        self.font = font
        self.distribution = distribution
        self.onSelect = onSelect
    }

    private var simplifyMotion: Bool {
        reduceMotion || performance.shouldSimplifyMotion
    }

    var body: some View {
        switch distribution {
        case .scrollable:
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: GokeSpacing.md) {
                        ForEach(items) { item in
                            itemButton(item, equalWidth: false)
                        }
                    }
                    .animation(GokeMotion.snappy(reduceMotion: simplifyMotion), value: selectedID)
                }
                .onChange(of: selectedID) { _, newValue in
                    guard let newValue else { return }
                    if simplifyMotion {
                        proxy.scrollTo(newValue, anchor: .center)
                    } else {
                        withAnimation(GokeMotion.snappy(reduceMotion: false)) {
                            proxy.scrollTo(newValue, anchor: .center)
                        }
                    }
                }
            }
        case .equalWidth:
            HStack(spacing: GokeSpacing.xs) {
                ForEach(items) { item in
                    itemButton(item, equalWidth: true)
                }
            }
            .animation(GokeMotion.snappy(reduceMotion: simplifyMotion), value: selectedID)
        }
    }

    private func itemButton(_ item: GokeInlineFilterItem<ID>, equalWidth: Bool) -> some View {
        let isSelected = item.id == selectedID
        return Button {
            onSelect(item.id)
        } label: {
            VStack(spacing: GokeSpacing.xs) {
                HStack(spacing: GokeSpacing.xs) {
                    if let systemImage = item.systemImage {
                        Image(systemName: systemImage)
                            .font(font.weight(isSelected ? .semibold : .regular))
                            .accessibilityHidden(true)
                    }
                    Text(item.title)
                        .font(font.weight(isSelected ? .semibold : .regular))
                        .lineLimit(1)
                        .fixedSize(horizontal: !equalWidth, vertical: false)
                }
                .foregroundStyle(isSelected ? theme.accent : theme.muted)

                indicatorView(isSelected: isSelected)
            }
            .padding(.horizontal, GokeSpacing.xs)
            .frame(maxWidth: equalWidth ? .infinity : nil)
            .gokeMinTapTarget(44)
        }
        .buttonStyle(.plain)
        .id(item.id)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func indicatorView(isSelected: Bool) -> some View {
        ZStack {
            Color.clear
                .frame(height: 2)
            if isSelected {
                if simplifyMotion {
                    Rectangle()
                        .fill(theme.accent)
                        .frame(height: 2)
                } else {
                    Rectangle()
                        .fill(theme.accent)
                        .frame(height: 2)
                        .matchedGeometryEffect(id: "underline", in: underlineNamespace)
                }
            }
        }
    }
}

// MARK: - Modifiers

private struct GokeSheetModifier: ViewModifier {
    let detents: Set<PresentationDetent>
    let dragIndicator: Visibility

    func body(content: Content) -> some View {
        content
            .gokeSheetChrome(detents: detents, dragIndicator: dragIndicator)
            .gokeToastHost(role: .modal)
    }
}

private struct GokeRootScreenModifier: ViewModifier {
    let background: GokeScreenBackground

    @Environment(\.gokeTheme) private var theme

    func body(content: Content) -> some View {
        content
            .background {
                canvas.ignoresSafeArea()
            }
            .gokeScrollEdge()
    }

    private var canvas: Color {
        switch background {
        case .grouped: theme.groupedBackground
        case .plain: theme.systemBackground
        }
    }
}

private struct GokeEditorToolbarModifier: ViewModifier {
    let title: String?
    let canSave: Bool
    let isDirty: Bool
    let cancelLabel: String
    let saveLabel: String
    let isSaving: Bool
    let discardTitle: String
    let discardActionTitle: String
    let onCancel: () -> Void
    let onSave: () -> Void

    @State private var showsDiscardDialog = false

    func body(content: Content) -> some View {
        content
            .interactiveDismissDisabled(isDirty || isSaving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(cancelLabel) {
                        if isDirty {
                            showsDiscardDialog = true
                        } else {
                            onCancel()
                        }
                    }
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: onSave) {
                        if isSaving {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text(saveLabel)
                                .fontWeight(.semibold)
                                .monospacedDigit()
                        }
                    }
                    .disabled(!canSave || isSaving)
                }
            }
            .confirmationDialog(discardTitle, isPresented: $showsDiscardDialog, titleVisibility: .visible) {
                Button(discardActionTitle, role: .destructive, action: onCancel)
                Button("继续编辑", role: .cancel) {}
            }
            .modifier(OptionalInlineTitle(title: title))
    }
}

private struct OptionalInlineTitle: ViewModifier {
    let title: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let title {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
        } else {
            content
        }
    }
}
