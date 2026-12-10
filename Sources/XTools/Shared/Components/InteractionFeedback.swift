import AppKit
import QuartzCore

/// One-shot locating wash for AppKit-hosted surfaces: an accent fill that
/// rides the GitHub-style line-fade arc (quick attack, long decay) when a
/// navigation jump lands. Keyed by a caller-supplied generation so repeated
/// identical triggers and re-renders never replay the arc. Reduce Motion
/// plays nothing — the jump itself still scrolls and selects.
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

    /// Repositions the wash to cover `rect` (host-view coordinates) without
    /// an implicit layer animation, then plays the one-shot arc once per
    /// generation change. Reduce Motion keeps the repositioning silent — the
    /// jump's scroll/selection behavior is owned by the caller and untouched.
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
