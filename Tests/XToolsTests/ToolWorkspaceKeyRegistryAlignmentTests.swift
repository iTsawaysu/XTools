import AppKit
import SwiftUI
import Testing
@testable import XTools

/// `ToolWorkspaceRepository` 按注册表 ID 释放重型缓存，
/// 因此每个 `ToolWorkspaceKey` 声明点的 toolID 必须能在
/// `ToolRegistry.default` 中解析。槽位由各工具独立定义。
///
/// 新增工具页时，请把它的 workspace key 声明点加入 `declaredKeys`
/// （与 `rg "ToolWorkspaceKey<" Sources/XTools` 保持同步）。
@MainActor
@Suite(.serialized)
struct ToolWorkspaceKeyRegistryAlignmentTests {
    @Test func remainingWorkspacesPreserveOriginalIdentitiesAndSlots() {
        let registry = ToolRegistry.default
        let examples: [(ownerID: ToolID, keyID: ToolID, slot: String, rawID: String, expectedSlot: String)] = [
            (Base64FileWorkflowSession.toolID, Base64FileWorkflowSession.workspaceKey.toolID,
             Base64FileWorkflowSession.workspaceKey.slot, "base64-file-converter", "main"),
            (EncodingHubWorkspaceModel.toolID, EncodingHubWorkspaceModel.key.toolID,
             EncodingHubWorkspaceModel.key.slot, "text-encoding", "main"),
            (IntegerBaseToolWorkspaceModel.toolID, IntegerBaseToolWorkspaceModel.key.toolID,
             IntegerBaseToolWorkspaceModel.key.slot, "integer-base-converter", "main"),
            (RomanNumeralToolWorkspaceModel.toolID, RomanNumeralToolWorkspaceModel.key.toolID,
             RomanNumeralToolWorkspaceModel.key.slot, "roman-numeral-converter", "main"),
            (CaseConverterToolWorkspaceModel.toolID, CaseConverterToolWorkspaceModel.key.toolID,
             CaseConverterToolWorkspaceModel.key.slot, "case-converter", "main"),
            (HashTextToolWorkspaceModel.toolID, HashTextToolWorkspaceModel.key.toolID,
             HashTextToolWorkspaceModel.key.slot, "hash-text", "main"),
            (TextEncryptionToolWorkspaceModel.toolID, TextEncryptionToolWorkspaceModel.key.toolID,
             TextEncryptionToolWorkspaceModel.key.slot, "text-encryption", "main"),
            (StringObfuscatorToolWorkspaceModel.toolID, StringObfuscatorToolWorkspaceModel.key.toolID,
             StringObfuscatorToolWorkspaceModel.key.slot, "string-obfuscator", "main"),
            (GeneratorHubWorkspaceModel.toolID, GeneratorHubWorkspaceModel.key.toolID,
             GeneratorHubWorkspaceModel.key.slot, "generator", "main"),
            (RegexToolWorkspaceModel.toolID, RegexToolWorkspaceModel.key.toolID,
             RegexToolWorkspaceModel.key.slot, "regex-tester", "main"),
            (DockerConversionToolWorkspaceModel.toolID, DockerConversionToolWorkspaceModel.key.toolID,
             DockerConversionToolWorkspaceModel.key.slot, "docker-run-to-docker-compose-converter", "main"),
            (HTMLToMarkdownToolWorkspaceModel.toolID, HTMLToMarkdownToolWorkspaceModel.key.toolID,
             HTMLToMarkdownToolWorkspaceModel.key.slot, "html-to-markdown", "main"),
            (JWTToolWorkspaceModel.toolID, JWTToolWorkspaceModel.key.toolID,
             JWTToolWorkspaceModel.key.slot, "jwt-parser", "main"),
            (BasicAuthToolWorkspaceModel.toolID, BasicAuthToolWorkspaceModel.key.toolID,
             BasicAuthToolWorkspaceModel.key.slot, "basic-auth-generator", "main"),
            (UserAgentToolWorkspaceModel.toolID, UserAgentToolWorkspaceModel.key.toolID,
             UserAgentToolWorkspaceModel.key.slot, "useragent-parser", "main"),
            (KeycodeToolWorkspaceModel.toolID, KeycodeToolWorkspaceModel.key.toolID,
             KeycodeToolWorkspaceModel.key.slot, "keycode-info", "main"),
            (ImageHubWorkspaceModel.toolID, ImageHubWorkspaceModel.key.toolID,
             ImageHubWorkspaceModel.key.slot, "image-tools", "main"),
            (ColorToolWorkspaceModel.toolID, ColorToolWorkspaceModel.key.toolID,
             ColorToolWorkspaceModel.key.slot, "color-picker", "main"),
            (DateTimeToolWorkspaceModel.toolID, DateTimeToolWorkspaceModel.key.toolID,
             DateTimeToolWorkspaceModel.key.slot, "date-time-converter", "main"),
            (DateCalcToolWorkspaceModel.toolID, DateCalcToolWorkspaceModel.key.toolID,
             DateCalcToolWorkspaceModel.key.slot, "date-calculator", "main"),
            (ChronometerToolWorkspaceModel.toolID, ChronometerToolWorkspaceModel.key.toolID,
             ChronometerToolWorkspaceModel.key.slot, "chronometer", "main"),
            (FileTypeDetectorSession.toolID, FileTypeDetectorSession.workspaceKey.toolID,
             FileTypeDetectorSession.workspaceKey.slot, "file-type-detector", "main"),
            (MathToolWorkspaceModel.toolID, MathToolWorkspaceModel.key.toolID,
             MathToolWorkspaceModel.key.slot, "math-evaluator", "main"),
            (TextStatisticsWorkspaceModel.toolID, TextStatisticsWorkspaceModel.key.toolID,
             TextStatisticsWorkspaceModel.key.slot, "text-statistics", "main"),
            (EmojiToolWorkspaceModel.toolID, EmojiToolWorkspaceModel.key.toolID,
             EmojiToolWorkspaceModel.key.slot, "emoji-picker", "main"),
            (GeneratorHubWorkspaceModel.toolID, TokenGeneratorToolWorkspaceModel.key.toolID,
             TokenGeneratorToolWorkspaceModel.key.slot, "generator", "token"),
            (GeneratorHubWorkspaceModel.toolID, UUIDGeneratorToolWorkspaceModel.key.toolID,
             UUIDGeneratorToolWorkspaceModel.key.slot, "generator", "uuid"),
            (GeneratorHubWorkspaceModel.toolID, PasswordGeneratorToolWorkspaceModel.key.toolID,
             PasswordGeneratorToolWorkspaceModel.key.slot, "generator", "password"),
            (ImageHubWorkspaceModel.toolID, ImageConverterToolWorkspaceModel.key.toolID,
             ImageConverterToolWorkspaceModel.key.slot, "image-tools", "converter"),
            (ImageHubWorkspaceModel.toolID, ImageCompressorToolWorkspaceModel.key.toolID,
             ImageCompressorToolWorkspaceModel.key.slot, "image-tools", "compressor"),
            (ImageHubWorkspaceModel.toolID, ImageProcessedOutputSession.grayscaleWorkspaceKey.toolID,
             ImageProcessedOutputSession.grayscaleWorkspaceKey.slot, "image-tools", "grayscale"),
            (ImageHubWorkspaceModel.toolID, ImageWatermarkToolWorkspaceModel.key.toolID,
             ImageWatermarkToolWorkspaceModel.key.slot, "image-tools", "watermark"),
            (ImageHubWorkspaceModel.toolID, FaviconOutputSetSession.workspaceKey.toolID,
             FaviconOutputSetSession.workspaceKey.slot, "image-tools", "favicon")
        ]
        for example in examples {
            #expect(example.ownerID.rawValue == example.rawID)
            #expect(example.keyID == example.ownerID)
            #expect(example.slot == example.expectedSlot)
            #expect(registry.tool(for: example.ownerID)?.id.rawValue == example.rawID)
        }
    }

    @Test(arguments: ["text-encoding", "generator", "image-tools"])
    func visibleRemainingHubsConsumeOriginalHintsAndPersistSegments(_ rawID: String) async throws {
        _ = NSApplication.shared
        let suite = "RemainingHubIdentity.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let page: AnyView
        let currentSegment: () -> String
        let preferenceKey: String
        let segments: [String]
        switch rawID {
        case "text-encoding":
            let workspace = repository.model(for: EncodingHubWorkspaceModel.key)
            page = AnyView(IndexEncodingHubPage())
            currentSegment = { workspace.segment.rawValue }
            preferenceKey = "tools.encoding.segment.v1"
            segments = ["base64", "url", "ascii", "unicode"]
        case "generator":
            let workspace = repository.model(for: GeneratorHubWorkspaceModel.key)
            page = AnyView(IndexGeneratorHubPage())
            currentSegment = { workspace.segment.rawValue }
            preferenceKey = "tools.generator.segment.v1"
            segments = ["token", "uuid", "password"]
        default:
            #expect(rawID == "image-tools")
            let workspace = repository.model(for: ImageHubWorkspaceModel.key)
            page = AnyView(IndexImageHubPage())
            currentSegment = { workspace.segment.rawValue }
            preferenceKey = "tools.image.segment.v1"
            segments = ["convert", "compress", "grayscale", "watermark", "favicon"]
        }
        let entryHint = HubSegmentEntryHint()
        let initialSegment = try #require(segments.last)
        entryHint.request = .init(toolID: ToolID(rawValue: rawID), segment: initialSegment)
        let hosting = NSHostingView(rootView: page
            .environmentObject(repository)
            .environmentObject(entryHint)
            .environment(\._accessibilityReduceMotion, true))
        hosting.frame = NSRect(x: 0, y: 0, width: 1200, height: 900)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await waitUntil {
            hosting.layoutSubtreeIfNeeded()
            return currentSegment() == initialSegment && entryHint.request == nil
        }
        #expect(defaults.string(forKey: preferenceKey) == initialSegment)
        for segment in segments {
            entryHint.request = .init(toolID: ToolID(rawValue: rawID), segment: segment)
            try await waitUntil {
                hosting.layoutSubtreeIfNeeded()
                return currentSegment() == segment && entryHint.request == nil
            }
            #expect(defaults.string(forKey: preferenceKey) == segment)
        }
        let persisted = defaults.persistentDomain(forName: suite) ?? [:]
        var expected: [String: Any] = [preferenceKey: initialSegment]
        if rawID == "generator" {
            // Number fields persist their existing default lengths when mounted.
            expected["tools.tokenGenerator.length.v1"] = 32
            expected["tools.passwordGenerator.length.v1"] = 16
        }
        #expect((persisted as NSDictionary).isEqual(to: expected), Comment(rawValue: "persisted=\(persisted)"))
    }

    @Test func formatterAndUtilityWorkspacesPreserveRegisteredIdentitiesAndSlots() {
        let registry = ToolRegistry.default
        let examples: [(owner: String, toolID: ToolID, slot: String, rawID: String, expectedSlot: String)] = [
            ("FormatterHubWorkspaceModel", FormatterHubWorkspaceModel.key.toolID,
             FormatterHubWorkspaceModel.key.slot, "formatter", "main"),
            ("JSONFormatterToolWorkspaceModel", JSONFormatterToolWorkspaceModel.key.toolID,
             JSONFormatterToolWorkspaceModel.key.slot, "formatter", "json"),
            ("XMLFormatterToolWorkspaceModel", XMLFormatterToolWorkspaceModel.key.toolID,
             XMLFormatterToolWorkspaceModel.key.slot, "formatter", "xml"),
            ("YAMLPrettifyToolWorkspaceModel", YAMLPrettifyToolWorkspaceModel.key.toolID,
             YAMLPrettifyToolWorkspaceModel.key.slot, "formatter", "yaml"),
            ("SQLPrettifyToolWorkspaceModel", SQLPrettifyToolWorkspaceModel.key.toolID,
             SQLPrettifyToolWorkspaceModel.key.slot, "formatter", "sql"),
            ("CrontabToolWorkspaceModel", CrontabToolWorkspaceModel.key.toolID,
             CrontabToolWorkspaceModel.key.slot, "crontab-generator", "main"),
            ("ChmodToolWorkspaceModel", ChmodToolWorkspaceModel.key.toolID,
             ChmodToolWorkspaceModel.key.slot, "chmod-calculator", "main"),
            ("RandomPortToolWorkspaceModel", RandomPortToolWorkspaceModel.key.toolID,
             RandomPortToolWorkspaceModel.key.slot, "random-port-generator", "main")
        ]
        for example in examples {
            #expect(example.toolID.rawValue == example.rawID, Comment(rawValue: example.owner))
            #expect(example.slot == example.expectedSlot, Comment(rawValue: example.owner))
            #expect(registry.tool(for: example.toolID)?.id.rawValue == example.rawID, Comment(rawValue: example.owner))
        }
    }

    @Test func visibleFormatterHubConsumesEntryHintsAndPersistsTheOriginalSegmentKey() async throws {
        _ = NSApplication.shared
        let suite = "FormatterToolIdentity.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let workspace = repository.model(for: FormatterHubWorkspaceModel.key)
        #expect(workspace.segment == .json)
        let entryHint = HubSegmentEntryHint()
        entryHint.request = .init(toolID: "formatter", segment: "xml")
        let hosting = NSHostingView(rootView: IndexFormatterHubPage()
            .environmentObject(repository)
            .environmentObject(entryHint)
            .environment(\._accessibilityReduceMotion, true))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        try await waitUntil {
            hosting.layoutSubtreeIfNeeded()
            return workspace.segment == .xml && entryHint.request == nil
        }
        #expect(defaults.string(forKey: "tools.formatter.segment.v1") == "xml")

        entryHint.request = .init(toolID: "formatter", segment: "sql")
        try await waitUntil {
            hosting.layoutSubtreeIfNeeded()
            return workspace.segment == .sql && entryHint.request == nil
        }
        #expect(defaults.string(forKey: "tools.formatter.segment.v1") == "sql")
        let relaunched = ToolWorkspaceRepository(defaults: defaults).model(for: FormatterHubWorkspaceModel.key)
        #expect(relaunched !== workspace)
        #expect(relaunched.segment == .sql)
    }

    @Test func httpStatusAndDiffPreserveRegisteredWorkspaceIdentitiesAndSlots() {
        let registry = ToolRegistry.default
        #expect(registry.tool(for: "http-status-codes")?.id == HTTPStatusToolWorkspaceModel.key.toolID)
        #expect(HTTPStatusToolWorkspaceModel.key.slot == "main")
        #expect(registry.tool(for: "diff")?.id == DiffHubWorkspaceModel.key.toolID)
        #expect(DiffHubWorkspaceModel.key.slot == "main")
        #expect(IndexJSONDiffSegment.key.toolID.rawValue == "diff")
        #expect(IndexJSONDiffSegment.key.slot == "json")
        #expect(IndexTextDiffSegment.key.toolID.rawValue == "diff")
        #expect(IndexTextDiffSegment.key.slot == "text")
    }

    @Test func visibleDiffHubConsumesEntryHintsAndPersistsTheOriginalSegmentKey() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults(suiteName: "DiffToolIdentity.\(UUID())")!
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let workspace = repository.model(for: DiffHubWorkspaceModel.key)
        let entryHint = HubSegmentEntryHint()
        entryHint.request = .init(toolID: "diff", segment: "json")
        let hosting = NSHostingView(rootView: IndexDiffHubPage()
            .environmentObject(repository)
            .environmentObject(entryHint))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.close() }

        try await waitUntil {
            hosting.layoutSubtreeIfNeeded()
            return entryHint.request == nil
        }
        #expect(workspace.segment == .json)

        entryHint.request = .init(toolID: "diff", segment: "text")
        try await waitUntil {
            hosting.layoutSubtreeIfNeeded()
            return workspace.segment == .text && entryHint.request == nil
        }
        #expect(defaults.string(forKey: "tools.diff.segment.v1") == "text")
        #expect(ToolWorkspaceRepository(defaults: defaults).model(for: DiffHubWorkspaceModel.key).segment == .text)
    }

    @Test func everyDeclaredWorkspaceKeyResolvesARegisteredTool() {
        let registry = ToolRegistry.default

        // (声明点, toolID) —— 逐个引用 Sources 中的静态 key，防止有人把
        // toolID 改回遗留字符串（如 "json-diff"）而测试仍然通过。
        let declaredKeys: [(owner: String, toolID: ToolID)] = [
            // 转换器
            ("EncodingHubWorkspaceModel.key", EncodingHubWorkspaceModel.key.toolID),
            ("Base64FileWorkflowSession.workspaceKey", Base64FileWorkflowSession.workspaceKey.toolID),
            ("IntegerBaseToolWorkspaceModel.key", IntegerBaseToolWorkspaceModel.key.toolID),
            ("CaseConverterToolWorkspaceModel.key", CaseConverterToolWorkspaceModel.key.toolID),
            ("RomanNumeralToolWorkspaceModel.key", RomanNumeralToolWorkspaceModel.key.toolID),
            // 开发
            ("FormatterHubWorkspaceModel.key", FormatterHubWorkspaceModel.key.toolID),
            ("JSONFormatterToolWorkspaceModel.key", JSONFormatterToolWorkspaceModel.key.toolID),
            ("XMLFormatterToolWorkspaceModel.key", XMLFormatterToolWorkspaceModel.key.toolID),
            ("YAMLPrettifyToolWorkspaceModel.key", YAMLPrettifyToolWorkspaceModel.key.toolID),
            ("SQLPrettifyToolWorkspaceModel.key", SQLPrettifyToolWorkspaceModel.key.toolID),
            ("DiffHubWorkspaceModel.key", DiffHubWorkspaceModel.key.toolID),
            ("IndexJSONDiffSegment.key", IndexJSONDiffSegment.key.toolID),
            ("IndexTextDiffSegment.key", IndexTextDiffSegment.key.toolID),
            ("RegexToolWorkspaceModel.key", RegexToolWorkspaceModel.key.toolID),
            ("HTMLToMarkdownToolWorkspaceModel.key", HTMLToMarkdownToolWorkspaceModel.key.toolID),
            ("DockerConversionToolWorkspaceModel.key", DockerConversionToolWorkspaceModel.key.toolID),
            ("CrontabToolWorkspaceModel.key", CrontabToolWorkspaceModel.key.toolID),
            ("ChmodToolWorkspaceModel.key", ChmodToolWorkspaceModel.key.toolID),
            ("RandomPortToolWorkspaceModel.key", RandomPortToolWorkspaceModel.key.toolID),
            // 加密与生成
            ("GeneratorHubWorkspaceModel.key", GeneratorHubWorkspaceModel.key.toolID),
            ("TokenGeneratorToolWorkspaceModel.key", TokenGeneratorToolWorkspaceModel.key.toolID),
            ("UUIDGeneratorToolWorkspaceModel.key", UUIDGeneratorToolWorkspaceModel.key.toolID),
            ("PasswordGeneratorToolWorkspaceModel.key", PasswordGeneratorToolWorkspaceModel.key.toolID),
            ("HashTextToolWorkspaceModel.key", HashTextToolWorkspaceModel.key.toolID),
            ("TextEncryptionToolWorkspaceModel.key", TextEncryptionToolWorkspaceModel.key.toolID),
            ("StringObfuscatorToolWorkspaceModel.key", StringObfuscatorToolWorkspaceModel.key.toolID),
            // 图片
            ("ImageHubWorkspaceModel.key", ImageHubWorkspaceModel.key.toolID),
            ("ImageConverterToolWorkspaceModel.key", ImageConverterToolWorkspaceModel.key.toolID),
            ("ImageCompressorToolWorkspaceModel.key", ImageCompressorToolWorkspaceModel.key.toolID),
            ("ImageWatermarkToolWorkspaceModel.key", ImageWatermarkToolWorkspaceModel.key.toolID),
            ("ImageProcessedOutputSession.grayscaleWorkspaceKey", ImageProcessedOutputSession.grayscaleWorkspaceKey.toolID),
            ("FaviconOutputSetSession.workspaceKey", FaviconOutputSetSession.workspaceKey.toolID),
            ("ColorToolWorkspaceModel.key", ColorToolWorkspaceModel.key.toolID),
            // Web
            ("JWTToolWorkspaceModel.key", JWTToolWorkspaceModel.key.toolID),
            ("BasicAuthToolWorkspaceModel.key", BasicAuthToolWorkspaceModel.key.toolID),
            ("HTTPStatusToolWorkspaceModel.key", HTTPStatusToolWorkspaceModel.key.toolID),
            ("UserAgentToolWorkspaceModel.key", UserAgentToolWorkspaceModel.key.toolID),
            ("KeycodeToolWorkspaceModel.key", KeycodeToolWorkspaceModel.key.toolID),
            // 时间
            ("DateTimeToolWorkspaceModel.key", DateTimeToolWorkspaceModel.key.toolID),
            ("DateCalcToolWorkspaceModel.key", DateCalcToolWorkspaceModel.key.toolID),
            ("ChronometerToolWorkspaceModel.key", ChronometerToolWorkspaceModel.key.toolID),
            // 实用
            ("MathToolWorkspaceModel.key", MathToolWorkspaceModel.key.toolID),
            ("TextStatisticsWorkspaceModel.key", TextStatisticsWorkspaceModel.key.toolID),
            ("EmojiToolWorkspaceModel.key", EmojiToolWorkspaceModel.key.toolID),
            ("FileTypeDetectorSession.workspaceKey", FileTypeDetectorSession.workspaceKey.toolID),
        ]

        for declared in declaredKeys {
            #expect(
                registry.tool(for: declared.toolID) != nil,
                Comment(
                    rawValue: "\(declared.owner) 的 toolID \"\(declared.toolID.rawValue)\" 无法在 ToolRegistry.default 解析："
                        + "页面与工作区须使用相同的工具身份。"
                )
            )
        }
    }
}
