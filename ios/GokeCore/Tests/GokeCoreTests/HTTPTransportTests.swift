import Foundation
import Testing
@testable import GokeCore

@Suite("URLSessionHTTPTransport")
struct HTTPTransportTests {
    @Test("invalidate() marks transport invalidated idempotently and releases delegates after deinit")
    func invalidateAndDeinitReleaseDelegatesWithoutRetainCycles() async throws {
        weak var weakTransport: URLSessionHTTPTransport?
        weak var weakRedirectDelegate: AnyObject?
        weak var weakNoRedirectDelegate: AnyObject?

        do {
            let transport = URLSessionHTTPTransport()
            weakTransport = transport
            weakRedirectDelegate = transport.debugRedirectDelegate
            weakNoRedirectDelegate = transport.debugNoRedirectDelegate

            #expect(!transport.isInvalidated)
            transport.invalidate()
            #expect(transport.isInvalidated)
            // Idempotent second call
            transport.invalidate()
            #expect(transport.isInvalidated)
        }

        #expect(weakTransport == nil)

        // Allow URLSession invalidation callbacks to complete and drop strong delegate references.
        let deadline = Date().addingTimeInterval(2.0)
        while (weakRedirectDelegate != nil || weakNoRedirectDelegate != nil) && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(weakRedirectDelegate == nil)
        #expect(weakNoRedirectDelegate == nil)
    }

    @Test("deinit invalidates both internal sessions and releases TransportSessionDelegate automatically")
    func deinitInvalidatesBothSessionsAutomatically() async throws {
        weak var weakTransport: URLSessionHTTPTransport?
        weak var weakRedirectDelegate: AnyObject?
        weak var weakNoRedirectDelegate: AnyObject?

        do {
            let transport = URLSessionHTTPTransport()
            weakTransport = transport
            weakRedirectDelegate = transport.debugRedirectDelegate
            weakNoRedirectDelegate = transport.debugNoRedirectDelegate
            #expect(!transport.isInvalidated)
        }

        #expect(weakTransport == nil)

        let deadline = Date().addingTimeInterval(2.0)
        while (weakRedirectDelegate != nil || weakNoRedirectDelegate != nil) && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(weakRedirectDelegate == nil)
        #expect(weakNoRedirectDelegate == nil)
    }
}
