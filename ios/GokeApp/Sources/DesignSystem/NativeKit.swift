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

extension View {
    /// Standard sheet chrome: drag indicator, detents, system background (Liquid Glass on iOS 26), accent tint.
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
        action: @escaping () -> Void
    ) -> some View {
        toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: action) {
                    Label(label, systemImage: "plus")
                }
                .accessibilityLabel(label)
            }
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

    /// Grouped card surface (`secondarySystemGroupedBackground`, `GokeRadius.card`).
    func gokeGroupedCard(padding: CGFloat = GokeSpacing.lg) -> some View {
        modifier(GokeGroupedCardModifier(padding: padding))
    }

    /// Dynamic-Type-safe minimum tap target (grows, never clips).
    func gokeMinTapTarget(_ size: CGFloat = 44) -> some View {
        frame(minWidth: size, minHeight: size)
            .contentShape(Rectangle())
    }
}

// MARK: - Modifiers

private struct GokeSheetModifier: ViewModifier {
    let detents: Set<PresentationDetent>
    let dragIndicator: Visibility

    @Environment(\.gokeTheme) private var theme

    func body(content: Content) -> some View {
        content
            .gokeSheetChrome(detents: detents, dragIndicator: dragIndicator)
            .tint(theme.accent)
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
            .tint(theme.accent)
    }

    private var canvas: Color {
        switch background {
        case .grouped: theme.groupedBackground
        case .plain: theme.systemBackground
        }
    }
}

private struct GokeGroupedCardModifier: ViewModifier {
    let padding: CGFloat

    @Environment(\.gokeTheme) private var theme

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                theme.groupedSurface,
                in: RoundedRectangle(cornerRadius: GokeRadius.card, style: .continuous)
            )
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
