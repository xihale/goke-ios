import Foundation
import Testing
@testable import GokeCore

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

private final class LocalHTTPTestServer: @unchecked Sendable {
    private let listenFD: Int32
    let port: UInt16
    private let lock = NSLock()
    private var stopped = false
    private var targetHitCount = 0
    private var serverThread: Thread?

    init() throws {
        #if canImport(Glibc)
            let sockType = Int32(SOCK_STREAM.rawValue)
        #else
            let sockType = SOCK_STREAM
        #endif
        let fd = socket(AF_INET, sockType, 0)
        guard fd >= 0 else {
            throw NSError(domain: "LocalHTTPTestServer", code: Int(errno))
        }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            close(fd)
            throw NSError(domain: "LocalHTTPTestServer", code: Int(errno))
        }

        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                getsockname(fd, sockPtr, &addrLen)
            }
        }
        guard listen(fd, 16) == 0 else {
            close(fd)
            throw NSError(domain: "LocalHTTPTestServer", code: Int(errno))
        }

        self.listenFD = fd
        self.port = UInt16(bigEndian: boundAddr.sin_port)

        let thread = Thread { [weak self] in
            self?.acceptLoop()
        }
        self.serverThread = thread
        thread.start()
    }

    var baseURL: String { "http://127.0.0.1:\(port)" }

    var recordedTargetHits: Int {
        lock.lock()
        defer { lock.unlock() }
        return targetHitCount
    }

    func stop() {
        lock.lock()
        let alreadyStopped = stopped
        stopped = true
        lock.unlock()
        if !alreadyStopped {
            shutdown(listenFD, Int32(SHUT_RDWR))
            close(listenFD)
        }
    }

    deinit {
        stop()
    }

    private func isStopped() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    private func acceptLoop() {
        while !isStopped() {
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    accept(listenFD, sockPtr, &clientLen)
                }
            }
            if clientFD < 0 {
                if isStopped() { break }
                continue
            }
            handleClient(clientFD)
            close(clientFD)
        }
    }

    private func handleClient(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let n = recv(fd, &buffer, buffer.count, 0)
        guard n > 0 else { return }
        let requestText = String(decoding: buffer[0..<n], as: UTF8.self)
        let firstLine = requestText.split(separator: "\r\n", maxSplits: 1).first ?? ""
        let parts = firstLine.split(separator: " ")
        let path = parts.count >= 2 ? String(parts[1]) : "/"

        switch path {
        case "/redirect":
            let response =
                "HTTP/1.1 307 Temporary Redirect\r\n"
                + "Location: \(baseURL)/target\r\n"
                + "Content-Length: 0\r\n"
                + "Connection: close\r\n\r\n"
            sendAll(fd, Data(response.utf8))

        case "/target":
            lock.lock()
            targetHitCount += 1
            lock.unlock()
            let body = "secret-target"
            let response =
                "HTTP/1.1 200 OK\r\n"
                + "Content-Length: \(body.utf8.count)\r\n"
                + "Connection: close\r\n\r\n"
                + body
            sendAll(fd, Data(response.utf8))

        case "/ok":
            let body = "hello-webdav"
            let response =
                "HTTP/1.1 200 OK\r\n"
                + "Content-Length: \(body.utf8.count)\r\n"
                + "Connection: close\r\n\r\n"
                + body
            sendAll(fd, Data(response.utf8))

        case "/oversized-length":
            let totalSize = 65_536
            let header =
                "HTTP/1.1 200 OK\r\n"
                + "Content-Length: \(totalSize)\r\n"
                + "Connection: close\r\n\r\n"
            if sendAll(fd, Data(header.utf8)) {
                let chunk = Data(repeating: 0x41, count: 8192)
                for _ in 0..<(totalSize / chunk.count) {
                    guard sendAll(fd, chunk) else { break }
                }
            }

        case "/oversized-chunked":
            let header =
                "HTTP/1.1 200 OK\r\n"
                + "Transfer-Encoding: chunked\r\n"
                + "Connection: close\r\n\r\n"
            if sendAll(fd, Data(header.utf8)) {
                let chunkPayload = Data(repeating: 0x42, count: 4096)
                let chunkPrefix = Data("\(String(chunkPayload.count, radix: 16))\r\n".utf8)
                let crlf = Data("\r\n".utf8)
                for _ in 0..<32 {
                    guard sendAll(fd, chunkPrefix), sendAll(fd, chunkPayload), sendAll(fd, crlf) else {
                        break
                    }
                }
                _ = sendAll(fd, Data("0\r\n\r\n".utf8))
            }

        case "/oversized-error":
            let header =
                "HTTP/1.1 500 Internal Server Error\r\n"
                + "Transfer-Encoding: chunked\r\n"
                + "Connection: close\r\n\r\n"
            if sendAll(fd, Data(header.utf8)) {
                let chunkPayload = Data(repeating: 0x45, count: 4096)
                let chunkPrefix = Data("\(String(chunkPayload.count, radix: 16))\r\n".utf8)
                let crlf = Data("\r\n".utf8)
                for _ in 0..<4 {
                    guard sendAll(fd, chunkPrefix), sendAll(fd, chunkPayload), sendAll(fd, crlf) else {
                        break
                    }
                }
                _ = sendAll(fd, Data("0\r\n\r\n".utf8))
            }

        default:
            let response = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            sendAll(fd, Data(response.utf8))
        }
    }

    @discardableResult
    private func sendAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return true }
            var sent = 0
            while sent < rawBuf.count {
                #if canImport(Glibc)
                    let flags = Int32(MSG_NOSIGNAL)
                #else
                    let flags: Int32 = 0
                #endif
                let written = send(fd, base.advanced(by: sent), rawBuf.count - sent, flags)
                if written <= 0 {
                    return false
                }
                sent += written
            }
            return true
        }
    }
}

@Suite("URLSessionWebDavTransport")
struct URLSessionWebDavTransportTests {
    @Test("execute returns 307 without following Location redirect")
    func blocksRedirectsAndReturns307() async throws {
        let server = try LocalHTTPTestServer()
        defer { server.stop() }

        let transport = URLSessionWebDavTransport(timeoutSeconds: 10, maxResponseBytes: 4096)
        let response = try await transport.execute(
            WebDavHttpRequest(method: "GET", url: "\(server.baseURL)/redirect")
        )
        #expect(response.statusCode == 307)
        #expect(response.header("Location") == "\(server.baseURL)/target")
        #expect(server.recordedTargetHits == 0)
    }

    @Test("execute rejects oversized Content-Length response")
    func rejectsOversizedContentLength() async throws {
        let server = try LocalHTTPTestServer()
        defer { server.stop() }

        let transport = URLSessionWebDavTransport(timeoutSeconds: 10, maxResponseBytes: 4096)
        do {
            _ = try await transport.execute(
                WebDavHttpRequest(method: "GET", url: "\(server.baseURL)/oversized-length")
            )
            Issue.record("Expected oversized Content-Length response to throw WebDavError.networkError")
        } catch let err as WebDavError {
            if case .networkError = err {
                // Expected
            } else {
                Issue.record("Expected WebDavError.networkError, got \(err)")
            }
        }
    }

    @Test("execute rejects oversized chunked response without buffering full body")
    func rejectsOversizedChunkedResponse() async throws {
        let server = try LocalHTTPTestServer()
        defer { server.stop() }

        let transport = URLSessionWebDavTransport(timeoutSeconds: 10, maxResponseBytes: 4096)
        do {
            _ = try await transport.execute(
                WebDavHttpRequest(method: "GET", url: "\(server.baseURL)/oversized-chunked")
            )
            Issue.record("Expected oversized chunked response to throw WebDavError.networkError")
        } catch let err as WebDavError {
            if case .networkError = err {
                // Expected
            } else {
                Issue.record("Expected WebDavError.networkError, got \(err)")
            }
        }
    }

    @Test("execute rejects oversized error response body")
    func rejectsOversizedErrorResponse() async throws {
        let server = try LocalHTTPTestServer()
        defer { server.stop() }

        let transport = URLSessionWebDavTransport(timeoutSeconds: 10, maxResponseBytes: 2048)
        do {
            _ = try await transport.execute(
                WebDavHttpRequest(method: "GET", url: "\(server.baseURL)/oversized-error")
            )
            Issue.record("Expected oversized error response to throw WebDavError.networkError")
        } catch let err as WebDavError {
            if case .networkError = err {
                // Expected
            } else {
                Issue.record("Expected WebDavError.networkError, got \(err)")
            }
        }
    }

    @Test("execute succeeds for responses within maxResponseBytes")
    func allowsResponseWithinCap() async throws {
        let server = try LocalHTTPTestServer()
        defer { server.stop() }

        let transport = URLSessionWebDavTransport(timeoutSeconds: 10, maxResponseBytes: 4096)
        let response = try await transport.execute(
            WebDavHttpRequest(method: "GET", url: "\(server.baseURL)/ok")
        )
        #expect(response.statusCode == 200)
        #expect(String(decoding: response.body, as: UTF8.self) == "hello-webdav")
    }

    @Test("deinit invalidates session and releases delegate without retain cycles")
    func deinitReleasesDelegate() async throws {
        weak var weakTransport: URLSessionWebDavTransport?
        weak var weakDelegate: AnyObject?

        do {
            let transport = URLSessionWebDavTransport()
            weakTransport = transport
            weakDelegate = transport.debugDelegate
        }

        #expect(weakTransport == nil)
        let deadline = Date().addingTimeInterval(2.0)
        while weakDelegate != nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(weakDelegate == nil)
    }
}
