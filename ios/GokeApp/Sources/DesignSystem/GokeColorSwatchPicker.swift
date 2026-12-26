import GokeShared
import SwiftUI

/// Shared botanical color swatch picker supporting required (`Int`) and optional-with-default (`Int?`) selection.
///
/// Uses an adaptive 44pt-minimum grid so every swatch meets the 44x44pt iOS touch-target requirement
/// without horizontal clipping on compact widths or larger Dynamic Type sizes.
struct GokeColorSwatchPicker: View {
    @Binding private var selection: Int?
    private let allowsDefault: Bool
    private let defaultLabel: String
    private let accessibilityPrefix: String

    @Environment(\.gokeTheme) private var theme

    private static let swatchSize: CGFloat = 30
    private static let columns: [GridItem] = [
        GridItem(.adaptive(minimum: 44), spacing: 4)
    ]

    /// Creates a required color swatch picker bound to a non-optional botanical color index.
    init(
        selection: Binding<Int>,
        accessibilityPrefix: String = "配色"
    ) {
        _selection = Binding(
            get: { selection.wrappedValue },
            set: { newValue in
                if let newValue {
                    selection.wrappedValue = newValue
                }
            }
        )
        self.allowsDefault = false
        self.defaultLabel = "默认标识色"
        self.accessibilityPrefix = accessibilityPrefix
    }

    /// Creates an optional color swatch picker with a leading default swatch representing `nil`.
    init(
        selection: Binding<Int?>,
        defaultLabel: String = "默认标识色",
        accessibilityPrefix: String = "标识色"
    ) {
        _selection = selection
        self.allowsDefault = true
        self.defaultLabel = defaultLabel
        self.accessibilityPrefix = accessibilityPrefix
    }

    var body: some View {
        LazyVGrid(columns: Self.columns, spacing: 6) {
            if allowsDefault {
                defaultSwatchButton
            }

            ForEach(theme.courseColors, id: \.index) { pair in
                colorSwatchButton(for: pair)
            }
        }
    }

    private var defaultSwatchButton: some View {
        let isSelected = selection == nil
        return Button {
            selection = nil
        } label: {
            ZStack {
                Circle()
                    .fill(theme.surfaceHigh)
                    .frame(width: Self.swatchSize, height: Self.swatchSize)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isSelected ? theme.ink : theme.outline,
                                lineWidth: isSelected ? 2.5 : 1.5
                            )
                    )
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(GokeTypography.caption.weight(.bold))
                        .foregroundStyle(theme.ink)
                }
            }
            .gokeMinTapTarget(44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(defaultLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func colorSwatchButton(for pair: CourseColorPair) -> some View {
        let isSelected = selection == pair.index
        let labelText = accessibilityPrefix.isEmpty ? pair.displayName : "\(accessibilityPrefix) \(pair.displayName)"
        return Button {
            selection = pair.index
        } label: {
            ZStack {
                Circle()
                    .fill(pair.background)
                    .frame(width: Self.swatchSize, height: Self.swatchSize)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isSelected ? pair.foreground : pair.foreground.opacity(0.35),
                                lineWidth: isSelected ? 2.5 : 1
                            )
                    )
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(GokeTypography.caption.weight(.bold))
                        .foregroundStyle(pair.foreground)
                }
            }
            .gokeMinTapTarget(44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(labelText)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
