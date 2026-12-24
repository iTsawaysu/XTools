import XToolsCore

struct ToolAlias: Hashable {
    let label: String
    let matching: [String]
    var segment: String? = nil

    init(
        _ label: String,
        matching: [String] = [],
        segment: String? = nil
    ) {
        self.label = label
        self.matching = matching
        self.segment = segment
    }
}

struct RegisteredTool: Identifiable, Hashable {
    struct PasteRoute {
        let kind: SmartPasteDetector.Kind
        let message: String
        var hubSegment: String? = nil
    }

    let id: ToolID
    let title: String
    let categoryID: ToolCategoryID
    let systemImage: String
    let keywords: [String]
    let aliases: [ToolAlias]
    let pasteRoutes: [PasteRoute]
    let pageFactory: ToolPageFactory

    init(
        id: ToolID,
        title: String,
        categoryID: ToolCategoryID,
        systemImage: String,
        keywords: [String],
        aliases: [ToolAlias] = [],
        pasteRoutes: [PasteRoute] = [],
        pageFactory: @escaping ToolPageFactory
    ) {
        self.id = id
        self.title = title
        self.categoryID = categoryID
        self.systemImage = systemImage
        self.keywords = keywords
        self.aliases = aliases
        self.pasteRoutes = pasteRoutes
        self.pageFactory = pageFactory
    }

    static func == (lhs: RegisteredTool, rhs: RegisteredTool) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}
