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

    /// Standard sheet chrome: drag indicator, detents, system background (Liquid Glass on iOS 26).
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

    /// Trailing "plus" toolbar button — replaces the Material FAB.
    func gokeAddToolbarItem(
        label: String = "快速添加",
        accessibilityLabel: String? = nil,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        toolbar {
            GokeAddToolbarItem(
                label: label,
                accessibilityLabel: accessibilityLabel,
                disabled: disabled,
                action: action
            )
        }
    }

    /// Cancel / Save toolbar for editors. When `isDirty`, swipe-to-dismiss is blocked and Cancel asks
    /// for confirmation before calling `onCancel`.
    func gokeEditorToolbar(
        title: String?,
        canSave: Bool,
        isDirty: Bool,
        onCancel: @escaping () -> Void,
        onSave: @escaping () -> Void
    ) -> some View {
        modifier(
            GokeEditorToolbarModifier(
                title: title,
                canSave: canSave,
                isDirty: isDirty,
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

// MARK: - Modifiers

private struct GokeSheetModifier: ViewModifier {
    let detents: Set<PresentationDetent>
    let dragIndicator: Visibility

    func body(content: Content) -> some View {
        content
            .gokeSheetChrome(detents: detents, dragIndicator: dragIndicator)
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
    let onCancel: () -> Void
    let onSave: () -> Void

    @State private var showsDiscardDialog = false

    func body(content: Content) -> some View {
        content
            .interactiveDismissDisabled(isDirty)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if isDirty {
                            showsDiscardDialog = true
                        } else {
                            onCancel()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: onSave)
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
            .confirmationDialog("放弃未保存的更改？", isPresented: $showsDiscardDialog, titleVisibility: .visible) {
                Button("放弃更改", role: .destructive, action: onCancel)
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
