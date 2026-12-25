import GokeCore
import GokeShared
import SwiftUI

/// Native offline Help & FAQ screen loaded strictly from bundled `offline_faq.json` (zero network calls).
public struct FaqView: View {
    private static let qqGroupNumber = "1137453860"
    private static let qqGroupURLString = "https://qm.qq.com/q/VWUh0uEhKY"

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.openURL) private var openURL

    private let initialArticleId: String?
    private let initialCategory: String?

    @State private var bundle: OfflineFaqBundle = OfflineFaqCatalog.load()
    @State private var searchQuery: String = ""
    @State private var selectedCategoryId: String?
    @State private var expandedIds: Set<String> = []
    @State private var showQqGroupSheet: Bool = false

    public init(initialArticleId: String? = nil, initialCategory: String? = nil) {
        self.initialArticleId = initialArticleId
        self.initialCategory = initialCategory
    }

    private var filteredArticles: [OfflineFaqArticle] {
        OfflineFaqCatalog.filter(
            bundle: bundle,
            categoryId: selectedCategoryId,
            query: searchQuery
        )
    }

    public var body: some View {
        List {
            categoryFilterSection
            portalShortcutSection
            articlesSection
            qqFallbackSection
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .gokeRootScreen(background: .grouped)
        .gokeDetailScreen(title: "帮助与常见问题")
        .searchable(text: $searchQuery, prompt: "搜索校园网、导入、小组件或提醒...")
        .onAppear {
            if selectedCategoryId == nil, let initialCategory, !initialCategory.isEmpty {
                selectedCategoryId = initialCategory
            }
            if expandedIds.isEmpty {
                if let initialArticleId, !initialArticleId.isEmpty {
                    expandedIds.insert(initialArticleId)
                } else if let firstId = bundle.articles.first?.id {
                    expandedIds.insert(firstId)
                }
            }
        }
        .sheet(isPresented: $showQqGroupSheet) {
            qqGroupSheet
                .gokeSheet(detents: [.medium])
        }
    }

    @ViewBuilder
    private var categoryFilterSection: some View {
        if !bundle.categories.isEmpty {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        categoryChip(title: "全部", categoryId: nil)
                        ForEach(bundle.categories) { category in
                            categoryChip(title: category.title, categoryId: category.id)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }
        }
    }

    private func categoryChip(title: String, categoryId: String?) -> some View {
        let isSelected = selectedCategoryId == categoryId
        return Button {
            selectedCategoryId = (selectedCategoryId == categoryId) ? nil : categoryId
        } label: {
            Text(title)
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? .white : .primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Capsule(style: .continuous)
                        .fill(isSelected ? theme.accent : Color.secondary.opacity(0.14))
                )
        }
        .buttonStyle(.plain)
    }

    private var portalShortcutSection: some View {
        Section {
            Button {
                container.portalReachability.requestAutoCheckOnNextOpen()
                router.push(.reliability)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "network.badge.shield.half.filled")
                        .font(.title3)
                        .foregroundStyle(theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("前往校园网连通性自检")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Text("实时检测统一认证与教务系统 DNS 和 HTTPS 状态")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
            .tint(.primary)
        }
    }

    private var articlesSection: some View {
        Section("离线常见问题") {
            if filteredArticles.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("未找到匹配的常见问题")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Text("换个关键词试试，或运行校园网连通性自检")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } else {
                ForEach(filteredArticles) { article in
                    OfflineFaqAccordionRow(
                        article: article,
                        isExpanded: Binding(
                            get: { expandedIds.contains(article.id) },
                            set: { isOpen in
                                if isOpen {
                                    expandedIds.insert(article.id)
                                } else {
                                    expandedIds.remove(article.id)
                                }
                            }
                        ),
                        onOpenPortalCheck: article.showPortalCheckShortcut
                            ? {
                                container.portalReachability.requestAutoCheckOnNextOpen()
                                router.push(.reliability)
                            }
                            : nil
                    )
                }
            }
        }
    }

    private var qqFallbackSection: some View {
        Section {
            Button {
                showQqGroupSheet = true
            } label: {
                LabeledContent {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                } label: {
                    Text("仍未解决？前往 QQ 交流群反馈")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(.primary)
        }
    }

    private var qqGroupSheet: some View {
        NavigationStack {
            List {
                Section("QQ 交流群") {
                    LabeledContent("群号") {
                        Text(Self.qqGroupNumber)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        #if canImport(UIKit)
                            UIPasteboard.general.string = Self.qqGroupNumber
                        #endif
                        actions.showToast(message: "已复制 QQ 群号")
                    } label: {
                        Label("复制群号", systemImage: "doc.on.doc")
                    }
                    if let url = URL(string: Self.qqGroupURLString) {
                        Button {
                            openURL(url)
                        } label: {
                            Label("一键加群", systemImage: "arrow.up.right.square")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("QQ 交流群")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showQqGroupSheet = false }
                }
            }
        }
    }
}

/// Reusable expandable FAQ accordion row shared by `FaqView` and `ReliabilityView`.
struct OfflineFaqAccordionRow: View {
    let article: OfflineFaqArticle
    @Binding var isExpanded: Bool
    let onOpenPortalCheck: (() -> Void)?

    @Environment(\.gokeTheme) private var theme

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                if !article.summary.isEmpty {
                    Text(article.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(article.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(index + 1).")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(theme.accent)
                        Text(step)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let onOpenPortalCheck {
                    HStack {
                        Spacer()
                        Button("校园网自检", action: onOpenPortalCheck)
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                            .tint(theme.accent)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 4)
        } label: {
            Text(article.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
        }
    }
}
