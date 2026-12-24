import Foundation

/// Result of a user-initiated one-tap anonymous error report upload.
public enum ErrorUploadResult: Sendable, Hashable {
    case success(code: String)
    case failed
}

/// Non-identifying runtime environment metadata sent with anonymous telemetry or error uploads.
public struct TelemetryEnvironment: Sendable, Hashable {
    public var platform: String
    public var channel: String
    public var version: String
    public var os: String
    public var deviceModel: String

    public init(
        platform: String = "ios",
        channel: String = "direct",
        version: String,
        os: String,
        deviceModel: String = ""
    ) {
        self.platform = platform
        self.channel = channel
        self.version = version
        self.os = os
        self.deviceModel = deviceModel
    }
}

/// Payload input for user-initiated anonymous error report upload.
public struct TelemetryErrorReport: Sendable, Hashable {
    public var source: String
    public var summary: String
    public var detail: String
    public var fatal: Bool
    public var note: String

    public init(
        source: String,
        summary: String,
        detail: String,
        fatal: Bool,
        note: String = ""
    ) {
        self.source = source
        self.summary = summary
        self.detail = detail
        self.fatal = fatal
        self.note = note
    }
}

private struct TelemetryPingPayload: Codable, Sendable {
    let platform: String
    let channel: String
    let version: String
    let os: String
}

private struct ErrorUploadPayload: Codable, Sendable {
    let platform: String
    let channel: String
    let version: String
    let os: String
    let deviceModel: String
    let source: String
    let summary: String
    let detail: String
    let fatal: Bool
    let note: String

    enum CodingKeys: String, CodingKey {
        case platform
        case channel
        case version
        case os
        case deviceModel = "device_model"
        case source
        case summary
        case detail
        case fatal
        case note
    }
}

private struct ErrorUploadResponse: Codable, Sendable {
    let ok: Bool?
    let code: String?
}

/// Minimal anonymous telemetry & one-tap error upload client:
/// 1. Daily anonymous DAU ping: only sent when the user has seen the first-launch notice,
///    telemetry is enabled, and no ping has succeeded on the current CST (`Asia/Shanghai`) calendar day.
///    Contains zero device IDs (no IDFA/IDFV/UUID) and zero personal data.
/// 2. One-tap anonymous error upload: independent of the daily telemetry toggle; uploads sanitized
///    diagnostic stack traces only on explicit user action and returns a short lookup code (`GK-XXXX-XXXX`).
public actor TelemetryClient {
    public static let pingURL = URL(string: "https://goke.xeed.ink/api/v1/ping")!
    public static let errorUploadURL = URL(string: "https://goke.xeed.ink/api/v1/error")!
    public static let maxUploadDetailChars = 40_000
    public static let defaultFailureCooldownMillis: Int64 = 30 * 60 * 1000

    private static let requestTimeoutSeconds: TimeInterval = 8
    private static let cstTimeZone = TimeZone(secondsFromGMT: 8 * 3600)!

    private let environment: TelemetryEnvironment
    private let transport: any HTTPTransport
    private let failureCooldownMillis: Int64
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var completedPingDay: String = ""
    private var failedPingDay: String = ""
    private var failureRetryAfterMillis: Int64 = 0

    public init(
        environment: TelemetryEnvironment,
        transport: any HTTPTransport = URLSessionHTTPTransport(),
        failureCooldownMillis: Int64 = TelemetryClient.defaultFailureCooldownMillis
    ) {
        self.environment = environment
        self.transport = transport
        self.failureCooldownMillis = max(0, failureCooldownMillis)
    }

    /// Attempts at most one anonymous daily ping per CST (`UTC+8`) calendar day.
    ///
    /// Returns the CST day string (`YYYY-MM-DD`) when a new ping succeeds so the caller can
    /// persist `lastTelemetryPingDay`, or `nil` when skipped or failed.
    public func maybePingDaily(
        telemetryEnabled: Bool,
        telemetryNoticeSeen: Bool,
        lastPingDay: String,
        nowMillis: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) async -> String? {
        guard telemetryEnabled, telemetryNoticeSeen else { return nil }
        let today = Self.formatCstDay(epochMillis: nowMillis)
        guard lastPingDay != today, completedPingDay != today else { return nil }
        if failedPingDay == today, nowMillis < failureRetryAfterMillis {
            return nil
        }

        let payload = TelemetryPingPayload(
            platform: environment.platform,
            channel: environment.channel,
            version: environment.version,
            os: environment.os
        )
        guard let body = try? encoder.encode(payload) else { return nil }

        let request = HTTPRequest(
            method: "POST",
            url: Self.pingURL,
            headerMap: [
                "Content-Type": "application/json; charset=utf-8",
                "Accept": "application/json",
                "User-Agent": "Goke/\(environment.version) (iOS)",
            ],
            body: body,
            followRedirects: false,
            timeoutInterval: Self.requestTimeoutSeconds
        )

        do {
            let response = try await transport.send(request)
            guard (200...299).contains(response.statusCode) else {
                recordPingFailure(day: today, nowMillis: nowMillis)
                return nil
            }
            completedPingDay = today
            failedPingDay = ""
            failureRetryAfterMillis = 0
            return today
        } catch {
            recordPingFailure(day: today, nowMillis: nowMillis)
            return nil
        }
    }

    private func recordPingFailure(day: String, nowMillis: Int64) {
        failedPingDay = day
        failureRetryAfterMillis = nowMillis + failureCooldownMillis
    }

    /// Uploads a sanitized diagnostic error report on explicit user action.
    /// Works independently of `telemetryEnabled`.
    public func uploadErrorReport(_ report: TelemetryErrorReport) async -> ErrorUploadResult {
        let payload = ErrorUploadPayload(
            platform: environment.platform,
            channel: environment.channel,
            version: environment.version,
            os: environment.os,
            deviceModel: String(environment.deviceModel.prefix(64)),
            source: String(report.source.prefix(64)),
            summary: String(Self.sanitizeSensitiveText(report.summary).prefix(300)),
            detail: String(Self.sanitizeSensitiveText(report.detail).prefix(Self.maxUploadDetailChars)),
            fatal: report.fatal,
            note: String(
                Self.sanitizeSensitiveText(report.note.trimmingCharacters(in: .whitespacesAndNewlines)).prefix(500))
        )
        guard let body = try? encoder.encode(payload) else { return .failed }

        let request = HTTPRequest(
            method: "POST",
            url: Self.errorUploadURL,
            headerMap: [
                "Content-Type": "application/json; charset=utf-8",
                "Accept": "application/json",
                "User-Agent": "Goke/\(environment.version) (iOS)",
            ],
            body: body,
            followRedirects: false,
            timeoutInterval: Self.requestTimeoutSeconds
        )

        do {
            let response = try await transport.send(request)
            guard (200...299).contains(response.statusCode) else { return .failed }
            let decoded = try decoder.decode(ErrorUploadResponse.self, from: response.body)
            let code = (decoded.code ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if decoded.ok == true, !code.isEmpty {
                return .success(code: code)
            }
            return .failed
        } catch {
            return .failed
        }
    }

    /// Formats `epochMillis` into a strict CST (`UTC+8`) calendar day string (`YYYY-MM-DD`).
    public static func formatCstDay(epochMillis: Int64) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = cstTimeZone
        let date = Date(timeIntervalSince1970: TimeInterval(epochMillis) / 1000.0)
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let year = comps.year ?? 1970
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    /// Redacts common credential patterns (Bearer tokens, cookies, passwords, secrets) before upload.
    public static func sanitizeSensitiveText(_ raw: String) -> String {
        var result = raw
        result = replaceMatches(
            in: result,
            pattern: #"(Bearer\s+)[A-Za-z0-9._\-+/=]{8,}"#,
            template: "$1<redacted>"
        )
        result = replaceMatches(
            in: result,
            pattern: #"((?:Cookie|Set-Cookie|JSESSIONID|route|token|password|passwd|secret)\s*[:=]\s*)([^\s;,&"']+)"#,
            template: "$1<redacted>"
        )
        return result
    }

    private static func replaceMatches(in text: String, pattern: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}
