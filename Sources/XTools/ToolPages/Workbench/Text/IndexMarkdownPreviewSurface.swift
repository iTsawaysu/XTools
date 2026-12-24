import AppKit
import XToolsCore

/// 预览只消费 cmark 解析后的节点。图片授权以当前结果的精确字节和输入版本为界。
final class IndexMarkdownPreviewSurface: ToolSurface {
    private let placeholder: NSTextField
    private let scroll = NSScrollView()
    private let banner = ToolSurface()
    private let icon = NSImageView()
    private let notice = NSTextField.toolLabel("远程图片默认不会加载。", font: ToolFonts.caption(), color: ToolPalette.textSecondary)
    private lazy var authorize = ToolActionButton("加载远程图片", style: .quiet) { [weak self] in self?.authorizeImages() }
    private var scope = MarkdownRemoteImageAuthorizationScope(resultText: "", generation: 0)
    private let parser = MarkdownPreviewParser()
    private var parsed: MarkdownPreviewParseResult?
    private var parsing: Task<Void, Never>?
    private var authorization = MarkdownRemoteImageAuthorizationState()
    private var detection = MarkdownRemoteImageDetectionState()
    private var session: MarkdownRemoteImageSession?
    private let policy: MarkdownRemoteImagePolicy
    private let makeSession: () -> MarkdownRemoteImageSession
    private var live = false

    init(placeholder: String = IndexEmptyStateCopy.outputWillShowHere, accessibilityTitle: String = "输出",
         remoteImagePolicy: MarkdownRemoteImagePolicy = .publicHTTPAndHTTPS,
         makeSession: @escaping () -> MarkdownRemoteImageSession = { MarkdownRemoteImageSession() }) {
        self.placeholder = .toolLabel(placeholder, font: ToolFonts.body, color: ToolPalette.textTertiary)
        policy = remoteImagePolicy
        self.makeSession = makeSession
        super.init(frame: .zero)
        fill = ToolPalette.editorBackground
        stroke = .clear
        strokeWidth = 0
        radius = ToolMetrics.CornerRadius.field
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.setAccessibilityLabel(accessibilityTitle)
        scroll.isHidden = true
        addSubview(self.placeholder)
        addSubview(scroll)
        banner.fill = ToolPalette.accentSoft
        banner.stroke = .clear
        banner.strokeWidth = 0
        banner.radius = ToolMetrics.CornerRadius.control
        icon.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        icon.contentTintColor = ToolPalette.textSecondary
        icon.setAccessibilityElement(false)
        authorize.setActionLabel("加载当前 Markdown 结果中的远程图片")
        banner.addSubview(icon)
        banner.addSubview(notice)
        banner.addSubview(authorize)
        banner.isHidden = true
        addSubview(banner)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            revokeRemoteImages()
        } else if live && scroll.documentView == nil && parsing == nil {
            prepare()
        }
    }

    func setLive(_ live: Bool) {
        guard self.live != live else { return }
        self.live = live
        authorize.isEnabled = live
        if live {
            prepare()
        } else {
            revokeRemoteImages()
            removeDocument()
        }
    }

    func display(_ text: String, authorizationGeneration: Int) {
        let next = MarkdownRemoteImageAuthorizationScope(resultText: text, generation: authorizationGeneration)
        guard next != scope else {
            // 同一轮连续切回预览时，授权已同步撤销，输出模式的刷新可能被合并。
            if live && scroll.documentView == nil && parsing == nil { prepare() }
            return
        }
        revokeRemoteImages()
        removeDocument()
        scope = next
        if parsed?.identity != ExactUTF8Identity(text) { parsed = nil }
        prepare()
    }

    func revokeRemoteImages() {
        authorization.revoke()
        session?.cancel()
        session = nil
        if let document = scroll.documentView as? IndexMarkdownPreviewContent, document.hasAuthorizedImages {
            removeDocument()
        }
    }

    private func removeDocument() {
        parsing?.cancel()
        parsing = nil
        (scroll.documentView as? IndexMarkdownPreviewContent)?.cancelImages()
        scroll.documentView = nil
        banner.isHidden = true
    }

    private func prepare() {
        placeholder.isHidden = !scope.resultText.isEmpty
        scroll.isHidden = scope.resultText.isEmpty
        guard live, !scope.resultText.isEmpty else { return }
        parsing = Task { @MainActor [weak self, parser, scope, parsed] in
            let result: MarkdownPreviewParseResult?
            if let parsed { result = parsed } else { result = await parser.parse(scope.resultText) }
            guard let result, !Task.isCancelled, self?.scope == scope, self?.live == true else { return }
            self?.parsed = result
            self?.render(result.blocks)
            if self?.detection.beginDetection(for: scope) == true {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, self?.scope == scope else { return }
                self?.detection.publish(containsRemoteImages: result.containsRemoteImages, for: scope, currentScope: scope)
            }
            self?.updateBanner()
        }
    }

    private func authorizeImages() {
        guard live, window != nil, !isHiddenOrHasHiddenAncestor, !banner.isHidden,
              detection.containsRemoteImages(for: scope), let parsed,
              parsed.identity == ExactUTF8Identity(scope.resultText) else { return }
        session?.cancel()
        session = makeSession()
        authorization.authorize(scope)
        updateBanner()
        render(parsed.blocks)
    }

    private func updateBanner() {
        banner.isHidden = !live || !detection.containsRemoteImages(for: scope) || authorization.isAuthorized(for: scope)
        needsLayout = true
    }

    private func render(_ blocks: [MarkdownBlock]) {
        let allowed = live && authorization.isAuthorized(for: scope) && session?.isCancelled == false
        let document = IndexMarkdownPreviewContent(
            blocks: blocks,
            imageProvider: .init(authorized: allowed, policy: policy, session: session),
            inlineImageProvider: .init(authorized: allowed, policy: policy, session: session)
        )
        document.onHeightChange = { [weak self] in self?.needsLayout = true }
        (scroll.documentView as? IndexMarkdownPreviewContent)?.cancelImages()
        scroll.documentView = document
        needsLayout = true
    }

    override func layout() {
        super.layout()
        placeholder.frame = NSRect(x: 12, y: 12, width: max(0, bounds.width - 24), height: placeholder.intrinsicContentSize.height)
        let size = authorize.intrinsicContentSize
        banner.frame = NSRect(x: 0, y: 0, width: bounds.width, height: size.height + 16)
        icon.frame = NSRect(x: 12, y: banner.bounds.midY - 7, width: 14, height: 14)
        authorize.frame = NSRect(origin: NSPoint(x: banner.bounds.width - 12 - size.width, y: 8), size: size)
        notice.frame = NSRect(x: 34, y: banner.bounds.midY - 9, width: max(0, authorize.frame.minX - 42), height: 18)
        let y = banner.isHidden ? 0 : banner.frame.maxY + 8
        scroll.frame = NSRect(x: 0, y: y, width: bounds.width, height: max(0, bounds.height - y))
        guard let document = scroll.documentView as? IndexMarkdownPreviewContent, scroll.contentSize.width > 0 else { return }
        document.fit(to: scroll.contentSize)
    }
}

struct MarkdownPreviewParseResult: Sendable {
    let identity: ExactUTF8Identity
    let blocks: [MarkdownBlock]
    let containsRemoteImages: Bool
}

/// cmark finishes a document synchronously. Serialize the work so obsolete
/// results cannot pile up while a newer draft waits.
actor MarkdownPreviewParser {
    func parse(_ text: String) -> MarkdownPreviewParseResult? {
        guard !Task.isCancelled else { return nil }
        let blocks = MarkdownDocument.parse(text)
        guard !Task.isCancelled else { return nil }
        return MarkdownPreviewParseResult(
            identity: ExactUTF8Identity(text),
            blocks: blocks,
            containsRemoteImages: MarkdownRemoteImageDetector.containsRemoteImage(in: text, cachedBlocks: blocks)
        )
    }
}

struct MarkdownRemoteImageAuthorizationScope: Hashable, Sendable {
    let resultText: String
    let generation: Int

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.generation == rhs.generation && lhs.resultText.utf8.elementsEqual(rhs.resultText.utf8)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(generation)
        let combined: Void? = resultText.utf8.withContiguousStorageIfAvailable {
            hasher.combine(bytes: UnsafeRawBufferPointer($0))
        }
        if combined == nil {
            Data(resultText.utf8).withUnsafeBytes { hasher.combine(bytes: $0) }
        }
    }
}

/// A bounded one-result cache for the parser-backed remote-image scan. The
/// current scope gates publication so cancelled work cannot reveal an
/// authorization action for an obsolete Markdown result.
struct MarkdownRemoteImageDetectionState: Equatable {
    private var detectedScope: MarkdownRemoteImageAuthorizationScope?
    private var detectedValue: Bool?

    mutating func beginDetection(for scope: MarkdownRemoteImageAuthorizationScope) -> Bool {
        guard detectedScope != scope || detectedValue == nil else { return false }
        detectedScope = scope
        detectedValue = nil
        return true
    }

    mutating func publish(
        containsRemoteImages: Bool,
        for scope: MarkdownRemoteImageAuthorizationScope,
        currentScope: MarkdownRemoteImageAuthorizationScope
    ) {
        guard scope == currentScope, detectedScope == scope else { return }
        detectedValue = containsRemoteImages
    }

    func containsRemoteImages(for scope: MarkdownRemoteImageAuthorizationScope) -> Bool {
        detectedScope == scope && detectedValue == true
    }
}

struct MarkdownRemoteImageAuthorizationState: Equatable {
    private var authorizedScope: MarkdownRemoteImageAuthorizationScope?

    mutating func authorize(_ scope: MarkdownRemoteImageAuthorizationScope) {
        authorizedScope = scope
    }

    mutating func revoke() {
        authorizedScope = nil
    }

    func isAuthorized(for scope: MarkdownRemoteImageAuthorizationScope) -> Bool {
        authorizedScope == scope
    }
}

struct MarkdownRemoteImagePolicy: Sendable {
    typealias Evaluator = @Sendable (URL) -> Bool

    private let evaluator: Evaluator

    init(allows: @escaping Evaluator) {
        self.evaluator = allows
    }

    func allows(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty,
              HTMLToMarkdownURLFetchService.isValidHost(host),
              URLFetchHostPolicy.evaluate(host: host) == .allow else {
            return false
        }
        return evaluator(url)
    }

    static let publicHTTPAndHTTPS = Self { _ in true }
    static let httpAndHTTPSOnly = publicHTTPAndHTTPS
}

enum MarkdownRemoteImageDetector {
    static let maximumSourceByteCount = 5 * 1024 * 1024

    /// 与预览的加载行为严格对齐：只有 Markdown 语法的图片（含引用式，解析期
    /// 已由 cmark 解析为 image 节点）会经图片出口加载；原始 HTML（`<img>`）在
    /// 预览中按纯文本渲染，因此不算可加载图片。直接遍历 GFM AST 判定。
    static func containsRemoteImage(in markdown: String, cachedBlocks: [MarkdownBlock]? = nil) -> Bool {
        guard !markdown.isEmpty,
              markdown.utf8.count <= maximumSourceByteCount else {
            return false
        }
        return (cachedBlocks ?? MarkdownDocument.parse(markdown)).contains { $0.containsLoadableRemoteImage }
    }
}

private extension MarkdownBlock {
    var containsLoadableRemoteImage: Bool {
        switch self {
        case .paragraph(let content), .heading(_, let content):
            return content.contains { $0.containsLoadableRemoteImage }
        case .blockquote(let children):
            return children.contains { $0.containsLoadableRemoteImage }
        case .bulletedList(_, let items), .numberedList(_, _, let items):
            return items.contains { $0.children.contains { $0.containsLoadableRemoteImage } }
        case .taskList(_, let items):
            return items.contains { $0.children.contains { $0.containsLoadableRemoteImage } }
        case .table(_, let rows):
            return rows.contains { row in
                row.cells.contains { $0.content.contains { $0.containsLoadableRemoteImage } }
            }
        case .codeBlock, .htmlBlock, .thematicBreak:
            return false
        }
    }
}

private extension MarkdownInline {
    var containsLoadableRemoteImage: Bool {
        switch self {
        case .image(let source, _):
            return Self.isLoadableRemoteURL(source)
        case .link(_, let children), .emphasis(let children), .strong(let children),
            .strikethrough(let children):
            return children.contains { $0.containsLoadableRemoteImage }
        case .text, .softBreak, .lineBreak, .code, .html:
            return false
        }
    }

    private static func isLoadableRemoteURL(_ source: String) -> Bool {
        guard let url = URL(string: source),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else {
            return false
        }
        return true
    }
}

@MainActor
struct MarkdownPreviewImageProvider {
    typealias Loader = (URL) -> MarkdownRemoteImageView
    let authorized: Bool
    let policy: MarkdownRemoteImagePolicy
    let loader: Loader

    init(authorized: Bool, policy: MarkdownRemoteImagePolicy, session: MarkdownRemoteImageSession? = nil, loader: Loader? = nil) {
        self.authorized = authorized
        self.policy = policy
        self.loader = loader ?? { MarkdownRemoteImageView(url: $0, session: session) }
    }

    static var unavailable: Self { .init(authorized: false, policy: .httpAndHTTPSOnly) }

    func makeImage(url: URL?) -> MarkdownRemoteImageView {
        let decision = url.map {
            MarkdownRemoteImageLoadDecision(authorized: authorized, url: $0, policy: policy)
        } ?? .deniedByPolicy
        if let url, decision == .load { return loader(url) }
        return MarkdownRemoteImageView(message: decision.statusText ?? "图片地址未获准加载。")
    }
}

@MainActor
struct MarkdownPreviewInlineImageProvider {
    typealias Loader = @MainActor (URL, String) async throws -> NSImage

    let authorized: Bool
    let policy: MarkdownRemoteImagePolicy
    let loader: Loader

    init(
        authorized: Bool,
        policy: MarkdownRemoteImagePolicy,
        session: MarkdownRemoteImageSession? = nil,
        loader: Loader? = nil
    ) {
        self.authorized = authorized
        self.policy = policy
        self.loader = loader ?? { url, label in
            guard let session else { throw CancellationError() }
            let image = try await session.image(for: url)
            try Task.checkCancellation()
            guard !session.isCancelled else { throw CancellationError() }
            let result = NSImage(cgImage: image.image, size: .zero)
            result.accessibilityDescription = label
            return result
        }
    }

    /// 缺省出口：未授权占位；正常链路由 Surface 注入当前会话的出口。
    static var unavailable: Self {
        .init(authorized: false, policy: .httpAndHTTPSOnly)
    }

    func image(with url: URL, label: String) async throws -> NSImage {
        switch MarkdownRemoteImageLoadDecision(authorized: authorized, url: url, policy: policy) {
        case .blockedUntilExplicitAction:
            return blockedImage(accessibilityDescription: "远程图片未加载")
        case .deniedByPolicy:
            return blockedImage(accessibilityDescription: "图片地址未获准加载")
        case .load:
            do {
                return try await loader(url, label)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let message = (error as? MarkdownRemoteImageError)?.message
                    ?? MarkdownRemoteImageError.requestFailed.message
                return blockedImage(accessibilityDescription: message)
            }
        }
    }

    private func blockedImage(accessibilityDescription: String) -> NSImage {
        let image = NSImage(
            systemSymbolName: "nosign",
            accessibilityDescription: accessibilityDescription
        ) ?? NSImage()
        return image
    }
}

enum MarkdownRemoteImageLoadDecision: Equatable {
    case blockedUntilExplicitAction
    case deniedByPolicy
    case load

    init(authorized: Bool, url: URL, policy: MarkdownRemoteImagePolicy) {
        if !authorized {
            self = .blockedUntilExplicitAction
        } else if policy.allows(url) {
            self = .load
        } else {
            self = .deniedByPolicy
        }
    }

    var statusText: String? {
        switch self {
        case .blockedUntilExplicitAction:
            return "远程图片未加载。"
        case .deniedByPolicy:
            return "图片地址未获准加载。"
        case .load:
            return nil
        }
    }
}
