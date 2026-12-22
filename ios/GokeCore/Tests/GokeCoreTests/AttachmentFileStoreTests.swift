import Foundation
import Testing
@testable import GokeCore

private final class SignalGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var signaled = false

    func signal() {
        condition.lock()
        signaled = true
        condition.broadcast()
        condition.unlock()
    }

    func wait() {
        condition.lock()
        while !signaled {
            condition.wait()
        }
        condition.unlock()
    }
}

private final class AsyncSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private var continuation: CheckedContinuation<Void, Never>?

    func signal() {
        lock.lock()
        fired = true
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume()
    }

    func wait() async {
        await withCheckedContinuation { cont in
            lock.lock()
            if fired {
                lock.unlock()
                cont.resume()
            } else {
                continuation = cont
                lock.unlock()
            }
        }
    }
}

@Suite("AttachmentFileStore Async I/O")
struct AttachmentFileStoreTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("goke-attachment-tests-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("importImageDataAsync detects PNG signature, preserves metadata, and writes atomically")
    func importImageDataAsyncPNGAndJPEG() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02])
        let pngAtt = try #require(
            await AttachmentFileStore.importImageDataAsync(
                pngBytes,
                in: dir,
                suggestedName: "  课堂笔记.png  "
            )
        )
        #expect(pngAtt.name == "课堂笔记.png")
        #expect(pngAtt.mime == "image/png")
        #expect(pngAtt.file.hasSuffix(".png"))
        #expect(pngAtt.isImage)
        #expect(try Data(contentsOf: AttachmentFileStore.fileURL(for: pngAtt, in: dir)) == pngBytes)

        let jpgBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let jpgAtt = try #require(
            await AttachmentFileStore.importImageDataAsync(
                jpgBytes,
                in: dir,
                suggestedName: "   "
            )
        )
        #expect(jpgAtt.name == "图片.jpg")
        #expect(jpgAtt.mime == "image/jpeg")
        #expect(jpgAtt.file.hasSuffix(".jpg"))
        #expect(try Data(contentsOf: AttachmentFileStore.fileURL(for: jpgAtt, in: dir)) == jpgBytes)

        let emptyResult = await AttachmentFileStore.importImageDataAsync(Data(), in: dir)
        #expect(emptyResult == nil)
    }

    @Test("importFileURLAsync copies file bytes and preserves filename and MIME metadata")
    func importFileURLAsyncPreservesMetadata() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sourceURL = dir.appendingPathComponent("实验报告.PDF")
        let payload = Data("%PDF-1.4\nhello".utf8)
        try payload.write(to: sourceURL)

        let storageDir = dir.appendingPathComponent("storage", isDirectory: true)
        try FileManager.default.createDirectory(at: storageDir, withIntermediateDirectories: true)

        let att = try #require(
            await AttachmentFileStore.importFileURLAsync(sourceURL, in: storageDir) { ext in
                ext == "pdf" ? "application/pdf" : nil
            }
        )
        #expect(att.name == "实验报告.PDF")
        #expect(att.mime == "application/pdf")
        #expect(att.file.hasSuffix(".pdf"))
        #expect(!att.isImage)
        #expect(try Data(contentsOf: AttachmentFileStore.fileURL(for: att, in: storageDir)) == payload)

        let missingURL = dir.appendingPathComponent("does-not-exist.txt")
        #expect(await AttachmentFileStore.importFileURLAsync(missingURL, in: storageDir) == nil)
    }

    @Test("importEncodedImageAsync executes encoding off MainActor and falls back to JPEG")
    @MainActor
    func importEncodedImageAsyncOffMainActorAndFallback() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let encodingStarted = AsyncSignal()
        let allowFinish = SignalGate()
        var mainActorProgressedWhileEncoding = false
        let pngPayload = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        let importTask = Task {
            await AttachmentFileStore.importEncodedImageAsync(
                in: dir,
                encodePNG: {
                    encodingStarted.signal()
                    allowFinish.wait()
                    return pngPayload
                },
                encodeJPEG: { nil }
            )
        }

        await encodingStarted.wait()
        // If encoding were running on @MainActor, this code could never execute while allowFinish is blocked.
        mainActorProgressedWhileEncoding = true
        allowFinish.signal()

        let pngAtt = try #require(await importTask.value)
        #expect(mainActorProgressedWhileEncoding)
        #expect(pngAtt.name == "剪贴板图片.png")
        #expect(pngAtt.mime == "image/png")
        #expect(pngAtt.file.hasSuffix(".png"))
        #expect(try Data(contentsOf: AttachmentFileStore.fileURL(for: pngAtt, in: dir)) == pngPayload)

        let jpegPayload = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let jpegAtt = try #require(
            await AttachmentFileStore.importEncodedImageAsync(
                in: dir,
                encodePNG: { nil },
                encodeJPEG: { jpegPayload }
            )
        )
        #expect(jpegAtt.name == "剪贴板图片.jpg")
        #expect(jpegAtt.mime == "image/jpeg")
        #expect(jpegAtt.file.hasSuffix(".jpg"))
        #expect(try Data(contentsOf: AttachmentFileStore.fileURL(for: jpegAtt, in: dir)) == jpegPayload)

        let noneAtt = await AttachmentFileStore.importEncodedImageAsync(
            in: dir,
            encodePNG: { nil },
            encodeJPEG: { nil }
        )
        #expect(noneAtt == nil)
    }

    @Test("fileExistsAsync and existingFilesAsync accurately resolve existing and missing files")
    func fileExistsAsyncAndBatchCheck() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let existing = try #require(
            await AttachmentFileStore.importImageDataAsync(
                Data([0x89, 0x50, 0x4E, 0x47]),
                in: dir,
                suggestedName: "ok.png"
            )
        )
        let missing = Attachment(name: "missing.pdf", mime: "application/pdf", file: "missing.pdf")

        #expect(await AttachmentFileStore.fileExistsAsync(for: existing, in: dir))
        #expect(!(await AttachmentFileStore.fileExistsAsync(for: missing, in: dir)))

        let batch = await AttachmentFileStore.existingFilesAsync(for: [existing, missing], in: dir)
        #expect(batch == Set([existing.file]))

        let emptyBatch = await AttachmentFileStore.existingFilesAsync(for: [], in: dir)
        #expect(emptyBatch.isEmpty)
    }
}
