import Foundation
import Testing
@testable import GokeShared
#if canImport(UIKit)
    import UIKit
#endif

@Suite("TimetableWallpaperStore Async & Cache Behavior")
struct TimetableWallpaperStoreTests {
    #if canImport(UIKit)
        @Test("cachedImage returns nil on cold cache and loadImage populates cache asynchronously")
        func cachedImageReturnsNilOnColdCacheAndLoadImagePopulatesCache() async throws {
            let container = AppGroupContainer(groupIdentifier: "app.goke.tests.\(UUID().uuidString)")
            defer { TimetableWallpaperStore.clearWallpaper(container: container) }

            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64))
            let sourceImage = renderer.image { ctx in
                UIColor.systemTeal.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            }
            let imageData = try #require(sourceImage.jpegData(compressionQuality: 0.9))

            let updatedAt = try await TimetableWallpaperStore.saveWallpaper(from: imageData, container: container)
            #expect(updatedAt > 0)
            #expect(
                TimetableWallpaperStore.cachedImage(updatedAt: updatedAt, forWidget: false, container: container)
                    != nil
            )

            // Cold cache: cachedImage must not hit disk and must return nil.
            TimetableWallpaperStore.clearMemoryCache()
            #expect(
                TimetableWallpaperStore.cachedImage(updatedAt: updatedAt, forWidget: false, container: container)
                    == nil
            )
            #expect(
                TimetableWallpaperStore.cachedImage(updatedAt: updatedAt, forWidget: true, container: container)
                    == nil
            )

            // Async load populates the cache for subsequent synchronous cache-only lookups.
            let loaded = await TimetableWallpaperStore.loadImage(
                updatedAt: updatedAt,
                forWidget: false,
                container: container
            )
            #expect(loaded != nil)
            #expect(
                TimetableWallpaperStore.cachedImage(updatedAt: updatedAt, forWidget: false, container: container)
                    != nil
            )

            // Zero timestamp returns nil immediately for both APIs.
            #expect(TimetableWallpaperStore.cachedImage(updatedAt: 0, forWidget: false, container: container) == nil)
            let zeroLoaded = await TimetableWallpaperStore.loadImage(
                updatedAt: 0,
                forWidget: false,
                container: container
            )
            #expect(zeroLoaded == nil)
        }
    #endif
}
