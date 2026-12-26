import Foundation
import GokeCore
import GokeShared
import Observation

/// Persistent non-sensitive WebDAV sync configuration stored in `AppGroupContainer.userDefaults`.
/// Passwords and encryption passphrases are NEVER stored here — they live strictly in `KeychainStore`.
public struct WebDavSyncPreferences: Sendable, Equatable {
    public var enabled: Bool
    public var serverUrl: String
    public var username: String
    public var remotePath: String
    public var allowInsecureHttp: Bool
    public var autoSync: Bool
    public var remoteBackupKeep: Int
    public var lastSyncedAtMillis: Int64
    public var lastBackupAtMillis: Int64
    public var lastPulledCount: Int
    public var lastPushedCount: Int
    public var lastConflictCount: Int
    public var lastRemoteEtag: String?
    public var hasLocalChangesSinceSync: Bool
    public var lastSyncedExternalMutationMillis: Int64
    public var consecutiveFailures: Int
    public var nextRetryAfterMillis: Int64

    public init(
        enabled: Bool = false,
        serverUrl: String = "",
        username: String = "",
        remotePath: String = WebDavConfig.defaultRemotePath,
        allowInsecureHttp: Bool = false,
        autoSync: Bool = true,
        remoteBackupKeep: Int = WebDavConfig.defaultBackupKeep,
        lastSyncedAtMillis: Int64 = 0,
        lastBackupAtMillis: Int64 = 0,
        lastPulledCount: Int = 0,
        lastPushedCount: Int = 0,
        lastConflictCount: Int = 0,
        lastRemoteEtag: String? = nil,
        hasLocalChangesSinceSync: Bool = true,
        lastSyncedExternalMutationMillis: Int64 = 0,
        consecutiveFailures: Int = 0,
        nextRetryAfterMillis: Int64 = 0
    ) {
        self.enabled = enabled
        self.serverUrl = serverUrl
        self.username = username
        self.remotePath = remotePath
        self.allowInsecureHttp = allowInsecureHttp
        self.autoSync = autoSync
        self.remoteBackupKeep = remoteBackupKeep
        self.lastSyncedAtMillis = lastSyncedAtMillis
        self.lastBackupAtMillis = lastBackupAtMillis
        self.lastPulledCount = lastPulledCount
        self.lastPushedCount = lastPushedCount
        self.lastConflictCount = lastConflictCount
        self.lastRemoteEtag = lastRemoteEtag
        self.hasLocalChangesSinceSync = hasLocalChangesSinceSync
        self.lastSyncedExternalMutationMillis = lastSyncedExternalMutationMillis
        self.consecutiveFailures = consecutiveFailures
        self.nextRetryAfterMillis = nextRetryAfterMillis
    }

    public var isConfigured: Bool {
        !serverUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

public enum WebDavSyncStorageKeys {
    public static let enabled = "app.goke.ios.webdav.enabled.v1"
    public static let serverUrl = "app.goke.ios.webdav.serverUrl.v1"
    public static let username = "app.goke.ios.webdav.username.v1"
    public static let remotePath = "app.goke.ios.webdav.remotePath.v1"
    public static let allowInsecureHttp = "app.goke.ios.webdav.allowInsecureHttp.v1"
    public static let autoSync = "app.goke.ios.webdav.autoSync.v1"
    public static let remoteBackupKeep = "app.goke.ios.webdav.remoteBackupKeep.v1"
    public static let lastSyncedAtMillis = "app.goke.ios.webdav.lastSyncedAtMillis.v1"
    public static let lastBackupAtMillis = "app.goke.ios.webdav.lastBackupAtMillis.v1"
    public static let lastPulledCount = "app.goke.ios.webdav.lastPulledCount.v1"
    public static let lastPushedCount = "app.goke.ios.webdav.lastPushedCount.v1"
    public static let lastConflictCount = "app.goke.ios.webdav.lastConflictCount.v1"
    public static let lastRemoteEtag = "app.goke.ios.webdav.lastRemoteEtag.v1"
    public static let hasLocalChangesSinceSync = "app.goke.ios.webdav.hasLocalChangesSinceSync.v1"
    public static let lastSyncedExternalMutationMillis = "app.goke.ios.webdav.lastSyncedExternalMutationMillis.v1"
    public static let consecutiveFailures = "app.goke.ios.webdav.consecutiveFailures.v1"
    public static let nextRetryAfterMillis = "app.goke.ios.webdav.nextRetryAfterMillis.v1"

    public static func loadPreferences(from defaults: UserDefaults) -> WebDavSyncPreferences {
        let autoSync: Bool =
            if defaults.object(forKey: autoSync) != nil {
                defaults.bool(forKey: autoSync)
            } else {
                true
            }
        let backupKeep: Int =
            if defaults.object(forKey: remoteBackupKeep) != nil {
                max(0, defaults.integer(forKey: remoteBackupKeep))
            } else {
                WebDavConfig.defaultBackupKeep
            }
        let hasLocalChanges: Bool =
            if defaults.object(forKey: hasLocalChangesSinceSync) != nil {
                defaults.bool(forKey: hasLocalChangesSinceSync)
            } else {
                true
            }
        let rawPath = defaults.string(forKey: remotePath)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawEtag = defaults.string(forKey: lastRemoteEtag)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedEtag = (rawEtag?.isEmpty == false) ? rawEtag : nil
        return WebDavSyncPreferences(
            enabled: defaults.bool(forKey: enabled),
            serverUrl: defaults.string(forKey: serverUrl) ?? "",
            username: defaults.string(forKey: username) ?? "",
            remotePath: rawPath.isEmpty ? WebDavConfig.defaultRemotePath : rawPath,
            allowInsecureHttp: defaults.bool(forKey: allowInsecureHttp),
            autoSync: autoSync,
            remoteBackupKeep: backupKeep,
            lastSyncedAtMillis: defaults.object(forKey: lastSyncedAtMillis) as? Int64 ?? 0,
            lastBackupAtMillis: defaults.object(forKey: lastBackupAtMillis) as? Int64 ?? 0,
            lastPulledCount: defaults.integer(forKey: lastPulledCount),
            lastPushedCount: defaults.integer(forKey: lastPushedCount),
            lastConflictCount: defaults.integer(forKey: lastConflictCount),
            lastRemoteEtag: normalizedEtag,
            hasLocalChangesSinceSync: hasLocalChanges,
            lastSyncedExternalMutationMillis: defaults.object(forKey: lastSyncedExternalMutationMillis) as? Int64 ?? 0,
            consecutiveFailures: max(0, defaults.integer(forKey: consecutiveFailures)),
            nextRetryAfterMillis: defaults.object(forKey: nextRetryAfterMillis) as? Int64 ?? 0
        )
    }

    public static func savePreferences(_ prefs: WebDavSyncPreferences, to defaults: UserDefaults) {
        defaults.set(prefs.enabled, forKey: enabled)
        defaults.set(prefs.serverUrl, forKey: serverUrl)
        defaults.set(prefs.username, forKey: username)
        defaults.set(prefs.remotePath, forKey: remotePath)
        defaults.set(prefs.allowInsecureHttp, forKey: allowInsecureHttp)
        defaults.set(prefs.autoSync, forKey: autoSync)
        defaults.set(prefs.remoteBackupKeep, forKey: remoteBackupKeep)
        defaults.set(prefs.lastSyncedAtMillis, forKey: lastSyncedAtMillis)
        defaults.set(prefs.lastBackupAtMillis, forKey: lastBackupAtMillis)
        defaults.set(prefs.lastPulledCount, forKey: lastPulledCount)
        defaults.set(prefs.lastPushedCount, forKey: lastPushedCount)
        defaults.set(prefs.lastConflictCount, forKey: lastConflictCount)
        if let etag = prefs.lastRemoteEtag?.trimmingCharacters(in: .whitespacesAndNewlines), !etag.isEmpty {
            defaults.set(etag, forKey: lastRemoteEtag)
        } else {
            defaults.removeObject(forKey: lastRemoteEtag)
        }
        defaults.set(prefs.hasLocalChangesSinceSync, forKey: hasLocalChangesSinceSync)
        defaults.set(prefs.lastSyncedExternalMutationMillis, forKey: lastSyncedExternalMutationMillis)
        defaults.set(prefs.consecutiveFailures, forKey: consecutiveFailures)
        defaults.set(prefs.nextRetryAfterMillis, forKey: nextRetryAfterMillis)
    }
}

/// Orchestrates encrypted WebDAV snapshot sync on iOS: Keychain credential management,
/// debounced foreground sync with self-write suppression, manual Sync Now, rolling remote
/// backups & rollback, and clean disconnect without touching local SQLite data.
@MainActor
@Observable
public final class WebDavSyncManager {
    public static let debounceDelay: Duration = .seconds(3)
    public nonisolated static let remoteBackupIntervalMillis: Int64 = 24 * 60 * 60 * 1000

    public private(set) var preferences: WebDavSyncPreferences
    public private(set) var isSyncing: Bool = false
    public private(set) var isTestingConnection: Bool = false
    public private(set) var isLoadingBackups: Bool = false
    public private(set) var isRestoringBackup: Bool = false
    public private(set) var remoteBackups: [RemoteBackupInfo] = []
    private(set) var lastError: MappedGokeError?
    public private(set) var hasStoredPassword: Bool = false
    public private(set) var hasStoredPassphrase: Bool = false

    @ObservationIgnored private let repository: RepositoryActor
    @ObservationIgnored private let keychain: KeychainStore
    @ObservationIgnored private let appGroup: AppGroupContainer
    @ObservationIgnored private let client: WebDavClient
    @ObservationIgnored private let errorLog: GokeErrorLog
    @ObservationIgnored private var applyingRemote: Bool = false
    @ObservationIgnored private var localMutationGeneration: UInt64 = 0
    @ObservationIgnored private nonisolated(unsafe) var debounceTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var attachmentSyncTask: Task<Void, Never>?

    @ObservationIgnored var onRemoteApplied: (@MainActor (AppSnapshot) -> Void)?

    public init(
        repository: RepositoryActor,
        keychain: KeychainStore = .shared,
        appGroup: AppGroupContainer = .shared,
        client: WebDavClient = WebDavClient(),
        errorLog: GokeErrorLog = .shared
    ) {
        self.repository = repository
        self.keychain = keychain
        self.appGroup = appGroup
        self.client = client
        self.errorLog = errorLog
        self.preferences = WebDavSyncStorageKeys.loadPreferences(from: appGroup.userDefaults)
    }

    deinit {
        debounceTask?.cancel()
        attachmentSyncTask?.cancel()
    }

    public func hydrateCredentialFlags() async {
        preferences = WebDavSyncStorageKeys.loadPreferences(from: appGroup.userDefaults)
        hasStoredPassword = await keychain.contains(.webDavPassword)
        hasStoredPassphrase = await keychain.contains(.webDavPassphrase)
        await repository.setTrackPurges(preferences.enabled)
    }

    public func saveConfiguration(
        serverUrl: String,
        username: String,
        password: String?,
        remotePath: String,
        passphrase: String?,
        clearPassphrase: Bool,
        allowInsecureHttp: Bool,
        autoSync: Bool,
        remoteBackupKeep: Int
    ) async throws {
        var next = preferences
        next.serverUrl = serverUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        next.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedPath = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        next.remotePath = cleanedPath.isEmpty ? WebDavConfig.defaultRemotePath : cleanedPath
        next.allowInsecureHttp = allowInsecureHttp
        next.autoSync = autoSync
        next.remoteBackupKeep = max(0, min(30, remoteBackupKeep))
        next.enabled = next.isConfigured
        if next.serverUrl != preferences.serverUrl || next.remotePath != preferences.remotePath {
            next.lastRemoteEtag = nil
            next.hasLocalChangesSinceSync = true
        }
        next.consecutiveFailures = 0
        next.nextRetryAfterMillis = 0

        if let password, !password.isEmpty {
            try await keychain.set(password, for: .webDavPassword)
            hasStoredPassword = true
        }
        if clearPassphrase {
            try? await keychain.delete(.webDavPassphrase)
            hasStoredPassphrase = false
        } else if let passphrase, !passphrase.isEmpty {
            try await keychain.set(passphrase, for: .webDavPassphrase)
            hasStoredPassphrase = true
        }

        preferences = next
        WebDavSyncStorageKeys.savePreferences(next, to: appGroup.userDefaults)
        await repository.setTrackPurges(next.enabled)
        lastError = nil
    }

    public func setAutoSync(_ enabled: Bool) {
        var next = preferences
        next.autoSync = enabled
        preferences = next
        WebDavSyncStorageKeys.savePreferences(next, to: appGroup.userDefaults)
    }

    public func testConnection(
        serverUrl: String,
        username: String,
        passwordInput: String,
        remotePath: String,
        allowInsecureHttp: Bool
    ) async -> Bool {
        guard !isTestingConnection else { return false }
        isTestingConnection = true
        lastError = nil
        defer { isTestingConnection = false }

        do {
            let resolvedPassword: String
            if !passwordInput.isEmpty {
                resolvedPassword = passwordInput
            } else {
                resolvedPassword = (try? await keychain.get(.webDavPassword)) ?? ""
            }
            let config = WebDavConfig(
                serverUrl: serverUrl.trimmingCharacters(in: .whitespacesAndNewlines),
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                password: resolvedPassword,
                remotePath: remotePath.trimmingCharacters(in: .whitespacesAndNewlines),
                passphrase: nil,
                allowInsecureHttp: allowInsecureHttp
            )
            try await client.testConnection(config)
            return true
        } catch {
            lastError = Self.mapError(error)
            await errorLog.record(source: "WebDavSync.TestConnection", error: error)
            return false
        }
    }

    public func scheduleDebouncedSync() {
        refreshPreferencesFromStorage()
        guard !applyingRemote else { return }
        localMutationGeneration &+= 1
        if !preferences.hasLocalChangesSinceSync {
            var next = preferences
            next.hasLocalChangesSinceSync = true
            preferences = next
            WebDavSyncStorageKeys.savePreferences(next, to: appGroup.userDefaults)
        }
        guard preferences.enabled, preferences.autoSync else { return }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let perf = GokePerformancePolicy.current()
        let decision = WebDavSyncGate.evaluate(
            trigger: .debouncedLocalEdit,
            lastSyncedAtMillis: preferences.lastSyncedAtMillis,
            nextRetryAfterMillis: preferences.nextRetryAfterMillis,
            nowMillis: nowMillis,
            isLowPowerModeEnabled: perf.isLowPowerModeEnabled,
            isThermallyThrottled: perf.isThermallyThrottled
        )
        guard decision.isAllowed else {
            debounceTask?.cancel()
            debounceTask = nil
            return
        }
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.debounceDelay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            _ = await self.performSync(trigger: .debouncedLocalEdit)
        }
    }

    @discardableResult
    public func syncNow(manual: Bool = true) async -> WebDavSyncOutcome? {
        await performSync(trigger: manual ? .manual : .automaticForeground)
    }

    private func setApplyingRemote(_ value: Bool) {
        applyingRemote = value
    }

    private func notifyRemoteApplied(_ snapshot: AppSnapshot) {
        onRemoteApplied?(snapshot)
    }

    private func performSync(trigger: WebDavSyncTrigger) async -> WebDavSyncOutcome? {
        let manual = trigger == .manual
        guard !isSyncing, !isRestoringBackup else { return nil }
        refreshPreferencesFromStorage()
        guard preferences.enabled else { return nil }

        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let perf = GokePerformancePolicy.current()
        let decision = WebDavSyncGate.evaluate(
            trigger: trigger,
            lastSyncedAtMillis: preferences.lastSyncedAtMillis,
            nextRetryAfterMillis: preferences.nextRetryAfterMillis,
            nowMillis: nowMillis,
            isLowPowerModeEnabled: perf.isLowPowerModeEnabled,
            isThermallyThrottled: perf.isThermallyThrottled
        )
        guard decision.isAllowed else { return nil }

        guard let config = await buildActiveConfig() else {
            if manual {
                lastError = MappedGokeError(
                    message: "请先填写完整的 WebDAV 服务器地址、账号与密码",
                    diagnosticDetail: "Missing WebDAV credentials in Keychain"
                )
            }
            return nil
        }

        isSyncing = true
        if manual {
            lastError = nil
        }
        defer { isSyncing = false }

        let shouldWriteBackup =
            config.remoteBackupKeep > 0
            && (nowMillis - preferences.lastBackupAtMillis >= Self.remoteBackupIntervalMillis)

        let repo = self.repository
        let mutationGenBeforeSync = localMutationGeneration
        let externalMutationBeforeSync = appGroup.externalMutationMillis()
        let pendingPurgedBeforeSync = (try? await repo.pendingPurged()) ?? []
        let localHasChanges =
            preferences.hasLocalChangesSinceSync
            || !pendingPurgedBeforeSync.isEmpty
            || externalMutationBeforeSync > preferences.lastSyncedExternalMutationMillis

        do {
            let outcome = try await client.sync(
                config: config,
                localProvider: {
                    let snap = await repo.snapshot
                    let purged = try await repo.pendingPurged()
                    return (snap, purged)
                },
                onApplyRemote: { [weak self] merge in
                    guard let self else { return }
                    await self.setApplyingRemote(true)
                    defer {
                        Task { @MainActor [weak self] in
                            self?.applyingRemote = false
                        }
                    }
                    if merge.discardPristineLocal {
                        try await repo.discardAllLocal()
                    }
                    if !merge.toApplyLocally.isEmpty {
                        _ = try await repo.applyRemote(merge.toApplyLocally)
                    }
                    let updated = await repo.snapshot
                    await self.notifyRemoteApplied(updated)
                },
                shouldWriteRemoteBackup: shouldWriteBackup,
                knownEtag: preferences.lastRemoteEtag,
                localHasChanges: localHasChanges
            )

            let purgedAfter = (try? await repo.pendingPurged()) ?? []
            if !purgedAfter.isEmpty {
                try? await repo.clearPurged(ids: purgedAfter.map(\.id))
            }

            var next = preferences
            next.lastSyncedAtMillis = outcome.syncedAt
            if outcome.remoteBackupCreated {
                next.lastBackupAtMillis = outcome.syncedAt
            }
            next.lastPulledCount = outcome.mergeResult.pulledCount
            next.lastPushedCount = outcome.mergeResult.pushedCount
            next.lastConflictCount = outcome.mergeResult.conflictCount
            next.lastRemoteEtag = outcome.etag
            next.hasLocalChangesSinceSync = localMutationGeneration != mutationGenBeforeSync
            next.lastSyncedExternalMutationMillis = max(
                next.lastSyncedExternalMutationMillis,
                externalMutationBeforeSync
            )
            next.consecutiveFailures = 0
            next.nextRetryAfterMillis = 0
            preferences = next
            WebDavSyncStorageKeys.savePreferences(next, to: appGroup.userDefaults)
            lastError = nil
            let mergedSnapshot = outcome.mergeResult.mergedSnapshot
            let isIdle =
                outcome.mergeResult.pulledCount == 0
                && outcome.mergeResult.pushedCount == 0
                && outcome.mergeResult.conflictCount == 0
                && !outcome.mergeResult.discardPristineLocal
            let referenced = AttachmentRefs.referencedFileNames(in: mergedSnapshot, includeDeleted: false)
            let attachmentsDir = TodoAttachmentStore.directoryURL()
            let needsAttachmentSync: Bool
            if isIdle {
                needsAttachmentSync = referenced.contains {
                    !AttachmentFileStore.fileExists(fileName: $0, in: attachmentsDir)
                }
            } else {
                needsAttachmentSync =
                    !referenced.isEmpty
                    || outcome.mergeResult.pulledCount > 0
                    || outcome.mergeResult.pushedCount > 0
            }
            if needsAttachmentSync {
                scheduleBackgroundAttachmentSync(config: config, snapshot: mergedSnapshot)
            }
            return outcome
        } catch is CancellationError {
            return nil
        } catch {
            if !manual {
                var next = preferences
                let failureMillis = Int64(Date().timeIntervalSince1970 * 1000)
                let failureState = WebDavSyncGate.nextFailureState(
                    consecutiveFailures: next.consecutiveFailures,
                    nowMillis: failureMillis
                )
                next.consecutiveFailures = failureState.consecutiveFailures
                next.nextRetryAfterMillis = failureState.nextRetryAfterMillis
                preferences = next
                WebDavSyncStorageKeys.savePreferences(next, to: appGroup.userDefaults)
            }
            lastError = Self.mapError(error)
            await errorLog.record(source: "WebDavSync.Sync", error: error)
            return nil
        }
    }

    /// Runs encrypted attachment upload/download/orphan-cleanup in the background after snapshot sync
    /// so timetable rendering and initial snapshot sync are never blocked by large binaries.
    private func scheduleBackgroundAttachmentSync(config: WebDavConfig, snapshot: AppSnapshot) {
        guard let passphrase = config.passphrase, !passphrase.isEmpty else { return }
        let client = self.client
        let attachmentsDir = TodoAttachmentStore.directoryURL()
        attachmentSyncTask?.cancel()
        attachmentSyncTask = Task.detached(priority: .utility) {
            _ = try? await client.syncAttachments(
                config,
                snapshot: snapshot,
                hasLocal: { AttachmentFileStore.fileExists(fileName: $0, in: attachmentsDir) },
                readLocal: { AttachmentFileStore.readData(fileName: $0, in: attachmentsDir) },
                writeLocal: { AttachmentFileStore.writeData($1, fileName: $0, in: attachmentsDir) }
            )
        }
    }

    /// Lazily downloads a single encrypted attachment binary from WebDAV when missing locally.
    public func ensureAttachmentDownloaded(fileName: String) async -> Bool {
        let attachmentsDir = TodoAttachmentStore.directoryURL()
        if AttachmentFileStore.fileExists(fileName: fileName, in: attachmentsDir) {
            return true
        }
        guard let config = await buildActiveConfig(),
            let passphrase = config.passphrase,
            !passphrase.isEmpty
        else {
            return false
        }
        let client = self.client
        return await Task.detached(priority: .userInitiated) {
            guard let plain = try? await client.downloadAttachment(config, fileName: fileName), !plain.isEmpty else {
                return false
            }
            return AttachmentFileStore.writeData(plain, fileName: fileName, in: attachmentsDir)
        }.value
    }

    public func refreshRemoteBackups() async {
        guard !isLoadingBackups else { return }
        guard let config = await buildActiveConfig() else {
            remoteBackups = []
            return
        }
        isLoadingBackups = true
        lastError = nil
        defer { isLoadingBackups = false }
        do {
            remoteBackups = try await client.listRemoteBackups(config)
        } catch {
            lastError = Self.mapError(error)
            await errorLog.record(source: "WebDavSync.ListBackups", error: error)
        }
    }

    @discardableResult
    public func restoreRemoteBackup(_ backup: RemoteBackupInfo) async -> Bool {
        guard !isRestoringBackup, !isSyncing else { return false }
        guard let config = await buildActiveConfig() else {
            lastError = MappedGokeError(
                message: "请先填写完整的 WebDAV 服务器地址、账号与密码",
                diagnosticDetail: "Missing WebDAV credentials in Keychain"
            )
            return false
        }
        debounceTask?.cancel()
        debounceTask = nil
        isRestoringBackup = true
        lastError = nil
        defer { isRestoringBackup = false }

        do {
            let externalMutationAtRestore = appGroup.externalMutationMillis()
            let outcome = try await client.restoreRemoteBackup(
                config,
                fileName: backup.fileName,
                repository: repository,
                backupsDirectory: appGroup.backupsDirectoryURL,
                onReplacingLocal: { [weak self] replace in
                    guard let self else {
                        try await replace()
                        return
                    }
                    await self.setApplyingRemote(true)
                    do {
                        try await replace()
                        await self.setApplyingRemote(false)
                    } catch {
                        await self.setApplyingRemote(false)
                        throw error
                    }
                }
            )
            onRemoteApplied?(outcome.snapshot)

            var next = preferences
            next.lastSyncedAtMillis = outcome.restoredAt
            next.lastPulledCount = outcome.restoredRecordCount
            next.lastPushedCount = 0
            next.lastConflictCount = 0
            next.lastRemoteEtag = outcome.pushedEtag
            next.hasLocalChangesSinceSync = false
            next.lastSyncedExternalMutationMillis = max(
                next.lastSyncedExternalMutationMillis,
                externalMutationAtRestore
            )
            next.consecutiveFailures = 0
            next.nextRetryAfterMillis = 0
            preferences = next
            WebDavSyncStorageKeys.savePreferences(next, to: appGroup.userDefaults)
            return true
        } catch {
            lastError = Self.mapError(error)
            await errorLog.record(source: "WebDavSync.RestoreBackup", error: error)
            return false
        }
    }

    /// Disconnects WebDAV sync and immediately removes stored credentials from `KeychainStore`.
    /// Local SQLite data and remote WebDAV files are preserved untouched.
    public func disconnect() async {
        debounceTask?.cancel()
        debounceTask = nil
        try? await keychain.delete(.webDavPassword)
        try? await keychain.delete(.webDavPassphrase)
        hasStoredPassword = false
        hasStoredPassphrase = false
        remoteBackups = []
        lastError = nil

        let cleared = WebDavSyncPreferences()
        preferences = cleared
        WebDavSyncStorageKeys.savePreferences(cleared, to: appGroup.userDefaults)
        await repository.setTrackPurges(false)
    }

    public func clearError() {
        lastError = nil
    }

    // MARK: - Background Sync Helper (Non-MainActor)

    /// Executes a standalone WebDAV sync cycle for `BackgroundRefreshOrchestrator` without
    /// requiring `@MainActor` UI state. Returns `true` if sync succeeded or was skipped.
    public nonisolated static func runBackgroundSync(
        repository: RepositoryActor,
        keychain: KeychainStore,
        appGroup: AppGroupContainer,
        errorLog: GokeErrorLog
    ) async -> Bool {
        let prefs = WebDavSyncStorageKeys.loadPreferences(from: appGroup.userDefaults)
        guard prefs.enabled, prefs.autoSync, prefs.isConfigured else { return true }
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let perf = GokePerformancePolicy.current()
        let decision = WebDavSyncGate.evaluate(
            trigger: .automaticBackground,
            lastSyncedAtMillis: prefs.lastSyncedAtMillis,
            nextRetryAfterMillis: prefs.nextRetryAfterMillis,
            nowMillis: nowMillis,
            isLowPowerModeEnabled: perf.isLowPowerModeEnabled,
            isThermallyThrottled: perf.isThermallyThrottled
        )
        guard decision.isAllowed else { return true }
        guard let password = (try? await keychain.get(.webDavPassword)) ?? nil, !password.isEmpty else {
            return true
        }
        let passphrase = (try? await keychain.get(.webDavPassphrase)) ?? nil
        let config = WebDavConfig(
            serverUrl: prefs.serverUrl,
            username: prefs.username,
            password: password,
            remotePath: prefs.remotePath,
            passphrase: passphrase?.isEmpty == true ? nil : passphrase,
            allowInsecureHttp: prefs.allowInsecureHttp,
            remoteBackupKeep: prefs.remoteBackupKeep
        )
        let shouldWriteBackup =
            config.remoteBackupKeep > 0
            && (nowMillis - prefs.lastBackupAtMillis >= remoteBackupIntervalMillis)

        let transport = URLSessionWebDavTransport.background()
        defer { transport.invalidate() }
        let client = WebDavClient(transport: transport)
        let externalMutationBeforeSync = appGroup.externalMutationMillis()
        let pendingPurgedBeforeSync = (try? await repository.pendingPurged()) ?? []
        let localHasChanges =
            prefs.hasLocalChangesSinceSync
            || !pendingPurgedBeforeSync.isEmpty
            || externalMutationBeforeSync > prefs.lastSyncedExternalMutationMillis
        do {
            let outcome = try await client.sync(
                config: config,
                localProvider: {
                    let snap = try await repository.load()
                    let purged = try await repository.pendingPurged()
                    return (snap, purged)
                },
                onApplyRemote: { merge in
                    if merge.discardPristineLocal {
                        try await repository.discardAllLocal()
                    }
                    if !merge.toApplyLocally.isEmpty {
                        _ = try await repository.applyRemote(merge.toApplyLocally)
                    }
                },
                shouldWriteRemoteBackup: shouldWriteBackup,
                knownEtag: prefs.lastRemoteEtag,
                localHasChanges: localHasChanges
            )
            let purgedAfter = (try? await repository.pendingPurged()) ?? []
            if !purgedAfter.isEmpty {
                try? await repository.clearPurged(ids: purgedAfter.map(\.id))
            }
            var updated = prefs
            updated.lastSyncedAtMillis = outcome.syncedAt
            if outcome.remoteBackupCreated {
                updated.lastBackupAtMillis = outcome.syncedAt
            }
            updated.lastPulledCount = outcome.mergeResult.pulledCount
            updated.lastPushedCount = outcome.mergeResult.pushedCount
            updated.lastConflictCount = outcome.mergeResult.conflictCount
            updated.lastRemoteEtag = outcome.etag
            updated.hasLocalChangesSinceSync = false
            updated.lastSyncedExternalMutationMillis = max(
                updated.lastSyncedExternalMutationMillis,
                externalMutationBeforeSync
            )
            updated.consecutiveFailures = 0
            updated.nextRetryAfterMillis = 0
            WebDavSyncStorageKeys.savePreferences(updated, to: appGroup.userDefaults)
            return true
        } catch is CancellationError {
            return false
        } catch {
            var updated = prefs
            let failureMillis = Int64(Date().timeIntervalSince1970 * 1000)
            let failureState = WebDavSyncGate.nextFailureState(
                consecutiveFailures: updated.consecutiveFailures,
                nowMillis: failureMillis
            )
            updated.consecutiveFailures = failureState.consecutiveFailures
            updated.nextRetryAfterMillis = failureState.nextRetryAfterMillis
            WebDavSyncStorageKeys.savePreferences(updated, to: appGroup.userDefaults)
            await errorLog.record(source: "WebDavSync.Background", error: error)
            return false
        }
    }

    // MARK: - Helpers

    private func refreshPreferencesFromStorage() {
        let latest = WebDavSyncStorageKeys.loadPreferences(from: appGroup.userDefaults)
        if latest != preferences {
            preferences = latest
        }
    }

    private func buildActiveConfig() async -> WebDavConfig? {
        guard preferences.isConfigured else { return nil }
        guard let password = (try? await keychain.get(.webDavPassword)) ?? nil, !password.isEmpty else {
            return nil
        }
        let passphrase = (try? await keychain.get(.webDavPassphrase)) ?? nil
        return WebDavConfig(
            serverUrl: preferences.serverUrl,
            username: preferences.username,
            password: password,
            remotePath: preferences.remotePath,
            passphrase: passphrase?.isEmpty == true ? nil : passphrase,
            allowInsecureHttp: preferences.allowInsecureHttp,
            remoteBackupKeep: preferences.remoteBackupKeep
        )
    }

    private static func mapError(_ error: any Error) -> MappedGokeError {
        if let rollbackError = error as? WebDavRollbackError {
            return MappedGokeError(
                message: rollbackError.localizedDescription,
                diagnosticDetail: String(describing: rollbackError)
            )
        }
        if let webDavError = error as? WebDavError {
            return MappedGokeError(
                message: webDavError.localizedDescription,
                diagnosticDetail: String(describing: webDavError)
            )
        }
        if let cryptoError = error as? SyncCryptoError {
            return MappedGokeError(
                message: cryptoError.localizedDescription,
                diagnosticDetail: String(describing: cryptoError)
            )
        }
        return GokeErrorMapper.map(error, fallback: "WebDAV 同步失败，请稍后重试")
    }
}
