import AppKit

@MainActor
final class SidebarScrollIndicatorView: NSView {
    static let knobWidth: CGFloat = 7
    static let knobTrailingInset: CGFloat = 2
    static let laneVerticalInset: CGFloat = 2
    static let minKnobLength: CGFloat = 24
    static let laneHoverWidth: CGFloat = 17

    private enum Motion {
        static let revealDuration = ToolMotion.Duration.quick
        static let hideDuration = ToolMotion.Duration.medium
        static let idleHideDelay: TimeInterval = 0.6
    }

    private let knobLayer = CALayer()
    private var laneTrackingArea: NSTrackingArea?
    private var hideWorkItem: DispatchWorkItem?
    private var isLiveScrolling = false
    private var isLaneHovered = false
    private var isRevealed = false
    private var isContentFits = false

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        knobLayer.cornerRadius = Self.knobWidth / 2
        knobLayer.opacity = 0
        layer?.addSublayer(knobLayer)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func noteLiveScrollStarted() {
        isLiveScrolling = true
        cancelScheduledHide()
        reveal()
    }

    func noteLiveScrollEnded() {
        isLiveScrolling = false
        scheduleHide()
    }

    func performScheduledHide() {
        guard !isLiveScrolling, !isLaneHovered else { return }
        isRevealed = false
        applyOpacity()
    }

    func refresh() {
        guard let scrollView = superview as? NSScrollView,
              let documentView = scrollView.documentView
        else { return }

        let viewportHeight = scrollView.contentView.bounds.height
        let documentHeight = documentView.frame.height
        let maxOffset = documentHeight - viewportHeight
        let contentFits = maxOffset <= 0.5
        if contentFits != isContentFits {
            isContentFits = contentFits
            applyOpacity()
        }
        guard !contentFits, viewportHeight > 0, documentHeight > 0 else { return }

        let offset = min(max(scrollView.contentView.bounds.origin.y, 0), maxOffset)
        let length = max(Self.minKnobLength, viewportHeight * viewportHeight / documentHeight)
        let travel = max(0, bounds.height - 2 * Self.laneVerticalInset - length)
        let frame = CGRect(
            x: bounds.width - Self.knobTrailingInset - Self.knobWidth,
            y: Self.laneVerticalInset + (offset / maxOffset) * travel,
            width: Self.knobWidth,
            height: length
        )
        if knobLayer.frame != frame {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            knobLayer.frame = frame
            CATransaction.commit()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    func updateColors() {
        var knobColor: CGColor = ToolTheme.ScrollbarNSColor.sidebarKnob.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            knobColor = ToolTheme.ScrollbarNSColor.sidebarKnob.cgColor
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        knobLayer.backgroundColor = knobColor
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        refresh()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let laneTrackingArea {
            removeTrackingArea(laneTrackingArea)
            self.laneTrackingArea = nil
        }
        let strip = CGRect(
            x: max(0, bounds.width - Self.laneHoverWidth),
            y: 0,
            width: min(Self.laneHoverWidth, bounds.width),
            height: bounds.height
        )
        guard !strip.isEmpty else { return }
        let area = NSTrackingArea(
            rect: strip,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        laneTrackingArea = area
        setLaneHovered(strip.contains(convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)))
    }

    override func mouseEntered(with event: NSEvent) {
        setLaneHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
        setLaneHovered(false)
    }

    #if DEBUG
    var debugKnobFrame: CGRect { knobLayer.frame }
    var debugOpacity: Float { knobLayer.opacity }
    #endif

    func setLaneHovered(_ hovered: Bool) {
        guard isLaneHovered != hovered else { return }
        isLaneHovered = hovered
        if hovered {
            cancelScheduledHide()
            reveal()
        } else {
            scheduleHide()
        }
    }

    private func reveal() {
        isRevealed = true
        applyOpacity()
    }

    private func scheduleHide() {
        guard !isLiveScrolling, !isLaneHovered else { return }
        hideWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.performScheduledHide()
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.idleHideDelay, execute: work)
    }

    private func cancelScheduledHide() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
    }

    private func applyOpacity() {
        let target: Float = isRevealed && !isContentFits ? 1 : 0
        guard knobLayer.opacity != target else { return }
        let revealing = target > knobLayer.opacity
        if reduceMotion {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            knobLayer.opacity = target
            CATransaction.commit()
            return
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(
            revealing ? Motion.revealDuration : Motion.hideDuration
        )
        knobLayer.opacity = target
        CATransaction.commit()
    }
}
