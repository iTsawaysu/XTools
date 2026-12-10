@testable import XTools
import AppKit
import Foundation
import Observation
import os
import Testing
import XToolsCore

@MainActor
struct SmartPasteMonitorTests {
    @Test func boundedLengthCheckPreservesUnicodeCharacterBoundary() {
        let grapheme = "👨‍👩‍👧‍👦"
        let maximum = SmartPasteDetector.maxInspectedLength

        #expect(SmartPasteMonitor.isWithinInspectionLimit(String(repeating: grapheme, count: maximum)))
        #expect(!SmartPasteMonitor.isWithinInspectionLimit(String(repeating: grapheme, count: maximum + 1)))
    }

    @Test func refreshClassifiesIndependentPasteboardAndRejectsOversizedContent() {
        let monitor = SmartPasteMonitor()
        let pasteboard = NSPasteboard(name: .init("SmartPasteMonitorTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString(#"{"name":"x"}"#, forType: .string)

        monitor.refresh(registry: .default, pasteboard: pasteboard)
        #expect(monitor.suggestion?.kind == .json)

        pasteboard.clearContents()
        pasteboard.setString(
            String(repeating: "a", count: SmartPasteDetector.maxInspectedLength + 1),
            forType: .string
        )
        monitor.refresh(registry: .default, pasteboard: pasteboard)
        #expect(monitor.suggestion == nil)
    }

    @Test func registeredRoutesPreserveEveryClipboardSuggestion() {
        let jwt = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9"
            + ".eyJzdWIiOiIxMjM0NTY3ODkwIn0"
            + ".SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"
        let samples: [(String, SmartPasteDetector.Kind, ToolID, String, String, String?)] = [
            (#"{"name":"x"}"#, .json, "formatter", "格式化", "剪贴板里是 JSON", "json"),
            (jwt, .jwt, "jwt-parser", "JWT", "剪贴板里是 JWT", nil),
            ("<div>x</div>", .html, "html-to-markdown", "HTML → Markdown", "剪贴板里是 HTML", nil),
            ("<note><to>a</to></note>", .xml, "formatter", "格式化", "剪贴板里是 XML", "xml"),
            ("#ff8800", .cssColor, "color-picker", "颜色转换", "剪贴板里是 CSS 颜色", nil),
            ("1700000000", .unixTimestamp, "date-time-converter", "时间戳转换", "剪贴板里是 Unix 时间戳", nil),
            ("hello%20world%21", .urlEncoded, "text-encoding", "文本编码", "剪贴板里是 URL 编码文本", "url"),
            ("data:image/png;base64,iVBORw0KGgo=", .dataURL, "base64-file-converter", "Base64 文件", "剪贴板里是 Data URL", nil),
            (Base64Conversion.encode("Hello, XTools!"), .base64, "text-encoding", "文本编码", "剪贴板里是 Base64", "base64")
        ]
        #expect(Set(samples.map { $0.1 }) == Set(SmartPasteDetector.Kind.allCases))

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let monitor = SmartPasteMonitor()
        for (input, kind, toolID, title, message, segment) in samples {
            pasteboard.clearContents()
            #expect(pasteboard.setString(input, forType: .string))
            monitor.refresh(registry: .default, pasteboard: pasteboard)
            #expect(monitor.suggestion == SmartPasteMonitor.Suggestion(
                kind: kind, toolID: toolID, toolTitle: title, message: message, hubSegment: segment
            ))
        }
    }

    @Test func clipboardSuggestionUsesOnlyTheSuppliedRegistration() {
        let formatter = RegisteredTool(
            id: "formatter", title: "格式化", categoryID: .development, systemImage: "doc", keywords: []
        ) { _ in ToolPageController(nibName: nil, bundle: nil) }
        let xmlTool = RegisteredTool(
            id: "xml-suggestion-fixture", title: "XML 工具", categoryID: .development,
            systemImage: "doc", keywords: [], pasteRoutes: [
                .init(kind: .xml, message: "本注册接收 XML")
            ]
        ) { _ in ToolPageController(nibName: nil, bundle: nil) }
        let registry = ToolRegistry(
            categories: [ToolCategory(id: .development, title: "开发", systemImage: "hammer")],
            tools: [formatter, xmlTool]
        )
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let monitor = SmartPasteMonitor()

        pasteboard.clearContents()
        #expect(pasteboard.setString(#"{"name":"x"}"#, forType: .string))
        monitor.refresh(registry: registry, pasteboard: pasteboard)
        #expect(monitor.suggestion == nil)

        pasteboard.clearContents()
        #expect(pasteboard.setString("<note><to>a</to></note>", forType: .string))
        monitor.refresh(registry: registry, pasteboard: pasteboard)
        #expect(monitor.suggestion == SmartPasteMonitor.Suggestion(
            kind: .xml, toolID: "xml-suggestion-fixture", toolTitle: "XML 工具",
            message: "本注册接收 XML", hubSegment: nil
        ))
    }

    @Test func forceRefreshResurfacesSuggestionWhenLeavingOwningTool() {
        let monitor = SmartPasteMonitor()
        let pasteboard = NSPasteboard(name: .init("SmartPasteMonitorForceTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString(#"{"name":"x"}"#, forType: .string)

        monitor.noteSelectedTool("formatter")
        monitor.refresh(registry: .default, pasteboard: pasteboard)
        #expect(monitor.suggestion == nil)

        monitor.noteSelectedTool(nil)
        monitor.refresh(registry: .default, pasteboard: pasteboard, force: true)
        #expect(monitor.suggestion?.kind == .json)
        #expect(monitor.suggestion?.toolID == "formatter")
    }

    @Test func observationInvalidatesOnlyWhenTheDisplayedSuggestionChanges() {
        let monitor = SmartPasteMonitor()
        let pasteboard = NSPasteboard(name: .init("SmartPasteObservationTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString(#"{"name":"x"}"#, forType: .string)
        monitor.refresh(registry: .default, pasteboard: pasteboard)
        #expect(monitor.suggestion?.kind == .json)

        let changes = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = monitor.suggestion
        } onChange: {
            changes.withLock { $0 += 1 }
        }
        monitor.noteSelectedTool("text-encoding")
        monitor.refresh(registry: .default, pasteboard: pasteboard, force: true)
        #expect(changes.withLock { $0 } == 0)

        monitor.dismiss()
        #expect(changes.withLock { $0 } == 1)
        #expect(monitor.suggestion == nil)
    }

}
