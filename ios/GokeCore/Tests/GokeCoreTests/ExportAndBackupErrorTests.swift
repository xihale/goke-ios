import Foundation
import Testing
@testable import GokeCore

@Suite("Export Preparation & Backup Deletion Error Handling")
struct ExportAndBackupErrorTests {

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-export-error-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSnapshotWithSemester() -> AppSnapshot {
        let sem = Semester(
            id: "sem-1",
            name: "2026春",
            week1Monday: LocalDate(year: 2026, month: 3, day: 2),
            totalWeeks: 16,
            isCurrent: true
        )
        let course = Course(
            id: "course-1",
            semesterId: sem.id,
            name: "高等数学",
            teacher: "张老师",
            room: "教1-101",
            dayOfWeek: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: [1, 2]
        )
        return AppSnapshot(semesters: [sem], courses: [course])
    }

    @Test("prepareExportFiles propagates per-format write errors instead of swallowing them")
    func prepareExportFilesCapturesWriteErrors() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Point directory at a regular file so atomic writes inside it fail deterministically.
        let blockingFile = tempDir.appendingPathComponent("not-a-directory")
        try Data("occupied".utf8).write(to: blockingFile)

        let snapshot = makeSnapshotWithSemester()
        let result = DataExportFileService.prepareExportFiles(
            fullSnapshot: snapshot,
            liveSnapshot: snapshot,
            includeTeacher: true,
            nowMillis: 1_700_000_000_000,
            dateStamp: "2026-03-02",
            directory: blockingFile
        )

        #expect(result.hasAnyFailure)
        #expect(result.json.url == nil)
        #expect(result.json.errorMessage?.isEmpty == false)
        #expect(result.ics.url == nil)
        #expect(result.ics.errorMessage?.isEmpty == false)
        #expect(result.xlsx.url == nil)
        #expect(result.xlsx.errorMessage?.isEmpty == false)
    }

    @Test("prepareExportFiles marks XLSX unavailable when no active semester exists while JSON and ICS succeed")
    func prepareExportFilesWithoutSemesterMarksXlsxUnavailable() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let emptySnapshot = AppSnapshot()
        let result = DataExportFileService.prepareExportFiles(
            fullSnapshot: emptySnapshot,
            liveSnapshot: emptySnapshot,
            includeTeacher: true,
            nowMillis: 1_700_000_000_000,
            dateStamp: "2026-03-02",
            directory: tempDir
        )

        #expect(!result.hasAnyFailure)
        #expect(result.json.url != nil)
        #expect(result.ics.url != nil)
        #expect(result.xlsx.url == nil)
        #expect(result.xlsx.errorMessage == nil)
        #expect(result.xlsx.unavailableReason == "需先创建学期")
    }

    @Test("prepareExportFiles creates all three files when semester exists and directory is writable")
    func prepareExportFilesSucceedsWithActiveSemester() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let snapshot = makeSnapshotWithSemester()
        let result = DataExportFileService.prepareExportFiles(
            fullSnapshot: snapshot,
            liveSnapshot: snapshot,
            includeTeacher: true,
            nowMillis: 1_700_000_000_000,
            dateStamp: "2026-03-02",
            directory: tempDir
        )

        #expect(!result.hasAnyFailure)
        let jsonURL = try #require(result.json.url)
        let icsURL = try #require(result.ics.url)
        let xlsxURL = try #require(result.xlsx.url)
        #expect(FileManager.default.fileExists(atPath: jsonURL.path))
        #expect(FileManager.default.fileExists(atPath: icsURL.path))
        #expect(FileManager.default.fileExists(atPath: xlsxURL.path))
    }

    @Test("deleteBackupFile throws on missing file instead of silently succeeding")
    func deleteBackupFileThrowsOnMissingFile() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let missingURL = tempDir.appendingPathComponent("does-not-exist.json")
        #expect(throws: Error.self) {
            try DataExportFileService.deleteBackupFile(at: missingURL)
        }
    }

    @Test("deleteBackupFile removes existing backup file")
    func deleteBackupFileRemovesExistingFile() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let backupURL = tempDir.appendingPathComponent("goke-backup-20260302.json")
        try Data("{}".utf8).write(to: backupURL)
        #expect(FileManager.default.fileExists(atPath: backupURL.path))

        try DataExportFileService.deleteBackupFile(at: backupURL)
        #expect(!FileManager.default.fileExists(atPath: backupURL.path))
    }

    @Test("createLocalBackup writes decodable JSON backup off-main-thread and propagates write errors")
    func createLocalBackupWritesAndPropagatesErrors() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let snapshot = makeSnapshotWithSemester()
        let url = try await Task.detached(priority: .userInitiated) {
            try DataExportFileService.createLocalBackup(
                snapshot: snapshot,
                nowMillis: 1_700_000_000_000,
                stamp: "20260302-120000",
                directory: tempDir
            )
        }.value

        #expect(url.lastPathComponent == "goke-backup-20260302-120000.json")
        let data = try Data(contentsOf: url)
        let text = try #require(String(data: data, encoding: .utf8))
        let decoded = try BackupCodec.decode(text)
        #expect(decoded.exportedAt == 1_700_000_000_000)
        #expect(decoded.snapshot.semesters.count == 1)
        #expect(decoded.snapshot.courses.count == 1)

        let blockingFile = tempDir.appendingPathComponent("not-a-directory")
        try Data("occupied".utf8).write(to: blockingFile)
        #expect(throws: Error.self) {
            try DataExportFileService.createLocalBackup(
                snapshot: snapshot,
                nowMillis: 1_700_000_000_000,
                stamp: "20260302-120001",
                directory: blockingFile
            )
        }
    }

    @Test("listBackupFiles filters non-JSON and hidden files and sorts newest-first")
    func listBackupFilesFiltersAndSortsNewestFirst() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let olderURL = tempDir.appendingPathComponent("goke-backup-old.json")
        let newerURL = tempDir.appendingPathComponent("goke-backup-new.json")
        let ignoredTxtURL = tempDir.appendingPathComponent("notes.txt")
        let hiddenJSONURL = tempDir.appendingPathComponent(".hidden.json")

        try Data("{\"v\":1}".utf8).write(to: olderURL)
        try Data("{\"v\":2,\"extra\":true}".utf8).write(to: newerURL)
        try Data("ignore".utf8).write(to: ignoredTxtURL)
        try Data("{}".utf8).write(to: hiddenJSONURL)

        let oldDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newDate = Date(timeIntervalSince1970: 1_700_001_000)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: olderURL.path)
        try FileManager.default.setAttributes([.modificationDate: newDate], ofItemAtPath: newerURL.path)

        let items = await Task.detached(priority: .userInitiated) {
            DataExportFileService.listBackupFiles(in: tempDir)
        }.value

        #expect(items.count == 2)
        #expect(items.map(\.name) == ["goke-backup-new.json", "goke-backup-old.json"])
        #expect(items[0].sizeBytes > items[1].sizeBytes)

        let missingDir = tempDir.appendingPathComponent("missing-dir", isDirectory: true)
        #expect(DataExportFileService.listBackupFiles(in: missingDir).isEmpty)
    }

    @Test("Image-only option changes invalidate image export key without invalidating document export key")
    func imageOnlyOptionsDoNotInvalidateDocumentExportKey() {
        let baseImageKey = TimetableImageExportKey(
            isLocalExport: true,
            semesterId: "sem-1",
            week: 1,
            showTeacher: true,
            showPeriodTimes: true,
            showWeekend: true,
            useDarkScheme: false,
            watermark: "Goke · 工课",
            exportScale: 3.0,
            theme: "native",
            defaultBlockMinutes: 45,
            snapshotRevision: 1
        )
        let baseDocumentKey = TimetableDocumentExportKey(
            isLocalExport: true,
            semesterId: "sem-1",
            showTeacher: true,
            shareDisplayName: "我的课表",
            snapshotRevision: 1
        )

        // Simulate a 10-character watermark edit and visual option toggles.
        var watermark = ""
        var imageInvalidations = 0
        var documentInvalidations = 0
        var lastImageKey = baseImageKey
        var lastDocumentKey = baseDocumentKey

        for ch in "2026Spring" {
            watermark.append(ch)
            let nextImageKey = TimetableImageExportKey(
                isLocalExport: true,
                semesterId: "sem-1",
                week: 1,
                showTeacher: true,
                showPeriodTimes: true,
                showWeekend: true,
                useDarkScheme: false,
                watermark: watermark,
                exportScale: 3.0,
                theme: "native",
                defaultBlockMinutes: 45,
                snapshotRevision: 1
            )
            let nextDocumentKey = TimetableDocumentExportKey(
                isLocalExport: true,
                semesterId: "sem-1",
                showTeacher: true,
                shareDisplayName: "我的课表",
                snapshotRevision: 1
            )
            if nextImageKey != lastImageKey {
                imageInvalidations += 1
                lastImageKey = nextImageKey
            }
            if nextDocumentKey != lastDocumentKey {
                documentInvalidations += 1
                lastDocumentKey = nextDocumentKey
            }
        }

        #expect(imageInvalidations == 10)
        #expect(documentInvalidations == 0)

        let toggledVisualKey = TimetableImageExportKey(
            isLocalExport: true,
            semesterId: "sem-1",
            week: 2,
            showTeacher: true,
            showPeriodTimes: false,
            showWeekend: false,
            useDarkScheme: true,
            watermark: "Goke · 工课",
            exportScale: 2.0,
            theme: "alt",
            defaultBlockMinutes: 50,
            snapshotRevision: 1
        )
        #expect(toggledVisualKey != baseImageKey)
    }

    @Test("Document-affecting changes invalidate document export key while whitespace-only display name edits do not")
    func documentAffectingChangesInvalidateDocumentExportKey() {
        let baseKey = TimetableDocumentExportKey(
            isLocalExport: true,
            semesterId: "sem-1",
            showTeacher: true,
            shareDisplayName: "我的课表",
            snapshotRevision: 1
        )
        let whitespaceOnlyKey = TimetableDocumentExportKey(
            isLocalExport: true,
            semesterId: "sem-1",
            showTeacher: true,
            shareDisplayName: "  我的课表 \n",
            snapshotRevision: 1
        )
        #expect(whitespaceOnlyKey == baseKey)

        let teacherToggled = TimetableDocumentExportKey(
            isLocalExport: true,
            semesterId: "sem-1",
            showTeacher: false,
            shareDisplayName: "我的课表",
            snapshotRevision: 1
        )
        let revisionBumped = TimetableDocumentExportKey(
            isLocalExport: true,
            semesterId: "sem-1",
            showTeacher: true,
            shareDisplayName: "我的课表",
            snapshotRevision: 2
        )
        let renamedDisplay = TimetableDocumentExportKey(
            isLocalExport: true,
            semesterId: "sem-1",
            showTeacher: true,
            shareDisplayName: "新课表",
            snapshotRevision: 1
        )
        let semesterChanged = TimetableDocumentExportKey(
            isLocalExport: true,
            semesterId: "sem-2",
            showTeacher: true,
            shareDisplayName: "我的课表",
            snapshotRevision: 1
        )
        let modeChanged = TimetableDocumentExportKey(
            isLocalExport: false,
            semesterId: "sem-1",
            showTeacher: true,
            shareDisplayName: "我的课表",
            snapshotRevision: 1
        )

        #expect(teacherToggled != baseKey)
        #expect(revisionBumped != baseKey)
        #expect(renamedDisplay != baseKey)
        #expect(semesterChanged != baseKey)
        #expect(modeChanged != baseKey)
    }

    @Test("createPreRestoreSnapshot writes readable bundle, prunes pre-restore files, and throws on failure")
    func createPreRestoreSnapshotWritesPrunesAndPropagatesErrors() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let backupsDir = tempDir.appendingPathComponent("nested/backups", isDirectory: true)
        let snapshot = makeSnapshotWithSemester()

        // Create a regular backup that must NOT be pruned by pre-restore retention.
        try FileManager.default.createDirectory(at: backupsDir, withIntermediateDirectories: true)
        let regularBackup = try DataExportFileService.createLocalBackup(
            snapshot: snapshot,
            nowMillis: 1_700_000_000_000,
            stamp: "20260301-080000",
            directory: backupsDir
        )

        var createdURLs: [URL] = []
        for idx in 0..<5 {
            let url = try DataExportFileService.createPreRestoreSnapshot(
                snapshot: snapshot,
                nowMillis: 1_700_000_000_000 + Int64(idx * 1000),
                stamp: "20260302-12000\(idx)",
                directory: backupsDir,
                keep: 3
            )
            let modDate = Date(timeIntervalSince1970: 1_700_000_000 + Double(idx * 100))
            try FileManager.default.setAttributes([.modificationDate: modDate], ofItemAtPath: url.path)
            createdURLs.append(url)
        }

        // Write one more so pruning runs with deterministic timestamps.
        let newest = try DataExportFileService.createPreRestoreSnapshot(
            snapshot: snapshot,
            nowMillis: 1_700_000_010_000,
            stamp: "20260302-120009",
            directory: backupsDir,
            keep: 3
        )
        #expect(newest.lastPathComponent.hasPrefix(DataExportFileService.preRestorePrefix))

        let listed = DataExportFileService.listBackupFiles(in: backupsDir)
        let preRestoreFiles = listed.filter { $0.name.hasPrefix(DataExportFileService.preRestorePrefix) }
        #expect(preRestoreFiles.count == 3)
        #expect(FileManager.default.fileExists(atPath: regularBackup.path))

        let decoded = try BackupCodec.decode(try String(contentsOf: newest, encoding: .utf8))
        #expect(decoded.version == 1)
        #expect(decoded.snapshot.semesters.count == 1)
        #expect(decoded.snapshot.courses.count == 1)

        // Blocking file as directory causes snapshot creation to throw.
        let blockingFile = tempDir.appendingPathComponent("not-a-dir")
        try Data("occupied".utf8).write(to: blockingFile)
        #expect(throws: Error.self) {
            try DataExportFileService.createPreRestoreSnapshot(
                snapshot: snapshot,
                nowMillis: 1_700_000_020_000,
                stamp: "20260302-120010",
                directory: blockingFile
            )
        }
    }

    @Test("BackupCodec.decode rejects backup schema versions above or below 1 with update prompt")
    func backupCodecRejectsUnsupportedVersions() throws {
        let futureJson = """
            {
              "app": "goke-ios",
              "version": 2,
              "exportedAt": 1766486400000,
              "snapshot": {
                "semesters": [],
                "courses": [],
                "exceptions": [],
                "events": [],
                "tasks": [],
                "lists": []
              }
            }
            """
        do {
            _ = try BackupCodec.decode(futureJson)
            Issue.record("Expected BackupCodecError.unsupportedVersion for version 2")
        } catch let error as BackupCodecError {
            #expect(error == .unsupportedVersion(found: 2, minSupported: 1, maxSupported: 1))
            #expect(error.localizedDescription.contains("更新"))
            #expect(error.localizedDescription.contains("v2"))
        }

        let zeroJson = """
            {
              "app": "goke-ios",
              "version": 0,
              "exportedAt": 1766486400000,
              "snapshot": {}
            }
            """
        #expect(throws: BackupCodecError.unsupportedVersion(found: 0, minSupported: 1, maxSupported: 1)) {
            _ = try BackupCodec.decode(zeroJson)
        }

        let negativeJson = """
            {
              "app": "goke-ios",
              "version": -1,
              "exportedAt": 1766486400000,
              "snapshot": {}
            }
            """
        #expect(throws: BackupCodecError.unsupportedVersion(found: -1, minSupported: 1, maxSupported: 1)) {
            _ = try BackupCodec.decode(negativeJson)
        }
    }
}
