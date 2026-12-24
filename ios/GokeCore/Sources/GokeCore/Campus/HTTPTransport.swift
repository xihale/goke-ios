import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
#if canImport(Security)
    import Security
#endif

public struct HTTPHeader: Sendable, Hashable, Codable {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// Platform-independent HTTP request passed to `HTTPTransport`.
public struct HTTPRequest: Sendable, Hashable {
    public var method: String
    public var url: URL
    public var headers: [HTTPHeader]
    public var body: Data?
    public var followRedirects: Bool
    public var timeoutInterval: TimeInterval

    public init(
        method: String = "GET",
        url: URL,
        headers: [HTTPHeader] = [],
        body: Data? = nil,
        followRedirects: Bool = true,
        timeoutInterval: TimeInterval = 30
    ) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.followRedirects = followRedirects
        self.timeoutInterval = timeoutInterval
    }

    public init(
        method: String = "GET",
        url: URL,
        headerMap: [String: String],
        body: Data? = nil,
        followRedirects: Bool = true,
        timeoutInterval: TimeInterval = 30
    ) {
        self.method = method
        self.url = url
        self.headers = headerMap.sorted(by: { $0.key < $1.key }).map { HTTPHeader(name: $0.key, value: $0.value) }
        self.body = body
        self.followRedirects = followRedirects
        self.timeoutInterval = timeoutInterval
    }

    public func firstHeader(_ name: String) -> String? {
        let lower = name.lowercased()
        return headers.first(where: { $0.name.lowercased() == lower })?.value
    }
}

/// Platform-independent HTTP response returned by `HTTPTransport`.
public struct HTTPResponse: Sendable, Hashable {
    public var statusCode: Int
    public var url: URL
    public var headers: [HTTPHeader]
    public var body: Data

    public init(
        statusCode: Int,
        url: URL,
        headers: [HTTPHeader] = [],
        body: Data = Data()
    ) {
        self.statusCode = statusCode
        self.url = url
        self.headers = headers
        self.body = body
    }

    public func firstHeader(_ name: String) -> String? {
        let lower = name.lowercased()
        return headers.first(where: { $0.name.lowercased() == lower })?.value
    }

    public func allHeaders(_ name: String) -> [String] {
        let lower = name.lowercased()
        return headers.filter { $0.name.lowercased() == lower }.map(\.value)
    }

    public var bodyString: String {
        String(decoding: body, as: UTF8.self)
    }
}

/// Injectable network transport so production uses `URLSession` while tests run hermetically on Linux and Apple.
public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

#if canImport(Security)
    /// Optional handler for `URLSessionDelegate` TLS/authentication challenges on Apple platforms.
    public typealias TLSChallengeHandler =
        @Sendable (
            URLAuthenticationChallenge,
            @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) -> Void
#endif

private final class TransportSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let allowRedirects: Bool
    #if canImport(Security)
        private let tlsChallengeHandler: TLSChallengeHandler?

        init(allowRedirects: Bool, tlsChallengeHandler: TLSChallengeHandler? = nil) {
            self.allowRedirects = allowRedirects
            self.tlsChallengeHandler = tlsChallengeHandler
        }
    #else
        init(allowRedirects: Bool) {
            self.allowRedirects = allowRedirects
        }
    #endif

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(allowRedirects ? request : nil)
    }

    #if canImport(Security)
        func urlSession(
            _ session: URLSession,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            if let tlsChallengeHandler {
                tlsChallengeHandler(challenge, completionHandler)
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
        }
    #endif
}

/// Production `URLSession`-backed `HTTPTransport` compatible with both Apple platforms and Linux `FoundationNetworking`.
public final class URLSessionHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let redirectSession: URLSession
    private let noRedirectSession: URLSession
    private let redirectDelegate: TransportSessionDelegate
    private let noRedirectDelegate: TransportSessionDelegate
    private let lifecycleLock = NSLock()
    private var invalidated = false

    #if canImport(Security)
        public init(
            configuration: URLSessionConfiguration = .ephemeral,
            tlsChallengeHandler: TLSChallengeHandler? = nil
        ) {
            let redirectConfig = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
            redirectConfig.httpShouldSetCookies = false
            redirectConfig.httpCookieAcceptPolicy = .never
            let redirectDel = TransportSessionDelegate(
                allowRedirects: true,
                tlsChallengeHandler: tlsChallengeHandler
            )
            self.redirectDelegate = redirectDel
            self.redirectSession = URLSession(configuration: redirectConfig, delegate: redirectDel, delegateQueue: nil)

            let noRedirectConfig = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
            noRedirectConfig.httpShouldSetCookies = false
            noRedirectConfig.httpCookieAcceptPolicy = .never
            let noRedirectDel = TransportSessionDelegate(
                allowRedirects: false,
                tlsChallengeHandler: tlsChallengeHandler
            )
            self.noRedirectDelegate = noRedirectDel
            self.noRedirectSession = URLSession(
                configuration: noRedirectConfig, delegate: noRedirectDel, delegateQueue: nil)
        }
    #else
        public init(configuration: URLSessionConfiguration = .ephemeral) {
            let redirectConfig = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
            redirectConfig.httpShouldSetCookies = false
            redirectConfig.httpCookieAcceptPolicy = .never
            let redirectDel = TransportSessionDelegate(allowRedirects: true)
            self.redirectDelegate = redirectDel
            self.redirectSession = URLSession(configuration: redirectConfig, delegate: redirectDel, delegateQueue: nil)

            let noRedirectConfig = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
            noRedirectConfig.httpShouldSetCookies = false
            noRedirectConfig.httpCookieAcceptPolicy = .never
            let noRedirectDel = TransportSessionDelegate(allowRedirects: false)
            self.noRedirectDelegate = noRedirectDel
            self.noRedirectSession = URLSession(
                configuration: noRedirectConfig, delegate: noRedirectDel, delegateQueue: nil)
        }
    #endif

    deinit {
        invalidate()
    }

    /// Invalidates both internal `URLSession` instances, allowing in-flight tasks to finish
    /// while breaking the session-to-delegate retention so resources are released deterministically.
    public func invalidate() {
        lifecycleLock.lock()
        let shouldInvalidate = !invalidated
        invalidated = true
        lifecycleLock.unlock()

        guard shouldInvalidate else { return }
        redirectSession.finishTasksAndInvalidate()
        noRedirectSession.finishTasksAndInvalidate()
    }

    internal var isInvalidated: Bool {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        return invalidated
    }

    internal var debugRedirectSession: URLSession { redirectSession }
    internal var debugNoRedirectSession: URLSession { noRedirectSession }
    internal var debugRedirectDelegate: AnyObject { redirectDelegate }
    internal var debugNoRedirectDelegate: AnyObject { noRedirectDelegate }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.timeoutInterval = request.timeoutInterval
        urlRequest.httpBody = request.body
        for header in request.headers {
            urlRequest.addValue(header.value, forHTTPHeaderField: header.name)
        }

        let session = request.followRedirects ? redirectSession : noRedirectSession
        let fallbackURL = request.url

        final class TaskBox: @unchecked Sendable {
            private let lock = NSLock()
            private var task: URLSessionDataTask?
            private var cancelled = false

            func store(_ task: URLSessionDataTask) {
                lock.lock()
                let shouldCancel = cancelled
                self.task = task
                lock.unlock()
                if shouldCancel {
                    task.cancel()
                }
            }

            func cancel() {
                lock.lock()
                cancelled = true
                let current = task
                lock.unlock()
                current?.cancel()
            }
        }

        let box = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: urlRequest) { data, response, error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    guard let http = response as? HTTPURLResponse else {
                        continuation.resume(
                            throwing: URLError(.badServerResponse)
                        )
                        return
                    }
                    var headers: [HTTPHeader] = []
                    for (rawKey, rawVal) in http.allHeaderFields {
                        let key = String(describing: rawKey)
                        let value = String(describing: rawVal)
                        headers.append(HTTPHeader(name: key, value: value))
                    }
                    let finalURL = http.url ?? fallbackURL
                    continuation.resume(
                        returning: HTTPResponse(
                            statusCode: http.statusCode,
                            url: finalURL,
                            headers: headers,
                            body: data ?? Data()
                        )
                    )
                }
                box.store(task)
                task.resume()
            }
        } onCancel: {
            box.cancel()
        }
    }
}
