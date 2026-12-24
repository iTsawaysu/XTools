import Foundation

enum CommandActionID: String, CaseIterable, Hashable {
    case toggleAppearance
    case toggleSidebar
    case openPreferences
    case copyGeneratedUUID
}

struct CommandActionEntry: Identifiable, Hashable {
    let id: CommandActionID
    let title: String
    let subtitle: String?
    let systemImage: String
    var keywords: [String] = []

    var searchRecord: ToolSearchRecord {
        ToolSearchRecord(title: title, keywords: keywords)
    }

    static func searchRecords(for actions: [CommandActionEntry]) -> [ToolSearchRecord] {
        actions.map(\.searchRecord)
    }
}
