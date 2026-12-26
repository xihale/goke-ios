# CLAUDE.md — Goke（工课）iOS 工程入口

> 本仓库为 Goke（工课）iOS 独立仓库（原位于 `xihale/goke` 的 `ios/` 子目录）。设计规范见 [DESIGN.md](DESIGN.md)。

## 1. 技术栈与目录结构

- `ios/GokeCore/`：纯 Swift 6 + SQLite WAL 共享领域核心（可在 Linux / macOS 直接 `swift test`）
- `ios/GokeShared/`：主 App 与小组件共享模型与主题（`GokeTheme.native`）
- `ios/GokeAdapterLoader/`：私有校园适配器边界加载器（按 `GOKE_HAS_PRIVATE_ADAPTERS` 条件编译）
- `ios/GokeApp/`：纯原生 SwiftUI App（iOS 17+，按 `#available(iOS 18/26)` 门控）
- `ios/GokeWidgetExtension/`：5 小组件 + ControlWidget + 灵动岛
- `adapters/`（可选，已加入 `.gitignore`）：私有仓库 `xihale/goke-adapters`，CI 与发版通过根目录 `.adapters-ref`（40 位小写十六进制 SHA）锁定提交

## 2. 核心工程红线

1. **原生优先**：坚持原生 SwiftUI（`GokeTheme.native`、`NativeKit`、系统 `TabView`/`List`/`Form`/工具栏 `+`），遵循 [DESIGN.md](DESIGN.md)。
2. **无 ViewModel & 统一 `ChangeSet` 提交链**：经 `@MainActor @Observable`（`.environment`）下传状态，写操作统一走 `ActionDispatcher.commit(_:)` -> `RepositoryActor`。
3. **路由与文案**：统一经 `AppRouter`（`GokeRoute` / `GokeSheet` + 每 Tab 独立 `NavigationPath`）分发；用户可见文案直接内联简体中文。
4. **安全与私仓隔离**：敏感凭据仅存 `KeychainStore`；逆向校园协议实现仅放私仓 `adapters/ios/GokeAdapters/`，公仓通过 `.adapters-ref` 锁定私有适配器提交。
5. **PR 与 `main` CI 门禁**：`.github/workflows/ios.yml` 在针对 `main` 的 `pull_request` 和 `main` 分支 `push` 时自动运行，由 `gate` 按改动范围分发 `lint`、`repo-checks`、`swift-tests`、`xcode-build`，并由始终运行的 `ios-ci-status` 汇总结果作为 `main` 分支合入必需状态检查（branch protection / ruleset 门禁）。
6. **发版门禁**：发版 tag 使用 `ios-v*`，打 tag 前运行 `python3 scripts/sync_ios_version.py --write --tag ios-v<semver>` 同步 `Info.plist` 与 `project.yml`，并确认根目录 `.adapters-ref` 指向目标 `xihale/goke-adapters` 提交 SHA（重建无 `.adapters-ref` 的历史 tag 时可在 `workflow_dispatch` 传入 `adapters_ref`）。

## 3. 常用命令

```bash
# 私有适配器 .adapters-ref 同步与更新（需已克隆或软链 xihale/goke-adapters 至 adapters/）
git -C adapters fetch origin && git -C adapters checkout "$(tr -d '[:space:]' < .adapters-ref)"
git -C adapters rev-parse HEAD > .adapters-ref

# 单元测试与构建
(cd ios/GokeCore && swift test)
(cd ios/GokeAdapterLoader && swift test)
# GokeShared 测试依赖 UIKit，需在 macOS 上通过可用 iPhone 模拟器运行（先用 xcrun simctl list devices available 获取 <UDID>）
(cd ios/GokeShared && xcodebuild test -scheme GokeShared -destination "platform=iOS Simulator,id=<UDID>" -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/GokeShared-Tests")
python3 scripts/check_adapters_ref.py
python3 scripts/sync_ios_version.py --check
python3 scripts/validate_altstore.py altstore.json
python3 -m unittest discover -s scripts -p 'test_*.py' -v
python3 -m py_compile scripts/*.py
(cd ios && xtool dev build)

# 本地 pre-commit 钩子（与 CI 门禁保持一致，含 check-adapters-ref / Ruff / swift format / SwiftLint）
pre-commit install
pre-commit run --all-files
pre-commit run check-adapters-ref --all-files

# 直接运行 Lint 与格式化检查（严格模式，非零退出码阻断 CI）
swift format lint --strict --configuration .swift-format --recursive ios
swift format format --in-place --configuration .swift-format --recursive ios
swiftlint lint --strict --quiet ios
ruff check scripts/
ruff format --check scripts/
```
