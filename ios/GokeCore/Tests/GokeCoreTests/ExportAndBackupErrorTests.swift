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
}
