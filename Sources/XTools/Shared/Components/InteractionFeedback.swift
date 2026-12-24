import AppKit
import QuartzCore

@MainActor
final class ToolLocatingWashView: NSView {
    private var playedGeneration = 0
    private static let arcKey = "toolLocatingWashArc"

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        updateLayer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        super.updateLayer()
        layer?.backgroundColor = ToolPalette.accent.cgColor
        layer?.cornerRadius = ToolMotion.LocatingWash.washCornerRadius
        layer?.opacity = 0
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayer()
    }

    func play(generation: Int, frame: NSRect) {
        guard generation != playedGeneration else { return }
        playedGeneration = generation

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.frame = frame
        CATransaction.commit()

        guard !ToolMotion.systemReduceMotionEnabled else { return }
        layer?.removeAnimation(forKey: Self.arcKey)
        layer?.add(
            ToolMotion.LocatingWash.opacityKeyframe(peak: ToolMotion.LocatingWash.washPeak),
            forKey: Self.arcKey
        )
    }
}
