import AppKit

final class CommandPaletteOverlayView: NSView {
    private var palette: CommandPaletteView?
    private var shownSession: Int?
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isHidden = true
        alphaValue = 0
        setAccessibilityHidden(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(
        presentation: CommandPalettePresentationModel, registry: ToolRegistry, actions: [CommandActionEntry],
        usage: any PaletteUsageScoring, reduceMotion: Bool, callbacks: CommandPaletteCallbacks
    ) {
        if let palette, palette.presentation !== presentation { detach() }
        if presentation.shows { isHidden = false }
        if palette == nil, presentation.shows {
            let panel = CommandPaletteView(
                presentation: presentation, registry: registry, actions: actions, usage: usage, callbacks: callbacks
            )
            palette = panel
            positionPanel()
        }
        guard let palette else { return }
        let nextSession = presentation.shows ? presentation.session : nil
        let previous = shownSession
        shownSession = nextSession
        palette.update(actions: actions, callbacks: callbacks)
        if palette.superview == nil {
            addSubview(palette)
            CommandPaletteTrace.appeared(session: presentation.session)
        }
        guard previous != nextSession else { return }
        let session = nextSession ?? palette.session
        let shown = nextSession != nil
        setAccessibilityHidden(!shown)
        let geometry = CommandPaletteVisibilityGeometry.resolve(progress: shown ? 1 : 0, reduceMotion: reduceMotion)
        CommandPaletteTrace.presentationTransaction(
            session: session, isPresented: shown, isVisible: shown,
            hasAnimation: !reduceMotion, disablesAnimations: reduceMotion
        )
        if reduceMotion {
            isHidden = !shown
            alphaValue = geometry.opacity
            CommandPaletteTrace.presentationProgress(session: session, isPresented: shown, progress: alphaValue)
        } else {
            let motion = shown ? ToolMotion.AppKitPreset.paletteOpen : ToolMotion.AppKitPreset.paletteClose
            motion.animate {
                animator().alphaValue = geometry.opacity
            } completion: { [weak self] in
                guard let self, self.shownSession == nextSession else { return }
                self.isHidden = !shown
                CommandPaletteTrace.presentationProgress(session: session, isPresented: shown, progress: self.alphaValue)
            }
        }
    }

    func detach() {
        shownSession = nil
        palette?.tearDown()
        palette?.removeFromSuperview()
        palette = nil
        isHidden = true
        alphaValue = 0
        setAccessibilityHidden(true)
    }

    override func layout() {
        super.layout()
        positionPanel()
    }

    private func positionPanel() {
        guard let palette else { return }
        palette.setFrameOrigin(NSPoint(x: bounds.midX - palette.frame.width / 2,
                                      y: bounds.midY - palette.frame.height / 2))
    }

    override func updateLayer() {
        var bg: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            bg = ToolPalette.scrim.cgColor
        }
        layer?.backgroundColor = bg
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard palette?.isLive == true else { return nil }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        guard let palette, palette.isLive, !palette.frame.contains(convert(event.locationInWindow, from: nil)) else {
            return
        }
        palette.callbacks.dismiss()
    }
}
