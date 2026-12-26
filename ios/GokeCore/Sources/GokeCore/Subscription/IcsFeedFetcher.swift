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

internal final class SafeRedirectDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let allowInsecureHttp: Bool
    let maxRedirects: Int
    let maxBytes: Int

    private let lock = NSLock()
    private var redirectCount: Int = 0
    private var redirectRejection: RedirectRejection?
    private var httpResponse: HTTPURLResponse?
    private var buffer = Data()
    private var exceededMaxBytes: Bool = false
    private var earlyOutcome: IcsFetchOutcome?
    private var continuation: CheckedContinuation<IcsFetchOutcome, Never>?
    private var completed: Bool = false
    private var activeTask: URLSessionDataTask?
    private var taskStarted: Bool = false
    private var externallyCancelled: Bool = false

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
            self.activeTask = task
            self.continuation = continuation
        }
    }

    func markTaskStarted() {
        let taskToCancel: URLSessionDataTask? = lock.withLock {
            taskStarted = true
            guard externallyCancelled, !completed else { return nil }
            return activeTask
        }
        taskToCancel?.cancel()
    }

    func cancelTask() {
        let taskToCancel: URLSessionDataTask? = lock.withLock {
            externallyCancelled = true
            guard taskStarted, !completed else { return nil }
            return activeTask
        }
        taskToCancel?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let rejection: RedirectRejection? = lock.withLock {
            redirectCount += 1
            if redirectCount > maxRedirects {
                redirectRejection = .tooManyRedirects
                return .tooManyRedirects
            }
            guard let nextURL = request.url, let nextScheme = nextURL.scheme?.lowercased() else {
                redirectRejection = .policyBlocked
                return .policyBlocked
            }
            if let prevScheme = response.url?.scheme?.lowercased(),
                prevScheme == "https",
                nextScheme == "http",
                !allowInsecureHttp
            {
                redirectRejection = .insecureHttp
                return .insecureHttp
            }
            guard nextScheme == "https" || (nextScheme == "http" && allowInsecureHttp) else {
                let reason: RedirectRejection = nextScheme == "http" ? .insecureHttp : .policyBlocked
                redirectRejection = reason
                return reason
            }
            return nil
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
            if let rejection = redirectRejection {
                earlyOutcome = Self.outcome(for: rejection, maxRedirects: maxRedirects)
                return .cancel
            }
            guard let http = response as? HTTPURLResponse else {
                earlyOutcome = .failed(message: "无法解析服务器响应")
                return .cancel
            }
            if let finalScheme = http.url?.scheme?.lowercased(),
                finalScheme == "http",
                !allowInsecureHttp
            {
                earlyOutcome = .failed(message: "链接被重定向至不安全的 http://，已拦截")
                return .cancel
            }
            let respEtag = http.value(forHTTPHeaderField: "ETag")
            let respLastModified = http.value(forHTTPHeaderField: "Last-Modified")

            if http.statusCode == 304 {
                earlyOutcome = .notModified(etag: respEtag, lastModified: respLastModified)
                return .cancel
            }
            if (300..<400).contains(http.statusCode) {
                earlyOutcome = .failed(message: "链接重定向被安全策略拦截")
                return .cancel
            }
            guard (200..<300).contains(http.statusCode) else {
                earlyOutcome = .failed(message: "服务器返回 HTTP \(http.statusCode)")
                return .cancel
            }
            if http.expectedContentLength > Int64(maxBytes) {
                exceededMaxBytes = true
                earlyOutcome = .failed(message: "订阅文件超过 5 MB 上限")
                return .cancel
            }
            self.httpResponse = http
            if http.expectedContentLength > 0 {
                let reserve = Int(min(http.expectedContentLength, Int64(maxBytes)))
                buffer.reserveCapacity(reserve)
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
            if exceededMaxBytes || earlyOutcome != nil {
                return false
            }
            if buffer.count + data.count > maxBytes {
                exceededMaxBytes = true
                buffer.removeAll(keepingCapacity: false)
                return true
            }
            buffer.append(data)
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
            guard !completed else { return nil }
            completed = true
            let cont = continuation
            continuation = nil
            activeTask = nil

            let resolved: IcsFetchOutcome
            if let earlyOutcome {
                resolved = earlyOutcome
            } else if exceededMaxBytes {
                resolved = .failed(message: "订阅文件超过 5 MB 上限")
            } else if let redirectRejection {
                resolved = Self.outcome(for: redirectRejection, maxRedirects: maxRedirects)
            } else if let error {
                resolved = Self.mapError(error)
            } else if let http = httpResponse {
                let respEtag = http.value(forHTTPHeaderField: "ETag")
                let respLastModified = http.value(forHTTPHeaderField: "Last-Modified")
                if let body = String(data: buffer, encoding: .utf8)
                    ?? String(data: buffer, encoding: .isoLatin1)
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

            buffer.removeAll(keepingCapacity: false)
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
/// 304 Not Modified handling, and safe redirect protection (up to 5 hops).
public struct URLSessionIcsFeedFetcher: IcsFeedFetching {
    public static let defaultTimeoutSeconds: TimeInterval = 15
    public static let maxResponseBytes: Int = 5 * 1024 * 1024
    public static let defaultMaxRedirects: Int = 5

    public let timeoutSeconds: TimeInterval
    public let maxBytes: Int
    public let maxRedirects: Int

    private let makeConfiguration: @Sendable () -> URLSessionConfiguration

    public init(
        timeoutSeconds: TimeInterval = defaultTimeoutSeconds,
        maxBytes: Int = maxResponseBytes,
        maxRedirects: Int = defaultMaxRedirects
    ) {
        self.timeoutSeconds = timeoutSeconds
        self.maxBytes = maxBytes
        self.maxRedirects = maxRedirects
        self.makeConfiguration = { URLSessionConfiguration.ephemeral }
    }

    internal init(
        timeoutSeconds: TimeInterval = defaultTimeoutSeconds,
        maxBytes: Int = maxResponseBytes,
        maxRedirects: Int = defaultMaxRedirects,
        makeConfiguration: @escaping @Sendable () -> URLSessionConfiguration
    ) {
        self.timeoutSeconds = timeoutSeconds
        self.maxBytes = maxBytes
        self.maxRedirects = maxRedirects
        self.makeConfiguration = makeConfiguration
    }

    public func fetch(
        url: String,
        etag: String?,
        lastModified: String?,
        allowInsecureHttp: Bool
    ) async -> IcsFetchOutcome {
        guard let targetURL = URL(string: url) else {
            return .failed(message: "订阅链接格式无效")
        }
        let config = makeConfiguration()
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let delegate = SafeRedirectDelegate(
            allowInsecureHttp: allowInsecureHttp,
            maxRedirects: maxRedirects,
            maxBytes: maxBytes
        )
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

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

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let task = session.dataTask(with: request)
                delegate.attach(task: task, continuation: continuation)
                task.resume()
                delegate.markTaskStarted()
            }
        } onCancel: {
            delegate.cancelTask()
        }
    }
}
