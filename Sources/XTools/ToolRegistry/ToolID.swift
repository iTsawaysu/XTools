import Foundation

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
