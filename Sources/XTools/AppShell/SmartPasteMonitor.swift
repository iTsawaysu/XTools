import AppKit
import Foundation
import Observation
import XToolsCore

/// Window-scoped clipboard observer behind the shell's smart-paste suggestion.
///
/// Privacy and cost rules (deliberate, please keep):
/// - Samples the pasteboard only when the app becomes active and the pasteboard
///   actually changed since the last sample — never polls in the background.
/// - Reads only the string representation, bounded by
///   `SmartPasteDetector.maxInspectedLength`.
/// - A dismissal sticks to that clipboard generation, so the same content never
///   re-suggests. Copying again re-arms it.
/// - Never suggests the tool the user is already looking at.
@MainActor
@Observable
final class SmartPasteMonitor {
    struct Suggestion: Hashable {
        let kind: SmartPasteDetector.Kind
        let toolID: ToolID
        let toolTitle: String
        let message: String
        /// 目标工具自带分段时的深链分段（formatter: json/xml；text-encoding: url/base64）。
        let hubSegment: String?
    }

    @ObservationIgnored var onChange: (() -> Void)?
    private(set) var suggestion: Suggestion? {
        didSet { if oldValue != suggestion { onChange?() } }
    }

    @ObservationIgnored private var inspectedChangeCount = -1
    @ObservationIgnored private var dismissedChangeCount = -1
    @ObservationIgnored private var currentToolID: ToolID?

    /// NSPasteboard is main-thread-only and has no bounded read, so a huge
    /// clipboard still pays the fetch itself; this bound only skips building
    /// the String. Eight UTF-8 bytes per character is far above anything the
    /// character-level inspection limit can ever accept.
    private static let maxInspectedBytes = SmartPasteDetector.maxInspectedLength * 8

    static func isWithinInspectionLimit(
        _ text: String,
        limit: Int = SmartPasteDetector.maxInspectedLength
    ) -> Bool {
        SmartPasteDetector.isWithinCharacterLimit(text, limit: limit)
    }

    /// Re-samples the pasteboard when it changed since the last sample.
    func refresh(
        registry: ToolRegistry,
        pasteboard: NSPasteboard = .general,
        force: Bool = false
    ) {
        let changeCount = pasteboard.changeCount
        if !force {
            guard changeCount != inspectedChangeCount else { return }
        }
        inspectedChangeCount = changeCount

        let next = suggestion(for: changeCount, registry: registry, pasteboard: pasteboard)
        if next != suggestion {
            suggestion = next
        }
    }

    private func suggestion(for changeCount: Int, registry: ToolRegistry, pasteboard: NSPasteboard) -> Suggestion? {
        guard changeCount != dismissedChangeCount else { return nil }
        guard let data = pasteboard.data(forType: .string),
              !data.isEmpty,
              data.count <= Self.maxInspectedBytes,
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty,
              Self.isWithinInspectionLimit(text),
              let kind = SmartPasteDetector.detect(text),
              let (tool, route) = registry.pasteRoute(for: kind),
              tool.id != currentToolID
        else { return nil }

        return Suggestion(
            kind: kind,
            toolID: tool.id,
            toolTitle: tool.title,
            message: route.message,
            hubSegment: route.hubSegment
        )
    }

    func dismiss() {
        dismissedChangeCount = inspectedChangeCount
        suggestion = nil
    }

    func noteSelectedTool(_ toolID: ToolID?) {
        currentToolID = toolID
        if suggestion?.toolID == toolID {
            suggestion = nil
        }
    }
}
