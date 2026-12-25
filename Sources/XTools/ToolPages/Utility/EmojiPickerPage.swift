import AppKit
import XToolsCore

@MainActor
final class EmojiToolWorkspaceModel: ObservableModel {
    let objectWillChange = ChangeSignal()
    nonisolated static let toolID: ToolID = "emoji-picker"

    static let key = ToolWorkspaceKey<EmojiToolWorkspaceModel>(toolID: toolID) { preferences in
        EmojiToolWorkspaceModel(preferences: preferences)
    }

    @ObservedState var query = ""
    @ObservedState var category = EmojiCatalog.mappedBinaryCatalog?.groupName(at: 0) ?? EmojiCatalog.groups.first?.name ?? ""
    @ObservedState var toneIndex: Int {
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

    func clear() {
        category = nil
        search = nil
    }

    func display(query: String, category name: String, toneIndex: Int) -> Display {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let searching = !text.isEmpty
        let key = searching ? text : name
        if !searching { search = nil }
        if let cached = searching ? search : category, cached.name == key, cached.toneIndex == toneIndex {
            return cached.display
        }

        let tone = EmojiCatalog.skinTones[safe: toneIndex]?.scalar
        let result = searching ? EmojiCatalog.search(matching: text, limit: 200) : nil
        let entries: [EmojiEntry]
        let snapshot: IndexEmojiCollectionSnapshot
        if searching {
            entries = result?.entries ?? []
            snapshot = .flat(entries: entries, tone: tone)
        } else if let mapped = EmojiCatalog.mappedBinaryCatalog,
                  let groupIdx = (0..<mapped.groupCount).first(where: { mapped.groupName(at: $0) == name }) {
            // Zero-copy targeted decode: NEVER materialize all 2,166 entries, including "特殊符号" sections!
            let range = mapped.groupEntryRange(at: groupIdx)
            var sliced: [EmojiEntry] = []
            sliced.reserveCapacity(range.count)
            for i in range {
                if let e = mapped.entry(at: i) { sliced.append(e) }
            }
            entries = sliced
            if name == EmojiCatalog.specialSymbolGroupName {
                let sections = mapped.groupSections(at: groupIdx)
                snapshot = .sectioned(sections: sections, tone: tone)
            } else {
                snapshot = .flat(entries: entries, tone: tone)
            }
        } else if name == EmojiCatalog.specialSymbolGroupName,
                  let group = EmojiCatalog.groups.first(where: { $0.name == name }) {
            entries = group.entries
            snapshot = .sectioned(sections: group.sections, tone: tone)
        } else {
            let group = EmojiCatalog.groups.first { $0.name == name }
            entries = group?.entries ?? []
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

final class EmojiPageController: ToolPageController {
    private let workspace: EmojiToolWorkspaceModel
    private let cache = EmojiDisplayCache()
    private let filters: EmojiFilters
    private let options: EmojiOptions
    private lazy var collection = IndexEmojiCollectionView.Coordinator(onCopy: { [weak self] glyph in
        self?.copyGlyph(glyph)
    })
    private lazy var results = EmojiResults(grid: collection.makeScrollView())
    private lazy var panel = ToolPanelView("", content: results, accessory: options)

    init(workspace: EmojiToolWorkspaceModel) {
        self.workspace = workspace
        filters = EmojiFilters(workspace: workspace)
        options = EmojiOptions(workspace: workspace)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView(
            "Emoji 与符号",
            subtitle: "\(EmojiCatalog.totalProducible) 个 Emoji（含肤色变体） · \(EmojiCatalog.specialSymbolCount) 个特殊符号。搜索关键词或选择分类，点击即复制。",
            semantic: .queryListWorkspace
        )
        page.addSection(filters, heightForWidth: filters.height(for:))
        page.addSection(panel)
        view = page
        workspace.$query.combineLatest(workspace.$category, workspace.$toneIndex)
            .sink { [weak self] query, category, tone in
                self?.display(query: query, category: category, tone: tone)
            }.store(in: &observations)
    }

    override func setEntryGeneration(_ generation: Int) {
        super.setEntryGeneration(generation)
        guard isViewLoaded else { return }
        if generation == 0 {
            cache.clear()
        }
        collection.setInteraction(in: results.grid, isLive: generation > 0, reduceMotion: reduceMotion)
    }

    private func display(query: String, category: String, tone: Int) {
        let display = cache.display(query: query, category: category, toneIndex: tone)
        filters.display(query: query, category: category, searching: display.isSearching)
        panel.titleLabel.stringValue = display.panelTitle
        options.display(display, tone: tone, reduceMotion: reduceMotion || entryGeneration == 0)
        panel.needsLayout = true
        results.grid.isHidden = display.isEmpty
        results.empty.isHidden = !display.isEmpty
        collection.update(scrollView: results.grid, snapshot: display.snapshot, scrollResetIdentity: category,
                          reduceMotion: reduceMotion, isLive: entryGeneration > 0)
    }

    private func copyGlyph(_ glyph: String) {
        guard entryGeneration > 0, !glyph.isEmpty, results.grid.window != nil else { return }
        guard IndexPasteboard.copyString(glyph, to: pasteboard) else {
            toastCenter?.show(ToolFeedbackCopy.clipboardWriteFailure, tone: .error)
            return
        }
        toastCenter?.show(ToolFeedbackCopy.copied(glyph: glyph), tone: .success)
    }
}

private final class EmojiFilters: ToolSurface {
    private let search: ToolSearchView
    private let categories: [ToolActionButton]
    private var searching = false

    init(workspace: EmojiToolWorkspaceModel) {
        search = ToolSearchView("搜索 Emoji 或符号（如 right / 右 / 播放）…",
                                clearTitle: "清空 Emoji 搜索", maxWidth: 360) { workspace.query = $0 }
        let groupNames: [String]
        if let mapped = EmojiCatalog.mappedBinaryCatalog {
            groupNames = (0..<mapped.groupCount).map { mapped.groupName(at: $0) }
        } else {
            groupNames = EmojiCatalog.groups.map(\.name)
        }
        categories = groupNames.map { name in
            return ToolActionButton(name, style: .badge) { workspace.category = name }
        }
        super.init(frame: .zero)
        addSubview(search)
        for category in categories { addSubview(category) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(query: String, category: String, searching: Bool) {
        search.display(query)
        if self.searching != searching {
            self.searching = searching
            superview?.needsLayout = true
        }
        for button in categories {
            button.isHidden = searching
            let selected = button.title == category
            button.state = selected ? .on : .off
            button.setAccessibilitySelected(selected)
        }
    }

    func height(for width: CGFloat) -> CGFloat {
        let fieldHeight = ToolMetrics.ControlHeight.field38 + 2
        search.frame = CGRect(x: 0, y: 0, width: width, height: fieldHeight)
        guard !searching else { return fieldHeight }
        var x: CGFloat = 0
        var y = fieldHeight + IndexPageChrome.standard.sectionSpacing
        for button in categories {
            let size = button.intrinsicContentSize
            if x > 0, x + size.width > width {
                x = 0
                y += size.height + 6
            }
            button.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
            x += size.width + 6
        }
        return y + ToolMetrics.ControlHeight.icon24
    }
}

private final class EmojiOptions: ToolSurface {
    private let limit = NSTextField.toolLabel("仅展示前 200 个结果", font: ToolFonts.caption(), color: ToolPalette.textSecondary)
    private let tones: NumberConversionOptions

    init(workspace: EmojiToolWorkspaceModel) {
        let items = EmojiCatalog.skinTones.enumerated().map { (String($0.offset), $0.element.label) }
        tones = NumberConversionOptions(items: items, compact: true, accessibilityLabel: "Emoji 肤色") { id in
            if let tone = Int(id) { workspace.toneIndex = tone }
        }
        super.init(frame: .zero)
        addSubview(limit)
        addSubview(tones)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ display: EmojiDisplayCache.Display, tone: Int, reduceMotion: Bool) {
        limit.isHidden = !display.isTruncated
        tones.isHidden = !display.showsSkinToneControl
        tones.select(String(tone), reduceMotion: reduceMotion)
        let size = limit.intrinsicContentSize
        let tray = tones.intrinsicContentSize
        limit.frame = NSRect(x: 0, y: (tray.height - size.height) / 2, width: size.width, height: size.height)
        tones.frame = NSRect(origin: NSPoint(x: limit.isHidden ? 0 : size.width + 10, y: 0), size: tray)
    }

    override var intrinsicContentSize: NSSize {
        if !tones.isHidden { return NSSize(width: tones.frame.maxX, height: tones.frame.height) }
        return NSSize(width: limit.isHidden ? 0 : limit.frame.width, height: tones.frame.height)
    }
}

private final class EmojiResults: ToolSurface {
    let grid: NSScrollView
    let empty = ToolResultStatus()

    init(grid: NSScrollView) {
        self.grid = grid
        super.init(frame: .zero)
        grid.setAccessibilityLabel("Emoji 与符号")
        empty.display("没有匹配的 Emoji 或符号", title: IndexEmptyStateCopy.noResults, icon: "magnifyingglass")
        addSubview(grid)
        addSubview(empty)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        grid.frame = bounds
        let height = empty.intrinsicContentSize.height
        empty.frame = NSRect(x: 0, y: max(0, bounds.midY - height / 2), width: bounds.width, height: height)
    }
}
