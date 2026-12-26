import GokeShared
import SwiftUI
import Testing

@Suite("CourseColorPair Localization")
struct CourseColorPairTests {
    @Test("botanical colors expose localized Chinese display names")
    func botanicalColorsExposeLocalizedChineseDisplayNames() {
        let expected = ["天蓝", "薄荷", "鸢尾", "麦穗", "蜜桃", "鼠尾草", "玫瑰", "雾蓝"]
        #expect(CourseColorPair.botanical.map(\.displayName) == expected)
    }

    @Test("unknown color names fall back to raw name")
    func unknownColorNamesFallBackToRawName() {
        let custom = CourseColorPair(
            index: 99,
            name: "Custom",
            background: .clear,
            foreground: .primary
        )
        #expect(custom.displayName == "Custom")
    }
}
