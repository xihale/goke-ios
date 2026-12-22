import Foundation
import GokeCore
import GokeShared
import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

/// 演出短信识别页：粘贴或一键读取剪贴板中的演出开演提醒短信，实时解析并一键创建带 1 天 / 3 小时 / 1.5 小时重要提醒的演出日程。
struct ShowSmsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme

    @State private var smsText: String = ""
    @State private var createdDedupKeys: Set<String> = []
    @State private var isCreating: Bool = false
    @FocusState private var isInputFocused: Bool

    init() {}

    private var trimmedInput: String {
        smsText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var parsed: ShowInfo? {
        guard !trimmedInput.isEmpty else { return nil }
        return ShowParser.parse(trimmedInput, now: .now())
    }

    private func alreadyExistsInSchedule(_ info: ShowInfo) -> Bool {
        if createdDedupKeys.contains(info.dedupKey) {
            return true
        }
        return container.liveSnapshot.tasks.contains { task in
            task.deletedAt == nil && task.extra["showKey"] == info.dedupKey
        }
    }

    private func formattedStart(_ dt: LocalDateTime) -> String {
        "\(dt.date.description) \(dt.time.description)"
    }

    var body: some View {
        Form {
            Section {
                TextField(
                    "【秀动】演出将于12-25 20:30开演，进入票夹查看门票：https://t.showstart.com/L/1HgzVO",
                    text: $smsText,
                    axis: .vertical
                )
                .font(GokeTypography.body)
                .lineLimit(4...8)
                .focused($isInputFocused)

                HStack {
                    Button {
                        pasteFromClipboard()
                    } label: {
                        Label("从剪贴板读取", systemImage: "doc.on.clipboard")
                            .font(GokeTypography.subheadline)
                    }
                    .tint(theme.accent)

                    Spacer()

                    if !smsText.isEmpty {
                        Button("清空", role: .destructive) {
                            smsText = ""
                            isInputFocused = false
                        }
                        .font(GokeTypography.subheadline)
                    }
                }
            } header: {
                Text("粘贴演出短信")
            } footer: {
                Text("仅在本地识别短信文本，不上传任何内容。支持秀动、大麦、猫眼、票星球、摩天轮、纷玩岛等开演提醒。")
            }

            if let info = parsed {
                let added = alreadyExistsInSchedule(info)
                Section("识别结果") {
                    Text(info.title)
                        .font(GokeTypography.headline)
                        .foregroundStyle(.primary)

                    LabeledContent("开演时间") {
                        Text(formattedStart(info.start))
                            .monospacedDigit()
                    }

                    if !info.venue.isEmpty {
                        LabeledContent("场馆", value: info.venue)
                    }

                    if !info.platform.isEmpty {
                        LabeledContent("平台", value: info.platform)
                    }

                    if !info.ticketUrl.isEmpty {
                        if let url = URL(string: info.ticketUrl) {
                            Link(destination: url) {
                                LabeledContent("票夹链接") {
                                    Text(info.ticketUrl)
                                        .font(GokeTypography.footnote)
                                        .foregroundStyle(theme.accent)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                        } else {
                            LabeledContent("票夹链接", value: info.ticketUrl)
                        }
                    }

                    LabeledContent("默认提醒") {
                        Text("提前 1 天、3 小时、1.5 小时 · 重要提醒")
                            .font(GokeTypography.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }

                    Button {
                        createSchedule(for: info)
                    } label: {
                        HStack {
                            Spacer()
                            if isCreating {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Label(
                                    added ? "已新建日程" : "新建演出日程",
                                    systemImage: added ? "checkmark.circle.fill" : "calendar.badge.plus"
                                )
                                .font(GokeTypography.headline)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accent)
                    .disabled(added || isCreating)
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                }
            } else if !trimmedInput.isEmpty {
                Section("识别结果") {
                    Label("没有识别出演出开演信息。", systemImage: "info.circle")
                        .font(GokeTypography.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .gokeRootScreen(background: .grouped)
        .navigationTitle("演出短信识别")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func pasteFromClipboard() {
        #if canImport(UIKit)
            guard
                let raw = UIPasteboard.general.string?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                !raw.isEmpty
            else {
                actions.showToast(message: "剪贴板为空")
                return
            }
            smsText = raw
            isInputFocused = false
        #else
            actions.showToast(message: "当前平台不支持读取剪贴板")
        #endif
    }

    private func createSchedule(for info: ShowInfo) {
        guard !isCreating, !alreadyExistsInSchedule(info) else { return }
        isCreating = true
        isInputFocused = false

        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let task = ShowParser.buildTask(from: info, nowMillis: nowMillis)
        let cs = ChangeSet(
            description: "演出日程",
            source: .IMPORT,
            createdAt: nowMillis,
            changes: [.add(after: .task(task))]
        )

        Task {
            let ok = await actions.commit(cs, label: "已新建演出日程")
            isCreating = false
            if ok {
                createdDedupKeys.insert(info.dedupKey)
            }
        }
    }
}
