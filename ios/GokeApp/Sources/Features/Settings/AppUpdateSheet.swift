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
    let onIgnore: () -> Void
    let onDismiss: () -> Void

    @Environment(\.gokeTheme) private var theme
    @Environment(\.openURL) private var openURL
    @State private var copiedSourceURL = false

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
            .navigationTitle("发现新版本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", action: onDismiss)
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

                    GokeBadge(update.isPrerelease ? "内测版" : "正式版", tone: .accent)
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
        if let sideStoreURL = update.sideStoreInstallURL {
            Section {
                Button {
                    openURL(sideStoreURL)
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
        }

        Section("安装方式") {
            if let sideStoreSourceURL = UpdateChecker.sideStoreAddSourceURL() {
                Button {
                    openURL(sideStoreSourceURL)
                } label: {
                    Label("添加到 SideStore 源（后续自动检测更新）", systemImage: "plus.app")
                        .foregroundStyle(.primary)
                }
            }

            Button(action: copySourceURL) {
                Label(
                    copiedSourceURL ? "已复制源地址" : "复制源地址",
                    systemImage: copiedSourceURL ? "checkmark" : "doc.on.doc"
                )
                .foregroundStyle(.primary)
                .contentTransition(.symbolEffect(.replace))
            }

            if isAltStoreInstalled, let altStoreURL = update.altStoreInstallURL {
                linkRow(title: "用 AltStore 安装", systemImage: "square.and.arrow.down", url: altStoreURL)
            }

            if let ipaURL = update.ipaURL {
                linkRow(title: "下载 IPA", systemImage: "doc.zipper", url: ipaURL)
            }

            if let releaseURL = update.releasePageURL {
                linkRow(title: "查看 Release", systemImage: "safari", url: releaseURL)
            }

            if !isAltStoreInstalled,
               update.altStoreInstallURL != nil || UpdateChecker.altStoreAddSourceURL() != nil
            {
                Menu {
                    if let altStoreURL = update.altStoreInstallURL {
                        Button {
                            openURL(altStoreURL)
                        } label: {
                            Label("用 AltStore 安装", systemImage: "square.and.arrow.down")
                        }
                    }
                    if let altStoreSourceURL = UpdateChecker.altStoreAddSourceURL() {
                        Button {
                            openURL(altStoreSourceURL)
                        } label: {
                            Label("添加到 AltStore 源", systemImage: "plus.app")
                        }
                    }
                } label: {
                    Label("更多安装方式", systemImage: "ellipsis.circle")
                        .foregroundStyle(.primary)
                }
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

    private func linkRow(title: String, systemImage: String, url: URL) -> some View {
        Button {
            openURL(url)
        } label: {
            Label(title, systemImage: systemImage)
                .foregroundStyle(.primary)
        }
    }
}
