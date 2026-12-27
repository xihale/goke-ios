import Foundation
import GokeCore
import GokeShared
import SwiftUI

/// Native SwiftUI sheet for managing semester-level holiday day schedule overrides (`MOVE` / `CANCEL`).
struct DayOverrideSheet: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss

    let semesterId: String
    let initialDate: LocalDate

    @State private var mode: DayScheduleOverrideMode = .MOVE
    @State private var sourceDate: Date
    @State private var targetDate: Date
    @State private var label: String = ""
    @State private var includeExamsAndShifts: Bool = false

    init(semesterId: String, initialDate: LocalDate) {
        self.semesterId = semesterId
        self.initialDate = initialDate
        _sourceDate = State(initialValue: initialDate.atStartOfDay().toDate())
        _targetDate = State(initialValue: initialDate.addingDays(3).atStartOfDay().toDate())
    }

    private var semester: Semester? {
        container.liveSnapshot.semesters.first { $0.id == semesterId }
    }

    private var sourceLocalDate: LocalDate {
        LocalDateTime.fromDate(sourceDate).date
    }

    private var targetLocalDate: LocalDate {
        LocalDateTime.fromDate(targetDate).date
    }

    private var candidate: DayScheduleOverride {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return DayScheduleOverride(
            id: UUID().uuidString.lowercased(),
            mode: mode,
            sourceDate: sourceLocalDate,
            targetDate: mode == .MOVE ? targetLocalDate : nil,
            label: trimmedLabel.isEmpty ? nil : trimmedLabel,
            includeExamsAndShifts: includeExamsAndShifts
        )
    }

    var body: some View {
        NavigationStack {
            Group {
                if let sem = semester {
                    let snap = container.liveSnapshot
                    let preview = DayScheduleOverrides.preview(
                        semester: sem,
                        courses: snap.courses,
                        exceptions: snap.exceptions,
                        candidate: candidate
                    )
                    let activeOverrides = sem.dayOverrides.sorted { $0.sourceDate < $1.sourceDate }

                    Form {
                        Section {
                            Picker("调整方式", selection: $mode) {
                                Text("日期调课").tag(DayScheduleOverrideMode.MOVE)
                                Text("整天停课").tag(DayScheduleOverrideMode.CANCEL)
                            }
                            .pickerStyle(.segmented)

                            DatePicker("原日期", selection: $sourceDate, displayedComponents: [.date])
                                .onChange(of: sourceDate) { _, newValue in
                                    let picked = LocalDateTime.fromDate(newValue).date
                                    if mode == .MOVE && targetLocalDate == picked {
                                        targetDate = picked.addingDays(1).atStartOfDay().toDate()
                                    }
                                }

                            if mode == .MOVE {
                                DatePicker("目标日期", selection: $targetDate, displayedComponents: [.date])
                            }

                            TextField("备注，如国庆调休、五一放假（可选）", text: $label)

                            Toggle(isOn: $includeExamsAndShifts) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("包含考试与排班")
                                    Text("默认仅调整常规课程，避免误动考试或值班安排")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } header: {
                            Text("新增整天调课规则")
                        } footer: {
                            Text("整天规则优先度低于单次调停课，后续新增或重新导入的课程也会自动生效。")
                        }

                        if let error = preview.validationError {
                            Section {
                                Label(validationMessage(for: error), systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.red)
                                    .font(.subheadline)
                            }
                        }

                        Section("影响预览") {
                            if preview.affectedOccurrences.isEmpty {
                                Text("原日期没有受影响的课程")
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(
                                    mode == .MOVE
                                        ? "将调走 \(preview.affectedOccurrences.count) 门课至目标日"
                                        : "将隐藏原日期 \(preview.affectedOccurrences.count) 门课"
                                )
                                .font(.subheadline.weight(.medium))

                                ForEach(preview.affectedOccurrences) { occ in
                                    HStack {
                                        Text(occ.course.name)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(occurrenceDetail(occ))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }

                            if !preview.conflicts.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Label(
                                        "目标日期存在 \(preview.conflicts.count) 处时间冲突",
                                        systemImage: "exclamationmark.triangle"
                                    )
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.orange)

                                    ForEach(preview.conflicts) { conflict in
                                        Text("\(conflict.moved.course.name) 与目标日「\(conflict.existing.course.name)」重叠")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 2)
                            }

                            if preview.skippedByExceptionCount > 0 {
                                Text("已有 \(preview.skippedByExceptionCount) 门课设置了单次调停课，将保留其单独安排")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            if preview.excludedExamOrShiftCount > 0 {
                                Text("已跳过 \(preview.excludedExamOrShiftCount) 项考试或排班（可开启上方开关包含）")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Section {
                            Button {
                                applyOverride(candidate, to: sem)
                            } label: {
                                Text(mode == .MOVE ? "应用整天调课" : "应用整天停课")
                                    .frame(maxWidth: .infinity)
                            }
                            .disabled(!preview.isValid)
                        }

                        Section("生效中的调课规则（\(activeOverrides.count)）") {
                            if activeOverrides.isEmpty {
                                Text("当前学期暂无整天调课规则")
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(activeOverrides) { ov in
                                    HStack(alignment: .center, spacing: 12) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(overrideSummary(ov))
                                                .font(.body.weight(.medium))
                                            let meta = overrideMeta(ov)
                                            if !meta.isEmpty {
                                                Text(meta)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                        Button("恢复") {
                                            revertOverride(ov, from: sem)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    }
                                }
                            }
                        }
                    }
                } else {
                    ContentUnavailableView("未找到课表", systemImage: "calendar.badge.exclamationmark")
                }
            }
            .navigationTitle("节假日调课")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func applyOverride(_ override: DayScheduleOverride, to sem: Semester) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var updated = sem
        updated.dayOverrides.append(override)
        updated.updatedAt = nowMillis
        let desc: String
        if override.mode == .MOVE, let target = override.targetDate {
            desc = "节假日调课：\(override.sourceDate.description) → \(target.description)"
        } else {
            desc = "节假日停课：\(override.sourceDate.description)"
        }
        let cs = ChangeSet(
            description: desc,
            source: .MANUAL,
            changes: [.modify(before: .semester(sem), after: .semester(updated))],
            createdAt: nowMillis
        )
        label = ""
        Task {
            _ = await container.actions.commit(cs, label: "已应用节假日调课规则")
        }
    }

    private func revertOverride(_ override: DayScheduleOverride, from sem: Semester) {
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        var updated = sem
        updated.dayOverrides.removeAll { $0.id == override.id }
        updated.updatedAt = nowMillis
        let desc = "恢复整天调课：\(override.sourceDate.description)"
        let cs = ChangeSet(
            description: desc,
            source: .MANUAL,
            changes: [.modify(before: .semester(sem), after: .semester(updated))],
            createdAt: nowMillis
        )
        Task {
            _ = await container.actions.commit(cs, label: "已恢复原日程安排")
        }
    }

    private func validationMessage(for error: DayOverrideValidationError) -> String {
        switch error {
        case .missingTargetDate:
            return "请选择目标日期"
        case .sameSourceAndTarget:
            return "原日期与目标日期不能相同"
        case .duplicateSourceDate:
            return "原日期已存在调课或停课规则，请先恢复后再设"
        case .circularOverride:
            return "目标日期会与现有规则形成循环调课，请调整日期"
        }
    }

    private func occurrenceDetail(_ occ: CourseOccurrence) -> String {
        let periods = "第 \(occ.startPeriod)–\(occ.endPeriod) 节"
        let trimmedRoom = occ.room.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedRoom.isEmpty ? periods : "\(periods) · \(trimmedRoom)"
    }

    private func overrideSummary(_ ov: DayScheduleOverride) -> String {
        if ov.mode == .MOVE, let target = ov.targetDate {
            return "\(formatDate(ov.sourceDate)) → \(formatDate(target))"
        }
        return "\(formatDate(ov.sourceDate)) · 整天停课"
    }

    private func overrideMeta(_ ov: DayScheduleOverride) -> String {
        var parts: [String] = []
        if let lbl = ov.label?.trimmingCharacters(in: .whitespacesAndNewlines), !lbl.isEmpty {
            parts.append(lbl)
        }
        if ov.includeExamsAndShifts {
            parts.append("含考试/排班")
        }
        return parts.joined(separator: " · ")
    }

    private func formatDate(_ date: LocalDate) -> String {
        let weekdays = ["", "周一", "周二", "周三", "周四", "周五", "周六", "周日"]
        let dow = (1...7).contains(date.dayOfWeek) ? weekdays[date.dayOfWeek] : ""
        return "\(date.month)月\(date.day)日 \(dow)"
    }
}
