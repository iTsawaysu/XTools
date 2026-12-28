import AppKit

#if DEBUG
struct SidebarNavigationTrackDebugState: Equatable {
    let frameHeight: CGFloat
    let contentHeight: CGFloat
    let isHidden: Bool
    let isInteractionEnabled: Bool
    let acceptsPresentationSelection: Bool
    let isAccessibilityHidden: Bool
    let isHostedContentAccessibilityHidden: Bool
    let areHostedControlsEnabled: Bool
    let isHovered: Bool
}
#endif

@MainActor
final class SidebarNavigationTrackView: NSView {
    let trackID: String
    var groupID: String
    let kind: SidebarNavigationTrackKind
    private(set) var naturalContentHeight: CGFloat
    private(set) var interaction: SidebarNavigationTrackInteraction
    let hostedContentView: NSView
    var onActivateRow: (() -> Void)?
    var onActivateHeader: ((NSEvent) -> Void)?

    var row: SidebarNavigationRow? { hostedContentView as? SidebarNavigationRow }
    override var isFlipped: Bool { true }

    init(
        trackID: String,
        groupID: String,
        kind: SidebarNavigationTrackKind,
        naturalContentHeight: CGFloat,
        hostedContentView: NSView
    ) {
        self.trackID = trackID
        self.groupID = groupID
        self.kind = kind
        self.naturalContentHeight = naturalContentHeight
        self.hostedContentView = hostedContentView
        interaction = .finalized(targetExpanded: true)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        autoresizesSubviews = true
        setAccessibilityElement(false)
        addSubview(hostedContentView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override func layout() {
        super.layout()
        hostedContentView.frame = CGRect(
            x: 0,
            y: 0,
            width: bounds.width,
            height: naturalContentHeight
        )
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard interaction.isInteractionEnabled else { return nil }
        return super.hitTest(point)
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let document = superview as? SidebarNavigationDocumentView {
            updateControls(in: document)
        }
    }

    @discardableResult
    func update(groupID: String, naturalContentHeight: CGFloat) -> Bool {
        self.groupID = groupID
        guard self.naturalContentHeight != naturalContentHeight else {
            return false
        }
        self.naturalContentHeight = naturalContentHeight
        needsLayout = true
        return true
    }

    func activateRowIfOutsideFavoriteSlot(at point: NSPoint, event: NSEvent? = nil) -> Bool {
        guard onActivateRow != nil || onActivateHeader != nil, interaction.isInteractionEnabled else {
            return false
        }
        switch kind {
        case .tool:
            let favoriteSlotWidth: CGFloat = 24 + SidebarMetrics.toolRowHorizontalPadding
            guard point.x <= bounds.width - favoriteSlotWidth else {
                return false
            }
            onActivateRow?()
            return true
        case .header:
            if let event, let onActivateHeader {
                onActivateHeader(event)
            } else {
                onActivateRow?()
            }
            return true
        case .spacing:
            return false
        }
    }

    func applyInteraction(_ next: SidebarNavigationTrackInteraction) {
        guard next != interaction else { return }
        interaction = next
        setAccessibilityHidden(next.isAccessibilityHidden)
        hostedContentView.setAccessibilityHidden(next.isAccessibilityHidden)
        updateControls(in: superview as? SidebarNavigationDocumentView)
        isHidden = next.isHidden
    }

    func updateControls(in document: SidebarNavigationDocumentView?) {
        let enabled = interaction.areControlsEnabled && document?.isKeyboardNavigationEnabled != false
        applyControlsEnabled(enabled, to: hostedContentView)
    }

    var presentationFrame: CGRect? {
        guard let frame = layer?.presentation()?.frame,
              !frame.isEmpty
        else {
            return nil
        }
        return frame
    }

    #if DEBUG
    var debugState: SidebarNavigationTrackDebugState {
        SidebarNavigationTrackDebugState(
            frameHeight: frame.height,
            contentHeight: hostedContentView.frame.height,
            isHidden: isHidden,
            isInteractionEnabled: interaction.isInteractionEnabled,
            acceptsPresentationSelection: interaction.acceptsPresentationSelection,
            isAccessibilityHidden: interaction.isAccessibilityHidden,
            isHostedContentAccessibilityHidden: hostedContentView.isAccessibilityHidden(),
            areHostedControlsEnabled: controlsAreEnabled(in: hostedContentView),
            isHovered: row?.isHovered ?? false
        )
    }
    #endif

    private func applyControlsEnabled(_ isEnabled: Bool, to view: NSView) {
        (view as? NSControl)?.isEnabled = isEnabled
        for subview in view.subviews {
            applyControlsEnabled(isEnabled, to: subview)
        }
    }

    #if DEBUG
    private func controlsAreEnabled(in view: NSView) -> Bool {
        if let control = view as? NSControl, !control.isEnabled {
            return false
        }
        return view.subviews.allSatisfy(controlsAreEnabled(in:))
    }
    #endif
}

@MainActor
final class SidebarNavigationDocumentView: NSView {
    var onFrameSizeChange: (() -> Void)?
    var onMoveSelection: ((Int) -> Void)?
    var onActivateSelection: (() -> Void)?
    var onActivatePresentationSelection: ((NSPoint) -> Bool)?
    var onPointerLocationChange: ((CGPoint?) -> Void)?
    var isKeyboardNavigationEnabled = true {
        didSet {
            guard isKeyboardNavigationEnabled != oldValue else { return }
            if !isKeyboardNavigationEnabled, let window, let view = window.firstResponder as? NSView,
               view === self || view.isDescendant(of: self) {
                window.makeFirstResponder(nil)
            }
            for case let track as SidebarNavigationTrackView in subviews { track.updateControls(in: self) }
        }
    }

    private var pointerTrackingArea: NSTrackingArea?
    private var lastKnownPointerLocationInWindow: CGPoint?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isKeyboardNavigationEnabled }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        onFrameSizeChange?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onPointerLocationChange?(currentPointerLocation)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTrackingArea {
            removeTrackingArea(pointerTrackingArea)
        }

        let trackingArea = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(trackingArea)
        pointerTrackingArea = trackingArea
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        lastKnownPointerLocationInWindow = event.locationInWindow
        publishPointerLocation(from: event)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        lastKnownPointerLocationInWindow = event.locationInWindow
        publishPointerLocation(from: event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        lastKnownPointerLocationInWindow = nil
        onPointerLocationChange?(nil)
    }

    var currentPointerLocation: CGPoint? {
        guard let window, window.isKeyWindow else { return nil }
        let rawPoint = lastKnownPointerLocationInWindow ?? window.mouseLocationOutsideOfEventStream
        let point = convert(rawPoint, from: nil)
        return visibleRect.contains(point) ? point : nil
    }

    override func keyDown(with event: NSEvent) {
        guard isKeyboardNavigationEnabled else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 125:
            onMoveSelection?(1)
        case 126:
            onMoveSelection?(-1)
        case 36, 49, 76:
            onActivateSelection?()
        default:
            super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if acceptsFirstResponder {
            window?.makeFirstResponder(self)
        }
        let point = convert(event.locationInWindow, from: nil)
        if onActivatePresentationSelection?(point) == true {
            return
        }
        if activateRowTrack(at: point, event: event) {
            return
        }
        super.mouseDown(with: event)
    }

    private func activateRowTrack(at point: NSPoint, event: NSEvent) -> Bool {
        guard let track = subviews.lazy
            .compactMap({ $0 as? SidebarNavigationTrackView })
            .first(where: { $0.frame.contains(point) })
        else {
            return false
        }
        return track.activateRowIfOutsideFavoriteSlot(at: convert(point, to: track), event: event)
    }

    private func publishPointerLocation(from event: NSEvent) {
        onPointerLocationChange?(convert(event.locationInWindow, from: nil))
    }
}

@MainActor
final class SidebarNavigationScrollView: NSScrollView {    var onViewportSizeChange: ((CGSize) -> Void)?
    var onViewportBoundsChange: (() -> Void)?
    let sidebarScrollIndicator = SidebarScrollIndicatorView()
    private var lastViewportSize = CGSize.zero
    private(set) var isLiveScrolling = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        installLiveScrollObservers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        installLiveScrollObservers()
    }

    private func installLiveScrollObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillStartLiveScroll),
            name: NSScrollView.willStartLiveScrollNotification,
            object: self
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidEndLiveScroll),
            name: NSScrollView.didEndLiveScrollNotification,
            object: self
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleWillStartLiveScroll() {
        isLiveScrolling = true
        sidebarScrollIndicator.noteLiveScrollStarted()
    }

    @objc private func handleDidEndLiveScroll() {
        isLiveScrolling = false
        sidebarScrollIndicator.noteLiveScrollEnded()
        onViewportBoundsChange?()
    }

    override func layout() {
        super.layout()
        if sidebarScrollIndicator.frame != bounds {
            sidebarScrollIndicator.frame = bounds
        }
        sidebarScrollIndicator.refresh()
        let nextSize = contentSize
        guard nextSize != lastViewportSize else { return }
        lastViewportSize = nextSize
        onViewportSizeChange?(nextSize)
    }

    override func reflectScrolledClipView(_ cView: NSClipView) {
        super.reflectScrolledClipView(cView)
        sidebarScrollIndicator.refresh()
        guard !isLiveScrolling else { return }
        onViewportBoundsChange?()
    }
}

@MainActor
final class SidebarSelectionIndicatorView: NSView {
    override var isFlipped: Bool { true }

    private enum Layout {
        static let pillCornerRadius: CGFloat = SidebarMetrics.rowCornerRadius
    }

    private static let slideAnimationKey = "sidebar.selection.slide"

    private let pillLayer = CALayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        pillLayer.cornerRadius = Layout.pillCornerRadius
        layer?.addSublayer(pillLayer)
        alphaValue = 0
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pillLayer.frame = CGRect(origin: .zero, size: bounds.size)
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    func updateColors() {
        var fillColor: CGColor = ToolTheme.SelectionNSColor.fill.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            fillColor = ToolTheme.SelectionNSColor.fill.cgColor
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pillLayer.backgroundColor = fillColor
        CATransaction.commit()
    }

    func setSelectionFrame(_ frame: CGRect, slide: Bool, reduceMotion: Bool) {
        let wasHidden = alphaValue < 0.01
        let sizeChanged = bounds.size != frame.size
        self.frame = frame
        layoutSubtreeIfNeeded()

        if wasHidden {
            removeSlideAnimation()
            alphaValue = 1
            return
        }
        guard slide, !reduceMotion, !sizeChanged else {
            removeSlideAnimation()
            return
        }
        springSlide()
    }

    func setHidden(_ hidden: Bool) {
        removeSlideAnimation()
        alphaValue = hidden ? 0 : 1
    }

    func prepareForStructuralMotion() {
        removeSlideAnimation()
    }

    private func springSlide() {
        guard let layer else { return }
        let fromY = layer.presentation()?.position.y ?? layer.position.y
        removeSlideAnimation()
        let toY = layer.position.y
        let distance = abs(fromY - toY)
        guard distance > 0.5 else { return }
        let spring = ToolMotion.AppKitPreset.selectionSlide()
        spring.fromValue = fromY
        spring.toValue = toY
        layer.add(spring, forKey: Self.slideAnimationKey)
    }

    private func removeSlideAnimation() {
        layer?.removeAnimation(forKey: Self.slideAnimationKey)
    }
}
