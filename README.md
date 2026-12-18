# Goke（工课）iOS

Goke（工课）iOS 客户端独立仓库（从 [xihale/goke](https://github.com/xihale/goke) 拆分而来，保留完整 iOS 提交历史）。

- **Android 主仓与官网**：[xihale/goke](https://github.com/xihale/goke)（[goke.xeed.ink](https://goke.xeed.ink/)）
- **技术栈**：Swift 6（严格并发）+ 纯原生 SwiftUI（iOS 17+，按 `#available(iOS 18/26)` 门控）+ SQLite WAL（`GokeCore`）+ WidgetKit（5 小组件 + ControlWidget + 灵动岛）
- **私仓适配**：可选将 `xihale/goke-adapters` 检出至本仓根目录 `adapters/`，公仓默认走 `UnavailableCampusAdapters` 降级编译。

## 常用命令

```bash
# 运行纯 Swift 6 单测（Linux / macOS）
(cd ios/GokeCore && swift test)
(cd ios/GokeAdapterLoader && swift test)

# 校验/同步版本（发版 tag 为 ios-v*）
python3 scripts/sync_ios_version.py --check
python3 scripts/sync_ios_version.py --write --tag ios-v0.0.1-beta.8

# Linux 侧载构建（需安装 xtool）
(cd ios && xtool dev)

# macOS 生成 Xcode 工程
(cd ios && xcodegen generate)
```

## 许可协议

见 [LICENSE](LICENSE)。
