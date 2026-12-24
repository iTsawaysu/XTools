import AppKit

/// 文件和图片工具共用原生拖放目的地。只有格式转换接受多文件。
class IndexDropZone: ToolDiagnosticPanelContent {
    var onFiles: (([URL]) -> Bool)?
    var acceptsDrops = true {
        didSet { if !acceptsDrops { targeted = false } }
    }
    private var targeted = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        radius = ToolMetrics.CornerRadius.panel
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func singleFile(_ accept: @escaping (URL) -> Void, reject: @escaping () -> Void) {
        onFiles = { urls in
            switch SingleFileDropResolver.resolve(urls) {
            case .unhandled: return false
            case .accepted(let url): accept(url); return true
            case .rejectedMultipleFiles: reject(); return false
            }
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        targeted = acceptsDrops && sender.draggingSourceOperationMask.contains(.copy)
            && sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return targeted ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { targeted = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { targeted = false }
        return receiveFiles(from: sender.draggingPasteboard)
    }

    func receiveFiles(from pasteboard: NSPasteboard) -> Bool {
        guard acceptsDrops, let urls = pasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty else { return false }
        return onFiles?(urls) ?? false
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard targeted else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: radius, yRadius: radius)
        ToolPalette.selectionFill.setFill()
        path.fill()
        ToolPalette.focusRing.setStroke()
        path.lineWidth = ToolMetrics.BorderWidth.focus
        path.stroke()
    }
}
