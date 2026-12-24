import Foundation
import GokeCore
import GokeShared
import SwiftUI
import UniformTypeIdentifiers

/// Active live preview state for an imported shift schedule on `TimetableView`.
struct ShiftPreviewSession: Equatable {
    let schedule: ParsedShiftSchedule
    let fileName: String
    let courseTitle: String
    var selectedPerson: String
    var plan: ShiftPlan
    var previewSnapshot: AppSnapshot
    var conflicts: [PreviewConflict]
    var conflictCursor: Int = 0
}

/// Native SwiftUI sheet to pick a `.xlsx` or CSV/TSV shift schedule (or paste tabular text),
/// auto-match the user's name, and launch live Timetable preview mode.
struct ShiftImportSheet: View {
    let semester: Semester
    let onStartPreview: (ShiftPreviewSession) -> Void

    @Environment(AppContainer.self) private var container
    @Environment(AppSettingsStore.self) private var settingsStore
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var showFileImporter = false
    @State private var pastedText = ""
    @State private var errorMessage: String?

    private static var supportedTypes: [UTType] {
        var types: [UTType] = [.spreadsheet, .commaSeparatedText, .tabSeparatedText, .plainText, .data]
        if let xlsx = UTType(filenameExtension: "xlsx") {
            types.insert(xlsx, at: 0)
        }
        return types
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("从文件选择排班表（.xlsx / CSV）", systemImage: "doc.badge.plus")
                            .font(.body.weight(.medium))
                    }
                    .tint(theme.accent)
                } footer: {
                    Text("支持多周重复表头、多工作表按周分表、合并单元格跨节展开与 Excel 序列日期；导入前可在课表上实时预览并切换姓名。")
                }

                Section {
                    TextEditor(text: $pastedText)
                        .frame(minHeight: 120)
                        .font(.footnote.monospaced())
                    Button("解析粘贴文本并预览") {
                        parseText(pastedText, fileName: "")
                    }
                    .disabled(pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("或直接粘贴 CSV / 制表符排班文本")
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(theme.error)
                    }
                }
            }
            .navigationTitle("导入排班表")
            .navigationBarTitleDisplayMode(.inline)
            .gokeKeyboardDoneToolbar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: Self.supportedTypes,
                allowsMultipleSelection: false
            ) { result in
                handleFileSelection(result)
            }
        }
    }

    private func handleFileSelection(_ result: Result<[URL], Error>) {
        errorMessage = nil
        switch result {
        case .failure(let error):
            errorMessage = "读取文件失败：\(error.localizedDescription)"
        case .success(let urls):
            guard let url = urls.first else { return }
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let fileName = url.lastPathComponent
                if ShiftScheduleImporter.isZipData(data) {
                    guard let parsed = ShiftScheduleImporter.parseXlsx(data: data, semester: semester) else {
                        errorMessage = "未能从该 Excel 文件中识别出排班表结构，请确认包含日期表头与节次列。"
                        return
                    }
                    launchPreview(schedule: parsed, fileName: fileName)
                } else {
                    let text =
                        String(data: data, encoding: .utf8)
                        ?? String(data: data, encoding: .utf16)
                        ?? ""
                    parseText(text, fileName: fileName)
                }
            } catch {
                errorMessage = "无法打开文件：\(error.localizedDescription)"
            }
        }
    }

    private func parseText(_ text: String, fileName: String) {
        errorMessage = nil
        guard let parsed = ShiftScheduleImporter.parse(text: text, semester: semester) else {
            errorMessage = "未能识别排班内容，请确认包含日期表头行与节次列。"
            return
        }
        launchPreview(schedule: parsed, fileName: fileName)
    }

    private func launchPreview(schedule: ParsedShiftSchedule, fileName: String) {
        guard !schedule.people.isEmpty else {
            errorMessage = "排班表中未找到有效值班人员。"
            return
        }
        let match = ShiftScheduleImporter.matchPerson(
            people: schedule.people,
            remembered: settingsStore.settings.shiftPersonName,
            shareDisplayName: ""
        )
        let selectedPerson = match?.name ?? schedule.people[0]
        let jobName = WorkStudyPreferencesCache.cachedJobName(defaults: container.appGroup.userDefaults)
        let title = ShiftScheduleImporter.resolveShiftTitle(
            jobName: jobName,
            fileName: fileName,
            fallback: "勤工俭学"
        )
        let session = Self.buildSession(
            schedule: schedule,
            fileName: fileName,
            courseTitle: title,
            person: selectedPerson,
            snapshot: container.liveSnapshot,
            semester: semester
        )
        dismiss()
        onStartPreview(session)
    }

    static func buildSession(
        schedule: ParsedShiftSchedule,
        fileName: String,
        courseTitle: String,
        person: String,
        snapshot: AppSnapshot,
        semester: Semester
    ) -> ShiftPreviewSession {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let plan = ShiftScheduleImporter.planForPerson(
            schedule: schedule,
            person: person,
            snapshot: snapshot,
            semester: semester,
            now: nowMs,
            courseTitle: courseTitle,
            description: "导入排班表（\(person)）"
        )
        let after = snapshot.applying(plan.changeSet, at: nowMs).live()
        let conflicts = TimetableDiff.previewConflicts(before: snapshot, after: after)
        return ShiftPreviewSession(
            schedule: schedule,
            fileName: fileName,
            courseTitle: courseTitle,
            selectedPerson: person,
            plan: plan,
            previewSnapshot: after,
            conflicts: conflicts,
            conflictCursor: 0
        )
    }
}
