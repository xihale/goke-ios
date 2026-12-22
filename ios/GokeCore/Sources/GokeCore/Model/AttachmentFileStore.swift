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
            for attachment in attachments {
                if fileExists(for: attachment, in: directoryURL) {
                    existing.insert(attachment.file)
                }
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
        preferredMIME: String? = nil
    ) -> Attachment? {
        guard !data.isEmpty else { return nil }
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
        let target = directoryURL.appendingPathComponent(fileName)
        do {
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
        preferredMIME: String? = nil
    ) async -> Attachment? {
        await Task.detached(priority: .userInitiated) {
            importImageData(
                data,
                in: directoryURL,
                suggestedName: suggestedName,
                preferredExtension: preferredExtension,
                preferredMIME: preferredMIME
            )
        }.value
    }

    /// Copies a user-selected file URL into `directoryURL` atomically.
    public static func importFileURL(
        _ url: URL,
        in directoryURL: URL,
        mimeResolver: ((String) -> String?)? = nil
    ) -> Attachment? {
        #if canImport(Darwin)
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        #endif
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        let ext = url.pathExtension.isEmpty ? "bin" : url.pathExtension.lowercased()
        let mime = mimeResolver?(ext) ?? "application/octet-stream"
        let fileName = "\(UUID().uuidString.lowercased()).\(ext)"
        let target = directoryURL.appendingPathComponent(fileName)
        do {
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
        mimeResolver: (@Sendable (String) -> String?)? = nil
    ) async -> Attachment? {
        await Task.detached(priority: .userInitiated) {
            importFileURL(url, in: directoryURL, mimeResolver: mimeResolver)
        }.value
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
