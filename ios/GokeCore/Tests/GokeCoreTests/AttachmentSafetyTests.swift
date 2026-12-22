import Foundation
import Testing
@testable import GokeCore
import GokeCoreModel

@Suite("Attachment Safety")
struct AttachmentSafetyTests {
    @Test("Attachment.isSafeFileName rejects traversal and unsafe names")
    func rejectsUnsafeFileNames() {
        let unsafe = [
            "",
            "   ",
            ".",
            "..",
            " . ",
            " .. ",
            "../sentinel.txt",
            "..\\sentinel.txt",
            "sub/file.jpg",
            "sub\\file.jpg",
            "/etc/passwd",
            "\\windows\\system.ini",
            "good.jpg\0.png",
        ]
        for name in unsafe {
            #expect(!Attachment.isSafeFileName(name), "Expected unsafe filename to be rejected: \(name)")
        }
    }

    @Test("Attachment.isSafeFileName accepts standard uuid, spaced, and unicode filenames")
    func acceptsSafeFileNames() {
        let safe = [
            "550e8400-e29b-41d4-a716-446655440000.jpg",
            "photo 1.png",
            "作业截图.webp",
            "notes.v1.pdf",
            "a..b.jpg",
        ]
        for name in safe {
            #expect(Attachment.isSafeFileName(name), "Expected safe filename to be accepted: \(name)")
        }
    }

    @Test("Attachment.resolvedFileURL enforces directory containment and rejects symlink escape")
    func resolvedFileURLContainment() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-att-test-\(UUID().uuidString)", isDirectory: true)
        let attachmentsDir = root.appendingPathComponent("attachments", isDirectory: true)
        try FileManager.default.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sentinel = root.appendingPathComponent("sentinel.txt")
        try Data("keep-me".utf8).write(to: sentinel)

        let maliciousNames = [
            "../sentinel.txt",
            "..\\sentinel.txt",
            "sub/file.jpg",
            "/etc/passwd",
            ".",
            "..",
            "",
        ]
        for name in maliciousNames {
            let att = Attachment(name: "probe.jpg", mime: "image/jpeg", file: name)
            #expect(att.resolvedFileURL(in: attachmentsDir) == nil, "Expected nil URL for \(name)")
        }

        // Symlink inside attachments/ pointing outside must also be rejected
        let symlinkURL = attachmentsDir.appendingPathComponent("escape-link.txt")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: sentinel)
        let symlinkAtt = Attachment(name: "link.txt", mime: "text/plain", file: "escape-link.txt")
        #expect(symlinkAtt.resolvedFileURL(in: attachmentsDir) == nil)

        // Normal <uuid>.<ext> filename inside attachments/ succeeds
        let validName = "550e8400-e29b-41d4-a716-446655440000.jpg"
        let validFile = attachmentsDir.appendingPathComponent(validName)
        try Data([0xFF, 0xD8, 0xFF]).write(to: validFile)
        let validAtt = Attachment(name: "photo.jpg", mime: "image/jpeg", file: validName)
        let resolved = validAtt.resolvedFileURL(in: attachmentsDir)
        #expect(resolved != nil)
        #expect(resolved?.path == validFile.standardizedFileURL.resolvingSymlinksInPath().path)
        #expect(FileManager.default.fileExists(atPath: sentinel.path))
    }

    @Test("BackupCodec.decode filters unsafe attachments in v1 and legacy backups")
    func backupCodecFiltersUnsafeAttachments() throws {
        let safeAtt = Attachment(name: "ok.jpg", mime: "image/jpeg", file: "550e8400-e29b-41d4-a716-446655440000.jpg")
        let task = GokeTask(
            id: "t1",
            title: "Homework",
            attachments: [
                safeAtt,
                Attachment(name: "probe1.jpg", mime: "image/jpeg", file: "../sentinel.txt"),
                Attachment(name: "probe2.jpg", mime: "image/jpeg", file: "sub/file.jpg"),
                Attachment(name: "probe3.jpg", mime: "image/jpeg", file: "/etc/passwd"),
                Attachment(name: "probe4.jpg", mime: "image/jpeg", file: "..\\sentinel.txt"),
            ],
            updatedAt: 100
        )
        let bundle = ExportBundle(exportedAt: 1_730_000_000_000, snapshot: AppSnapshot(tasks: [task]))
        let encoded = try BackupCodec.encode(bundle, pretty: false)
        let decoded = try BackupCodec.decode(encoded)
        #expect(decoded.snapshot.tasks.count == 1)
        #expect(decoded.snapshot.tasks[0].attachments == [safeAtt])

        let legacyJson = """
        {
          "app": "mintcal-web",
          "exportedAt": 1730000000000,
          "records": [
            {
              "_t": "task",
              "id": "t-legacy",
              "title": "Legacy",
              "attachments": [
                {"name": "bad", "mime": "image/jpeg", "file": "../sentinel.txt"},
                {"name": "good", "mime": "image/png", "file": "valid-uuid.png"}
              ],
              "updatedAt": 51,
              "deletedAt": null,
              "userId": null
            }
          ]
        }
        """
        let legacyDecoded = try BackupCodec.decode(legacyJson)
        #expect(legacyDecoded.snapshot.tasks.count == 1)
        #expect(legacyDecoded.snapshot.tasks[0].attachments == [
            Attachment(name: "good", mime: "image/png", file: "valid-uuid.png")
        ])
    }
}
