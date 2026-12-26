import Foundation
import GokeCore
import GokeCoreModel
import Testing

private final class AttachmentWebDavServer: WebDavTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]
    private var collections: Set<String> = []
    private var requestLog: [String] = []

    var storedFiles: [String: Data] {
        lock.lock()
        defer { lock.unlock() }
        return files
    }

    var loggedRequests: [String] {
        lock.lock()
        defer { lock.unlock() }
        return requestLog
    }

    func execute(_ request: WebDavHttpRequest) async throws -> WebDavHttpResponse {
        lock.lock()
        defer { lock.unlock() }

        requestLog.append("\(request.method) \(request.url)")
        switch request.method {
        case "MKCOL":
            collections.insert(request.url)
            return WebDavHttpResponse(statusCode: 201)
        case "PUT":
            files[request.url] = request.body ?? Data()
            return WebDavHttpResponse(statusCode: 201)
        case "GET":
            if let data = files[request.url] {
                return WebDavHttpResponse(statusCode: 200, body: data)
            }
            return WebDavHttpResponse(statusCode: 404)
        case "DELETE":
            if files.removeValue(forKey: request.url) != nil {
                return WebDavHttpResponse(statusCode: 204)
            }
            return WebDavHttpResponse(statusCode: 404)
        case "PROPFIND":
            let prefix = request.url.hasSuffix("/") ? request.url : request.url + "/"
            let matching = files.keys.filter { $0.hasPrefix(prefix) }.sorted()
            if matching.isEmpty && !collections.contains(request.url) && !collections.contains(prefix) {
                return WebDavHttpResponse(statusCode: 404)
            }
            var xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?><d:multistatus xmlns:d=\"DAV:\">"
            for url in matching {
                if let parsed = URL(string: url) {
                    xml += "<d:response><d:href>\(parsed.path)</d:href></d:response>"
                }
            }
            xml += "</d:multistatus>"
            return WebDavHttpResponse(statusCode: 207, body: Data(xml.utf8))
        default:
            return WebDavHttpResponse(statusCode: 405)
        }
    }
}

@Suite("Course Attachments, Backup Archive & Encrypted WebDAV Sync")
struct CourseAttachmentTests {
    private func makeSampleCourse(
        id: String = "c1",
        attachments: [Attachment] = [],
        deletedAt: Int64? = nil
    ) -> Course {
        Course(
            id: id,
            semesterId: "sem1",
            name: "数据结构",
            teacher: "张老师",
            location: "主楼 101",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1, 2, 3],
            colorHex: "#4F46E5",
            attachments: attachments,
            updatedAt: 1_000,
            deletedAt: deletedAt
        )
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-course-att-tests-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Legacy Course JSON without attachments decodes to empty list and round-trips with attachments")
    func courseAttachmentJsonCompat() throws {
        let legacyJson = """
        {
          "id": "c-legacy",
          "semesterId": "sem1",
          "name": "高等数学",
          "dayOfWeek": 2,
          "startPeriod": 3,
          "endPeriod": 4,
          "weeks": [1, 2],
          "colorHex": "#123456",
          "updatedAt": 500
        }
        """
        let decodedLegacy = try JSONDecoder().decode(Course.self, from: Data(legacyJson.utf8))
        #expect(decodedLegacy.attachments.isEmpty)

        let att = Attachment(name: "课件.pdf", file: "a1b2c3.pdf", mime: "application/pdf")
        let course = makeSampleCourse(id: "c-with-att", attachments: [att])
        let encoded = try JSONEncoder().encode(course)
        let roundTripped = try JSONDecoder().decode(Course.self, from: encoded)
        #expect(roundTripped.attachments == [att])
    }

    @Test("BackupCodec.decode strips unsafe attachment filenames from courses and tasks")
    func backupCodecStripsUnsafeCourseAttachments() throws {
        let safe = Attachment(name: "syllabus.pdf", file: "safe-1.pdf", mime: "application/pdf")
        let traversal = Attachment(name: "evil.pdf", file: "../secret.pdf", mime: "application/pdf")
        let course = makeSampleCourse(id: "c1", attachments: [safe, traversal])
        let bundle = ExportBundle(exportedAt: 2_000, snapshot: AppSnapshot(courses: [course]))
        let encoded = try BackupCodec.encode(bundle, pretty: false)
        let decoded = try BackupCodec.decode(encoded)

        #expect(decoded.snapshot.courses.count == 1)
        #expect(decoded.snapshot.courses[0].attachments == [safe])
    }

    @Test("AttachmentRefs counts references across courses and tasks and detects orphans")
    func attachmentRefsCrossEntityAndOrphans() {
        let shared = Attachment(name: "notes.pdf", file: "shared.pdf", mime: "application/pdf")
        let courseOnly = Attachment(name: "slides.pdf", file: "slides.pdf", mime: "application/pdf")
        let taskOnly = Attachment(name: "hw.png", file: "hw.png", mime: "image/png")
        let deletedOnly = Attachment(name: "old.pdf", file: "old.pdf", mime: "application/pdf")

        let c1 = makeSampleCourse(id: "c1", attachments: [shared, courseOnly])
        let c2 = makeSampleCourse(id: "c2", attachments: [shared])
        let cDeleted = makeSampleCourse(id: "c-del", attachments: [deletedOnly], deletedAt: 2_000)
        let t1 = GokeTask(
            id: "t1",
            title: "交作业",
            done: false,
            attachments: [shared, taskOnly],
            updatedAt: 1_000
        )

        let snap = AppSnapshot(courses: [c1, c2, cDeleted], tasks: [t1])
        let counts = AttachmentRefs.referenceCounts(in: snap)
        #expect(counts["shared.pdf"] == 3)
        #expect(counts["slides.pdf"] == 1)
        #expect(counts["hw.png"] == 1)
        #expect(counts["old.pdf"] == nil)

        let orphans = AttachmentRefs.orphanFileNames(
            presentFileNames: ["shared.pdf", "slides.pdf", "hw.png", "old.pdf", "stray.jpg"],
            snapshot: snap,
            extraKeep: ["stray.jpg"]
        )
        #expect(orphans == Set(["old.pdf"]))
    }

    @Test("AttachmentFileStore enforces 20 MB cap and prunes unreferenced orphans")
    func attachmentFileStoreCapAndPrune() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let keepData = Data("keep-me".utf8)
        let orphanData = Data("delete-me".utf8)
        #expect(AttachmentFileStore.writeData(keepData, fileName: "keep.pdf", in: dir))
        #expect(AttachmentFileStore.writeData(orphanData, fileName: "orphan.pdf", in: dir))
        #expect(AttachmentFileStore.readData(fileName: "keep.pdf", in: dir) == keepData)

        let oversized = Data(count: Attachment.maxAttachmentBytes + 1)
        #expect(!AttachmentFileStore.writeData(oversized, fileName: "huge.bin", in: dir))
        #expect(!AttachmentFileStore.fileExists(fileName: "huge.bin", in: dir))

        let snap = AppSnapshot(
            courses: [
                makeSampleCourse(
                    id: "c1",
                    attachments: [Attachment(name: "keep.pdf", file: "keep.pdf", mime: "application/pdf")]
                )
            ]
        )
        let pruned = AttachmentFileStore.pruneOrphans(in: dir, snapshot: snap)
        #expect(pruned == 1)
        #expect(AttachmentFileStore.fileExists(fileName: "keep.pdf", in: dir))
        #expect(!AttachmentFileStore.fileExists(fileName: "orphan.pdf", in: dir))
    }

    @Test("BackupArchive round-trips ZIP bundle with course and task attachments")
    func backupArchiveZipRoundTrip() throws {
        let cAtt = Attachment(name: "syllabus.pdf", file: "course-1.pdf", mime: "application/pdf")
        let tAtt = Attachment(name: "diagram.png", file: "task-1.png", mime: "image/png")
        let snap = AppSnapshot(
            courses: [makeSampleCourse(id: "c1", attachments: [cAtt])],
            tasks: [GokeTask(id: "t1", title: "Lab 1", done: false, attachments: [tAtt], updatedAt: 1_000)]
        )
        let bundle = ExportBundle(exportedAt: 1_700_000_000_000, snapshot: snap)
        let localBlobs: [String: Data] = [
            "course-1.pdf": Data("%PDF-1.4 course syllabus".utf8),
            "task-1.png": Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x42]),
            "unreferenced.txt": Data("ignored".utf8),
        ]

        let zipData = try BackupArchive.writeZip(bundle: bundle, readAttachment: { localBlobs[$0] })
        #expect(BackupArchive.isZipHeader(zipData))

        let decoded = try BackupArchive.readZip(zipData)
        #expect(decoded.bundle.snapshot.courses.count == 1)
        #expect(decoded.bundle.snapshot.courses[0].attachments == [cAtt])
        #expect(decoded.bundle.snapshot.tasks[0].attachments == [tAtt])
        #expect(decoded.attachments["course-1.pdf"] == localBlobs["course-1.pdf"])
        #expect(decoded.attachments["task-1.png"] == localBlobs["task-1.png"])
        #expect(decoded.attachments["unreferenced.txt"] == nil)
    }

    @Test("SyncCrypto encodes and decodes attachment blobs with passphrase enforcement")
    func syncCryptoAttachmentBlobRoundTrip() throws {
        let payload = Data([0x00, 0xFF, 0x10, 0x20, 0x30, 0x40, 0x50])
        let encoded = try SyncCrypto.encodeAttachmentBlob(
            payload,
            passphrase: "my-secret-passphrase",
            iterations: 10_000
        )
        let decoded = try SyncCrypto.decodeAttachmentBlob(encoded, passphrase: "my-secret-passphrase")
        #expect(decoded == payload)

        #expect(throws: SyncCryptoError.passphraseRequired) {
            _ = try SyncCrypto.encodeAttachmentBlob(payload, passphrase: "")
        }
        #expect(throws: SyncCryptoError.wrongPassphraseOrCorrupted) {
            _ = try SyncCrypto.decodeAttachmentBlob(encoded, passphrase: "wrong")
        }
    }

    @Test("WebDavClient.syncAttachments uploads encrypted blobs, downloads missing, and cleans remote orphans")
    func webDavAttachmentSyncEndToEnd() async throws {
        let server = AttachmentWebDavServer()
        let client = WebDavClient(transport: server)
        let config = WebDavConfig(
            serverUrl: "https://dav.example.com",
            username: "alice",
            password: "secret",
            remotePath: "/goke-sync",
            passphrase: "sync-passphrase"
        )

        let dirA = try makeTempDirectory()
        let dirB = try makeTempDirectory()
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let pdfBytes = Data("%PDF-1.7 Secret Course Notes".utf8)
        let att = Attachment(name: "notes.pdf", file: "notes-1.pdf", mime: "application/pdf")
        #expect(AttachmentFileStore.writeData(pdfBytes, fileName: att.file, in: dirA))

        let snapWithAtt = AppSnapshot(courses: [makeSampleCourse(id: "c1", attachments: [att])])

        // Device A uploads encrypted attachment
        let uploadSummary = try await client.syncAttachments(
            config: config,
            snapshot: snapWithAtt,
            hasLocal: { AttachmentFileStore.fileExists(fileName: $0, in: dirA) },
            readLocal: { AttachmentFileStore.readData(fileName: $0, in: dirA) },
            writeLocal: { AttachmentFileStore.writeData($1, fileName: $0, in: dirA) }
        )
        #expect(uploadSummary.uploaded == 1)
        #expect(uploadSummary.downloaded == 0)

        let remoteEncUrl = "https://dav.example.com/goke-sync/attachments/notes-1.pdf.enc"
        let storedCipher = try #require(server.storedFiles[remoteEncUrl])
        let storedText = String(decoding: storedCipher, as: UTF8.self)
        #expect(!storedText.contains("Secret Course Notes"))

        // Device B downloads and decrypts the attachment
        let downloadSummary = try await client.syncAttachments(
            config: config,
            snapshot: snapWithAtt,
            hasLocal: { AttachmentFileStore.fileExists(fileName: $0, in: dirB) },
            readLocal: { AttachmentFileStore.readData(fileName: $0, in: dirB) },
            writeLocal: { AttachmentFileStore.writeData($1, fileName: $0, in: dirB) }
        )
        #expect(downloadSummary.uploaded == 0)
        #expect(downloadSummary.downloaded == 1)
        #expect(AttachmentFileStore.readData(fileName: att.file, in: dirB) == pdfBytes)

        // After course attachment is removed, remote orphan is deleted
        let emptySnap = AppSnapshot(courses: [makeSampleCourse(id: "c1", attachments: [])])
        let cleanupSummary = try await client.syncAttachments(
            config: config,
            snapshot: emptySnap,
            hasLocal: { AttachmentFileStore.fileExists(fileName: $0, in: dirA) },
            readLocal: { AttachmentFileStore.readData(fileName: $0, in: dirA) },
            writeLocal: { AttachmentFileStore.writeData($1, fileName: $0, in: dirA) }
        )
        #expect(cleanupSummary.deletedRemote == 1)
        #expect(server.storedFiles[remoteEncUrl] == nil)

        // Without passphrase, attachment sync is skipped cleanly
        let unencryptedConfig = WebDavConfig(
            serverUrl: "https://dav.example.com",
            username: "alice",
            password: "secret",
            remotePath: "/goke-sync",
            passphrase: nil
        )
        let skippedSummary = try await client.syncAttachments(
            config: unencryptedConfig,
            snapshot: snapWithAtt,
            hasLocal: { AttachmentFileStore.fileExists(fileName: $0, in: dirA) },
            readLocal: { AttachmentFileStore.readData(fileName: $0, in: dirA) },
            writeLocal: { AttachmentFileStore.writeData($1, fileName: $0, in: dirA) }
        )
        #expect(skippedSummary.skippedUnencrypted)
    }
}
