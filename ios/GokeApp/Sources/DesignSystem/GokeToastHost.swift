import GokeShared
import SwiftUI

/// Single renderer for the global undo/feedback toast (`ActionDispatcher.toast`).
///
/// Docks a glass capsule at the bottom edge through `safeAreaInset`, so it always sits above the tab bar
/// (or the home indicator on pushed/sheet screens) and never covers scrolling content. Applied by
/// `RootTabView` (per tab) and by the sheet host — **features never render toasts themselves.**
struct GokeToastHost: ViewModifier {
    /// When `false` the host renders nothing (e.g. an unselected tab, or a tab covered by a sheet that
    /// hosts its own toast).
    var isActive: Bool = true

    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.gokePerformance) private var performance

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                GokeGlassContainer(spacing: GokeSpacing.sm) {
                    if isActive, let toast = actions.toast {
                        UndoToastBanner(
                            message: toast.message,
                            actionTitle: toast.canUndo ? toast.actionTitle : nil,
                            duration: 4.5,
                            onAction: toast.canUndo
                                ? {
                                    let opId = toast.opId
                                    Task { _ = await actions.undo(opId: opId) }
                                } : nil,
                            onDismiss: { actions.dismissToast() }
                        )
                        .id(toast.id)
                        .frame(maxWidth: 560)
                        .padding(.horizontal, GokeSpacing.lg)
                        .padding(.vertical, GokeSpacing.sm)
                        .transition(UndoToastBanner.transition(reduceMotion: simplifyMotion))
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .animation(GokeMotion.snappy(reduceMotion: simplifyMotion), value: actions.toast?.id)
    }
}

extension View {
    /// Hosts the global undo toast at the bottom edge of this view. See `GokeToastHost`.
    func gokeToastHost(isActive: Bool = true) -> some View {
        modifier(GokeToastHost(isActive: isActive))
    }
}
