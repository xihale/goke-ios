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
    private static let ignoredVersionKey = "app.goke.ios.update.ignoredVersion.v1"
    private static let cachedUpdateKey = "app.goke.ios.update.cachedUpdate.v1"

    private(set) var status: CheckStatus = .idle
    private(set) var availableUpdate: AppUpdateInfo?
    var isSheetPresented: Bool = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let currentVersionProvider: @Sendable () -> String
    @ObservationIgnored private let fetchUpdate: @Sendable (String) async throws -> AppUpdateInfo?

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
            self.fetchUpdate = { version in
                let data = try await fetchReleasesData(version)
                return try UpdateChecker.selectLatestIOSRelease(from: data, currentVersion: version)
            }
        } else {
            self.fetchUpdate = AppUpdateManager.defaultFetchUpdate
        }
        restoreCachedUpdate()
    }

    /// Runs a silent background check on launch when at least 24 hours have passed since the last check.
    func checkOnLaunchIfNeeded(now: Date = Date()) async {
        clearStaleIgnoredVersion()
        guard !isChecking else { return }

        let lastCheckAt = defaults.double(forKey: Self.lastCheckAtKey)
        if lastCheckAt > 0, now.timeIntervalSince1970 - lastCheckAt < Self.autoCheckCooldown {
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
        do {
            let update = try await fetchUpdate(version)
            defaults.set(now.timeIntervalSince1970, forKey: Self.lastCheckAtKey)

            if let update {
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
                availableUpdate = previousUpdate
                status = previousUpdate.map(CheckStatus.available) ?? .idle
            }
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

    private static func defaultFetchUpdate(currentVersion: String) async throws -> AppUpdateInfo? {
        // Prefer the server-synced AltStore/SideStore source mirror (no GitHub API rate limit).
        do {
            let sourceData = try await fetchData(
                from: UpdateChecker.defaultSourceJSONURL,
                accept: "application/json",
                userAgent: "goke-ios/\(currentVersion)",
                timeout: 10
            )
            return try UpdateChecker.selectLatestIOSRelease(
                fromAltStoreSourceData: sourceData,
                currentVersion: currentVersion
            )
        } catch {
            // Fall back to GitHub Releases API if the mirror is temporarily unreachable.
            let releasesData = try await fetchData(
                from: UpdateChecker.githubReleasesAPIURLString,
                accept: "application/vnd.github+json",
                userAgent: "goke-ios/\(currentVersion)",
                timeout: 15
            )
            return try UpdateChecker.selectLatestIOSRelease(
                from: releasesData,
                currentVersion: currentVersion
            )
        }
    }

    private static func fetchData(
        from urlString: String,
        accept: String,
        userAgent: String,
        timeout: TimeInterval
    ) async throws -> Data {
        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = timeout
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}
