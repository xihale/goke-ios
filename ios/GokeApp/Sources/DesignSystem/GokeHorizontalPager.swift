import SwiftUI

// MARK: - GokeHorizontalPager (Native SwiftUI TabView .page)

/// Native horizontal pager backed by SwiftUI's `TabView(.page(indexDisplayMode: .never))`.
///
/// Why `TabView(.page)` instead of `UIPageViewController` or nested `ScrollView(.horizontal)`:
/// - On iOS 17, `TabView(.page)` is backed by SwiftUI's `UICollectionView` paging host, which
///   natively arbitrates orthogonal gestures with inner/outer vertical `ScrollView`s without any
///   `UIHostingController` bridge or custom `UIGestureRecognizer` hacks.
/// - Bounded callers (e.g. `TimetableView` `1...totalWeeks`) render their exact page range.
/// - Unbounded callers (e.g. `CalendarView` months, `TodayView` days) use a ±24-page sliding
///   window that silently recenters after settling, enabling smooth infinite swiping.
struct GokeHorizontalPager<PageContent: View, ReloadToken: Equatable>: View {
    @Binding var selection: Int
    let bounds: ClosedRange<Int>?
    let preloadNeighbors: Bool
    let isScrollEnabled: Bool
    let reloadToken: ReloadToken
    let pageContent: @MainActor (Int) -> PageContent

    @State private var windowAnchor: Int
    @State private var recenterTask: Task<Void, Never>?

    private static var windowHalfSpan: Int { 12 }
    private static var recenterThreshold: Int { 6 }

    init(
        selection: Binding<Int>,
        bounds: ClosedRange<Int>? = nil,
        preloadNeighbors: Bool = true,
        isScrollEnabled: Bool = true,
        reloadToken: ReloadToken,
        @ViewBuilder pageContent: @escaping @MainActor (Int) -> PageContent
    ) {
        self._selection = selection
        self.bounds = bounds
        self.preloadNeighbors = preloadNeighbors
        self.isScrollEnabled = isScrollEnabled
        self.reloadToken = reloadToken
        self.pageContent = pageContent
        self._windowAnchor = State(initialValue: Self.clamp(selection.wrappedValue, bounds: bounds))
    }

    private var pageRange: ClosedRange<Int> {
        if let bounds {
            return bounds
        }
        return (windowAnchor - Self.windowHalfSpan)...(windowAnchor + Self.windowHalfSpan)
    }

    private var clampedSelectionBinding: Binding<Int> {
        Binding(
            get: { Self.clamp(selection, bounds: pageRange) },
            set: { newValue in
                let clamped = Self.clamp(newValue, bounds: bounds)
                if selection != clamped {
                    selection = clamped
                }
            }
        )
    }

    var body: some View {
        let range = pageRange
        TabView(selection: clampedSelectionBinding) {
            ForEach(range, id: \.self) { page in
                pageContent(page)
                    .tag(page)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .scrollDisabled(!isScrollEnabled)
        .onChange(of: selection) { _, newValue in
            guard bounds == nil else { return }
            recenterTask?.cancel()
            recenterTask = nil
            let distance = abs(newValue - windowAnchor)
            if distance >= Self.windowHalfSpan {
                // Programmatic jump outside the current window: snap anchor immediately.
                var tx = Transaction()
                tx.animation = nil
                withTransaction(tx) {
                    windowAnchor = newValue
                }
            } else if distance >= Self.recenterThreshold {
                // User swiped near the edge of the rolling window: silently recenter after settle.
                let target = newValue
                recenterTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled, selection == target else { return }
                    var tx = Transaction()
                    tx.animation = nil
                    withTransaction(tx) {
                        windowAnchor = target
                    }
                }
            }
        }
        .onDisappear {
            recenterTask?.cancel()
            recenterTask = nil
        }
    }

    private static func clamp(_ page: Int, bounds: ClosedRange<Int>?) -> Int {
        guard let bounds else { return page }
        return min(max(bounds.lowerBound, page), bounds.upperBound)
    }
}
