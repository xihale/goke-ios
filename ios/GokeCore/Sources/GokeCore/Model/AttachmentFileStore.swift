import Foundation

/// Cross-platform, pure-Foundation file I/O helpers for todo attachments.
///
/// All `Async` variants execute disk reads, atomic writes, image encoding, and existence probes
/// inside `Task.detached` so callers on `@MainActor` (such as SwiftUI views) never block the main thread.
public enum AttachmentFileStore {
    public static func fileURL(for attachment: Attachment, in directoryURL: URL) -> URL? {
        attachment.resolvedFileURL(in: directoryURL)
    }

    public static func fileExists(for attachment: Attachment, in directoryURL: URL) -> Bool {
        guard let url = fileURL(for: attachment, in: directoryURL) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// Checks whether a single attachment file exists on disk off `@MainActor`.
    public static func fileExistsAsync(for attachment: Attachment, in directoryURL: URL) async -> Bool {
        await Task.detached(priority: .utility) {
            fileExists(for: attachment, in: directoryURL)
        }.value
    }

    /// Batch-checks which attachments exist on disk off `@MainActor`, returning their relative `file` names.
    public static func existingFilesAsync(
        for attachments: [Attachment],
        in directoryURL: URL
    ) async -> Set<String> {
        guard !attachments.isEmpty else { return [] }
        return await Task.detached(priority: .utility) {
            var existing = Set<String>()
            existing.reserveCapacity(attachments.count)
            for attachment in attachments where fileExists(for: attachment, in: directoryURL) {
                existing.insert(attachment.file)
            }
            return existing
        }.value
    }

    /// Writes raw image bytes into `directoryURL` atomically and returns a new `Attachment` record.
    public static func importImageData(
        _ data: Data,
        in directoryURL: URL,
        suggestedName: String? = nil,
        preferredExtension: String? = nil,
        preferredMIME: String? = nil,
        maxBytes: Int = Attachment.maxAttachmentBytes
    ) -> Attachment? {
        guard !data.isEmpty, data.count <= maxBytes else { return nil }
        let ext: String
        let mime: String
        if preferredExtension != nil || preferredMIME != nil {
            ext = preferredExtension ?? "jpg"
            mime = preferredMIME ?? "image/jpeg"
        } else if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            ext = "png"
            mime = "image/png"
        } else {
            ext = "jpg"
            mime = "image/jpeg"
        }
        let fileName = "\(UUID().uuidString.lowercased()).\(ext)"
        guard let target = Attachment.resolvedFileURL(for: fileName, in: directoryURL) else { return nil }
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
            let displayName = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalName = (displayName?.isEmpty == false) ? displayName! : "图片.\(ext)"
            return Attachment(name: finalName, mime: mime, file: fileName)
        } catch {
            return nil
        }
    }

    /// Writes raw image bytes into `directoryURL` atomically off `@MainActor`.
    public static func importImageDataAsync(
        _ data: Data,
        in directoryURL: URL,
        suggestedName: String? = nil,
        preferredExtension: String? = nil,
        preferredMIME: String? = nil,
        maxBytes: Int = Attachment.maxAttachmentBytes
    ) async -> Attachment? {
        await Task.detached(priority: .userInitiated) {
            importImageData(
                data,
                in: directoryURL,
                suggestedName: suggestedName,
                preferredExtension: preferredExtension,
                preferredMIME: preferredMIME,
                maxBytes: maxBytes
            )
        }.value
    }

    /// Copies a user-selected file URL into `directoryURL` atomically (enforcing `maxBytes`, default 20 MB).
    public static func importFileURL(
        _ url: URL,
        in directoryURL: URL,
        mimeResolver: ((String) -> String?)? = nil,
        maxBytes: Int = Attachment.maxAttachmentBytes
    ) -> Attachment? {
        #if canImport(Darwin)
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
            }
        #endif
        if let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
            fileSize > maxBytes
        {
            return nil
        }
        guard let data = try? Data(contentsOf: url), !data.isEmpty, data.count <= maxBytes else { return nil }
        let ext = url.pathExtension.isEmpty ? "bin" : url.pathExtension.lowercased()
        let mime = mimeResolver?(ext) ?? "application/octet-stream"
        let fileName = "\(UUID().uuidString.lowercased()).\(ext)"
        guard let target = Attachment.resolvedFileURL(for: fileName, in: directoryURL) else { return nil }
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
            let displayName = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalName = displayName.isEmpty ? "附件.\(ext)" : displayName
            return Attachment(name: finalName, mime: mime, file: fileName)
        } catch {
            return nil
        }
    }

    /// Copies a user-selected file URL into `directoryURL` atomically off `@MainActor`.
    public static func importFileURLAsync(
        _ url: URL,
        in directoryURL: URL,
        mimeResolver: (@Sendable (String) -> String?)? = nil,
        maxBytes: Int = Attachment.maxAttachmentBytes
    ) async -> Attachment? {
        await Task.detached(priority: .userInitiated) {
            importFileURL(url, in: directoryURL, mimeResolver: mimeResolver, maxBytes: maxBytes)
        }.value
    }

    public static func fileExists(fileName: String, in directoryURL: URL) -> Bool {
        guard let url = Attachment.resolvedFileURL(for: fileName, in: directoryURL) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    public static func readData(
        fileName: String,
        in directoryURL: URL,
        maxBytes: Int = Attachment.maxAttachmentBytes
    ) -> Data? {
        guard let url = Attachment.resolvedFileURL(for: fileName, in: directoryURL) else { return nil }
        if let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
            fileSize > maxBytes
        {
            return nil
        }
        guard let data = try? Data(contentsOf: url), data.count <= maxBytes else { return nil }
        return data
    }

    @discardableResult
    public static func writeData(
        _ data: Data,
        fileName: String,
        in directoryURL: URL,
        maxBytes: Int = Attachment.maxAttachmentBytes
    ) -> Bool {
        guard !data.isEmpty, data.count <= maxBytes else { return false }
        guard let target = Attachment.resolvedFileURL(for: fileName, in: directoryURL) else { return false }
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    public static func delete(fileName: String, in directoryURL: URL) -> Bool {
        guard let target = Attachment.resolvedFileURL(for: fileName, in: directoryURL) else { return false }
        do {
            try FileManager.default.removeItem(at: target)
            return true
        } catch {
            return false
        }
    }

    public static func listFileNames(in directoryURL: URL) -> Set<String> {
        guard
            let urls = try? FileManager.default.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return []
        }
        var names = Set<String>()
        for url in urls {
            let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile ?? false
            let name = url.lastPathComponent
            if isFile && Attachment.isSafeFileName(name) {
                names.insert(name)
            }
        }
        return names
    }

    /// Removes local attachment binaries in `directoryURL` that have zero references across
    /// all courses and tasks in `snapshot` (and are not in `extraKeep`).
    @discardableResult
    public static func pruneOrphans(
        in directoryURL: URL,
        snapshot: AppSnapshot,
        extraKeep: Set<String> = [],
        includeDeleted: Bool = false
    ) -> Int {
        let stored = listFileNames(in: directoryURL)
        guard !stored.isEmpty else { return 0 }
        let orphans = AttachmentRefs.orphanFileNames(
            storedFiles: stored,
            snapshot: snapshot,
            extraKeep: extraKeep,
            includeDeleted: includeDeleted
        )
        var removed = 0
        for fileName in orphans where delete(fileName: fileName, in: directoryURL) {
            removed += 1
        }
        return removed
    }

    /// Encodes an image (preferring PNG, falling back to JPEG) and writes it atomically off `@MainActor`.
    public static func importEncodedImageAsync(
        in directoryURL: URL,
        encodePNG: @escaping @Sendable () -> Data?,
        encodeJPEG: @escaping @Sendable () -> Data?
    ) async -> Attachment? {
        await Task.detached(priority: .userInitiated) {
            if let pngData = encodePNG() {
                return importImageData(
                    pngData,
                    in: directoryURL,
                    suggestedName: "剪贴板图片.png",
                    preferredExtension: "png",
                    preferredMIME: "image/png"
                )
            }
            if let jpegData = encodeJPEG() {
                return importImageData(
                    jpegData,
                    in: directoryURL,
                    suggestedName: "剪贴板图片.jpg",
                    preferredExtension: "jpg",
                    preferredMIME: "image/jpeg"
                )
            }
            return nil
        }.value
    }
}
