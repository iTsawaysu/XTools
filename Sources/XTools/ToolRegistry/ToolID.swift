import Foundation

/// Stable tool identity for persistence and shell selection. Declare it at
/// the registration point or the workspace that shares it with registration.
struct ToolID: RawRepresentable, Hashable, Identifiable, Codable, ExpressibleByStringLiteral {
    let rawValue: String

    var id: String {
        rawValue
    }

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(stringLiteral value: String) {
        self.rawValue = value
    }
}
