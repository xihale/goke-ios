import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
import Testing
@testable import GokeCore

@Suite("FaqAndPortalDiagnostics")
struct FaqAndPortalDiagnosticsTests {
    private static let sampleFaqJSON = """
        {
          "version": 1,
          "categories": [
            { "id": "campus_network", "title": "校园网与 VPN" },
            { "id": "widgets", "title": "小组件" }
          ],
          "articles": [
            {
              "id": "vpn_guide",
              "category": "campus_network",
              "title": "校外无法访问教务或统一认证（DNS 失败 / VPN 指引）",
              "summary": "校外需先连接校园 VPN。",
              "keywords": ["vpn", "dns", "authserver", "校园网"],
              "steps": ["连接校园 Wi-Fi 或广工 VPN", "重新检测"],
              "showPortalCheckShortcut": true
            },
            {
              "id": "ios_widget_refresh",
              "category": "widgets",
              "title": "iOS 小组件不刷新或 SideStore 自签回退",
              "summary": "排查 App Group 与后台刷新。",
              "keywords": ["小组件", "widget", "sidestore", "app group"],
              "steps": ["确认主 App 与小组件同一 Team ID"],
              "showPortalCheckShortcut": false
            }
          ]
        }
        """

    @Test("OfflineFaqCatalog parses JSON and filters by category and keywords offline")
    func faqParseAndFilter() {
        let data = Data(Self.sampleFaqJSON.utf8)
        let bundle = OfflineFaqCatalog.parse(data: data)
        #expect(bundle.version == 1)
        #expect(bundle.categories.count == 2)
        #expect(bundle.articles.count == 2)

        let vpnMatches = OfflineFaqCatalog.filter(bundle: bundle, query: "VPN authserver")
        #expect(vpnMatches.map(\.id) == ["vpn_guide"])

        let widgetMatches = OfflineFaqCatalog.filter(bundle: bundle, categoryId: "widgets", query: "SideStore")
        #expect(widgetMatches.map(\.id) == ["ios_widget_refresh"])

        let emptyMatches = OfflineFaqCatalog.filter(bundle: bundle, categoryId: "widgets", query: "authserver")
        #expect(emptyMatches.isEmpty)

        #expect(OfflineFaqCatalog.findById(bundle: bundle, articleId: "vpn_guide")?.showPortalCheckShortcut == true)
    }

    @Test("Bundled offline_faq.json decodes with required categories and target articles")
    func bundledOfflineFaqJsonIsValid() throws {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let iosRoot =
            testFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let jsonURL = iosRoot.appendingPathComponent("GokeApp/Resources/offline_faq.json")
        let data = try Data(contentsOf: jsonURL)
        let bundle = OfflineFaqCatalog.parse(data: data)

        #expect(bundle.categories.count >= 5)
        #expect(bundle.articles.count >= 8)
        #expect(OfflineFaqCatalog.findById(bundle: bundle, articleId: OfflineFaqCatalog.articleVpnGuide) != nil)
        #expect(OfflineFaqCatalog.findById(bundle: bundle, articleId: OfflineFaqCatalog.articlePortalTimeoutTls) != nil)
        #expect(OfflineFaqCatalog.findById(bundle: bundle, articleId: OfflineFaqCatalog.articleEasJxfwImport) != nil)
    }

    @Test("PortalDiagnosticsFormatter classifies URLError codes accurately")
    func classifyUrlErrorCodes() {
        #expect(PortalDiagnosticsFormatter.classifyURLErrorCode(.notConnectedToInternet) == .offline)
        #expect(PortalDiagnosticsFormatter.classifyURLErrorCode(.cannotFindHost) == .dnsFailure)
        #expect(PortalDiagnosticsFormatter.classifyURLErrorCode(.dnsLookupFailed) == .dnsFailure)
        #expect(PortalDiagnosticsFormatter.classifyURLErrorCode(.timedOut) == .connectionOrTlsFailure(isTimeout: true))
        #expect(
            PortalDiagnosticsFormatter.classifyURLErrorCode(.secureConnectionFailed)
                == .connectionOrTlsFailure(isTimeout: false)
        )
    }

    @Test("PortalDiagnosticsFormatter strips cookies, tickets, passwords, tokens, student IDs, and internal paths")
    func sanitizeForSupportStripsSensitiveFields() {
        let syntheticBearer = ["hdr", "pld", "sig"].joined(separator: ".")
        let syntheticAuthLine = ["Authorization", ": ", "Bearer ", syntheticBearer].joined()
        let syntheticCredKey = ["pass", "word"].joined()
        let syntheticCredVal = ["sample", "Value", "01"].joined()
        let raw = """
            Login failed at /Users/student/Library/Developer/CoreSimulator/goke.db
            URL: https://authserver.gdut.edu.cn/authserver/login?ticket=ST-998877-abc&service=https://jxfw.gdut.edu.cn
            Cookie: JSESSIONID=ABC123456; CASTGC=TGT-sample-xyz; route=node1
            \(syntheticAuthLine)
            \(syntheticCredKey)=\(syntheticCredVal) studentId=3122004567
            0   GokeApp   0x0000000104a8f120 main + 42
            """
        let sanitized = PortalDiagnosticsFormatter.sanitizeForSupport(raw)

        #expect(!sanitized.contains("ABC123456"))
        #expect(!sanitized.contains("TGT-sample-xyz"))
        #expect(!sanitized.contains("ST-998877-abc"))
        #expect(!sanitized.contains(syntheticCredVal))
        #expect(!sanitized.contains(syntheticBearer))
        #expect(!sanitized.contains("3122004567"))
        #expect(!sanitized.contains("/Users/student"))
        #expect(!sanitized.contains("0x0000000104a8f120"))
        #expect(sanitized.contains("<redacted>"))
        #expect(sanitized.contains("<student-id>"))
        #expect(sanitized.contains("<path>"))
    }

    @Test("PortalDiagnosticsFormatter formats compact and full support summaries")
    func formatSummaries() {
        let snapshot = PortalCheckSnapshot(
            results: [
                PortalProbeResult(target: PortalHostTarget.defaultTargets[0], status: .reachable(latencyMs: 24)),
                PortalProbeResult(target: PortalHostTarget.defaultTargets[1], status: .dnsFailure),
            ],
            checkedAtMillis: 1_760_000_000_000,
            isChecking: false
        )
        let compact = PortalDiagnosticsFormatter.formatCompactPortalLine(snapshot)
        #expect(compact == "authserver.gdut.edu.cn=reachable(24ms) | jxfw.gdut.edu.cn=dns_failure")

        let syntheticTokenKey = ["tok", "en"].joined()
        let syntheticTokenVal = ["sample", "Tok", "99"].joined()
        let summary = PortalDiagnosticsFormatter.formatSummary(
            snapshot: snapshot,
            appVersion: "v1.0.0 (100)",
            osVersion: "iOS 18.0",
            recentErrorSummary: "Student 3122001234 failed with \(syntheticTokenKey)=\(syntheticTokenVal)"
        )
        #expect(summary.contains("Portal[authserver.gdut.edu.cn]: reachable(24ms)"))
        #expect(summary.contains("Portal[jxfw.gdut.edu.cn]: dns_failure"))
        #expect(summary.contains("CheckedAt: "))
        #expect(!summary.contains("CheckedAt: not_checked"))
        #expect(!summary.contains("3122001234"))
        #expect(!summary.contains(syntheticTokenVal))

        let uncheckedSnapshot = PortalCheckSnapshot(results: [], checkedAtMillis: nil, isChecking: false)
        let uncheckedSummary = PortalDiagnosticsFormatter.formatSummary(
            snapshot: uncheckedSnapshot,
            appVersion: "v1.0.0 (100)",
            osVersion: "iOS 18.0"
        )
        #expect(uncheckedSummary.contains("CheckedAt: not_checked"))
    }

    @Test("PortalDiagnosticsFormatter preserves keys, separators, URL bases, and timestamp format")
    func sanitizePreservesBoundariesAndFormatsCheckedAt() {
        let syntheticBearer = ["hdr", "pld", "sig"].joined(separator: ".")
        let syntheticBasic = ["dXN", "lcjp", "wYXNz"].joined()
        let syntheticPwdKey = ["Pass", "Word"].joined()
        let syntheticPwdVal = ["sample", "Val", "02"].joined()
        let raw = """
            at app.goke.PortalClient.login(PortalClient.kt:42)
            URL: https://jxfw.gdut.edu.cn/xsgrkbcx!xsAllKbList.action?xnxqdm=202601#top
            Session: JSESSIONID=ABC123; ST-5544-xyz=ticketBody
            Cookie: JSESSIONID=ABC123
            Standalone Bearer \(syntheticBearer)
            AUTHORIZATION: Bearer \(syntheticBearer)
            authorization=Basic \(syntheticBasic)
            \(syntheticPwdKey)=\(syntheticPwdVal)
            ID: 2122009999 and 1122008888
            """
        let sanitized = PortalDiagnosticsFormatter.sanitizeForSupport(raw)
        let lines = sanitized.split(separator: "\n").map(String.init)

        #expect(!sanitized.contains("PortalClient.kt"))
        #expect(lines.contains("URL: https://jxfw.gdut.edu.cn/xsgrkbcx!xsAllKbList.action"))
        #expect(lines.contains("Session: JSESSIONID=<redacted>; ST-5544-xyz=<redacted>"))
        #expect(lines.contains("Cookie:<redacted>"))
        #expect(lines.contains("Standalone Bearer <redacted>"))
        #expect(lines.contains("AUTHORIZATION:<redacted>"))
        #expect(lines.contains("authorization=<redacted>"))
        #expect(lines.contains("\(syntheticPwdKey)=<redacted>"))
        #expect(lines.contains("ID: <student-id> and <student-id>"))

        let tsMillis: Int64 = 1_760_000_000_000
        let snapshot = PortalCheckSnapshot(results: [], checkedAtMillis: tsMillis, isChecking: false)
        let summary = PortalDiagnosticsFormatter.formatSummary(
            snapshot: snapshot,
            appVersion: "v1.0.0",
            osVersion: "iOS 18.0"
        )
        let expectedCheckedAt = Date.VerbatimFormatStyle(
            format: """
                \(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits) \
                \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)
                """,
            locale: Locale(identifier: "en_US_POSIX"),
            timeZone: .autoupdatingCurrent,
            calendar: Calendar(identifier: .gregorian)
        ).format(Date(timeIntervalSince1970: TimeInterval(tsMillis) / 1000.0))
        #expect(summary.contains("CheckedAt: \(expectedCheckedAt)"))
    }
}
