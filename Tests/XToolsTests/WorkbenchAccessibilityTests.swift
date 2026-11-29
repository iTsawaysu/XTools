import AppKit
import SwiftUI
import Testing
@testable import XTools
@testable import XToolsCore

@Suite(.serialized)
@MainActor
struct WorkbenchAccessibilityTests {
    @Test func dateWindowRestoresAndSwitchesBothModes() async throws {
        let suite = "DateModeWindow.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rawKey = "tools.dateCalc.mode.v1"
        defaults.set("offset", forKey: rawKey)
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let workspace = repository.model(for: DateCalcToolWorkspaceModel.key)
        let calendar = Calendar(identifier: .gregorian)
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 1)))
        let end = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 10)))
        workspace.session = DateCalcWorkspace(referenceDate: start)
        workspace.session.setDiffRange(start: start, end: end)
        #expect(workspace.mode == .offset)
        #expect(workspace.session.resultDateText == "2026-01-31")
        #expect(workspace.session.totalDaysText == "9 天")

        let hosting = NSHostingView(rootView: IndexDateCalcPage()
            .environmentObject(repository)
            .environment(\.accessibilityEnabled, true)
            .environment(\._accessibilityReduceMotion, true)
            .environment(\.pageAvailableHeight, 1100))
        hosting.frame = NSRect(x: 0, y: 0, width: 1400, height: 1100)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await activateSwiftUIAccessibilityClient()
        func wait(_ stage: String, until condition: () -> Bool) async throws {
            try await waitUntil(hosting, stage: stage, diagnostics: {
                "mode=\(workspace.mode.rawValue) AX=\(accessibleText(in: window))"
            }, condition)
        }
        try await wait("restored date offset panel") {
            accessibleText(in: window).contains("2026-01-31")
                && findAction("日期间隔", in: window) != nil
        }
        try #require(findAction("日期间隔", in: window)?.press() == true)
        try await wait("interval mode and result") {
            workspace.mode == .interval
                && defaults.string(forKey: rawKey) == "interval"
                && accessibleText(in: window).contains("9 天")
        }
        try #require(findAction("日期加减", in: window)?.press() == true)
        try await wait("offset mode and result") {
            workspace.mode == .offset
                && defaults.string(forKey: rawKey) == "offset"
                && accessibleText(in: window).contains("2026-01-31")
        }
        let restored = ToolWorkspaceRepository(defaults: defaults).model(for: DateCalcToolWorkspaceModel.key)
        #expect(restored !== workspace)
        #expect(restored.mode == .offset)
        #expect((defaults.persistentDomain(forName: suite) ?? [:] as [String: Any]).keys.sorted() == [rawKey])
    }

    @Test func dockerWindowConvertsAndSwitchesPersistedDirection() async throws {
        let suite = "DockerDirectionWindow.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rawKey = "tools.dockerConversion.direction.v1"
        defaults.set("run-to-compose", forKey: rawKey)
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let workspace = repository.model(for: DockerConversionToolWorkspaceModel.key)
        #expect(workspace.direction == .runToCompose)
        let hosting = NSHostingView(rootView: IndexDockerPage()
            .environmentObject(repository)
            .environment(\.accessibilityEnabled, true)
            .environment(\._accessibilityReduceMotion, true)
            .environment(\.pageAvailableHeight, 1100))
        hosting.frame = NSRect(x: 0, y: 0, width: 1400, height: 1100)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        func wait(_ stage: String, until condition: () -> Bool) async throws {
            try await waitUntil(hosting, stage: stage, diagnostics: {
                "direction=\(workspace.direction.rawValue) output=\(workspace.output) error=\(workspace.error ?? "") AX=\(accessibleText(in: window))"
            }, condition)
        }
        try await wait("Docker native editor") { findEditor(hosting)?.enclosingScrollView != nil }
        try await activateSwiftUIAccessibilityClient()
        let editor = try #require(findEditor(hosting))
        try #require(window.makeFirstResponder(editor))
        let command = "docker run -d --name web nginx:latest"
        editor.insertText(command, replacementRange: NSRange(location: 0, length: 0))
        try await wait("run command and conversion action") {
            workspace.input == command && findAction("转换（⌘↩）", in: window)?.isEnabled == true
        }
        try #require(findAction("转换（⌘↩）", in: window)?.press() == true)
        try await wait("run produces Compose service") {
            workspace.execution.isOutputFresh && !workspace.execution.isRunning
                && workspace.output.contains("services:")
                && workspace.output.contains("image: \"nginx:latest\"")
                && workspace.output.contains("container_name: web")
        }
        #expect(workspace.error == nil)
        #expect(workspace.warning == nil)
        let yaml = workspace.output
        editor.insertText(yaml, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        try await wait("source edit keeps stale output") {
            workspace.input == yaml && workspace.output == yaml && !workspace.execution.isOutputFresh
        }
        try #require(findAction("Compose → Run", in: window)?.press() == true)
        try await wait("direction binding automatically converts existing output") {
            workspace.direction == .composeToRun
                && defaults.string(forKey: rawKey) == "compose-to-run"
                && workspace.execution.isOutputFresh && !workspace.execution.isRunning
                && workspace.output == "# 服务命令\ndocker run -d --name web nginx:latest"
        }
        #expect(workspace.error == nil)
        #expect(workspace.warning == nil)
        let restored = ToolWorkspaceRepository(defaults: defaults).model(for: DockerConversionToolWorkspaceModel.key)
        #expect(restored !== workspace)
        #expect(restored.direction == .composeToRun)
        #expect(restored.input.isEmpty)
        #expect(restored.output.isEmpty)
        #expect((defaults.persistentDomain(forName: suite) ?? [:] as [String: Any]).keys.sorted() == [rawKey])
    }

    @Test func hashWindowSwitchesEveryEncodingAndCopiesAllDigests() async throws {
        let suite = "HashEncodingWindow.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rawKey = "tools.hashText.digestEncoding.v1"
        defaults.set("base64url", forKey: rawKey)
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let workspace = repository.model(for: HashTextToolWorkspaceModel.key)
        #expect(workspace.encoding == .base64url)
        #expect(workspace.input.isEmpty)
        #expect(workspace.digests.isEmpty)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()

        let hosting = NSHostingView(rootView: IndexHashTextPage()
            .environmentObject(repository)
            .environment(\.accessibilityEnabled, true)
            .environment(\._accessibilityReduceMotion, true)
            .environment(\.pageAvailableHeight, 1100)
            .environment(\.toolPasteboard, pasteboard))
        hosting.frame = NSRect(x: 0, y: 0, width: 1400, height: 1100)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        func wait(_ stage: String, until condition: () -> Bool) async throws {
            try await waitUntil(hosting, stage: stage, diagnostics: {
                "mode=\(workspace.encoding.rawValue) input=\(workspace.input) digests=\(workspace.digests.count) AX=\(accessibleElements(in: window).compactMap(\.label).map { String($0.prefix(100)) }.prefix(30))"
            }, condition)
        }
        try await wait("Hash native editor") { findEditor(hosting)?.enclosingScrollView != nil }
        try await activateSwiftUIAccessibilityClient()
        let editor = try #require(findEditor(hosting))
        try #require(window.makeFirstResponder(editor))
        editor.insertText("abc", replacementRange: NSRange(location: 0, length: 0))
        try await wait("native input produces eight digests") {
            workspace.input == "abc" && workspace.digests.count == 8 && !workspace.isComputing
        }
        let originalDigests = workspace.digests

        // Fixed abc fixtures from Python hashlib/base64, independent of DigestEncoding.
        let examples: [(mode: DigestEncoding.Mode, label: String, raw: String, sha256: String, all: String)] = [
            (.hex, "Hex", "hex", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", """
            SHA-256: ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
            SHA-512: ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f
            SHA-384: cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7
            SHA-224: 23097d223405d8228642a477bda255b32aadbce4bda0b3f7e36c9da7
            SHA3-512: b751850b1a57168a5693cd924b6b096e08f621827444f70d884f5d0240d2712e10e116e9192af3c91a7ec57647e3934057340b4cf408d5a56592f8274eec53f0
            RIPEMD-160: 8eb208f7e05d987a9b044a8e98c6b087f15a0bfc
            SHA-1: a9993e364706816aba3e25717850c26c9cd0d89d
            MD5: 900150983cd24fb0d6963f7d28e17f72
            """),
            (.binary, "Binary", "binary", "10111010 01111000 00010110 10111111 10001111 00000001 11001111 11101010 01000001 01000001 01000000 11011110 01011101 10101110 00100010 00100011 10110000 00000011 01100001 10100011 10010110 00010111 01111010 10011100 10110100 00010000 11111111 01100001 11110010 00000000 00010101 10101101", """
            SHA-256: 10111010 01111000 00010110 10111111 10001111 00000001 11001111 11101010 01000001 01000001 01000000 11011110 01011101 10101110 00100010 00100011 10110000 00000011 01100001 10100011 10010110 00010111 01111010 10011100 10110100 00010000 11111111 01100001 11110010 00000000 00010101 10101101
            SHA-512: 11011101 10101111 00110101 10100001 10010011 01100001 01111010 10111010 11001100 01000001 01110011 01001001 10101110 00100000 01000001 00110001 00010010 11100110 11111010 01001110 10001001 10101001 01111110 10100010 00001010 10011110 11101110 11100110 01001011 01010101 11010011 10011010 00100001 10010010 10011001 00101010 00100111 01001111 11000001 10101000 00110110 10111010 00111100 00100011 10100011 11111110 11101011 10111101 01000101 01001101 01000100 00100011 01100100 00111100 11101000 00001110 00101010 10011010 11001001 01001111 10100101 01001100 10100100 10011111
            SHA-384: 11001011 00000000 01110101 00111111 01000101 10100011 01011110 10001011 10110101 10100000 00111101 01101001 10011010 11000110 01010000 00000111 00100111 00101100 00110010 10101011 00001110 11011110 11010001 01100011 00011010 10001011 01100000 01011010 01000011 11111111 01011011 11101101 10000000 10000110 00000111 00101011 10100001 11100111 11001100 00100011 01011000 10111010 11101100 10100001 00110100 11001000 00100101 10100111
            SHA-224: 00100011 00001001 01111101 00100010 00110100 00000101 11011000 00100010 10000110 01000010 10100100 01110111 10111101 10100010 01010101 10110011 00101010 10101101 10111100 11100100 10111101 10100000 10110011 11110111 11100011 01101100 10011101 10100111
            SHA3-512: 10110111 01010001 10000101 00001011 00011010 01010111 00010110 10001010 01010110 10010011 11001101 10010010 01001011 01101011 00001001 01101110 00001000 11110110 00100001 10000010 01110100 01000100 11110111 00001101 10001000 01001111 01011101 00000010 01000000 11010010 01110001 00101110 00010000 11100001 00010110 11101001 00011001 00101010 11110011 11001001 00011010 01111110 11000101 01110110 01000111 11100011 10010011 01000000 01010111 00110100 00001011 01001100 11110100 00001000 11010101 10100101 01100101 10010010 11111000 00100111 01001110 11101100 01010011 11110000
            RIPEMD-160: 10001110 10110010 00001000 11110111 11100000 01011101 10011000 01111010 10011011 00000100 01001010 10001110 10011000 11000110 10110000 10000111 11110001 01011010 00001011 11111100
            SHA-1: 10101001 10011001 00111110 00110110 01000111 00000110 10000001 01101010 10111010 00111110 00100101 01110001 01111000 01010000 11000010 01101100 10011100 11010000 11011000 10011101
            MD5: 10010000 00000001 01010000 10011000 00111100 11010010 01001111 10110000 11010110 10010110 00111111 01111101 00101000 11100001 01111111 01110010
            """),
            (.base64, "Base64", "base64", "ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=", """
            SHA-256: ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=
            SHA-512: 3a81oZNherrMQXNJriBBMRLm+k6JqX6iCp7u5ktV05ohkpkqJ0/BqDa6PCOj/uu9RU1EI2Q86A4qmslPpUyknw==
            SHA-384: ywB1P0WjXou1oD1pmsZQBycsMqsO3tFjGotgWkP/W+2AhgcroefMI1i67KE0yCWn
            SHA-224: Iwl9IjQF2CKGQqR3vaJVsyqtvOS9oLP342ydpw==
            SHA3-512: t1GFCxpXFopWk82SS2sJbgj2IYJ0RPcNiE9dAkDScS4Q4RbpGSrzyRp+xXZH45NAVzQLTPQI1aVlkvgnTuxT8A==
            RIPEMD-160: jrII9+BdmHqbBEqOmMawh/FaC/w=
            SHA-1: qZk+NkcGgWq6PiVxeFDCbJzQ2J0=
            MD5: kAFQmDzST7DWlj99KOF/cg==
            """),
            (.base64url, "Base64url", "base64url", "ungWv48Bz-pBQUDeXa4iI7ADYaOWF3qctBD_YfIAFa0", """
            SHA-256: ungWv48Bz-pBQUDeXa4iI7ADYaOWF3qctBD_YfIAFa0
            SHA-512: 3a81oZNherrMQXNJriBBMRLm-k6JqX6iCp7u5ktV05ohkpkqJ0_BqDa6PCOj_uu9RU1EI2Q86A4qmslPpUyknw
            SHA-384: ywB1P0WjXou1oD1pmsZQBycsMqsO3tFjGotgWkP_W-2AhgcroefMI1i67KE0yCWn
            SHA-224: Iwl9IjQF2CKGQqR3vaJVsyqtvOS9oLP342ydpw
            SHA3-512: t1GFCxpXFopWk82SS2sJbgj2IYJ0RPcNiE9dAkDScS4Q4RbpGSrzyRp-xXZH45NAVzQLTPQI1aVlkvgnTuxT8A
            RIPEMD-160: jrII9-BdmHqbBEqOmMawh_FaC_w
            SHA-1: qZk-NkcGgWq6PiVxeFDCbJzQ2J0
            MD5: kAFQmDzST7DWlj99KOF_cg
            """)
        ]
        for example in examples {
            try await wait("\(example.label) encoding control") {
                findAction(example.label, in: window)?.isEnabled == true
            }
            let control = try #require(findAction(example.label, in: window))
            try #require(control.press())
            try await wait("\(example.label) output and existing preference") {
                workspace.encoding == example.mode
                    && defaults.string(forKey: rawKey) == example.raw
                    && accessibleText(in: window).contains { $0.contains(example.sha256) }
            }
            #expect(workspace.digests == originalDigests)
            try await wait("all-digest copy is ready") {
                findAction("全部复制", in: window)?.isEnabled == true
            }
            let copy = try #require(findAction("全部复制", in: window))
            pasteboard.clearContents()
            try #require(copy.press())
            try await wait("\(example.label) copies all eight independent digests") {
                pasteboard.string(forType: .string) == example.all
            }
            #expect(pasteboard.string(forType: .string)?.split(separator: "\n").count == 8)
        }

        let relaunchedRepository = ToolWorkspaceRepository(defaults: defaults)
        let relaunched = relaunchedRepository.model(for: HashTextToolWorkspaceModel.key)
        #expect(relaunched !== workspace)
        #expect(relaunched.encoding == .base64url)
        #expect(relaunched.input.isEmpty)
        #expect(relaunched.digests.isEmpty)
        #expect(!relaunched.isComputing)
        let persisted = try #require(defaults.persistentDomain(forName: suite))
        #expect(Set(persisted.keys) == Set([rawKey]))
    }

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
