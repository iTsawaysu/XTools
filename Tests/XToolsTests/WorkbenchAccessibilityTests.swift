import AppKit
import SwiftUI
import Testing
@testable import XTools
@testable import XToolsCore

@Suite(.serialized)
@MainActor
struct WorkbenchAccessibilityTests {
    @Test(arguments: [false, true])
    func regexWindowHighlightsLocatesAndClearsResults(_ reduceMotion: Bool) async throws {
        let suite = "RegexWindow.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let workspace = repository.model(for: RegexToolWorkspaceModel.key)
        let viewModel = RootViewModel()
        viewModel.autoResumeLastTool = true
        viewModel.selectedToolID = "regex-tester"
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        let hosting = NSHostingView(rootView: RootView(
            viewModel: viewModel, defaults: defaults, workspaceRepository: repository
        )
        .environment(\.accessibilityEnabled, true)
        .environment(\._accessibilityReduceMotion, reduceMotion)
        .environment(\.toolPasteboard, pasteboard))
        hosting.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        func match(_ ordinal: Int) -> AccessibilityTestElement? {
            guard let row = accessibleElements(in: window).first(where: {
                $0.label?.hasPrefix("匹配 \(ordinal)，范围") == true
            }) else { return nil }
            if row.role == NSAccessibility.Role.button.rawValue { return row }
            return row.children.first { $0.role == NSAccessibility.Role.button.rawValue }
        }
        func wait(_ stage: String, until condition: () -> Bool) async throws {
            try await waitUntil(hosting, stage: stage, diagnostics: {
                "editorUTF16=\(findEditor(hosting)?.string.utf16.count ?? -1) AX=\(accessibleElements(in: window).compactMap(\.label).map { String($0.prefix(100)) }.prefix(40))"
            }, condition)
        }

        try await wait("Regex native editor") { findEditor(hosting) != nil }
        try await activateSwiftUIAccessibilityClient()
        let editor = try #require(findEditor(hosting))
        let scrollView = try #require(editor.enclosingScrollView)
        let source = "first\n" + String(repeating: "unmatched text\n", count: 200) + "👩‍💻 e\u{301} tail\n"
        let accent = (source as NSString).range(of: "\u{301}", options: .literal)
        try #require(accent.location != NSNotFound)
        workspace.text = source
        workspace.pattern = #"first|\u0301"#
        try await wait("rendered matches and exact UTF-16 highlights") {
            editor.string.utf16.elementsEqual(source.utf16)
                && match(1) != nil && match(2) != nil
                && editor.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: 0, effectiveRange: nil) != nil
                && editor.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: accent.location, effectiveRange: nil) != nil
        }
        let manager = try #require(editor.layoutManager)
        #expect(manager.temporaryAttribute(.backgroundColor, atCharacterIndex: accent.location - 1, effectiveRange: nil) == nil)
        #expect(manager.temporaryAttribute(.underlineStyle, atCharacterIndex: accent.location, effectiveRange: nil) == nil)

        editor.scrollRangeToVisible(NSRange(location: 0, length: 1))
        let startY = scrollView.contentView.bounds.minY
        let second = try #require(match(2))
        try #require(second.press())
        try await wait("row press scrolls and underlines its exact range") {
            scrollView.contentView.bounds.minY > startY + scrollView.contentView.bounds.height
                && manager.temporaryAttribute(.underlineStyle, atCharacterIndex: accent.location, effectiveRange: nil) != nil
        }
        #expect(manager.temporaryAttribute(.underlineStyle, atCharacterIndex: accent.location - 1, effectiveRange: nil) == nil)
        let selected = try #require(match(2))
        try #require(selected.press())
        try await wait("second press removes active underline but keeps matches") {
            manager.temporaryAttribute(.underlineStyle, atCharacterIndex: accent.location, effectiveRange: nil) == nil
                && manager.temporaryAttribute(.backgroundColor, atCharacterIndex: accent.location, effectiveRange: nil) != nil
        }

        let clear = try #require(findAction("清空工作区", in: window))
        try #require(clear.press())
        try await wait("clear removes matches and editor text") {
            editor.string.isEmpty && match(1) == nil && match(2) == nil
                && accessibleText(in: window).contains("输入正则表达式后显示匹配。")
        }
        workspace.text = "unmatched text"
        workspace.pattern = "absent"
        try await wait("new unmatched text has no retained highlight or rows") {
            editor.string == "unmatched text" && match(1) == nil
                && accessibleText(in: window).contains("未找到匹配。")
        }
        #expect(manager.temporaryAttribute(.backgroundColor, atCharacterIndex: 0, effectiveRange: nil) == nil)
    }

    @Test func clipboardSuggestionOpensRegisteredXMLWorkspaceSegment() async throws {
        try await assertRegisteredXMLClipboardRoute(returningToDashboard: false)
    }

    @Test func dashboardClipboardSuggestionOpensRegisteredXMLWorkspaceSegment() async throws {
        try await assertRegisteredXMLClipboardRoute(returningToDashboard: true)
    }

    private func assertRegisteredXMLClipboardRoute(returningToDashboard: Bool) async throws {
        let suite = "ClipboardXMLDeepLink.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let workspace = repository.model(for: FormatterHubWorkspaceModel.key)
        let viewModel = RootViewModel()
        viewModel.autoResumeLastTool = true
        viewModel.selectedToolID = "http-status-codes"
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        try #require(pasteboard.setString("<note><to>a</to></note>", forType: .string))
        #expect(workspace.segment == .json)

        let hosting = NSHostingView(rootView: RootView(
            viewModel: viewModel, defaults: defaults, workspaceRepository: repository
        )
        .environment(\.accessibilityEnabled, true)
        .environment(\._accessibilityReduceMotion, true)
        .environment(\.toolPasteboard, pasteboard))
        hosting.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        // 先完成宿主与 AX 客户端就绪，Dashboard 画面出现不代表滚动 AX 子树已发布。
        try await activateSwiftUIAccessibilityClient()

        let label = "打开 格式化"
        let diagnostics: () -> String = {
            "selected=\(String(describing: viewModel.selectedToolID)) segment=\(workspace.segment) "
                + accessibleText(in: window).joined(separator: " | ")
        }
        try await waitUntil(hosting, stage: "detail XML suggestion", diagnostics: diagnostics) {
            findAction(label, in: window) != nil
        }
        #expect(viewModel.selectedToolID == "http-status-codes")
        if returningToDashboard {
            viewModel.selectedToolID = nil
            try await waitUntil(hosting, stage: "Dashboard XML suggestion", diagnostics: diagnostics) {
                findAction("搜索工具、命令或操作", in: window) != nil
                    && findAction(label, in: window) != nil
            }
            #expect(viewModel.selectedToolID == nil)
            #expect(workspace.segment == .json)
        }
        let open = try #require(findAction(label, in: window))
        try #require(open.isEnabled)
        try #require(!open.frame.isEmpty)
        try #require(open.press())
        try await waitUntil(hosting, stage: "registered XML workspace segment", diagnostics: diagnostics) {
            viewModel.selectedToolID == "formatter"
                && workspace.segment == .xml
                && findAction(label, in: window) == nil
        }
        #expect(defaults.object(forKey: "tools.formatter.segment.v1") as? String == "xml")
    }

    @Test func detailClipboardBannerUpdatesInTheHostedWindow() async throws {
        let monitor = SmartPasteMonitor()
        let repository = ToolWorkspaceRepository()
        let registry = ToolRegistry.default
        let pasteboard = NSPasteboard(name: .init("DetailClipboardTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        var opened: SmartPasteMonitor.Suggestion?
        let hosting = NSHostingView(rootView: ToolDetailHostView(
            registry: registry, selectedToolID: "http-status-codes", dashboardStore: nil,
            workspaceRepository: repository, favorites: FavoritesStore(), routing: DetailClipboardTestRouting(),
            smartPaste: monitor, onOpenClipboardSuggestion: { opened = $0 }
        )
        .environmentObject(repository)
        .environment(\.accessibilityEnabled, true))
        hosting.frame = NSRect(x: 0, y: 0, width: 1100, height: 700)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        pasteboard.clearContents()
        pasteboard.setString(#"{"name":"x"}"#, forType: .string)
        monitor.refresh(registry: registry, pasteboard: pasteboard)
        let suggestion = try #require(monitor.suggestion)
        let openLabel = "打开 \(suggestion.toolTitle)"
        let diagnostics: () -> String = { self.accessibleText(in: window).joined(separator: " | ") }
        try await waitUntil(hosting, stage: "clipboard suggestion visible", diagnostics: diagnostics) {
            findAction(openLabel, in: window) != nil
        }
        let open = try #require(findAction(openLabel, in: window))
        #expect(open.press())
        try await waitUntil(hosting, stage: "clipboard suggestion dispatched", diagnostics: diagnostics) {
            opened == suggestion
        }
        #expect(findAction("忽略这个建议", in: window)?.press() == true)
        try await waitUntil(hosting, stage: "clipboard suggestion dismissed", diagnostics: diagnostics) {
            findAction(openLabel, in: window) == nil
        }
        #expect(monitor.suggestion == nil)
    }

    @Test(arguments: [false, true], [false, true])
    func actionHelpStaysWithItsButtonAndTracksCopyFeedback(dark: Bool, converting: Bool) async throws {
        let model = AccessibilityWorkbenchModel()
        let payload = "SELECT 1;"
        let buttonLabel = converting ? "转换（⌘↩）" : "格式化（⌘↩）"
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        func content(isRunning: Bool = false, isOutputFresh: Bool = true) -> some View {
            VStack {
                IndexFormatWorkbench(
                    inputTitle: "SQL 输入", outputTitle: "输出", input: .constant(payload), output: payload,
                    action: converting ? .convert : .format, autoFocus: false,
                    isRunning: isRunning, isOutputFresh: isOutputFresh, onFormat: { model.formatCount += 1 }, onClear: {},
                    showsOutputSave: true
                )
                ToolButton("生成", role: .primary, help: "生成 UUID（⌘↩）", keycap: "⌘↩",
                           accessibilityLabel: "生成 UUID（⌘↩）") {
                    model.formatCount += 1
                }
                IndexStepperInput(value: .constant(1), range: 0...2)
                ToolCopyButton(text: payload, title: "")
            }
            .environment(\.accessibilityEnabled, true)
            .environment(\.toolPasteboard, pasteboard)
            .environment(\.colorScheme, dark ? .dark : .light)
        }
        let hosting = NSHostingView(rootView: content())
        hosting.frame = NSRect(x: 0, y: 0, width: 1100, height: 600)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        func wait(_ stage: String, until condition: () -> Bool) async throws {
            try await waitUntil(hosting, stage: stage, diagnostics: {
                accessibleElements(in: window).map { "\($0.label ?? ""): \($0.help ?? "nil")" }.joined(separator: " | ")
            }, condition)
        }
        try await wait("toolbar help publication") {
            findAction(buttonLabel, in: window)?.help == buttonLabel
                && accessibleElements(in: window).contains {
                    $0.role == NSAccessibility.Role.button.rawValue && $0.label == "复制" && $0.help == "复制全部 (⇧⌘C)"
                }
        }
        let clear = try #require(findAction("清空", in: window))
        #expect(clear.help != "复制全部 (⇧⌘C)")
        #expect(findAction("保存输出", in: window)?.help == "保存输出")
        #expect(findAction("生成 UUID（⌘↩）", in: window)?.help == "生成 UUID（⌘↩）")
        #expect(findAction("减少", in: window)?.help == "减少")
        #expect(findAction("增加", in: window)?.help == "增加")

        let copy = try #require(accessibleElements(in: window).first {
            $0.role == NSAccessibility.Role.button.rawValue && $0.label == "复制" && $0.help == "复制全部 (⇧⌘C)"
        })
        #expect(accessibleElements(in: window).contains {
            $0.role == NSAccessibility.Role.button.rawValue && $0.label == "复制" && $0.help == "复制"
        })
        #expect(copy.isEnabled)
        #expect(copy.press())
        try await wait("successful copy feedback") {
            pasteboard.string(forType: .string) == payload
                && findAction("已复制", in: window)?.help == "已复制"
        }
        #expect(model.formatCount == 0)
        #expect(findAction(buttonLabel, in: window)?.help == buttonLabel)
        #expect(findAction("保存输出", in: window)?.help == "保存输出")
        try await wait("copy help restored after feedback") {
            accessibleElements(in: window).contains {
                $0.role == NSAccessibility.Role.button.rawValue && $0.label == "复制" && $0.help == "复制全部 (⇧⌘C)"
            }
        }
        let format = try #require(findAction(buttonLabel, in: window))
        #expect(format.press())
        try await wait("format dispatch") { model.formatCount == 1 }
        #expect(accessibleElements(in: window).contains {
            $0.role == NSAccessibility.Role.button.rawValue && $0.label == "复制" && $0.help == "复制全部 (⇧⌘C)"
        })

        let runningText = converting ? "正在转换…" : "正在格式化…"
        hosting.rootView = content(isRunning: true)
        try await wait("running status") {
            accessibleText(in: window).contains { $0.contains(runningText) }
        }

        let staleText = converting ? "输入已更改，请重新转换。" : "输入已更改，请重新格式化。"
        hosting.rootView = content(isOutputFresh: false)
        try await wait("stale result status") {
            accessibleText(in: window).contains { $0.contains(staleText) }
        }
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func primaryKeycapPaletteHasReadableContrast(_ appearanceName: NSAppearance.Name) throws {
        let appearance = try #require(NSAppearance(named: appearanceName))
        var foreground: NSColor?
        var surface: NSColor?
        var accent: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            foreground = NSColor(ToolTheme.Keycap.onAccentForeground).usingColorSpace(.sRGB)
            surface = NSColor(ToolTheme.Keycap.onAccentSurface).usingColorSpace(.sRGB)
            accent = NSColor(ToolTheme.accent).usingColorSpace(.sRGB)
        }
        let ink = try #require(foreground)
        let top = try #require(surface)
        let base = try #require(accent)
        func luminance(_ channels: [CGFloat]) -> Double {
            let linear = channels.map { value in
                let value = Double(value)
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
        }
        let inkLuminance = luminance([ink.redComponent, ink.greenComponent, ink.blueComponent])
        let blendedTop = zip(
            [top.redComponent, top.greenComponent, top.blueComponent],
            [base.redComponent, base.greenComponent, base.blueComponent]
        ).map { $0 * top.alphaComponent + $1 * (1 - top.alphaComponent) }
        // Check both the top and its white sheen extreme, independently of the
        // SwiftUI renderer. Real-window visual acceptance remains separate.
        let sheen: CGFloat = appearanceName == .aqua ? 0.5 : 0.08
        for background in [blendedTop, blendedTop.map { $0 * (1 - sheen) + sheen }] {
            let backgroundLuminance = luminance(background)
            let contrast = (max(inkLuminance, backgroundLuminance) + 0.05)
                / (min(inkLuminance, backgroundLuminance) + 0.05)
            #expect(contrast >= 4.5)
        }
    }

    /// These are injected-environment and in-process accessibility contracts.
    /// They do not replace VoiceOver speech, visual contrast or keyboard Tab
    /// traversal acceptance on the user's configured system. The separately
    /// hosted system popover does not inherit this root's test-only semantic
    /// tree activation: its copy button must be checked by an external AX
    /// client against the packaged app, not claimed as covered by this suite.
    @Test(arguments: Array(0..<16))
    func diagnosticActionsRemainAccessibleAcrossAppearancePreferences(_ flags: Int) async throws {
        let preferences = AccessibilityPreferences(flags: flags)
        let model = AccessibilityWorkbenchModel()
        let hosting = NSHostingView(rootView: AccessibilityWorkbenchProbe(model: model)
            // This fixture explicitly enables the SwiftUI semantic tree through
            // the public environment, independently of an external AX client.
            .environment(\.accessibilityEnabled, true)
            .environment(\.colorScheme, preferences.dark ? .dark : .light)
            .environment(\._colorSchemeContrast, preferences.increasedContrast ? .increased : .standard)
            .environment(\._accessibilityReduceMotion, preferences.reduceMotion)
            .environment(\._accessibilityReduceTransparency, preferences.reduceTransparency))
        hosting.frame = NSRect(x: 0, y: 0, width: 1000, height: 500)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: preferences.appearance)
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        func wait(_ stage: String, until condition: () -> Bool) async throws {
            try await waitUntil(hosting, stage: stage, diagnostics: {
                let elements = accessibleElements(in: window)
                let tree = elements.prefix(60).map {
                    let rawTypes = $0.children.map { String(describing: type(of: $0.object)) }.joined(separator: ",")
                    return "\(type(of: $0.object)) \($0.role ?? "nil"):\($0.label ?? ""):\(($0.value ?? "").prefix(100)) children=[\(rawTypes)]"
                }.joined(separator: " | ")
                return "flags=\(flags) expected=\(preferences) observed=\(String(describing: model.observedPreferences)) accessibilityEnabled=\(model.observedAccessibilityEnabled) editor=\(findEditor(hosting) != nil) formatCount=\(model.formatCount) AX=\(tree)"
            }, condition)
        }
        try await wait("environment and native editor") {
            model.observedPreferences == preferences && model.observedAccessibilityEnabled && findEditor(hosting) != nil
        }
        let editor = try #require(findEditor(hosting))
        let scrollView = try #require(editor.enclosingScrollView)
        let originalFrame = scrollView.convert(scrollView.bounds, to: hosting)
        let originalText = editor.string
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(window.makeFirstResponder(editor))

        // Exercise the actual SwiftUI keyboard shortcut through the window,
        // rather than calling the fixture's closure directly.
        let commandReturn = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        ))
        #expect(window.performKeyEquivalent(with: commandReturn))
        try await wait("Command-Return dispatch") { model.formatCount == 1 }
        try await wait("diagnostic accessibility publication") { findAction("查看诊断详情", in: window) != nil }
        #expect(findEditor(hosting) === editor)
        let expectedDiagnosticFrame = NSRect(
            x: originalFrame.minX,
            y: originalFrame.minY + (hosting.isFlipped ? 36 : 0),
            width: originalFrame.width,
            height: originalFrame.height - 36
        )
        // Capture the settled frame, not a subpixel intermediate animation
        // value that would falsely implicate the subsequent details popover.
        try await wait("visible diagnostic geometry") {
            scrollView.convert(scrollView.bounds, to: hosting) == expectedDiagnosticFrame
        }
        let diagnosticFrame = scrollView.convert(scrollView.bounds, to: hosting)
        #expect(diagnosticFrame.minX == originalFrame.minX && diagnosticFrame.width == originalFrame.width)
        #expect(editor.selectedRange() == NSRange(location: 0, length: 0))
        let summaryTexts = accessibleText(in: window)
        #expect(summaryTexts.contains { $0.contains("错误：缺少右括号") })
        #expect(!summaryTexts.contains { $0.contains("PRIVATE_DIAGNOSTIC_EXCERPT") })

        let locate = try #require(findAction("定位问题，第 1 行，第 8 列", in: window))
        #expect(locate.isEnabled)
        #expect(!locate.frame.isEmpty)
        #expect(locate.press())
        try await wait("locate selection") { editor.selectedRange() == NSRange(location: 7, length: 1) }
        #expect(window.firstResponder === editor)
        #expect(editor.string.utf8.elementsEqual(originalText.utf8))

        let details = try #require(findAction("查看诊断详情", in: window))
        #expect(details.isEnabled)
        #expect(!details.frame.isEmpty)
        #expect(details.press())
        try await wait("detail popover accessibility publication") {
            accessibleText(in: window).contains { $0.contains("补全右括号后重试。") }
        }
        // The real popover's selectable AppKit text is available in process;
        // its SwiftUI-only copy action is verified externally on the app build.
        // Do not replace that check with a direct closure call or a fake button.
        #expect(!accessibleText(in: window).contains { $0.contains("PRIVATE_DIAGNOSTIC_EXCERPT") })
        #expect(findEditor(hosting) === editor)
        #expect(scrollView.convert(scrollView.bounds, to: hosting) == diagnosticFrame)

        model.showsDiagnostic = false
        try await wait("diagnostic cleared and space reclaimed") {
            findAction("查看诊断详情", in: window) == nil
                && scrollView.convert(scrollView.bounds, to: hosting) == originalFrame
        }
        #expect(findEditor(hosting) === editor)
        #expect(scrollView.convert(scrollView.bounds, to: hosting) == originalFrame)
        #expect(editor.string.utf8.elementsEqual(originalText.utf8))
    }

    private static let accessibilityApplicationReady: Void = {
        NSApplication.shared.finishLaunching()
    }()

    private func activateSwiftUIAccessibilityClient() async throws {
        _ = Self.accessibilityApplicationReady
        // A real AX client query initializes SwiftUI scroll-area providers.
        let script = #"""
        ObjC.import('ApplicationServices');
        function run(argv) {
            const pid = Number(argv[0]);
            const app = $.AXUIElementCreateApplication(pid);
            $.AXUIElementSetMessagingTimeout(app, 2);
            const value = Ref();
            const code = Number($.AXUIElementCopyAttributeValue(app, $('AXWindows'), value));
            if (code !== 0) throw new Error('AXWindows query failed ' + code);
            return JSON.stringify({pid: pid, code: code});
        }
        """#
        let process = Process()
        let output = Pipe()
        let errors = Pipe()
        let pid = ProcessInfo.processInfo.processIdentifier
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", script, String(pid)]
        process.standardOutput = output
        process.standardError = errors
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { child in
                continuation.resume(returning: child.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        let diagnostic = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        try #require(status == 0, Comment(rawValue: diagnostic))
        let result = try JSONSerialization.jsonObject(with: output.fileHandleForReading.readDataToEndOfFile()) as? [String: Int]
        #expect(result?["pid"] == Int(pid))
        #expect(result?["code"] == 0)
    }

    private func findEditor(_ root: NSView) -> NSTextView? {
        if let editor = root as? NSTextView, editor.isEditable, !editor.isFieldEditor { return editor }
        return root.subviews.lazy.compactMap { findEditor($0) }.first
    }

    private func accessibleElements(in window: NSWindow) -> [AccessibilityTestElement] {
        var pending = [AccessibilityTestElement(object: window)]
        pending.append(contentsOf: (window.childWindows ?? []).map(AccessibilityTestElement.init))
        var result: [AccessibilityTestElement] = []
        var visited = Set<ObjectIdentifier>()
        while let element = pending.popLast(), result.count < 2000 {
            guard visited.insert(ObjectIdentifier(element.object)).inserted else { continue }
            result.append(element)
            pending.append(contentsOf: element.children)
        }
        return result
    }

    private func accessibleText(in window: NSWindow) -> [String] {
        accessibleElements(in: window).flatMap { element in
            [element.label, element.value].compactMap { $0 }
        }
    }

    private func findAction(_ label: String, in window: NSWindow) -> AccessibilityTestElement? {
        accessibleElements(in: window).first {
            $0.role == NSAccessibility.Role.button.rawValue && $0.label == label
        }
    }

    private func waitUntil(
        _ hosting: NSView, stage: String, diagnostics: () -> String, _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
            hosting.window?.displayIfNeeded()
            CATransaction.flush()
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        } while ContinuousClock.now < deadline
        throw AccessibilityTestError.timeout(stage: stage, diagnostics: diagnostics())
    }
}

/// SwiftUI's virtual AccessibilityNode objects implement public accessibility
/// selectors without declaring NSAccessibilityProtocol. Objective-C optional
/// dispatch preserves those nodes and the declared return types without an
/// unchecked protocol cast. The informal attribute API remains a fallback for
/// legacy AppKit elements; no private AX attributes are used.
@MainActor
private struct AccessibilityTestElement {
    let object: NSObject
    private var dynamic: AnyObject { object }

    var role: String? { dynamic.accessibilityRole?()?.rawValue ?? attribute("AXRole") as? String }
    var label: String? {
        dynamic.accessibilityLabel?() ?? attribute("AXDescription") as? String ?? attribute("AXTitle") as? String
    }
    var help: String? {
        let selector = NSSelectorFromString("accessibilityHelp")
        let help = object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
        return help as? String ?? attribute("AXHelp") as? String
    }
    var value: String? {
        // AppKit declares this selector with String, NSNumber and Any return
        // types on different protocols. The object-valued getter is unambiguous
        // at Objective-C runtime; only textual values enter this test's summary.
        let selector = NSSelectorFromString("accessibilityValue")
        let value = object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
        return value as? String ?? attribute("AXValue") as? String
    }
    var isEnabled: Bool { dynamic.isAccessibilityEnabled?() ?? (attribute("AXEnabled") as? NSNumber)?.boolValue ?? false }
    var frame: NSRect {
        if let frame = dynamic.accessibilityFrame?() { return frame }
        guard let position = attribute("AXPosition") as? NSValue,
              let size = attribute("AXSize") as? NSValue else { return .zero }
        return NSRect(origin: position.pointValue, size: size.sizeValue)
    }
    var children: [AccessibilityTestElement] {
        let children = dynamic.accessibilityChildren?() ?? attribute("AXChildren") as? [Any] ?? []
        return children.compactMap { ($0 as? NSObject).map(AccessibilityTestElement.init) }
    }

    func press() -> Bool {
        if let result = dynamic.accessibilityPerformPress?() { return result }
        let names = NSSelectorFromString("accessibilityActionNames")
        let action = NSSelectorFromString("accessibilityPerformAction:")
        guard object.responds(to: names), object.responds(to: action),
              let actions = object.perform(names)?.takeUnretainedValue() as? [String],
              actions.contains("AXPress") else { return false }
        object.perform(action, with: "AXPress")
        return true // The caller also verifies the resulting selection/popover.
    }

    private func attribute(_ name: String) -> Any? {
        let selector = NSSelectorFromString("accessibilityAttributeValue:")
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector, with: name)?.takeUnretainedValue()
    }
}

private enum AccessibilityTestError: Error { case timeout(stage: String, diagnostics: String) }

@MainActor
private final class DetailClipboardTestRouting: DetailActionRouting {
    func selectTool(_ toolID: ToolID) {}
    func selectCategory(_ categoryID: ToolCategoryID) {}
    func openCommandPalette() {}
}

private struct AccessibilityPreferences: Equatable {
    let dark: Bool
    let increasedContrast: Bool
    let reduceMotion: Bool
    let reduceTransparency: Bool

    init(flags: Int) {
        dark = flags & 1 != 0
        increasedContrast = flags & 2 != 0
        reduceMotion = flags & 4 != 0
        reduceTransparency = flags & 8 != 0
    }

    init(environment: EnvironmentValues) {
        dark = environment.colorScheme == .dark
        increasedContrast = environment.colorSchemeContrast == .increased
        reduceMotion = environment.accessibilityReduceMotion
        reduceTransparency = environment.accessibilityReduceTransparency
    }

    var appearance: NSAppearance.Name {
        if increasedContrast { return dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua }
        return dark ? .darkAqua : .aqua
    }
}

@MainActor
private final class AccessibilityWorkbenchModel: ObservableObject {
    @Published var input = "SELECT (1"
    @Published var showsDiagnostic = false
    var formatCount = 0
    var observedPreferences: AccessibilityPreferences?
    var observedAccessibilityEnabled = false
    let diagnostic = FormatDiagnostic(
        formatName: "SQL", message: "缺少右括号", line: 1, column: 8,
        excerpt: "PRIVATE_DIAGNOSTIC_EXCERPT", suggestion: "补全右括号后重试。",
        sourceUTF16Range: NSRange(location: 7, length: 1)
    )
}

private struct AccessibilityWorkbenchProbe: View {
    @ObservedObject var model: AccessibilityWorkbenchModel
    var body: some View {
        IndexFormatWorkbench(
            inputTitle: "SQL 输入", outputTitle: "输出", input: $model.input, output: "",
            diagnostic: model.showsDiagnostic ? model.diagnostic.message : nil,
            diagnosticDetail: model.showsDiagnostic ? model.diagnostic : nil,
            diagnosticMarker: model.showsDiagnostic
                ? IndexTextAreaDiagnosticMarker(diagnostic: model.diagnostic, sourceText: model.input) : nil,
            autoFocus: false,
            onFormat: {
                model.formatCount += 1
                model.showsDiagnostic = true
            },
            onClear: {}
        )
        .background(AccessibilityEnvironmentProbe(model: model).frame(width: 0, height: 0).accessibilityHidden(true))
    }
}

private struct AccessibilityEnvironmentProbe: NSViewRepresentable {
    let model: AccessibilityWorkbenchModel
    func makeNSView(context: Context) -> NSView {
        model.observedPreferences = AccessibilityPreferences(environment: context.environment)
        model.observedAccessibilityEnabled = context.environment.accessibilityEnabled
        return NSView()
    }
    func updateNSView(_ view: NSView, context: Context) {
        model.observedPreferences = AccessibilityPreferences(environment: context.environment)
        model.observedAccessibilityEnabled = context.environment.accessibilityEnabled
    }
}
