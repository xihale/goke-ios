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
