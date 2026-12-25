import XToolsCore
import AppKit

@MainActor
final class HTTPStatusToolWorkspaceModel: ObservableModel {
    let objectWillChange = ChangeSignal()
    nonisolated static let toolID: ToolID = "http-status-codes"

    static let key = ToolWorkspaceKey<HTTPStatusToolWorkspaceModel>(toolID: toolID) { _ in
        HTTPStatusToolWorkspaceModel()
    }

    @ObservedState var query = ""
    @ObservedState var category = "全部"

    func clearSearch() {
        query = ""
    }
}

final class HTTPStatusPageController: ToolPageController, NSTableViewDataSource, NSTableViewDelegate {
    private let workspace: HTTPStatusToolWorkspaceModel
    private let search: ToolSearchView
    private let categories = ToolButtonStrip()
    private let table = NSTableView()
    private let results = HTTPResultsView()
    private lazy var panel = ToolPanelView("状态码（\(rows.count)）", content: results)
    private var rows: [HTTPStatusEntry] = []
    private var rowWidth: CGFloat = 0
    override var initialFocus: NSView? { search.field }
    override func didFocusField() { search.setFocused(true) }

    init(workspace: HTTPStatusToolWorkspaceModel) {
        self.workspace = workspace
        search = ToolSearchView("搜索状态码、名称或描述…", clearTitle: "清空状态码搜索") {
            workspace.query = $0
        }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("HTTP 状态码", subtitle: "查询 HTTP 状态码及其含义。", semantic: .queryListWorkspace)
        page.addSection(search, height: ToolMetrics.ControlHeight.field38 + 2)
        for name in HTTPStatusCatalog.categories {
            let button = ToolActionButton(name, style: .badge) { [workspace] in workspace.category = name }
            categories.addSubview(button)
        }
        page.addSection(categories, height: ToolMetrics.ControlHeight.icon24)
        page.addSection(panel)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.allowsColumnResizing = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: .init("status"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.setAccessibilityLabel("HTTP 状态码")
        results.scrollView.documentView = table
        results.onResize = { [weak self] width in
            guard let self, width > 0, self.rowWidth != width else { return }
            let initial = self.rowWidth == 0
            self.rowWidth = width
            self.table.tableColumns.first?.width = width
            if initial {
                self.table.reloadData()
            } else {
                self.table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: self.rows.indices))
            }
        }
        view = page
        workspace.$query.combineLatest(workspace.$category).sink { [weak self] query, category in
            self?.display(query: query, category: category)
        }.store(in: &observations)
    }

    private func display(query: String, category: String) {
        search.display(query)
        for case let button as ToolActionButton in categories.subviews {
            let selected = category == button.title
            button.state = selected ? .on : .off
            button.contentTintColor = selected ? ToolPalette.accentHover : ToolPalette.textSecondary
            button.setAccessibilitySelected(selected)
        }
        rows = HTTPStatusCatalog.entries(matching: query, category: category)
        panel.titleLabel.stringValue = "状态码（\(rows.count)）"
        results.showEmpty(rows.isEmpty)
        if rowWidth > 0 {
            table.reloadData()
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        HTTPRow.height(for: rows[row], width: rowWidth)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("http-status-row")
        let view = tableView.makeView(withIdentifier: identifier, owner: self) as? HTTPRow ?? HTTPRow()
        view.identifier = identifier
        view.display(rows[row]) { [weak self] value, button in
            self?.copyText(value, from: button)
        }
        return view
    }
}

private final class HTTPResultsView: ToolSurface {
    let scrollView = NSScrollView()
    var onResize: ((CGFloat) -> Void)?
    private let icon = NSImageView()
    private let title = NSTextField.toolLabel(IndexEmptyStateCopy.noResults, font: ToolFonts.sectionTitle)
    private let message = NSTextField.toolLabel("没有匹配的状态码", font: ToolFonts.body, color: ToolPalette.textSecondary)

    override init(frame: NSRect) {
        super.init(frame: frame)
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        icon.image = LucideIconRenderer.templateImage(symbol: "magnifyingglass", pointSize: ToolMetrics.IconSize.small)
        icon.symbolConfiguration = .init(pointSize: 24, weight: .regular)
        icon.contentTintColor = ToolPalette.textTertiary
        addSubview(scrollView)
        addSubview(icon)
        addSubview(title)
        addSubview(message)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func showEmpty(_ empty: Bool) {
        scrollView.isHidden = empty
        icon.isHidden = !empty
        title.isHidden = !empty
        message.isHidden = !empty
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        onResize?(scrollView.contentSize.width)
        icon.frame = CGRect(x: bounds.midX - 20, y: bounds.midY - 46, width: 40, height: 40)
        for (label, offset) in [(title, 6), (message, 28)] {
            let size = label.intrinsicContentSize
            label.frame = CGRect(origin: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY + CGFloat(offset)), size: size)
        }
    }
}

private final class HTTPRow: ToolSurface {
    private let code = NSTextField.toolLabel("", font: ToolFonts.monoValueMedium)
    private let name = NSTextField.toolLabel("", font: ToolFonts.monoValueMedium)
    private let meaning = NSTextField.toolLabel("", font: ToolFonts.compactBody, color: ToolPalette.textSecondary)
    private let detail = NSTextField(wrappingLabelWithString: "")
    private lazy var copyButton = ToolActionButton("复制", symbol: IndexActionSymbol.copy, style: .icon) { [weak self] in
        self?.copyStatus()
    }
    private var copy: ((String, ToolActionButton) -> Void)?
    private static let textInset: CGFloat = 68
    private static let trailing: CGFloat = 48

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        radius = ToolMetrics.CornerRadius.control
        detail.font = ToolFonts.caption()
        detail.textColor = ToolPalette.textSecondary
        detail.maximumNumberOfLines = 0
        for child in [code, name, meaning, detail, copyButton] { addSubview(child) }
        copyButton.onPark = { [weak self] in self?.fill = .clear }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ active: Bool) {
        guard !active || copyButton.isLive else { return }
        ToolMotion.AppKitPreset.applySurfaceTransition(to: layer, reduceMotion: false)
        fill = active ? ToolPalette.hoverFill : .clear
    }

    func display(_ row: HTTPStatusEntry, copy: @escaping (String, ToolActionButton) -> Void) {
        self.copy = copy
        fill = .clear
        code.stringValue = String(row.code)
        name.stringValue = row.name
        meaning.stringValue = row.meaning
        detail.stringValue = row.detail
        switch row.family {
        case 2: code.textColor = ToolPalette.success
        case 3: code.textColor = ToolPalette.warning
        case 4: code.textColor = ToolPalette.accent
        case 5: code.textColor = ToolPalette.error
        default: code.textColor = ToolPalette.textSecondary
        }
        copyButton.resetCopyFeedback()
        copyButton.setActionLabel("复制 \(code.stringValue) 状态码")
        copyButton.contentTintColor = ToolPalette.textSecondary
        needsLayout = true
    }

    private func copyStatus() {
        copy?("\(code.stringValue) \(name.stringValue) \(meaning.stringValue)\n\(detail.stringValue)", copyButton)
    }

    private static let captionFont = ToolFonts.caption()
    private static let captionAttributes: [NSAttributedString.Key: Any] = [.font: captionFont]
    private static let singleLineHeight: CGFloat = {
        let sample = HTTPStatusCatalog.entries.first.map { String($0.detail.prefix(1)) } ?? "A"
        return ceil((sample as NSString).size(withAttributes: captionAttributes).height)
    }()
    private static var cachedWidthBucket: Int = -1
    private static var cachedHeights: [Int: CGFloat] = [:]

    static func height(for row: HTTPStatusEntry, width: CGFloat) -> CGFloat {
        guard width > textInset + trailing else { return 52 }
        let bucket = Int(width.rounded())
        if bucket != cachedWidthBucket {
            cachedWidthBucket = bucket
            cachedHeights.removeAll(keepingCapacity: true)
        }
        if let cached = cachedHeights[row.code] {
            return cached
        }
        let size = NSSize(width: width - textInset - trailing, height: .greatestFiniteMagnitude)
        let box = (row.detail as NSString).boundingRect(with: size, options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                        attributes: captionAttributes)
        let line = max(1, singleLineHeight)
        let result = 38 + ceil(box.height / line) * line
        cachedHeights[row.code] = result
        return result
    }

    override func layout() {
        super.layout()
        let width = max(0, bounds.width - Self.textInset - Self.trailing)
        code.frame = CGRect(x: 12, y: 10, width: 48, height: 16)
        let nameWidth = min(ceil(name.intrinsicContentSize.width) + 4, width)
        name.frame = CGRect(x: Self.textInset - 2, y: 10, width: nameWidth, height: 16)
        meaning.frame = CGRect(x: name.frame.maxX + 4, y: 10, width: max(0, width - nameWidth - 8), height: 16)
        detail.frame = CGRect(x: Self.textInset - 2, y: 28, width: width + 4, height: max(0, bounds.height - 34))
        copyButton.frame = CGRect(x: bounds.width - 36, y: 10, width: 24, height: 24)
    }
}
