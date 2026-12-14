---
name: Goke (工课)
description: 简约原生、一屏一事的跨平台校园课表 · 日历 · 待办 · 校园服务效率工具（Android 莫奈动态取色 · iOS 纯原生语义色）
colors:
  # Dynamic Theme Policy:
  # - Fixed Brand Mint (#2E776C / #7CCDBA) is retired as cross-platform brand identity.
  # - Android (API 31+): Material You / Monet dynamic color extracted from system wallpaper by default
  #   (ThemeSource.DYNAMIC + ThemePaletteStyle.TONAL_SPOT + CourseColorMode.MONET_TONAL + values-v31 widgets).
  # - iOS: Pure native SwiftUI semantic surfaces (UIKit systemGroupedBackground / secondarySystemGroupedBackground)
  #   + native adaptive system accent tint (no custom brand canvas or fixed Mint tint).
  #
  # Reference Neutral / Native System Tokens (for static preview & cross-platform baseline):
  primary: "#007AFF"
  on-primary: "#FFFFFF"
  primary-container: "#D8E8FF"
  on-primary-container: "#003063"
  background: "#F2F2F7"
  on-background: "#1C1C1E"
  surface: "#FFFFFF"
  surface-container-lowest: "#FFFFFF"
  surface-container-low: "#F8F8FA"
  surface-container: "#F2F2F7"
  surface-container-high: "#E5E5EA"
  surface-container-highest: "#D1D1D6"
  on-surface: "#1C1C1E"
  on-surface-variant: "#636366"
  outline: "#8E8E93"
  outline-variant: "#E5E5EA"
  # Dark Mode Reference (iOS Native / Android Monet Dark baseline; Android AMOLED compresses background/surface to #000000)
  dark-primary: "#0A84FF"
  dark-on-primary: "#001D3D"
  dark-primary-container: "#00497D"
  dark-on-primary-container: "#D1E4FF"
  dark-background: "#000000"
  dark-surface: "#1C1C1E"
  dark-surface-container-lowest: "#000000"
  dark-surface-container-low: "#1C1C1E"
  dark-surface-container: "#242426"
  dark-surface-container-high: "#2C2C2E"
  dark-surface-container-highest: "#3A3A3C"
  dark-on-surface: "#F2F2F7"
  dark-on-surface-variant: "#AEAEB2"
  dark-outline: "#636366"
  dark-outline-variant: "#38383A"
  # Semantic & Sticky (Android MintColors / iOS uses UIKit system colors: .systemGreen/Orange/Red/Blue/Yellow)
  success: "#46A171"
  modified: "#D5A03B"
  on-modified: "#9A6B12"
  dark-on-modified: "#F1CF8A"
  error: "#B23E50"
  error-container: "#FCE9E7"
  dark-error: "#FF8F84"
  dark-error-container: "#4A2A27"
  dark-removed: "#E56458"
  priority-low: "#5E6F69"
  priority-medium: "#B07F1E"
  priority-high: "#B23E50"
  dark-priority-low: "#93A39E"
  dark-priority-medium: "#E0B45C"
  dark-priority-high: "#FF8F84"
  sticky-bg: "#FFF0A8"
  sticky-border: "#E6C64C"
  sticky-fg: "#4A3404"
  dark-sticky-bg: "#F6CF65"
  dark-sticky-border: "#D9A734"
  dark-sticky-fg: "#3B2804"
  # 8 Botanical Course Pairs (iOS CourseColorPair.botanical, Web, and Android PLANT_CLASSIC / THEME_HARMONIZED;
  # Android defaults to CourseColorMode.MONET_TONAL derived from wallpaper Monet containers)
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

> **设计北极星：「简约原生 · 一屏一事 · 跟随系统动态色」**
> 以克制的留白和清晰的信息层级承接日常课表、日程、待办与校园服务。**不再使用固定「薄荷品牌色」作为全局主识别**：Android 全面采用 **Material You 莫奈动态取色**（应用壳层、课表块、小组件默认全部跟随壁纸色系），iOS 坚持 **纯原生 SwiftUI 语义表面与系统强调色**；全端共享信息架构与交互纪律，壳层与控件彻底尊重各平台原生习惯。

---

## 1. 跨平台共享原则

| 维度 | 统一规则 |
|---|---|
| **视觉克制** | 内容优先于装饰。禁止多余描边、行间分隔线、卡中卡与无意义投影；动态主题主色（Android 莫奈 `primary` / iOS 系统强调色）单屏着色面积不超过 `10%`。 |
| **层级区分** | Android 以 MD3 Expressive 分段色调列表卡（`ExpressiveGroup`：`surfaceContainerLow` + `2dp` 间距，无分隔线与阴影）组织设置与待办项，iOS 沿用原生 `List`/`Form` 分组；仅固定占用时间的课程与日程使用柔和色块（Android 默认莫奈同色系 `MONET_TONAL`，iOS / Web 使用 8 组植物课表色），一眼区分「时间块」与「可勾选项」。 |
| **一屏一事** | 5 个常驻核心入口（**今日 / 课表 / 日历 / 待办 / 我的**，默认落于 **课表**）职责单一，不跨页重复堆叠「下一件事」大卡。 |
| **信息密度** | 同一统计单屏只报一次数；自明控件下零教程长句；属性用中点连接或左右对齐，不堆砌「标签：值」；多机房超 2 处自动折叠（如 `实4-401 等 8 处`）。 |
| **选择与连续维度** | 全面移除椭圆胶囊堆砌与 20 按钮周次矩阵，按交互语义选用最自然、自由度最高的原语：① **按住滑选浮层（`HoldDragMenu` / `HoldDragValueTrigger`）**——工具栏高频档位（如优先级）按下即就地浮出无边框菜单，手指不离屏滑至目标项触发轻刻度触觉、抬手即选，兼顾轻点展开；② **极简无框横排筛选条（`InlineTabStrip` / `InlineTabItem`）**——横向筛选/分类仅以主色字重与 2dp 细底线区分，无胶囊底块；③ **无框扁平勾选行（`FlatOptionRow` / `FlatOptionGroup`）**——底栏展开与表单列表仅选中项右侧给细勾；④ **连续空间时间轴（`WeekScrubberBar` / `WeekRangeTrack`）**——周次单选走横向滚动条，多选走点/线可调端点时间轴（默认「本周 → 学期末」，可展开至第 1 周，下方平实回显）；选项预设贴合真实场景（如排班走「仅本周 / 到月底 / 自定义」）。 |
| **时间窗与完成态** | 课表主网格仅渲染 `≤ 3h` 专注块，超长柔性窗（如取件时段）收折为列顶胶囊；已完成待办/已取包裹退灰并加删除线，已下课课程淡化背景。 |
| **触觉与动效** | **点击不振动**：触觉仅用于长按、拖动吸附（跨越菜单行或整周刻度）、滑动提交与危险确认；空间位移（`Spatial`）与色彩透明度（`Effects`，临界阻尼无过冲）分离驱动，连续动画只在 draw/layer 阶段读取以零掉帧；全端响应系统「减少动画 / 降低透明度」降级。 |
| **空状态与反馈** | 空状态仅保留「图标 + ≤ 8 字短标题 + 至多 2 个动作」；数据变更统一经撤销链提交并提供 Toast 撤销，外部同步不得污染本地撤销链。 |

---

## 2. 平台原生简约规范

各端共享信息架构、语义状态与交互纪律，色彩彻底原生化——**无全局固定薄荷色**，Android 以莫奈动态取色为核心，iOS 以 UIKit 系统语义表面与原生强调色为核心：

### 2.1 Android（Jetpack Compose + Material 3 Expressive + Monet）

- **莫奈动态取色引擎（`Theme.kt` & `Settings.kt`）**：
  - **默认配置**：`themeSource = ThemeSource.DYNAMIC`、`paletteStyle = ThemePaletteStyle.TONAL_SPOT`、`contrastLevel = ThemeContrast.DEFAULT`、`courseColorMode = CourseColorMode.MONET_TONAL`、`themeScopeShell = true`、`themeScopeCampus = true`、`themeScopeWidgets = true`、`amoledBlack = false`。
  - **色板解析链（`resolveColorScheme`）**：
    1. **`ThemeSource.DYNAMIC`（Android 12+ / API 31+ 默认）**：当 `TONAL_SPOT + DEFAULT` 时直接调用系统 `dynamicLightColorScheme(ctx)` / `dynamicDarkColorScheme(ctx)`，零偏差还原壁纸莫奈色阶（含完整 5 级 `surfaceContainerLowest..Highest`，`MintTheme.card = surfaceContainerLow`）；当用户切换其他色板风格或对比度时，读取 `android.R.color.system_accent1_500` 作为种子，经 `material-kolor`（`ColorSpec.SpecVersion.SPEC_2021`）重算色阶。
    2. **`ThemeSource.CUSTOM`（自定义种子色）**：以用户所选 `seedColor` 经 `material-kolor` 生成完整 MD3 色板。
    3. **`ThemeSource.PRESET`（6 套可选植物种子）**：`MINT`（`#2E776C`）、`PEACH`（`#E8836B`）、`LAVENDER`（`#7A6CC4`）、`SKY`（`#4A90D9`）、`ROSE`（`#D65C7A`）、`LEMON`（`#C9A227`）。
    4. **旧系统回退（Android 8–11 / API 26–30）**：不支持系统动态取色时，自动回退至 `PRESET`（默认手调静态浅/深回退色板 `brandLight()` / `brandDark()`），不作为现代设备的品牌色约束。
  - **5 项莫奈精细能力**：
    1. **6 套色板风格（`ThemePaletteStyle`）**：`TONAL_SPOT`（默认）、`EXPRESSIVE`、`VIBRANT`、`NEUTRAL`、`MONOCHROME`、`FIDELITY`。
    2. **对比度（`ThemeContrast`）**：UI 暴露 `DEFAULT` / `MEDIUM` / `HIGH`（枚举另含 `REDUCED`）。
    3. **AMOLED 纯黑（`amoledBlack`）**：深色模式下 `applyAmoled()` 将 `background`/`surface`/`surfaceContainerLowest` 压至 `#000000`，`surfaceContainerLow..Highest` 按 20% 混入莫奈容器色（基准 `#121212`..`#292929`）。
    4. **3 种课表配色模式（`CourseColorMode`）**：
       - `MONET_TONAL`（**默认**）：8 组课程块完全由当前莫奈 `primaryContainer` / `secondaryContainer` / `tertiaryContainer` / `surfaceContainerHighest` 及其 `on*` 前景色派生，与壁纸浑然一体。
       - `THEME_HARMONIZED`：在 8 组植物基准色上向 `primaryContainer`/`primary` 混合 `15%`。
       - `PLANT_CLASSIC`：保留 8 组独立植物原色，适合需要强色相区分课程的场景。
    5. **作用域（`ThemeScope` / `LocalThemeScope`）**：按 `shell`、`campus`、`courseColorMode`、`widgets` 细粒度开关，默认全开。
- **布局、骨架与 Expressive 分组**：
  - 单栏最大宽 `680dp`、4dp 基准网格；二级页统一用 `MintScreen`（`64dp` 顶栏，右侧至多 2 个 `48dp` 热区图标），底部抽屉统一用 `MintBottomSheet`。
  - 底栏为 `FloatingNavBar`（`68dp` 高、`maxWidth = 460dp`、`12dp` 外边距，`NavClearance = 92dp`，一级长列表底留白 `NavListInset = 176dp`；底色浅 `surfaceContainer` / 深 `surfaceContainerHigh`，滑块浅 `surfaceContainerHighest` / 深 `lerp(bar, onSurface, 0.16f)`）。
  - 列表与设置项采用 `ExpressiveGroup` + `ExpressiveGroupItem`（`surfaceContainerLow` 填充、`2dp` 组内间距、`expressiveItemShape(index, count)`：单项 `24dp`、首项 `24/24/4/4dp`、中项 `4dp`、末项 `4/4/24/24dp`，零分隔线、零阴影）。
- **轻盈深度与动效**：仅 `FloatingNavBar` 与 `MintFab` 带 `3dp` 轻阴影，其余卡片（`MintCard`、`ExpressiveHeroCard`）、抽屉与输入框一律零阴影，靠 Tonal Surface 分层；仅固定栏交界处允许 `0.5dp` `outlineVariant` 细线。`GokeTheme` 采用 `MotionScheme.standard()`，区分空间与视觉弹簧：`MintTheme.spec()` / `press()` 用于布局展开、滑块跟随与箭头旋转，`effects()` / `fastEffects()` 用于严格无过冲的色彩/透明度过渡，`expressivePop()` / `tuckExit()` 用于浮层/浮标/勾选的轻弹入场与利落收起；所有令牌在 `LocalReduceMotion` 开启时退化为 `snap()`。连续跟手位移一律在 `Canvas` / `drawBehind` / `graphicsLayer` 阶段读取；底栏多面板切换统一用外层 `AnimatedVisibility` + 内层 `AnimatedContent(SizeTransform)` 原地形变，避免输入法上方双高度跳动。
- **无水波纹与按压反馈**：全局 `LocalIndication` 替换为 `FocusRingIndication`（仅键盘/无障碍 `2dp` 焦点环，取自当前莫奈 `scheme.primary`）。所有可点元素必须走 `mintClickable` / `mintPressable`（`mintPressScale` 在 draw 阶段缩放：大行 `0.98x`、紧凑控件 `0.96x`，阻尼 `1f` / 刚度 `1400f`，空闲零协程）。
- **核心原语（`ui/components/`）**：
  - `Kit.kt`：`MintScreen`、`MintCard`、`ExpressiveGroup`、`ExpressiveGroupItem`、`expressiveItemShape`、`ExpressiveHeroCard`（`28dp` 圆角色调主卡，默认 `primaryContainer` 并提供 `LocalOnPrimaryContainer`）、`TonalIconBadge`（`36dp` 槽 / `12dp` 圆角 / `18dp` 图标）、`LocalInExpressiveGroup`、`SectionLabel`、`Tag`、`MintCheck`（`4dp` 微圆角方框区分于全圆状态胶囊）、`SwitchRow`、`NavRow`、`FloatingNavBar`、`MintFab`、`EmptyState`、`ConflictCard`、`ComingSoonScreen`。
  - `FormKit.kt`：`MintBottomSheet`、`MintDialog`、`TonalField`（`12dp` 无描边微底托，用于结构化表单）、`FieldText`（透明无框，用于正文编辑首行）、`SegmentedPill`、`ValueRow`、`FormSection`（已彻底移除 `ChipPill`/`ChipChoice`）。
  - `SelectionKit.kt`：`HoldDragMenu` / `HoldDragValueTrigger`（常驻非聚焦浮层 + 锚点展开/收起 + 液态滑动高亮胶囊与远端橡皮筋阻尼，110ms 按住/纵向手势状态机兼顾横向滚动与轻点展开，越行轻刻度触觉）、`InlineTabStrip` / `InlineTabItem`（无底块主色字重 + `drawBehind` 连续滑动 2dp 细底线 + 选中项自动居中滚动）、`FlatOptionGroup`（无框扁平排版选项组）。
  - `WeekTrack.kt`：`WeekRangeTrack`（多周点/线可调端点时间轴，展开/收起第 1 周时端点与刻度平滑滑移，拖拽端点带磁吸刻度、光环与浮标回显，垂直热区 `≥ 48dp`）、`WeekScrubberBar`（单周磁吸横向滚动条、边缘橡皮筋回弹、跟手浮出周次胶囊与本周回跳）、`FlatOptionRow`（48dp 无框扁平排版勾选行，选中微淡底晕 + 零排版抖动弹出细勾）。
  - `Rows.kt`：`TaskRow`（经 `LocalInExpressiveGroup` 自适应内边距，承载于 `ExpressiveGroupItem` 或色调 `Surface` 内，与左侧 `≥ 48dp` 弹性时间槽同轴对齐）、`AgendaRow`、`ParcelCodeHeadline`（行内不撑高至 48dp，热区交由行尾 `ParcelCodeCopyButton`）。
- **排版与图标**：系统默认无衬线，`MintTypography` 全字阶 `letterSpacing = 0sp`；图标使用 `material-icons-core` + `GokeIcons.kt`（Rounded 变体，方向性图标须用 `AutoMirrored`，尺寸 `24 / 20 / 16dp`）。

### 2.2 iOS（Native SwiftUI + Apple HIG）

- **原生语义色彩与动态强调色（`GokeTheme.native`）**：
  - 不搬运 Android 莫奈色盘或宣纸画布，亦**不再硬编码固定薄荷色作为全局品牌色**；外观设置仅暴露深浅模式（`SYSTEM / LIGHT / DARK`）。
  - 背景、容器与文字完全使用 UIKit 动态语义色（`systemGroupedBackground` / `secondarySystemGroupedBackground` / `tertiarySystemGroupedBackground` / `secondarySystemFill` / `label` / `secondaryLabel` / `separator`），原生适配浅色、深色与「增强对比度」。
  - 全局交互强调色遵循 iOS 原生动态强调色策略（系统 `.tintColor` / `.systemBlue` 或用户自选系统强调色，无固定薄荷品牌绑定）；语义状态直接使用 UIKit 系统色（`.systemGreen/Orange/Red/Blue/Purple`），便签采用系统黄（`.systemYellow` 透明分层）。
  - 课表与固定时间块沿用 8 组 `CourseColorPair.botanical`（含高饱和左竖条 `barColor`、深底常亮色 `darkBarColor`/`darkForeground` 及 `CourseProgressBackground` 纵/横向进度擦除）。
- **原生壳层（`NativeKit.swift`）**：
  - 根壳使用原生 5-Tab `TabView`（`RootTabView`）+ 每 Tab 独立 `NavigationStack`；不使用 Material FAB，统一由 `.gokeAddToolbarItem`（顶栏 `+`）承接新建。
  - 脚手架统一用 `.gokeRootScreen`、`.gokeDetailScreen`、`.gokeSheet`、`.gokeEditorToolbar`（取消/保存 + `interactiveDismissDisabled` 未保存放弃确认），辅以 `.gokeHidesTabBar()`、`.gokeKeyboardDoneToolbar()`、`.gokeMinTapTarget(44)`。
  - 列表与设置页直接使用原生 `List` / `Form` / `Section` / `NavigationLink` / `.borderedProminent`。
- **克制自定义与材质**：
  - `MintPressableButtonStyle`（`.mintRow` `0.98x` / `.mintCompact` `0.96x`，无点击振动）**仅限**非 `List` 的自绘网格画布（课表块、日历日格）。
  - `GlassSurface.swift`（含 `GokeGlassContainer` 与 `GokeGlassStyle`：`.regular` / `.clear` / `.interactive`）按系统逐级降级：iOS 26 `glassEffect` / `GlassEffectContainer` → iOS 17–25 `.ultraThinMaterial` → 低性能或「降低透明度」下纯色底（`theme.surfaceHigh`）。
  - `GokeTypography` 全面跟随 Dynamic Type；`GokeRadius` 采用原生曲率（`xs 4 / control 8 / grouped 10 / sm·card 12 / md 16 / lg 24 / xl 28 / pill 999`）；`GokeHaptics` 仅手势触发。

### 2.3 桌面与锁屏小组件（Widgets）

| 平台 | 清单 | 视觉与动态取色约束 |
|---|---|---|
| **Android（6 款 + 实时通知）** | `Today`、`Schedule`、`Todo`、`Parcel`、`Next`、`HotWater`（`AppWidgetProvider` + RemoteViews）+ Live Updates 上课实时通知 | 外圆角 `24dp`；**Android 12+ 默认全量莫奈取色**，通过 `values-v31/colors.xml`（浅：`system_neutral1_50/10`、`system_accent1_600/100`）与 `values-night-v31/colors.xml`（深：`system_neutral1_900/800`、`system_accent1_200/700`）绑定壁纸色系，8 组小组件课表色同步取自 `system_accent1..3` 对应 Tone；仅 Android 8–11 回退至 `values{,-night}/colors.xml` 静态色板。 |
| **iOS（5 款 + 2 扩展）** | `TodayOverview`、`NextClass`、`WeeklyTimetable`、`TodoChecklist`、`HotWater` + `QuickAddControlWidget`（iOS 18+）+ `GokeClassLiveActivity`（灵动岛） | 共享 `GokeShared` 的 `GokeTheme.native`（系统语义表面与强调色）与 `CourseColorPair.botanical`；全面支持 iOS 18+ `widgetRenderingMode` 桌面着色（`.widgetAccentable()`）；灵动岛强制深色表面并选用 `darkBarColor` / `darkForeground`。 |

### 2.4 Web（官网 `landing/` 与 Android 局域网 `LanWeb`）

- **官网（`landing/`）**：零构建静态页，零 CDN、零外链字体与图片。浏览器无系统壁纸莫奈 API，`landing/styles.css` + `landing/app.js` 使用静态深浅双套 MD3 Expressive Token（`prefers-color-scheme` + 手动 `data-theme="light"|"dark"`）、8 组植物课表色（`--course-*-bg/fg`）、Expressive 圆角体系（`--radius-xs: 4px` .. `--radius-xl: 28px`, `--radius-pill: 999px`）与分段列表行（`.dl-row`，`gap: 2px`，`24px`/`4px` 外内圆角）。
- **Android 局域网工作台（`LanWebScreen.kt`、`LanWebServer.kt`、`app/src/main/assets/lanweb/app/`，默认端口 `17531`）**：
  - App 侧 `LanWebScreen.kt` 基于 `MintScreen` + `ExpressiveHeroCard` + `ExpressiveGroup` 随莫奈主题动态着色；桌面浏览器端位于 `app/src/main/assets/lanweb/app/`（`index.html`、`styles.css`、`app.js`），使用静态深浅双色（`data-theme` + `prefers-color-scheme`）、语义/优先级 Token 及 8 组植物课表色（`--c0..c7-{bg,fg,bar}`），零 CDN。
  - 响应头严格执行 `CSP_POLICY`（`default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; object-src 'none'; base-uri 'self'; frame-ancestors 'none'`），禁止内联样式、内联脚本与字符串拼 HTML。

---

## 3. Token 真源与跨端同步映射

修改主题机制、语义色或植物基准课表色时，按以下真源清单同步受影响端：

| Token 域 | Android（Compose） | Android（小组件 XML） | iOS（SwiftUI / WidgetKit） | Web（Landing & LanWeb） |
|---|---|---|---|---|
| **主色与表面（动态优先）** | `Theme.kt`（`resolveColorScheme`：`ThemeSource.DYNAMIC` + `material-kolor`；`< API 31` 回退 `brandLight`/`brandDark`） | `values-v31/colors.xml` & `values-night-v31/colors.xml`（`@android:color/system_*`；`< API 31` 回退 `values{,-night}/colors.xml`） | `GokeTheme.swift`（`GokeTheme.native`：UIKit 动态语义表面 + 原生系统强调色） | `landing/styles.css` & `assets/lanweb/app/styles.css`（静态深浅回退） |
| **课表配色** | `Theme.kt`（默认 `MONET_TONAL` 派生；可选 `THEME_HARMONIZED` / `PLANT_CLASSIC`） | `values{,-night}-v31/colors.xml`（`system_accent1..3_*`；`< API 31` 回退 8 组植物色） | `GokeTheme.swift`（`CourseColorPair.botanical`） | `landing/styles.css`（`--course-*-{bg,fg}`）& `assets/lanweb/app/styles.css`（`--c0..c7-{bg,fg,bar}`） |
| **语义状态与优先级** | `Theme.kt`（`MintColors`） | `values{,-night}/colors.xml` | UIKit 系统语义色（`GokeTheme.swift`） | `assets/lanweb/app/styles.css`（`--success/modified/error/priority-*`） |
| **风格 / 对比度 / AMOLED** | `Theme.kt` & `Settings.kt`（`ThemePaletteStyle`/`ThemeContrast`/`amoledBlack`/`ThemeScope`） | 随系统深浅与壁纸自动切换 | 随 iOS 深浅与辅助功能（增强对比度 / 降低透明度）自动切换 | `prefers-color-scheme` + `data-theme` |

### 8 组植物课表色基准（iOS / Web 主用，Android `PLANT_CLASSIC` & `< API 31` 回退）

| # | 名称 | 浅色底 / 字 | 深色底 / 字 | 进度条色（iOS & LanWeb 浅 / 深） |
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

- **禁硬编码颜色与文案**：Android 业务代码禁止 `Color(0xFF...)`（仅限 `Theme.kt`）与硬编码中文（须入 `values/strings.xml`），所有业务表面与强调色必须读取 `MaterialTheme.colorScheme` 以确保莫奈动态取色一致；iOS 业务代码禁止 `Color(hex:)`（仅限 `GokeTheme.swift` 与品牌图标），不引入固定薄荷色或自定义宣纸底。
- **禁裸 `.clickable` 与点击振动**：Android 业务代码禁止裸 `.clickable`（须用 `mintClickable` / `mintPressable`）；全端禁止在普通点击中触发振动。
- **禁固定写死文本宽度**：Android Compose 中 `Column`/`Row`/`Text` 禁止 `.width(N.dp)` 或 `.requiredWidth(N.dp)`（`N ≥ 16`），小组件 XML 含 `<TextView>` 的槽位禁止固定 `layout_width="Ndp"`，须用 `widthIn(min = ...)` / `wrap_content + minWidth`；受限单行 `Text(maxLines = 1)` 必须声明 `overflow`。
- **禁视觉堆砌**：允许 Android 使用 MD3 Expressive 分段色调列表卡（`ExpressiveGroup`：`surfaceContainerLow` + `2dp` 间距），但严禁卡中卡（嵌套卡片）、任意描边套盒、行间分隔线、描边/底边线输入框、散浮在画布上的粗大椭圆胶囊堆砌、多周 20 按钮网格矩阵、同屏重复报数、课表 `> 3h` 通天色柱与底层规则语法直出首屏。
- **禁跨端错位**：禁止在 iOS 强行复刻 Material FAB / 莫奈色盘 / 宣纸底，或在 Android 绕开 `MintScreen` / `MintBottomSheet` 另起炉灶。

### 改动验收命令

```bash
python3 scripts/check_ui_rules.py            # Compose & 小组件 XML 硬规则校验
python3 scripts/check_strings.py --unused    # Android 字符串资源完整性校验
./gradlew spotlessCheck :app:testDebugUnitTest  # 格式检查 + 截图输出至 app/build/shots/
cd ios/GokeCore && swift test                # iOS 核心与主题模型回归
```

视觉改动须同时核对：无障碍触控热区 `≥ 48dp`（Android）/ `≥ 44pt`（iOS）、正文对比度 `≥ 4.5:1`、图标具备 `contentDescription` / `accessibilityLabel`，并在 `app/build/shots/` 检视深浅双模式与莫奈动态取色截图。
