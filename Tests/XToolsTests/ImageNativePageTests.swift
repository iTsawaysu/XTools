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
        let page = try #require(tool.makePage(in: repository, hint: HubSegmentEntryHint()) as? ToolPageController)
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
