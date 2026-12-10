import AppKit
import SwiftUI

/// 过渡期由工具容器提供定位和进出场动画，横幅不参与工具页的布局。
struct SmartPasteSuggestionBanner: NSViewRepresentable {
    let suggestion: SmartPasteMonitor.Suggestion
    let onOpen: () -> Void
    let onDismiss: () -> Void

    func makeNSView(context: Context) -> SmartPasteSuggestionView {
        SmartPasteSuggestionView(floating: true)
    }

    func updateNSView(_ view: SmartPasteSuggestionView, context: Context) {
        view.update(suggestion, onOpen: onOpen, onDismiss: onDismiss)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SmartPasteSuggestionView, context: Context) -> CGSize? {
        let size = nsView.intrinsicContentSize
        return CGSize(width: min(proposal.width ?? size.width, size.width), height: size.height)
    }

    static func dismantleNSView(_ view: SmartPasteSuggestionView, coordinator: ()) {
        view.setLive(false)
    }
}

/// 工作台使用常驻内嵌建议，工具页使用悬浮建议。内容仅来自已经识别的路由。
final class SmartPasteSuggestionView: ToolSurface {
    private let floating: Bool
    private let lifetime: Duration
    private let icon = NSImageView()
    private let message = NSTextField.toolLabel("", font: ToolFonts.body)
    private let open = DashboardButton("")
    private lazy var close = ToolActionButton("忽略这个建议", symbol: "xmark", style: .icon) { [weak self] in
        guard let self, self.live else { return }
        self.dismiss()
    }
    private var suggestion: SmartPasteMonitor.Suggestion?
    private var onOpen: (() -> Void)?
    private var onDismiss: (() -> Void)?
    private var live = false
    private var hovering = false
    private var remaining: Duration
    private var deadline: ContinuousClock.Instant?
    private var timer: Task<Void, Never>?

    init(floating: Bool, lifetime: Duration = .seconds(12)) {
        self.floating = floating
        self.lifetime = lifetime
        remaining = lifetime
        super.init(frame: .zero)
        fill = floating ? ToolPalette.popoverBackground : ToolPalette.panelBackground
        stroke = ToolPalette.border
        radius = floating ? ToolMetrics.CornerRadius.modal : ToolMetrics.CornerRadius.field
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        icon.image = NSImage(systemSymbolName: "lightbulb", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: ToolMetrics.IconSize.medium, weight: .medium)
        icon.contentTintColor = ToolPalette.accent
        icon.setAccessibilityElement(false)
        addSubview(icon)
        addSubview(message)
        open.onPress = { [weak self] _ in self?.onOpen?() }
        open.setAccessibilityHelp("切换到该工具")
        addSubview(open)
        close.symbolConfiguration = .init(pointSize: ToolMetrics.IconSize.small, weight: .medium)
        close.contentTintColor = ToolPalette.textSecondary
        addSubview(close)
        if floating {
            wantsLayer = true
            let cast = NSShadow()
            cast.shadowColor = ToolPalette.subtleShadow
            cast.shadowBlurRadius = ToolTheme.Shadow.floating.radius
            cast.shadowOffset = NSSize(width: 0, height: -ToolTheme.Shadow.floating.y)
            shadow = cast
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                           owner: self, userInfo: nil))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(_ input: SmartPasteMonitor.Suggestion, onOpen: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.onOpen = onOpen
        self.onDismiss = onDismiss
        if input != suggestion {
            pause()
            remaining = lifetime
            suggestion = input
            message.stringValue = input.message
            open.title = "打开 \(input.toolTitle)"
            open.setAccessibilityLabel(open.title)
            setAccessibilityLabel("\(input.message)，可以打开\(input.toolTitle)")
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
        setLive(true)
    }

    func setLive(_ enabled: Bool) {
        live = enabled
        setAccessibilityHidden(!enabled)
        open.setLive(enabled)
        close.isEnabled = enabled
        close.toolTip = enabled ? close.accessibilityLabel() : nil
        if enabled {
            resume()
        } else {
            hovering = false
            pause()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            hovering = false
            pause()
        } else {
            resume()
        }
    }

    override var intrinsicContentSize: NSSize {
        let insets: CGFloat = floating ? 20 : 24
        let width = insets + 16 + message.intrinsicContentSize.width + open.intrinsicContentSize.width
            + close.intrinsicContentSize.width + 30
        return NSSize(width: width, height: ToolMetrics.ControlHeight.bar44)
    }

    override func layout() {
        super.layout()
        let y = bounds.midY
        icon.frame = NSRect(x: 12, y: y - 8, width: 16, height: 16)
        close.frame = NSRect(x: bounds.width - (floating ? 32 : 36), y: y - 12, width: 24, height: 24)
        let size = open.intrinsicContentSize
        open.frame = NSRect(x: close.frame.minX - 10 - size.width, y: y - size.height / 2, width: size.width, height: size.height)
        let height = message.intrinsicContentSize.height
        message.frame = NSRect(x: 36, y: y - height / 2, width: max(0, open.frame.minX - 44), height: height)
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        pause()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        resume()
    }

    private func pause() {
        guard let deadline else { return }
        remaining = ContinuousClock.now.duration(to: deadline)
        timer?.cancel()
        timer = nil
        self.deadline = nil
    }

    private func resume() {
        guard floating, live, !hovering, window != nil, timer == nil, suggestion != nil else { return }
        let end = ContinuousClock.now + remaining
        deadline = end
        timer = Task { @MainActor [weak self] in
            try? await Task.sleep(until: end, clock: .continuous)
            guard !Task.isCancelled, let self, self.live, self.window != nil else { return }
            self.dismiss()
        }
    }

    private func dismiss() {
        setLive(false)
        onDismiss?()
    }
}
