import AppKit
import XToolsCore

/// 原生富文本中的图片。网络、解码和共享预算由同一授权会话管理。
@MainActor
final class MarkdownRemoteImageView {
    let attachment = NSTextAttachment()
    private var load: (() async throws -> NSImage)?
    private var image: NSImage?
    private var inline = false
    private var status: String?
    var alt = "" {
        didSet { updateAccessibilityLabel() }
    }

    private func updateAccessibilityLabel() {
        guard let cell = attachment.attachmentCell as? NSTextAttachmentCell else { return }
        let label = [alt, status].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "，")
        cell.setAccessibilityLabel(label.isEmpty ? nil : label)
    }

    init(message: String) {
        setMessage(message)
    }

    init(image: NSImage) {
        self.image = image
        fit(width: image.size.width)
    }

    init(url: URL, session: MarkdownRemoteImageSession?) {
        guard let session else {
            setMessage("图片加载会话已结束。")
            return
        }
        setMessage("正在加载图片…")
        load = {
            let result = try await session.image(for: url)
            guard !session.isCancelled else { throw CancellationError() }
            return NSImage(cgImage: result.image, size: .zero)
        }
    }

    init(url: URL, label: String, provider: MarkdownPreviewInlineImageProvider) {
        inline = true
        alt = label
        let symbol = NSImage(systemSymbolName: "nosign", accessibilityDescription: "远程图片未加载") ?? NSImage()
        attachment.attachmentCell = NSTextAttachmentCell(imageCell: symbol)
        status = provider.authorized ? "正在加载图片…" : "远程图片未加载。"
        updateAccessibilityLabel()
        guard provider.authorized else { return }
        load = { try await provider.image(with: url, label: label) }
    }

    private func setMessage(_ message: String) {
        let cell = NSTextAttachmentCell(textCell: message)
        cell.attributedStringValue = NSAttributedString(string: message, attributes: [
            .font: ToolFonts.caption(), .foregroundColor: ToolPalette.textTertiary
        ])
        status = message
        attachment.attachmentCell = cell
        updateAccessibilityLabel()
    }

    var requiresLoad: Bool { load != nil }

    func resolve() async {
        guard let load else { return }
        self.load = nil
        do {
            image = try await load()
        } catch is CancellationError {
            return
        } catch {
            setMessage((error as? MarkdownRemoteImageError)?.message ?? MarkdownRemoteImageError.requestFailed.message)
        }
    }

    func fit(width: CGFloat) {
        guard let image, width > 0, image.size.width > 0, image.size.height > 0 else { return }
        let scale = min(width / image.size.width, inline ? min(1, 18 / image.size.height) : 1)
        guard let rendered = image.copy() as? NSImage else { return }
        rendered.size = NSSize(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale))
        status = inline && image.accessibilityDescription != alt ? image.accessibilityDescription : nil
        attachment.attachmentCell = NSTextAttachmentCell(imageCell: rendered)
        updateAccessibilityLabel()
    }
}
