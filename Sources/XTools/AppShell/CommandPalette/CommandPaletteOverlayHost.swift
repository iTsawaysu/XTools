import AppKit
import SwiftUI

/// 过渡宿主只转发窗口会话，输入和选择不经过根视图。
struct CommandPaletteOverlayHost: NSViewRepresentable {
    @ObservedObject var presentation: CommandPalettePresentationModel
    let registry: ToolRegistry
    let baseActions: [CommandActionEntry]
    let reduceMotion: Bool
    let usage: any PaletteUsageScoring
    let onSelectTool: (ToolID, String?) -> Void
    let onRunCommand: (CommandActionID) -> Void
    let onRequestFocus: () -> Void
    let onDismiss: () -> Void

    func makeNSView(context: Context) -> CommandPaletteOverlayView {
        CommandPaletteOverlayView()
    }

    func updateNSView(_ view: CommandPaletteOverlayView, context: Context) {
        view.update(
            presentation: presentation, registry: registry, actions: baseActions,
            usage: usage, reduceMotion: reduceMotion,
            callbacks: .init(selectTool: onSelectTool, runCommand: onRunCommand,
                             requestFocus: onRequestFocus, dismiss: onDismiss)
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CommandPaletteOverlayView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    static func dismantleNSView(_ view: CommandPaletteOverlayView, coordinator: ()) {
        view.detach()
    }
}

/// 遮罩与内容共用一个透明度，反复切换时由 AppKit 从当前值继续。
final class CommandPaletteOverlayView: NSView {
    private var palette: CommandPaletteView?
    private var shownSession: Int?
    override var isFlipped: Bool { true }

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
            // 挂窗前准备好会话，首帧字段即可接管焦点和待重放的按键。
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

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.30).setFill()
        dirtyRect.fill()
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
