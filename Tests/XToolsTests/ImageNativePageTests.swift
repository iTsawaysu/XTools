import AppKit
import Testing
import UniformTypeIdentifiers
@testable import XToolsCore
@testable import XTools

@MainActor
@Suite(.serialized)
struct ImageNativePageTests {
    private func views<T: NSView>(_ type: T.Type, in root: NSView, includingHidden: Bool = false) -> [T] {
        let children = root.subviews.filter { includingHidden || !$0.isHidden }
        return children.compactMap { $0 as? T } + children.flatMap { views(type, in: $0, includingHidden: includingHidden) }
    }

    private func button(_ label: String, in root: NSView) throws -> ToolActionButton {
        try #require(views(ToolActionButton.self, in: root).first { $0.accessibilityLabel() == label })
    }

    private func mount(_ id: ToolID,
                       exercise: @MainActor (ToolPageController, ToolWorkspaceRepository, NSPasteboard) async throws -> Void) async throws {
        let domain = "ImageNative.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let tool = try #require(ToolRegistry.default.tool(for: id))
        let page = tool.pageFactory(repository)
        let board = NSPasteboard.withUniqueName()
        page.pasteboard = board
        page.reduceMotion = true
        let frame = CGRect(x: 0, y: 0, width: 1040, height: 690)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        page.view.frame = frame
        window.contentViewController = page
        page.setEntryGeneration(1)
        window.layoutIfNeeded()
        defer {
            page.setEntryGeneration(0)
            window.contentViewController = nil
            window.close()
            board.releaseGlobally()
        }
        try await exercise(page, repository, board)
    }

    @Test func imageRevealStopsForImmediateReplacementAndClearing() throws {
        let stage = IndexImagePreviewStage()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = stage
        defer { window.contentView = nil; window.close() }
        let imageView = try #require(stage.subviews.compactMap { $0 as? NSImageView }.first)
        let layer = try #require(imageView.layer)
        layer.speed = 0
        let image = NSImage(size: NSSize(width: 50, height: 40))
        stage.display(image, label: "预览", value: "", placeholder: "")
        if ToolMotion.systemReduceMotionEnabled {
            #expect(layer.animation(forKey: kCATransition) == nil)
            #expect(layer.animation(forKey: "imageScale") == nil)
        } else {
            #expect(layer.animation(forKey: kCATransition)?.duration == ToolMotion.Duration.base)
            let scale = try #require(layer.animation(forKey: "imageScale") as? CABasicAnimation)
            #expect(scale.fromValue as? CGFloat == ToolMotion.Scale.imageReveal)
            #expect(scale.duration == ToolMotion.Duration.base)
        }
        let next = NSImage(size: image.size)
        stage.display(next, label: "预览", value: "", placeholder: "", motion: .immediate)
        #expect(imageView.image === next)
        #expect(layer.animation(forKey: kCATransition) == nil)
        #expect(layer.animation(forKey: "imageScale") == nil)
        stage.display(image, label: "预览", value: "", placeholder: "")
        stage.display(nil, label: "预览", value: "", placeholder: "")
        #expect(layer.animation(forKey: kCATransition) == nil)
        #expect(layer.animation(forKey: "imageScale") == nil)
    }

    private func pngClient() throws -> ImageWorkflowClient {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let orange = NSColor(deviceRed: 1, green: 0.5, blue: 0, alpha: 1)
        #expect(orange.colorSpace == .deviceRGB)
        for x in 0..<16 {
            for y in 0..<16 { bitmap.setColor(orange, atX: x, y: y) }
        }
        let bytes = try #require(bitmap.representation(using: .png, properties: [:]))
        return ImageWorkflowClient(reader: .constant(data: bytes))
    }

    @Test func compressorCommitsSizeBeforeSavingAndInvalidatesOutputAcrossSegments() async throws {
        try await mount(ImageHubWorkspaceModel.toolID) { page, repository, _ in
            let hub = repository.model(for: ImageHubWorkspaceModel.key)
            let model = repository.model(for: ImageCompressorToolWorkspaceModel.key)
            model.limitsDimensions = true
            model.maxPixelLength = 1024
            hub.segment = .compress
            let session = model.session
            session.receiveImageURL(URL(fileURLWithPath: "/tmp/sample.png"), allowedContentTypes: [.png],
                                    client: try pngClient(), operation: .compression, render: { input in
                ProcessedImage(data: input.data, format: .png, pixelWidth: 1024, pixelHeight: 1024,
                               originalByteCount: input.data.count * 2, quality: nil, wasResized: true)
            })
            try await waitUntil {
                !session.isProcessing && views(ImageWorkflowSettingsPanel.self, in: page.view).first?.primary.isEnabled == true
            }
            let window = try #require(page.view.window)
            let panel = try #require(views(ImageWorkflowSettingsPanel.self, in: page.view).first)
            let field = try #require(views(ToolNumberInput.self, in: panel).first?.field)
            try #require(window.makeFirstResponder(field))
            let editor = try #require(field.currentEditor() as? NSTextView)
            editor.insertText("512", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            let save = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "s", charactersIgnoringModifiers: "s",
                isARepeat: false, keyCode: 1
            ))
            try #require(panel.performKeyEquivalent(with: save))
            #expect(model.maxPixelLength == 512)
            #expect(session.output == nil && session.isProcessing && !session.isSaving)
            try await waitUntil { !session.isProcessing }
            try #require(session.output != nil)
            model.maxPixelLength = 256
            hub.segment = .grayscale
            hub.segment = .compress
            #expect(session.output == nil && session.isProcessing)
            try await waitUntil { !session.isProcessing }
            #expect(session.output?.pixelWidth == 16)
        }
    }

    @Test func imageSegmentsKeepTheirWorkspaceAndIgnoreCancelledSelection() async throws {
        try await mount(ImageHubWorkspaceModel.toolID) { page, repository, board in
            var single = 0, multiple = 0
            page.fileInputPanelClient = FileInputPanelClient(select: { _ in single += 1; return nil },
                                                             selectFiles: { _ in multiple += 1; return nil })
            let model = repository.model(for: ImageHubWorkspaceModel.key)
            for (index, segment) in ImageHubWorkspaceModel.Segment.allCases.enumerated() {
                let option = try button(segment.label, in: page.view)
                try #require(option.accessibilityPerformPress())
                page.view.layoutSubtreeIfNeeded()
                #expect(model.segment == segment)
                if segment == .convert {
                    let scrolls = views(NSScrollView.self, in: page.view, includingHidden: true)
                    let queue = try #require(scrolls.first { $0.documentView is ImageColumn && $0.superview?.bounds.isEmpty == true })
                    #expect(queue.frame == .zero)
                }
                let upload = try #require(views(ImageUploadPanel.self, in: page.view).first)
                #expect(upload.bounds.height >= 260 && upload.bounds.width > 0)
                let choose = try button("选择图片", in: upload)
                try #require(choose.accessibilityPerformPress())
                try await waitUntil { single + multiple == index + 1 }
                #expect(views(ToolInputDiagnostic.self, in: upload).isEmpty)
            }
            #expect(single == 4 && multiple == 1)
            let zone = try #require(views(IndexDropZone.self, in: page.view).first)
            let urls = [NSURL(fileURLWithPath: "/tmp/first.png"), NSURL(fileURLWithPath: "/tmp/second.png")]
            try #require(board.writeObjects(urls))
            #expect(!zone.receiveFiles(from: board))
            let favicon = repository.model(for: FaviconOutputSetSession.workspaceKey)
            #expect(favicon.error == SingleFileDropResolver.multipleFilesDiagnostic)
            try await waitUntil { !views(ToolInputDiagnostic.self, in: page.view).isEmpty }
            page.setEntryGeneration(0)
            #expect(!zone.acceptsDrops && !zone.receiveFiles(from: board))
        }
    }

    @Test func grayscalePreviewSurvivesSwitchAndSaveCancellation() async throws {
        try await mount(ImageHubWorkspaceModel.toolID) { page, repository, _ in
            let model = repository.model(for: ImageHubWorkspaceModel.key)
            model.segment = .grayscale
            let session = repository.model(for: ImageProcessedOutputSession.grayscaleWorkspaceKey)
            session.receiveImageURL(URL(fileURLWithPath: "/tmp/gray.png"), allowedContentTypes: [.png],
                                    client: try pngClient(), operation: .grayscale) { input in
                try ImageProcessor.grayscale(data: input.data, sourceFilenameExtension: input.filenameExtension,
                                             outputFormat: nil, quality: ImageProcessor.highFidelityEncodingQuality)
            }
            try await waitUntil { !session.isProcessing }
            let bytes = try #require(session.output?.data)
            model.segment = .compress
            #expect(views(ImageComparison.self, in: page.view).isEmpty)
            model.segment = .grayscale
            page.view.layoutSubtreeIfNeeded()
            let panes = views(IndexImageComparisonPane.self, in: page.view)
            try #require(panes.count == 2)
            #expect(panes.allSatisfy { $0.bounds.width > 0 && $0.bounds.height > 0 })
            let save = try button("保存灰度图", in: page.view)
            var saves = 0
            page.fileOutputPanelClient = FileOutputPanelClient { _ in saves += 1; return nil }
            try #require(save.accessibilityPerformPress())
            try await waitUntil { saves == 1 && !session.isSaving && save.isEnabled }
            #expect(session.output?.data == bytes)
            #expect(session.error == nil)
            let clear = try button("清除当前灰阶图片", in: page.view)
            try #require(clear.accessibilityPerformPress())
            try await waitUntil { !views(ImageUploadPanel.self, in: page.view).isEmpty }
            #expect(session.source == nil && session.output == nil)
        }
    }

    @Test func faviconActionsPreserveConfigurationAndOriginalFilesOnCancellation() async throws {
        try await mount(ImageHubWorkspaceModel.toolID) { page, repository, board in
            repository.model(for: ImageHubWorkspaceModel.key).segment = .favicon
            let session = repository.model(for: FaviconOutputSetSession.workspaceKey)
            session.receiveImageURL(URL(fileURLWithPath: "/tmp/icon.png"), client: try pngClient())
            try await waitUntil { !session.isProcessing }
            let package = try #require(session.package)
            try await waitUntil {
                views(ToolActionButton.self, in: page.view).contains { $0.accessibilityLabel() == "复制 Favicon HTML 引用片段" }
            }
            let copy = try button("复制 Favicon HTML 引用片段", in: page.view)
            try #require(copy.accessibilityPerformPress())
            #expect(board.string(forType: .string) == package.htmlSnippet)
            let disclosure = try button("site.webmanifest 内容", in: page.view)
            try #require(disclosure.accessibilityPerformPress())
            let manifest = try button("复制 site.webmanifest 内容", in: page.view)
            try #require(manifest.accessibilityPerformPress())
            #expect(board.string(forType: .string).map { Data($0.utf8) } == package.artifact(.siteWebManifest)?.data)
            var requested = 0
            page.fileOutputPanelClient = FileOutputPanelClient { _ in requested += 1; return nil }
            for artifact in package.artifacts {
                let save = try button("保存 \(artifact.filename)", in: page.view)
                let previous = requested
                try #require(save.accessibilityPerformPress())
                try await waitUntil { requested > previous && !session.isSaving && save.isEnabled }
            }
            #expect(requested == 5 && session.package == package && session.error == nil)
        }
    }

    @Test func colorSlidersAndCopyUseTheUnroundedWorkspaceValue() async throws {
        try await mount(ColorToolWorkspaceModel.toolID) { page, repository, board in
            let model = repository.model(for: ColorToolWorkspaceModel.key)
            let input = try #require(views(ToolInputView.self, in: page.view).first)
            input.field.stringValue = "rgba(71, 167, 51, 0.62)"
            input.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: input.field))
            let slider = try #require(views(IndexSlider.self, in: page.view).first { $0.accessibilityLabel() == "Alpha 透明度" })
            #expect(slider.accessibilityValueDescription() == "62%")
            #expect(slider.accessibilityPerformIncrement())
            #expect(slider.accessibilityValueDescription() == "63%")
            let hsl = try #require(model.state.formattedValues.first { $0.label == "HSL" })
            let copy = try button("复制 HSL", in: page.view)
            try #require(copy.accessibilityPerformPress())
            #expect(board.string(forType: .string) == hsl.text)
            let toggle = try button("更多颜色空间", in: page.view)
            try #require(toggle.accessibilityPerformPress())
            page.view.layoutSubtreeIfNeeded()
            let extra = try #require(model.state.formattedValues.first { $0.group == .perceptual })
            let copyExtra = try button("复制 \(extra.label)", in: page.view)
            try #require(copyExtra.accessibilityPerformPress())
            #expect(board.string(forType: .string) == extra.text)
            input.field.stringValue = "color("
            input.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: input.field))
            #expect(model.state.isUsingLastValidResult)
            #expect(model.state.formattedValues.contains { $0.text == hsl.text })
            page.setEntryGeneration(0)
            #expect(!slider.accessibilityPerformIncrement() && !copy.accessibilityPerformPress())
        }
    }

    @Test func base64PendingActionsShowProgressOnTheActiveButtonOnly() async throws {
        try await mount(Base64FileWorkflowSession.toolID) { page, repository, _ in
            let session = repository.model(for: Base64FileWorkflowSession.workspaceKey)
            let file = Base64FileSelection(fileName: "sample.dat", data: Data([42]), mimeType: "application/octet-stream")
            var processor = Base64FileWorkflowProcessing()
            processor.readSelection = { _, _ in .success(file) }
            await session.readSelectedFile(from: URL(fileURLWithPath: "/tmp/sample.dat"), processor: processor)?.value
            try await waitUntil {
                views(ToolActionButton.self, in: page.view).contains { $0.accessibilityLabel() == "保存完整输出" && $0.isEnabled }
            }
            let save = try button("保存完整输出", in: page.view)
            let copy = try button("复制完整输出", in: page.view)
            let cancel = TestAsyncSignal()
            page.fileOutputPanelClient = FileOutputPanelClient { _ in await cancel.wait(); return nil }
            try #require(save.accessibilityPerformPress())
            try await waitUntil { save.accessibilityLabel() == "正在保存完整输出" }
            page.view.layoutSubtreeIfNeeded()
            let spinner = try #require(views(NSProgressIndicator.self, in: save).first)
            #expect(!spinner.isHiddenOrHasHiddenAncestor && !spinner.frame.isEmpty && save.bounds.contains(spinner.frame))
            #expect(!save.accessibilityPerformPress() && !copy.isEnabled)
            #expect(views(NSProgressIndicator.self, in: copy).isEmpty)
            page.setEntryGeneration(0)
            #expect(spinner.isHiddenOrHasHiddenAncestor)
            page.setEntryGeneration(2)
            #expect(!spinner.isHiddenOrHasHiddenAncestor)
            await cancel.signal()
            try await waitUntil { save.isEnabled && copy.isEnabled }
            #expect(save.accessibilityLabel() == "保存完整输出" && views(NSProgressIndicator.self, in: save).isEmpty)

            session.changeDirection(to: .decode)
            session.updateReverseInput("Kg==")
            let finish = TestAsyncSignal()
            processor.decodePayload = { input in
                await finish.wait()
                return await Base64FileWorkflow.decodePayload(input)
            }
            let task = try #require(session.decodeReverseInput(processor: processor))
            try await waitUntil {
                views(ToolActionButton.self, in: page.view).contains { $0.accessibilityLabel() == "正在解码输入" }
            }
            let decode = try button("正在解码输入", in: page.view)
            page.view.layoutSubtreeIfNeeded()
            let progress = try #require(views(NSProgressIndicator.self, in: decode).first)
            #expect(!decode.isEnabled && !progress.frame.isEmpty && progress.frame.maxX <= decode.bounds.midX)
            await finish.signal()
            await task.value
            try await waitUntil { decode.isEnabled }
            #expect(decode.accessibilityLabel() == "解码输入" && views(NSProgressIndicator.self, in: decode).isEmpty)
            #expect(session.decodedPayload?.data == file.data)
        }
    }

    @Test func base64FileCopiesFullOutputAndRejectsOversizedEditorChanges() async throws {
        try await mount(Base64FileWorkflowSession.toolID) { page, repository, board in
            let session = repository.model(for: Base64FileWorkflowSession.workspaceKey)
            let bytes = Data(repeating: 42, count: 128 * 1024)
            let file = Base64FileSelection(fileName: "sample.dat", data: bytes, mimeType: "application/octet-stream")
            var processor = Base64FileWorkflowProcessing()
            processor.readSelection = { _, _ in .success(file) }
            await session.readSelectedFile(from: URL(fileURLWithPath: "/tmp/sample.dat"), processor: processor)?.value
            try await waitUntil {
                views(ToolActionButton.self, in: page.view).contains { $0.accessibilityLabel() == "复制完整输出" && $0.isEnabled }
            }
            let copy = try button("复制完整输出", in: page.view)
            try await waitUntil { copy.isEnabled }
            #expect(session.outputPreview?.isTruncated == true)
            try #require(copy.accessibilityPerformPress())
            try await waitUntil { session.outputAction == nil }
            #expect(board.string(forType: .string) == "data:application/octet-stream;base64," + bytes.base64EncodedString())
            let send = try button("在解码结果中预览", in: page.view)
            try await waitUntil { send.isEnabled }
            try #require(send.accessibilityPerformPress())
            try await waitUntil { session.direction == .decode && !views(ToolTextEditor.self, in: page.view).isEmpty }
            #expect(session.decodedPayload?.data == bytes)
            let editor = try #require(views(ToolTextEditor.self, in: page.view).first)
            let maxBytes = Base64FileWorkflowSession.editableReverseInputByteLimit
            #expect(editor.inputPolicy?.maxUTF8Bytes == maxBytes)
            #expect(editor.textView.undoManager?.levelsOfUndo == Base64FileWorkflowSession.reverseInputUndoLevels)
            let original = editor.textView.string
            let change = String(repeating: "x", count: maxBytes + 1)
            #expect(!editor.textView.shouldChangeText(in: NSRange(location: 0, length: 0), replacementString: change))
            #expect(editor.textView.string == original)
            try await waitUntil { !views(ToolInputDiagnostic.self, in: page.view).isEmpty }
            page.setEntryGeneration(0)
            #expect(!editor.textView.isEditable)
        }
    }

    @Test func fileInspectionAcceptsOneFileRejectsMultipleAndClearsDiagnostic() async throws {
        struct Reader: FileTypeFileReading {
            func metadata(for url: URL) throws -> FileTypeFileMetadata { .init(byteCount: 8) }
            func readLeadingSample(from url: URL, maxByteCount: Int) throws -> (data: Data, byteCount: Int64) {
                (Data([137, 80, 78, 71, 13, 10, 26, 10]), 8)
            }
        }
        let session = FileTypeDetectorSession(reader: Reader())
        let page = FileTypeDetectorPageController(workspace: session)
        let frame = CGRect(x: 0, y: 0, width: 740, height: 588)
        let window = NSWindow(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = page
        page.setEntryGeneration(1)
        let board = NSPasteboard.withUniqueName()
        defer {
            page.setEntryGeneration(0)
            window.close()
            board.releaseGlobally()
        }
        let zone = try #require(views(IndexDropZone.self, in: page.view).first)
        let first = NSURL(fileURLWithPath: "/tmp/wrong.jpg")
        try #require(board.writeObjects([first]))
        try #require(zone.receiveFiles(from: board))
        try await waitUntil { session.report != nil && views(ToolResultLabel.self, in: page.view).count == 7 }
        #expect(session.report?.contentMIMEType == "image/png")
        #expect(session.warning != nil)
        board.clearContents()
        try #require(board.writeObjects([first, NSURL(fileURLWithPath: "/tmp/second.png")]))
        #expect(!zone.receiveFiles(from: board))
        #expect(session.report == nil && session.error == SingleFileDropResolver.multipleFilesDiagnostic)
        try await waitUntil { !views(ToolInputDiagnostic.self, in: page.view).isEmpty }
        let clear = try button("清空", in: page.view)
        try #require(clear.accessibilityPerformPress())
        try await waitUntil { views(ToolInputDiagnostic.self, in: page.view).isEmpty }
        #expect(!session.canReset)
    }
}
