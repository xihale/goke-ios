---
name: Goke (工课)
description: 简约原生、一屏一事的跨平台校园课表 · 日历 · 待办 · 校园服务效率工具
colors:
  # Brand Mint — Light (Android Theme.kt / iOS AccentColor / Web)
  primary: "#2E776C"
  on-primary: "#FFFFFF"
  primary-container: "#CDEBE3"
  on-primary-container: "#1B473F"
  secondary: "#B4694B"
  secondary-container: "#FBE3D6"
  on-secondary-container: "#7A4630"
  tertiary: "#6C63B5"
  tertiary-container: "#E4E0F6"
  on-tertiary-container: "#3D3873"
  background: "#F2F7F5"
  on-background: "#24312D"
  surface: "#FFFFFF"
  surface-container-high: "#F7FAF9"
  surface-container-highest: "#E9F1EE"
  on-surface: "#24312D"
  on-surface-variant: "#5E6F69"
  outline: "#6E7F7A"
  outline-variant: "#E4ECE9"
  # Brand Mint — Dark
  dark-primary: "#7CCDBA"
  dark-on-primary: "#0B2A24"
  dark-primary-container: "#24413B"
  dark-on-primary-container: "#BFEDE2"
  dark-background: "#141A19"
  dark-surface: "#1E2624"
  dark-surface-container-high: "#26302D"
  dark-surface-container-highest: "#2A3431"
  dark-on-surface: "#E6EEEB"
  dark-on-surface-variant: "#93A39E"
  dark-outline: "#6C7C77"
  # Semantic (Android MintColors / iOS falls back to UIKit system colors)
  success: "#46A171"
  modified: "#D5A03B"
  error: "#B23E50"
  error-container: "#FCE9E7"
  dark-error: "#FF8F84"
  dark-error-container: "#4A2A27"
  priority-low: "#5E6F69"
  priority-medium: "#B07F1E"
  priority-high: "#B23E50"
  # 8 Botanical Course Pairs (Light bg/fg & Dark bg/fg — identical across Android & iOS)
  course-sky: { bg: "#D9E8EF", fg: "#3B6173", dark-bg: "#2B4350", dark-fg: "#BFE0F0" }
  course-mint: { bg: "#BFDCD5", fg: "#2C5B53", dark-bg: "#24463F", dark-fg: "#B2E3D8" }
  course-iris: { bg: "#DAD8EE", fg: "#4F4D7C", dark-bg: "#38355A", dark-fg: "#D3D0F5" }
  course-wheat: { bg: "#F3EBCF", fg: "#75662F", dark-bg: "#4A4224", dark-fg: "#F0E5B6" }
  course-peach: { bg: "#F7DFD2", fg: "#85503A", dark-bg: "#503629", dark-fg: "#F5D2BF" }
  course-sage: { bg: "#DFE8DA", fg: "#4B5F49", dark-bg: "#33442F", dark-fg: "#CFE5C8" }
  course-rose: { bg: "#F4D9E0", fg: "#83465A", dark-bg: "#56323E", dark-fg: "#F4CBD7" }
  course-mist: { bg: "#D2D8EA", fg: "#454F7A", dark-bg: "#303A5E", dark-fg: "#C9D3F5" }
typography:
  headline-medium: { size: "26px", weight: 600, lineHeight: 1.23, letterSpacing: "0em" }
  title-large:     { size: "22px", weight: 600, lineHeight: 1.27, letterSpacing: "0em" }
  title-medium:    { size: "16px", weight: 500, lineHeight: 1.50, letterSpacing: "0em" }
  body-large:      { size: "16px", weight: 400, lineHeight: 1.50, letterSpacing: "0em" }
  body-medium:     { size: "14px", weight: 400, lineHeight: 1.43, letterSpacing: "0em" }
  label-large:     { size: "14px", weight: 500, lineHeight: 1.43, letterSpacing: "0em" }
  label-medium:    { size: "12px", weight: 500, lineHeight: 1.33, letterSpacing: "0em" }
rounded:
  xs: "4px"
  sm: "12px"
  md: "16px"
  lg: "24px"
  xl: "28px"
  pill: "999px"
spacing:
  xs: "4px"
  sm: "8px"
  md: "12px"
  lg: "16px"
  xl: "24px"
---

# Goke（工课）跨平台设计规范

> **设计北极星：「简约原生 · 一屏一事」**
> 以克制的留白和清晰的信息层级承接日常课表、日程、待办与校园服务。全端共享品牌识别与交互纪律，但界面壳层与控件彻底尊重各平台原生习惯，不做跨端硬套。

---

## 1. 跨平台共享原则

| 维度 | 统一规则 |
|---|---|
| **视觉克制** | 内容优先于装饰。禁止多余描边、行间分隔线、卡中卡与无意义投影；薄荷主色单屏着色面积不超过 `10%`。 |
| **层级区分** | 普通待办与设置行靠留白呼吸；仅固定占用时间的课程与日程使用低饱和植物色块，一眼区分「时间块」与「可勾选项」。 |
| **一屏一事** | 5 个常驻核心入口（**今日 / 课表 / 日历 / 待办 / 我的**，默认落于 **课表**）职责单一，不跨页重复堆叠「下一件事」大卡。 |
| **信息密度** | 同一统计单屏只报一次数；自明控件下零教程长句；属性用中点连接或左右对齐，不堆砌「标签：值」；多机房超 2 处自动折叠（如 `实4-401 等 8 处`）。 |
| **时间窗与完成态** | 课表主网格仅渲染 `≤ 3h` 专注块，超长柔性窗（如取件时段）收折为列顶胶囊；已完成待办/已取包裹退灰并加删除线，已下课课程淡化背景。 |
| **触觉与动效** | **点击不振动**：触觉仅用于长按、拖动吸附、滑动提交、滚轮刻度与危险确认；全端响应系统「减少动画 / 降低透明度」降级。 |
| **空状态与反馈** | 空状态仅保留「图标 + ≤ 8 字短标题 + 至多 2 个动作」；数据变更统一经撤销链提交并提供 Toast 撤销，外部同步不得污染本地撤销链。 |

---

## 2. 平台原生简约规范

各端共享薄荷品牌主色（`#2E776C` 浅 / `#7CCDBA` 深）、8 组植物课表色、语义状态与信息架构，其余壳层与组件严格遵循平台原生语言：

### 2.1 Android（Jetpack Compose + Material 3 Expressive）

- **色彩与表面**：默认锁定「薄荷宣纸」手调色板（浅底 `#F2F7F5` / 深底 `#141A19`，纯白/微提亮容器），支持 6 套植物预设（`MINT`、`PEACH`、`LAVENDER`、`SKY`、`ROSE`、`LEMON`）、Android 12+ 动态壁纸取色与自定义种子色（`material-kolor`），解析顺序 `DYNAMIC → CUSTOM → PRESET → MINT`。
- **布局与骨架**：单栏最大宽 `680dp`、4dp 基准网格；二级页统一用 `MintScreen`（`64dp` 顶栏，右侧至多 2 个 `48dp` 热区图标），底部抽屉统一用 `MintBottomSheet`。底栏为 `FloatingNavBar`（`68dp` 高 + `12dp` 外边距，`NavClearance = 92dp`，一级长列表底留白 `NavListInset = 176dp`）。
- **轻盈深度**：仅 `FloatingNavBar` 与 `MintFab` 带 `3dp` 轻阴影，其余卡片（`MintCard`）、抽屉与输入框一律零阴影，靠 Tonal Surface 分层；仅固定栏交界处允许 `0.5dp` `outlineVariant` 细线。
- **无水波纹与按压反馈**：全局 `LocalIndication` 替换为 `FocusRingIndication`（仅键盘/无障碍 `2dp` 焦点环）。所有可点元素必须走 `mintClickable` / `mintPressable`（`mintPressScale` 在 draw 阶段缩放：大行 `0.98x`、紧凑控件 `0.96x`，阻尼 `1f` / 刚度 `1400f`，空闲零协程）。
- **核心原语（`ui/components/`）**：
  - `Kit.kt`：`MintScreen`、`MintCard`、`SectionLabel`、`Tag`、`MintCheck`（`4dp` 微圆角方框区分于全圆状态胶囊）、`SwitchRow`、`NavRow`、`FloatingNavBar`、`MintFab`、`EmptyState`、`ConflictCard`。
  - `FormKit.kt`：`MintBottomSheet`、`MintDialog`、`TonalField`（`12dp` 无描边微底托，用于结构化表单）、`FieldText`（透明无框，用于正文编辑首行）、`SegmentedPill`、`ChipChoice`、`ValueRow`、`FormSection`。
  - `Rows.kt`：`TaskRow`（无框直落纸底，与左侧 `≥ 48dp` 弹性时间槽同轴对齐）、`AgendaRow`、`ParcelCodeHeadline`（行内不撑高至 48dp，热区交由行尾 `ParcelCodeCopyButton`）。
- **排版与图标**：系统默认无衬线，`MintTypography` 全字阶 `letterSpacing = 0sp`；图标使用 `material-icons-core` + `GokeIcons.kt`（Rounded 变体，方向性图标须用 `AutoMirrored`，尺寸 `24 / 20 / 16dp`）。

### 2.2 iOS（Native SwiftUI + Apple HIG）

- **色彩与表面（`GokeTheme.native`）**：不搬运 Android 宣纸底与多套预设；外观页仅暴露深浅模式（`SYSTEM / LIGHT / DARK`）。背景与容器完全使用 UIKit 语义分组色（`systemGroupedBackground` / `secondarySystemGroupedBackground` / `tertiarySystemGroupedBackground`），语义状态用系统色（`.systemGreen/Orange/Red/Blue/Purple`）；薄荷绿（`#2E776C` / `#7CCDBA`）仅作为 `AccentColor` 品牌点缀，并共享 8 组 `CourseColorPair.botanical`（含 `barColor` 与 `CourseProgressBackground` 进度擦除）。
- **原生壳层（`NativeKit.swift`）**：
  - 根壳使用原生 5-Tab `TabView`（`RootTabView`）+ 每 Tab 独立 `NavigationStack`；不使用 Material FAB，统一由 `.gokeAddToolbarItem`（顶栏 `+`）承接新建。
  - 脚手架统一用 `.gokeRootScreen`、`.gokeDetailScreen`、`.gokeSheet`、`.gokeEditorToolbar`（取消/保存 + `interactiveDismissDisabled` 未保存放弃确认）。
  - 列表与设置页直接使用原生 `List` / `Form` / `Section` / `NavigationLink` / `.borderedProminent`。
- **克制自定义与材质**：
  - `MintPressableButtonStyle`（`.mintRow` `0.98x` / `.mintCompact` `0.96x`，无点击振动）**仅限**非 `List` 的自绘网格画布（课表块、日历日格）。
  - `GlassSurface.swift` 按系统逐级降级：iOS 26 `glassEffect` → iOS 17–25 `.ultraThinMaterial` → 低性能或「降低透明度」下纯色底。
  - `GokeTypography` 全面跟随 Dynamic Type；`GokeRadius` 采用原生曲率（`control 8 / grouped 10 / card 12 / lg 24 / pill 999`）；`GokeHaptics` 仅手势触发。

### 2.3 桌面与锁屏小组件（Widgets）

| 平台 | 清单 | 视觉与同步约束 |
|---|---|---|
| **Android（6 款）** | `Today`、`Schedule`、`Todo`、`Parcel`、`Next`、`HotWater`（`AppWidgetProvider` + RemoteViews） | 外圆角 `24dp`；不吃 Compose 主题，配色必须与 `values/colors.xml`、`values-night/colors.xml` 保持薄荷深浅双模式同源。 |
| **iOS（5 款 + 2 扩展）** | `TodayOverview`、`NextClass`、`WeeklyTimetable`、`TodoChecklist`、`HotWater` + `QuickAddControlWidget`（iOS 18+）+ `GokeClassLiveActivity`（灵动岛） | 共享 `GokeShared` 的 `GokeTheme.native` 与 `CourseColorPair.botanical`；支持 `widgetRenderingMode` 着色（`.widgetAccentable()`）；灵动岛强制深色并选用 `darkBarColor` / `darkForeground`。 |

### 2.4 Web（官网 `landing/` 与 Android 局域网 `LanWeb`）

- **官网（`landing/`）**：零构建静态页，`landing/styles.css` 为当前唯一现行 Web Token 真源，沿用薄荷宣纸色板（`--bg: #F2F7F5`、`--primary: #2E776C`、`--ink: #24312D`）；零 CDN、零外链字体与图片。
- **Android 局域网服务（`LanWebServer.kt`，默认端口 `17531`）**：响应头严格执行 CSP（`default-src 'none'; script-src 'self'; style-src 'self'; ...`），禁止内联样式、内联脚本与字符串拼 HTML（当前入口 `LanWebScreen.kt` 为 `ComingSoonScreen`，仓库内无 `lanweb/app/` 前端资产）。

---

## 3. Token 真源与跨端同步映射

修改任何品牌色或课程色时，必须按以下真源清单同步所有受影响端：

| Token 域 | Android（Compose） | Android（小组件 XML） | iOS（SwiftUI / WidgetKit） | Web（Landing） |
|---|---|---|---|---|
| **薄荷品牌主色** | `app/src/main/java/app/goke/ui/theme/Theme.kt`（`brandLight`/`brandDark`） | `app/src/main/res/values/colors.xml` & `values-night/colors.xml` | `ios/GokeShared/Sources/GokeShared/GokeTheme.swift` & `Assets.xcassets/AccentColor.colorset` | `landing/styles.css` |
| **8 组植物课表色** | `Theme.kt`（`MintColors.courseBg/Fg`） | `values{,-night}/colors.xml`（`widget_course0..7_{bg,fg}`） | `GokeTheme.swift`（`CourseColorPair.botanical`） | — |
| **语义状态与优先级** | `Theme.kt`（`MintColors`） | `values{,-night}/colors.xml` | UIKit 系统语义色（`GokeTheme.swift`） | — |
| **6 套预设种子色** | `Theme.kt`（`Preset` + `material-kolor`） | —（固定薄荷） | —（固定 `GokeTheme.native`） | — |

### 8 组植物课表色真源（Android / iOS 严格一致）

| # | 名称 | 浅色底 / 字 | 深色底 / 字 | iOS 进度条色（浅 / 深） |
|---|---|---|---|---|
| 0 | Sky 天青 | `#D9E8EF` / `#3B6173` | `#2B4350` / `#BFE0F0` | `#2D7DA3` / `#7AC7F0` |
| 1 | Mint 薄荷 | `#BFDCD5` / `#2C5B53` | `#24463F` / `#B2E3D8` | `#1E7A6D` / `#4FD1B8` |
| 2 | Iris 鸢尾 | `#DAD8EE` / `#4F4D7C` | `#38355A` / `#D3D0F5` | `#5E56B0` / `#A69DF2` |
| 3 | Wheat 麦穗 | `#F3EBCF` / `#75662F` | `#4A4224` / `#F0E5B6` | `#B08A1E` / `#F2CE63` |
| 4 | Peach 蜜桃 | `#F7DFD2` / `#85503A` | `#503629` / `#F5D2BF` | `#CC623D` / `#F59D7D` |
| 5 | Sage 鼠尾草 | `#DFE8DA` / `#4B5F49` | `#33442F` / `#CFE5C8` | `#488244` / `#8FD487` |
| 6 | Rose 蔷薇 | `#F4D9E0` / `#83465A` | `#56323E` / `#F4CBD7` | `#BF4366` / `#F28CA8` |
| 7 | Mist 雾蓝 | `#D2D8EA` / `#454F7A` | `#303A5E` / `#C9D3F5` | `#4C62B0` / `#93A8F2` |

---

## 4. 禁区（Anti-Patterns）与验收清单

### 禁区

- **禁硬编码颜色与文案**：Android 业务代码禁止 `Color(0xFF...)`（仅限 `Theme.kt`）与硬编码中文（须入 `values/strings.xml`）；iOS 业务代码禁止 `Color(hex:)`（仅限 `GokeTheme.swift` 与品牌图标）。
- **禁裸 `.clickable` 与点击振动**：Android 业务代码禁止裸 `.clickable`（须用 `mintClickable` / `mintPressable`）；全端禁止在普通点击中触发振动。
- **禁固定写死文本宽度**：Android Compose 中 `Column`/`Row`/`Text` 禁止 `.width(N.dp)` 或 `.requiredWidth(N.dp)`（`N ≥ 16`），小组件 XML 含 `<TextView>` 的槽位禁止固定 `layout_width="Ndp"`，须用 `widthIn(min = ...)` / `wrap_content + minWidth`；受限单行 `Text(maxLines = 1)` 必须声明 `overflow`。
- **禁视觉堆砌**：禁止普通列表行套盒、卡中卡、行间分隔线、描边/底边线输入框、同屏重复报数、课表 `> 3h` 通天色柱与底层规则语法直出首屏。
- **禁跨端错位**：禁止在 iOS 强行复刻 Material FAB / 宣纸底，或在 Android 绕开 `MintScreen` / `MintBottomSheet` 另起炉灶。

### 改动验收命令

```bash
python3 scripts/check_ui_rules.py            # Compose & 小组件 XML 硬规则校验
python3 scripts/check_strings.py --unused    # Android 字符串资源完整性校验
./gradlew spotlessCheck :app:testDebugUnitTest  # 格式检查 + 截图输出至 app/build/shots/
cd ios/GokeCore && swift test                # iOS 核心与主题模型回归
```

视觉改动须同时核对：无障碍触控热区 `≥ 48dp`（Android）/ `≥ 44pt`（iOS）、正文对比度 `≥ 4.5:1`、图标具备 `contentDescription` / `accessibilityLabel`，并在 `app/build/shots/` 检视薄荷深浅双模式截图。
