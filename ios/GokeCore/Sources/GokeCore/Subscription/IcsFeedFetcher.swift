import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public enum IcsFetchOutcome: Sendable, Equatable {
    case updated(body: String, etag: String?, lastModified: String?)
    case notModified(etag: String?, lastModified: String?)
    case failed(message: String)
}

public protocol IcsFeedFetching: Sendable {
    func fetch(
        url: String,
        etag: String?,
        lastModified: String?,
        allowInsecureHttp: Bool
    ) async -> IcsFetchOutcome
}

internal enum RedirectRejection: Sendable, Equatable {
    case tooManyRedirects
    case insecureHttp
    case policyBlocked
}

private final class TaskCancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var cancelled = false

    func register(_ task: URLSessionDataTask) {
        let shouldCancel: Bool = lock.withLock {
            self.task = task
            return cancelled
        }
        if shouldCancel {
            task.cancel()
        }
    }

    func cancel() {
        let taskToCancel: URLSessionDataTask? = lock.withLock {
            cancelled = true
            return task
        }
        taskToCancel?.cancel()
    }
}

internal final class SafeRedirectDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct TaskState {
        var redirectCount: Int = 0
        var redirectRejection: RedirectRejection?
        var httpResponse: HTTPURLResponse?
        var buffer = Data()
        var exceededMaxBytes: Bool = false
        var earlyOutcome: IcsFetchOutcome?
        var continuation: CheckedContinuation<IcsFetchOutcome, Never>?
    }

    let allowInsecureHttp: Bool
    let maxRedirects: Int
    let maxBytes: Int

    private let lock = NSLock()
    private var tasks: [Int: TaskState] = [:]

    init(
        allowInsecureHttp: Bool,
        maxRedirects: Int = URLSessionIcsFeedFetcher.defaultMaxRedirects,
        maxBytes: Int = URLSessionIcsFeedFetcher.maxResponseBytes
    ) {
        self.allowInsecureHttp = allowInsecureHttp
        self.maxRedirects = maxRedirects
        self.maxBytes = maxBytes
    }

    func attach(
        task: URLSessionDataTask,
        continuation: CheckedContinuation<IcsFetchOutcome, Never>
    ) {
        lock.withLock {
            tasks[task.taskIdentifier] = TaskState(continuation: continuation)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let rejection: RedirectRejection? = lock.withLock {
            var state = tasks[task.taskIdentifier] ?? TaskState()
            state.redirectCount += 1
            let reason: RedirectRejection?
            if state.redirectCount > maxRedirects {
                reason = .tooManyRedirects
            } else if let nextURL = request.url, let nextScheme = nextURL.scheme?.lowercased() {
                if let prevScheme = response.url?.scheme?.lowercased(),
                    prevScheme == "https",
                    nextScheme == "http",
                    !allowInsecureHttp
                {
                    reason = .insecureHttp
                } else if nextScheme == "https" || (nextScheme == "http" && allowInsecureHttp) {
                    reason = nil
                } else {
                    reason = nextScheme == "http" ? .insecureHttp : .policyBlocked
                }
            } else {
                reason = .policyBlocked
            }
            if let reason {
                state.redirectRejection = reason
            }
            tasks[task.taskIdentifier] = state
            return reason
        }

        if rejection != nil {
            completionHandler(nil)
            task.cancel()
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let disposition: URLSession.ResponseDisposition = lock.withLock {
            var state = tasks[dataTask.taskIdentifier] ?? TaskState()
            defer { tasks[dataTask.taskIdentifier] = state }

            if let rejection = state.redirectRejection {
                state.earlyOutcome = Self.outcome(for: rejection, maxRedirects: maxRedirects)
                return .cancel
            }
            guard let http = response as? HTTPURLResponse else {
                state.earlyOutcome = .failed(message: "无法解析服务器响应")
                return .cancel
            }
            if let finalScheme = http.url?.scheme?.lowercased(),
                finalScheme == "http",
                !allowInsecureHttp
            {
                state.earlyOutcome = .failed(message: "链接被重定向至不安全的 http://，已拦截")
                return .cancel
            }
            let respEtag = http.value(forHTTPHeaderField: "ETag")
            let respLastModified = http.value(forHTTPHeaderField: "Last-Modified")

            if http.statusCode == 304 {
                state.earlyOutcome = .notModified(etag: respEtag, lastModified: respLastModified)
                return .cancel
            }
            if (300..<400).contains(http.statusCode) {
                state.earlyOutcome = .failed(message: "链接重定向被安全策略拦截")
                return .cancel
            }
            guard (200..<300).contains(http.statusCode) else {
                state.earlyOutcome = .failed(message: "服务器返回 HTTP \(http.statusCode)")
                return .cancel
            }
            if http.expectedContentLength > Int64(maxBytes) {
                state.exceededMaxBytes = true
                state.earlyOutcome = .failed(message: "订阅文件超过 5 MB 上限")
                return .cancel
            }
            state.httpResponse = http
            if http.expectedContentLength > 0 {
                let reserve = Int(min(http.expectedContentLength, Int64(maxBytes)))
                state.buffer.reserveCapacity(reserve)
            }
            return .allow
        }
        completionHandler(disposition)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        let shouldCancel: Bool = lock.withLock {
            guard var state = tasks[dataTask.taskIdentifier] else { return false }
            if state.exceededMaxBytes || state.earlyOutcome != nil {
                return false
            }
            if state.buffer.count + data.count > maxBytes {
                state.exceededMaxBytes = true
                state.buffer.removeAll(keepingCapacity: false)
                tasks[dataTask.taskIdentifier] = state
                return true
            }
            state.buffer.append(data)
            tasks[dataTask.taskIdentifier] = state
            return false
        }
        if shouldCancel {
            dataTask.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: (any Error)?
    ) {
        let result: (CheckedContinuation<IcsFetchOutcome, Never>, IcsFetchOutcome)? = lock.withLock {
            guard var state = tasks.removeValue(forKey: task.taskIdentifier) else { return nil }
            let cont = state.continuation
            state.continuation = nil

            let resolved: IcsFetchOutcome
            if let earlyOutcome = state.earlyOutcome {
                resolved = earlyOutcome
            } else if state.exceededMaxBytes {
                resolved = .failed(message: "订阅文件超过 5 MB 上限")
            } else if let redirectRejection = state.redirectRejection {
                resolved = Self.outcome(for: redirectRejection, maxRedirects: maxRedirects)
            } else if let error {
                resolved = Self.mapError(error)
            } else if let http = state.httpResponse {
                let respEtag = http.value(forHTTPHeaderField: "ETag")
                let respLastModified = http.value(forHTTPHeaderField: "Last-Modified")
                if let body = String(data: state.buffer, encoding: .utf8)
                    ?? String(data: state.buffer, encoding: .isoLatin1)
                {
                    resolved = .updated(
                        body: body,
                        etag: respEtag,
                        lastModified: respLastModified
                    )
                } else {
                    resolved = .failed(message: "无法解码 ICS 文本内容")
                }
            } else {
                resolved = .failed(message: "无法解析服务器响应")
            }

            state.buffer.removeAll(keepingCapacity: false)
            guard let cont else { return nil }
            return (cont, resolved)
        }

        if let (cont, outcome) = result {
            cont.resume(returning: outcome)
        }
    }

    private static func outcome(
        for rejection: RedirectRejection,
        maxRedirects: Int
    ) -> IcsFetchOutcome {
        switch rejection {
        case .tooManyRedirects:
            return .failed(message: "链接重定向次数过多（超过 \(maxRedirects) 次）")
        case .insecureHttp:
            return .failed(message: "链接被重定向至不安全的 http://，已拦截")
        case .policyBlocked:
            return .failed(message: "链接重定向被安全策略拦截")
        }
    }

    private static func mapError(_ error: any Error) -> IcsFetchOutcome {
        if let err = error as? URLError {
            if err.code == .timedOut {
                return .failed(message: "请求超时（超过 15 秒）")
            }
            if err.code == .notConnectedToInternet || err.code == .networkConnectionLost {
                return .failed(message: "网络不可用，已保留上次缓存")
            }
            return .failed(message: "网络请求失败，请稍后重试")
        }
        return .failed(message: "刷新失败，请稍后重试")
    }
}

/// Default `URLSession` ICS feed fetcher with 15s timeout, streaming 5 MB cap, conditional headers,
/// 304 Not Modified handling, reusable dual-session connection pooling, and safe redirect protection (up to 5 hops).
public final class URLSessionIcsFeedFetcher: IcsFeedFetching, @unchecked Sendable {
    public static let defaultTimeoutSeconds: TimeInterval = 15
    public static let maxResponseBytes: Int = 5 * 1024 * 1024
    public static let defaultMaxRedirects: Int = 5

    public let timeoutSeconds: TimeInterval
    public let maxBytes: Int
    public let maxRedirects: Int

    private let httpsOnlySession: URLSession
    private let httpAllowedSession: URLSession
    private let httpsOnlyDelegate: SafeRedirectDelegate
    private let httpAllowedDelegate: SafeRedirectDelegate
    private let lifecycleLock = NSLock()
    private var invalidated = false

    public convenience init(
        timeoutSeconds: TimeInterval = defaultTimeoutSeconds,
        maxBytes: Int = maxResponseBytes,
        maxRedirects: Int = defaultMaxRedirects
    ) {
        self.init(
            timeoutSeconds: timeoutSeconds,
            maxBytes: maxBytes,
            maxRedirects: maxRedirects,
            makeConfiguration: { URLSessionConfiguration.ephemeral }
        )
    }

    internal init(
        timeoutSeconds: TimeInterval = defaultTimeoutSeconds,
        maxBytes: Int = maxResponseBytes,
        maxRedirects: Int = defaultMaxRedirects,
        makeConfiguration: () -> URLSessionConfiguration
    ) {
        self.timeoutSeconds = timeoutSeconds
        self.maxBytes = maxBytes
        self.maxRedirects = maxRedirects

        let httpsConfig = makeConfiguration()
        httpsConfig.timeoutIntervalForRequest = timeoutSeconds
        httpsConfig.timeoutIntervalForResource = timeoutSeconds
        httpsConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        let httpsDel = SafeRedirectDelegate(
            allowInsecureHttp: false,
            maxRedirects: maxRedirects,
            maxBytes: maxBytes
        )
        self.httpsOnlyDelegate = httpsDel
        self.httpsOnlySession = URLSession(configuration: httpsConfig, delegate: httpsDel, delegateQueue: nil)

        let httpConfig = makeConfiguration()
        httpConfig.timeoutIntervalForRequest = timeoutSeconds
        httpConfig.timeoutIntervalForResource = timeoutSeconds
        httpConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        let httpDel = SafeRedirectDelegate(
            allowInsecureHttp: true,
            maxRedirects: maxRedirects,
            maxBytes: maxBytes
        )
        self.httpAllowedDelegate = httpDel
        self.httpAllowedSession = URLSession(configuration: httpConfig, delegate: httpDel, delegateQueue: nil)
    }

    deinit {
        invalidate()
    }

    /// Invalidates both internal `URLSession` instances, allowing in-flight tasks to finish
    /// while breaking session-to-delegate retention so resources are released deterministically.
    public func invalidate() {
        lifecycleLock.lock()
        let shouldInvalidate = !invalidated
        invalidated = true
        lifecycleLock.unlock()

        guard shouldInvalidate else { return }
        httpsOnlySession.finishTasksAndInvalidate()
        httpAllowedSession.finishTasksAndInvalidate()
    }

    internal var isInvalidated: Bool {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        return invalidated
    }

    internal var debugHttpsOnlySession: URLSession { httpsOnlySession }
    internal var debugHttpAllowedSession: URLSession { httpAllowedSession }
    internal var debugHttpsOnlyDelegate: AnyObject { httpsOnlyDelegate }
    internal var debugHttpAllowedDelegate: AnyObject { httpAllowedDelegate }

    public func fetch(
        url: String,
        etag: String?,
        lastModified: String?,
        allowInsecureHttp: Bool
    ) async -> IcsFetchOutcome {
        guard let targetURL = URL(string: url) else {
            return .failed(message: "订阅链接格式无效")
        }
        guard !isInvalidated else {
            return .failed(message: "网络请求失败，请稍后重试")
        }
        let session = allowInsecureHttp ? httpAllowedSession : httpsOnlySession
        let delegate = allowInsecureHttp ? httpAllowedDelegate : httpsOnlyDelegate

        var request = URLRequest(url: targetURL, timeoutInterval: timeoutSeconds)
        request.httpMethod = "GET"
        request.setValue("text/calendar, text/plain;q=0.9, */*;q=0.5", forHTTPHeaderField: "Accept")
        request.setValue("Goke-iOS/1.0", forHTTPHeaderField: "User-Agent")
        if let etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let lastModified, !lastModified.isEmpty {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }

        let cancelToken = TaskCancelToken()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let task = session.dataTask(with: request)
                delegate.attach(task: task, continuation: continuation)
                task.resume()
                cancelToken.register(task)
            }
        } onCancel: {
            cancelToken.cancel()
        }
    }
}
