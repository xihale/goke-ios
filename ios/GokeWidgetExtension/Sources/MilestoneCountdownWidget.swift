import AppIntents
import Foundation
import GokeCoreModel
import GokeShared
import SwiftUI
import WidgetKit

// MARK: - AppEntity & Widget Configuration Intent

/// Selectable milestone entity representing either a custom `.COUNTDOWN` or `.EXAM` event
/// for WidgetKit `AppIntentConfiguration`.
struct MilestoneEntity: AppEntity, Sendable, Hashable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "倒数日 / 考试")
    static let defaultQuery = MilestoneEntityQuery()

    let id: String
    let title: String
    let subtitle: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(title)",
            subtitle: subtitle.isEmpty ? nil : "\(subtitle)"
        )
    }
}

struct MilestoneEntityQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [MilestoneEntity] {
        let idSet = Set(identifiers)
        return loadEntities().filter { idSet.contains($0.id) }
    }

    func suggestedEntities() async throws -> [MilestoneEntity] {
        loadEntities()
    }

    func defaultResult() async -> MilestoneEntity? {
        nil
    }

    private func loadEntities() -> [MilestoneEntity] {
        let payload = WidgetSnapshotProvider.loadPayload()
        let snapshot = (payload?.snapshot ?? AppSnapshot()).live()
        let today = LocalDate.today()
        let state = CountdownSchedule.build(snapshot: snapshot, today: today, filter: .all)
        return state.all.map { entry in
            let dateStr = WidgetFormat.shortDate(entry.targetDate)
            let daysStr: String
            if entry.daysRemaining == 0 {
                daysStr = "今天"
            } else if entry.daysRemaining > 0 {
                daysStr = "还有 \(entry.daysRemaining) 天"
            } else {
                daysStr = "已过 \(abs(entry.daysRemaining)) 天"
            }
            let kindPrefix = entry.isExam ? "考试 · " : (entry.category.isEmpty ? "" : "\(entry.category) · ")
            return MilestoneEntity(
                id: entry.id,
                title: entry.title.isEmpty ? "未命名倒数日" : entry.title,
                subtitle: "\(kindPrefix)\(dateStr) · \(daysStr)"
            )
        }
    }
}

struct SelectMilestoneIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "选择倒数日"
    static let description = IntentDescription("固定显示指定的倒数日或考试；留空时自动追踪最近的一项。")

    @Parameter(title: "倒数日 / 考试")
    var milestone: MilestoneEntity?
}

// MARK: - Timeline Entry & Provider

struct MilestoneWidgetEntry: TimelineEntry, Sendable {
    let date: Date
    let localNow: LocalDateTime
    let theme: GokeTheme
    let settings: AppSettings
    let resolution: CountdownWidgetResolution
    let following: [CountdownEntry]
    let totalActiveCount: Int
    let isPlaceholder: Bool
}

struct MilestoneTimelineProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> MilestoneWidgetEntry {
        Self.samplePlaceholderEntry(now: Date())
    }

    func snapshot(for configuration: SelectMilestoneIntent, in context: Context) async -> MilestoneWidgetEntry {
        if context.isPreview {
            return Self.samplePlaceholderEntry(now: Date())
        }
        return Self.buildEntry(date: Date(), pinnedEventId: configuration.milestone?.id)
    }

    func timeline(
        for configuration: SelectMilestoneIntent,
        in context: Context
    ) async -> Timeline<MilestoneWidgetEntry> {
        let now = Date()
        let pinnedId = configuration.milestone?.id
        let payload = WidgetSnapshotProvider.loadPayload()
        let liveSnapshot = (payload?.snapshot ?? AppSnapshot()).live()
        let settings = payload?.settings ?? .default
        let timeZone = TimeZone.current

        let currentEntry = Self.buildEntry(
            date: now,
            liveSnapshot: liveSnapshot,
            settings: settings,
            pinnedEventId: pinnedId,
            timeZone: timeZone
        )

        // Schedule a deterministic local midnight rollover entry (00:01 tomorrow) so day counts flip cleanly.
        let today = LocalDateTime.fromDate(now, in: timeZone).date
        let tomorrowRollover = today.addingDays(1).atTime(hour: 0, minute: 1).toDate(in: timeZone)
        let tomorrowEntry = Self.buildEntry(
            date: tomorrowRollover,
            liveSnapshot: liveSnapshot,
            settings: settings,
            pinnedEventId: pinnedId,
            timeZone: timeZone
        )

        let nextReload = tomorrowRollover.addingTimeInterval(60)
        return Timeline(entries: [currentEntry, tomorrowEntry], policy: .after(nextReload))
    }

    private static func buildEntry(
        date: Date,
        pinnedEventId: String?,
        timeZone: TimeZone = .current
    ) -> MilestoneWidgetEntry {
        let payload = WidgetSnapshotProvider.loadPayload()
        let liveSnapshot = (payload?.snapshot ?? AppSnapshot()).live()
        let settings = payload?.settings ?? .default
        return buildEntry(
            date: date,
            liveSnapshot: liveSnapshot,
            settings: settings,
            pinnedEventId: pinnedEventId,
            timeZone: timeZone
        )
    }

    private static func buildEntry(
        date: Date,
        liveSnapshot: AppSnapshot,
        settings: AppSettings,
        pinnedEventId: String?,
        timeZone: TimeZone
    ) -> MilestoneWidgetEntry {
        let localNow = LocalDateTime.fromDate(date, in: timeZone)
        let today = localNow.date
        let state = CountdownSchedule.build(snapshot: liveSnapshot, today: today, filter: .all)
        let resolution = CountdownSchedule.resolveForWidget(
            snapshot: liveSnapshot,
            today: today,
            pinnedEventId: pinnedEventId
        )
        let following = Array(
            state.allActive
                .filter { $0.id != resolution.entry?.id }
                .prefix(2)
        )
        return MilestoneWidgetEntry(
            date: date,
            localNow: localNow,
            theme: GokeTheme.resolve(settings: settings),
            settings: settings,
            resolution: resolution,
            following: following,
            totalActiveCount: state.allActive.count,
            isPlaceholder: false
        )
    }

    private static func samplePlaceholderEntry(now: Date) -> MilestoneWidgetEntry {
        let localNow = LocalDateTime.fromDate(now)
        let today = localNow.date
        let primaryEvent = Event(
            id: "preview-cd-1",
            title: "考研初试",
            start: today.addingDays(68).atStartOfDay(),
            end: today.addingDays(68).atTime(.endOfDay),
            allDay: true,
            colorIndex: 1,
            category: "考研",
            kind: .COUNTDOWN,
            important: true
        )
        let secondEvent = Event(
            id: "preview-cd-2",
            title: "大学英语六级",
            start: today.addingDays(24).atStartOfDay(),
            end: today.addingDays(24).atTime(.endOfDay),
            allDay: true,
            colorIndex: 2,
            category: "考试",
            kind: .COUNTDOWN
        )
        let thirdEvent = Event(
            id: "preview-cd-3",
            title: "高等数学期末考试",
            start: today.addingDays(41).atTime(hour: 9, minute: 0),
            end: today.addingDays(41).atTime(hour: 11, minute: 0),
            colorIndex: 0,
            kind: .EXAM
        )
        let snap = AppSnapshot(events: [primaryEvent, secondEvent, thirdEvent])
        let state = CountdownSchedule.build(snapshot: snap, today: today, filter: .all)
        let primary = state.allActive.first
        let following = Array(state.allActive.dropFirst().prefix(2))
        return MilestoneWidgetEntry(
            date: now,
            localNow: localNow,
            theme: GokeTheme.resolve(settings: .default),
            settings: .default,
            resolution: CountdownWidgetResolution(entry: primary, pinnedMissing: false),
            following: following,
            totalActiveCount: state.allActive.count,
            isPlaceholder: true
        )
    }
}

// MARK: - Widget Definition

/// Configurable Milestone Countdown Widget supporting Home Screen (`.systemSmall`, `.systemMedium`)
/// and Lock Screen (`.accessoryRectangular`, `.accessoryInline`).
/// Built strictly on `GokeCoreModel` + `GokeShared` to stay well under iOS's 30 MB Jetsam cap.
struct MilestoneCountdownWidget: Widget {
    static let kind = GokeWidgetKind.milestoneCountdown.rawValue

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: Self.kind,
            intent: SelectMilestoneIntent.self,
            provider: MilestoneTimelineProvider()
        ) { entry in
            MilestoneCountdownWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    entry.theme.paper
                }
                .widgetPreferredColorScheme(entry.settings.darkMode)
        }
        .contentMarginsDisabled()
        .configurationDisplayName("倒数日")
        .description("固定展示重要倒数日或考试的剩余天数，支持在编辑小组件时自由切换。")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .accessoryRectangular,
            .accessoryInline,
        ])
    }
}

// MARK: - Adaptive View

private struct MilestoneCountdownWidgetView: View {
    let entry: MilestoneWidgetEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var theme: GokeTheme { entry.theme }
    private var isAccented: Bool { WidgetFormat.isAccentedMode(renderingMode) }
    private var primary: CountdownEntry? { entry.resolution.entry }

    private var deepLinkURL: URL {
        primary == nil ? WidgetDeepLink.countdownsCreate : WidgetDeepLink.countdowns
    }

    var body: some View {
        Group {
            switch family {
            case .systemSmall:
                smallView
            case .systemMedium:
                mediumView
            case .accessoryRectangular:
                accessoryRectangularView
            case .accessoryInline:
                accessoryInlineView
            default:
                smallView
            }
        }
        .widgetURL(deepLinkURL)
    }

    // MARK: - Home Screen Small

    private var smallView: some View {
        Group {
            if let item = primary {
                let accent = accentColor(for: item)
                let badge = badgeLabel(for: item)
                let dateLine = WidgetFormat.shortDate(item.targetDate)

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(accent)
                            .frame(width: 7, height: 7)
                            .widgetAccentable()
                        Text("\(badge) · \(dateLine)")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }

                    Spacer().frame(height: 8)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title.isEmpty ? "未命名倒数日" : item.title)
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundStyle(isAccented ? Color.primary : theme.ink)
                            .lineLimit(2)

                        if entry.resolution.pinnedMissing {
                            Text("原条目已删除，长按重选")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(isAccented ? Color.secondary : theme.error)
                                .lineLimit(1)
                        } else if !item.note.isEmpty {
                            Text(item.note)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 6)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(countdownCaption(for: item))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                            .lineLimit(1)

                        Text(primaryCountdownLabel(for: item))
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(accent)
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                            .widgetAccentable()
                    }
                }
                .padding(WidgetMetrics.editorialPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                emptyHomeView
                    .padding(WidgetMetrics.editorialPadding)
            }
        }
    }

    // MARK: - Home Screen Medium

    private var mediumView: some View {
        Group {
            if let item = primary {
                let accent = accentColor(for: item)
                let badge = badgeLabel(for: item)
                let dateStr = "\(WidgetFormat.shortDate(item.targetDate)) \(WidgetFormat.weekdayLabel(item.targetDate.dayOfWeek))"
                let metaLine = entry.resolution.pinnedMissing ? "原条目已删除，长按重选 · \(dateStr)" : dateStr

                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(accent)
                                    .frame(width: 7, height: 7)
                                    .widgetAccentable()
                                Text(badge)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(accent)
                                    .widgetAccentable()
                                Text(metaLine)
                                    .font(.system(size: 11, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                                    .lineLimit(1)
                            }

                            Text(item.title.isEmpty ? "未命名倒数日" : item.title)
                                .font(.system(size: 16.5, weight: .bold))
                                .foregroundStyle(isAccented ? Color.primary : theme.ink)
                                .lineLimit(entry.following.isEmpty ? 2 : 1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        VStack(alignment: .trailing, spacing: 1) {
                            Text(primaryCountdownLabel(for: item))
                                .font(.system(size: 19, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(accent)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .widgetAccentable()

                            Text("共 \(entry.totalActiveCount) 项进行中")
                                .font(.system(size: 10, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                                .lineLimit(1)
                        }
                        .frame(width: 86, alignment: .trailing)
                        .layoutPriority(1)
                    }

                    if !entry.following.isEmpty {
                        Spacer().frame(height: 8)
                        Rectangle()
                            .fill(isAccented ? Color.primary.opacity(0.18) : theme.outlineVariant.opacity(0.6))
                            .frame(height: 0.5)
                        Spacer().frame(height: 7)

                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(entry.following) { nextItem in
                                HStack(spacing: 8) {
                                    Text(WidgetFormat.shortDate(nextItem.targetDate))
                                        .font(.system(size: 11, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                                        .frame(width: 48, alignment: .leading)

                                    Text(nextItem.title.isEmpty ? "未命名倒数日" : nextItem.title)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(isAccented ? Color.primary : theme.ink)
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                    Text(compactCountdownLabel(for: nextItem))
                                        .font(.system(size: 11, weight: .semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(isAccented ? Color.primary : accentColor(for: nextItem))
                                        .lineLimit(1)
                                }
                            }
                        }
                    } else if !item.note.isEmpty {
                        Spacer().frame(height: 10)
                        Text(item.note)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                            .lineLimit(2)
                    }
                }
                .padding(WidgetMetrics.editorialPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                emptyHomeView
                    .padding(WidgetMetrics.editorialPadding)
            }
        }
    }

    // MARK: - Lock Screen Accessories

    private var accessoryRectangularView: some View {
        Group {
            if let item = primary {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(badgeLabel(for: item))
                            .font(.system(size: 11, weight: .semibold))
                        Text("·")
                            .font(.system(size: 11))
                        Text(WidgetFormat.shortDate(item.targetDate))
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                    }
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                    Text(item.title.isEmpty ? "未命名倒数日" : item.title)
                        .font(.system(size: 14, weight: .bold))
                        .lineLimit(1)

                    Text(primaryCountdownLabel(for: item))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("倒数日")
                        .font(.system(size: 12, weight: .semibold))
                    Text("点击新建重要日期")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
    }

    private var accessoryInlineView: some View {
        Group {
            if let item = primary {
                Label(
                    "\(item.title.isEmpty ? "倒数日" : item.title) · \(compactCountdownLabel(for: item))",
                    systemImage: "hourglass"
                )
            } else {
                Label("点击新建倒数日", systemImage: "hourglass")
            }
        }
    }

    // MARK: - Empty State

    private var emptyHomeView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "hourglass")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isAccented ? Color.primary : theme.accent)
                Text("倒数日")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isAccented ? Color.secondary : theme.muted)
            }
            Spacer(minLength: 4)
            Text("暂无倒数日")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(isAccented ? Color.primary : theme.ink)
            Text("轻点创建你的第一个重要日期")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isAccented ? Color.secondary : theme.muted)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Helpers

    private func accentColor(for item: CountdownEntry) -> Color {
        if isAccented { return .primary }
        if item.isPast { return theme.muted }
        if item.daysRemaining == 0 { return theme.error }
        return theme.courseColor(index: item.colorIndex).foreground
    }

    private func badgeLabel(for item: CountdownEntry) -> String {
        if item.isExam { return "考试" }
        if !item.category.isEmpty { return item.category }
        return "倒数日"
    }

    private func countdownCaption(for item: CountdownEntry) -> String {
        if item.daysRemaining == 0 { return "就是今天" }
        if item.daysRemaining > 0 { return "距离目标日" }
        return "已过去"
    }

    private func primaryCountdownLabel(for item: CountdownEntry) -> String {
        if item.daysRemaining == 0 { return "今天" }
        if item.daysRemaining > 0 { return "还有 \(item.daysRemaining) 天" }
        return "已过 \(abs(item.daysRemaining)) 天"
    }

    private func compactCountdownLabel(for item: CountdownEntry) -> String {
        if item.daysRemaining == 0 { return "今天" }
        if item.daysRemaining > 0 { return "\(item.daysRemaining) 天" }
        return "已过 \(abs(item.daysRemaining)) 天"
    }
}
