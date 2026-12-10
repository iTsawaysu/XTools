import AppKit
import Testing
import XToolsCore
@testable import XTools

@Suite(.serialized)
@MainActor
struct NativeSensitivePageTests {
    private func all<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        root.subviews.compactMap { $0 as? T } + root.subviews.flatMap { all(type, in: $0) }
    }

    private func mount(_ id: ToolID, repository: ToolWorkspaceRepository, board: NSPasteboard) throws
        -> (NSWindow, ToolPageController) {
        let tool = try #require(ToolRegistry.default.tool(for: id))
        let factory = tool.pageFactory
        let page = factory(repository)
        page.reduceMotion = true
        page.pasteboard = board
        let bounds = NSRect(x: 0, y: 0, width: 740, height: 588)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        page.view.frame = bounds
        window.contentViewController = page
        window.makeKeyAndOrderFront(nil)
        page.setEntryGeneration(1)
        window.layoutIfNeeded()
        return (window, page)
    }

    private func action(_ label: String, in root: NSView) throws -> ToolActionButton {
        try #require(all(ToolActionButton.self, in: root).first { $0.accessibilityLabel() == label && !$0.isHiddenOrHasHiddenAncestor })
    }

    private func replace(_ value: String, in editor: NSTextView) {
        editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        editor.breakUndoCoalescing()
    }

    private func edit(_ field: NSTextField, window: NSWindow) throws -> NSTextView {
        try #require(window.makeFirstResponder(field))
        AppKitTextEditingConfiguration.configureCurrentFieldEditor(for: field)
        return try #require(field.currentEditor() as? NSTextView)
    }

    @Test func closingOrDetachingTheWindowConcealsCredentialsAndReactivatesSafely() async throws {
        let suite = "XTools.WindowCredentials.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let board = NSPasteboard.withUniqueName()
        let controller = MainWindowController(defaults: defaults, autosave: false, pasteboard: board)
        let window = try #require(controller.window)
        let root = try #require(window.contentView as? RootView)
        controller.showWindow(nil)
        defer {
            if window.isVisible { window.close() }
            defaults.removePersistentDomain(forName: suite)
            board.releaseGlobally()
        }
        let id = BasicAuthToolWorkspaceModel.toolID
        try #require(controller.navigation.selectTool(id))
        try await waitUntil(timeout: .seconds(5)) { root.detail.stage.controller(for: .tool(id)) != nil }
        let page = try #require(root.detail.stage.controller(for: .tool(id)) as? BasicAuthPageController)
        let field = try #require(all(ToolSecureInput.self, in: page.view).first)
        let eye = try action("显示密码", in: field)
        let generation = page.entryGeneration
        try #require(eye.accessibilityPerformPress())
        try #require(field.showsSecret)
        let container = try #require(window.contentViewController)
        window.contentViewController = nil
        #expect(!field.showsSecret && page.entryGeneration == 0)
        #expect(!eye.accessibilityPerformPress())
        window.contentViewController = container
        window.layoutIfNeeded()
        try #require(page.entryGeneration > generation)
        #expect(!field.showsSecret)
        try #require(eye.accessibilityPerformPress())
        #expect(field.showsSecret)
        window.close()
        #expect(page.entryGeneration == 0)
        #expect(!field.showsSecret && !field.field.isEditable)
        #expect(!eye.accessibilityPerformPress())
    }

    @Test func eyeToggleAndClearDropOldEditorsAndUndoHistory() throws {
        let repository = ToolWorkspaceRepository()
        let model = repository.model(for: BasicAuthToolWorkspaceModel.key)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let (window, page) = try mount(BasicAuthToolWorkspaceModel.toolID, repository: repository, board: board)
        defer { window.close() }
        let secret = try #require(all(ToolSecureInput.self, in: page.view).first)
        let eye = try action("显示密码", in: secret)
        #expect(eye.frame.size == NSSize(width: 24, height: 24))
        #expect(secret.bounds.maxX - eye.frame.maxX == 6)
        let secure = try #require(secret.field as? IndexPaddedSecureTextField)
        #expect(secure.contentInsets.trailing == 36)
        let editor = try edit(secure, window: window)
        let original = try #require(editor.undoManager)
        #expect(original !== window.undoManager)
        replace("abc", in: editor)
        #expect(model.session.password == "abc" && original.canUndo)
        #expect(secret.control(secure, textView: editor, doCommandBy: #selector(NSText.copy(_:))))
        #expect(secret.control(secure, textView: editor, doCommandBy: #selector(NSText.cut(_:))))
        editor.setSelectedRange(NSRange(location: 1, length: 1))
        try #require(eye.accessibilityPerformPress())
        #expect(secure.stringValue.isEmpty && !secure.isEditable && secure.window == nil)
        #expect(!original.canUndo && !original.canRedo)
        let plain = try #require(secret.field as? IndexCaretTextField)
        let plainEditor = try #require(plain.currentEditor() as? NSTextView)
        let visibleUndo = try #require(plainEditor.undoManager)
        #expect(visibleUndo !== original && visibleUndo !== window.undoManager)
        #expect(plainEditor.selectedRange() == NSRange(location: 1, length: 1))
        #expect(!secret.control(plain, textView: plainEditor, doCommandBy: #selector(NSText.copy(_:))))
        replace("xyz", in: plainEditor)
        #expect(model.session.password == "xyz" && visibleUndo.canUndo)
        let hide = try action("隐藏密码", in: secret)
        try #require(hide.accessibilityPerformPress())
        #expect(plain.stringValue.isEmpty && plainEditor.string.isEmpty)
        #expect(!visibleUndo.canUndo && !visibleUndo.canRedo)
        #expect(secret.field is NSSecureTextField && secret.field.stringValue == "xyz")
        try #require(eye.accessibilityPerformPress())
        page.setEntryGeneration(0)
        #expect(!secret.showsSecret && secret.field.currentEditor() == nil)
        #expect(!secret.field.isEditable && !eye.accessibilityPerformPress())
        #expect(model.session.password == "xyz")
        page.setEntryGeneration(2)
        let live = try edit(secret.field, window: window)
        let undo = try #require(live.undoManager)
        replace("test", in: live)
        try #require(undo.canUndo)
        let clear = try action("清空所有内容", in: page.view)
        try #require(clear.accessibilityPerformPress())
        #expect(!model.session.hasAnyContent && !clear.isEnabled)
        #expect(secret.field.stringValue.isEmpty && !secret.showsSecret)
        #expect(!undo.canUndo && !undo.canRedo)
    }

    @Test func basicAuthTransfersOnlyValidResultsAndRemasksParsedPasswords() throws {
        let repository = ToolWorkspaceRepository()
        let model = repository.model(for: BasicAuthToolWorkspaceModel.key)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let (window, page) = try mount(BasicAuthToolWorkspaceModel.toolID, repository: repository, board: board)
        defer { window.close() }
        let username = try #require(all(ToolInputView.self, in: page.view).first?.field)
        let password = try #require(all(ToolSecureInput.self, in: page.view).first)
        let transfer = try action("在解析中打开", in: page.view)
        let output = try #require(all(ToolTextOutput.self, in: page.view).first?.textView)
        #expect(page.initialFocus === username && !transfer.isEnabled)
        let user = try edit(username, window: window)
        replace("a:b", in: user)
        #expect(all(ToolInputDiagnostic.self, in: page.view).count == 1)
        #expect(!transfer.isEnabled && output.string.isEmpty)
        replace("user", in: user)
        let pass = try edit(password.field, window: window)
        replace("pass", in: pass)
        #expect(all(ToolInputDiagnostic.self, in: page.view).isEmpty)
        #expect(output.string == model.session.output && !output.isEditable)
        let headerCopy = try action("复制", in: page.view)
        try #require(headerCopy.accessibilityPerformPress())
        #expect(board.string(forType: .string) == model.session.output)
        try #require(transfer.accessibilityPerformPress())
        let parser = try #require(all(ToolTextEditor.self, in: page.view).first?.textView)
        #expect(username.stringValue.isEmpty && user.string.isEmpty)
        #expect(user.undoManager?.canUndo == false && user.undoManager?.canRedo == false)
        #expect(model.session.mode == .parse && model.session.parsedCredentials?.username == "user")
        #expect(window.firstResponder === parser && parser.string == model.session.output)
        #expect(!headerCopy.accessibilityPerformPress() && password.field.stringValue.isEmpty)
        let rows = all(ToolResultLabel.self, in: page.view)
        let value = try #require(rows.first { $0.accessibilityLabel() == "密码" })
        let copy = try #require(all(ToolActionButton.self, in: page.view).first { $0.accessibilityIdentifier() == "basic.password.copy" })
        #expect(value.stringValue == "••••••••" && !value.isSelectable)
        #expect(!copy.accessibilityPerformPress() && !copy.isEnabled && copy.isHidden)
        let reveal = try action("显示密码", in: page.view)
        try #require(reveal.accessibilityPerformPress())
        #expect(value.stringValue == "pass" && value.isSelectable)
        page.setEntryGeneration(1)
        #expect(value.stringValue == "pass" && value.isSelectable && copy.isEnabled)
        try #require(copy.accessibilityPerformPress())
        #expect(board.string(forType: .string) == "pass")
        let changes = board.changeCount
        page.setEntryGeneration(0)
        #expect(value.stringValue == "••••••••" && !copy.accessibilityPerformPress())
        #expect(!parser.isEditable && !reveal.accessibilityPerformPress())
        page.setEntryGeneration(2)
        #expect(!value.isSelectable && !copy.accessibilityPerformPress() && board.changeCount == changes)
        try #require(reveal.accessibilityPerformPress())
        try #require(window.makeFirstResponder(parser))
        replace("***", in: parser)
        #expect(model.session.parseError != nil && value.stringValue == "••••••••")
        #expect(!copy.accessibilityPerformPress())
        let back = try action("用于生成", in: page.view)
        #expect(!back.isEnabled && all(ToolInputDiagnostic.self, in: page.view).count == 1)
        replace("Og==", in: parser)
        try #require(back.accessibilityPerformPress())
        #expect(model.session.mode == .generate && model.session.generateHasImportedCredentials)
        #expect(model.session.username.isEmpty && model.session.password.isEmpty)
        #expect(output.string == model.session.output && !output.string.isEmpty)
        #expect(!password.showsSecret && window.firstResponder === username.currentEditor())
        let clear = try action("清空所有内容", in: page.view)
        let editor = try edit(username, window: window)
        replace("draft", in: editor)
        try #require(editor.undoManager?.canUndo == true)
        try #require(clear.accessibilityPerformPress())
        #expect(model.session == BasicAuthWorkspaceSession())
        #expect(username.stringValue.isEmpty && editor.string.isEmpty)
        #expect(editor.undoManager?.canUndo == false && editor.undoManager?.canRedo == false)
        #expect(parser.string.isEmpty && output.string.isEmpty && !clear.isEnabled)
        #expect(board.changeCount == changes)

        let parse = try action("解析", in: page.view)
        let generate = try action("生成", in: page.view)
        try #require(parse.accessibilityPerformPress())
        replace("draft", in: parser)
        let undo = try #require(parser.undoManager)
        try #require(undo.canUndo)
        undo.undo()
        try #require(parser.string.isEmpty && undo.canRedo)
        try #require(generate.accessibilityPerformPress())
        #expect(!undo.canUndo && !undo.canRedo)
    }

    @Test func jwtDetailsWrapLongClaimsAndExposeStatusWithoutStaleRows() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 740, height: 588),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let page = ToolPageView("JWT", subtitle: "", semantic: .structuredOutputReading)
        let claims = JWTResultDetails(frame: .zero)
        let check = JWTResultDetails(frame: .zero)
        page.addSection(claims) { claims.height(for: $0) }
        page.addSection(check) { check.height(for: $0) }
        window.contentView = page
        page.isLive = true
        claims.displayClaims([], waiting: true)
        check.displayCheck(nil)
        func visibleLabels(in view: NSView) -> [String] {
            all(NSTextField.self, in: view).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
        }
        #expect(visibleLabels(in: claims).contains("等待解析"))
        #expect(claims.height(for: 640) == 192)
        #expect(visibleLabels(in: check).contains("等待检查"))
        claims.displayClaims([], waiting: false)
        #expect(visibleLabels(in: claims).contains("无注册声明"))
        let prefix = String(repeating: "a", count: 360)
        func insight(_ suffix: String) -> JWTRegisteredClaimInsight {
            .init(kind: .issuer, displayValue: prefix + suffix, explanation: "原始值", status: .informational)
        }
        claims.displayClaims([insight("é")], waiting: false)
        let wide = claims.height(for: 640)
        let narrow = claims.height(for: 300)
        #expect(narrow > wide)
        let first = try #require(all(ToolResultLabel.self, in: claims).first)
        #expect(first.isSelectable && first.frame.height > 40)
        #expect(first.accessibilityLabel() == "签发方 iss：\(prefix)é，原始值")
        claims.displayClaims([insight("é")], waiting: false)
        #expect(all(ToolResultLabel.self, in: claims).first === first)
        claims.displayClaims([insight("e\u{301}")], waiting: false)
        let updated = try #require(all(ToolResultLabel.self, in: claims).first)
        #expect(updated.stringValue.utf8.elementsEqual((prefix + "e\u{301}").utf8))
        page.isLive = false
        #expect(!updated.isSelectable)
        page.isLive = true
        #expect(updated.isSelectable)
        check.displayCheck(.init(
            signature: .init(title: "签名", message: "通过", status: .passed),
            timeClaims: .init(title: "时间", message: "已过期", status: .failed),
            scopeStatement: "仅本地",
            details: [.init(name: "exp", status: .warning, message: "过期", category: .expiration)]
        ))
        let labels = visibleLabels(in: check)
        #expect(labels.contains("检查明细") && labels.contains("exp：过期"))
        #expect(all(NSTextField.self, in: check).contains { $0.accessibilityLabel() == "检查范围：仅本地" })
        let icons = all(NSImageView.self, in: check).filter { !$0.isHiddenOrHasHiddenAncestor }
        #expect(icons.count == 3 && icons.allSatisfy { $0.image != nil })
        let fullHeight = check.height(for: 640)
        check.displayCheck(nil)
        #expect(check.height(for: 640) < fullHeight)
        #expect(visibleLabels(in: check).contains("等待检查") && !visibleLabels(in: check).contains("exp：过期"))
        claims.displayClaims([], waiting: true)
        #expect(all(ToolResultLabel.self, in: claims).isEmpty && !updated.isSelectable)
    }

    @Test func encryptionRoundTripsExactInputInvalidatesStaleOutputAndGatesShortcut() async throws {
        let repository = ToolWorkspaceRepository()
        let model = repository.model(for: TextEncryptionToolWorkspaceModel.key)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let (window, page) = try mount(TextEncryptionToolWorkspaceModel.toolID, repository: repository, board: board)
        defer { window.close() }
        let workbench = try #require(all(ToolTextConversionView.self, in: page.view).first)
        let secret = try #require(all(ToolSecureInput.self, in: page.view).first)
        let menu = try #require(all(ToolOptionMenu.self, in: page.view).first?.popup)
        let run = try action("加密（⌘↩）", in: page.view)
        let clear = try action("清空", in: page.view)
        let input = workbench.editor.textView
        #expect(!clear.isEnabled && run.keyEquivalent == "\r" && run.keyEquivalentModifierMask == .command)
        #expect(menu.itemTitles == TextEncryptionService.Algorithm.allCases.map(\.displayName))
        #expect(workbench.workspaceSemantic == .securityTransformWorkspace)
        let original = "e\u{301} 中文\n🙂"
        try #require(window.makeFirstResponder(input))
        replace(original, in: input)
        try #require(run.accessibilityPerformPress())
        #expect(model.error == "加密口令不能为空。")
        #expect(all(ToolInputDiagnostic.self, in: page.view).count == 1)
        let editor = try edit(secret.field, window: window)
        replace("local test", in: editor)
        #expect(model.error == nil)
        try #require(run.accessibilityPerformPress())
        try await waitUntil(timeout: .seconds(10)) { !model.output.isEmpty || model.error != nil }
        let cipher = model.output
        try #require(!cipher.isEmpty && model.error == nil)
        #expect(workbench.outputView.string == cipher && !workbench.outputView.isEditable)
        let copy = try action("复制", in: workbench)
        try #require(copy.accessibilityPerformPress())
        #expect(board.string(forType: .string) == cipher)
        let decrypt = try action("解密", in: page.view)
        try #require(decrypt.accessibilityPerformPress())
        #expect(model.mode == "dec" && model.input == cipher && model.output.isEmpty)
        #expect(input.string == cipher && !copy.isEnabled)
        try #require(run.accessibilityPerformPress())
        try await waitUntil(timeout: .seconds(10)) { !model.output.isEmpty || model.error != nil }
        #expect(model.output.utf8.elementsEqual(original.utf8))
        #expect(workbench.outputView.string.utf8.elementsEqual(original.utf8))
        model.password = "different"
        #expect(model.output.isEmpty && workbench.outputView.string.isEmpty)
        try #require(run.accessibilityPerformPress())
        try await waitUntil(timeout: .seconds(10)) { !model.output.isEmpty || model.error != nil }
        #expect(model.error != nil && model.output.isEmpty && !copy.isEnabled)
        let encrypt = try action("加密", in: page.view)
        try #require(encrypt.accessibilityPerformPress())
        menu.selectItem(at: 1)
        try #require(menu.sendAction(menu.action, to: menu.target))
        #expect(model.algorithm == TextEncryptionService.Algorithm.aes.rawValue)
        let warning = try action("警告：当前算法安全性较弱。", in: page.view)
        try #require(warning.accessibilityPerformPress())
        let reveal = try action("显示加密口令", in: page.view)
        try #require(reveal.accessibilityPerformPress())
        page.setEntryGeneration(0)
        #expect(run.keyEquivalent.isEmpty && !run.accessibilityPerformPress())
        #expect(!menu.isEnabled && !secret.showsSecret && !secret.field.isEditable)
        #expect(!input.isEditable && !clear.accessibilityPerformPress())
        page.setEntryGeneration(2)
        #expect(!secret.showsSecret && secret.field.stringValue == model.password)
        #expect(run.keyEquivalent == "\r" && menu.isEnabled && input.string == cipher)
        try #require(window.makeFirstResponder(input))
        input.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0),
                            replacementRange: NSRange(location: input.string.utf16.count, length: 0))
        try #require(input.hasMarkedText())
        try #require(clear.accessibilityPerformPress())
        #expect(model.input.isEmpty && model.output.isEmpty && model.error == nil && model.password.isEmpty)
        #expect(!input.hasMarkedText() && input.string.isEmpty)
        #expect(!clear.isEnabled && !copy.isEnabled && secret.field.stringValue.isEmpty)
        #expect(input.undoManager?.canUndo == false && input.undoManager?.canRedo == false)
    }
}
