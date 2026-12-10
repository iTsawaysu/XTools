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
        ToolPalette.accentBorder.setStroke()
        path.stroke()
    }
}

import SwiftUI

struct IndexDropZoneModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var isTargeted: Bool
    let onFile: (URL) -> Void
    let onMultipleFiles: (() -> Void)?

 func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            // targeted 微光吸附：accent 同色光晕画在描边层（形状描边 + blur，
            // 不是内容 .shadow），只随悬停出现，离开即撤销。
            .background {
                RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.panel, style: .continuous)
                    .strokeBorder(ToolTheme.accent.opacity(0.24), lineWidth: 2)
                    .blur(radius: 3)
                    .opacity(isTargeted ? 1 : 0)
            }
            .background(
                isTargeted ? ToolTheme.selectionFill : Color.clear,
                in: RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.panel, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.panel, style: .continuous)
                    .strokeBorder(
                        isTargeted ? ToolTheme.accentBorder : Color.clear,
                        lineWidth: 1
                    )
            }
            .dropDestination(for: URL.self) { urls, _ in
                switch SingleFileDropResolver.resolve(urls) {
                case .unhandled:
                    return false
                case .accepted(let url):
                    onFile(url)
                    return true
                case .rejectedMultipleFiles:
                    onMultipleFiles?()
                    return false
                }
            } isTargeted: { targeted in
                withToolAnimation(ToolMotion.Preset.controlFeedback, reduceMotion: reduceMotion) {
                    isTargeted = targeted
                }
            }
    }
}

extension View {
    func indexDropZone(
        isTargeted: Binding<Bool>,
        onFile: @escaping (URL) -> Void,
        onMultipleFiles: (() -> Void)? = nil
    ) -> some View {
        modifier(
            IndexDropZoneModifier(
                isTargeted: isTargeted,
                onFile: onFile,
                onMultipleFiles: onMultipleFiles
            )
        )
    }
}
