import AppKit
import SwiftUI

enum IndexActionSymbol {
    static let clear = "xmark.circle"
    static let searchClear = "xmark.circle.fill"
    static let stop = "stop.fill"
    static let removeResource = "trash"
    static let reset = "arrow.counterclockwise"
    static let refresh = "arrow.clockwise"
    static let save = "square.and.arrow.down"
    static let copy = "doc.on.doc"
}

enum IndexPasteboard {
    @discardableResult
    @MainActor
    static func copyString(_ string: String, to pasteboard: NSPasteboard? = nil) -> Bool {
        let destination = pasteboard ?? .general
        destination.clearContents()
        return destination.setString(string, forType: .string)
    }
}

private enum ToolPasteboardKey: EnvironmentKey {
    static var defaultValue: NSPasteboard? { nil }
}

extension EnvironmentValues {
    var toolPasteboard: NSPasteboard? {
        get { self[ToolPasteboardKey.self] }
        set { self[ToolPasteboardKey.self] = newValue }
    }
}
