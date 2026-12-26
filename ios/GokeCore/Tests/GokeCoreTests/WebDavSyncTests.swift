import Foundation
import GokeCore
import GokeCoreModel
import Testing

@Suite("WebDAV Encrypted Snapshot Sync")
struct WebDavSyncTests {
    private static func makeSampleTask(
        id: String = "t1",
        title: String = "高数作业",
        done: Bool = false,
        updatedAt: Int64 = 1000,
        deletedAt: Int64? = nil
    ) -> GokeTask {
        GokeTask(
            id: id,
            title: title,
            done: done,
            updatedAt: updatedAt,
            deletedAt: deletedAt
        )
    }

    private static func makeSampleSemester(
        id: String = "sem-1",
        name: String = "2026 春季学期",
        updatedAt: Int64 = 1000,
        deletedAt: Int64? = nil
    ) -> Semester {
        Semester(
            id: id,
            name: name,
            week1Monday: LocalDate(year: 2026, month: 3, day: 2),
            totalWeeks: 18,
            isCurrent: true,
            updatedAt: updatedAt,
            deletedAt: deletedAt
        )
    }

    @Test("AES-256-GCM encryption hides plaintext and round-trips ExportBundle")
    func encryptedRoundTrip() throws {
        let task = Self.makeSampleTask(title: "绝密实验报告")
        let bundle = ExportBundle(
            exportedAt: 1_700_000_000_000,
            snapshot: AppSnapshot(tasks: [task])
        )
        let encoded = try SyncCrypto.encodeBundle(
            bundle,
            passphrase: "correct horse battery staple",
            iterations: 10_000
        )
        let wireText = String(decoding: encoded, as: UTF8.self)
        #expect(wireText.contains("\"format\":\"goke-webdav-sync\""))
        #expect(wireText.contains("\"encrypted\":true"))
        #expect(!wireText.contains("绝密实验报告"))

        let decoded = try SyncCrypto.decodeBundle(encoded, passphrase: "correct horse battery staple")
        #expect(decoded.snapshot.tasks == [task])

        #expect(throws: SyncCryptoError.wrongPassphraseOrCorrupted) {
            _ = try SyncCrypto.decodeBundle(encoded, passphrase: "wrong-passphrase")
        }
        #expect(throws: SyncCryptoError.passphraseRequired) {
            _ = try SyncCrypto.decodeBundle(encoded, passphrase: nil)
        }
        #expect(throws: SyncCryptoError.passphraseRequired) {
            _ = try SyncCrypto.decodeBundle(encoded, passphrase: "")
        }
    }

    @Test("Cross-platform PBKDF2 + AES-256-GCM test vector matches Android byte-for-byte")
    func crossPlatformCryptoVector() throws {
        let passphrase = "goke-vector-pass"
        let salt = Data((0..<16).map { UInt8($0) })
        let nonce = Data((0..<12).map { UInt8(0xA0 + $0) })
        let plaintext = Data("{\"app\":\"goke\",\"version\":1,\"exportedAt\":1700000000000,\"snapshot\":{}}".utf8)
        let expectedKeyHex = "ea097b93e343c4def5f5a959af8c8ca4d4d4da431c73c9ba6b925ef6d768c8dc"
        let expectedCiphertextB64 =
            "oc72GkOt22d61+O7Dq5MWXrVL4TBbJuAdx37A1ZeOMGZwdnHKXVV68KRMLncjy99qLS1o7dpNEejOFqHXx+4vyc7CBvwA4HbBPPs/iY/GCO4yJU="

        let derived = SyncCrypto.deriveKey(
            passphrase: passphrase,
            salt: salt,
            iterations: 10_000
        )
        let derivedHex = derived.map { String(format: "%02x", $0) }.joined()
        #expect(derivedHex == expectedKeyHex)

        let envelope = try SyncCrypto.encryptBytes(
            plaintext: plaintext,
            passphrase: passphrase,
            salt: salt,
            nonce: nonce,
            iterations: 10_000
        )
        #expect(envelope.ciphertext == expectedCiphertextB64)

        let decrypted = try SyncCrypto.decryptBytes(envelope: envelope, passphrase: passphrase)
        #expect(decrypted == plaintext)
    }

    @Test("Unencrypted ExportBundle decodes directly when no passphrase is configured")
    func plaintextFallbackRoundTrip() throws {
        let bundle = ExportBundle(
            exportedAt: 1_700_000_000_000,
            snapshot: AppSnapshot(tasks: [Self.makeSampleTask(title: "普通任务")])
        )
        let encoded = try SyncCrypto.encodeBundle(bundle, passphrase: nil)
        let decoded = try SyncCrypto.decodeBundle(encoded, passphrase: nil)
        #expect(decoded.snapshot.tasks.first?.title == "普通任务")
    }

    @Test("LWW merge preserves newer records, soft-deletes, and purged tombstones")
    func lwwMergeWithTombstones() {
        let sharedOld = Self.makeSampleTask(id: "t-shared", title: "旧标题", updatedAt: 1000)
        let sharedNew = Self.makeSampleTask(id: "t-shared", title: "远端新标题", updatedAt: 2000)

        let localOnly = Self.makeSampleTask(id: "t-local", title: "本地新增", updatedAt: 1500)
        let remoteOnly = Self.makeSampleTask(id: "t-remote", title: "远端新增", updatedAt: 1600)

        let tieLive = Self.makeSampleTask(id: "t-tie", title: "同时间", updatedAt: 3000, deletedAt: nil)
        let tieDeleted = Self.makeSampleTask(id: "t-tie", title: "同时间", updatedAt: 3000, deletedAt: 3000)

        let purgedTombstone = Self.makeSampleTask(id: "t-purged", title: "彻底删除", updatedAt: 4000, deletedAt: 4000)
        let staleRemotePurged = Self.makeSampleTask(id: "t-purged", title: "彻底删除", updatedAt: 3500, deletedAt: nil)

        let local = AppSnapshot(
            semesters: [Self.makeSampleSemester()],
            tasks: [sharedOld, localOnly, tieLive]
        )
        let remote = AppSnapshot(
            semesters: [Self.makeSampleSemester()],
            tasks: [sharedNew, remoteOnly, tieDeleted, staleRemotePurged]
        )

        let result = SnapshotMerger.merge(
            local: local,
            remote: remote,
            localPurged: [.task(purgedTombstone)]
        )

        #expect(result.pulledCount == 3)  // sharedNew, remoteOnly, tieDeleted
        #expect(result.pushedCount == 2)  // localOnly, purgedTombstone
        #expect(result.conflictCount == 3)  // t-shared, t-tie, t-purged
        #expect(result.remoteNeedsUpdate)
        #expect(!result.discardPristineLocal)

        let mergedById = Dictionary(uniqueKeysWithValues: result.mergedSnapshot.tasks.map { ($0.id, $0) })
        #expect(mergedById["t-shared"]?.title == "远端新标题")
        #expect(mergedById["t-local"]?.title == "本地新增")
        #expect(mergedById["t-remote"]?.title == "远端新增")
        #expect(mergedById["t-tie"]?.deletedAt == 3000)
        #expect(mergedById["t-purged"]?.deletedAt == 4000)
    }

    @Test("Pristine default install adopts remote snapshot cleanly without duplicating default semester")
    func pristineInstallAdoptsRemote() {
        let defaultSem = Self.makeSampleSemester(id: "local-default", updatedAt: 9999)
        let remoteSem = Self.makeSampleSemester(id: "remote-sem", name: "远端学期", updatedAt: 1000)
        let remoteTask = Self.makeSampleTask(id: "remote-task", title: "远端任务", updatedAt: 1000)

        let result = SnapshotMerger.merge(
            local: AppSnapshot(semesters: [defaultSem]),
            remote: AppSnapshot(semesters: [remoteSem], tasks: [remoteTask])
        )
        #expect(result.discardPristineLocal)
        #expect(!result.remoteNeedsUpdate)
        #expect(result.mergedSnapshot.semesters.map(\.id) == ["remote-sem"])
        #expect(result.mergedSnapshot.tasks.map(\.id) == ["remote-task"])
    }

    @Test("HTTP 412 conflict retries fetch-merge-PUT and preserves both devices' changes")
    func conflictRetryOn412() async throws {
        let server = InMemoryWebDavServer()
        let config = WebDavConfig(
            serverUrl: "https://dav.example.com",
            username: "alice",
            password: "secret",
            remotePath: "/goke-sync",
            passphrase: "e2e-password"
        )
        let client = WebDavClient(transport: server, clock: { 5000 })

        // Seed remote with Device B's initial snapshot (ETag v1).
        let seedBundle = ExportBundle(
            exportedAt: 1000,
            snapshot: AppSnapshot(
                semesters: [Self.makeSampleSemester()],
                tasks: [Self.makeSampleTask(id: "b-1", title: "设备B任务1", updatedAt: 1000)]
            )
        )
        let seedPayload = try SyncCrypto.encodeBundle(seedBundle, passphrase: config.passphrase, iterations: 10_000)
        await server.seedFile(
            url: "https://dav.example.com/goke-sync/goke-sync.json",
            body: seedPayload,
            etag: "\"v1\""
        )

        // Simulate concurrent Device B write right before Device A's first PUT.
        let concurrentBundle = ExportBundle(
            exportedAt: 2000,
            snapshot: AppSnapshot(
                semesters: [Self.makeSampleSemester()],
                tasks: [
                    Self.makeSampleTask(id: "b-1", title: "设备B任务1", updatedAt: 1000),
                    Self.makeSampleTask(id: "b-2", title: "设备B并发任务2", updatedAt: 2000),
                ]
            )
        )
        let concurrentPayload = try SyncCrypto.encodeBundle(
            concurrentBundle,
            passphrase: config.passphrase,
            iterations: 10_000
        )
        await server.injectConflictOnce(
            url: "https://dav.example.com/goke-sync/goke-sync.json",
            replacementBody: concurrentPayload,
            replacementEtag: "\"v2\""
        )

        let localSnap = AppSnapshot(
            semesters: [Self.makeSampleSemester()],
            tasks: [Self.makeSampleTask(id: "a-1", title: "设备A任务1", updatedAt: 1800)]
        )
        let appliedBox = AppliedRecordsBox()
        let outcome = try await client.sync(
            config: config,
            localProvider: { (localSnap, []) },
            onApplyRemote: { merge in
                await appliedBox.record(merge.toApplyLocally)
            }
        )

        let ids = Set(outcome.mergeResult.mergedSnapshot.tasks.map(\.id))
        #expect(ids == Set(["a-1", "b-1", "b-2"]))
        let appliedIds = Set((await appliedBox.records).map(\.id))
        #expect(appliedIds.contains("b-2"))
    }

    @Test("HTTPS is enforced by default; LAN HTTP requires explicit opt-in")
    func httpsGuard() throws {
        let client = WebDavClient(transport: InMemoryWebDavServer())
        let httpConfig = WebDavConfig(
            serverUrl: "http://192.168.1.10:8080/dav",
            username: "u",
            password: "p",
            allowInsecureHttp: false
        )
        #expect(throws: WebDavError.insecureHttpNotAllowed) {
            _ = try client.resolveFolderUrl(httpConfig)
        }
        var optInConfig = httpConfig
        optInConfig.allowInsecureHttp = true
        let resolved = try client.resolveFolderUrl(optInConfig)
        #expect(resolved == "http://192.168.1.10:8080/dav/goke-sync/")
    }

    @Test("Test connection validates folder creation and rolling backups prune old snapshots")
    func testConnectionAndRollingBackupPruning() async throws {
        let server = InMemoryWebDavServer()
        let config = WebDavConfig(
            serverUrl: "https://dav.example.com",
            username: "alice",
            password: "secret",
            remotePath: "/goke-sync",
            passphrase: "pw",
            remoteBackupKeep: 2
        )
        let clockBox = ClockBox(initial: 1_700_000_000_000)
        let client = WebDavClient(transport: server, clock: { clockBox.next() })

        try await client.testConnection(config)

        for i in 1...3 {
            let snap = AppSnapshot(
                semesters: [Self.makeSampleSemester()],
                tasks: [Self.makeSampleTask(id: "t-\(i)", title: "任务\(i)", updatedAt: Int64(i * 1000))]
            )
            _ = try await client.sync(
                config: config,
                localProvider: { (snap, []) },
                onApplyRemote: { _ in },
                shouldWriteRemoteBackup: true
            )
        }

        let backups = try await client.listRemoteBackups(config)
        #expect(backups.count == 2)
        let latestBundle = try await client.fetchRemoteBackup(config, fileName: backups[0].fileName)
        #expect(latestBundle.snapshot.tasks.contains(where: { $0.id == "t-3" }))
    }

    @Test("RepositoryActor.applyRemote merges newer records and tracks purge tombstones")
    func repositoryActorApplyRemoteAndPurged() async throws {
        let store = try SQLiteStore(path: ":memory:")
        let repo = RepositoryActor(store: store, clock: { 2000 })
        _ = try await repo.load()
        await repo.setTrackPurges(true)

        let t1 = Self.makeSampleTask(id: "t1", title: "本地旧", updatedAt: 1000)
        _ = try await repo.commit(
            ChangeSet(description: "add", source: .MANUAL, createdAt: 1000, changes: [.add(after: .task(t1))])
        )

        let remoteNewer = Self.makeSampleTask(id: "t1", title: "远端新", updatedAt: 3000)
        let remoteAdded = Self.makeSampleTask(id: "t2", title: "远端新增", updatedAt: 2500)
        let applied = try await repo.applyRemote([.task(remoteNewer), .task(remoteAdded)])
        #expect(applied == 2)

        let snap = await repo.snapshot
        #expect(snap.tasks.first(where: { $0.id == "t1" })?.title == "远端新")
        #expect(snap.tasks.first(where: { $0.id == "t2" })?.title == "远端新增")

        let deletedRemoteAdded = Self.makeSampleTask(id: "t2", title: "远端新增", updatedAt: 2600, deletedAt: 2600)
        _ = try await repo.applyRemote([.task(deletedRemoteAdded)])
        try await repo.purge([.task(deletedRemoteAdded)])
        let purged = try await repo.pendingPurged()
        #expect(purged.contains(where: { $0.id == "t2" && $0.deletedAt != nil }))

        try await repo.clearPurged(ids: ["t2"])
        let afterClear = try await repo.pendingPurged()
        #expect(afterClear.isEmpty)
    }

    @Test("WebDavSyncGate enforces foreground and background cooldowns while allowing debounced local edits")
    func syncGateCooldownBehavior() {
        let policy = WebDavSyncGatePolicy(
            foregroundCooldownMillis: 5 * 60 * 1000,
            backgroundCooldownMillis: 15 * 60 * 1000,
            baseBackoffMillis: 2 * 60 * 1000,
            maxBackoffMillis: 6 * 60 * 60 * 1000
        )
        let lastSync: Int64 = 1_000_000

        let fgTooSoon = WebDavSyncGate.evaluate(
            trigger: .automaticForeground,
            lastSyncedAtMillis: lastSync,
            nextRetryAfterMillis: 0,
            nowMillis: lastSync + 60_000,
            isLowPowerModeEnabled: false,
            isThermallyThrottled: false,
            policy: policy
        )
        #expect(fgTooSoon == .deferCooldown(remainingMillis: 4 * 60 * 1000))
        #expect(!fgTooSoon.isAllowed)

        let fgReady = WebDavSyncGate.evaluate(
            trigger: .automaticForeground,
            lastSyncedAtMillis: lastSync,
            nextRetryAfterMillis: 0,
            nowMillis: lastSync + 5 * 60 * 1000,
            isLowPowerModeEnabled: false,
            isThermallyThrottled: false,
            policy: policy
        )
        #expect(fgReady == .allow)

        let bgTooSoon = WebDavSyncGate.evaluate(
            trigger: .automaticBackground,
            lastSyncedAtMillis: lastSync,
            nextRetryAfterMillis: 0,
            nowMillis: lastSync + 10 * 60 * 1000,
            isLowPowerModeEnabled: false,
            isThermallyThrottled: false,
            policy: policy
        )
        #expect(bgTooSoon == .deferCooldown(remainingMillis: 5 * 60 * 1000))

        let bgReady = WebDavSyncGate.evaluate(
            trigger: .automaticBackground,
            lastSyncedAtMillis: lastSync,
            nextRetryAfterMillis: 0,
            nowMillis: lastSync + 15 * 60 * 1000,
            isLowPowerModeEnabled: false,
            isThermallyThrottled: false,
            policy: policy
        )
        #expect(bgReady == .allow)

        // Local debounced edits sync promptly even immediately after a recent sync.
        let debouncedEdit = WebDavSyncGate.evaluate(
            trigger: .debouncedLocalEdit,
            lastSyncedAtMillis: lastSync,
            nextRetryAfterMillis: 0,
            nowMillis: lastSync + 1_000,
            isLowPowerModeEnabled: false,
            isThermallyThrottled: false,
            policy: policy
        )
        #expect(debouncedEdit == .allow)

        // Clock moving backwards does not permanently block sync.
        let clockSkew = WebDavSyncGate.evaluate(
            trigger: .automaticForeground,
            lastSyncedAtMillis: lastSync,
            nextRetryAfterMillis: 0,
            nowMillis: lastSync - 10_000,
            isLowPowerModeEnabled: false,
            isThermallyThrottled: false,
            policy: policy
        )
        #expect(clockSkew == .allow)
    }

    @Test("WebDavSyncGate defers automatic and debounced sync under Low Power Mode and thermal throttling")
    func syncGatePowerAndThermalDeferral() {
        let triggers: [WebDavSyncTrigger] = [.automaticForeground, .automaticBackground, .debouncedLocalEdit]
        for trigger in triggers {
            let lowPower = WebDavSyncGate.evaluate(
                trigger: trigger,
                lastSyncedAtMillis: 0,
                nextRetryAfterMillis: 0,
                nowMillis: 1_000_000,
                isLowPowerModeEnabled: true,
                isThermallyThrottled: false
            )
            #expect(lowPower == .deferLowPower)

            let thermal = WebDavSyncGate.evaluate(
                trigger: trigger,
                lastSyncedAtMillis: 0,
                nextRetryAfterMillis: 0,
                nowMillis: 1_000_000,
                isLowPowerModeEnabled: false,
                isThermallyThrottled: true
            )
            #expect(thermal == .deferThermal)
        }
    }

    @Test("WebDavSyncGate applies capped exponential failure backoff and allows sync after retry window or reset")
    func syncGateExponentialBackoffAndReset() {
        let policy = WebDavSyncGatePolicy(
            foregroundCooldownMillis: 5 * 60 * 1000,
            backgroundCooldownMillis: 15 * 60 * 1000,
            baseBackoffMillis: 2 * 60 * 1000,
            maxBackoffMillis: 6 * 60 * 60 * 1000
        )
        let t0: Int64 = 10_000_000

        let f1 = WebDavSyncGate.nextFailureState(consecutiveFailures: 0, nowMillis: t0, policy: policy)
        #expect(f1.consecutiveFailures == 1)
        #expect(f1.nextRetryAfterMillis == t0 + 2 * 60 * 1000)

        let f2 = WebDavSyncGate.nextFailureState(
            consecutiveFailures: f1.consecutiveFailures,
            nowMillis: t0,
            policy: policy
        )
        #expect(f2.consecutiveFailures == 2)
        #expect(f2.nextRetryAfterMillis == t0 + 4 * 60 * 1000)

        let f3 = WebDavSyncGate.nextFailureState(
            consecutiveFailures: f2.consecutiveFailures,
            nowMillis: t0,
            policy: policy
        )
        #expect(f3.consecutiveFailures == 3)
        #expect(f3.nextRetryAfterMillis == t0 + 8 * 60 * 1000)

        // Large failure counts cap cleanly at maxBackoffMillis without integer overflow.
        let capped = WebDavSyncGate.nextFailureState(consecutiveFailures: 50, nowMillis: t0, policy: policy)
        #expect(capped.consecutiveFailures == 51)
        #expect(capped.nextRetryAfterMillis == t0 + policy.maxBackoffMillis)

        // Automatic and debounced triggers defer while inside the backoff window.
        for trigger in [WebDavSyncTrigger.automaticForeground, .automaticBackground, .debouncedLocalEdit] {
            let deferred = WebDavSyncGate.evaluate(
                trigger: trigger,
                lastSyncedAtMillis: 0,
                nextRetryAfterMillis: f2.nextRetryAfterMillis,
                nowMillis: f2.nextRetryAfterMillis - 1,
                isLowPowerModeEnabled: false,
                isThermallyThrottled: false,
                policy: policy
            )
            #expect(deferred == .deferBackoff(retryAfterMillis: f2.nextRetryAfterMillis))
        }

        // Once the retry window elapses, automatic sync is allowed again.
        let afterWindow = WebDavSyncGate.evaluate(
            trigger: .automaticBackground,
            lastSyncedAtMillis: 0,
            nextRetryAfterMillis: f2.nextRetryAfterMillis,
            nowMillis: f2.nextRetryAfterMillis,
            isLowPowerModeEnabled: false,
            isThermallyThrottled: false,
            policy: policy
        )
        #expect(afterWindow == .allow)

        // Resetting failure state (e.g., on success, saveConfiguration, or disconnect) immediately re-enables sync.
        let afterReset = WebDavSyncGate.evaluate(
            trigger: .automaticForeground,
            lastSyncedAtMillis: 0,
            nextRetryAfterMillis: 0,
            nowMillis: t0 + 1_000,
            isLowPowerModeEnabled: false,
            isThermallyThrottled: false,
            policy: policy
        )
        #expect(afterReset == .allow)
    }

    @Test("WebDavSyncGate always allows manual sync regardless of cooldown, power, thermal, or backoff")
    func syncGateManualBypass() {
        let now: Int64 = 5_000_000
        let decision = WebDavSyncGate.evaluate(
            trigger: .manual,
            lastSyncedAtMillis: now - 500,
            nextRetryAfterMillis: now + 3_600_000,
            nowMillis: now,
            isLowPowerModeEnabled: true,
            isThermallyThrottled: true
        )
        #expect(decision == .allow)
    }

    @Test("URLSessionWebDavTransport configures background limits and invalidates idempotently")
    func backgroundTransportTimeoutsAndInvalidation() async {
        let defaultTransport = URLSessionWebDavTransport()
        #expect(defaultTransport.requestTimeoutSeconds == 30)
        #expect(defaultTransport.resourceTimeoutSeconds == 60)
        #expect(defaultTransport.allowsConstrainedNetworkAccess)
        #expect(!defaultTransport.isInvalidated)
        defaultTransport.close()
        #expect(defaultTransport.isInvalidated)

        let bgTransport = URLSessionWebDavTransport.background()
        #expect(bgTransport.requestTimeoutSeconds == 15)
        #expect(bgTransport.resourceTimeoutSeconds == 30)
        #expect(!bgTransport.allowsConstrainedNetworkAccess)
        #expect(!bgTransport.isInvalidated)

        bgTransport.invalidate()
        #expect(bgTransport.isInvalidated)
        // Repeated invalidation must be a safe no-op.
        bgTransport.invalidate()
        #expect(bgTransport.isInvalidated)

        do {
            _ = try await bgTransport.execute(
                WebDavHttpRequest(method: "GET", url: "https://dav.example.com/goke-sync/goke-sync.json")
            )
            Issue.record("Expected invalidated transport to throw WebDavError.networkError")
        } catch let error as WebDavError {
            if case .networkError = error {
                // Expected.
            } else {
                Issue.record("Unexpected WebDavError case: \(error)")
            }
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }

        weak var weakTransport: URLSessionWebDavTransport?
        do {
            let scoped = URLSessionWebDavTransport.background()
            weakTransport = scoped
            #expect(!scoped.isInvalidated)
        }
        #expect(weakTransport == nil)
    }
}

// MARK: - Test Doubles

private final class ClockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Int64

    init(initial: Int64) {
        self.current = initial
    }

    func next() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        current += 60_000
        return current
    }
}

private actor AppliedRecordsBox {
    var records: [Record] = []

    func record(_ items: [Record]) {
        records.append(contentsOf: items)
    }
}

private actor InMemoryWebDavServer: WebDavTransport {
    struct StoredFile {
        var body: Data
        var etag: String
    }

    private var collections: Set<String> = ["https://dav.example.com/"]
    private var files: [String: StoredFile] = [:]
    private var etagSeq = 1
    private var pendingConflict: (url: String, body: Data, etag: String)?

    func seedFile(url: String, body: Data, etag: String) {
        collections.insert("https://dav.example.com/goke-sync/")
        files[url] = StoredFile(body: body, etag: etag)
    }

    func injectConflictOnce(url: String, replacementBody: Data, replacementEtag: String) {
        pendingConflict = (url, replacementBody, replacementEtag)
    }

    func execute(_ request: WebDavHttpRequest) async throws -> WebDavHttpResponse {
        switch request.method {
        case "PROPFIND":
            if request.url.hasSuffix("/backups/") {
                let prefix = request.url
                let matching = files.keys.filter { $0.hasPrefix(prefix) }.sorted()
                guard collections.contains(prefix) || !matching.isEmpty else {
                    return WebDavHttpResponse(statusCode: 404)
                }
                let responses = matching.map { url -> String in
                    let path = URL(string: url)?.path ?? url
                    return "<D:response><D:href>\(path)</D:href></D:response>"
                }.joined()
                let xml = "<?xml version=\"1.0\"?><D:multistatus xmlns:D=\"DAV:\">\(responses)</D:multistatus>"
                return WebDavHttpResponse(statusCode: 207, body: Data(xml.utf8))
            }
            if collections.contains(request.url) {
                return WebDavHttpResponse(statusCode: 207)
            }
            return WebDavHttpResponse(statusCode: 404)

        case "MKCOL":
            let normalized = request.url.hasSuffix("/") ? request.url : "\(request.url)/"
            collections.insert(normalized)
            return WebDavHttpResponse(statusCode: 201)

        case "GET":
            guard let file = files[request.url] else {
                return WebDavHttpResponse(statusCode: 404)
            }
            return WebDavHttpResponse(
                statusCode: 200,
                headers: ["ETag": file.etag],
                body: file.body
            )

        case "PUT":
            if let conflict = pendingConflict, conflict.url == request.url {
                pendingConflict = nil
                files[request.url] = StoredFile(body: conflict.body, etag: conflict.etag)
                return WebDavHttpResponse(statusCode: 412)
            }
            if let ifMatch = request.headers["If-Match"],
                let existing = files[request.url],
                existing.etag != ifMatch
            {
                return WebDavHttpResponse(statusCode: 412)
            }
            if request.headers["If-None-Match"] == "*", files[request.url] != nil {
                return WebDavHttpResponse(statusCode: 412)
            }
            etagSeq += 1
            let nextEtag = "\"v\(etagSeq)\""
            files[request.url] = StoredFile(body: request.body ?? Data(), etag: nextEtag)
            return WebDavHttpResponse(statusCode: 201, headers: ["ETag": nextEtag])

        case "DELETE":
            files.removeValue(forKey: request.url)
            return WebDavHttpResponse(statusCode: 204)

        default:
            return WebDavHttpResponse(statusCode: 405)
        }
    }
}
