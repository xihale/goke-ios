import Foundation
import GokeCore
import Observation

/// Redirect-blocking delegate ensuring reachability probes never follow CAS login redirects.
private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Live campus-portal reachability checker for `authserver.gdut.edu.cn` and `jxfw.gdut.edu.cn`.
/// - Runs only on explicit user tap or refresh;
/// - Uses ephemeral `URLSession` with cookies disabled, no credentials, no redirects, and 5-second timeout per host.
@MainActor
@Observable
public final class PortalReachabilityService {
    public static let maxTimeoutSeconds: TimeInterval = 5.0

    public private(set) var snapshot: PortalCheckSnapshot = PortalCheckSnapshot()

    @ObservationIgnored private var pendingAutoCheck: Bool = false

    public init() {}

    public func requestAutoCheckOnNextOpen() {
        pendingAutoCheck = true
    }

    public func consumePendingAutoCheck() -> Bool {
        let pending = pendingAutoCheck
        pendingAutoCheck = false
        return pending
    }

    public var latestCompactSummary: String? {
        guard snapshot.hasChecked else { return nil }
        return PortalDiagnosticsFormatter.formatCompactPortalLine(snapshot)
    }

    public func runCheck() async -> PortalCheckSnapshot {
        guard !snapshot.isChecking else { return snapshot }
        let targets = PortalHostTarget.defaultTargets
        snapshot = PortalCheckSnapshot(
            results: targets.map { PortalProbeResult(target: $0, status: .checking) },
            checkedAtMillis: snapshot.checkedAtMillis,
            isChecking: true
        )

        let probed: [PortalProbeResult] = await withTaskGroup(of: (Int, PortalProbeResult).self) { group in
            for (index, target) in targets.enumerated() {
                group.addTask {
                    let result = await Self.probeHost(target, timeoutSeconds: Self.maxTimeoutSeconds)
                    return (index, result)
                }
            }
            var ordered: [PortalProbeResult?] = Array(repeating: nil, count: targets.count)
            for await (index, result) in group {
                ordered[index] = result
            }
            return ordered.compactMap { $0 }
        }

        let completed = PortalCheckSnapshot(
            results: probed,
            checkedAtMillis: Int64(Date().timeIntervalSince1970 * 1000),
            isChecking: false
        )
        snapshot = completed
        return completed
    }

    private nonisolated static func probeHost(
        _ target: PortalHostTarget,
        timeoutSeconds: TimeInterval
    ) async -> PortalProbeResult {
        guard let url = URL(string: "https://\(target.host)/") else {
            return PortalProbeResult(target: target, status: .connectionOrTlsFailure(isTimeout: false))
        }

        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds

        let delegate = NoRedirectSessionDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: timeoutSeconds
        )
        request.httpMethod = "HEAD"
        request.httpShouldHandleCookies = false
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")

        let start = Date()
        do {
            let (_, response) = try await session.data(for: request)
            if response is HTTPURLResponse {
                let elapsedMs = max(1, Int(Date().timeIntervalSince(start) * 1000))
                return PortalProbeResult(target: target, status: .reachable(latencyMs: elapsedMs))
            }
            return PortalProbeResult(target: target, status: .connectionOrTlsFailure(isTimeout: false))
        } catch let urlError as URLError {
            let status = PortalDiagnosticsFormatter.classifyURLErrorCode(urlError.code)
            return PortalProbeResult(target: target, status: status)
        } catch {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain {
                let code = URLError.Code(rawValue: nsError.code)
                let status = PortalDiagnosticsFormatter.classifyURLErrorCode(code)
                return PortalProbeResult(target: target, status: status)
            }
            return PortalProbeResult(target: target, status: .connectionOrTlsFailure(isTimeout: false))
        }
    }
}
