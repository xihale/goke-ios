import GokeShared
import SwiftUI

/// Hosting role for `GokeToastHost`.
enum GokeToastHostRole: Sendable, Equatable {
    /// Root tab-level host controlled solely by `isActive`.
    case root
    /// Modal (sheet or full-screen cover) host coordinated via `ActionDispatcher`'s active-host stack.
    case modal
}

/// Single renderer for the global undo/feedback toast (`ActionDispatcher.toast`).
///
/// Docks a glass capsule at the bottom edge through `safeAreaInset`, so it always sits above the tab bar
/// (or the home indicator on pushed/sheet screens) and never covers scrolling content. Applied by
/// `RootTabView` (per tab) and automatically by `.gokeSheet` — **features never render toasts themselves.**
struct GokeToastHost: ViewModifier {
    /// When `false` the host renders nothing (e.g. an unselected tab, or a tab covered by a sheet that
    /// hosts its own toast).
    var isActive: Bool = true
    var role: GokeToastHostRole = .root

    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.gokePerformance) private var performance
    @State private var hostId = UUID()

    private var simplifyMotion: Bool {
        GokeMotion.simplify(reduceMotion: reduceMotion, policy: performance)
    }

    private var shouldDisplayToast: Bool {
        guard isActive else { return false }
        switch role {
        case .root:
            return true
        case .modal:
            return actions.isTopModalToastHost(hostId)
        }
    }

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                GokeGlassContainer(spacing: GokeSpacing.sm) {
                    if shouldDisplayToast, let toast = actions.toast {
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
            .onAppear {
                if role == .modal {
                    actions.registerModalToastHost(hostId)
                }
            }
            .onDisappear {
                if role == .modal {
                    actions.unregisterModalToastHost(hostId)
                }
            }
    }
}

extension View {
    /// Hosts the global undo toast at the bottom edge of this view. See `GokeToastHost`.
    func gokeToastHost(
        isActive: Bool = true,
        role: GokeToastHostRole = .root
    ) -> some View {
        modifier(GokeToastHost(isActive: isActive, role: role))
    }
}
