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
        let decodedNil = try SyncCrypto.decodeBundle(encoded, passphrase: nil)
        #expect(decodedNil.snapshot.tasks.first?.title == "普通任务")
        let decodedEmpty = try SyncCrypto.decodeBundle(encoded, passphrase: "")
        #expect(decodedEmpty.snapshot.tasks.first?.title == "普通任务")
    }

    @Test("decodeBundle rejects unencrypted payloads when passphrase is configured")
    func rejectUnencryptedPayloadWhenPassphraseSet() throws {
        let markerTask = Self.makeSampleTask(id: "marker-task-1", title: "UNAUTHENTICATED_MARKER_TASK")
        let bundle = ExportBundle(
            exportedAt: 1_700_000_000_000,
            snapshot: AppSnapshot(tasks: [markerTask])
        )
        let plaintext = try SyncCrypto.encodeBundle(bundle, passphrase: nil)
        #expect(throws: SyncCryptoError.encryptionRequired) {
            _ = try SyncCrypto.decodeBundle(plaintext, passphrase: "test-e2e-passphrase")
        }

        let downgradedEnvelope = Data(
            """
            {"format":"goke-webdav-sync","version":1,"encrypted":false,"kdf":"PBKDF2-HMAC-SHA256","iterations":10000,"salt":"AAECAwQFBgcICQoLDA0ODw==","cipher":"AES-256-GCM","nonce":"oKGio6Slpqeoqaqr","ciphertext":"AAAA"}
            """.utf8
        )
        #expect(throws: SyncCryptoError.encryptionRequired) {
            _ = try SyncCrypto.decodeBundle(downgradedEnvelope, passphrase: "test-e2e-passphrase")
        }
    }

    @Test("WebDavClient sync and fetchRemoteBackup reject unencrypted payloads when passphrase is set")
    func webDavClientRejectsUnencryptedPayloadWithPassphrase() async throws {
        let server = InMemoryWebDavServer()
        let plaintextBody = Data(
            """
            {"app":"goke","version":1,"exportedAt":1700000000000,"snapshot":{"tasks":[{"id":"marker-task-1","title":"UNAUTHENTICATED_MARKER_TASK","done":false,"updatedAt":2000000000000}]}}
            """.utf8
        )
        await server.seedFile(
            url: "https://dav.example.com/goke-sync/goke-sync.json",
            body: plaintextBody,
            etag: "\"v1\""
        )
        await server.seedFile(
            url: "https://dav.example.com/goke-sync/backups/backup-20261225-100000.json",
            body: plaintextBody,
            etag: "\"b1\""
        )
        let config = WebDavConfig(
            serverUrl: "https://dav.example.com",
            username: "user",
            password: "pass",
            remotePath: "/goke-sync",
            passphrase: "test-e2e-passphrase"
        )
        let client = WebDavClient(transport: server, clock: { 5000 })
        let appliedBox = AppliedRecordsBox()

        await #expect(throws: WebDavError.cryptoError(.encryptionRequired)) {
            _ = try await client.sync(
                config: config,
                localProvider: { (AppSnapshot(), []) },
                onApplyRemote: { merge in
                    await appliedBox.record(merge.toApplyLocally)
                },
                shouldWriteRemoteBackup: false,
                maxConflictRetries: 1
            )
        }
        #expect((await appliedBox.records).isEmpty)

        await #expect(throws: WebDavError.cryptoError(.encryptionRequired)) {
            _ = try await client.fetchRemoteBackup(config, fileName: "backup-20261225-100000.json")
        }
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

    @Test("Clean sync with matching knownEtag issues 0 PROPFIND, receives 304, transfers 0 bytes, and skips apply/PUT")
    func cleanSyncConditionalGetShortCircuits() async throws {
        let server = InMemoryWebDavServer()
        let config = WebDavConfig(
            serverUrl: "https://dav.example.com",
            username: "alice",
            password: "secret",
            remotePath: "/goke-sync",
            passphrase: "e2e-password"
        )
        let client = WebDavClient(transport: server, clock: { 10_000 })

        let snapshot = AppSnapshot(
            semesters: [Self.makeSampleSemester()],
            tasks: [Self.makeSampleTask(id: "t-1", title: "已同步任务", updatedAt: 1000)]
        )
        let payload = try SyncCrypto.encodeBundle(
            ExportBundle(exportedAt: 1000, snapshot: snapshot),
            passphrase: config.passphrase,
            iterations: 10_000
        )
        await server.seedFile(
            url: "https://dav.example.com/goke-sync/goke-sync.json",
            body: payload,
            etag: "\"v1\""
        )
        await server.resetMetrics()

        let appliedBox = AppliedRecordsBox()
        let outcome = try await client.sync(
            config: config,
            localProvider: { (snapshot, []) },
            onApplyRemote: { merge in
                await appliedBox.record(merge.toApplyLocally)
            },
            knownEtag: "\"v1\"",
            localHasChanges: false
        )

        let metrics = await server.metrics()
        #expect(metrics.propfindCount == 0)
        #expect(metrics.getCount == 1)
        #expect(metrics.notModifiedCount == 1)
        #expect(metrics.putCount == 0)
        #expect(metrics.bytesDownloaded == 0)
        #expect(metrics.bytesUploaded == 0)
        #expect(outcome.etag == "\"v1\"")
        #expect(!outcome.mergeResult.remoteNeedsUpdate)
        #expect((await appliedBox.records).isEmpty)
    }

    @Test("Dirty local sync with matching knownEtag skips remote decryption, pushes with If-Match, and merges on 412")
    func dirtySyncConditionalGetSkipsDecryptionAndFallsBackOn412() async throws {
        let server = InMemoryWebDavServer()
        let config = WebDavConfig(
            serverUrl: "https://dav.example.com",
            username: "alice",
            password: "secret",
            remotePath: "/goke-sync",
            passphrase: "e2e-password"
        )
        let client = WebDavClient(transport: server, clock: { 20_000 })
        let syncUrl = "https://dav.example.com/goke-sync/goke-sync.json"

        // Seed remote with a different passphrase to prove remote decryption is never attempted on HTTP 304.
        let opaqueSeed = try SyncCrypto.encodeBundle(
            ExportBundle(
                exportedAt: 1000,
                snapshot: AppSnapshot(semesters: [Self.makeSampleSemester()])
            ),
            passphrase: "other-passphrase-never-decrypted",
            iterations: 10_000
        )
        await server.seedFile(url: syncUrl, body: opaqueSeed, etag: "\"v1\"")
        await server.resetMetrics()

        let localTask = Self.makeSampleTask(id: "a-1", title: "本地编辑", updatedAt: 2000)
        let purgedTask = Self.makeSampleTask(id: "p-1", title: "已彻底删除", updatedAt: 2500, deletedAt: 2500)
        let localSnap = AppSnapshot(semesters: [Self.makeSampleSemester()], tasks: [localTask])

        let firstOutcome = try await client.sync(
            config: config,
            localProvider: { (localSnap, [.task(purgedTask)]) },
            onApplyRemote: { _ in },
            knownEtag: "\"v1\"",
            localHasChanges: true
        )

        let firstMetrics = await server.metrics()
        #expect(firstMetrics.propfindCount == 0)
        #expect(firstMetrics.getCount == 1)
        #expect(firstMetrics.notModifiedCount == 1)
        #expect(firstMetrics.putCount == 1)
        #expect(firstMetrics.bytesDownloaded == 0)
        #expect(firstMetrics.lastPutIfMatch == "\"v1\"")
        let pushedEtag = try #require(firstOutcome.etag)
        #expect(pushedEtag != "\"v1\"")

        // Verify uploaded snapshot includes both local edit and purged tombstone.
        let storedAfterFirst = try #require(await server.fileBody(url: syncUrl))
        let decodedAfterFirst = try SyncCrypto.decodeBundle(storedAfterFirst, passphrase: config.passphrase)
        let firstIds = Set(decodedAfterFirst.snapshot.tasks.map(\.id))
        #expect(firstIds == Set(["a-1", "p-1"]))

        // Part 2: Inject concurrent Device B edit triggering HTTP 412 on conditional PUT.
        let concurrentBundle = ExportBundle(
            exportedAt: 3000,
            snapshot: AppSnapshot(
                semesters: [Self.makeSampleSemester()],
                tasks: [
                    localTask,
                    Self.makeSampleTask(id: "b-concurrent", title: "设备B并发新增", updatedAt: 3000),
                ]
            )
        )
        let concurrentPayload = try SyncCrypto.encodeBundle(
            concurrentBundle,
            passphrase: config.passphrase,
            iterations: 10_000
        )
        await server.injectConflictOnce(
            url: syncUrl,
            replacementBody: concurrentPayload,
            replacementEtag: "\"v-concurrent\""
        )
        await server.resetMetrics()

        let localSnap2 = AppSnapshot(
            semesters: [Self.makeSampleSemester()],
            tasks: [
                localTask,
                Self.makeSampleTask(id: "a-2", title: "设备A并发编辑", updatedAt: 3500),
            ]
        )
        let appliedBox = AppliedRecordsBox()
        let secondOutcome = try await client.sync(
            config: config,
            localProvider: { (localSnap2, []) },
            onApplyRemote: { merge in
                await appliedBox.record(merge.toApplyLocally)
            },
            knownEtag: pushedEtag,
            localHasChanges: true
        )

        let secondMetrics = await server.metrics()
        #expect(secondMetrics.propfindCount == 0)
        #expect(secondMetrics.getCount == 2)  // 1st conditional GET (304), 2nd unconditional GET (200)
        #expect(secondMetrics.notModifiedCount == 1)
        #expect(secondMetrics.putCount == 2)  // 1st PUT (412), 2nd PUT (201)
        #expect(secondMetrics.bytesDownloaded == concurrentPayload.count)
        let mergedIds = Set(secondOutcome.mergeResult.mergedSnapshot.tasks.map(\.id))
        #expect(mergedIds == Set(["a-1", "a-2", "b-concurrent"]))
        let appliedIds = Set((await appliedBox.records).map(\.id))
        #expect(appliedIds.contains("b-concurrent"))
    }

    @Test("Server compatibility: unchanged 200 skips decrypt, missing PUT ETag returns nil, 404 ensures collection")
    func serverCompatibilityUnchanged200MissingPutEtagAndLazy404() async throws {
        let server = InMemoryWebDavServer()
        let config = WebDavConfig(
            serverUrl: "https://dav.example.com",
            username: "alice",
            password: "secret",
            remotePath: "/goke-sync",
            passphrase: "e2e-password"
        )
        let client = WebDavClient(transport: server, clock: { 30_000 })
        let syncUrl = "https://dav.example.com/goke-sync/goke-sync.json"

        // Server ignores If-None-Match and returns 200 with unchanged ETag.
        await server.setIgnoreIfNoneMatch(true)
        let opaqueSeed = try SyncCrypto.encodeBundle(
            ExportBundle(exportedAt: 1000, snapshot: AppSnapshot(semesters: [Self.makeSampleSemester()])),
            passphrase: "different-passphrase",
            iterations: 10_000
        )
        await server.seedFile(url: syncUrl, body: opaqueSeed, etag: "\"v-same\"")
        await server.resetMetrics()

        let localSnap = AppSnapshot(semesters: [Self.makeSampleSemester()])
        let unchanged200Outcome = try await client.sync(
            config: config,
            localProvider: { (localSnap, []) },
            onApplyRemote: { _ in },
            knownEtag: "\"v-same\"",
            localHasChanges: false
        )
        #expect(unchanged200Outcome.etag == "\"v-same\"")
        #expect(!unchanged200Outcome.mergeResult.remoteNeedsUpdate)
        #expect((await server.metrics()).putCount == 0)

        // Server omits ETag on PUT -> outcome.etag must be nil (not stale pre-PUT ETag).
        await server.setIgnoreIfNoneMatch(false)
        await server.setOmitPutEtag(true)
        let missingPutEtagOutcome = try await client.sync(
            config: config,
            localProvider: { (localSnap, []) },
            onApplyRemote: { _ in },
            knownEtag: "\"v-same\"",
            localHasChanges: true
        )
        #expect(missingPutEtagOutcome.etag == nil)

        // Remote file & collection missing (404) with non-nil knownEtag -> lazy ensureCollection runs.
        let freshServer = InMemoryWebDavServer()
        let freshClient = WebDavClient(transport: freshServer, clock: { 40_000 })
        let createdOutcome = try await freshClient.sync(
            config: config,
            localProvider: { (localSnap, []) },
            onApplyRemote: { _ in },
            knownEtag: "\"stale-etag\"",
            localHasChanges: false
        )
        let freshMetrics = await freshServer.metrics()
        #expect(freshMetrics.propfindCount == 1)
        #expect(freshMetrics.getCount == 1)
        #expect(freshMetrics.putCount == 1)
        #expect(createdOutcome.etag != nil)
    }

    @Test("SyncCrypto single-pass decode and isEncryptedPayload preserve all error cases and plaintext fallback")
    func singlePassDecodeAndIsEncryptedPayloadErrorCases() throws {
        let task = Self.makeSampleTask(id: "t-crypto", title: "加密测试")
        let bundle = ExportBundle(
            exportedAt: 1_700_000_000_000,
            snapshot: AppSnapshot(semesters: [Self.makeSampleSemester()], tasks: [task])
        )
        let encrypted = try SyncCrypto.encodeBundle(bundle, passphrase: "pw", iterations: 10_000)
        let plaintext = try SyncCrypto.encodeBundle(bundle, passphrase: nil)

        #expect(SyncCrypto.isEncryptedPayload(encrypted))
        #expect(!SyncCrypto.isEncryptedPayload(plaintext))
        #expect(!SyncCrypto.isEncryptedPayload(Data("{\"format\":\"goke-webdav-sync\",\"encrypted\":false}".utf8)))
        #expect(!SyncCrypto.isEncryptedPayload(Data("not-json".utf8)))
        #expect(!SyncCrypto.isEncryptedPayload(Data("[1,2,3]".utf8)))

        // Plaintext allowed when no passphrase is configured; rejected when one is set
        let decodedPlain = try SyncCrypto.decodeBundle(plaintext, passphrase: nil)
        #expect(decodedPlain.snapshot.tasks == [task])
        #expect(throws: SyncCryptoError.encryptionRequired) {
            _ = try SyncCrypto.decodeBundle(plaintext, passphrase: "pw")
        }

        // passphraseRequired
        #expect(throws: SyncCryptoError.passphraseRequired) {
            _ = try SyncCrypto.decodeBundle(encrypted, passphrase: nil)
        }
        #expect(throws: SyncCryptoError.passphraseRequired) {
            _ = try SyncCrypto.decodeBundle(encrypted, passphrase: "")
        }

        // wrongPassphraseOrCorrupted (wrong passphrase + tampered ciphertext)
        #expect(throws: SyncCryptoError.wrongPassphraseOrCorrupted) {
            _ = try SyncCrypto.decodeBundle(encrypted, passphrase: "wrong")
        }
        var tamperedEnvelope = try MintJSON.makeDecoder().decode(SyncEnvelope.self, from: encrypted)
        var rawCipher = try #require(Data(base64Encoded: tamperedEnvelope.ciphertext))
        rawCipher[0] ^= 0xff
        tamperedEnvelope.ciphertext = rawCipher.base64EncodedString()
        let tamperedData = try MintJSON.makeEncoder().encode(tamperedEnvelope)
        #expect(throws: SyncCryptoError.wrongPassphraseOrCorrupted) {
            _ = try SyncCrypto.decodeBundle(tamperedData, passphrase: "pw")
        }

        // unsupportedFormat (future version, unknown kdf, out-of-range iterations)
        var futureVersion = try MintJSON.makeDecoder().decode(SyncEnvelope.self, from: encrypted)
        futureVersion.version = 2
        let futureData = try MintJSON.makeEncoder().encode(futureVersion)
        #expect(throws: SyncCryptoError.unsupportedFormat) {
            _ = try SyncCrypto.decodeBundle(futureData, passphrase: "pw")
        }

        var lowIter = try MintJSON.makeDecoder().decode(SyncEnvelope.self, from: encrypted)
        lowIter.iterations = 100
        let lowIterData = try MintJSON.makeEncoder().encode(lowIter)
        #expect(throws: SyncCryptoError.unsupportedFormat) {
            _ = try SyncCrypto.decodeBundle(lowIterData, passphrase: "pw")
        }

        // invalidPayload (malformed JSON, non-object JSON, incomplete encrypted envelope)
        #expect(throws: SyncCryptoError.invalidPayload) {
            _ = try SyncCrypto.decodeBundle(Data("{broken".utf8), passphrase: "pw")
        }
        #expect(throws: SyncCryptoError.invalidPayload) {
            _ = try SyncCrypto.decodeBundle(Data("[1,2,3]".utf8), passphrase: "pw")
        }
        #expect(throws: SyncCryptoError.invalidPayload) {
            _ = try SyncCrypto.decodeBundle(
                Data("{\"format\":\"goke-webdav-sync\",\"encrypted\":true}".utf8),
                passphrase: "pw"
            )
        }
    }

    @Test("Benchmark: 500-record snapshot across 10 unchanged syncs and 10 local-edit pushes")
    func benchmarkConditionalGetAndSinglePassDecode() async throws {
        let server = InMemoryWebDavServer()
        let config = WebDavConfig(
            serverUrl: "https://dav.example.com",
            username: "alice",
            password: "secret",
            remotePath: "/goke-sync",
            passphrase: "benchmark-passphrase"
        )
        let clockBox = ClockBox(initial: 1_700_000_000_000)
        let client = WebDavClient(transport: server, clock: { clockBox.next() })
        let syncUrl = "https://dav.example.com/goke-sync/goke-sync.json"

        let semester = Self.makeSampleSemester()
        let initialTasks = (0..<499).map { idx in
            Self.makeSampleTask(id: "t-\(idx)", title: "任务 \(idx)", updatedAt: Int64(1000 + idx))
        }
        let snapshot500 = AppSnapshot(semesters: [semester], tasks: initialTasks)
        let seededPayload = try SyncCrypto.encodeBundle(
            ExportBundle(exportedAt: 1000, snapshot: snapshot500),
            passphrase: config.passphrase,
            iterations: 10_000
        )
        await server.seedFile(url: syncUrl, body: seededPayload, etag: "\"v1\"")

        // 1. Before: 10 consecutive unchanged syncs without knownEtag (unconditional PROPFIND + GET + decrypt).
        await server.resetMetrics()
        let beforeUnchangedStart = ContinuousClock.now
        for _ in 0..<10 {
            _ = try await client.sync(
                config: config,
                localProvider: { (snapshot500, []) },
                onApplyRemote: { _ in },
                knownEtag: nil,
                localHasChanges: true
            )
        }
        let beforeUnchangedElapsed = beforeUnchangedStart.duration(to: .now)
        let beforeUnchangedMetrics = await server.metrics()

        // 2. After: 10 consecutive unchanged syncs with knownEtag + clean local state (0 PROPFIND, 0 bytes, 0 decrypt).
        await server.resetMetrics()
        let afterUnchangedStart = ContinuousClock.now
        for _ in 0..<10 {
            let outcome = try await client.sync(
                config: config,
                localProvider: { (snapshot500, []) },
                onApplyRemote: { _ in },
                knownEtag: "\"v1\"",
                localHasChanges: false
            )
            #expect(outcome.etag == "\"v1\"")
        }
        let afterUnchangedElapsed = afterUnchangedStart.duration(to: .now)
        let afterUnchangedMetrics = await server.metrics()

        #expect(beforeUnchangedMetrics.propfindCount == 10)
        #expect(beforeUnchangedMetrics.bytesDownloaded == seededPayload.count * 10)
        #expect(afterUnchangedMetrics.propfindCount == 0)
        #expect(afterUnchangedMetrics.getCount == 10)
        #expect(afterUnchangedMetrics.notModifiedCount == 10)
        #expect(afterUnchangedMetrics.putCount == 0)
        #expect(afterUnchangedMetrics.bytesDownloaded == 0)
        #expect(afterUnchangedElapsed < beforeUnchangedElapsed)

        // 3. Before vs After: 10 local-edit pushes on the 500-record snapshot.
        // Use plaintext config for the 10-push loop so Linux PureSwiftCrypto debug runs stay fast while
        // still measuring exact request counts, downloaded bytes, and decode overhead, plus 1 encrypted push pair.
        let plainConfig = WebDavConfig(
            serverUrl: "https://dav.example.com",
            username: "alice",
            password: "secret",
            remotePath: "/goke-sync",
            passphrase: nil
        )
        let seededPlain = try SyncCrypto.encodeBundle(
            ExportBundle(exportedAt: 1000, snapshot: snapshot500),
            passphrase: nil
        )
        await server.seedFile(url: syncUrl, body: seededPlain, etag: "\"p1\"")

        await server.resetMetrics()
        let beforePushStart = ContinuousClock.now
        var rollingTasks = initialTasks
        for step in 0..<10 {
            rollingTasks[0].title = "Before edit \(step)"
            rollingTasks[0].updatedAt = Int64(10_000 + step)
            let editedSnap = AppSnapshot(semesters: [semester], tasks: rollingTasks)
            _ = try await client.sync(
                config: plainConfig,
                localProvider: { (editedSnap, []) },
                onApplyRemote: { _ in },
                knownEtag: nil,
                localHasChanges: true
            )
        }
        let beforePushElapsed = beforePushStart.duration(to: .now)
        let beforePushMetrics = await server.metrics()

        await server.seedFile(url: syncUrl, body: seededPlain, etag: "\"p1\"")
        await server.resetMetrics()
        let afterPushStart = ContinuousClock.now
        var currentEtag: String? = "\"p1\""
        rollingTasks = initialTasks
        for step in 0..<10 {
            rollingTasks[0].title = "After edit \(step)"
            rollingTasks[0].updatedAt = Int64(20_000 + step)
            let editedSnap = AppSnapshot(semesters: [semester], tasks: rollingTasks)
            let outcome = try await client.sync(
                config: plainConfig,
                localProvider: { (editedSnap, []) },
                onApplyRemote: { _ in },
                knownEtag: currentEtag,
                localHasChanges: true
            )
            currentEtag = outcome.etag
        }
        let afterPushElapsed = afterPushStart.duration(to: .now)
        let afterPushMetrics = await server.metrics()

        #expect(beforePushMetrics.propfindCount == 10)
        #expect(beforePushMetrics.bytesDownloaded > 0)
        #expect(afterPushMetrics.propfindCount == 0)
        #expect(afterPushMetrics.getCount == 10)
        #expect(afterPushMetrics.notModifiedCount == 10)
        #expect(afterPushMetrics.putCount == 10)
        #expect(afterPushMetrics.bytesDownloaded == 0)
        #expect(afterPushElapsed < beforePushElapsed)

        // 4. Verify single-pass decode on the 500-record encrypted snapshot.
        let decoded500 = try SyncCrypto.decodeBundle(seededPayload, passphrase: config.passphrase)
        #expect(decoded500.snapshot.tasks.count == 499)
        #expect(decoded500.snapshot.semesters.count == 1)
    }

    @Test("listRemoteBackups deduplicates PROPFIND backup names and sorts descending")
    func listRemoteBackupsDeduplicatesAndSortsDescending() async throws {
        let xml = """
            <?xml version="1.0" encoding="utf-8"?>
            <d:multistatus xmlns:d="DAV:">
              <d:response><d:href>/goke-sync/backups/</d:href></d:response>
              <d:response><d:href>/goke-sync/backups/backup-20260101-080000.json</d:href></d:response>
              <d:response><d:href>/goke-sync/backups/notes.json</d:href></d:response>
              <d:response><d:href>/goke-sync/backups/backup-20260305-235959.json</d:href></d:response>
              <d:response><d:href>/goke-sync/backups/backup-20260101-080000.json</d:href></d:response>
              <d:response><d:href>/goke-sync/backups/backup-20260215-120000.json</d:href></d:response>
            </d:multistatus>
            """
        let transport = StaticPropfindTransport(xmlBody: xml)
        let config = WebDavConfig(
            serverUrl: "https://dav.example.com",
            username: "u",
            password: "p",
            remotePath: "/goke-sync",
            passphrase: "pw"
        )
        let client = WebDavClient(transport: transport)
        let backups = try await client.listRemoteBackups(config)
        #expect(
            backups.map(\.fileName) == [
                "backup-20260305-235959.json",
                "backup-20260215-120000.json",
                "backup-20260101-080000.json",
            ]
        )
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
        #expect(fgTooSoon == .deferCooldown(remainingMillis: Int64(4 * 60 * 1000)))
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
        #expect(bgTooSoon == .deferCooldown(remainingMillis: Int64(5 * 60 * 1000)))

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

    @Test("restoreRemoteBackup aborts before remote push or local write when pre-restore snapshot fails")
    func restoreRemoteBackupPreRestoreFailureAbortsCleanly() async throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-webdav-rollback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let dbPath = rootDir.appendingPathComponent("goke.sqlite").path
        let store = try SQLiteStore(path: dbPath)
        let clock = ClockBox(initial: 1_700_000_000_000)
        let repo = RepositoryActor(store: store, clock: { clock.next() })
        _ = try await repo.load()

        let localTask = Self.makeSampleTask(id: "local-keep", title: "本地重要待办", updatedAt: 2000)
        try await repo.commit(
            ChangeSet(id: "op-local", description: "Add local", changes: [.add(after: .task(localTask))])
        )

        let backupTask = Self.makeSampleTask(id: "backup-1", title: "历史备份待办", updatedAt: 1000)
        let backupBundle = ExportBundle(
            exportedAt: 1000,
            snapshot: AppSnapshot(tasks: [backupTask])
        )
        let backupPayload = try SyncCrypto.encodeBundle(backupBundle, passphrase: nil)

        let server = InMemoryWebDavServer()
        let backupName = "backup-20260302-100000.json"
        await server.seedFile(
            url: "https://dav.example.com/goke-sync/backups/\(backupName)",
            body: backupPayload,
            etag: "\"b1\""
        )

        let config = WebDavConfig(
            serverUrl: "https://dav.example.com",
            username: "alice",
            password: "secret",
            remotePath: "/goke-sync"
        )
        let client = WebDavClient(transport: server, clock: { clock.next() })

        // Passing a regular file path as backupsDirectory causes pre-restore snapshot creation to fail.
        let blockedDir = rootDir.appendingPathComponent("blocked-backups-dir")
        try Data("occupied".utf8).write(to: blockedDir)

        do {
            _ = try await client.restoreRemoteBackup(
                config,
                fileName: backupName,
                repository: repo,
                backupsDirectory: blockedDir
            )
            Issue.record("Expected preRestoreSnapshotFailed error")
        } catch let error as WebDavRollbackError {
            if case .preRestoreSnapshotFailed = error {
                // Expected.
            } else {
                Issue.record("Unexpected WebDavRollbackError: \(error)")
            }
        }

        let metrics = await server.metrics()
        #expect(metrics.putCount == 0)
        #expect(await repo.snapshot.find(id: "local-keep") != nil)
        #expect(await repo.snapshot.find(id: "backup-1") == nil)
        #expect(try await store.loadRecords().contains(where: { $0.id == "local-keep" }))
        #expect(try await store.ops(limit: 10).map(\.id) == ["op-local"])
    }

    @Test("restoreRemoteBackup aborts before local replaceAll when pushSnapshotDirect fails")
    func restoreRemoteBackupRemotePushFailurePreservesLocalData() async throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-webdav-rollback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let dbPath = rootDir.appendingPathComponent("goke.sqlite").path
        let store = try SQLiteStore(path: dbPath)
        let clock = ClockBox(initial: 1_700_000_000_000)
        let repo = RepositoryActor(store: store, clock: { clock.next() })
        _ = try await repo.load()

        let localTask = Self.makeSampleTask(id: "local-keep", title: "本地重要待办", updatedAt: 2000)
        try await repo.commit(
            ChangeSet(id: "op-local", description: "Add local", changes: [.add(after: .task(localTask))])
        )

        let staleRemoteTask = Self.makeSampleTask(id: "remote-current", title: "远端当前", updatedAt: 1500)
        let staleRemotePayload = try SyncCrypto.encodeBundle(
            ExportBundle(exportedAt: 1500, snapshot: AppSnapshot(tasks: [staleRemoteTask])),
            passphrase: nil
        )
        let backupTask = Self.makeSampleTask(id: "backup-1", title: "历史备份待办", updatedAt: 1000)
        let backupPayload = try SyncCrypto.encodeBundle(
            ExportBundle(exportedAt: 1000, snapshot: AppSnapshot(tasks: [backupTask])),
            passphrase: nil
        )

        let server = InMemoryWebDavServer()
        let syncUrl = "https://dav.example.com/goke-sync/goke-sync.json"
        let backupName = "backup-20260302-100000.json"
        await server.seedFile(url: syncUrl, body: staleRemotePayload, etag: "\"v1\"")
        await server.seedFile(
            url: "https://dav.example.com/goke-sync/backups/\(backupName)",
            body: backupPayload,
            etag: "\"b1\""
        )
        await server.setFailPutStatus(500)

        let config = WebDavConfig(
            serverUrl: "https://dav.example.com",
            username: "alice",
            password: "secret",
            remotePath: "/goke-sync"
        )
        let client = WebDavClient(transport: server, clock: { clock.next() })
        let backupsDir = rootDir.appendingPathComponent("backups", isDirectory: true)
        let hookBox = RollbackHookBox()

        await #expect(throws: WebDavError.serverError(500)) {
            _ = try await client.restoreRemoteBackup(
                config,
                fileName: backupName,
                repository: repo,
                backupsDirectory: backupsDir,
                onReplacingLocal: { replace in
                    await hookBox.markEntered()
                    try await replace()
                }
            )
        }

        #expect(!(await hookBox.entered))
        #expect(await repo.snapshot.find(id: "local-keep") != nil)
        #expect(await repo.snapshot.find(id: "backup-1") == nil)
        #expect(try await store.loadRecords().contains(where: { $0.id == "local-keep" }))
        #expect(try await store.ops(limit: 10).map(\.id) == ["op-local"])
        #expect(await server.fileBody(url: syncUrl) == staleRemotePayload)
    }

    @Test("restoreRemoteBackup rolls back SQLite transaction and preserves local records on write failure")
    func restoreRemoteBackupLocalReplaceFailureRollsBackAtomically() async throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-webdav-rollback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let dbPath = rootDir.appendingPathComponent("goke.sqlite").path
        let store = try SQLiteStore(path: dbPath)
        let clock = ClockBox(initial: 1_700_000_000_000)
        let repo = RepositoryActor(store: store, clock: { clock.next() })
        _ = try await repo.load()

        let localTask = Self.makeSampleTask(id: "local-keep", title: "本地重要待办", updatedAt: 2000)
        try await repo.commit(
            ChangeSet(id: "op-local", description: "Add local", changes: [.add(after: .task(localTask))])
        )

        let triggerSQL =
            "CREATE TRIGGER fail_webdav_rollback BEFORE INSERT ON records "
            + "WHEN NEW.id = 'poison-backup' BEGIN SELECT RAISE(ABORT, 'disk error'); END;"
        try await store.execRawSQL(triggerSQL)

        let backupSnapshot = AppSnapshot(tasks: [
            Self.makeSampleTask(id: "backup-ok", title: "正常备份", updatedAt: 1000),
            Self.makeSampleTask(id: "poison-backup", title: "触发失败", updatedAt: 1000),
        ])
        let backupPayload = try SyncCrypto.encodeBundle(
            ExportBundle(exportedAt: 1000, snapshot: backupSnapshot),
            passphrase: nil
        )

        let server = InMemoryWebDavServer()
        let backupName = "backup-20260302-100000.json"
        await server.seedFile(
            url: "https://dav.example.com/goke-sync/backups/\(backupName)",
            body: backupPayload,
            etag: "\"b1\""
        )

        let config = WebDavConfig(
            serverUrl: "https://dav.example.com",
            username: "alice",
            password: "secret",
            remotePath: "/goke-sync"
        )
        let client = WebDavClient(transport: server, clock: { clock.next() })
        let backupsDir = rootDir.appendingPathComponent("backups", isDirectory: true)

        await #expect(throws: Error.self) {
            _ = try await client.restoreRemoteBackup(
                config,
                fileName: backupName,
                repository: repo,
                backupsDirectory: backupsDir
            )
        }

        #expect(await repo.snapshot.find(id: "local-keep") != nil)
        #expect(await repo.snapshot.find(id: "backup-ok") == nil)
        #expect(try await store.loadRecords().contains(where: { $0.id == "local-keep" }))
        #expect(try await store.loadRecords().allSatisfy { $0.id != "backup-ok" })
        #expect(try await store.ops(limit: 10).map(\.id) == ["op-local"])
    }

    @Test("restoreRemoteBackup saves pre-restore snapshot, updates remote, and atomically replaces local data")
    func restoreRemoteBackupEndToEndSuccess() async throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-webdav-rollback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let dbPath = rootDir.appendingPathComponent("goke.sqlite").path
        let store = try SQLiteStore(path: dbPath)
        let clock = ClockBox(initial: 1_700_000_000_000)
        let repo = RepositoryActor(store: store, clock: { clock.next() })
        _ = try await repo.load()

        let localTask = Self.makeSampleTask(id: "local-before", title: "回滚前待办", updatedAt: 2000)
        try await repo.commit(
            ChangeSet(id: "op-local", description: "Add local", changes: [.add(after: .task(localTask))])
        )

        let backupSem = Self.makeSampleSemester(id: "backup-sem", name: "历史学期", updatedAt: 1000)
        let backupTask = Self.makeSampleTask(id: "backup-task", title: "历史待办", updatedAt: 1000)
        let backupSnapshot = AppSnapshot(semesters: [backupSem], tasks: [backupTask])
        let backupPayload = try SyncCrypto.encodeBundle(
            ExportBundle(exportedAt: 1000, snapshot: backupSnapshot),
            passphrase: "rollback-passphrase"
        )

        let server = InMemoryWebDavServer()
        let syncUrl = "https://dav.example.com/goke-sync/goke-sync.json"
        let backupName = "backup-20260302-100000.json"
        await server.seedFile(
            url: "https://dav.example.com/goke-sync/backups/\(backupName)",
            body: backupPayload,
            etag: "\"b1\""
        )

        let config = WebDavConfig(
            serverUrl: "https://dav.example.com",
            username: "alice",
            password: "secret",
            remotePath: "/goke-sync",
            passphrase: "rollback-passphrase"
        )
        let client = WebDavClient(transport: server, clock: { clock.next() })
        let backupsDir = rootDir.appendingPathComponent("backups", isDirectory: true)
        let hookBox = RollbackHookBox()

        let outcome = try await client.restoreRemoteBackup(
            config,
            fileName: backupName,
            repository: repo,
            backupsDirectory: backupsDir,
            onReplacingLocal: { replace in
                await hookBox.markEntered()
                try await replace()
                await hookBox.markCompleted()
            }
        )

        #expect(await hookBox.entered)
        #expect(await hookBox.completed)
        #expect(outcome.restoredRecordCount == 2)
        #expect(outcome.pushedEtag != nil)
        #expect(outcome.snapshot.find(id: "backup-task") != nil)
        #expect(outcome.snapshot.find(id: "local-before") == nil)

        // Local SQLite is atomically replaced and oplog cleared.
        #expect(await repo.snapshot.find(id: "backup-task") != nil)
        #expect(await repo.snapshot.find(id: "local-before") == nil)
        #expect(try await store.loadRecords().map(\.id).sorted() == ["backup-sem", "backup-task"])
        #expect(try await store.ops(limit: 10).isEmpty)

        // Pre-restore snapshot exists in backupsDir and contains the previous local state.
        let backupFiles = DataExportFileService.listBackupFiles(in: backupsDir)
        #expect(backupFiles.count == 1)
        #expect(backupFiles[0].name.hasPrefix(DataExportFileService.preRestorePrefix))
        #expect(backupFiles[0].url == outcome.preRestoreSnapshotURL)
        let preRestoreBundle = try BackupCodec.decode(
            try String(contentsOf: outcome.preRestoreSnapshotURL, encoding: .utf8)
        )
        #expect(preRestoreBundle.snapshot.find(id: "local-before") != nil)

        // Remote goke-sync.json was updated with the rolled-back snapshot.
        let remoteBody = try #require(await server.fileBody(url: syncUrl))
        let remoteBundle = try SyncCrypto.decodeBundle(remoteBody, passphrase: "rollback-passphrase")
        #expect(remoteBundle.snapshot.find(id: "backup-task") != nil)
        #expect(remoteBundle.snapshot.find(id: "local-before") == nil)
    }
}

// MARK: - Test Doubles

private struct StaticPropfindTransport: WebDavTransport {
    let xmlBody: String

    func execute(_ request: WebDavHttpRequest) async throws -> WebDavHttpResponse {
        WebDavHttpResponse(statusCode: 207, body: Data(xmlBody.utf8))
    }
}

private actor RollbackHookBox {
    var entered = false
    var completed = false

    func markEntered() {
        entered = true
    }

    func markCompleted() {
        completed = true
    }
}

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

    struct Metrics: Sendable, Equatable {
        var propfindCount: Int = 0
        var getCount: Int = 0
        var notModifiedCount: Int = 0
        var putCount: Int = 0
        var bytesDownloaded: Int = 0
        var bytesUploaded: Int = 0
        var lastPutIfMatch: String?
    }

    private var collections: Set<String> = ["https://dav.example.com/"]
    private var files: [String: StoredFile] = [:]
    private var etagSeq = 1
    private var pendingConflict: (url: String, body: Data, etag: String)?
    private var ignoreIfNoneMatch = false
    private var omitPutEtag = false
    private var failPutStatus: Int?
    private var recordedMetrics = Metrics()

    func seedFile(url: String, body: Data, etag: String) {
        collections.insert("https://dav.example.com/goke-sync/")
        files[url] = StoredFile(body: body, etag: etag)
    }

    func fileBody(url: String) -> Data? {
        files[url]?.body
    }

    func injectConflictOnce(url: String, replacementBody: Data, replacementEtag: String) {
        pendingConflict = (url, replacementBody, replacementEtag)
    }

    func setIgnoreIfNoneMatch(_ ignore: Bool) {
        ignoreIfNoneMatch = ignore
    }

    func setOmitPutEtag(_ omit: Bool) {
        omitPutEtag = omit
    }

    func setFailPutStatus(_ statusCode: Int?) {
        failPutStatus = statusCode
    }

    func resetMetrics() {
        recordedMetrics = Metrics()
    }

    func metrics() -> Metrics {
        recordedMetrics
    }

    func execute(_ request: WebDavHttpRequest) async throws -> WebDavHttpResponse {
        switch request.method {
        case "PROPFIND":
            recordedMetrics.propfindCount += 1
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
            recordedMetrics.getCount += 1
            guard let file = files[request.url] else {
                return WebDavHttpResponse(statusCode: 404)
            }
            if !ignoreIfNoneMatch,
                let ifNoneMatch = request.headers["If-None-Match"],
                ifNoneMatch == file.etag
            {
                recordedMetrics.notModifiedCount += 1
                return WebDavHttpResponse(statusCode: 304, headers: ["ETag": file.etag])
            }
            recordedMetrics.bytesDownloaded += file.body.count
            return WebDavHttpResponse(
                statusCode: 200,
                headers: ["ETag": file.etag],
                body: file.body
            )

        case "PUT":
            recordedMetrics.putCount += 1
            recordedMetrics.bytesUploaded += request.body?.count ?? 0
            recordedMetrics.lastPutIfMatch = request.headers["If-Match"]
            if let failStatus = failPutStatus {
                return WebDavHttpResponse(statusCode: failStatus)
            }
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
            let respHeaders = omitPutEtag ? [:] : ["ETag": nextEtag]
            return WebDavHttpResponse(statusCode: 201, headers: respHeaders)

        case "DELETE":
            files.removeValue(forKey: request.url)
            return WebDavHttpResponse(statusCode: 204)

        default:
            return WebDavHttpResponse(statusCode: 405)
        }
    }
}
