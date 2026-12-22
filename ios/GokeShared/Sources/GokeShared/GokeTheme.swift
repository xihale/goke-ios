import GokeCoreModel
import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

// MARK: - Color Hex & Dynamic Light/Dark Helpers

public extension Color {
    /// Creates a color from a 24-bit RGB hex value (e.g. `0x2B6CB0`).
    init(hex: UInt32, opacity: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }

    /// Creates a dynamic color that resolves to `light` in light mode and `dark` in dark mode.
    init(light: UInt32, dark: UInt32, opacity: Double = 1.0) {
        #if canImport(UIKit)
            self.init(
                uiColor: UIColor { traits in
                    let hex = traits.userInterfaceStyle == .dark ? dark : light
                    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
                    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
                    let b = CGFloat(hex & 0xFF) / 255.0
                    return UIColor(red: r, green: g, blue: b, alpha: CGFloat(opacity))
                }
            )
        #else
            self.init(hex: light, opacity: opacity)
        #endif
    }

    /// Creates a dynamic color from prebuilt light and dark `Color` values.
    init(light: Color, dark: Color) {
        #if canImport(UIKit)
            self.init(
                uiColor: UIColor { traits in
                    traits.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
                }
            )
        #else
            self = light
        #endif
    }
}

// MARK: - Botanical Course Color Pairs

/// A paired background/foreground color token for timetable courses and fixed time-blocks.
public struct CourseColorPair: Sendable, Equatable, Hashable {
    public let index: Int
    public let name: String
    public let background: Color
    public let foreground: Color

    public init(index: Int, name: String, background: Color, foreground: Color) {
        self.index = index
        self.name = name
        self.background = background
        self.foreground = foreground
    }

    // MARK: - Tonal Progress Wipe & Finished Dimming

    /// Subtle elapsed-portion blend opacity for ongoing timetable blocks (14%, no hard frontier line).
    public static let elapsedBlendOpacity: Double = 0.14
    /// Dimmed surface opacity for finished timetable blocks.
    public static let finishedSurfaceOpacity: Double = 0.55
    /// Dimmed ink opacity for finished timetable blocks.
    public static let finishedInkOpacity: Double = 0.72

    /// Soft botanical tint overlaid on the elapsed portion of an ongoing time-block.
    public var elapsedTint: Color {
        foreground.opacity(Self.elapsedBlendOpacity)
    }

    /// Dimmed surface fill for a finished time-block.
    public var finishedBackground: Color {
        background.opacity(Self.finishedSurfaceOpacity)
    }

    /// Dimmed foreground ink for a finished time-block.
    public var finishedForeground: Color {
        foreground.opacity(Self.finishedInkOpacity)
    }

    /// Returns the appropriate surface color for finished vs. active/upcoming blocks.
    public func surfaceColor(isFinished: Bool) -> Color {
        isFinished ? finishedBackground : background
    }

    /// Returns the appropriate ink color for finished vs. active/upcoming blocks.
    public func inkColor(isFinished: Bool) -> Color {
        isFinished ? finishedForeground : foreground
    }

    /// Crisp saturated left-edge accent bar color for Apple Calendar-style timetable blocks & timeline rows.
    public var barColor: Color {
        switch index {
        case 0: Color(light: 0x2D7DA3, dark: 0x7AC7F0)  // Sky
        case 1: Color(light: 0x1E7A6D, dark: 0x4FD1B8)  // Mint
        case 2: Color(light: 0x5E56B0, dark: 0xA69DF2)  // Iris
        case 3: Color(light: 0xB08A1E, dark: 0xF2CE63)  // Wheat
        case 4: Color(light: 0xCC623D, dark: 0xF59D7D)  // Peach
        case 5: Color(light: 0x488244, dark: 0x8FD487)  // Sage
        case 6: Color(light: 0xBF4366, dark: 0xF28CA8)  // Rose
        case 7: Color(light: 0x4C62B0, dark: 0x93A8F2)  // Mist
        default: foreground
        }
    }

    /// Fixed bright dark-surface foreground color for always-black surfaces (e.g. Dynamic Island in Light Mode).
    public var darkForeground: Color {
        switch index {
        case 0: Color(hex: 0xBFE0F0)  // Sky
        case 1: Color(hex: 0xB2E3D8)  // Mint
        case 2: Color(hex: 0xD3D0F5)  // Iris
        case 3: Color(hex: 0xF0E5B6)  // Wheat
        case 4: Color(hex: 0xF5D2BF)  // Peach
        case 5: Color(hex: 0xCFE5C8)  // Sage
        case 6: Color(hex: 0xF4CBD7)  // Rose
        case 7: Color(hex: 0xC9D3F5)  // Mist
        default: Color(hex: 0xB2E3D8)
        }
    }

    /// Fixed bright dark-surface accent bar & keyline color for always-black surfaces (e.g. Dynamic Island).
    public var darkBarColor: Color {
        switch index {
        case 0: Color(hex: 0x7AC7F0)  // Sky
        case 1: Color(hex: 0x4FD1B8)  // Mint
        case 2: Color(hex: 0xA69DF2)  // Iris
        case 3: Color(hex: 0xF2CE63)  // Wheat
        case 4: Color(hex: 0xF59D7D)  // Peach
        case 5: Color(hex: 0x8FD487)  // Sage
        case 6: Color(hex: 0xF28CA8)  // Rose
        case 7: Color(hex: 0x93A8F2)  // Mist
        default: Color(hex: 0x4FD1B8)
        }
    }

    /// Subtle top-to-bottom botanical tonal progress wipe with a soft feathered edge (zero hard frontier line).
    public func progressWipeGradient(progress: Double) -> LinearGradient {
        progressWipeGradient(progress: progress, startPoint: .top, endPoint: .bottom)
    }

    /// Subtle left-to-right botanical tonal progress wipe for horizontal agenda rows (matches Android `CourseProgressAxis.HORIZONTAL`).
    public func horizontalProgressWipeGradient(progress: Double) -> LinearGradient {
        progressWipeGradient(progress: progress, startPoint: .leading, endPoint: .trailing)
    }

    private func progressWipeGradient(progress: Double, startPoint: UnitPoint, endPoint: UnitPoint) -> LinearGradient {
        let clamped = min(max(progress, 0.0), 1.0)
        if clamped <= 0.001 {
            return LinearGradient(colors: [.clear, .clear], startPoint: startPoint, endPoint: endPoint)
        }
        if clamped >= 0.999 {
            return LinearGradient(colors: [elapsedTint, elapsedTint], startPoint: startPoint, endPoint: endPoint)
        }
        let feather = 0.035
        let fadeStart = max(0.0, clamped - feather)
        let fadeEnd = min(1.0, clamped + feather)
        return LinearGradient(
            stops: [
                .init(color: elapsedTint, location: 0.0),
                .init(color: elapsedTint, location: fadeStart),
                .init(color: .clear, location: fadeEnd),
                .init(color: .clear, location: 1.0),
            ],
            startPoint: startPoint,
            endPoint: endPoint
        )
    }

    /// The 8 botanical course color pairs from Goke's `Theme.kt` source of truth.
    public static let botanical: [CourseColorPair] = [
        CourseColorPair(
            index: 0,
            name: "Sky",
            background: Color(light: 0xD9E8EF, dark: 0x2B4350),
            foreground: Color(light: 0x3B6173, dark: 0xBFE0F0)
        ),
        CourseColorPair(
            index: 1,
            name: "Mint",
            background: Color(light: 0xBFDCD5, dark: 0x24463F),
            foreground: Color(light: 0x2C5B53, dark: 0xB2E3D8)
        ),
        CourseColorPair(
            index: 2,
            name: "Iris",
            background: Color(light: 0xDAD8EE, dark: 0x38355A),
            foreground: Color(light: 0x4F4D7C, dark: 0xD3D0F5)
        ),
        CourseColorPair(
            index: 3,
            name: "Wheat",
            background: Color(light: 0xF3EBCF, dark: 0x4A4224),
            foreground: Color(light: 0x75662F, dark: 0xF0E5B6)
        ),
        CourseColorPair(
            index: 4,
            name: "Peach",
            background: Color(light: 0xF7DFD2, dark: 0x503629),
            foreground: Color(light: 0x85503A, dark: 0xF5D2BF)
        ),
        CourseColorPair(
            index: 5,
            name: "Sage",
            background: Color(light: 0xDFE8DA, dark: 0x33442F),
            foreground: Color(light: 0x4B5F49, dark: 0xCFE5C8)
        ),
        CourseColorPair(
            index: 6,
            name: "Rose",
            background: Color(light: 0xF4D9E0, dark: 0x56323E),
            foreground: Color(light: 0x83465A, dark: 0xF4CBD7)
        ),
        CourseColorPair(
            index: 7,
            name: "Mist",
            background: Color(light: 0xD2D8EA, dark: 0x303A5E),
            foreground: Color(light: 0x454F7A, dark: 0xC9D3F5)
        ),
    ]
}

// MARK: - Theme Presets

/// Legacy theme preset keys retained for source/storage compatibility.
/// The former mint brand preset is retired and maps to the default blue fallback
/// (`#2B6CB0` light / `#8FB8EE` dark, matching Android `DefaultBlueSeed`).
/// On iOS, `GokeTheme.native` always uses authentic system colors.
public enum GokeThemePreset: String, CaseIterable, Identifiable, Sendable, Hashable, Codable {
    case mint
    case peach
    case lavender
    case sky
    case rose
    case lemon

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .mint: "默认蓝"
        case .peach: "蜜桃"
        case .lavender: "薰衣草"
        case .sky: "天空"
        case .rose: "玫瑰"
        case .lemon: "柠檬"
        }
    }

    public var seedHex: UInt32 {
        switch self {
        case .mint: 0x2B6CB0
        case .peach: 0xE8836B
        case .lavender: 0x7A6CC4
        case .sky: 0x4A90D9
        case .rose: 0xD65C7A
        case .lemon: 0xC9A227
        }
    }

    public var seedColor: Color {
        Color(hex: seedHex)
    }

    public static func from(key: String) -> GokeThemePreset {
        GokeThemePreset(rawValue: key.lowercased()) ?? .mint
    }
}

// MARK: - Design Metrics, Typography & Motion

public enum GokeRadius {
    /// Compact system controls (chips, small badges).
    public static let control: CGFloat = 8
    /// Inset-grouped list corner radius on iOS 17/18 (iOS 26 uses concentric shapes).
    public static let grouped: CGFloat = 10
    /// Standard grouped card / surface.
    public static let card: CGFloat = 12
    public static let xs: CGFloat = 4
    public static let sm: CGFloat = 12
    public static let md: CGFloat = 16
    /// Sheets / legacy only — do not use for list-like cards.
    public static let lg: CGFloat = 24
    /// Sheets / legacy only — do not use for list-like cards.
    public static let xl: CGFloat = 28
    public static let pill: CGFloat = 999
}

public enum GokeSpacing {
    public static let xs: CGFloat = 4
    public static let sm: CGFloat = 8
    public static let md: CGFloat = 12
    public static let lg: CGFloat = 16
    public static let xl: CGFloat = 24
}

/// Dynamic-Type-aware text-style tokens. Prefer the HIG names; the Material-era names are
/// kept as aliases so existing call sites scale with the user's text size automatically.
public enum GokeTypography {
    // HIG text styles
    public static let largeTitle: Font = .largeTitle.weight(.bold)
    public static let title: Font = .title2.weight(.semibold)
    public static let headline: Font = .headline
    public static let body: Font = .body
    public static let callout: Font = .callout
    public static let subheadline: Font = .subheadline
    public static let footnote: Font = .footnote
    public static let caption: Font = .caption

    // Legacy aliases (re-pointed onto text styles)
    public static let headlineMedium: Font = .title2.weight(.semibold)
    public static let titleLarge: Font = .title3.weight(.semibold)
    public static let titleMedium: Font = .headline
    public static let bodyLarge: Font = .body
    public static let bodyMedium: Font = .subheadline
    public static let labelLarge: Font = .subheadline.weight(.medium)
    public static let labelMedium: Font = .footnote.weight(.medium)
    public static let labelSmall: Font = .caption.weight(.medium)
}

public enum GokeMotion {
    // System-preset motion (iOS 17+). Names below map the legacy tokens onto these.
    /// `.snappy` — default for small state changes (toggles, chips, selection).
    public static let snappy: Animation = .snappy(duration: 0.25)
    /// `.smooth` — default for layout/panels and content settles.
    public static let smooth: Animation = .smooth(duration: 0.35)
    /// `.bouncy` — rare, playful confirmation only (e.g. completion).
    public static let bouncy: Animation = .bouncy(duration: 0.4, extraBounce: 0.1)

    /// Immediate tactile detent (press-down feedback). Critically damped.
    public static let pressSpring: Animation = .snappy(duration: 0.12, extraBounce: 0)
    /// Crisp micro-interactions: chip/tray toggles, calendar day ring, row snap-back, numeric counters.
    public static let snappySpring: Animation = .snappy(duration: 0.2, extraBounce: 0)
    /// Panels, disclosures, month↔week grid height, and toast entrance.
    public static let standardSpring: Animation = .smooth(duration: 0.28)
    /// Direct-manipulation drag follow & snapback.
    public static let interactiveDragSpring: Animation = .interactiveSpring(
        response: 0.18,
        dampingFraction: 0.92,
        blendDuration: 0.04
    )
    /// Calm fluid settles (progress ring sweep, progress bars).
    public static let gentleSpring: Animation = .smooth(duration: 0.35)
    /// Fast asymmetric exit curve for dismissing overlays, toasts, and popovers.
    public static let dismissAnimation: Animation = .easeOut(duration: 0.16)
    /// Overlay sheet enter.
    public static let sheetEnterSpring: Animation = .smooth(duration: 0.3)
    /// Overlay sheet exit.
    public static let sheetExitAnimation: Animation = .easeOut(duration: 0.18)
    /// Subtle opacity-only crossfade for transitions under Reduce Motion or degraded performance.
    public static let reduceMotionCrossfade: Animation = .easeOut(duration: 0.12)

    public static func press(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : pressSpring
    }

    public static func snappy(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : snappySpring
    }

    public static func standard(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : standardSpring
    }

    public static func interactiveDrag(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : interactiveDragSpring
    }

    public static func gentle(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : gentleSpring
    }

    public static func dismiss(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : dismissAnimation
    }

    public static func sheetEnter(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : sheetEnterSpring
    }

    public static func sheetExit(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : sheetExitAnimation
    }

    public static func crossfade(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : reduceMotionCrossfade
    }
}

// MARK: - GokeTheme

/// Pure native iOS semantic palette.
///
/// Goke has no custom theme: every token resolves to an authentic iOS system color
/// (`systemGroupedBackground`, `label`, `separator`, `tintColor`, …) so the app looks and adapts
/// (Light / Dark / Increased Contrast) exactly like Apple Reminders, Calendar and Settings.
/// Token names are kept for source compatibility with Features, widgets and Live Activities.
public struct GokeTheme: Sendable, Equatable, Hashable {
    // Paper & Surface hierarchy
    public let paper: Color
    public let surface: Color
    public let surfaceHigh: Color
    public let surfaceHighest: Color

    // Ink & Outlines
    public let ink: Color
    public let muted: Color
    public let outline: Color
    public let outlineVariant: Color

    // Primary Accent (system tint)
    public let accent: Color
    public let onAccent: Color
    public let accentContainer: Color
    public let onAccentContainer: Color

    // Secondary & Tertiary
    public let secondary: Color
    public let onSecondary: Color
    public let secondaryContainer: Color
    public let onSecondaryContainer: Color

    public let tertiary: Color
    public let onTertiary: Color
    public let tertiaryContainer: Color
    public let onTertiaryContainer: Color

    // Semantic Signals
    public let error: Color
    public let onError: Color
    public let errorContainer: Color
    public let onErrorContainer: Color

    public let success: Color
    public let added: Color
    public let modified: Color
    public let onModified: Color
    public let removed: Color
    public let conflictBg: Color

    // Task Priorities
    public let priorityLow: Color
    public let priorityMedium: Color
    public let priorityHigh: Color

    // Sticky-note reminder tokens (system yellow)
    public let stickyBg: Color
    public let stickyBorder: Color
    public let stickyFg: Color

    // Course identity colors
    public let courseColors: [CourseColorPair]

    /// There is exactly one (native) theme, so all instances are equal.
    public static func == (lhs: GokeTheme, rhs: GokeTheme) -> Bool { true }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(0)
    }

    /// Returns the course color pair for `index`, safely wrapping negative and large indices.
    public func courseColor(index: Int) -> CourseColorPair {
        let count = courseColors.count
        let normalized = ((index % count) + count) % count
        return courseColors[normalized]
    }

    /// Always the native theme; `settings` is accepted for call-site compatibility with widgets.
    public static func resolve(settings: AppSettings) -> GokeTheme {
        .native
    }

    /// Returns the semantic color for a task priority (`0` = none, `1` = low, `2` = medium, `3+` = high).
    public func priorityColor(_ priority: Int) -> Color? {
        switch priority {
        case ...0: nil
        case 1: priorityLow
        case 2: priorityMedium
        default: priorityHigh
        }
    }

    // MARK: - iOS Semantic Surface Colors

    public var systemBackground: Color { Native.systemBackground }
    public var secondarySystemBackground: Color { Native.secondarySystemBackground }
    public var tertiarySystemBackground: Color { Native.tertiarySystemBackground }
    public var groupedBackground: Color { Native.groupedBackground }
    public var groupedSurface: Color { Native.groupedSurface }
    public var tertiaryGroupedSurface: Color { Native.tertiaryGroupedSurface }
    public var fill: Color { Native.fill }
    public var secondaryFill: Color { Native.secondaryFill }
    public var tertiaryFill: Color { Native.tertiaryFill }
    public var quaternaryFill: Color { Native.quaternaryFill }
    public var separator: Color { Native.separator }
    public var opaqueSeparator: Color { Native.opaqueSeparator }

    // MARK: - Chrome Semantic Aliases

    /// Screen canvas for grouped screens (alias of `groupedBackground`).
    public var canvas: Color { groupedBackground }
    /// Card/row surface on a grouped canvas (alias of `groupedSurface`).
    public var card: Color { groupedSurface }
    /// Primary chrome text (`.primary`).
    public var primaryLabel: Color { .primary }
    /// Secondary chrome text (`.secondary`).
    public var secondaryLabel: Color { .secondary }

    // MARK: - The Native Theme

    /// The single, system-native theme.
    public static let native = GokeTheme(
        paper: Native.groupedBackground,
        surface: Native.groupedSurface,
        surfaceHigh: Native.tertiaryGroupedSurface,
        surfaceHighest: Native.secondaryFill,
        ink: Native.label,
        muted: Native.secondaryLabel,
        outline: Native.opaqueSeparator,
        outlineVariant: Native.separator,
        accent: Native.systemAccent,
        onAccent: .white,
        accentContainer: Native.systemAccent.opacity(0.15),
        onAccentContainer: Native.systemAccent,
        secondary: Native.orange,
        onSecondary: .white,
        secondaryContainer: Native.orange.opacity(0.15),
        onSecondaryContainer: Native.orange,
        tertiary: Native.purple,
        onTertiary: .white,
        tertiaryContainer: Native.purple.opacity(0.15),
        onTertiaryContainer: Native.purple,
        error: Native.red,
        onError: .white,
        errorContainer: Native.red.opacity(0.15),
        onErrorContainer: Native.red,
        success: Native.green,
        added: Native.green,
        modified: Native.orange,
        onModified: Native.orange,
        removed: Native.red,
        conflictBg: Native.red.opacity(0.15),
        priorityLow: Native.blue,
        priorityMedium: Native.orange,
        priorityHigh: Native.red,
        stickyBg: Native.yellow.opacity(0.28),
        stickyBorder: Native.yellow.opacity(0.55),
        stickyFg: Native.label,
        courseColors: CourseColorPair.botanical
    )

    /// Retired mint alias — resolves to `native` (system-native blue accent; Android fallback `#2B6CB0` / `#8FB8EE`).
    public static var mint: GokeTheme { native }

    /// Source-compatible: every preset resolves to the native theme.
    public static func forPreset(_ preset: GokeThemePreset) -> GokeTheme { native }

    /// Source-compatible: custom seeds are ignored; the native theme is always returned.
    public static func custom(seedHex: UInt32) -> GokeTheme { native }
}

/// Authentic iOS system colors (UIKit-backed on iOS, Apple-spec constants elsewhere).
private enum Native {
    /// Native iOS system accent tint (`UIColor.systemBlue` — `#007AFF` Light / `#0A84FF` Dark).
    static var systemAccent: Color { blue }

    #if canImport(UIKit)
        static var systemBackground: Color { Color(uiColor: .systemBackground) }
        static var secondarySystemBackground: Color { Color(uiColor: .secondarySystemBackground) }
        static var tertiarySystemBackground: Color { Color(uiColor: .tertiarySystemBackground) }
        static var groupedBackground: Color { Color(uiColor: .systemGroupedBackground) }
        static var groupedSurface: Color { Color(uiColor: .secondarySystemGroupedBackground) }
        static var tertiaryGroupedSurface: Color { Color(uiColor: .tertiarySystemGroupedBackground) }
        static var fill: Color { Color(uiColor: .systemFill) }
        static var secondaryFill: Color { Color(uiColor: .secondarySystemFill) }
        static var tertiaryFill: Color { Color(uiColor: .tertiarySystemFill) }
        static var quaternaryFill: Color { Color(uiColor: .quaternarySystemFill) }
        static var separator: Color { Color(uiColor: .separator) }
        static var opaqueSeparator: Color { Color(uiColor: .opaqueSeparator) }
        static var label: Color { Color(uiColor: .label) }
        static var secondaryLabel: Color { Color(uiColor: .secondaryLabel) }
        static var red: Color { Color(uiColor: .systemRed) }
        static var orange: Color { Color(uiColor: .systemOrange) }
        static var yellow: Color { Color(uiColor: .systemYellow) }
        static var green: Color { Color(uiColor: .systemGreen) }
        static var blue: Color { Color(uiColor: .systemBlue) }
        static var purple: Color { Color(uiColor: .systemPurple) }
    #else
        static var systemBackground: Color { Color(light: 0xFFFFFF, dark: 0x000000) }
        static var secondarySystemBackground: Color { Color(light: 0xF2F2F7, dark: 0x1C1C1E) }
        static var tertiarySystemBackground: Color { Color(light: 0xFFFFFF, dark: 0x2C2C2E) }
        static var groupedBackground: Color { Color(light: 0xF2F2F7, dark: 0x000000) }
        static var groupedSurface: Color { Color(light: 0xFFFFFF, dark: 0x1C1C1E) }
        static var tertiaryGroupedSurface: Color { Color(light: 0xF2F2F7, dark: 0x2C2C2E) }
        static var fill: Color { Color(light: 0x787880, dark: 0x787880).opacity(0.2) }
        static var secondaryFill: Color { Color(light: 0x787880, dark: 0x787880).opacity(0.16) }
        static var tertiaryFill: Color { Color(light: 0x767680, dark: 0x767680).opacity(0.12) }
        static var quaternaryFill: Color { Color(light: 0x747480, dark: 0x767680).opacity(0.08) }
        static var separator: Color { Color(light: 0x3C3C43, dark: 0x545458).opacity(0.3) }
        static var opaqueSeparator: Color { Color(light: 0xC6C6C8, dark: 0x38383A) }
        static var label: Color { Color(light: 0x000000, dark: 0xFFFFFF) }
        static var secondaryLabel: Color { Color(light: 0x3C3C43, dark: 0xEBEBF5).opacity(0.6) }
        static var red: Color { Color(light: 0xFF3B30, dark: 0xFF453A) }
        static var orange: Color { Color(light: 0xFF9500, dark: 0xFF9F0A) }
        static var yellow: Color { Color(light: 0xFFCC00, dark: 0xFFD60A) }
        static var green: Color { Color(light: 0x34C759, dark: 0x30D158) }
        static var blue: Color { Color(light: 0x007AFF, dark: 0x0A84FF) }
        static var purple: Color { Color(light: 0xAF52DE, dark: 0xBF5AF2) }
    #endif
}

// MARK: - SwiftUI Environment Integration

private struct GokeThemeKey: EnvironmentKey {
    static let defaultValue: GokeTheme = .native
}

public extension EnvironmentValues {
    var gokeTheme: GokeTheme {
        get { self[GokeThemeKey.self] }
        set { self[GokeThemeKey.self] = newValue }
    }
}

public extension View {
    /// Injects `GokeTheme` into the SwiftUI environment and aligns the system accent tint.
    func gokeTheme(_ theme: GokeTheme) -> some View {
        self
            .environment(\.gokeTheme, theme)
            .tint(theme.accent)
    }
}

// MARK: - CourseProgressStyle (Android CourseProgressStyle.kt Parity)

/// Direction of progressive course/block desaturation wipe.
/// Horizontal for timeline rows (Today / Calendar), vertical for timetable grid blocks.
public enum CourseProgressAxis: Sendable, Hashable {
    case horizontal
    case vertical
}

/// Desaturated paper-tonal progress styling matching Android `CourseProgressStyle.kt`.
public enum CourseProgressStyle {
    /// Linearly interpolates two dynamic SwiftUI colors in sRGB space per trait collection.
    public static func lerp(_ from: Color, _ to: Color, fraction: Double) -> Color {
        let t = CGFloat(min(max(fraction, 0.0), 1.0))
        #if canImport(UIKit)
            return Color(
                uiColor: UIColor { traits in
                    let c1 = UIColor(from).resolvedColor(with: traits)
                    let c2 = UIColor(to).resolvedColor(with: traits)
                    var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
                    var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
                    c1.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
                    c2.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
                    return UIColor(
                        red: r1 + (r2 - r1) * t,
                        green: g1 + (g2 - g1) * t,
                        blue: b1 + (b2 - b1) * t,
                        alpha: a1 + (a2 - a1) * t
                    )
                }
            )
        #else
            return t < 0.5 ? from : to
        #endif
    }

    /// Linearly interpolates two dynamic SwiftUI colors in sRGB space per trait collection,
    /// supporting distinct blend fractions in light vs dark mode.
    public static func lerp(
        _ from: Color,
        _ to: Color,
        lightFraction: Double,
        darkFraction: Double,
        lightAlpha: Double = 1.0,
        darkAlpha: Double = 1.0
    ) -> Color {
        let lt = CGFloat(min(max(lightFraction, 0.0), 1.0))
        let dt = CGFloat(min(max(darkFraction, 0.0), 1.0))
        let la = CGFloat(min(max(lightAlpha, 0.0), 1.0))
        let da = CGFloat(min(max(darkAlpha, 0.0), 1.0))
        #if canImport(UIKit)
            return Color(
                uiColor: UIColor { traits in
                    let isDark = traits.userInterfaceStyle == .dark
                    let t = isDark ? dt : lt
                    let alphaScale = isDark ? da : la
                    let c1 = UIColor(from).resolvedColor(with: traits)
                    let c2 = UIColor(to).resolvedColor(with: traits)
                    var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
                    var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
                    c1.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
                    c2.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
                    return UIColor(
                        red: r1 + (r2 - r1) * t,
                        green: g1 + (g2 - g1) * t,
                        blue: b1 + (b2 - b1) * t,
                        alpha: (a1 + (a2 - a1) * t) * alphaScale
                    )
                }
            )
        #else
            return lt < 0.5 ? from.opacity(lightAlpha) : to.opacity(lightAlpha)
        #endif
    }

    /// Muted background for elapsed / finished portions.
    /// Light mode uses `0.78` toward `surfaceHighest` (matching Android); dark mode softens desaturation
    /// to `0.58` so elapsed course blocks retain a whisper of their botanical hue instead of washing to charcoal.
    public static func mutedBackground(activeBg: Color, theme: GokeTheme) -> Color {
        lerp(activeBg, theme.surfaceHighest, lightFraction: 0.78, darkFraction: 0.58)
    }

    /// Finished block background: light mode uses `0.72` opacity over `mutedBackground`; dark mode preserves
    /// botanical tint (`0.58` desaturation, `0.84` opacity) so finished classes remain calmly distinguishable.
    public static func finishedBackground(activeBg: Color, theme: GokeTheme) -> Color {
        lerp(
            activeBg,
            theme.surfaceHighest,
            lightFraction: 0.78,
            darkFraction: 0.58,
            lightAlpha: 0.72,
            darkAlpha: 0.84
        )
    }

    /// Foreground ink for a course/block (`lerp(activeFg, muted, 0.76)` in light, `0.64` in dark when `.finished`, else `activeFg`).
    public static func foreground(activeFg: Color, phase: TimePhase, theme: GokeTheme) -> Color {
        if phase.isFinished {
            return lerp(activeFg, theme.muted, lightFraction: 0.76, darkFraction: 0.64)
        }
        return activeFg
    }
}

/// Progressive desaturation background view matching Android `Modifier.courseProgressBackground`.
/// - `.upcoming`: full botanical `activeBg`.
/// - `.finished`: `CourseProgressStyle.finishedBackground(activeBg:theme:)`.
/// - `.ongoing`:
///   - `.vertical`: crisp split at `splitY` (`mutedBg` above, `activeBg` below) aligning pixel-exact with now-bar.
///   - `.horizontal`: `mutedBg` on `[0, splitX]` with a subtle `8pt` horizontal feather into `activeBg`.
public struct CourseProgressBackground: View {
    private let activeBg: Color
    private let phase: TimePhase
    private let axis: CourseProgressAxis

    @Environment(\.gokeTheme) private var theme

    public init(
        activeBg: Color,
        phase: TimePhase,
        axis: CourseProgressAxis
    ) {
        self.activeBg = activeBg
        self.phase = phase
        self.axis = axis
    }

    public var body: some View {
        let mutedBg = CourseProgressStyle.mutedBackground(activeBg: activeBg, theme: theme)
        switch phase {
        case .upcoming:
            activeBg
        case .finished:
            CourseProgressStyle.finishedBackground(activeBg: activeBg, theme: theme)
        case .ongoing(let rawProgress):
            let p = min(max(rawProgress, 0.0), 1.0)
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(activeBg))
                switch axis {
                case .vertical:
                    let splitY = size.height * p
                    if splitY > 0 {
                        context.fill(
                            Path(CGRect(x: 0, y: 0, width: size.width, height: splitY)),
                            with: .color(mutedBg)
                        )
                    }
                case .horizontal:
                    let splitX = size.width * p
                    if splitX > 0 {
                        context.fill(
                            Path(CGRect(x: 0, y: 0, width: splitX, height: size.height)),
                            with: .color(mutedBg)
                        )
                        let blendW = min(8.0, max(0.0, size.width - splitX))
                        if blendW > 0.5 {
                            let gradRect = CGRect(x: splitX, y: 0, width: blendW, height: size.height)
                            context.fill(
                                Path(gradRect),
                                with: .linearGradient(
                                    Gradient(colors: [mutedBg, mutedBg.opacity(0.0)]),
                                    startPoint: CGPoint(x: splitX, y: 0),
                                    endPoint: CGPoint(x: splitX + blendW, y: 0)
                                )
                            )
                        }
                    }
                }
            }
        }
    }
}
