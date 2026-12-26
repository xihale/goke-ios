import Foundation
import GokeCore
import GokeShared
import ImageIO
import Photos
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Bounded Image & Aspect Ratio Memory Cache

private final class TodoAttachmentMemoryCache: @unchecked Sendable {
    static let shared = TodoAttachmentMemoryCache()

    private let imageCache: NSCache<NSString, UIImage>
    private let aspectLock = NSLock()
    private var aspectRatios: [String: CGFloat] = [:]
    private var memoryWarningObserver: NSObjectProtocol?

    private init() {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.countLimit = 48
        self.imageCache = cache

        self.memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.purgeImages()
        }
    }

    deinit {
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func image(forKey key: String) -> UIImage? {
        imageCache.object(forKey: key as NSString)
    }

    func insertImage(_ image: UIImage, forKey key: String) {
        let cost: Int
        if let cgImage = image.cgImage {
            cost = cgImage.bytesPerRow * cgImage.height
        } else {
            let rawCost = image.size.width * image.scale * image.size.height * image.scale * 4
            if rawCost.isFinite && rawCost >= 0 && rawCost < CGFloat(Int.max) {
                cost = Int(rawCost)
            } else {
                cost = 1
            }
        }
        imageCache.setObject(image, forKey: key as NSString, cost: max(1, cost))
    }

    func purgeImages() {
        imageCache.removeAllObjects()
    }

    func aspectRatio(for file: String) -> CGFloat? {
        aspectLock.lock()
        defer { aspectLock.unlock() }
        return aspectRatios[file]
    }

    func setAspectRatio(_ ratio: CGFloat, for file: String) {
        aspectLock.lock()
        defer { aspectLock.unlock() }
        if aspectRatios.count >= 256, aspectRatios[file] == nil {
            aspectRatios.removeAll(keepingCapacity: true)
        }
        aspectRatios[file] = ratio
    }

    func removeAspectRatio(for file: String) {
        aspectLock.lock()
        defer { aspectLock.unlock() }
        aspectRatios.removeValue(forKey: file)
    }
}

// MARK: - Local Attachment Storage

/// Manages app-private local storage for todo image/file attachments (`attachments/<uuid>.<ext>`),
/// matching Android's `Attachments.kt` where records store only relative filenames.
enum TodoAttachmentStore {
    private static let directoryName = "attachments"

    private static let cachedDirectoryURL: URL = {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Goke", isDirectory: true)
            .appendingPathComponent(directoryName, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }()

    private static func imageCacheKey(for attachment: Attachment, maxPixelSize: CGFloat) -> String {
        let safePixelSize: Int =
            if maxPixelSize.isFinite && maxPixelSize >= 0 && maxPixelSize < CGFloat(Int.max) {
                Int(maxPixelSize)
            } else {
                64
            }
        return "\(attachment.file)@\(max(64, safePixelSize))"
    }

    static func directoryURL() -> URL {
        cachedDirectoryURL
    }

    static func fileURL(for attachment: Attachment) -> URL? {
        AttachmentFileStore.fileURL(for: attachment, in: cachedDirectoryURL)
    }

    static func fileExists(for attachment: Attachment) -> Bool {
        AttachmentFileStore.fileExists(for: attachment, in: cachedDirectoryURL)
    }

    static func fileExistsAsync(for attachment: Attachment) async -> Bool {
        await AttachmentFileStore.fileExistsAsync(for: attachment, in: cachedDirectoryURL)
    }

    static func existingFilesAsync(for attachments: [Attachment]) async -> Set<String> {
        await AttachmentFileStore.existingFilesAsync(for: attachments, in: cachedDirectoryURL)
    }

    static func fileExists(fileName: String) -> Bool {
        AttachmentFileStore.fileExists(fileName: fileName, in: cachedDirectoryURL)
    }

    static func readData(fileName: String) -> Data? {
        AttachmentFileStore.readData(fileName: fileName, in: cachedDirectoryURL)
    }

    @discardableResult
    static func writeData(_ data: Data, fileName: String) -> Bool {
        AttachmentFileStore.writeData(data, fileName: fileName, in: cachedDirectoryURL)
    }

    @discardableResult
    static func pruneOrphansAsync(
        snapshot: AppSnapshot,
        extraKeep: Set<String> = []
    ) async -> Int {
        let dir = cachedDirectoryURL
        return await Task.detached(priority: .utility) {
            AttachmentFileStore.pruneOrphans(in: dir, snapshot: snapshot, extraKeep: extraKeep)
        }.value
    }

    /// O(1) memory-only aspect-ratio lookup (never hits disk; safe in SwiftUI `body`).
    static func cachedAspectRatio(for attachment: Attachment) -> CGFloat? {
        TodoAttachmentMemoryCache.shared.aspectRatio(for: attachment.file)
    }

    /// Reads natural pixel aspect ratio (`width / height`, EXIF-oriented) via `CGImageSource` without decoding bitmaps,
    /// caching the result in memory.
    static func imageAspectRatio(for attachment: Attachment) -> CGFloat? {
        if let cached = TodoAttachmentMemoryCache.shared.aspectRatio(for: attachment.file) {
            return cached
        }
        guard let url = fileURL(for: attachment),
            FileManager.default.fileExists(atPath: url.path),
            let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
            let h = props[kCGImagePropertyPixelHeight] as? CGFloat,
            w > 0, h > 0
        else { return nil }
        let orientation = (props[kCGImagePropertyOrientation] as? UInt32) ?? 1
        // EXIF orientations 5..8 rotate 90°/270° and swap width/height.
        let ratio = (5...8).contains(orientation) ? (h / w) : (w / h)
        TodoAttachmentMemoryCache.shared.setAspectRatio(ratio, for: attachment.file)
        return ratio
    }

    /// Resolves `imageAspectRatio` off the main thread when not already cached in memory.
    static func loadAspectRatio(for attachment: Attachment) async -> CGFloat? {
        if let cached = cachedAspectRatio(for: attachment) {
            return cached
        }
        return await Task.detached(priority: .utility) {
            imageAspectRatio(for: attachment)
        }.value
    }

    /// Writes raw image bytes into the private attachments directory and returns a new `Attachment` record.
    static func importImageData(
        _ data: Data,
        suggestedName: String? = nil,
        contentType: UTType? = nil
    ) -> Attachment? {
        let preferredExt = contentType.map { $0.preferredFilenameExtension ?? "jpg" }
        let preferredMime = contentType.map { $0.preferredMIMEType ?? "image/jpeg" }
        return AttachmentFileStore.importImageData(
            data,
            in: cachedDirectoryURL,
            suggestedName: suggestedName,
            preferredExtension: preferredExt,
            preferredMIME: preferredMime
        )
    }

    /// Writes raw image bytes into the private attachments directory off `@MainActor`.
    static func importImageDataAsync(
        _ data: Data,
        suggestedName: String? = nil,
        contentType: UTType? = nil
    ) async -> Attachment? {
        let preferredExt = contentType.map { $0.preferredFilenameExtension ?? "jpg" }
        let preferredMime = contentType.map { $0.preferredMIMEType ?? "image/jpeg" }
        return await AttachmentFileStore.importImageDataAsync(
            data,
            in: cachedDirectoryURL,
            suggestedName: suggestedName,
            preferredExtension: preferredExt,
            preferredMIME: preferredMime
        )
    }

    /// Copies a user-selected file URL (e.g. from `.fileImporter`) into private attachment storage.
    static func importFileURL(_ url: URL) -> Attachment? {
        AttachmentFileStore.importFileURL(url, in: cachedDirectoryURL) { ext in
            UTType(filenameExtension: ext)?.preferredMIMEType
        }
    }

    /// Copies a user-selected file URL (e.g. from `.fileImporter`) into private attachment storage off `@MainActor`.
    static func importFileURLAsync(_ url: URL) async -> Attachment? {
        await AttachmentFileStore.importFileURLAsync(url, in: cachedDirectoryURL) { ext in
            UTType(filenameExtension: ext)?.preferredMIMEType
        }
    }

    /// Imports an image from the system clipboard (`UIPasteboard.general`), reading the image on `@MainActor`
    /// and running PNG/JPEG encoding and atomic disk writes off `@MainActor`.
    @MainActor
    static func importImageFromPasteboard() async -> Attachment? {
        guard let image = UIPasteboard.general.image else { return nil }
        return await AttachmentFileStore.importEncodedImageAsync(
            in: cachedDirectoryURL,
            encodePNG: { image.pngData() },
            encodeJPEG: { image.jpegData(compressionQuality: 0.9) }
        )
    }

    static func delete(_ attachment: Attachment) {
        TodoAttachmentMemoryCache.shared.removeAspectRatio(for: attachment.file)
        guard let url = fileURL(for: attachment) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Safely saves an attachment image into the user's Photos library via `PHPhotoLibrary`.
    static func saveToPhotoLibrary(_ attachment: Attachment) async -> (ok: Bool, message: String) {
        guard let url = fileURL(for: attachment),
            await fileExistsAsync(for: attachment)
        else {
            return (false, "图片文件不存在")
        }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            return (false, "请在系统设置中允许写入相册")
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
            }
            return (true, "已保存到相册")
        } catch {
            return (false, "保存失败，请重试")
        }
    }

    /// O(1) memory-cache hit lookup for previously decoded downsampled attachment thumbnails/previews.
    static func cachedImage(for attachment: Attachment, maxPixelSize: CGFloat) -> UIImage? {
        let key = imageCacheKey(for: attachment, maxPixelSize: maxPixelSize)
        return TodoAttachmentMemoryCache.shared.image(forKey: key)
    }

    /// Downsamples an image file using `CGImageSource` so low-RAM devices avoid full-bitmap OOM,
    /// backed by a bounded `NSCache` that purges on memory warnings.
    static func loadDownsampledImage(for attachment: Attachment, maxPixelSize: CGFloat) -> UIImage? {
        let key = imageCacheKey(for: attachment, maxPixelSize: maxPixelSize)
        if let cached = TodoAttachmentMemoryCache.shared.image(forKey: key) {
            return cached
        }
        guard let url = fileURL(for: attachment),
            FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        let decoded: UIImage?
        if let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary) {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(64, Int(maxPixelSize)),
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
                decoded = UIImage(cgImage: cgImage)
            } else {
                decoded = UIImage(contentsOfFile: url.path)
            }
        } else {
            decoded = UIImage(contentsOfFile: url.path)
        }
        if let decoded {
            TodoAttachmentMemoryCache.shared.insertImage(decoded, forKey: key)
        }
        return decoded
    }
}

// MARK: - TodoAttachmentImportModifier

private struct TodoAttachmentImportModifier: ViewModifier {
    @Binding var showFileImporter: Bool
    @Binding var photoPickerItems: [PhotosPickerItem]
    @Binding var isImporting: Bool
    @Binding var attachments: [Attachment]
    @Binding var existingFiles: Set<String>
    let fileUnitLabel: String
    let photoUnitLabel: String
    let onFeedback: @MainActor (String) -> Void

    @Environment(\.gokePerformance) private var performance

    func body(content: Content) -> some View {
        content
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .failure:
                    onFeedback("无法打开所选文件，请检查权限")
                case .success(let urls):
                    guard !urls.isEmpty, !isImporting else { return }
                    isImporting = true
                    Task {
                        defer { isImporting = false }
                        var imported: [Attachment] = []
                        var failedCount = 0
                        for url in urls {
                            if let att = await TodoAttachmentStore.importFileURLAsync(url) {
                                imported.append(att)
                            } else {
                                failedCount += 1
                            }
                        }
                        if !imported.isEmpty {
                            for att in imported where !att.isImage {
                                existingFiles.insert(att.file)
                            }
                            withAnimation(GokeMotion.snappy(policy: performance)) {
                                attachments.append(contentsOf: imported)
                            }
                        }
                        if failedCount > 0 {
                            onFeedback(
                                imported.isEmpty
                                    ? "附件导入失败，请检查文件权限或格式"
                                    : "已导入 \(imported.count) \(fileUnitLabel)，\(failedCount) 个失败"
                            )
                        }
                    }
                }
            }
            .onChange(of: photoPickerItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                let itemsToLoad = newItems
                photoPickerItems = []
                guard !isImporting else { return }
                isImporting = true
                Task {
                    defer { isImporting = false }
                    var imported: [Attachment] = []
                    var failedCount = 0
                    for item in itemsToLoad {
                        if let data = try? await item.loadTransferable(type: Data.self) {
                            let contentType = item.supportedContentTypes.first(where: { $0.conforms(to: .image) })
                            if let attachment = await TodoAttachmentStore.importImageDataAsync(
                                data, contentType: contentType)
                            {
                                imported.append(attachment)
                            } else {
                                failedCount += 1
                            }
                        } else {
                            failedCount += 1
                        }
                    }
                    if !imported.isEmpty {
                        withAnimation(GokeMotion.snappy(policy: performance)) {
                            attachments.append(contentsOf: imported)
                        }
                    }
                    if failedCount > 0 {
                        onFeedback(
                            imported.isEmpty
                                ? "图片导入失败，请重试"
                                : "已导入 \(imported.count) \(photoUnitLabel)，\(failedCount) 张失败"
                        )
                    }
                }
            }
    }
}

@MainActor
extension View {
    func todoAttachmentImporters(
        showFileImporter: Binding<Bool>,
        photoPickerItems: Binding<[PhotosPickerItem]>,
        isImporting: Binding<Bool>,
        attachments: Binding<[Attachment]>,
        existingFiles: Binding<Set<String>>,
        fileUnitLabel: String,
        photoUnitLabel: String,
        onFeedback: @escaping @MainActor (String) -> Void
    ) -> some View {
        modifier(
            TodoAttachmentImportModifier(
                showFileImporter: showFileImporter,
                photoPickerItems: photoPickerItems,
                isImporting: isImporting,
                attachments: attachments,
                existingFiles: existingFiles,
                fileUnitLabel: fileUnitLabel,
                photoUnitLabel: photoUnitLabel,
                onFeedback: onFeedback
            )
        )
    }
}

// MARK: - TodoAttachmentEditorView

/// Inline todo attachment editor supporting aspect-ratio-aware 1-col images, crisp square 2/3-col
/// grids, `PhotosPicker` & `.fileImporter` (optional when bottom bar hosts 1-tap triggers),
/// clipboard paste, non-image file chips, deferred deletion, and upgraded full-screen image viewer.
struct TodoAttachmentEditorView: View {
    @Binding var attachments: [Attachment]
    var imageColumns: Binding<Int?>?
    var allowEditing: Bool
    var showPrimaryPickers: Bool
    var showFiles: Bool

    @Environment(\.gokePerformance) private var performance
    @Environment(\.scenePhase) private var scenePhase

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var isImporting: Bool = false
    @State private var showFileImporter: Bool = false
    @State private var localColumns: Int?
    @State private var pasteFeedback: String?
    @State private var viewerSelection: ImageViewerSelection?
    @State private var measuredWidth: CGFloat = 340
    @State private var aspectRatios: [String: CGFloat] = [:]
    @State private var hasClipboardImage: Bool = false
    @State private var existingFiles: Set<String> = []

    init(
        attachments: Binding<[Attachment]>,
        imageColumns: Binding<Int?>? = nil,
        allowEditing: Bool = true,
        showPrimaryPickers: Bool = true,
        showFiles: Bool = true
    ) {
        self._attachments = attachments
        self.imageColumns = imageColumns
        self.allowEditing = allowEditing
        self.showPrimaryPickers = showPrimaryPickers
        self.showFiles = showFiles
    }

    private struct ImageViewerSelection: Identifiable, Hashable {
        let id = UUID()
        let startIndex: Int
    }

    private var images: [Attachment] {
        attachments.filter(\.isImage)
    }

    private var files: [Attachment] {
        attachments.filter { !$0.isImage }
    }

    private var activeColumns: Int {
        let overrideCols = imageColumns?.wrappedValue ?? localColumns
        if let overrideCols {
            return min(max(overrideCols, 1), 3)
        }
        switch images.count {
        case ...1: return 1
        case 2...4: return 2
        default: return 3
        }
    }

    private func setColumns(_ next: Int) {
        if let imageColumns {
            imageColumns.wrappedValue = next
        } else {
            localColumns = next
        }
    }

    var body: some View {
        let canPasteFromClipboard = allowEditing && hasClipboardImage
        let showHeaderBar = allowEditing && (showPrimaryPickers || canPasteFromClipboard || images.count > 1)
        let importingTitle = isImporting ? "正在导入…" : "图片"

        VStack(alignment: .leading, spacing: GokeSpacing.sm) {
            if showHeaderBar {
                HStack(spacing: GokeSpacing.sm) {
                    if showPrimaryPickers {
                        PhotosPicker(
                            selection: $pickerItems,
                            maxSelectionCount: 9,
                            matching: .images,
                            photoLibrary: .shared()
                        ) {
                            Label(importingTitle, systemImage: "photo.badge.plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isImporting)

                        Button {
                            showFileImporter = true
                        } label: {
                            Label("文件", systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isImporting)
                    }

                    if showPrimaryPickers || canPasteFromClipboard {
                        Button {
                            guard !isImporting else { return }
                            isImporting = true
                            Task {
                                defer { isImporting = false }
                                if let pasted = await TodoAttachmentStore.importImageFromPasteboard() {
                                    withAnimation(GokeMotion.snappy(policy: performance)) {
                                        attachments.append(pasted)
                                    }
                                    pasteFeedback = nil
                                } else {
                                    pasteFeedback = "剪贴板无图片"
                                }
                            }
                        } label: {
                            Label("粘贴", systemImage: "doc.on.clipboard")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isImporting)
                    }

                    Spacer(minLength: 0)

                    if images.count > 1 {
                        Button {
                            let next = activeColumns >= 3 ? 1 : activeColumns + 1
                            withAnimation(GokeMotion.snappy(policy: performance)) {
                                setColumns(next)
                            }
                        } label: {
                            Label("\(activeColumns)列", systemImage: gridIconName(for: activeColumns))
                                .monospacedDigit()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("切换图片网格列数")
                    }
                }

                if let pasteFeedback {
                    Text(pasteFeedback)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !images.isEmpty {
                let gap: CGFloat = activeColumns == 3 ? 6 : 8
                let cornerRadius: CGFloat = activeColumns == 3 ? GokeRadius.sm : GokeRadius.md
                let thumbMaxPixels: CGFloat = (performance.isDegraded || performance.isLowMemoryDevice) ? 420 : 760
                let tileWidth = max(64, (measuredWidth - gap * CGFloat(activeColumns - 1)) / CGFloat(activeColumns))
                let gridColumns = Array(
                    repeating: GridItem(.flexible(), spacing: gap),
                    count: activeColumns
                )

                LazyVGrid(columns: gridColumns, spacing: gap) {
                    ForEach(Array(images.enumerated()), id: \.element.file) { index, attachment in
                        let tileHeight = computedTileHeight(
                            for: attachment,
                            columns: activeColumns,
                            tileWidth: tileWidth
                        )
                        AttachmentThumbnailTile(
                            attachment: attachment,
                            height: tileHeight,
                            cornerRadius: cornerRadius,
                            maxPixelSize: thumbMaxPixels,
                            allowDelete: allowEditing,
                            onTap: {
                                viewerSelection = ImageViewerSelection(startIndex: index)
                            },
                            onDelete: {
                                removeAttachment(attachment)
                            }
                        )
                    }
                }
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear {
                                if geo.size.width > 0 { measuredWidth = geo.size.width }
                            }
                            .onChange(of: geo.size.width) { _, newWidth in
                                if newWidth > 0 { measuredWidth = newWidth }
                            }
                    }
                )
            }

            if showFiles, !files.isEmpty {
                VStack(alignment: .leading, spacing: GokeSpacing.sm) {
                    ForEach(files, id: \.file) { file in
                        HStack(spacing: 8) {
                            Label(file.name, systemImage: "doc")
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            if existingFiles.contains(file.file),
                                let fileURL = TodoAttachmentStore.fileURL(for: file)
                            {
                                ShareLink(item: fileURL) {
                                    Image(systemName: "square.and.arrow.up")
                                }
                                .buttonStyle(.borderless)
                            }
                            if allowEditing {
                                Button(role: .destructive) {
                                    removeAttachment(file)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("移除附件")
                            }
                        }
                    }
                }
            }
        }
        .todoAttachmentImporters(
            showFileImporter: $showFileImporter,
            photoPickerItems: $pickerItems,
            isImporting: $isImporting,
            attachments: $attachments,
            existingFiles: $existingFiles,
            fileUnitLabel: "个",
            photoUnitLabel: "张",
            onFeedback: { pasteFeedback = $0 }
        )
        .onAppear {
            refreshClipboardImageState()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                refreshClipboardImageState()
            }
        }
        .onChange(of: allowEditing) { _, _ in
            refreshClipboardImageState()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in
            refreshClipboardImageState()
        }
        .task(id: showFiles ? files.map(\.file) : []) {
            guard showFiles else {
                existingFiles = []
                return
            }
            let currentFiles = files
            guard !currentFiles.isEmpty else {
                existingFiles = []
                return
            }
            let resolved = await TodoAttachmentStore.existingFilesAsync(for: currentFiles)
            guard !Task.isCancelled else { return }
            existingFiles = resolved
        }
        .task(id: activeColumns == 1 ? images.map(\.file) : []) {
            guard activeColumns == 1 else { return }
            let missing = images.filter { att in
                aspectRatios[att.file] == nil && TodoAttachmentStore.cachedAspectRatio(for: att) == nil
            }
            guard !missing.isEmpty else { return }
            let resolved = await Task.detached(priority: .utility) {
                var out: [String: CGFloat] = [:]
                out.reserveCapacity(missing.count)
                for att in missing {
                    if let ar = TodoAttachmentStore.imageAspectRatio(for: att) {
                        out[att.file] = ar
                    }
                }
                return out
            }.value
            guard !Task.isCancelled, !resolved.isEmpty else { return }
            for (file, ratio) in resolved {
                aspectRatios[file] = ratio
            }
        }
        .fullScreenCover(item: $viewerSelection) { selection in
            TodoImageViewerSheet(
                images: images,
                initialIndex: selection.startIndex,
                onDelete: allowEditing
                    ? { target in
                        removeAttachment(target)
                    } : nil
            )
        }
    }

    private func computedTileHeight(for attachment: Attachment, columns: Int, tileWidth: CGFloat) -> CGFloat {
        if columns > 1 {
            return tileWidth  // Crisp square tiles for 2-col and 3-col
        }
        // 1-col preserves natural aspect ratio clamped to [0.75, 1.75] and height [160, 360].
        // Memory-only lookup here; missing entries are computed asynchronously in `.task` off main thread.
        let rawAR =
            aspectRatios[attachment.file]
            ?? TodoAttachmentStore.cachedAspectRatio(for: attachment)
            ?? 1.4
        let clampedAR = min(max(rawAR, 0.75), 1.75)
        let idealHeight = tileWidth / clampedAR
        return min(max(idealHeight, 160), 360)
    }

    private func removeAttachment(_ target: Attachment) {
        // Defer physical disk deletion (keep file intact on disk so Cancel & Undo never leave broken references).
        withAnimation(GokeMotion.snappy(policy: performance)) {
            attachments.removeAll { $0.file == target.file }
        }
    }

    private func refreshClipboardImageState() {
        guard allowEditing else {
            hasClipboardImage = false
            return
        }
        hasClipboardImage = UIPasteboard.general.hasImages
    }

    private func gridIconName(for cols: Int) -> String {
        switch cols {
        case 1: "rectangle.grid.1x2"
        case 2: "square.grid.2x2"
        default: "square.grid.3x3"
        }
    }
}

// MARK: - Thumbnail Tile

private struct AttachmentThumbnailTile: View {
    @Environment(\.gokeTheme) private var theme

    let attachment: Attachment
    let height: CGFloat
    let cornerRadius: CGFloat
    let maxPixelSize: CGFloat
    let allowDelete: Bool
    let onTap: () -> Void
    let onDelete: () -> Void

    @State private var image: UIImage?

    init(
        attachment: Attachment,
        height: CGFloat,
        cornerRadius: CGFloat,
        maxPixelSize: CGFloat,
        allowDelete: Bool,
        onTap: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.attachment = attachment
        self.height = height
        self.cornerRadius = cornerRadius
        self.maxPixelSize = maxPixelSize
        self.allowDelete = allowDelete
        self.onTap = onTap
        self.onDelete = onDelete
        self._image = State(
            initialValue: TodoAttachmentStore.cachedImage(for: attachment, maxPixelSize: maxPixelSize)
        )
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: onTap) {
                Group {
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack {
                            theme.secondaryFill
                            Image(systemName: "photo")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
            .buttonStyle(.plain)

            if allowDelete {
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.black.opacity(0.55))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("移除图片附件")
            }
        }
        .task(id: "\(attachment.file)@\(Int(maxPixelSize))") {
            let fileAttachment = attachment
            let limit = maxPixelSize
            if let cached = TodoAttachmentStore.cachedImage(for: fileAttachment, maxPixelSize: limit) {
                image = cached
                return
            }
            let loaded = await Task.detached(priority: .userInitiated) {
                TodoAttachmentStore.loadDownsampledImage(for: fileAttachment, maxPixelSize: limit)
            }.value
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

// MARK: - Full-Screen Image Viewer (Tap Chrome, Swipe-Down Dismiss, Clamped Pan, Zoom Badge, Save to Photos)

struct TodoImageViewerSheet: View {
    let images: [Attachment]
    let initialIndex: Int
    let onDelete: ((Attachment) -> Void)?

    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.dismiss) private var dismiss

    @State private var currentIndex: Int
    @State private var showChrome: Bool = true
    @State private var showDeleteConfirm: Bool = false
    @State private var currentScale: CGFloat = 1.0
    @State private var zoomResetToken: Int = 0
    @State private var dismissDragY: CGFloat = 0
    @State private var saveCount: Int = 0
    @State private var saveErrorCount: Int = 0
    @State private var existingImageFiles: Set<String> = []

    init(
        images: [Attachment],
        initialIndex: Int,
        onDelete: ((Attachment) -> Void)? = nil
    ) {
        self.images = images
        self.initialIndex = initialIndex
        self.onDelete = onDelete
        self._currentIndex = State(initialValue: max(0, min(initialIndex, max(0, images.count - 1))))
    }

    private var currentAttachment: Attachment? {
        guard images.indices.contains(currentIndex) else { return nil }
        return images[currentIndex]
    }

    private var backdropOpacity: Double {
        let progress = min(1.0, max(0.0, Double(abs(dismissDragY)) / 260.0))
        return max(0.2, 1.0 - progress * 0.8)
    }

    private var dragScaleFactor: CGFloat {
        let progress = min(1.0, max(0.0, abs(dismissDragY) / 360.0))
        return 1.0 - progress * 0.14
    }

    var body: some View {
        NavigationStack {
            viewerContent
                .navigationBarTitleDisplayMode(.inline)
                .navigationTitle(images.count > 1 ? "\(currentIndex + 1) / \(images.count)" : "")
                .toolbar { viewerToolbar }
                .toolbar(showChrome ? .visible : .hidden, for: .navigationBar)
                .toolbar(showChrome ? .visible : .hidden, for: .bottomBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbarColorScheme(.dark, for: .navigationBar, .bottomBar)
                .animation(GokeMotion.snappy(policy: performance), value: showChrome)
        }
        .preferredColorScheme(.dark)
        .gokeToastHost(role: .modal)
        .sensoryFeedback(.success, trigger: saveCount) { _, _ in
            GokeHaptics.isEnabled
        }
        .sensoryFeedback(.error, trigger: saveErrorCount) { _, _ in
            GokeHaptics.isEnabled
        }
        .task(id: images.map(\.file)) {
            let currentImages = images
            guard !currentImages.isEmpty else {
                existingImageFiles = []
                return
            }
            let resolved = await TodoAttachmentStore.existingFilesAsync(for: currentImages)
            guard !Task.isCancelled else { return }
            existingImageFiles = resolved
        }
    }

    @ToolbarContentBuilder
    private var viewerToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("完成") { dismiss() }
                .accessibilityLabel("关闭预览")
        }
        if currentScale > 1.05 {
            ToolbarItem(placement: .principal) {
                Button {
                    zoomResetToken &+= 1
                } label: {
                    Text(String(format: "%.1f×", currentScale))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                }
                .accessibilityLabel("重置缩放至 1.0 倍")
            }
        }
        if let current = currentAttachment,
            existingImageFiles.contains(current.file),
            let currentURL = TodoAttachmentStore.fileURL(for: current)
        {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: currentURL) {
                    Label("分享", systemImage: "square.and.arrow.up")
                }
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button {
                    Task {
                        let result = await TodoAttachmentStore.saveToPhotoLibrary(current)
                        if result.ok {
                            saveCount &+= 1
                        } else {
                            saveErrorCount &+= 1
                        }
                        actions.showToast(message: result.message)
                    }
                } label: {
                    Label("保存到相册", systemImage: "square.and.arrow.down")
                }
                Spacer()
                if onDelete != nil {
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
        } else if onDelete != nil {
            ToolbarItemGroup(placement: .bottomBar) {
                Spacer()
                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
    }

    private var viewerContent: some View {
        ZStack {
            Color.black
                .opacity(backdropOpacity)
                .ignoresSafeArea()

            if images.isEmpty {
                ContentUnavailableView("暂无图片", systemImage: "photo")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.paper.ignoresSafeArea())
            } else {
                TabView(selection: $currentIndex) {
                    ForEach(Array(images.enumerated()), id: \.element.file) { index, item in
                        ZoomableAttachmentPage(
                            attachment: item,
                            maxPixelSize: (performance.isDegraded || performance.isLowMemoryDevice) ? 1600 : 2400,
                            resetToken: index == currentIndex ? zoomResetToken : 0,
                            onScaleChanged: { newScale in
                                if index == currentIndex {
                                    currentScale = newScale
                                }
                            },
                            onSingleTap: {
                                withAnimation(GokeMotion.snappy(policy: performance)) {
                                    showChrome.toggle()
                                }
                            },
                            onSwipeDismissChanged: { dy in
                                dismissDragY = dy
                            },
                            onSwipeDismissEnded: { dy, predictedDy in
                                if dy > 110 || predictedDy > 180 {
                                    dismiss()
                                } else {
                                    withAnimation(GokeMotion.snappy(policy: performance)) {
                                        dismissDragY = 0
                                    }
                                }
                            }
                        )
                        .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .scaleEffect(dragScaleFactor)
                .offset(y: dismissDragY)
                .ignoresSafeArea()
            }

        }
        .onChange(of: currentIndex) { _, _ in
            currentScale = 1.0
            dismissDragY = 0
        }
        .confirmationDialog("删除这张图片？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let target = currentAttachment {
                    onDelete?(target)
                    if images.count <= 1 {
                        dismiss()
                    } else if currentIndex >= images.count - 1 {
                        currentIndex = max(0, images.count - 2)
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
        .statusBarHidden(!showChrome)
    }
}

private struct ZoomableAttachmentPage: View {
    let attachment: Attachment
    let maxPixelSize: CGFloat
    let resetToken: Int
    let onScaleChanged: (CGFloat) -> Void
    let onSingleTap: () -> Void
    let onSwipeDismissChanged: (CGFloat) -> Void
    let onSwipeDismissEnded: (CGFloat, CGFloat) -> Void

    @Environment(\.gokePerformance) private var performance
    @State private var image: UIImage?
    @State private var loadFailed: Bool = false
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    init(
        attachment: Attachment,
        maxPixelSize: CGFloat,
        resetToken: Int,
        onScaleChanged: @escaping (CGFloat) -> Void,
        onSingleTap: @escaping () -> Void,
        onSwipeDismissChanged: @escaping (CGFloat) -> Void,
        onSwipeDismissEnded: @escaping (CGFloat, CGFloat) -> Void
    ) {
        self.attachment = attachment
        self.maxPixelSize = maxPixelSize
        self.resetToken = resetToken
        self.onScaleChanged = onScaleChanged
        self.onSingleTap = onSingleTap
        self.onSwipeDismissChanged = onSwipeDismissChanged
        self.onSwipeDismissEnded = onSwipeDismissEnded
        self._image = State(
            initialValue: TodoAttachmentStore.cachedImage(for: attachment, maxPixelSize: maxPixelSize)
        )
    }

    var body: some View {
        GeometryReader { geo in
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(scale)
                        .offset(offset)
                        .contentShape(Rectangle())
                        .gesture(
                            MagnifyGesture()
                                .onChanged { value in
                                    let proposed = min(max(lastScale * value.magnification, 1.0), 4.0)
                                    scale = proposed
                                    offset = clampedOffset(offset, scale: proposed, size: geo.size)
                                    onScaleChanged(proposed)
                                }
                                .onEnded { _ in
                                    lastScale = scale
                                    if scale <= 1.02 {
                                        resetZoom()
                                    } else {
                                        offset = clampedOffset(offset, scale: scale, size: geo.size)
                                        lastOffset = offset
                                    }
                                }
                        )
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 12)
                                .onChanged { value in
                                    if scale > 1.02 {
                                        let proposed = CGSize(
                                            width: lastOffset.width + value.translation.width,
                                            height: lastOffset.height + value.translation.height
                                        )
                                        offset = clampedOffset(proposed, scale: scale, size: geo.size)
                                    } else {
                                        let dy = value.translation.height
                                        let dx = value.translation.width
                                        if dy > 0 && abs(dy) > abs(dx) * 1.2 {
                                            onSwipeDismissChanged(dy)
                                        }
                                    }
                                }
                                .onEnded { value in
                                    if scale > 1.02 {
                                        lastOffset = offset
                                    } else {
                                        let dy = max(0, value.translation.height)
                                        let predicted = max(0, value.predictedEndTranslation.height)
                                        onSwipeDismissEnded(dy, predicted)
                                    }
                                }
                        )
                        .gesture(
                            SpatialTapGesture(count: 2)
                                .onEnded { event in
                                    withAnimation(GokeMotion.snappy(policy: performance)) {
                                        if scale > 1.2 {
                                            scale = 1.0
                                            lastScale = 1.0
                                            offset = .zero
                                            lastOffset = .zero
                                            onScaleChanged(1.0)
                                        } else {
                                            let targetScale: CGFloat = 2.5
                                            let centerX = geo.size.width / 2
                                            let centerY = geo.size.height / 2
                                            let dx = (centerX - event.location.x) * (targetScale - 1)
                                            let dy = (centerY - event.location.y) * (targetScale - 1)
                                            scale = targetScale
                                            lastScale = targetScale
                                            offset = clampedOffset(
                                                CGSize(width: dx, height: dy), scale: targetScale, size: geo.size)
                                            lastOffset = offset
                                            onScaleChanged(targetScale)
                                        }
                                    }
                                }
                                .exclusively(
                                    before: TapGesture(count: 1)
                                        .onEnded {
                                            onSingleTap()
                                        }
                                )
                        )
                } else if loadFailed {
                    ContentUnavailableView(
                        "图片无法加载",
                        systemImage: "photo.badge.exclamationmark",
                        description: Text("本地图片文件可能已被移除")
                    )
                    .foregroundStyle(.white)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onSingleTap()
                    }
                } else {
                    ProgressView()
                        .tint(.white)
                        .frame(width: geo.size.width, height: geo.size.height)
                }
            }
        }
        .onChange(of: resetToken) { _, _ in
            if scale > 1.01 {
                resetZoom()
            }
        }
        .task(id: "\(attachment.file)@\(Int(maxPixelSize))") {
            let fileAttachment = attachment
            let limit = maxPixelSize
            loadFailed = false
            if let cached = TodoAttachmentStore.cachedImage(for: fileAttachment, maxPixelSize: limit) {
                image = cached
                return
            }
            let loaded = await Task.detached(priority: .userInitiated) {
                TodoAttachmentStore.loadDownsampledImage(for: fileAttachment, maxPixelSize: limit)
            }.value
            guard !Task.isCancelled else { return }
            image = loaded
            loadFailed = (loaded == nil)
        }
    }

    private func clampedOffset(_ raw: CGSize, scale: CGFloat, size: CGSize) -> CGSize {
        let maxX = max(0, size.width * (scale - 1) / 2)
        let maxY = max(0, size.height * (scale - 1) / 2)
        return CGSize(
            width: min(max(raw.width, -maxX), maxX),
            height: min(max(raw.height, -maxY), maxY)
        )
    }

    private func resetZoom() {
        withAnimation(GokeMotion.snappy(policy: performance)) {
            scale = 1.0
            lastScale = 1.0
            offset = .zero
            lastOffset = .zero
            onScaleChanged(1.0)
        }
    }
}
