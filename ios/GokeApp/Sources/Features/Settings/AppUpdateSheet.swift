import Foundation
import GokeCore
import GokeShared
import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

/// Sideload-friendly iOS update prompt supporting SideStore source subscription, direct IPA install,
/// AltStore fallback, and GitHub Release inspection, presented as a native inset-grouped sheet.
struct AppUpdateSheet: View {
    let update: AppUpdateInfo
    let currentVersion: String
    let isAltStoreInstalled: Bool
    var isSideStoreInstalled: Bool?
    let onIgnore: () -> Void
    let onDismiss: () -> Void

    @Environment(\.gokeTheme) private var theme
    @Environment(\.openURL) private var openURL
    @State private var copiedSourceURL = false
    @State private var openURLErrorMessage: String?

    private var resolvedSideStoreInstalled: Bool {
        isSideStoreInstalled ?? AppUpdateManager.shared.isSideStoreInstalled
    }

    private var formattedSize: String? {
        guard update.ipaSizeBytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: update.ipaSizeBytes, countStyle: .file)
    }

    private var notesText: String {
        let trimmed = update.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "暂无更新说明。" : trimmed
    }

    var body: some View {
        NavigationStack {
            List {
                Section { headerRow }

                Section("更新内容") {
                    Text(notesText)
                        .font(.subheadline)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                installSection

                Section {
                    Button("忽略此版本", action: onIgnore)
                        .foregroundStyle(.secondary)
                    Button("稍后再说", action: onDismiss)
                        .foregroundStyle(.primary)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .gokeRootScreen(background: .grouped)
            .navigationTitle("发现新版本")
            .navigationBarTitleDisplayMode(.inline)
            .alert(
                "无法打开应用",
                isPresented: Binding(
                    get: { openURLErrorMessage != nil },
                    set: { if !$0 { openURLErrorMessage = nil } }
                )
            ) {
                Button("好的", role: .cancel) { openURLErrorMessage = nil }
            } message: {
                if let openURLErrorMessage {
                    Text(openURLErrorMessage)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if #available(iOS 26, *) {
                        Button(role: .close, action: onDismiss)
                    } else {
                        Button("关闭", action: onDismiss)
                    }
                }
            }
        }
        .tint(theme.accent)
    }

    private var headerRow: some View {
        HStack(spacing: GokeSpacing.md) {
            GokeBrandMark(size: 48)

            VStack(alignment: .leading, spacing: GokeSpacing.xs) {
                HStack(spacing: GokeSpacing.sm) {
                    Text("v\(update.version)")
                        .font(.title3.weight(.bold))
                        .monospacedDigit()

                    Text(update.isPrerelease ? "内测版" : "正式版")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.accent)
                }

                HStack(spacing: 6) {
                    Text("当前 v\(currentVersion)")
                        .monospacedDigit()
                    if let formattedSize {
                        Text("·")
                        Text("IPA \(formattedSize)")
                            .monospacedDigit()
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, GokeSpacing.xs)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var installSection: some View {
        if resolvedSideStoreInstalled, let sideStoreURL = update.sideStoreInstallURL {
            Section {
                Button {
                    openExternalURL(sideStoreURL, appName: "SideStore")
                } label: {
                    Label("用 SideStore 安装此版本", systemImage: "arrow.down.circle.fill")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        } else if let primaryFallbackURL = update.ipaURL ?? update.releasePageURL {
            let isIPA = update.ipaURL != nil
            Section {
                Button {
                    openURL(primaryFallbackURL)
                } label: {
                    Label(
                        isIPA ? "下载 IPA 安装包" : "前往 GitHub Release 下载",
                        systemImage: isIPA ? "arrow.down.circle.fill" : "safari.fill"
                    )
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }

        Section("安装方式") {
            if resolvedSideStoreInstalled, let sideStoreSourceURL = UpdateChecker.sideStoreAddSourceURL() {
                Button {
                    openExternalURL(sideStoreSourceURL, appName: "SideStore")
                } label: {
                    Label("添加到 SideStore 源（后续自动检测更新）", systemImage: "plus.app")
                        .foregroundStyle(.primary)
                }
            }

            Button(action: copySourceURL) {
                Label(
                    copiedSourceURL ? "已复制源地址" : "复制 SideStore / AltStore 源地址",
                    systemImage: copiedSourceURL ? "checkmark" : "doc.on.doc"
                )
                .foregroundStyle(.primary)
                .contentTransition(.symbolEffect(.replace))
            }

            if isAltStoreInstalled, let altStoreURL = update.altStoreInstallURL {
                linkRow(
                    title: "用 AltStore 安装", systemImage: "square.and.arrow.down", url: altStoreURL, appName: "AltStore")
            }

            if resolvedSideStoreInstalled, let ipaURL = update.ipaURL {
                linkRow(title: "下载 IPA", systemImage: "doc.zipper", url: ipaURL)
            }

            if let releaseURL = update.releasePageURL,
                resolvedSideStoreInstalled || update.ipaURL != nil
            {
                linkRow(title: "查看 Release", systemImage: "safari", url: releaseURL)
            }

            if (!resolvedSideStoreInstalled
                && (update.sideStoreInstallURL != nil || UpdateChecker.sideStoreAddSourceURL() != nil))
                || (!isAltStoreInstalled
                    && (update.altStoreInstallURL != nil || UpdateChecker.altStoreAddSourceURL() != nil))
            {
                Menu {
                    if !resolvedSideStoreInstalled {
                        if let sideStoreURL = update.sideStoreInstallURL {
                            Button {
                                openExternalURL(sideStoreURL, appName: "SideStore")
                            } label: {
                                Label("用 SideStore 安装", systemImage: "arrow.down.circle")
                            }
                        }
                        if let sideStoreSourceURL = UpdateChecker.sideStoreAddSourceURL() {
                            Button {
                                openExternalURL(sideStoreSourceURL, appName: "SideStore")
                            } label: {
                                Label("添加到 SideStore 源", systemImage: "plus.app")
                            }
                        }
                    }
                    if !isAltStoreInstalled {
                        if let altStoreURL = update.altStoreInstallURL {
                            Button {
                                openExternalURL(altStoreURL, appName: "AltStore")
                            } label: {
                                Label("用 AltStore 安装", systemImage: "square.and.arrow.down")
                            }
                        }
                        if let altStoreSourceURL = UpdateChecker.altStoreAddSourceURL() {
                            Button {
                                openExternalURL(altStoreSourceURL, appName: "AltStore")
                            } label: {
                                Label("添加到 AltStore 源", systemImage: "plus.app")
                            }
                        }
                    }
                } label: {
                    Label("更多安装方式", systemImage: "ellipsis.circle")
                        .foregroundStyle(.primary)
                }
            }
        }
    }

    private func openExternalURL(_ url: URL, appName: String) {
        openURL(url) { accepted in
            if !accepted {
                openURLErrorMessage = "当前设备未检测到 \(appName)，请先安装 \(appName) 或选择下载 IPA 手动安装。"
            }
        }
    }

    private func copySourceURL() {
        #if canImport(UIKit)
            UIPasteboard.general.string = UpdateChecker.defaultSourceJSONURL
        #endif
        copiedSourceURL = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            copiedSourceURL = false
        }
    }

    private func linkRow(title: String, systemImage: String, url: URL, appName: String? = nil) -> some View {
        Button {
            if let appName {
                openExternalURL(url, appName: appName)
            } else {
                openURL(url)
            }
        } label: {
            Label(title, systemImage: systemImage)
                .foregroundStyle(.primary)
        }
    }
}
