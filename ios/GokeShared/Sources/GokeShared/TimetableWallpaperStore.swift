import Foundation
import GokeCoreModel
import SwiftUI
#if canImport(ImageIO)
    import ImageIO
#endif
#if canImport(UIKit)
    import UIKit
#endif

/// Errors thrown while importing or downsampling a custom timetable wallpaper.
public enum TimetableWallpaperError: Error, LocalizedError, Sendable {
    case invalidImageData
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .invalidImageData: "无法读取所选图片，请换一张图片重试。"
        case .encodingFailed: "保存壁纸失败，请检查存储空间后重试。"
        }
    }
}

/// Manages downsampling, atomic App Group persistence, and in-memory caching of custom timetable wallpapers
/// shared between `GokeApp` and `GokeWidgetExtension`.
public enum TimetableWallpaperStore {
    /// Maximum longest-edge pixel dimension stored for main app rendering.
    public static let maxAppPixelDimension: Int = 2048
    /// Maximum longest-edge pixel dimension stored for WidgetKit rendering (respects 30 MB Jetsam cap).
    public static let maxWidgetPixelDimension: Int = 960

    private static let appJPEGQuality: CGFloat = 0.86
    private static let widgetJPEGQuality: CGFloat = 0.78

    #if canImport(UIKit)
        private struct CacheEntry {
            let updatedAt: Int64
            let rootPath: String
            let image: UIImage
        }

        private static let cacheLock = NSLock()
        private nonisolated(unsafe) static var appCache: CacheEntry?
        private nonisolated(unsafe) static var widgetCache: CacheEntry?
    #endif

    /// Downsamples `imageData` into an app-resolution copy (≤ 2048px) and a compact widget copy (< 1024px),
    /// writes both atomically inside `container.rootURL`, clears stale memory caches, and returns a positive
    /// millisecond timestamp to store in `TimetableCardStyle.wallpaperUpdatedAt`.
    public static func saveWallpaper(
        from imageData: Data,
        container: AppGroupContainer = .shared
    ) async throws -> Int64 {
        #if canImport(UIKit) && canImport(ImageIO)
            return try await Task.detached(priority: .userInitiated) {
                guard let appImage = downsampleImage(from: imageData, maxPixelSize: maxAppPixelDimension),
                    let widgetImage = downsampleImage(from: imageData, maxPixelSize: maxWidgetPixelDimension)
                else {
                    throw TimetableWallpaperError.invalidImageData
                }
                guard let appJPEG = appImage.jpegData(compressionQuality: appJPEGQuality),
                    let widgetJPEG = widgetImage.jpegData(compressionQuality: widgetJPEGQuality)
                else {
                    throw TimetableWallpaperError.encodingFailed
                }

                let appURL = container.timetableWallpaperURL
                let widgetURL = container.timetableWidgetWallpaperURL
                try appJPEG.write(to: appURL, options: .atomic)
                try widgetJPEG.write(to: widgetURL, options: .atomic)

                let timestamp = max(1, Int64(Date().timeIntervalSince1970 * 1000))
                let rootPath = container.rootURL.standardizedFileURL.path
                cacheLock.withLock {
                    appCache = CacheEntry(updatedAt: timestamp, rootPath: rootPath, image: appImage)
                    widgetCache = CacheEntry(updatedAt: timestamp, rootPath: rootPath, image: widgetImage)
                }
                return timestamp
            }.value
        #else
            throw TimetableWallpaperError.invalidImageData
        #endif
    }

    /// Removes persisted wallpaper files and clears in-memory caches.
    public static func clearWallpaper(container: AppGroupContainer = .shared) {
        container.deleteTimetableWallpapers()
        clearMemoryCache()
    }

    /// Releases cached decoded images from memory (safe to call on memory warnings).
    public static func clearMemoryCache() {
        #if canImport(UIKit)
            cacheLock.lock()
            appCache = nil
            widgetCache = nil
            cacheLock.unlock()
        #endif
    }

    #if canImport(UIKit)
        /// Returns the in-memory cached wallpaper image without performing any disk I/O or decoding.
        public static func cachedImage(
            updatedAt: Int64,
            forWidget: Bool = false,
            container: AppGroupContainer = .shared
        ) -> UIImage? {
            guard updatedAt > 0 else { return nil }
            let rootPath = container.rootURL.standardizedFileURL.path
            return cacheLock.withLock {
                let cached = forWidget ? widgetCache : appCache
                if let cached, cached.updatedAt == updatedAt, cached.rootPath == rootPath {
                    return cached.image
                }
                return nil
            }
        }

        /// Asynchronously loads the persisted wallpaper image, returning immediately on a memory cache hit
        /// and offloading disk reads and JPEG decoding to a detached `.userInitiated` task on a cache miss.
        public static func loadImage(
            updatedAt: Int64,
            forWidget: Bool = false,
            container: AppGroupContainer = .shared
        ) async -> UIImage? {
            guard updatedAt > 0 else { return nil }
            if let cached = cachedImage(updatedAt: updatedAt, forWidget: forWidget, container: container) {
                return cached
            }
            return await Task.detached(priority: .userInitiated) {
                loadImageSync(updatedAt: updatedAt, forWidget: forWidget, container: container)
            }.value
        }

        /// Synchronously loads the persisted wallpaper image (with in-memory cache keyed by `updatedAt`),
        /// used for synchronous snapshot rendering in WidgetKit and as the backing loader for `loadImage`.
        public static func loadImageSync(
            updatedAt: Int64,
            forWidget: Bool = false,
            container: AppGroupContainer = .shared
        ) -> UIImage? {
            guard updatedAt > 0 else { return nil }
            if let cached = cachedImage(updatedAt: updatedAt, forWidget: forWidget, container: container) {
                return cached
            }
            let rootPath = container.rootURL.standardizedFileURL.path

            let loaded: UIImage?
            if forWidget {
                let widgetURL = container.timetableWidgetWallpaperURL
                if let data = try? Data(contentsOf: widgetURL),
                    let img = UIImage(data: data)
                {
                    loaded = img
                } else if let fallbackData = try? Data(contentsOf: container.timetableWallpaperURL) {
                    loaded = downsampleImage(from: fallbackData, maxPixelSize: maxWidgetPixelDimension)
                } else {
                    loaded = nil
                }
            } else {
                let appURL = container.timetableWallpaperURL
                if let data = try? Data(contentsOf: appURL),
                    let img = UIImage(data: data)
                {
                    loaded = img
                } else {
                    loaded = nil
                }
            }

            if let loaded {
                let entry = CacheEntry(updatedAt: updatedAt, rootPath: rootPath, image: loaded)
                cacheLock.lock()
                if forWidget {
                    widgetCache = entry
                } else {
                    appCache = entry
                }
                cacheLock.unlock()
            }
            return loaded
        }

        /// Memory-efficient EXIF-aware downsampling via ImageIO without decoding the full-size source bitmap.
        private static func downsampleImage(from data: Data, maxPixelSize: Int) -> UIImage? {
            #if canImport(ImageIO)
                let sourceOptions: [CFString: Any] = [
                    kCGImageSourceShouldCache: false
                ]
                guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
                    return nil
                }
                let thumbnailOptions: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
                ]
                guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
                else {
                    return nil
                }
                return UIImage(cgImage: cgImage)
            #else
                return UIImage(data: data)
            #endif
        }
    #endif
}

// MARK: - Shared Wallpaper Background Layer

/// Full-bleed timetable wallpaper layer with scale mode, pan/zoom transform, and theme-adaptive dim scrim.
/// Uses zero blur effects so scrolling stays 120Hz and `GokePerformance` / `accessibilityReduceTransparency` are respected.
public struct TimetableWallpaperLayer: View {
    public let style: TimetableCardStyle
    public let scrimColor: Color
    public let forWidget: Bool
    public let container: AppGroupContainer

    #if canImport(UIKit)
        private struct WallpaperLoadKey: Equatable {
            let hasWallpaper: Bool
            let updatedAt: Int64
            let rootPath: String
        }

        @State private var loadedImage: UIImage?
        @State private var loadedUpdatedAt: Int64 = 0
    #endif

    public init(
        style: TimetableCardStyle,
        scrimColor: Color,
        forWidget: Bool = false,
        container: AppGroupContainer = .shared
    ) {
        self.style = style
        self.scrimColor = scrimColor
        self.forWidget = forWidget
        self.container = container
    }

    public var body: some View {
        #if canImport(UIKit)
            if forWidget {
                if style.hasWallpaper,
                    let image = TimetableWallpaperStore.loadImageSync(
                        updatedAt: style.wallpaperUpdatedAt,
                        forWidget: true,
                        container: container
                    )
                {
                    wallpaperContent(image: image)
                }
            } else {
                ZStack {
                    if let image = resolvedInAppImage {
                        wallpaperContent(image: image)
                    }
                }
                .allowsHitTesting(false)
                .task(id: loadKey) {
                    guard style.hasWallpaper else {
                        loadedImage = nil
                        loadedUpdatedAt = 0
                        return
                    }
                    let targetUpdatedAt = style.wallpaperUpdatedAt
                    if let cached = TimetableWallpaperStore.cachedImage(
                        updatedAt: targetUpdatedAt,
                        forWidget: false,
                        container: container
                    ) {
                        loadedImage = cached
                        loadedUpdatedAt = targetUpdatedAt
                        return
                    }
                    let image = await TimetableWallpaperStore.loadImage(
                        updatedAt: targetUpdatedAt,
                        forWidget: false,
                        container: container
                    )
                    guard !Task.isCancelled else { return }
                    loadedImage = image
                    loadedUpdatedAt = image == nil ? 0 : targetUpdatedAt
                }
            }
        #endif
    }

    #if canImport(UIKit)
        private var loadKey: WallpaperLoadKey {
            WallpaperLoadKey(
                hasWallpaper: style.hasWallpaper,
                updatedAt: style.wallpaperUpdatedAt,
                rootPath: container.rootURL.standardizedFileURL.path
            )
        }

        private var resolvedInAppImage: UIImage? {
            guard style.hasWallpaper else { return nil }
            if let cached = TimetableWallpaperStore.cachedImage(
                updatedAt: style.wallpaperUpdatedAt,
                forWidget: false,
                container: container
            ) {
                return cached
            }
            return loadedUpdatedAt == style.wallpaperUpdatedAt ? loadedImage : nil
        }

        @ViewBuilder
        private func wallpaperContent(image: UIImage) -> some View {
            let normalized = style.normalized()
            let scale = CGFloat(normalized.wallpaperScale)
            let offsetX = CGFloat(normalized.wallpaperOffsetX)
            let offsetY = CGFloat(normalized.wallpaperOffsetY)
            let dim = normalized.wallpaperDim

            GeometryReader { proxy in
                let w = max(1, proxy.size.width)
                let h = max(1, proxy.size.height)

                ZStack {
                    wallpaperImage(image: image, mode: normalized.wallpaperScaleMode, width: w, height: h)
                        .scaleEffect(scale)
                        .offset(x: offsetX * w, y: offsetY * h)

                    if dim > 0.001 {
                        scrimColor.opacity(dim)
                    }
                }
                .frame(width: w, height: h)
                .clipped()
            }
            .allowsHitTesting(false)
        }

        @ViewBuilder
        private func wallpaperImage(
            image: UIImage,
            mode: WallpaperScaleMode,
            width: CGFloat,
            height: CGFloat
        ) -> some View {
            switch mode {
            case .crop:
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: width, height: height)
            case .fit:
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: width, height: height)
            case .stretch:
                Image(uiImage: image)
                    .resizable()
                    .frame(width: width, height: height)
            }
        }
    #endif
}
