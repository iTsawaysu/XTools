import AppKit

class IndexDropZone: ToolDiagnosticPanelContent {
    var onFiles: (([URL]) -> Bool)?
    var acceptsDrops = true {
        didSet { if !acceptsDrops { targeted = false } }
    }
    private var restingFill: NSColor = .clear
    private var restingStroke: NSColor = .clear
    private var restingStrokeWidth: CGFloat = 0
    private var targeted = false {
        didSet {
            guard targeted != oldValue else { return }
            if targeted {
                restingFill = fill
                restingStroke = stroke
                restingStrokeWidth = strokeWidth
                fill = ToolPalette.selectionFill
                stroke = ToolPalette.focusRing
                strokeWidth = ToolMetrics.BorderWidth.focus
            } else {
                fill = restingFill
                stroke = restingStroke
                strokeWidth = restingStrokeWidth
            }
        }
    }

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
}
