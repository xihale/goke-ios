import SwiftUI
import GokeCore
import GokeShared
#if canImport(AVFoundation)
    import AVFoundation
#endif
#if canImport(UIKit)
    import UIKit
#endif

// MARK: - Tactile Press Button Style (Zero Tap Haptics)

/// Tactile press scale for custom canvas interactive cards only.
///
/// **iOS HIG Rule**: Use `.mintCompact` ONLY on custom non-List interactive
/// surfaces (such as Timetable course blocks and Calendar day cells). NEVER attach this
/// style to `List` / `Form` rows, `NavigationLink`, `.toolbar` buttons, or standard
/// `.bordered` / `.borderedProminent` buttons.
/// - Compact custom controls (course blocks, day cells) scale to `0.96x`
/// - Uses fast spatial spring (damping 1.0), respects Reduce Motion, and emits ZERO tap haptics.
struct MintPressableButtonStyle: ButtonStyle {
    enum Scale: Sendable, Equatable {
        case compact

        var value: CGFloat {
            switch self {
            case .compact: 0.96
            }
        }
    }

    let scale: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.gokePerformance) private var performance

    init(scale: Scale = .compact) {
        self.scale = scale.value
    }

    func makeBody(configuration: Configuration) -> some View {
        let simplifyMotion = reduceMotion || performance.shouldSimplifyMotion
        configuration.label
            .scaleEffect(configuration.isPressed && !simplifyMotion ? scale : 1.0)
            .opacity(configuration.isPressed && simplifyMotion ? 0.72 : 1.0)
            .animation(GokeMotion.press(reduceMotion: simplifyMotion), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == MintPressableButtonStyle {
    /// Compact control press feedback (`0.96x` spring, zero tap haptics).
    static var mintCompact: MintPressableButtonStyle {
        MintPressableButtonStyle(scale: .compact)
    }
}

// MARK: - Gesture-Only Haptics Helper & Declarative Sensory Feedback

/// Centralized haptic feedback helper strictly for continuous/committed gestures.
///
/// Reuses cached `@MainActor` feedback generators and pre-warms the Taptic Engine
/// via `.prepare()` so drag-snap and wheel ticks fire with minimal latency.
///
/// **Design Rule**: Never trigger haptics on regular button taps. Only call these helpers
/// for long-press activation, drag-slot snapping, swipe-to-commit, time-wheel ticks,
/// and destructive confirmations.
@MainActor
enum GokeHaptics {
    /// Optional provider injected by `AppContainer` / tests; defaults to reading persisted `AppSettings.hapticFeedback` (`true` if unset).
    static var isEnabledProvider: (@MainActor () -> Bool)?

    private static var cachedSettingsData: Data?
    private static var cachedHapticEnabled: Bool = true

    /// Whether haptic feedback is currently enabled in `AppSettings` (defaults to `true` when not persisted/injected).
    static var isEnabled: Bool {
        if let provider = isEnabledProvider {
            return provider()
        }
        let data = AppGroupContainer.shared.userDefaults.data(forKey: AppSettingsStore.storageKey)
        if data != cachedSettingsData {
            cachedSettingsData = data
            if let data,
                let decoded = try? MintJSON.makeDecoder().decode(AppSettings.self, from: data)
            {
                cachedHapticEnabled = decoded.hapticFeedback
            } else {
                cachedHapticEnabled = true
            }
        }
        return cachedHapticEnabled
    }

    #if canImport(UIKit)
        private static let impactMedium = UIImpactFeedbackGenerator(style: .medium)
        private static let impactLight = UIImpactFeedbackGenerator(style: .light)
        private static let selection = UISelectionFeedbackGenerator()
        private static let notification = UINotificationFeedbackGenerator()
    #endif

    /// Pre-warms the Taptic Engine before a drag/reorder session begins.
    static func prepareDragSession() {
        guard isEnabled else { return }
        #if canImport(UIKit)
            impactMedium.prepare()
            selection.prepare()
        #endif
    }

    /// Emits a controlled medium impact when a long-press drag or reorder session begins,
    /// and pre-warms the selection generator for subsequent slot snaps.
    static func longPressStarted() {
        guard isEnabled else { return }
        #if canImport(UIKit)
            impactMedium.impactOccurred(intensity: 0.65)
            selection.prepare()
        #endif
    }

    /// Emits a crisp selection tick when a dragged block snaps to a new timetable slot.
    static func dragSnap() {
        guard isEnabled else { return }
        #if canImport(UIKit)
            selection.selectionChanged()
            selection.prepare()
        #endif
    }

    /// Emits a light impact when a swipe action crosses the commit threshold.
    static func swipeCommit() {
        guard isEnabled else { return }
        #if canImport(UIKit)
            impactLight.impactOccurred(intensity: 0.55)
        #endif
    }

    /// Emits a subtle selection tick for custom wheel or ruler snapping.
    static func wheelTick() {
        guard isEnabled else { return }
        #if canImport(UIKit)
            selection.selectionChanged()
            selection.prepare()
        #endif
    }

    /// Emits a warning notification when confirming a destructive swipe/drop.
    static func destructiveConfirm() {
        guard isEnabled else { return }
        #if canImport(UIKit)
            notification.notificationOccurred(.warning)
        #endif
    }
}

/// Unified tactile & light-chime feedback engine matching Android `FeedbackEngine`.
///
/// - Sound playback uses `AVAudioPlayer` on `AVAudioSession.Category.ambient` with `.mixWithOthers`,
///   automatically respecting the iOS Ring/Silent switch and never interrupting background audio.
/// - Haptics respect `AppSettings.hapticFeedback`; chimes respect `AppSettings.soundFeedback`.
/// - All audio/haptic calls degrade gracefully when assets or hardware are unavailable.
@MainActor
enum GokeFeedback {
    /// Semantic feedback events matching Android `FeedbackEvent`.
    enum Event: Sendable, Equatable {
        /// Single task completion: single crisp light haptic + rising two-note marimba chime.
        case taskComplete
        /// All today tasks cleared / batch celebration: native success haptic + four-note arpeggio.
        case celebrate
        /// Create / save / sync / snooze success: subtle light haptic + soft pop chime.
        case success
        /// Undo / restore: soft selection tick + descending gentle chime.
        case undo
        /// Light confirmation (uncheck, copy): subtle selection tick, silent.
        case softTick
        /// Destructive action (delete): single firm low tap, silent.
        case delete
    }

    /// Forwarded haptic enabled provider for compatibility with `GokeHaptics`.
    static var isEnabledProvider: (@MainActor () -> Bool)? {
        get { GokeHaptics.isEnabledProvider }
        set { GokeHaptics.isEnabledProvider = newValue }
    }

    /// Whether haptic feedback is currently enabled.
    static var isEnabled: Bool { GokeHaptics.isEnabled }

    /// Optional sound-enabled provider injected by `AppContainer` / `RootTabView`;
    /// defaults to reading persisted `AppSettings.soundFeedback` (`true` if unset).
    static var isSoundEnabledProvider: (@MainActor () -> Bool)?

    private static var cachedSoundSettingsData: Data?
    private static var cachedSoundEnabled: Bool = true

    /// Whether sound feedback is currently enabled in `AppSettings` (defaults to `true` when unset).
    static var isSoundEnabled: Bool {
        if let provider = isSoundEnabledProvider {
            return provider()
        }
        let data = AppGroupContainer.shared.userDefaults.data(forKey: AppSettingsStore.storageKey)
        if data != cachedSoundSettingsData {
            cachedSoundSettingsData = data
            if let data,
                let decoded = try? MintJSON.makeDecoder().decode(AppSettings.self, from: data)
            {
                cachedSoundEnabled = decoded.soundFeedback
            } else {
                cachedSoundEnabled = true
            }
        }
        return cachedSoundEnabled
    }

    #if canImport(UIKit)
        private static let impactLight = UIImpactFeedbackGenerator(style: .light)
        private static let impactMedium = UIImpactFeedbackGenerator(style: .medium)
        private static let selection = UISelectionFeedbackGenerator()
        private static let notification = UINotificationFeedbackGenerator()
    #endif

    #if canImport(AVFoundation)
        private static var audioSessionConfigured: Bool = false
        private static var players: [String: AVAudioPlayer] = [:]
    #endif

    /// Plays both haptic and sound feedback for `event`, respecting user preferences.
    static func play(_ event: Event) {
        if GokeHaptics.isEnabled {
            emitHaptic(for: event)
        }
        if isSoundEnabled {
            emitSound(for: event)
        }
    }

    static func taskComplete() { play(.taskComplete) }
    static func celebrate() { play(.celebrate) }
    static func success() { play(.success) }
    static func undo() { play(.undo) }
    static func softTick() { play(.softTick) }
    static func delete() { play(.delete) }

    /// Instant haptic preview when enabling haptic feedback in Settings.
    static func previewHaptic() {
        emitHaptic(for: .taskComplete)
    }

    /// Instant chime preview when enabling sound feedback in Settings.
    static func previewSound() {
        emitSound(for: .taskComplete)
    }

    /// Returns `true` when completing `completingIds` clears every pending task due/scheduled
    /// for today (including today's agenda tasks/blocks and overdue tasks).
    static func isClearingTodayTasks(
        snapshot: AppSnapshot,
        completingIds: Set<String>,
        now: LocalDateTime = .now()
    ) -> Bool {
        guard !completingIds.isEmpty else { return false }
        let today = now.date
        var pendingTodayIds = Set<String>()
        for item in AgendaEngine.forDay(snapshot: snapshot, date: today, includeDoneTasks: false) {
            switch item {
            case .task(let task, _, _) where !task.done:
                pendingTodayIds.insert(task.id)
            case .block(let task, _, _) where !task.done:
                pendingTodayIds.insert(task.id)
            default:
                break
            }
        }
        for task in TaskLogic.filter(snapshot.tasks, smartList: .OVERDUE, now: now) where !task.done {
            pendingTodayIds.insert(task.id)
        }
        return !pendingTodayIds.isEmpty && pendingTodayIds.isSubset(of: completingIds)
    }

    private static func emitHaptic(for event: Event) {
        #if canImport(UIKit)
            switch event {
            case .taskComplete:
                impactLight.impactOccurred(intensity: 0.65)
            case .celebrate:
                notification.notificationOccurred(.success)
            case .success:
                impactLight.impactOccurred(intensity: 0.5)
            case .undo:
                selection.selectionChanged()
            case .softTick:
                selection.selectionChanged()
            case .delete:
                impactMedium.impactOccurred(intensity: 0.45)
            }
        #endif
    }

    private static func soundAsset(for event: Event) -> (name: String, volume: Float)? {
        switch event {
        case .taskComplete: ("goke_sfx_complete", 0.68)
        case .celebrate: ("goke_sfx_celebrate", 0.76)
        case .success: ("goke_sfx_pop", 0.55)
        case .undo: ("goke_sfx_undo", 0.52)
        case .softTick, .delete: nil
        }
    }

    private static func emitSound(for event: Event) {
        guard let asset = soundAsset(for: event) else { return }
        #if canImport(AVFoundation)
            configureAudioSessionIfNeeded()
            guard let player = playerForSound(named: asset.name) else { return }
            player.volume = asset.volume
            player.currentTime = 0
            player.play()
        #endif
    }

    #if canImport(AVFoundation)
        private static func configureAudioSessionIfNeeded() {
            guard !audioSessionConfigured else { return }
            audioSessionConfigured = true
            #if os(iOS)
                do {
                    try AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
                } catch {
                    // Non-fatal: fall back to default session behavior.
                }
            #endif
        }

        private static func playerForSound(named name: String) -> AVAudioPlayer? {
            if let cached = players[name] {
                return cached
            }
            let url =
                Bundle.main.url(forResource: name, withExtension: "caf", subdirectory: "Sounds")
                ?? Bundle.main.url(forResource: name, withExtension: "caf")
            guard let url else { return nil }
            do {
                let player = try AVAudioPlayer(contentsOf: url)
                player.prepareToPlay()
                players[name] = player
                return player
            } catch {
                return nil
            }
        }
    #endif
}

extension View {
    /// Declarative selection-tick sensory feedback for state-driven drag/reschedule slot snapping.
    ///
    /// **Design Rule**: Bind strictly to drag-hover slot or wheel tick state, never to regular button taps.
    func gokeDragSnapFeedback<T: Equatable>(trigger: T) -> some View {
        sensoryFeedback(.selection, trigger: trigger) { _, _ in
            GokeHaptics.isEnabled
        }
    }

    /// Declarative light-impact sensory feedback for committed swipe gestures.
    ///
    /// **Design Rule**: Bind strictly to swipe-commit triggers, never to regular button taps.
    func gokeSwipeCommitFeedback<T: Equatable>(trigger: T) -> some View {
        sensoryFeedback(.impact(weight: .light), trigger: trigger) { _, _ in
            GokeHaptics.isEnabled
        }
    }
}

// MARK: - UndoToastBanner

/// Compact system-style capsule banner for non-intrusive feedback and single-tap undo.
///
/// Renders on adaptive Liquid Glass (`gokeGlassCapsule`, material fallback on iOS 17–25) with
/// semantic label colors and Dynamic Type `.subheadline` text. Rendered only by `GokeToastHost`;
/// features never instantiate it. Auto-dismisses, supports swipe-down / horizontal flick dismissal,
/// announces itself to VoiceOver, and honors Reduce Motion.
struct UndoToastBanner: View {
    private struct TimerKey: Equatable {
        let message: String
        let actionTitle: String?
        let duration: TimeInterval
    }

    private let message: String
    private let actionTitle: String?
    private let duration: TimeInterval
    private let onAction: (() -> Void)?
    private let onDismiss: (() -> Void)?

    @Environment(\.gokeTheme) private var theme
    @Environment(\.gokePerformance) private var performance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var dragOffset: CGSize = .zero
    @State private var isDismissing: Bool = false
    @State private var hasRequestedDismiss: Bool = false

    private var simplifyMotion: Bool {
        reduceMotion || performance.shouldSimplifyMotion
    }

    init(
        message: String,
        actionTitle: String? = nil,
        duration: TimeInterval = 4.0,
        onAction: (() -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.message = message
        self.actionTitle = actionTitle
        self.duration = duration
        self.onAction = onAction
        self.onDismiss = onDismiss
    }

    /// Recommended entrance/exit transition for hosting `UndoToastBanner`.
    static func transition(reduceMotion: Bool) -> AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .move(edge: .bottom)
                .combined(with: .opacity)
                .combined(with: .scale(scale: 0.96)),
            removal: .move(edge: .bottom).combined(with: .opacity)
        )
    }

    private var dragDismissOpacity: Double {
        let verticalProgress = max(0.0, Double(dragOffset.height)) / 110.0
        let horizontalProgress = abs(Double(dragOffset.width)) / 160.0
        return max(0.25, 1.0 - max(verticalProgress, horizontalProgress))
    }

    var body: some View {
        let hasAction = actionTitle != nil && onAction != nil
        let timerKey = TimerKey(message: message, actionTitle: actionTitle, duration: duration)

        HStack(spacing: GokeSpacing.sm) {
            if !hasAction {
                Image(systemName: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.accent)
                    .accessibilityHidden(true)
            }

            Text(message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .layoutPriority(0)

            if let actionTitle, let onAction {
                Button {
                    guard !hasRequestedDismiss else { return }
                    hasRequestedDismiss = true
                    onAction()
                } label: {
                    Label(actionTitle, systemImage: "arrow.uturn.backward")
                        .labelStyle(.titleAndIcon)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(theme.accent)
                        .padding(.horizontal, GokeSpacing.sm)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.mintCompact)
                .layoutPriority(1)
            }
        }
        .padding(.leading, GokeSpacing.lg)
        .padding(.trailing, hasAction ? GokeSpacing.sm : GokeSpacing.lg)
        .frame(minHeight: 44)
        .gokeGlassCapsule()
        .offset(x: dragOffset.width, y: dragOffset.height)
        .opacity(isDismissing ? 0 : dragDismissOpacity)
        .task(id: timerKey) {
            hasRequestedDismiss = false
            isDismissing = false
            dragOffset = .zero
            AccessibilityNotification.Announcement(message).post()
            guard duration > 0, let onDismiss else { return }
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled, !isDismissing, !hasRequestedDismiss else { return }
            hasRequestedDismiss = true
            onDismiss()
        }
        .gesture(
            DragGesture(minimumDistance: 10)
                .onChanged { value in
                    guard onDismiss != nil, !isDismissing else { return }
                    let dx = value.translation.width
                    let dy = value.translation.height
                    if abs(dx) > abs(dy) * 1.3 {
                        dragOffset = CGSize(width: dx, height: 0)
                    } else {
                        dragOffset = CGSize(width: 0, height: dy < 0 ? dy * 0.18 : dy)
                    }
                }
                .onEnded { value in
                    guard let onDismiss, !isDismissing else { return }
                    let dx = value.translation.width
                    let dy = value.translation.height
                    let predictedDx = value.predictedEndTranslation.width
                    let predictedDy = value.predictedEndTranslation.height

                    let shouldDismissDown = dy > 28 || predictedDy > 64
                    let shouldDismissHorizontal = abs(dx) > 64 || abs(predictedDx) > 120

                    if shouldDismissDown || shouldDismissHorizontal {
                        GokeHaptics.swipeCommit()
                        isDismissing = true
                        if simplifyMotion {
                            guard !hasRequestedDismiss else { return }
                            hasRequestedDismiss = true
                            onDismiss()
                        } else {
                            let exitOffset: CGSize =
                                shouldDismissHorizontal && !shouldDismissDown
                                ? CGSize(width: (dx >= 0 ? 1 : -1) * 160, height: 0)
                                : CGSize(width: 0, height: 72)
                            withAnimation(GokeMotion.dismiss(reduceMotion: false)) {
                                dragOffset = exitOffset
                            } completion: {
                                guard !hasRequestedDismiss else { return }
                                hasRequestedDismiss = true
                                onDismiss()
                            }
                        }
                    } else {
                        withAnimation(GokeMotion.interactiveDrag(reduceMotion: simplifyMotion)) {
                            dragOffset = .zero
                        }
                    }
                },
            isEnabled: onDismiss != nil
        )
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

// MARK: - Brand Mark, Version & Settings Icon Badge

/// Displays the app's real bundled `AppIcon` clipped to Apple's continuous squircle,
/// falling back to a clean native SF Symbol tile if the bundle icon cannot be loaded.
struct GokeBrandMark: View {
    @Environment(\.gokeTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    private let size: CGFloat

    init(size: CGFloat = 64) {
        self.size = size
    }

    var body: some View {
        let cornerRadius = size * 0.2237
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        Group {
            #if canImport(UIKit)
                if let icon = Self.bundledAppIcon {
                    Image(uiImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                } else {
                    fallbackSymbol(cornerRadius: cornerRadius)
                }
            #else
                fallbackSymbol(cornerRadius: cornerRadius)
            #endif
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10),
                lineWidth: 0.75
            )
        }
        .accessibilityHidden(true)
    }

    private func fallbackSymbol(cornerRadius: CGFloat) -> some View {
        Image(systemName: "calendar")
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(theme.onAccentDynamic)
            .frame(width: size, height: size)
            .background(
                theme.accent,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
    }

    #if canImport(UIKit)
        private static let bundledAppIcon: UIImage? = {
            let info = Bundle.main.infoDictionary
            if let icons = info?["CFBundleIcons"] as? [String: Any],
                let primary = icons["CFBundlePrimaryIcon"] as? [String: Any]
            {
                if let files = primary["CFBundleIconFiles"] as? [String] {
                    for name in files.reversed() {
                        if let image = UIImage(named: name) {
                            return image
                        }
                    }
                }
                if let iconName = primary["CFBundleIconName"] as? String,
                    let image = UIImage(named: iconName)
                {
                    return image
                }
            }
            if let iconFile = info?["CFBundleIconFile"] as? String,
                let image = UIImage(named: iconFile)
            {
                return image
            }
            if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
                let data = try? Data(contentsOf: url),
                let image = UIImage(data: data)
            {
                return image
            }
            return UIImage(named: "AppIcon")
        }()
    #endif
}

/// Centralized bundle version reader aligned with `scripts/sync_ios_version.py` Info.plist keys.
enum GokeAppVersion: Sendable {
    /// Clean full SemVer display string (`GokeDisplayVersion` if non-empty, else `CFBundleShortVersionString`, else `"0.0.1"`).
    static var displayVersion: String {
        if let custom = nonEmptyInfoValue(forKey: "GokeDisplayVersion") {
            return custom
        }
        if let short = nonEmptyInfoValue(forKey: "CFBundleShortVersionString") {
            return short
        }
        return "0.0.1"
    }

    /// Monotonic bundle build number (`CFBundleVersion`, else `"1"`).
    static var buildNumber: String {
        nonEmptyInfoValue(forKey: "CFBundleVersion") ?? "1"
    }

    /// Short version label suitable for compact badges (e.g. `"v0.0.1-beta.9"`).
    static var shortLabel: String {
        "v\(displayVersion)"
    }

    /// Full version label suitable for About / diagnostics (e.g. `"v0.0.1-beta.9 (12099)"`).
    static var fullLabel: String {
        "v\(displayVersion) (\(buildNumber))"
    }

    private static func nonEmptyInfoValue(forKey key: String) -> String? {
        guard let raw = Bundle.main.infoDictionary?[key] as? String else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - iOS 17 Compatible Spinning Symbol Modifier

/// Applies continuous SF Symbol rotation on iOS 18+, graceful `.pulse` feedback on iOS 17,
/// and remains static when `accessibilityReduceMotion` or degraded `GokePerformancePolicy` is active.
struct GokeSpinningSymbolModifier: ViewModifier {
    private let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.gokePerformance) private var performance

    init(isActive: Bool) {
        self.isActive = isActive
    }

    private var shouldAnimate: Bool {
        isActive && !reduceMotion && !performance.shouldSimplifyMotion
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.symbolEffect(.rotate, isActive: shouldAnimate)
        } else {
            content.symbolEffect(.pulse, isActive: shouldAnimate)
        }
    }
}

extension View {
    /// iOS 17-safe spinning SF Symbol effect (`.rotate` on iOS 18+, `.pulse` on iOS 17, static when degraded).
    func gokeSpinningSymbol(isActive: Bool) -> some View {
        modifier(GokeSpinningSymbolModifier(isActive: isActive))
    }
}

// MARK: - GokeErrorBannerSection & GokeErrorBannerCard

/// Shared inner layout and `GokeErrorLog` diagnostic reporting used by both
/// `GokeErrorBannerSection` (native `List`/`Form` section) and `GokeErrorBannerCard`
/// (`ScrollView` / inline `Section` card).
private struct GokeErrorBannerContent: View {
    let messages: [String]
    let monospacedDigits: Bool
    let retryTitle: String
    let onRetry: (() -> Void)?
    let retryDisabled: Bool
    let secondaryTitle: String?
    let onSecondaryAction: (() -> Void)?
    let suggestsPortalSelfCheck: Bool
    let onOpenPortalSelfCheck: (() -> Void)?
    let diagnosticSource: String?
    let diagnosticDetail: String?
    let onDismiss: (() -> Void)?

    @Environment(\.gokeTheme) private var theme
    @Environment(AppRouter.self) private var router: AppRouter?
    @Environment(AppContainer.self) private var container: AppContainer?
    @State private var copiedDiagnostics: Bool = false

    private var primaryMessage: String {
        messages.joined(separator: "\n")
    }

    private var hasDiagnostics: Bool {
        guard let detail = diagnosticDetail?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return !detail.isEmpty
    }

    private var canOpenPortalSelfCheck: Bool {
        onOpenPortalSelfCheck != nil || (suggestsPortalSelfCheck && router != nil)
    }

    private var hasActions: Bool {
        onRetry != nil
            || (secondaryTitle != nil && onSecondaryAction != nil)
            || canOpenPortalSelfCheck
            || hasDiagnostics
    }

    var body: some View {
        Group {
            if hasActions || onDismiss != nil {
                VStack(alignment: .leading, spacing: GokeSpacing.sm) {
                    messageHeader

                    if hasActions {
                        HStack(spacing: GokeSpacing.sm) {
                            if let onRetry {
                                Button(retryTitle, action: onRetry)
                                    .buttonStyle(.bordered)
                                    .buttonBorderShape(.capsule)
                                    .controlSize(.small)
                                    .tint(theme.error)
                                    .disabled(retryDisabled)
                            }

                            if let secondaryTitle, let onSecondaryAction {
                                Button(secondaryTitle, action: onSecondaryAction)
                                    .buttonStyle(.bordered)
                                    .buttonBorderShape(.capsule)
                                    .controlSize(.small)
                                    .tint(theme.error)
                            }

                            if canOpenPortalSelfCheck {
                                Button("校园网自检") {
                                    if let onOpenPortalSelfCheck {
                                        onOpenPortalSelfCheck()
                                    } else {
                                        container?.portalReachability.requestAutoCheckOnNextOpen()
                                        router?.push(.reliability)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .controlSize(.small)
                                .tint(theme.error)
                            }

                            if hasDiagnostics {
                                Button(copiedDiagnostics ? "已复制诊断信息" : "复制诊断信息") {
                                    copyDiagnostics()
                                }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .controlSize(.small)
                                .tint(theme.error)
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            } else {
                ForEach(Array(messages.enumerated()), id: \.offset) { _, line in
                    bannerLabel(line)
                }
            }
        }
        .onChange(of: messages) { _, _ in
            copiedDiagnostics = false
        }
    }

    @ViewBuilder
    private var messageHeader: some View {
        if let onDismiss {
            HStack(alignment: .top, spacing: GokeSpacing.sm) {
                VStack(alignment: .leading, spacing: GokeSpacing.xs) {
                    ForEach(Array(messages.enumerated()), id: \.offset) { _, line in
                        bannerLabel(line)
                    }
                }
                Spacer(minLength: 4)
                Button(action: onDismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(theme.muted)
                        .gokeMinTapTarget(44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("关闭错误提示")
            }
        } else {
            ForEach(Array(messages.enumerated()), id: \.offset) { _, line in
                bannerLabel(line)
            }
        }
    }

    @ViewBuilder
    private func bannerLabel(_ text: String) -> some View {
        Label {
            if monospacedDigits {
                Text(text)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(theme.error)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(theme.error)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(theme.error)
        }
    }

    private func copyDiagnostics() {
        let source = diagnosticSource ?? "GokeApp"
        let detail = diagnosticDetail ?? ""
        let summary = primaryMessage
        let portalSummary = container?.portalReachability.latestCompactSummary
        Task {
            await GokeErrorLog.shared.record(
                source: source,
                summary: summary,
                detail: detail
            )
            let report = await GokeErrorLog.shared.formattedDiagnosticReport(
                limit: 5,
                portalSummary: portalSummary
            )
            #if canImport(UIKit)
                UIPasteboard.general.string = report
            #endif
            copiedDiagnostics = true
        }
    }
}

/// Reusable native `List`/`Form` error banner styled with `theme.errorContainer` and `theme.error`.
/// Supports an optional section header, single- or multi-line messages with optional monospaced digits,
/// an inline retry button, optional secondary recovery action (e.g. re-login),
/// optional diagnostic copy action backed by `GokeErrorLog`, and optional dismiss button.
struct GokeErrorBannerSection: View {
    let messages: [String]
    let sectionHeader: String?
    let monospacedDigits: Bool
    let retryTitle: String
    let onRetry: (() -> Void)?
    let retryDisabled: Bool
    let secondaryTitle: String?
    let onSecondaryAction: (() -> Void)?
    let suggestsPortalSelfCheck: Bool
    let onOpenPortalSelfCheck: (() -> Void)?
    let diagnosticSource: String?
    let diagnosticDetail: String?
    let onDismiss: (() -> Void)?

    @Environment(\.gokeTheme) private var theme

    init(
        message: String,
        sectionHeader: String? = nil,
        monospacedDigits: Bool = false,
        retryTitle: String = "重试",
        onRetry: (() -> Void)? = nil,
        retryDisabled: Bool = false,
        secondaryTitle: String? = nil,
        onSecondaryAction: (() -> Void)? = nil,
        suggestsPortalSelfCheck: Bool = false,
        onOpenPortalSelfCheck: (() -> Void)? = nil,
        diagnosticSource: String? = nil,
        diagnosticDetail: String? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.init(
            messages: [message],
            sectionHeader: sectionHeader,
            monospacedDigits: monospacedDigits,
            retryTitle: retryTitle,
            onRetry: onRetry,
            retryDisabled: retryDisabled,
            secondaryTitle: secondaryTitle,
            onSecondaryAction: onSecondaryAction,
            suggestsPortalSelfCheck: suggestsPortalSelfCheck,
            onOpenPortalSelfCheck: onOpenPortalSelfCheck,
            diagnosticSource: diagnosticSource,
            diagnosticDetail: diagnosticDetail,
            onDismiss: onDismiss
        )
    }

    init(
        messages: [String],
        sectionHeader: String? = nil,
        monospacedDigits: Bool = false,
        retryTitle: String = "重试",
        onRetry: (() -> Void)? = nil,
        retryDisabled: Bool = false,
        secondaryTitle: String? = nil,
        onSecondaryAction: (() -> Void)? = nil,
        suggestsPortalSelfCheck: Bool = false,
        onOpenPortalSelfCheck: (() -> Void)? = nil,
        diagnosticSource: String? = nil,
        diagnosticDetail: String? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.messages = messages
        self.sectionHeader = sectionHeader
        self.monospacedDigits = monospacedDigits
        self.retryTitle = retryTitle
        self.onRetry = onRetry
        self.retryDisabled = retryDisabled
        self.secondaryTitle = secondaryTitle
        self.onSecondaryAction = onSecondaryAction
        self.suggestsPortalSelfCheck = suggestsPortalSelfCheck
        self.onOpenPortalSelfCheck = onOpenPortalSelfCheck
        self.diagnosticSource = diagnosticSource
        self.diagnosticDetail = diagnosticDetail
        self.onDismiss = onDismiss
    }

    var body: some View {
        if let sectionHeader, !sectionHeader.isEmpty {
            Section(sectionHeader) {
                content
            }
            .listRowBackground(theme.errorContainer)
        } else {
            Section {
                content
            }
            .listRowBackground(theme.errorContainer)
        }
    }

    private var content: some View {
        GokeErrorBannerContent(
            messages: messages,
            monospacedDigits: monospacedDigits,
            retryTitle: retryTitle,
            onRetry: onRetry,
            retryDisabled: retryDisabled,
            secondaryTitle: secondaryTitle,
            onSecondaryAction: onSecondaryAction,
            suggestsPortalSelfCheck: suggestsPortalSelfCheck,
            onOpenPortalSelfCheck: onOpenPortalSelfCheck,
            diagnosticSource: diagnosticSource,
            diagnosticDetail: diagnosticDetail,
            onDismiss: onDismiss
        )
    }
}

/// Reusable non-`Form` error banner card styled with `theme.errorContainer` and `theme.error`,
/// for `ScrollView` and inline `Section` rows. Shares identical rendering and `GokeErrorLog`
/// diagnostic copying with `GokeErrorBannerSection`.
struct GokeErrorBannerCard: View {
    let messages: [String]
    let monospacedDigits: Bool
    let retryTitle: String
    let onRetry: (() -> Void)?
    let retryDisabled: Bool
    let secondaryTitle: String?
    let onSecondaryAction: (() -> Void)?
    let suggestsPortalSelfCheck: Bool
    let onOpenPortalSelfCheck: (() -> Void)?
    let diagnosticSource: String?
    let diagnosticDetail: String?
    let onDismiss: (() -> Void)?

    @Environment(\.gokeTheme) private var theme

    init(
        message: String,
        monospacedDigits: Bool = false,
        retryTitle: String = "重试",
        onRetry: (() -> Void)? = nil,
        retryDisabled: Bool = false,
        secondaryTitle: String? = nil,
        onSecondaryAction: (() -> Void)? = nil,
        suggestsPortalSelfCheck: Bool = false,
        onOpenPortalSelfCheck: (() -> Void)? = nil,
        diagnosticSource: String? = nil,
        diagnosticDetail: String? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.init(
            messages: [message],
            monospacedDigits: monospacedDigits,
            retryTitle: retryTitle,
            onRetry: onRetry,
            retryDisabled: retryDisabled,
            secondaryTitle: secondaryTitle,
            onSecondaryAction: onSecondaryAction,
            suggestsPortalSelfCheck: suggestsPortalSelfCheck,
            onOpenPortalSelfCheck: onOpenPortalSelfCheck,
            diagnosticSource: diagnosticSource,
            diagnosticDetail: diagnosticDetail,
            onDismiss: onDismiss
        )
    }

    init(
        messages: [String],
        monospacedDigits: Bool = false,
        retryTitle: String = "重试",
        onRetry: (() -> Void)? = nil,
        retryDisabled: Bool = false,
        secondaryTitle: String? = nil,
        onSecondaryAction: (() -> Void)? = nil,
        suggestsPortalSelfCheck: Bool = false,
        onOpenPortalSelfCheck: (() -> Void)? = nil,
        diagnosticSource: String? = nil,
        diagnosticDetail: String? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.messages = messages
        self.monospacedDigits = monospacedDigits
        self.retryTitle = retryTitle
        self.onRetry = onRetry
        self.retryDisabled = retryDisabled
        self.secondaryTitle = secondaryTitle
        self.onSecondaryAction = onSecondaryAction
        self.suggestsPortalSelfCheck = suggestsPortalSelfCheck
        self.onOpenPortalSelfCheck = onOpenPortalSelfCheck
        self.diagnosticSource = diagnosticSource
        self.diagnosticDetail = diagnosticDetail
        self.onDismiss = onDismiss
    }

    var body: some View {
        GokeErrorBannerContent(
            messages: messages,
            monospacedDigits: monospacedDigits,
            retryTitle: retryTitle,
            onRetry: onRetry,
            retryDisabled: retryDisabled,
            secondaryTitle: secondaryTitle,
            onSecondaryAction: onSecondaryAction,
            suggestsPortalSelfCheck: suggestsPortalSelfCheck,
            onOpenPortalSelfCheck: onOpenPortalSelfCheck,
            diagnosticSource: diagnosticSource,
            diagnosticDetail: diagnosticDetail,
            onDismiss: onDismiss
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, GokeSpacing.md)
        .padding(.vertical, GokeSpacing.sm)
        .background(
            theme.errorContainer,
            in: RoundedRectangle(cornerRadius: GokeRadius.card, style: .continuous)
        )
    }
}
