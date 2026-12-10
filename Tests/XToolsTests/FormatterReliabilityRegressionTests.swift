import AppKit
import Testing
@testable import XTools
@testable import XToolsCore

struct FormatterReliabilityRegressionTests {
    @Test func sqlErrorsReferToOriginalWhitespaceAndUnicode() throws {
        for prefix in ["\n\n", "\r\n\r\n", " \t\n\n"] {
            let input = prefix + "SELECT '👩‍💻e\u{301}', (1"
            let diagnostic = try #require(failure(input) { try SQLFormatting.format($0) })
            #expect(diagnostic.line == 3)
            #expect(diagnostic.column == 14)
        }
    }

    @Test func xmlErrorsReferToOriginalLinesAfterTrimAndEncodingNormalization() throws {
        for prefix in ["\n\n", "\r\n\r\n", " \t\n\n"] {
            let input = prefix + "<?xml version=\"1.0\" encoding=\"UTF-16\"?>\n<root><item></root>"
            let diagnostic = try #require(failure(input) { try XMLFormatting.format($0) })
            #expect(diagnostic.line == 4)
        }
    }

    @Test func unclosedJSONDoesNotExposeDynamicKeysInPrimaryDiagnostic() throws {
        let sentinel = "SENSITIVE_SENTINEL_123"
        let input = "{\"\(sentinel)\": {"
        let diagnostic = try #require(failure(input) { try JSONFormatting.minify($0) })
        #expect(!diagnostic.message.contains(sentinel))
        #expect(!diagnostic.workspaceMessage.contains(sentinel))
        #expect(!(diagnostic.suggestion ?? "").contains(sentinel))
        #expect(diagnostic.line == 1)
    }

    private func failure(_ input: String, operation: (String) throws -> String) -> FormatDiagnostic? {
        if case .failed(let diagnostic) = FormatRunner.run(input, produce: operation) { return diagnostic }
        Issue.record("Expected invalid source to produce a diagnostic")
        return nil
    }
}

@MainActor
struct FormatterExactInputRegressionTests {
    @Test func allFormatterModelsInvalidateResultsForCanonicalEquivalentEdits() {
        let defaults = UserDefaults(suiteName: "FormatterExactInputRegressionTests.\(UUID())")!
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let json = repository.model(for: JSONFormatterToolWorkspaceModel.key)
        let xml = repository.model(for: XMLFormatterToolWorkspaceModel.key)
        let sql = repository.model(for: SQLPrettifyToolWorkspaceModel.key)
        let yaml = repository.model(for: YAMLPrettifyToolWorkspaceModel.key)
        let pairs: [(IndexFormatExecutionSession, (String) -> Void)] = [
            (json.execution, { json.input = $0 }), (xml.execution, { xml.input = $0 }),
            (sql.execution, { sql.input = $0 }), (yaml.execution, { yaml.input = $0 })
        ]
        for (session, setInput) in pairs {
            for (before, after) in [("café", "cafe\u{301}"), ("cafe\u{301}", "café")] {
                setInput(before)
                session.invalidate(resetTo: FormatBinding(output: before))
                setInput(after)
                #expect(!session.isOutputFresh)
                #expect(session.hasStaleResult)
            }
        }
    }

    @Test func nativeEditsPublishExactUnicodeAndInvalidateFormatterOutput() {
        let repository = ToolWorkspaceRepository(defaults: UserDefaults(suiteName: "ExactNative.\(UUID())")!)
        let model = repository.model(for: JSONFormatterToolWorkspaceModel.key)
        let coordinator = ToolTextEditor(placeholder: "", semantic: .structuredEditorTransform) { model.input = $0 }
        let textView = coordinator.textView
        for (before, after) in [("café", "cafe\u{301}"), ("cafe\u{301}", "café")] {
            model.input = before
            model.execution.invalidate(resetTo: FormatBinding(output: before))
            textView.string = after
            coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: textView))
            #expect(model.input.utf8.elementsEqual(after.utf8))
            #expect(!model.execution.isOutputFresh)
        }
    }

    @Test func externalUnicodeUpdatesReuseNativeEditorAndDeliverExactBytes() async throws {
        let hosting = ToolTextEditor(placeholder: "", semantic: .structuredEditorTransform) { _ in }
        hosting.display("café")
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 260)
        hosting.layoutSubtreeIfNeeded()
        let native = try #require(findEditor(hosting))
        for text in ["cafe\u{301}", "café"] {
            hosting.display(text)
            for _ in 0..<40 {
                hosting.layoutSubtreeIfNeeded()
                if native.string.utf8.elementsEqual(text.utf8) { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(native.string.utf8.elementsEqual(text.utf8))
            #expect(findEditor(hosting) === native)
        }
    }

    @Test func nativeFormatterSegmentsRetainInputAndRerunOptionsOnTheirOwnOutput() async throws {
        let suite = "FormatterNativeSegments.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let hub = repository.model(for: FormatterHubWorkspaceModel.key)
        let json = repository.model(for: JSONFormatterToolWorkspaceModel.key)
        let xml = repository.model(for: XMLFormatterToolWorkspaceModel.key)
        let yaml = repository.model(for: YAMLPrettifyToolWorkspaceModel.key)
        let sql = repository.model(for: SQLPrettifyToolWorkspaceModel.key)
        let controller = FormatterHubPageController(repository: repository)
        controller.reduceMotion = true
        let root = controller.view
        root.frame = NSRect(x: 0, y: 0, width: 760, height: 550)
        let window = NSWindow(contentRect: root.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = root
        controller.setEntryGeneration(1)
        defer { controller.setEntryGeneration(0); window.contentView = nil }
        func control<T: NSView>(_ type: T.Type, _ label: String, in view: NSView) -> T? {
            if let item = view as? T, item.accessibilityLabel() == label { return item }
            for child in view.subviews {
                if let item = control(type, label, in: child) { return item }
            }
            return nil
        }
        func press(_ label: String) throws {
            root.layoutSubtreeIfNeeded()
            let button = try #require(control(ToolActionButton.self, label, in: root))
            try #require(button.accessibilityPerformPress())
        }
        func run(_ source: String, execution: IndexFormatExecutionSession) async throws {
            let input = try #require(controller.initialFocus as? NSTextView)
            input.insertText(source, replacementRange: NSRange(location: 0, length: 0))
            try await waitUntil(timeout: .seconds(3)) {
                control(ToolActionButton.self, "格式化（⌘↩）", in: root)?.isEnabled == true
            }
            try press("格式化（⌘↩）")
            try await waitUntil(timeout: .seconds(3)) {
                execution.isOutputFresh && !execution.isRunning && !execution.binding.output.isEmpty
            }
            #expect(execution.binding.error == nil)
        }
        let source = #"{"n":42}"#
        try await run(source, execution: json.execution)
        let options = try #require(control(NSPopUpButton.self, "处理选项", in: root)?.menu)
        let escape = try #require(options.item(withTitle: "转义"))
        options.performActionForItem(at: options.index(of: escape))
        try await waitUntil(timeout: .seconds(3)) { json.escape && json.execution.isOutputFresh }
        #expect(json.output.contains("\\\"n\\\""))
        let unescape = try #require(options.item(withTitle: "去转义"))
        options.performActionForItem(at: options.index(of: unescape))
        #expect(!json.escape && json.unescape)
        options.performActionForItem(at: options.index(of: unescape))
        try await waitUntil(timeout: .seconds(3)) { !json.unescape && json.execution.isOutputFresh }
        try press("XML")
        try await run("<root><a>1</a></root>", execution: xml.execution)
        try press("压缩")
        try await waitUntil(timeout: .seconds(3)) { xml.formatMode == .compact && xml.execution.isOutputFresh }
        #expect(!xml.execution.binding.output.contains("\n"))
        try press("YAML")
        try await run("z: 1\na: 2", execution: yaml.execution)
        let toggle = try #require(control(NSSwitch.self, "Key 排序", in: root))
        toggle.performClick(nil)
        try await waitUntil(timeout: .seconds(3)) { yaml.sortKeys && yaml.execution.isOutputFresh }
        #expect(yaml.execution.binding.output.hasPrefix("a: 2"))
        try press("SQL")
        try await run("SELECT name FROM users", execution: sql.execution)
        try press("小写")
        try await waitUntil(timeout: .seconds(3)) { sql.keywordCase == .lower && sql.execution.isOutputFresh }
        #expect(sql.output.hasPrefix("select"))
        try press("JSON")
        #expect(hub.segment == .json)
        #expect((controller.initialFocus as? NSTextView)?.string == source)
        #expect(json.output.contains("\"n\""))
        try press("清空")
        #expect(json.input.isEmpty && json.output.isEmpty)
        #expect(!xml.input.isEmpty && !yaml.input.isEmpty && !sql.input.isEmpty)
    }

    private func findEditor(_ view: NSView) -> NSTextView? {
        if let editor = view as? NSTextView { return editor }
        return view.subviews.lazy.compactMap { findEditor($0) }.first
    }
}
