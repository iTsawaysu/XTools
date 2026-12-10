import AppKit
import os
import Testing
@testable import XTools
@testable import XToolsCore

/// 预览渲染回归：indexClay 令牌下的代表文档必须产出有限且非零的布局，
/// 块级/行内图片必须各自路由到对应出口（这正是原 vendored 主题测试锁定的
/// app 侧行为；库自带主题随 MarkdownUI 移除而不再适用）。
@MainActor
struct MarkdownThemeRenderingTests {
    @Test func indexClayPreviewRendersRepresentativeDocumentAndRoutesImages() async {
        let requests = ImageRequests()
        let content = IndexMarkdownPreviewContent(
            blocks: MarkdownDocument.parse(Self.markdown),
            imageProvider: MarkdownPreviewImageProvider(
                authorized: true,
                policy: .httpAndHTTPSOnly,
                loader: { url in
                    requests.block.withLock { $0.append(url) }
                    return MarkdownRemoteImageView(image: NSImage(systemSymbolName: "photo", accessibilityDescription: "Block symbol")!)
                }
            ),
            inlineImageProvider: MarkdownPreviewInlineImageProvider(
                authorized: true,
                policy: .httpAndHTTPSOnly,
                loader: { url, _ in
                    requests.inline.withLock { $0.append(url) }
                    return NSImage(systemSymbolName: "photo", accessibilityDescription: nil)!
                }
            )
        )
        let hostingView = content
        hostingView.frame = NSRect(x: 0, y: 0, width: 760, height: 1800)

        let window = NSWindow(
            contentRect: hostingView.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        defer { window.close() }

        let rendered = await waitForInitialImages(in: hostingView, requests: requests)
        #expect(rendered, "The document must invoke both local image providers")
        hostingView.layoutSubtreeIfNeeded()

        let size = hostingView.fittingSize
        #expect(size.width.isFinite && size.width > 0, "indexClay must have finite nonzero width")
        #expect(size.height.isFinite && size.height > 0, "indexClay must have finite nonzero height")
        let empty = IndexMarkdownPreviewContent(blocks: MarkdownDocument.parse(""))
        empty.frame = hostingView.frame
        empty.layoutSubtreeIfNeeded()
        #expect(size.height > empty.fittingSize.height, "indexClay must occupy more height than an empty document")

        let block = Set(requests.block.withLock { $0 })
        let inline = Set(requests.inline.withLock { $0 })
        #expect(block == [Self.blockImageURL], "Only the fixture's block image may reach its provider")
        #expect(inline == [Self.inlineImageURL], "Only the fixture's inline image may reach its provider")
    }

    @Test func indexClayPreviewKeepsUnauthorizedImagesOutOfProviders() {
        let requests = ImageRequests()
        let content = IndexMarkdownPreviewContent(
            blocks: MarkdownDocument.parse(Self.markdown),
            imageProvider: MarkdownPreviewImageProvider(
                authorized: false,
                policy: .httpAndHTTPSOnly,
                loader: { url in
                    requests.block.withLock { $0.append(url) }
                    return MarkdownRemoteImageView(image: NSImage(systemSymbolName: "photo", accessibilityDescription: nil)!)
                }
            ),
            inlineImageProvider: MarkdownPreviewInlineImageProvider(
                authorized: false,
                policy: .httpAndHTTPSOnly,
                loader: { url, _ in
                    requests.inline.withLock { $0.append(url) }
                    return NSImage(systemSymbolName: "photo", accessibilityDescription: nil)!
                }
            )
        )
        let hostingView = content
        hostingView.frame = NSRect(x: 0, y: 0, width: 760, height: 900)
        hostingView.layoutSubtreeIfNeeded()

        #expect(requests.block.withLock { $0.isEmpty }, "Unauthorized block images must not reach the loader")
        #expect(requests.inline.withLock { $0.isEmpty }, "Unauthorized inline images must not reach the loader")
    }

    @Test func imageAttachmentsKeepAltTextBeforeAuthorizationAndAfterFailure() async throws {
        let content = IndexMarkdownPreviewContent(blocks: MarkdownDocument.parse("""
            ![图一](https://fixture.invalid/one.png)

            ![图二](https://fixture.invalid/two.png)
            """))
        let storage = try #require(content.textView.textStorage)
        var labels: [String] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            guard let cell = (value as? NSTextAttachment)?.attachmentCell as? NSTextAttachmentCell,
                  let label = cell.accessibilityLabel() else { return }
            labels.append(label)
        }
        #expect(labels == ["图一，远程图片未加载。", "图二，远程图片未加载。"])

        let blocked = MarkdownPreviewImageProvider(authorized: true, policy: .httpAndHTTPSOnly)
            .makeImage(url: URL(string: "file:///blocked.png"))
        blocked.alt = "图三"
        #expect((blocked.attachment.attachmentCell as? NSTextAttachmentCell)?.accessibilityLabel() == "图三，图片地址未获准加载。")

        let session = MarkdownRemoteImageSession(loader: { _ in throw MarkdownRemoteImageError.requestFailed })
        defer { session.cancel() }
        let image = MarkdownRemoteImageView(url: Self.blockImageURL, session: session)
        image.alt = "示例图"
        #expect((image.attachment.attachmentCell as? NSTextAttachmentCell)?.accessibilityLabel() == "示例图，正在加载图片…")
        await image.resolve()
        #expect((image.attachment.attachmentCell as? NSTextAttachmentCell)?.accessibilityLabel() == "示例图，远程图片加载失败。")
        image.alt = ""
        #expect((image.attachment.attachmentCell as? NSTextAttachmentCell)?.accessibilityLabel() == "远程图片加载失败。")
    }

    @Test func previewKeepsSelectableCodeAndStructuredBlocksAcrossResize() throws {
        let content = IndexMarkdownPreviewContent(blocks: MarkdownDocument.parse(Self.markdown))
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 348, height: 165))
        scroll.documentView = content
        scroll.hasVerticalScroller = true
        let window = NSWindow(contentRect: scroll.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { window.contentView = nil }
        content.fit(to: scroll.contentSize)
        content.layoutSubtreeIfNeeded()
        let view = content.textView
        let storage = try #require(view.textStorage)
        let rendered = storage.string as NSString
        #expect(!view.isEditable && view.isSelectable && view.usesFindBar)
        #expect(rendered.contains("Quoted evidence survives rendering."))
        #expect(rendered.contains("☑\tFinished task"))
        #expect(rendered.contains("☐\tPending task"))
        #expect(rendered.contains("1.\tNumbered item"))
        #expect(rendered.contains("•\tBulleted item"))
        let heading = try #require(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(heading.pointSize == 20)
        let link = rendered.range(of: "a link")
        try #require(link.location != NSNotFound)
        #expect(storage.attribute(.link, at: link.location, effectiveRange: nil) as? URL == URL(string: "https://fixture.invalid/link"))
        let cell = rendered.range(of: "Table cell alpha")
        try #require(cell.location != NSNotFound)
        let paragraph = try #require(storage.attribute(.paragraphStyle, at: cell.location, effectiveRange: nil) as? NSParagraphStyle)
        #expect(paragraph.alignment == .right)
        #expect(paragraph.textBlocks.first is NSTextTableBlock)
        let code = rendered.range(of: "let answer = 42")
        try #require(code.location != NSNotFound)
        let codeFont = try #require(storage.attribute(.font, at: code.location, effectiveRange: nil) as? NSFont)
        #expect(codeFont.isFixedPitch)
        view.setSelectedRange(code)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.declareTypes(view.writablePasteboardTypes, owner: nil)
        #expect(view.writeSelection(to: board, types: view.writablePasteboardTypes))
        #expect(board.string(forType: .string) == "let answer = 42")
        #expect(content.frame.height > scroll.contentSize.height)
        view.scrollRangeToVisible(NSRange(location: rendered.length - 1, length: 1))
        #expect(scroll.contentView.bounds.minY > 0)
        let narrowHeight = content.frame.height
        scroll.frame.size.width = 720
        content.fit(to: scroll.contentSize)
        content.layoutSubtreeIfNeeded()
        #expect(content.frame.height <= narrowHeight)
        #expect(view.selectedRange() == code)
    }

    private static let blockImageURL = URL(string: "https://fixture.invalid/block.png")!
    private static let inlineImageURL = URL(string: "https://fixture.invalid/inline.png")!

    private static let markdown = """
        # Theme heading one

        ## Theme heading two

        ### Theme heading three

        #### Theme heading four

        ##### Theme heading five

        ###### Theme heading six

        Ordinary **strong** and *emphasis* and ~~strike~~ with `inline code`, [a link](https://fixture.invalid/link), and an inline image ![Inline symbol](https://fixture.invalid/inline.png).

        > Quoted evidence survives rendering.

        ```swift
        let answer = 42
        ```

        - Bulleted item
        - Another item

        1. Numbered item
        2. Second item

        - [x] Finished task
        - [ ] Pending task

        | Name | Detail |
        | :--- | ---: |
        | Row one | **Table cell alpha** |
        | Row two | Table cell beta |

        ---

        ![Block symbol](https://fixture.invalid/block.png)
        """

    private func waitForInitialImages(
        in hostingView: IndexMarkdownPreviewContent,
        requests: ImageRequests
    ) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        repeat {
            hostingView.layoutSubtreeIfNeeded()
            if !requests.block.withLock({ $0.isEmpty })
                && !requests.inline.withLock({ $0.isEmpty }) {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }
}

private final class ImageRequests: Sendable {
    let block = OSAllocatedUnfairLock(initialState: [URL]())
    let inline = OSAllocatedUnfairLock(initialState: [URL]())
}
