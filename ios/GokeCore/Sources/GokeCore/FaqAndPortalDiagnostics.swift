import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Offline FAQ category bundled with the app.
public struct OfflineFaqCategory: Sendable, Codable, Hashable, Identifiable {
    public let id: String
    public let title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

/// Offline FAQ article with numbered troubleshooting steps and searchable keywords.
public struct OfflineFaqArticle: Sendable, Codable, Hashable, Identifiable {
    public let id: String
    public let category: String
    public let title: String
    public let summary: String
    public let keywords: [String]
    public let steps: [String]
    public let showPortalCheckShortcut: Bool

    public init(
        id: String,
        category: String,
        title: String,
        summary: String = "",
        keywords: [String] = [],
        steps: [String] = [],
        showPortalCheckShortcut: Bool = false
    ) {
        self.id = id
        self.category = category
        self.title = title
        self.summary = summary
        self.keywords = keywords
        self.steps = steps
        self.showPortalCheckShortcut = showPortalCheckShortcut
    }

    private enum CodingKeys: String, CodingKey {
        case id, category, title, summary, keywords, steps, showPortalCheckShortcut
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.category = try container.decode(String.self, forKey: .category)
        self.title = try container.decode(String.self, forKey: .title)
        self.summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        self.keywords = try container.decodeIfPresent([String].self, forKey: .keywords) ?? []
        self.steps = try container.decodeIfPresent([String].self, forKey: .steps) ?? []
        self.showPortalCheckShortcut =
            try container.decodeIfPresent(Bool.self, forKey: .showPortalCheckShortcut) ?? false
    }
}

/// Decoded offline FAQ bundle loaded from bundled app resources.
public struct OfflineFaqBundle: Sendable, Codable, Hashable {
    public let version: Int
    public let categories: [OfflineFaqCategory]
    public let articles: [OfflineFaqArticle]

    public init(
        version: Int = 1,
        categories: [OfflineFaqCategory] = [],
        articles: [OfflineFaqArticle] = []
    ) {
        self.version = version
        self.categories = categories
        self.articles = articles
    }
}

/// Pure offline FAQ parser, filter, and lookup engine (zero network calls).
public enum OfflineFaqCatalog: Sendable {
    public static let articleVpnGuide = "vpn_guide"
    public static let articlePortalTimeoutTls = "portal_timeout_tls"
    public static let articleEasJxfwImport = "eas_jxfw_import"

    public static func parse(data: Data) -> OfflineFaqBundle {
        guard !data.isEmpty else { return OfflineFaqBundle() }
        return (try? JSONDecoder().decode(OfflineFaqBundle.self, from: data)) ?? OfflineFaqBundle()
    }

    public static func load(from bundle: Bundle = .main, resourceName: String = "offline_faq") -> OfflineFaqBundle {
        guard let url = bundle.url(forResource: resourceName, withExtension: "json"),
            let data = try? Data(contentsOf: url)
        else {
            return OfflineFaqBundle()
        }
        return parse(data: data)
    }

    /// Filters FAQ articles offline by optional category and whitespace-separated keyword tokens.
    public static func filter(
        bundle: OfflineFaqBundle,
        categoryId: String? = nil,
        query: String = ""
    ) -> [OfflineFaqArticle] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        return bundle.articles.filter { article in
            if let categoryId, !categoryId.isEmpty, article.category != categoryId {
                return false
            }
            if tokens.isEmpty {
                return true
            }
            let haystack =
                ([article.title, article.summary]
                + article.keywords
                + article.steps).joined(separator: " ").lowercased()
            return tokens.allSatisfy { haystack.contains($0) }
        }
    }

    public static func findById(bundle: OfflineFaqBundle, articleId: String?) -> OfflineFaqArticle? {
        guard let articleId, !articleId.isEmpty else { return nil }
        return bundle.articles.first { $0.id == articleId }
    }
}

/// Target GDUT portal host for live reachability self-check.
public struct PortalHostTarget: Sendable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let host: String

    public init(id: String, title: String, host: String) {
        self.id = id
        self.title = title
        self.host = host
    }

    public static let defaultTargets: [PortalHostTarget] = [
        PortalHostTarget(id: "authserver", title: "统一认证", host: "authserver.gdut.edu.cn"),
        PortalHostTarget(id: "jxfw", title: "教务系统", host: "jxfw.gdut.edu.cn"),
    ]
}

/// Reachability classification for a campus portal host.
public enum PortalProbeStatus: Sendable, Hashable {
    case idle
    case checking
    case reachable(latencyMs: Int)
    case dnsFailure
    case connectionOrTlsFailure(isTimeout: Bool)
    case offline

    public var isFailure: Bool {
        switch self {
        case .dnsFailure, .connectionOrTlsFailure, .offline:
            true
        case .idle, .checking, .reachable:
            false
        }
    }

    public var recommendedFaqArticleId: String? {
        switch self {
        case .dnsFailure, .offline:
            OfflineFaqCatalog.articleVpnGuide
        case .connectionOrTlsFailure:
            OfflineFaqCatalog.articlePortalTimeoutTls
        case .idle, .checking, .reachable:
            nil
        }
    }

    public var statusCode: String {
        switch self {
        case .idle:
            "idle"
        case .checking:
            "checking"
        case .reachable(let latencyMs):
            "reachable(\(latencyMs)ms)"
        case .dnsFailure:
            "dns_failure"
        case .connectionOrTlsFailure(let isTimeout):
            isTimeout ? "timeout" : "connection_or_tls_failure"
        case .offline:
            "offline"
        }
    }

    public var displayLabel: String {
        switch self {
        case .idle:
            "未检测"
        case .checking:
            "检测中..."
        case .reachable(let latencyMs):
            "可达 · \(latencyMs) ms"
        case .dnsFailure:
            "DNS 解析失败"
        case .connectionOrTlsFailure(let isTimeout):
            isTimeout ? "连接超时" : "连接/TLS 异常"
        case .offline:
            "设备离线"
        }
    }

    public var guideButtonTitle: String? {
        switch self {
        case .dnsFailure:
            "查看 VPN 指引"
        case .connectionOrTlsFailure:
            "查看排查指引"
        case .offline:
            "查看网络指引"
        case .idle, .checking, .reachable:
            nil
        }
    }
}

/// Result of probing a single campus portal host.
public struct PortalProbeResult: Sendable, Hashable, Identifiable {
    public let target: PortalHostTarget
    public let status: PortalProbeStatus

    public var id: String { target.id }

    public init(target: PortalHostTarget, status: PortalProbeStatus) {
        self.target = target
        self.status = status
    }
}

/// Snapshot of the latest campus-portal self-check run.
public struct PortalCheckSnapshot: Sendable, Hashable {
    public let results: [PortalProbeResult]
    public let checkedAtMillis: Int64?
    public let isChecking: Bool

    public init(
        results: [PortalProbeResult] = PortalHostTarget.defaultTargets.map {
            PortalProbeResult(target: $0, status: .idle)
        },
        checkedAtMillis: Int64? = nil,
        isChecking: Bool = false
    ) {
        self.results = results
        self.checkedAtMillis = checkedAtMillis
        self.isChecking = isChecking
    }

    public var hasAnyFailure: Bool {
        results.contains { $0.status.isFailure }
    }

    public var allReachable: Bool {
        !results.isEmpty
            && results.allSatisfy {
                if case .reachable = $0.status { return true }
                return false
            }
    }

    public var hasChecked: Bool {
        checkedAtMillis != nil
    }
}

/// Classifies URLSession / POSIX network errors into `PortalProbeStatus` and builds
/// sanitized support diagnostic summaries stripping credentials, cookies, tokens, student IDs, and paths.
public enum PortalDiagnosticsFormatter: Sendable {
    public static func classifyURLErrorCode(_ code: URLError.Code) -> PortalProbeStatus {
        switch code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return .offline
        case .cannotFindHost, .dnsLookupFailed:
            return .dnsFailure
        case .timedOut:
            return .connectionOrTlsFailure(isTimeout: true)
        default:
            return .connectionOrTlsFailure(isTimeout: false)
        }
    }

    public static func formatCompactPortalLine(_ snapshot: PortalCheckSnapshot) -> String {
        snapshot.results.map { item in
            "\(item.target.host)=\(item.status.statusCode)"
        }.joined(separator: " | ")
    }

    private static let checkedAtFormat = Date.VerbatimFormatStyle(
        format: """
            \(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits) \
            \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)
            """,
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .autoupdatingCurrent,
        calendar: Calendar(identifier: .gregorian)
    )

    private static var javaStackLineRegex: Regex<Substring> {
        #/(?m)^\s*at\s+[A-Za-z0-9_$.<>]+\([^)]*\)\s*$/#
    }

    private static var nativeStackLineRegex: Regex<Substring> {
        #/(?m)^\s*[0-9]+\s+\S+\s+0x[0-9a-fA-F]+\s+.*$/#
    }

    private static var internalPathRegex: Regex<Substring> {
        #/\/(?:Users|var\/mobile|private\/var|data\/user|storage\/emulated)\/[^\s,;:)\]}]+/#
    }

    private static var urlQueryFragmentRegex: Regex<(Substring, Substring)> {
        ##/(https?://[^\s,;?#"')\]}]+)[?#][^\s,;"')\]}]+/##
    }

    private static var cookieAndTicketRegex: Regex<(Substring, Substring)> {
        #/\b(JSESSIONID|CASTGC|route|SESSION|PHPSESSID|iPlanetDirectoryPro|MOD_AUTH_CAS|TGC|ST-[A-Za-z0-9._-]+)\s*=\s*[^\s;,]+/#
            .ignoresCase()
    }

    private static var bearerTokenRegex: Regex<Substring> {
        #/\bBearer\s+[A-Za-z0-9._\-+/=]+/#.ignoresCase()
    }

    private static var authorizationHeaderRegex: Regex<(Substring, Substring, Substring)> {
        #/\b(authorization)\s*([:=])\s*(?:(?:Bearer|Basic|Token)\s+)?[^\s,;)\]}]+/#.ignoresCase()
    }

    private static var secretKeyValueRegex: Regex<(Substring, Substring, Substring)> {
        #/\b(password|passwd|pwd|cookie|set-cookie|token|ticket|secret)\s*([:=])\s*[^\s,;)\]}]+/#.ignoresCase()
    }

    private static var studentIdRegex: Regex<Substring> {
        #/\b(?:3[12][0-9]{8}|21[0-9]{8}|11[0-9]{8})\b/#
    }

    /// Strips cookies, CAS tickets, tokens, passwords, student IDs, and internal stack/file paths.
    public static func sanitizeForSupport(_ raw: String) -> String {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        var text = raw

        // Strip stack trace lines (e.g. "0  GokeApp  0x... ..." or "at app.goke...")
        text = text.replacing(Self.javaStackLineRegex, with: "")
        text = text.replacing(Self.nativeStackLineRegex, with: "")

        // Strip internal sandbox / user file paths
        text = text.replacing(Self.internalPathRegex, with: "<path>")

        // Strip URL query strings and fragments
        text = text.replacing(Self.urlQueryFragmentRegex) { match in
            String(match.output.1)
        }

        // Strip known cookies & CAS tickets
        text = text.replacing(Self.cookieAndTicketRegex) { match in
            "\(match.output.1)=<redacted>"
        }

        // Strip Bearer tokens before generic key-value pairs so `Authorization: Bearer <token>`
        // never leaves the token body behind.
        text = text.replacing(Self.bearerTokenRegex, with: "Bearer <redacted>")

        // Strip Authorization headers including optional scheme prefix (e.g. Basic/Bearer/Token)
        text = text.replacing(Self.authorizationHeaderRegex) { match in
            "\(match.output.1)\(match.output.2)<redacted>"
        }

        // Strip generic secret key-value pairs
        text = text.replacing(Self.secretKeyValueRegex) { match in
            "\(match.output.1)\(match.output.2)<redacted>"
        }

        // Strip 10-digit GDUT student IDs (e.g. 312xxxxxxx, 322xxxxxxx, 21xxxxxxxx, 11xxxxxxxx)
        text = text.replacing(Self.studentIdRegex, with: "<student-id>")

        return
            text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    public static func formatSummary(
        snapshot: PortalCheckSnapshot,
        appVersion: String,
        osVersion: String,
        recentErrorSummary: String? = nil
    ) -> String {
        let checkedAtText: String
        if let millis = snapshot.checkedAtMillis {
            let date = Date(timeIntervalSince1970: TimeInterval(millis) / 1000.0)
            checkedAtText = Self.checkedAtFormat.format(date)
        } else {
            checkedAtText = "not_checked"
        }

        var lines: [String] = [
            "=== Goke iOS Campus Diagnostics ===",
            "Version: \(appVersion)",
            "OS: \(osVersion)",
            "CheckedAt: \(checkedAtText)",
        ]
        for item in snapshot.results {
            lines.append("Portal[\(item.target.host)]: \(item.status.statusCode)")
        }
        if let recentErrorSummary, !recentErrorSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("LatestError: \(recentErrorSummary)")
        }
        return sanitizeForSupport(lines.joined(separator: "\n"))
    }
}
