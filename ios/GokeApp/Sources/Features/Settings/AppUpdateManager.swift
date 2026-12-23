import Foundation
import GokeCore
import Observation
#if canImport(UIKit)
    import UIKit
#endif

/// Manages automatic (24h cooldown) and manual iOS update checks against GitHub Releases,
/// persisting ignored versions and presenting the sideload-friendly update sheet.
@MainActor
@Observable
final class AppUpdateManager {
    enum CheckStatus: Equatable, Sendable {
        case idle
        case checking
        case upToDate
        case available(AppUpdateInfo)
        case failed(String)
    }

    static let shared = AppUpdateManager()
    static let autoCheckCooldown: TimeInterval = 24 * 60 * 60

    private static let lastCheckAtKey = "app.goke.ios.update.lastCheckAt.v1"
    private static let failureRetryAfterKey = "app.goke.ios.update.failureRetryAfter.v1"
    private static let consecutiveFailuresKey = "app.goke.ios.update.consecutiveFailures.v1"
    private static let sourceETagKey = "app.goke.ios.update.sourceETag.v1"
    private static let githubETagKey = "app.goke.ios.update.githubETag.v1"
    private static let ignoredVersionKey = "app.goke.ios.update.ignoredVersion.v1"
    private static let cachedUpdateKey = "app.goke.ios.update.cachedUpdate.v1"

    private(set) var status: CheckStatus = .idle
    private(set) var availableUpdate: AppUpdateInfo?
    var isSheetPresented: Bool = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let currentVersionProvider: @Sendable () -> String
    @ObservationIgnored private let fetchUpdate:
        @Sendable (String, String?, String?) async throws -> UpdateChecker.UpdateFetchResult

    var isChecking: Bool {
        status == .checking
    }

    var currentVersion: String {
        currentVersionProvider()
    }

    var ignoredVersion: String {
        get { defaults.string(forKey: Self.ignoredVersionKey) ?? "" }
        set {
            if newValue.isEmpty {
                defaults.removeObject(forKey: Self.ignoredVersionKey)
            } else {
                defaults.set(newValue, forKey: Self.ignoredVersionKey)
            }
        }
    }

    var hasUnreadUpdate: Bool {
        guard let update = availableUpdate else { return false }
        return update.version != ignoredVersion
    }

    var isSideStoreInstalled: Bool {
        #if canImport(UIKit)
            guard let url = URL(string: "sidestore://") else { return false }
            return UIApplication.shared.canOpenURL(url)
        #else
            return false
        #endif
    }

    var isAltStoreInstalled: Bool {
        #if canImport(UIKit)
            guard let url = URL(string: "altstore://") else { return false }
            return UIApplication.shared.canOpenURL(url)
        #else
            return false
        #endif
    }

    var sourceJSONURLString: String {
        UpdateChecker.defaultSourceJSONURL
    }

    var sideStoreAddSourceURL: URL? {
        UpdateChecker.sideStoreAddSourceURL(sourceURL: sourceJSONURLString)
    }

    var altStoreAddSourceURL: URL? {
        UpdateChecker.altStoreAddSourceURL(sourceURL: sourceJSONURLString)
    }

    func copySourceURLToPasteboard() {
        #if canImport(UIKit)
            UIPasteboard.general.string = sourceJSONURLString
        #endif
    }

    init(
        defaults: UserDefaults = .standard,
        currentVersionProvider: @escaping @Sendable () -> String = { GokeAppVersion.displayVersion },
        fetchReleasesData: (@Sendable (String) async throws -> Data)? = nil
    ) {
        self.defaults = defaults
        self.currentVersionProvider = currentVersionProvider
        if let fetchReleasesData {
            self.fetchUpdate = { version, sourceETag, githubETag in
                let data = try await fetchReleasesData(version)
                let update = try UpdateChecker.selectLatestIOSRelease(from: data, currentVersion: version)
                return UpdateChecker.UpdateFetchResult(
                    update: update,
                    sourceETag: sourceETag,
                    githubETag: githubETag
                )
            }
        } else {
            self.fetchUpdate = AppUpdateManager.defaultFetchUpdate
        }
        restoreCachedUpdate()
    }

    /// Runs a silent background check on launch when at least 24 hours have passed since the last check
    /// and no automatic failure backoff window is active.
    func checkOnLaunchIfNeeded(now: Date = Date()) async {
        clearStaleIgnoredVersion()
        guard !isChecking else { return }

        let lastCheckAt = defaults.double(forKey: Self.lastCheckAtKey)
        if lastCheckAt > 0, now.timeIntervalSince1970 - lastCheckAt < Self.autoCheckCooldown {
            return
        }

        let failureRetryAfter = defaults.double(forKey: Self.failureRetryAfterKey)
        if UpdateChecker.isInFailureBackoff(now: now, retryAfter: failureRetryAfter, isManual: false) {
            return
        }

        await performCheck(now: now, isManual: false)
    }

    /// Triggers an immediate user-initiated check and opens the update sheet if a newer version is available.
    @discardableResult
    func checkManually(now: Date = Date()) async -> CheckStatus {
        clearStaleIgnoredVersion()
        guard !isChecking else { return status }
        await performCheck(now: now, isManual: true)
        return status
    }

    func presentUpdateSheet() {
        guard availableUpdate != nil else { return }
        isSheetPresented = true
    }

    func ignoreCurrentUpdate() {
        if let version = availableUpdate?.version, !version.isEmpty {
            ignoredVersion = version
        }
        isSheetPresented = false
    }

    func dismissSheet() {
        isSheetPresented = false
    }

    private func clearStaleIgnoredVersion() {
        let ignored = ignoredVersion
        if !ignored.isEmpty, !SemVer.isNewer(ignored, than: currentVersion) {
            ignoredVersion = ""
        }
    }

    private func restoreCachedUpdate() {
        guard let data = defaults.data(forKey: Self.cachedUpdateKey),
            let cached = try? JSONDecoder().decode(AppUpdateInfo.self, from: data)
        else {
            return
        }
        if SemVer.isNewer(cached.version, than: currentVersion) {
            availableUpdate = cached
            status = .available(cached)
        } else {
            defaults.removeObject(forKey: Self.cachedUpdateKey)
        }
    }

    private func persistCachedUpdate(_ update: AppUpdateInfo?) {
        guard let update, let data = try? JSONEncoder().encode(update) else {
            defaults.removeObject(forKey: Self.cachedUpdateKey)
            return
        }
        defaults.set(data, forKey: Self.cachedUpdateKey)
    }

    private func performCheck(now: Date, isManual: Bool) async {
        let previousUpdate = availableUpdate
        status = .checking

        let version = currentVersion
        let sourceETag = defaults.string(forKey: Self.sourceETagKey)
        let githubETag = defaults.string(forKey: Self.githubETagKey)
        do {
            let result = try await fetchUpdate(version, sourceETag, githubETag)
            defaults.set(now.timeIntervalSince1970, forKey: Self.lastCheckAtKey)
            clearFailureBackoff()
            persistETags(sourceETag: result.sourceETag, githubETag: result.githubETag)

            if let update = result.update {
                availableUpdate = update
                persistCachedUpdate(update)
                status = .available(update)
                if isManual || update.version != ignoredVersion {
                    isSheetPresented = true
                }
            } else {
                availableUpdate = nil
                persistCachedUpdate(nil)
                status = .upToDate
            }
        } catch {
            if isManual {
                availableUpdate = previousUpdate
                status = .failed(Self.userFriendlyErrorMessage(for: error))
            } else {
                recordFailureBackoff(now: now)
                availableUpdate = previousUpdate
                status = previousUpdate.map(CheckStatus.available) ?? .idle
            }
        }
    }

    private func recordFailureBackoff(now: Date) {
        let nextFailures = max(0, defaults.integer(forKey: Self.consecutiveFailuresKey)) + 1
        let retryAfter = UpdateChecker.nextFailureRetryAt(now: now, consecutiveFailures: nextFailures)
        defaults.set(nextFailures, forKey: Self.consecutiveFailuresKey)
        defaults.set(retryAfter, forKey: Self.failureRetryAfterKey)
    }

    private func clearFailureBackoff() {
        defaults.removeObject(forKey: Self.failureRetryAfterKey)
        defaults.removeObject(forKey: Self.consecutiveFailuresKey)
    }

    private func persistETags(sourceETag: String?, githubETag: String?) {
        if let sourceETag, !sourceETag.isEmpty {
            defaults.set(sourceETag, forKey: Self.sourceETagKey)
        }
        if let githubETag, !githubETag.isEmpty {
            defaults.set(githubETag, forKey: Self.githubETagKey)
        }
    }

    private static func userFriendlyErrorMessage(for error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost:
                return "当前网络不可用，请检查连接后重试"
            case .timedOut:
                return "检查更新超时，请稍后重试"
            default:
                break
            }
        }
        return "检查更新失败，请稍后重试"
    }

    private static func defaultFetchUpdate(
        currentVersion: String,
        sourceETag: String?,
        githubETag: String?
    ) async throws -> UpdateChecker.UpdateFetchResult {
        // Prefer the server-synced AltStore/SideStore source mirror (no GitHub API rate limit).
        do {
            let sourceResult = try await fetchData(
                from: UpdateChecker.defaultSourceJSONURL,
                accept: "application/json",
                userAgent: "goke-ios/\(currentVersion)",
                timeout: 10,
                etag: sourceETag
            )
            switch sourceResult {
            case .notModified(let updatedETag):
                return UpdateChecker.UpdateFetchResult(
                    update: nil,
                    sourceETag: updatedETag,
                    githubETag: githubETag,
                    wasNotModified: true
                )
            case .modified(let sourceData, let updatedETag):
                let update = try UpdateChecker.selectLatestIOSRelease(
                    fromAltStoreSourceData: sourceData,
                    currentVersion: currentVersion
                )
                return UpdateChecker.UpdateFetchResult(
                    update: update,
                    sourceETag: updatedETag,
                    githubETag: githubETag,
                    wasNotModified: false
                )
            }
        } catch {
            // Skip GitHub Releases fallback when the device itself is offline.
            if UpdateChecker.isOfflineConnectivityError(error) {
                throw error
            }
            // Fall back to GitHub Releases API if the mirror is temporarily unreachable.
            let githubResult = try await fetchData(
                from: UpdateChecker.githubReleasesAPIURLString,
                accept: "application/vnd.github+json",
                userAgent: "goke-ios/\(currentVersion)",
                timeout: 15,
                etag: githubETag
            )
            switch githubResult {
            case .notModified(let updatedETag):
                return UpdateChecker.UpdateFetchResult(
                    update: nil,
                    sourceETag: sourceETag,
                    githubETag: updatedETag,
                    wasNotModified: true
                )
            case .modified(let releasesData, let updatedETag):
                let update = try UpdateChecker.selectLatestIOSRelease(
                    from: releasesData,
                    currentVersion: currentVersion
                )
                return UpdateChecker.UpdateFetchResult(
                    update: update,
                    sourceETag: sourceETag,
                    githubETag: updatedETag,
                    wasNotModified: false
                )
            }
        }
    }

    private static func fetchData(
        from urlString: String,
        accept: String,
        userAgent: String,
        timeout: TimeInterval,
        etag: String? = nil
    ) async throws -> UpdateChecker.ConditionalFetchResult {
        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .useProtocolCachePolicy
        request.timeoutInterval = timeout
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let trimmedETag = etag?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedETag.isEmpty {
            request.setValue(trimmedETag, forHTTPHeaderField: "If-None-Match")
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        let responseETag = http.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedETag = (responseETag?.isEmpty == false) ? responseETag : etag

        if http.statusCode == 304 {
            return .notModified(etag: resolvedETag)
        }
        guard (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return .modified(data: data, etag: resolvedETag)
    }
}
