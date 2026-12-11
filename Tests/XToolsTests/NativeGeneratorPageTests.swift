import AppKit
import Testing
import XToolsCore
@testable import XTools

@MainActor
@Suite(.serialized)
struct NativeGeneratorPageTests {
    private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.compactMap { $0 as? T } + view.subviews.flatMap { all(type, in: $0) }
    }

    private func button(_ label: String, in page: ToolPageController) throws -> ToolActionButton {
        try #require(all(ToolActionButton.self, in: page.view).first { $0.accessibilityLabel() == label })
    }

    private func mount(
        _ exercise: @MainActor (ToolPageController, ToolWorkspaceRepository, NSPasteboard) async throws -> Void
    ) async throws {
        let suite = "NativeGenerator.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let tool = try #require(ToolRegistry.default.tool(for: GeneratorHubWorkspaceModel.toolID))
        let build = tool.pageFactory
        let page = build(repository)
        let board = NSPasteboard.withUniqueName()
        page.pasteboard = board
        page.reduceMotion = true
        let frame = NSRect(x: 0, y: 0, width: 740, height: 588)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        page.view.frame = frame
        window.contentViewController = page
        window.makeKeyAndOrderFront(nil)
        page.setEntryGeneration(1)
        defer {
            page.setEntryGeneration(0)
            window.orderOut(nil)
            window.contentViewController = nil
            board.releaseGlobally()
        }
        try await waitUntil { !all(IndexTokenGeneratorSegment.self, in: page.view).isEmpty }
        page.view.layoutSubtreeIfNeeded()
        try await exercise(page, repository, board)
    }

    @Test func generateUsesTheLengthStillInTheFieldEditor() async throws {
        try await mount { page, repository, _ in
            let window = try #require(page.view.window)
            @MainActor func editLength(_ value: String) throws {
                let input = try #require(all(ToolNumberInput.self, in: page.view).first)
                try #require(window.makeFirstResponder(input.field))
                let editor = try #require(input.field.currentEditor() as? NSTextView)
                editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                try #require(editor.string == value)
            }
            let token = repository.model(for: TokenGeneratorToolWorkspaceModel.key)
            let hex = try button("Hex", in: page)
            try #require(hex.accessibilityPerformPress())
            try editLength("23")
            let generate = try button("生成 Token（⌘↩）", in: page)
            try #require(generate.accessibilityPerformPress())
            #expect(token.length == 23)
            #expect(token.tokens.first?.count == 46)
            repository.model(for: GeneratorHubWorkspaceModel.key).segment = .password
            try await waitUntil { !all(IndexPasswordGeneratorSegment.self, in: page.view).isEmpty }
            let password = repository.model(for: PasswordGeneratorToolWorkspaceModel.key)
            try editLength("37")
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
            ))
            try #require(window.performKeyEquivalent(with: event))
            #expect(password.length == 37)
            #expect(password.passwords.first?.value.count == 37)
            let result = password.passwords.map(\.value)
            window.makeFirstResponder(nil)
            #expect(password.passwords.map(\.value) == result)
        }
    }

    @Test func tokenModeSwitchesWrapLongValuesAndDisableCopyOnInvalidRecipe() async throws {
        try await mount { page, repository, board in
            let model = repository.model(for: TokenGeneratorToolWorkspaceModel.key)
            let length = try #require(all(ToolNumberInput.self, in: page.view).first)
            let options = all(NSSwitch.self, in: page.view)
            #expect(options.count == 4)
            #expect(model.tokens.count == 1)
            let base64 = try button("Base64url", in: page)
            try #require(base64.accessibilityPerformPress())
            #expect(model.mode == .base64URL)
            #expect(length.field.accessibilityLabel() == "字节数")
            #expect(options.allSatisfy { !$0.isEnabled && $0.isHiddenOrHasHiddenAncestor })
            let hex = try button("Hex", in: page)
            try #require(hex.accessibilityPerformPress())
            length.field.stringValue = "512"
            length.commit()
            page.view.layoutSubtreeIfNeeded()
            #expect(model.mode == .hex)
            #expect(model.tokens.first?.count == 1024)
            let label = try #require(all(ToolResultLabel.self, in: page.view).first)
            #expect(label.frame.height > 44 && label.isSelectable)
            let item = try button("复制此 Token", in: page)
            try #require(item.accessibilityPerformPress())
            let copiedRow = board.string(forType: .string) == model.tokens.first
            #expect(copiedRow)
            let characterSet = try button("字符集", in: page)
            try #require(characterSet.accessibilityPerformPress())
            #expect(length.field.accessibilityLabel() == "长度")
            #expect(options.allSatisfy { $0.isEnabled && !$0.isHiddenOrHasHiddenAncestor })
            for control in options where control.state == .on {
                control.state = .off
                try #require(control.sendAction(control.action, to: control.target))
            }
            #expect(model.tokens.isEmpty && model.error == TokenGenerator.Failure.emptyCharacterSet.errorDescription)
            let copy = try button("全部复制", in: page)
            #expect(!copy.isEnabled)
            #expect(!item.accessibilityPerformPress())
            #expect(all(ToolResultLabel.self, in: page.view).isEmpty)
            let digits = try #require(options.first { $0.accessibilityLabel() == "0-9" })
            digits.state = .on
            try #require(digits.sendAction(digits.action, to: digits.target))
            #expect(copy.isEnabled && model.error == nil)
            #expect(model.tokens.first?.allSatisfy(\.isNumber) == true)
        }
    }

    @Test func switchingAndParkingRetainEachRecipeAndRevokePreviousActions() async throws {
        try await mount { page, repository, board in
            let hub = repository.model(for: GeneratorHubWorkspaceModel.key)
            let token = repository.model(for: TokenGeneratorToolWorkspaceModel.key)
            let firstTokens = token.tokens
            let oldAction = try button("生成 Token（⌘↩）", in: page)
            #expect(oldAction.keyEquivalent == "\r" && oldAction.keyEquivalentModifierMask == .command)
            hub.segment = .uuid
            try await waitUntil { !all(IndexUUIDGeneratorSegment.self, in: page.view).isEmpty }
            #expect(!oldAction.accessibilityPerformPress())
            let uuid = repository.model(for: UUIDGeneratorToolWorkspaceModel.key)
            let version = try button("v7", in: page)
            try #require(version.accessibilityPerformPress())
            #expect(uuid.version == .v7 && uuid.values.count == uuid.quantity)
            #expect(uuid.values.allSatisfy { $0.dropFirst(14).first == "7" })
            #expect(all(NSTextField.self, in: page.view).contains { $0.stringValue.hasPrefix("上次生成 ") })
            let uuidSnapshot = uuid.values
            hub.segment = .password
            try await waitUntil { !all(IndexPasswordGeneratorSegment.self, in: page.view).isEmpty }
            let password = repository.model(for: PasswordGeneratorToolWorkspaceModel.key)
            let exclusion = try #require(all(NSSwitch.self, in: page.view).first { $0.accessibilityLabel() == "排除易混淆" })
            exclusion.state = .off
            try #require(exclusion.sendAction(exclusion.action, to: exclusion.target))
            #expect(!password.excludeAmbiguous && password.passwords.count == password.quantity)
            let copy = try button("全部复制", in: page)
            try #require(copy.accessibilityPerformPress())
            let passwords = password.passwords.map(\.value)
            let copiedAll = board.string(forType: .string) == passwords.joined(separator: "\n")
            #expect(copiedAll)
            let run = try button("生成密码（⌘↩）", in: page)
            let copiedAt = board.changeCount
            page.setEntryGeneration(0)
            #expect(!run.accessibilityPerformPress() && !copy.accessibilityPerformPress())
            #expect(!exclusion.isEnabled && run.keyEquivalent.isEmpty && board.changeCount == copiedAt)
            page.setEntryGeneration(2)
            try await waitUntil { !all(IndexPasswordGeneratorSegment.self, in: page.view).isEmpty }
            let retainedPasswords = passwords == password.passwords.map(\.value)
            #expect(retainedPasswords)
            hub.segment = .uuid
            try await waitUntil { !all(IndexUUIDGeneratorSegment.self, in: page.view).isEmpty }
            let retainedUUIDs = uuidSnapshot == uuid.values
            #expect(retainedUUIDs)
            hub.segment = .token
            try await waitUntil { !all(IndexTokenGeneratorSegment.self, in: page.view).isEmpty }
            let retainedTokens = firstTokens == token.tokens
            #expect(retainedTokens)
        }
    }
}
