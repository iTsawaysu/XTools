import AppKit
import XToolsCore
import SwiftUI

@MainActor
final class EmojiToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "emoji-picker"

    static let key = ToolWorkspaceKey<EmojiToolWorkspaceModel>(toolID: toolID) { preferences in
        EmojiToolWorkspaceModel(preferences: preferences)
    }

    @Published var query = ""
    @Published var category = EmojiCatalog.groups.first?.name ?? ""
    @Published var toneIndex: Int {
        didSet { preferences.set(toneIndex, for: TextDevelopmentToolPreferenceKeys.emojiToneIndex) }
    }
    private let preferences: ToolPreferenceStore

    init(preferences: ToolPreferenceStore) {
        self.preferences = preferences
        toneIndex = preferences.value(for: TextDevelopmentToolPreferenceKeys.emojiToneIndex)
    }

    func clearSearch() {
        query = ""
    }
}

struct IndexEmojiPage: View {
    var body: some View {
        ToolWorkspaceHost(key: EmojiToolWorkspaceModel.key) { workspace, _ in
            IndexEmojiWorkspaceContent(workspace: workspace)
        }
    }
}

/// 保留分类快照和正在显示的查询。复制提示、焦点等界面变化无需重新搜索和构造字形。
@MainActor
final class EmojiDisplayCache {
    struct Display {
        let panelTitle: String
        let isSearching: Bool
        let isTruncated: Bool
        let showsSkinToneControl: Bool
        let isEmpty: Bool
        let snapshot: IndexEmojiCollectionSnapshot
    }

    private typealias Cached = (name: String, toneIndex: Int, display: Display)
    private var category: Cached?
    private var search: Cached?

    func display(query: String, category name: String, toneIndex: Int) -> Display {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let searching = !text.isEmpty
        let key = searching ? text : name
        if !searching { search = nil }
        if let cached = searching ? search : category, cached.name == key, cached.toneIndex == toneIndex {
            return cached.display
        }

        let tone = EmojiCatalog.skinTones[safe: toneIndex]?.scalar
        let group = searching ? nil : EmojiCatalog.groups.first { $0.name == name }
        let result = searching ? EmojiCatalog.search(matching: text, limit: 200) : nil
        let entries = result?.entries ?? group?.entries ?? []
        let snapshot: IndexEmojiCollectionSnapshot
        if let group, group.name == EmojiCatalog.specialSymbolGroupName {
            snapshot = .sectioned(sections: group.sections, tone: tone)
        } else {
            snapshot = .flat(entries: entries, tone: tone)
        }
        let display = Display(
            panelTitle: searching ? "搜索结果" : name,
            isSearching: searching,
            isTruncated: result?.isTruncated ?? false,
            showsSkinToneControl: entries.contains(where: \.skinToneCapable),
            isEmpty: entries.isEmpty,
            snapshot: snapshot
        )
        if searching { search = (key, toneIndex, display) }
        else { category = (key, toneIndex, display) }
        return display
    }
}

private struct IndexEmojiWorkspaceContent: View {
    @ObservedObject var workspace: EmojiToolWorkspaceModel
    @Environment(\.toolToastCenter) private var toastCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.toolInteractionIsLive) private var isLive

    private static let skinToneItems = EmojiCatalog.skinTones.enumerated().map { (String($0.offset), $0.element.label) }
    @State private var cache = EmojiDisplayCache()

    private var skinToneControl: some View {
        IndexSegmentedControl(
            items: Self.skinToneItems,
            selection: Binding(
                get: { String(workspace.toneIndex) },
                set: { workspace.toneIndex = Int($0) ?? 0 }
            ),
            density: .compact
        )
        .accessibilityLabel("Emoji 肤色")
    }

    var body: some View {
        let display = cache.display(query: workspace.query, category: workspace.category, toneIndex: workspace.toneIndex)

        IndexPage(
            "Emoji 与符号",
            subtitle: "\(EmojiCatalog.totalProducible) 个 Emoji（含肤色变体） · \(EmojiCatalog.specialSymbolCount) 个特殊符号。搜索关键词或选择分类，点击即复制。",
            workspaceSemantic: .queryListWorkspace
        ) {
            IndexActionBar {
                IndexSearchInput(
                    placeholder: "搜索 Emoji 或符号（如 right / 右 / 播放）…",
                    text: $workspace.query,
                    clearTitle: "清空 Emoji 搜索",
                    onClear: workspace.clearSearch
                )
                .frame(maxWidth: 360)
            }

            if !display.isSearching {
                IndexEmojiCategoryBar(selection: $workspace.category)
            }

            // SPEC §P6：emoji 网格在面板内部滚动，整页不滚。
            IndexPanel(display.panelTitle) {
                if display.isEmpty {
                    IndexEmptyState(
                        title: IndexEmptyStateCopy.noResults,
                        systemImage: "magnifyingglass",
                        message: "没有匹配的 Emoji 或符号"
                    )
                    .frame(maxWidth: .infinity, minHeight: 90)
                } else {
                    IndexEmojiCollectionView(
                        snapshot: display.snapshot,
                        scrollResetIdentity: workspace.category,
                        reduceMotion: reduceMotion,
                        onCopy: copyGlyph,
                        isLive: isLive
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } accessory: {
                panelAccessory(for: display)
            }
            .verticallyFilling()
        }
    }

    @ViewBuilder
    private func panelAccessory(for display: EmojiDisplayCache.Display) -> some View {
        HStack(spacing: 10) {
            if display.isTruncated {
                Text("仅展示前 200 个结果")
                    .font(ToolTypography.caption)
                    .foregroundStyle(ToolTheme.textSecondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            if display.showsSkinToneControl {
                skinToneControl
            }
        }
    }

    @MainActor
    private func copyGlyph(_ glyph: String) {
        guard IndexPasteboard.copyString(glyph) else {
            toastCenter?.show(ToolFeedbackCopy.clipboardWriteFailure, tone: .error)
            return
        }
        toastCenter?.show(ToolFeedbackCopy.copied(glyph: glyph), tone: .success)
    }
}

private struct IndexEmojiCategoryBar: View {
    @Binding var selection: String

    var body: some View {
        IndexFlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(EmojiCatalog.groups) { group in
                let active = group.name == selection
                IndexBadge(group.name, isSelected: active) {
                    selection = group.name
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
