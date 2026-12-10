import AppKit
import SwiftUI
import Testing
@testable import XTools

/// `ToolWorkspaceRepository` 按注册表 ID 释放重型缓存，
/// 因此每个 `ToolWorkspaceKey` 声明点的 toolID 必须能在
/// `ToolRegistry.default` 中解析。槽位由各工具独立定义。
///
/// 新增工具页时，把它的 workspace key 加到下方对应的登记表，并核对总数
/// （与 `rg "ToolWorkspaceKey<" Sources/XTools` 保持同步）。
@MainActor
@Suite(.serialized)
struct ToolWorkspaceKeyRegistryAlignmentTests {
    private struct Registration {
        let toolID: ToolID
        let slot: String
        let owner: String
        let rawID: String
        let expectedSlot: String

        @MainActor
        init<Model>(_ key: ToolWorkspaceKey<Model>, _ rawID: String, _ expectedSlot: String = "main") {
            toolID = key.toolID
            slot = key.slot
            owner = String(describing: Model.self)
            self.rawID = rawID
            self.expectedSlot = expectedSlot
        }
    }

    private var remaining: [(ownerID: ToolID, key: Registration)] {
        [
            (Base64FileWorkflowSession.toolID, .init(Base64FileWorkflowSession.workspaceKey, "base64-file-converter")),
            (EncodingHubWorkspaceModel.toolID, .init(EncodingHubWorkspaceModel.key, "text-encoding")),
            (IntegerBaseToolWorkspaceModel.toolID, .init(IntegerBaseToolWorkspaceModel.key, "integer-base-converter")),
            (RomanNumeralToolWorkspaceModel.toolID, .init(RomanNumeralToolWorkspaceModel.key, "roman-numeral-converter")),
            (CaseConverterToolWorkspaceModel.toolID, .init(CaseConverterToolWorkspaceModel.key, "case-converter")),
            (HashTextToolWorkspaceModel.toolID, .init(HashTextToolWorkspaceModel.key, "hash-text")),
            (TextEncryptionToolWorkspaceModel.toolID, .init(TextEncryptionToolWorkspaceModel.key, "text-encryption")),
            (StringObfuscatorToolWorkspaceModel.toolID, .init(StringObfuscatorToolWorkspaceModel.key, "string-obfuscator")),
            (GeneratorHubWorkspaceModel.toolID, .init(GeneratorHubWorkspaceModel.key, "generator")),
            (RegexToolWorkspaceModel.toolID, .init(RegexToolWorkspaceModel.key, "regex-tester")),
            (DockerConversionToolWorkspaceModel.toolID, .init(DockerConversionToolWorkspaceModel.key, "docker-run-to-docker-compose-converter")),
            (HTMLToMarkdownToolWorkspaceModel.toolID, .init(HTMLToMarkdownToolWorkspaceModel.key, "html-to-markdown")),
            (JWTToolWorkspaceModel.toolID, .init(JWTToolWorkspaceModel.key, "jwt-parser")),
            (BasicAuthToolWorkspaceModel.toolID, .init(BasicAuthToolWorkspaceModel.key, "basic-auth-generator")),
            (UserAgentToolWorkspaceModel.toolID, .init(UserAgentToolWorkspaceModel.key, "useragent-parser")),
            (KeycodeToolWorkspaceModel.toolID, .init(KeycodeToolWorkspaceModel.key, "keycode-info")),
            (ImageHubWorkspaceModel.toolID, .init(ImageHubWorkspaceModel.key, "image-tools")),
            (ColorToolWorkspaceModel.toolID, .init(ColorToolWorkspaceModel.key, "color-picker")),
            (DateTimeToolWorkspaceModel.toolID, .init(DateTimeToolWorkspaceModel.key, "date-time-converter")),
            (DateCalcToolWorkspaceModel.toolID, .init(DateCalcToolWorkspaceModel.key, "date-calculator")),
            (ChronometerToolWorkspaceModel.toolID, .init(ChronometerToolWorkspaceModel.key, "chronometer")),
            (FileTypeDetectorSession.toolID, .init(FileTypeDetectorSession.workspaceKey, "file-type-detector")),
            (MathToolWorkspaceModel.toolID, .init(MathToolWorkspaceModel.key, "math-evaluator")),
            (TextStatisticsWorkspaceModel.toolID, .init(TextStatisticsWorkspaceModel.key, "text-statistics")),
            (EmojiToolWorkspaceModel.toolID, .init(EmojiToolWorkspaceModel.key, "emoji-picker")),
            (GeneratorHubWorkspaceModel.toolID, .init(TokenGeneratorToolWorkspaceModel.key, "generator", "token")),
            (GeneratorHubWorkspaceModel.toolID, .init(UUIDGeneratorToolWorkspaceModel.key, "generator", "uuid")),
            (GeneratorHubWorkspaceModel.toolID, .init(PasswordGeneratorToolWorkspaceModel.key, "generator", "password")),
            (ImageHubWorkspaceModel.toolID, .init(ImageConverterToolWorkspaceModel.key, "image-tools", "converter")),
            (ImageHubWorkspaceModel.toolID, .init(ImageCompressorToolWorkspaceModel.key, "image-tools", "compressor")),
            (ImageHubWorkspaceModel.toolID, .init(ImageProcessedOutputSession.grayscaleWorkspaceKey, "image-tools", "grayscale")),
            (ImageHubWorkspaceModel.toolID, .init(ImageWatermarkToolWorkspaceModel.key, "image-tools", "watermark")),
            (ImageHubWorkspaceModel.toolID, .init(FaviconOutputSetSession.workspaceKey, "image-tools", "favicon"))
        ]
    }

    private var formattersAndUtilities: [Registration] {
        [
            .init(FormatterHubWorkspaceModel.key, "formatter"),
            .init(JSONFormatterToolWorkspaceModel.key, "formatter", "json"),
            .init(XMLFormatterToolWorkspaceModel.key, "formatter", "xml"),
            .init(YAMLPrettifyToolWorkspaceModel.key, "formatter", "yaml"),
            .init(SQLPrettifyToolWorkspaceModel.key, "formatter", "sql"),
            .init(CrontabToolWorkspaceModel.key, "crontab-generator"),
            .init(ChmodToolWorkspaceModel.key, "chmod-calculator"),
            .init(RandomPortToolWorkspaceModel.key, "random-port-generator")
        ]
    }

    @Test func remainingWorkspacesPreserveOriginalIdentitiesAndSlots() {
        let registry = ToolRegistry.default
        for (ownerID, key) in remaining {
            #expect(ownerID.rawValue == key.rawID)
            #expect(key.toolID == ownerID)
            #expect(key.slot == key.expectedSlot)
            #expect(registry.tool(for: ownerID)?.id.rawValue == key.rawID)
        }
    }

    @Test(arguments: ["text-encoding", "generator", "image-tools"])
    func visibleRemainingHubsConsumeOriginalHintsAndPersistSegments(_ rawID: String) async throws {
        _ = NSApplication.shared
        let suite = "RemainingHubIdentity.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let currentSegment: () -> String
        let preferenceKey: String
        let segments: [String]
        switch rawID {
        case "text-encoding":
            let workspace = repository.model(for: EncodingHubWorkspaceModel.key)
            currentSegment = { workspace.segment.rawValue }
            preferenceKey = "tools.encoding.segment.v1"
            segments = ["base64", "url", "ascii", "unicode"]
        case "generator":
            let workspace = repository.model(for: GeneratorHubWorkspaceModel.key)
            currentSegment = { workspace.segment.rawValue }
            preferenceKey = "tools.generator.segment.v1"
            segments = ["token", "uuid", "password"]
        default:
            #expect(rawID == "image-tools")
            let workspace = repository.model(for: ImageHubWorkspaceModel.key)
            currentSegment = { workspace.segment.rawValue }
            preferenceKey = "tools.image.segment.v1"
            segments = ["convert", "compress", "grayscale", "watermark", "favicon"]
        }
        let entryHint = HubSegmentEntryHint()
        let initialSegment = try #require(segments.last)
        entryHint.request = .init(toolID: ToolID(rawValue: rawID), segment: initialSegment)
        let tool = try #require(ToolRegistry.default.tool(for: ToolID(rawValue: rawID)))
        let controller = tool.makePage(in: repository, hint: entryHint)
        let hosting = controller.view
        hosting.frame = NSRect(x: 0, y: 0, width: 1200, height: 900)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        if let native = controller as? ToolPageController {
            native.reduceMotion = true
            native.setEntryGeneration(1)
        } else {
            let host = try #require(controller as? NSHostingController<HostedToolPage>)
            host.rootView.generation = 1
            host.rootView.services._accessibilityReduceMotion = true
        }
        window.orderFront(nil)
        defer {
            (controller as? ToolPageController)?.setEntryGeneration(0)
            window.orderOut(nil)
            window.contentViewController = nil
        }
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
        for example in formattersAndUtilities {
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
        let tool = try #require(ToolRegistry.default.tool(for: "formatter"))
        let controller = try #require(tool.makePage(in: repository, hint: entryHint) as? ToolPageController)
        controller.reduceMotion = true
        let hosting = controller.view
        controller.setEntryGeneration(1)
        defer { controller.setEntryGeneration(0) }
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
        let tool = try #require(ToolRegistry.default.tool(for: "diff"))
        let controller = try #require(tool.makePage(in: repository, hint: entryHint) as? ToolPageController)
        controller.reduceMotion = true
        let hosting = controller.view
        controller.setEntryGeneration(1)
        defer { controller.setEntryGeneration(0) }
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

        let declaredKeys = remaining.map(\.key) + formattersAndUtilities + [
            Registration(HTTPStatusToolWorkspaceModel.key, "http-status-codes"),
            Registration(DiffHubWorkspaceModel.key, "diff"),
            Registration(IndexJSONDiffSegment.key, "diff", "json"),
            Registration(IndexTextDiffSegment.key, "diff", "text")
        ]
        #expect(declaredKeys.count == 45)
        let identities = declaredKeys.map { ($0.toolID.rawValue + "/" + $0.slot) }
        #expect(Set(identities).count == declaredKeys.count)
        for declared in declaredKeys {
            #expect(declared.toolID.rawValue == declared.rawID)
            #expect(declared.slot == declared.expectedSlot)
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
