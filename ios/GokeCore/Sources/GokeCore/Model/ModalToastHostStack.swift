import Foundation

/// Ordered stack of active modal toast host tokens (`UUID`).
///
/// Tracks which modal sheet or full-screen cover is currently topmost so only one modal renders
/// `ActionDispatcher.toast` at a time, while exact-UUID removal safely handles out-of-order
/// SwiftUI `onAppear` / `onDisappear` callbacks during sheet handoffs.
public struct ModalToastHostStack: Sendable, Equatable {
    public private(set) var tokens: [UUID] = []

    public init() {}

    /// Whether at least one modal toast host is currently active.
    public var hasActiveHost: Bool {
        !tokens.isEmpty
    }

    /// The token of the currently active topmost modal toast host, if any.
    public var topHostId: UUID? {
        tokens.last
    }

    /// Returns whether `id` is currently registered in the stack.
    public func contains(_ id: UUID) -> Bool {
        tokens.contains(id)
    }

    /// Returns whether `id` is the topmost active modal toast host.
    public func isTop(_ id: UUID) -> Bool {
        tokens.last == id
    }

    /// Registers `id` as the topmost modal toast host, promoting it if already present.
    public mutating func register(_ id: UUID) {
        if tokens.last == id {
            return
        }
        tokens.removeAll { $0 == id }
        tokens.append(id)
    }

    /// Removes `id` by exact UUID match so overlapping sheet handoffs never pop the wrong host.
    public mutating func unregister(_ id: UUID) {
        tokens.removeAll { $0 == id }
    }
}
