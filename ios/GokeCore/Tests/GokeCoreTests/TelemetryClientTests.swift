import Foundation
import Testing
@testable import GokeCore

private actor MockTelemetryTransport: HTTPTransport {
    private let handler: @Sendable (HTTPRequest) async throws -> HTTPResponse
    private(set) var requests: [HTTPRequest] = []

    init(handler: @escaping @Sendable (HTTPRequest) async throws -> HTTPResponse) {
        self.handler = handler
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        return try await handler(request)
    }

    func recordedRequests() -> [HTTPRequest] {
        requests
    }
}

@Suite("TelemetryClient")
struct TelemetryClientTests {
    @Test("formatCstDay uses strict UTC+8 calendar boundary")
    func formatCstDayUsesStrictUtcPlus8() {
        // 2026-12-15 16:00:00 UTC == 2026-12-16 00:00:00 CST
        let boundaryMillis: Int64 = 1_797_350_400_000
        #expect(TelemetryClient.formatCstDay(epochMillis: boundaryMillis - 1) == "2026-12-15")
        #expect(TelemetryClient.formatCstDay(epochMillis: boundaryMillis) == "2026-12-16")
    }

    @Test("maybePingDaily skips when disabled, notice unseen, or already pinged today")
    func maybePingDailySkipsWhenGated() async {
        let transport = MockTelemetryTransport { req in
            HTTPResponse(statusCode: 200, url: req.url, body: Data(#"{"ok":true}"#.utf8))
        }
        let client = TelemetryClient(
            environment: TelemetryEnvironment(
                platform: "ios", channel: "direct", version: "0.0.1-beta.6", os: "iOS 18.0"),
            transport: transport
        )
        let nowMillis: Int64 = 1_797_350_400_000  // 2026-12-16 CST

        // Disabled
        let r1 = await client.maybePingDaily(
            telemetryEnabled: false, telemetryNoticeSeen: true, lastPingDay: "", nowMillis: nowMillis)
        #expect(r1 == nil)

        // Notice unseen
        let r2 = await client.maybePingDaily(
            telemetryEnabled: true, telemetryNoticeSeen: false, lastPingDay: "", nowMillis: nowMillis)
        #expect(r2 == nil)

        // Already pinged today
        let r3 = await client.maybePingDaily(
            telemetryEnabled: true, telemetryNoticeSeen: true, lastPingDay: "2026-12-16", nowMillis: nowMillis)
        #expect(r3 == nil)

        #expect(await transport.recordedRequests().isEmpty)
    }

    @Test("maybePingDaily sends once per CST day and deduplicates repeat calls")
    func maybePingDailySendsOncePerDay() async throws {
        let transport = MockTelemetryTransport { req in
            HTTPResponse(statusCode: 200, url: req.url, body: Data(#"{"ok":true,"date":"2026-12-16"}"#.utf8))
        }
        let client = TelemetryClient(
            environment: TelemetryEnvironment(
                platform: "ios", channel: "direct", version: "0.0.1-beta.6", os: "iOS 18.2"),
            transport: transport
        )
        let nowMillis: Int64 = 1_797_350_400_000  // 2026-12-16 CST

        let first = await client.maybePingDaily(
            telemetryEnabled: true, telemetryNoticeSeen: true, lastPingDay: "2026-12-15", nowMillis: nowMillis)
        #expect(first == "2026-12-16")

        // Second call same day even if caller didn't update lastPingDay yet
        let second = await client.maybePingDaily(
            telemetryEnabled: true, telemetryNoticeSeen: true, lastPingDay: "2026-12-15", nowMillis: nowMillis)
        #expect(second == nil)

        let reqs = await transport.recordedRequests()
        #expect(reqs.count == 1)
        #expect(reqs[0].url == TelemetryClient.pingURL)
        #expect(reqs[0].method == "POST")
        let json = try JSONSerialization.jsonObject(with: try #require(reqs[0].body)) as? [String: Any]
        #expect(json?["platform"] as? String == "ios")
        #expect(json?["channel"] as? String == "direct")
        #expect(json?["version"] as? String == "0.0.1-beta.6")
        #expect(json?["os"] as? String == "iOS 18.2")
        #expect(json?.count == 4)
    }

    @Test("uploadErrorReport sanitizes credentials and returns lookup code")
    func uploadErrorReportSanitizesAndReturnsCode() async throws {
        let transport = MockTelemetryTransport { req in
            HTTPResponse(statusCode: 200, url: req.url, body: Data(#"{"ok":true,"code":"GK-AB12-CD34"}"#.utf8))
        }
        let client = TelemetryClient(
            environment: TelemetryEnvironment(
                platform: "ios",
                channel: "direct",
                version: "0.0.1-beta.6",
                os: "iOS 18.2",
                deviceModel: "iPhone"
            ),
            transport: transport
        )

        let result = await client.uploadErrorReport(
            TelemetryErrorReport(
                source: "JxfwSync",
                summary: "Authorization: Bearer superSecretToken12345 failed",
                detail: "Cookie: JSESSIONID=abc123def; password=myPassword99",
                fatal: false
            )
        )

        #expect(result == .success(code: "GK-AB12-CD34"))
        let reqs = await transport.recordedRequests()
        #expect(reqs.count == 1)
        #expect(reqs[0].url == TelemetryClient.errorUploadURL)
        let json = try JSONSerialization.jsonObject(with: try #require(reqs[0].body)) as? [String: Any]
        #expect(json?["platform"] as? String == "ios")
        #expect(json?["device_model"] as? String == "iPhone")
        #expect((json?["summary"] as? String)?.contains("superSecretToken12345") == false)
        #expect((json?["summary"] as? String)?.contains("Bearer <redacted>") == true)
        #expect((json?["detail"] as? String)?.contains("abc123def") == false)
        #expect((json?["detail"] as? String)?.contains("myPassword99") == false)
    }

    @Test("AppSettings decodes legacy payload without telemetry keys using defaults")
    func appSettingsBackwardCompatibleDecode() throws {
        let legacyJSON = #"{"preset":"mint","darkMode":"SYSTEM"}"#
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.telemetryEnabled == true)
        #expect(decoded.telemetryNoticeSeen == false)
        #expect(decoded.lastTelemetryPingDay == "")
    }

    @Test("maybePingDaily enforces failure cooldown on transport errors and resumes after cooldown expires")
    func maybePingDailyBacksOffAfterTransportError() async {
        actor AttemptState {
            var shouldFail = true
            func nextResult(for req: HTTPRequest) throws -> HTTPResponse {
                if shouldFail {
                    throw URLError(.notConnectedToInternet)
                }
                return HTTPResponse(statusCode: 200, url: req.url, body: Data(#"{"ok":true}"#.utf8))
            }
            func setShouldFail(_ value: Bool) {
                shouldFail = value
            }
        }

        let state = AttemptState()
        let transport = MockTelemetryTransport { req in
            try await state.nextResult(for: req)
        }
        let cooldownMillis: Int64 = 30 * 60 * 1000
        let client = TelemetryClient(
            environment: TelemetryEnvironment(
                platform: "ios", channel: "direct", version: "0.0.1-beta.8", os: "iOS 18.2"),
            transport: transport,
            failureCooldownMillis: cooldownMillis
        )
        let t0: Int64 = 1_797_350_400_000  // 2026-12-16 00:00:00 CST

        // First attempt fails with transport error
        let r1 = await client.maybePingDaily(
            telemetryEnabled: true, telemetryNoticeSeen: true, lastPingDay: "", nowMillis: t0)
        #expect(r1 == nil)
        #expect(await transport.recordedRequests().count == 1)

        // Repeated resumes during cooldown window are suppressed without network requests
        await state.setShouldFail(false)
        let r2 = await client.maybePingDaily(
            telemetryEnabled: true, telemetryNoticeSeen: true, lastPingDay: "", nowMillis: t0 + 60_000)
        #expect(r2 == nil)
        let r3 = await client.maybePingDaily(
            telemetryEnabled: true, telemetryNoticeSeen: true, lastPingDay: "", nowMillis: t0 + cooldownMillis - 1)
        #expect(r3 == nil)
        #expect(await transport.recordedRequests().count == 1)

        // Once cooldown expires, next call retries and succeeds
        let r4 = await client.maybePingDaily(
            telemetryEnabled: true, telemetryNoticeSeen: true, lastPingDay: "", nowMillis: t0 + cooldownMillis)
        #expect(r4 == "2026-12-16")
        #expect(await transport.recordedRequests().count == 2)

        // Subsequent call same day is deduplicated
        let r5 = await client.maybePingDaily(
            telemetryEnabled: true, telemetryNoticeSeen: true, lastPingDay: "", nowMillis: t0 + cooldownMillis + 1000)
        #expect(r5 == nil)
        #expect(await transport.recordedRequests().count == 2)
    }

    @Test("maybePingDaily enforces cooldown on non-2xx response and resumes when CST day rolls over")
    func maybePingDailyBacksOffAfterNon2xxAndResumesOnDayRollover() async {
        actor StatusState {
            var statusCode = 503
            func currentStatus() -> Int { statusCode }
            func setStatus(_ code: Int) { statusCode = code }
        }

        let state = StatusState()
        let transport = MockTelemetryTransport { req in
            let code = await state.currentStatus()
            return HTTPResponse(statusCode: code, url: req.url, body: Data())
        }
        let cooldownMillis: Int64 = 30 * 60 * 1000
        let client = TelemetryClient(
            environment: TelemetryEnvironment(
                platform: "ios", channel: "direct", version: "0.0.1-beta.8", os: "iOS 18.2"),
            transport: transport,
            failureCooldownMillis: cooldownMillis
        )

        // 2026-12-16 23:50:00 CST (10 minutes before CST midnight)
        let midnightNextDay: Int64 = 1_797_350_400_000 + 24 * 60 * 60 * 1000  // 2026-12-17 00:00:00 CST
        let beforeMidnight = midnightNextDay - 10 * 60 * 1000

        // Non-2xx failure records cooldown
        let r1 = await client.maybePingDaily(
            telemetryEnabled: true, telemetryNoticeSeen: true, lastPingDay: "", nowMillis: beforeMidnight)
        #expect(r1 == nil)
        #expect(await transport.recordedRequests().count == 1)

        // Still same CST day and within cooldown -> suppressed
        await state.setStatus(200)
        let r2 = await client.maybePingDaily(
            telemetryEnabled: true, telemetryNoticeSeen: true, lastPingDay: "",
            nowMillis: beforeMidnight + 5 * 60 * 1000)
        #expect(r2 == nil)
        #expect(await transport.recordedRequests().count == 1)

        // CST day rolls over (only 10m elapsed, < 30m cooldown) -> resumes immediately
        let r3 = await client.maybePingDaily(
            telemetryEnabled: true, telemetryNoticeSeen: true, lastPingDay: "", nowMillis: midnightNextDay)
        #expect(r3 == "2026-12-17")
        #expect(await transport.recordedRequests().count == 2)
    }
}
