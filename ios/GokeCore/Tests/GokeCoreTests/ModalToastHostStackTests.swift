import Foundation
import Testing
@testable import GokeCore

@Suite("ModalToastHostStack")
struct ModalToastHostStackTests {
    @Test("Starts empty with no active modal host")
    func startsEmpty() {
        let stack = ModalToastHostStack()
        let hostId = UUID()

        #expect(!stack.hasActiveHost)
        #expect(stack.topHostId == nil)
        #expect(!stack.isTop(hostId))
        #expect(!stack.contains(hostId))
    }

    @Test("Single modal host push and unregister updates active state")
    func singleHostPushAndUnregister() {
        var stack = ModalToastHostStack()
        let hostId = UUID()

        stack.register(hostId)
        #expect(stack.hasActiveHost)
        #expect(stack.topHostId == hostId)
        #expect(stack.isTop(hostId))
        #expect(stack.contains(hostId))

        stack.unregister(hostId)
        #expect(!stack.hasActiveHost)
        #expect(stack.topHostId == nil)
        #expect(!stack.isTop(hostId))
        #expect(!stack.contains(hostId))
    }

    @Test("Nested sheet push promotes child and dismissal restores parent")
    func nestedStackRestoration() {
        var stack = ModalToastHostStack()
        let parentId = UUID()
        let childId = UUID()

        stack.register(parentId)
        stack.register(childId)

        #expect(stack.hasActiveHost)
        #expect(stack.isTop(childId))
        #expect(!stack.isTop(parentId))

        stack.unregister(childId)
        #expect(stack.hasActiveHost)
        #expect(stack.isTop(parentId))
        #expect(!stack.isTop(childId))

        stack.unregister(parentId)
        #expect(!stack.hasActiveHost)
        #expect(stack.topHostId == nil)
    }

    @Test("Overlapping sheet handoff removes departing host by exact UUID without popping successor")
    func overlappingHandoffExactUUIDRemoval() {
        var stack = ModalToastHostStack()
        let quickAddId = UUID()
        let handoffEditorId = UUID()

        stack.register(quickAddId)
        // New sheet's onAppear fires before departing sheet's onDisappear
        stack.register(handoffEditorId)
        #expect(stack.isTop(handoffEditorId))

        stack.unregister(quickAddId)
        #expect(stack.hasActiveHost)
        #expect(stack.isTop(handoffEditorId))
        #expect(!stack.contains(quickAddId))
        #expect(stack.tokens == [handoffEditorId])
    }

    @Test("Re-registering an existing token promotes it to top without duplicating")
    func reRegisterPromotesWithoutDuplicates() {
        var stack = ModalToastHostStack()
        let firstId = UUID()
        let secondId = UUID()

        stack.register(firstId)
        stack.register(secondId)
        stack.register(firstId)

        #expect(stack.tokens == [secondId, firstId])
        #expect(stack.isTop(firstId))

        // Registering the already-top token again is a no-op
        stack.register(firstId)
        #expect(stack.tokens == [secondId, firstId])
    }

    @Test("Unregistering an unknown or already-removed token is a safe no-op")
    func unregisterUnknownTokenIsNoOp() {
        var stack = ModalToastHostStack()
        let activeId = UUID()
        let unknownId = UUID()

        stack.register(activeId)
        stack.unregister(unknownId)

        #expect(stack.hasActiveHost)
        #expect(stack.isTop(activeId))
        #expect(stack.tokens == [activeId])

        stack.unregister(activeId)
        stack.unregister(activeId)
        #expect(!stack.hasActiveHost)
    }
}
