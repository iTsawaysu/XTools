import AppKit
import XToolsCore

final class FaviconContent: ImageWorkflowContent {
    private let session: FaviconOutputSetSession
    private let count = ImageInspectorFactRow()
    private let bytes = ImageInspectorFactRow()
    private let busy = ToolResultStatus()
    private let package = FaviconPackageView()

    init(owner: ToolPageController, session: FaviconOutputSetSession) {
        self.session = session
        super.init(owner: owner, empty: "选择图片开始生成 Favicon", title: "Favicon 设置",
                   replace: "更换 Favicon 源图片", clear: "清除当前 Favicon 图片")
        inspector.settings.isHidden = true
        inspector.output.append(count, height: 22)
        inspector.output.append(bytes, height: 22)
        busy.setAccessibilityLabel("正在生成 Favicon 部署包")
        package.owner = owner
        package.onSave = { [weak self] in self?.saveArtifact($0) }
        observe(session)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func select() {
        guard let owner else { return }
        session.selectImage(filePanel: owner.fileInputPanelClient)
    }

    override func receive(_ urls: [URL]) {
        if let url = urls.first { session.receiveImageURL(url) }
    }

    override func reject() { session.rejectImageInput(SingleFileDropResolver.multipleFilesDiagnostic) }
    override func clear() { session.reset() }

    override func save() {
        guard let owner, let total = session.package?.saveableArtifacts.count else { return }
        Task { @MainActor [session] in
            let outcome = await session.savePackage(filePanel: owner.fileInputPanelClient, outputPanel: owner.fileOutputPanelClient)
            ImageSaveOutcomeToasts.presentCountedOutput(outcome, savedCount: total, successNoun: "部署文件",
                                                        partialNoun: "个部署文件", toastCenter: owner.toastCenter)
        }
    }

    private func saveArtifact(_ id: FaviconArtifactID) {
        guard let owner, isLive else { return }
        Task { @MainActor [session] in
            let outcome = await session.saveArtifact(id, filePanel: owner.fileInputPanelClient, outputPanel: owner.fileOutputPanelClient)
            ImageSaveOutcomeToasts.presentSingleOutput(outcome, fileName: id.rawValue, toastCenter: owner.toastCenter)
        }
    }

    override func refresh() {
        let metadata = session.source?.metadata
        display(name: session.sourceURL?.lastPathComponent, summary: metadata.map(ImageOutputPresentation.sourceSummary) ?? "—",
                format: metadata?.format?.displayName, busy: session.isProcessing, error: session.error, title: "Favicon 部署包")
        let files = session.package?.saveableArtifacts
        count.display("部署文件", files.map { "\($0.count) 个" } ?? "—")
        bytes.display("总大小", files.map { ByteSizeFormatter.format(bytes: $0.reduce(0) { $0 + $1.data.count }) } ?? "—")
        inspector.update(title: session.isSaving ? "正在保存…" : "全部保存",
                         help: session.isSaving ? "正在保存全部 Favicon 部署文件" : "保存全部五个 Favicon 部署文件",
                         enabled: session.package != nil && !session.isSaving && !session.isProcessing)
        package.display(session.package, warning: session.sourceWarning, saving: session.isSaving)
        busy.display(session.isProcessing ? "正在生成部署包…" : "", busy: session.isProcessing)
        if session.package != nil { stage.content = package }
        else { stage.content = session.isProcessing ? busy : nil }
    }
}

private final class FaviconPackageView: ToolSurface {
    weak var owner: ToolPageController?
    var onSave: ((FaviconArtifactID) -> Void)?
    private let scroll = NSScrollView()
    private let column = ImageColumn()
    private var current: FaviconPackage?
    private var rows = [FaviconArtifactRow]()
    private var expanded = false
    private weak var disclosure: ToolActionButton?

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = ToolPalette.editorBackground
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = column
        addSubview(scroll)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ package: FaviconPackage?, warning: String?, saving: Bool) {
        if current != package {
            current = package
            column.clearRows()
            rows.removeAll()
            if let package { build(package, warning: warning) }
            needsLayout = true
        }
        for row in rows { row.setSaving(saving) }
    }

    private func build(_ package: FaviconPackage, warning: String?) {
        if let warning {
            let label = column.label(warning, color: ToolPalette.warning, wraps: true)
            label.setAccessibilityLabel("Favicon 外观检查提示")
            label.setAccessibilityValue(warning)
        }
        let largest = package.iconPreviews.map(\.size).max() ?? 180
        if let icon = package.icon(size: largest), let image = NSImage(data: icon.data) {
            let hero = IndexImagePreviewStage()
            hero.maximumWidth = 96
            hero.maximumHeight = 96
            hero.display(image, label: "Favicon 图标预览", value: "", placeholder: "", motion: .immediate)
            column.append(hero, height: 110)
        }
        for artifact in package.artifacts {
            let image = artifact.previewSizes.max().flatMap { package.icon(size: $0) }.flatMap { NSImage(data: $0.data) }
            let id = artifact.id
            let row = FaviconArtifactRow(artifact: artifact, preview: image) { [weak self] in self?.onSave?(id) }
            rows.append(row)
            column.append(row, height: 50)
        }
        appendCode("HTML 引用片段（假设文件位于站点根目录）", text: package.htmlSnippet,
                   copyTitle: "复制 Favicon HTML 引用片段", to: column)
        let manifest = ImageColumn()
        let button = ToolActionButton("site.webmanifest 内容", symbol: "chevron.right", style: .quiet) {
            [weak self, weak manifest] in
            guard let self, let manifest else { return }
            expanded.toggle()
            disclosure?.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
            disclosure?.setAccessibilityExpanded(expanded)
            manifest.isHidden = !expanded
            needsLayout = true
        }
        disclosure = button
        button.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
        button.setAccessibilityExpanded(expanded)
        column.append(button, height: 28)
        column.append(manifest)
        manifest.isHidden = !expanded
        let text = package.artifact(.siteWebManifest).map { String(decoding: $0.data, as: UTF8.self) } ?? ""
        appendCode("site.webmanifest", text: text, copyTitle: "复制 site.webmanifest 内容", to: manifest)
        manifest.label("该 manifest 只声明图标资源，不包含应用名称、启动地址等完整 PWA 安装配置。", wraps: true)
    }

    private func appendCode(_ title: String, text: String, copyTitle: String, to column: ImageColumn) {
        column.append(FaviconCodeHeader(title, copyTitle: copyTitle, text: text, owner: owner), height: 24)
        let label = ToolResultLabel(wrappingLabelWithString: text)
        label.isSelectable = true
        label.font = ToolFonts.monoCaption
        label.textColor = ToolPalette.textPrimary
        label.lineBreakMode = .byCharWrapping
        label.setAccessibilityLabel(title == "site.webmanifest" ? "site.webmanifest 内容" : title)
        label.setAccessibilityValue(text)
        column.append(label)
    }

    override func layout() {
        super.layout()
        let viewport = bounds.insetBy(dx: 12, dy: 12)
        scroll.frame = viewport.isNull ? .zero : viewport
        let width = max(0, scroll.contentSize.width)
        column.frame = CGRect(x: 0, y: 0, width: width, height: column.arrange(width))
    }
}

private final class FaviconCodeHeader: ToolSurface {
    private let label: NSTextField
    private let text: String
    private let copyTitle: String
    private weak var owner: ToolPageController?
    private lazy var button: ToolActionButton = ToolActionButton(copyTitle, symbol: IndexActionSymbol.copy, style: .icon) {
        [weak self] in
        guard let self else { return }
        owner?.copyText(text, from: button)
    }

    init(_ title: String, copyTitle: String, text: String, owner: ToolPageController?) {
        label = .toolLabel(title, font: ToolFonts.label)
        self.text = text
        self.copyTitle = copyTitle
        self.owner = owner
        super.init(frame: .zero)
        addSubview(label)
        addSubview(button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        label.frame = CGRect(x: 0, y: 4, width: max(0, bounds.width - 32), height: 18)
        button.frame = CGRect(x: bounds.width - 24, y: 0, width: 24, height: 24)
    }
}

private final class FaviconArtifactRow: ToolSurface {
    private let preview = NSImageView()
    private let fileName: String
    private let title: NSTextField
    private let detail: NSTextField
    private let button: ToolActionButton

    init(artifact: FaviconArtifact, preview: NSImage?, save: @escaping () -> Void) {
        fileName = artifact.filename
        title = .toolLabel(artifact.filename, font: ToolFonts.bodyMedium())
        detail = .toolLabel("\(artifact.purpose) · \(artifact.details)", font: ToolFonts.caption(), color: ToolPalette.textSecondary)
        button = ToolActionButton("保存 \(artifact.filename)", symbol: IndexActionSymbol.save, style: .icon, action: save)
        super.init(frame: .zero)
        fill = ToolPalette.panelBackground
        radius = ToolMetrics.CornerRadius.field
        self.preview.image = preview
        self.preview.imageScaling = .scaleProportionallyUpOrDown
        self.preview.setAccessibilityElement(false)
        detail.toolTip = detail.stringValue
        [self.preview, title, detail, button].forEach { addSubview($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setSaving(_ saving: Bool) {
        button.isEnabled = !saving
        button.setActionLabel(saving ? "正在保存 \(fileName)" : "保存 \(fileName)")
    }

    override func layout() {
        super.layout()
        let x: CGFloat = preview.image == nil ? 10 : 44
        preview.frame = CGRect(x: 10, y: 13, width: 24, height: 24)
        title.frame = CGRect(x: x, y: 7, width: max(0, bounds.width - x - 42), height: 18)
        detail.frame = CGRect(x: x, y: 27, width: max(0, bounds.width - x - 42), height: 16)
        button.frame = CGRect(x: bounds.width - 34, y: 13, width: 24, height: 24)
    }
}
