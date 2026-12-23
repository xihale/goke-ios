import Foundation
import Testing
@testable import GokeCore

@Suite("iOS UpdateChecker & SemVer")
struct UpdateCheckerTests {
    @Test("SemVer parses prefixes, prereleases, and build suffixes")
    func semVerParsingAndOrdering() {
        #expect(SemVer.parse("0.0.1-beta.1") == SemVer(major: 0, minor: 0, patch: 1, preRelease: ["beta", "1"]))
        #expect(SemVer.parse("ios-v0.0.1-beta.10") == SemVer(major: 0, minor: 0, patch: 1, preRelease: ["beta", "10"]))
        #expect(SemVer.parse("v1.2.3-dirty") == SemVer(major: 1, minor: 2, patch: 3))
        #expect(
            SemVer.parse("0.0.1-beta.9-3-gabcdef1-debug")
                == SemVer(major: 0, minor: 0, patch: 1, preRelease: ["beta", "9"]))
        #expect(SemVer.parse("invalid-version") == nil)
        #expect(SemVer.parse("") == nil)

        #expect(SemVer.isNewer("0.0.1-beta.10", than: "0.0.1-beta.2"))
        #expect(SemVer.isNewer("0.0.1", than: "0.0.1-beta.10"))
        #expect(SemVer.isNewer("ios-v0.0.2-beta.1", than: "0.0.1"))
        #expect(!SemVer.isNewer("0.0.1-beta.9", than: "0.0.1-beta.9"))
        #expect(!SemVer.isNewer("0.0.1-beta.8", than: "0.0.1-beta.9"))
        #expect(!SemVer.isNewer("0.0.1-beta.9", than: "0.0.1"))
        #expect(!SemVer.isNewer("bad", than: "0.0.1"))
    }

    @Test("Filters ios-v* releases, ignores Android v* tags, drafts, and releases without .ipa")
    func filtersIOSReleasesAndSelectsIPA() throws {
        let json = """
            [
              {
                "tag_name": "v9.9.9",
                "html_url": "https://github.com/xihale/goke/releases/tag/v9.9.9",
                "prerelease": false,
                "draft": false,
                "body": "Android release",
                "assets": [
                  { "name": "goke-android.apk", "browser_download_url": "https://github.com/xihale/goke/releases/download/v9.9.9/goke.apk", "size": 10000 }
                ]
              },
              {
                "tag_name": "ios-v0.0.2",
                "html_url": "https://github.com/xihale/goke/releases/tag/ios-v0.0.2",
                "prerelease": false,
                "draft": true,
                "body": "Draft release",
                "assets": [
                  { "name": "Goke.ipa", "browser_download_url": "https://github.com/xihale/goke/releases/download/ios-v0.0.2/Goke.ipa", "size": 5000 }
                ]
              },
              {
                "tag_name": "ios-v0.0.1-beta.12",
                "html_url": "https://github.com/xihale/goke/releases/tag/ios-v0.0.1-beta.12",
                "prerelease": true,
                "draft": false,
                "body": "No IPA attached yet",
                "assets": [
                  { "name": "checksums.txt", "browser_download_url": "https://github.com/xihale/goke/releases/download/ios-v0.0.1-beta.12/checksums.txt", "size": 128 }
                ]
              },
              {
                "tag_name": "ios-v0.0.1-beta.10",
                "html_url": "https://github.com/xihale/goke/releases/tag/ios-v0.0.1-beta.10",
                "prerelease": true,
                "draft": false,
                "body": "Older beta",
                "assets": [
                  { "name": "Goke-0.0.1-beta.10.ipa", "browser_download_url": "https://github.com/xihale/goke/releases/download/ios-v0.0.1-beta.10/Goke-0.0.1-beta.10.ipa", "size": 12000000 }
                ]
              },
              {
                "tag_name": "ios-v0.0.1-beta.11",
                "html_url": "https://github.com/xihale/goke/releases/tag/ios-v0.0.1-beta.11",
                "prerelease": true,
                "draft": false,
                "published_at": "2026-11-28T10:00:00Z",
                "body": "- 修复课表刷新\\n- 新增应用内更新检查",
                "assets": [
                  { "name": "Goke.ipa.sha256", "browser_download_url": "https://github.com/xihale/goke/releases/download/ios-v0.0.1-beta.11/Goke.ipa.sha256", "size": 64 },
                  { "name": "Goke-iOS-0.0.1-beta.11.ipa", "browser_download_url": "https://github.com/xihale/goke/releases/download/ios-v0.0.1-beta.11/Goke-iOS-0.0.1-beta.11.ipa", "size": 14500000 }
                ]
              }
            ]
            """
        let data = Data(json.utf8)

        let update = try UpdateChecker.selectLatestIOSRelease(from: data, currentVersion: "0.0.1-beta.9")
        #expect(update != nil)
        #expect(update?.version == "0.0.1-beta.11")
        #expect(update?.tagName == "ios-v0.0.1-beta.11")
        #expect(update?.ipaFileName == "Goke-iOS-0.0.1-beta.11.ipa")
        #expect(update?.ipaSizeBytes == 14_500_000)
        #expect(update?.isPrerelease == true)
        #expect(update?.notes == "- 修复课表刷新\n- 新增应用内更新检查")

        // Stable build should ignore prerelease ios-v0.0.1-beta.11
        let stableCheck = try UpdateChecker.selectLatestIOSRelease(from: data, currentVersion: "0.0.1")
        #expect(stableCheck == nil)

        // Already on latest beta
        let upToDate = try UpdateChecker.selectLatestIOSRelease(from: data, currentVersion: "0.0.1-beta.11")
        #expect(upToDate == nil)
    }

    @Test("SideStore and AltStore URL builders percent-encode IPA URL and reject invalid URLs")
    func sideloadURLBuilders() {
        let ipaURL =
            "https://github.com/xihale/goke/releases/download/ios-v0.0.1-beta.11/Goke iOS+signed.ipa?token=a&b=1"
        let sideStore = UpdateChecker.sideStoreInstallURL(ipaURL: ipaURL)
        let altStore = UpdateChecker.altStoreInstallURL(ipaURL: ipaURL)

        #expect(sideStore != nil)
        #expect(sideStore?.scheme == "sidestore")
        #expect(sideStore?.host == "install")
        #expect(sideStore?.absoluteString.hasPrefix("sidestore://install?url=https%3A%2F%2F") == true)

        let sideQuery = sideStore.flatMap {
            URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?
                .value
        }
        #expect(sideQuery == ipaURL)

        #expect(altStore != nil)
        #expect(altStore?.scheme == "altstore")
        #expect(altStore?.absoluteString.hasPrefix("altstore://install?url=https%3A%2F%2F") == true)
        let altQuery = altStore.flatMap {
            URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?
                .value
        }
        #expect(altQuery == ipaURL)

        #expect(UpdateChecker.sideStoreInstallURL(ipaURL: "") == nil)
        #expect(UpdateChecker.sideStoreInstallURL(ipaURL: "ftp://example.com/app.ipa") == nil)
        #expect(UpdateChecker.altStoreInstallURL(ipaURL: "not a url") == nil)
    }

    @Test("SideStore and AltStore add-source URL builders use canonical source URL and encode properly")
    func sideloadAddSourceURLBuilders() {
        #expect(UpdateChecker.defaultSourceJSONURL == "https://goke.xeed.ink/altstore.json")
        #expect(UpdateChecker.defaultSideStoreSourceJSONURL == UpdateChecker.defaultSourceJSONURL)

        let defaultSideStore = UpdateChecker.sideStoreAddSourceURL()
        #expect(defaultSideStore != nil)
        #expect(defaultSideStore?.scheme == "sidestore")
        #expect(defaultSideStore?.host == "source")
        #expect(
            defaultSideStore?.absoluteString == "sidestore://source?url=https%3A%2F%2Fgoke.xeed.ink%2Faltstore.json")
        let defaultSideQuery = defaultSideStore.flatMap {
            URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?
                .value
        }
        #expect(defaultSideQuery == UpdateChecker.defaultSourceJSONURL)

        let defaultAltStore = UpdateChecker.altStoreAddSourceURL()
        #expect(defaultAltStore != nil)
        #expect(defaultAltStore?.scheme == "altstore")
        #expect(defaultAltStore?.host == "source")
        #expect(defaultAltStore?.absoluteString == "altstore://source?url=https%3A%2F%2Fgoke.xeed.ink%2Faltstore.json")
        let defaultAltQuery = defaultAltStore.flatMap {
            URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?
                .value
        }
        #expect(defaultAltQuery == UpdateChecker.defaultSourceJSONURL)

        let customSource = "https://goke.xeed.ink/altstore.json?channel=beta&v=2"
        let customSide = UpdateChecker.sideStoreAddSourceURL(sourceURL: customSource)
        let customSideQuery = customSide.flatMap {
            URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?
                .value
        }
        #expect(customSideQuery == customSource)

        let customAlt = UpdateChecker.altStoreAddSourceURL(sourceURL: customSource)
        let customAltQuery = customAlt.flatMap {
            URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?
                .value
        }
        #expect(customAltQuery == customSource)

        #expect(UpdateChecker.sideStoreAddSourceURL(sourceURL: "") == nil)
        #expect(UpdateChecker.sideStoreAddSourceURL(sourceURL: "ftp://goke.xeed.ink/altstore.json") == nil)
        #expect(UpdateChecker.altStoreAddSourceURL(sourceURL: "not a url") == nil)
    }

    @Test("Parses AltStore source JSON and extracts full SemVer tag from downloadURL")
    func parsesAltStoreSourceManifest() throws {
        let json = """
            {
              "name": "Goke",
              "identifier": "app.goke.source",
              "apps": [
                {
                  "name": "Goke",
                  "bundleIdentifier": "app.goke.ios",
                  "versions": [
                    {
                      "version": "0.0.1",
                      "buildVersion": "12080",
                      "date": "2026-12-21T10:45:10Z",
                      "localizedDescription": "beta 8 notes",
                      "downloadURL": "https://github.com/xihale/goke-ios/releases/download/ios-v0.0.1-beta.8/app.goke.ios.ipa",
                      "size": 7111388
                    },
                    {
                      "version": "0.0.1",
                      "buildVersion": "12070",
                      "date": "2026-12-18T11:14:37Z",
                      "localizedDescription": "beta 7 notes",
                      "downloadURL": "https://github.com/xihale/goke/releases/download/ios-v0.0.1-beta.7/app.goke.ios.ipa",
                      "size": 6995946
                    }
                  ]
                }
              ]
            }
            """
        let data = Data(json.utf8)

        let update = try UpdateChecker.selectLatestIOSRelease(
            fromAltStoreSourceData: data,
            currentVersion: "0.0.1-beta.6"
        )
        #expect(update != nil)
        #expect(update?.version == "0.0.1-beta.8")
        #expect(update?.tagName == "ios-v0.0.1-beta.8")
        #expect(update?.releaseURL == "https://github.com/xihale/goke-ios/releases/tag/ios-v0.0.1-beta.8")
        #expect(update?.ipaFileName == "app.goke.ios.ipa")
        #expect(update?.ipaSizeBytes == 7_111_388)
        #expect(update?.isPrerelease == true)
        #expect(update?.notes == "beta 8 notes")

        // Stable build ignores prereleases.
        let stable = try UpdateChecker.selectLatestIOSRelease(
            fromAltStoreSourceData: data,
            currentVersion: "0.0.1"
        )
        #expect(stable == nil)

        // Already on beta.8 -> nil.
        let upToDate = try UpdateChecker.selectLatestIOSRelease(
            fromAltStoreSourceData: data,
            currentVersion: "0.0.1-beta.8"
        )
        #expect(upToDate == nil)

        // Legacy repo release URL extracted accurately.
        let legacyOnly = """
            {
              "apps": [
                {
                  "versions": [
                    {
                      "version": "0.0.1",
                      "buildVersion": "12070",
                      "downloadURL": "https://github.com/xihale/goke/releases/download/ios-v0.0.1-beta.7/app.goke.ios.ipa",
                      "size": 6995946
                    }
                  ]
                }
              ]
            }
            """
        let legacy = try UpdateChecker.selectLatestIOSRelease(
            fromAltStoreSourceData: Data(legacyOnly.utf8),
            currentVersion: "0.0.1-beta.6"
        )
        #expect(legacy?.releaseURL == "https://github.com/xihale/goke/releases/tag/ios-v0.0.1-beta.7")
    }

    @Test("Update failure backoff scales exponentially, caps at 6h, and allows manual bypass")
    func updateFailureBackoffAndManualBypass() {
        #expect(UpdateChecker.failureBackoffSeconds(consecutiveFailures: 0) == 0)
        #expect(UpdateChecker.failureBackoffSeconds(consecutiveFailures: 1) == 30 * 60)
        #expect(UpdateChecker.failureBackoffSeconds(consecutiveFailures: 2) == 60 * 60)
        #expect(UpdateChecker.failureBackoffSeconds(consecutiveFailures: 3) == 120 * 60)
        #expect(UpdateChecker.failureBackoffSeconds(consecutiveFailures: 4) == 240 * 60)
        #expect(UpdateChecker.failureBackoffSeconds(consecutiveFailures: 5) == 360 * 60)
        #expect(UpdateChecker.failureBackoffSeconds(consecutiveFailures: 20) == 360 * 60)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let retryAfter = UpdateChecker.nextFailureRetryAt(now: now, consecutiveFailures: 1)
        #expect(retryAfter == now.timeIntervalSince1970 + 30 * 60)

        // Automatic launch check is throttled during backoff
        #expect(
            UpdateChecker.isInFailureBackoff(
                now: now.addingTimeInterval(60),
                retryAfter: retryAfter,
                isManual: false
            ))
        // Manual check bypasses failure backoff
        #expect(
            !UpdateChecker.isInFailureBackoff(
                now: now.addingTimeInterval(60),
                retryAfter: retryAfter,
                isManual: true
            ))
        // Automatic check resumes once backoff expires
        #expect(
            !UpdateChecker.isInFailureBackoff(
                now: now.addingTimeInterval(30 * 60),
                retryAfter: retryAfter,
                isManual: false
            ))
    }

    @Test("fetchLatestIOSRelease sends If-None-Match on repeat checks and treats HTTP 304 as up-to-date")
    func conditionalETagCachingAnd304Handling() async throws {
        actor MockUpdateTransport: HTTPTransport {
            private(set) var requests: [HTTPRequest] = []
            let handler: @Sendable (HTTPRequest) async throws -> HTTPResponse

            init(handler: @escaping @Sendable (HTTPRequest) async throws -> HTTPResponse) {
                self.handler = handler
            }

            func send(_ request: HTTPRequest) async throws -> HTTPResponse {
                requests.append(request)
                return try await handler(request)
            }

            func recordedRequests() -> [HTTPRequest] { requests }
        }

        let sourceJSON = """
            {
              "apps": [
                {
                  "versions": [
                    {
                      "version": "0.0.1",
                      "downloadURL": "https://github.com/xihale/goke-ios/releases/download/ios-v0.0.1-beta.8/app.goke.ios.ipa",
                      "size": 7111388
                    }
                  ]
                }
              ]
            }
            """
        let transport = MockUpdateTransport { req in
            if req.firstHeader("If-None-Match") == "\"etag-v8\"" {
                return HTTPResponse(
                    statusCode: 304,
                    url: req.url,
                    headers: [HTTPHeader(name: "ETag", value: "\"etag-v8\"")],
                    body: Data()
                )
            }
            return HTTPResponse(
                statusCode: 200,
                url: req.url,
                headers: [HTTPHeader(name: "ETag", value: "\"etag-v8\"")],
                body: Data(sourceJSON.utf8)
            )
        }

        // First check: no If-None-Match, receives 200 and stores ETag
        let first = try await UpdateChecker.fetchLatestIOSRelease(
            currentVersion: "0.0.1-beta.8",
            sourceETag: nil,
            githubETag: nil,
            transport: transport
        )
        #expect(first.update == nil)
        #expect(first.sourceETag == "\"etag-v8\"")
        #expect(first.wasNotModified == false)

        // Second check: sends If-None-Match and handles 304 Not Modified as up-to-date
        let second = try await UpdateChecker.fetchLatestIOSRelease(
            currentVersion: "0.0.1-beta.8",
            sourceETag: first.sourceETag,
            githubETag: nil,
            transport: transport
        )
        #expect(second.update == nil)
        #expect(second.sourceETag == "\"etag-v8\"")
        #expect(second.wasNotModified == true)

        let requests = await transport.recordedRequests()
        #expect(requests.count == 2)
        #expect(requests[0].firstHeader("If-None-Match") == nil)
        #expect(requests[1].firstHeader("If-None-Match") == "\"etag-v8\"")
    }

    @Test("fetchLatestIOSRelease skips GitHub fallback on offline errors but falls back on mirror outage")
    func skipsGitHubFallbackWhenOffline() async throws {
        actor MockUpdateTransport: HTTPTransport {
            private(set) var requests: [HTTPRequest] = []
            let handler: @Sendable (HTTPRequest) async throws -> HTTPResponse

            init(handler: @escaping @Sendable (HTTPRequest) async throws -> HTTPResponse) {
                self.handler = handler
            }

            func send(_ request: HTTPRequest) async throws -> HTTPResponse {
                requests.append(request)
                return try await handler(request)
            }

            func recordedRequests() -> [HTTPRequest] { requests }
        }

        // Offline error on mirror -> should NOT call GitHub Releases API
        let offlineTransport = MockUpdateTransport { _ in
            throw URLError(.notConnectedToInternet)
        }
        await #expect(throws: URLError.self) {
            _ = try await UpdateChecker.fetchLatestIOSRelease(
                currentVersion: "0.0.1-beta.8",
                transport: offlineTransport
            )
        }
        let offlineRequests = await offlineTransport.recordedRequests()
        #expect(offlineRequests.count == 1)
        #expect(offlineRequests[0].url.absoluteString == UpdateChecker.defaultSourceJSONURL)

        // Non-offline mirror error (HTTP 503) -> falls back to GitHub Releases API
        let fallbackTransport = MockUpdateTransport { req in
            if req.url.absoluteString == UpdateChecker.defaultSourceJSONURL {
                return HTTPResponse(statusCode: 503, url: req.url, body: Data())
            }
            return HTTPResponse(
                statusCode: 304,
                url: req.url,
                headers: [HTTPHeader(name: "ETag", value: "\"gh-etag-1\"")],
                body: Data()
            )
        }
        let fallbackResult = try await UpdateChecker.fetchLatestIOSRelease(
            currentVersion: "0.0.1-beta.8",
            githubETag: "\"gh-etag-1\"",
            transport: fallbackTransport
        )
        #expect(fallbackResult.update == nil)
        #expect(fallbackResult.wasNotModified == true)
        #expect(fallbackResult.githubETag == "\"gh-etag-1\"")

        let fallbackRequests = await fallbackTransport.recordedRequests()
        #expect(fallbackRequests.count == 2)
        #expect(fallbackRequests[0].url.absoluteString == UpdateChecker.defaultSourceJSONURL)
        #expect(fallbackRequests[1].url.absoluteString == UpdateChecker.githubReleasesAPIURLString)
        #expect(fallbackRequests[1].firstHeader("If-None-Match") == "\"gh-etag-1\"")
    }
}
