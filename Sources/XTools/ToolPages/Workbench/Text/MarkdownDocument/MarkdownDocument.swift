enum MarkdownBlock: Hashable, Sendable {
    case blockquote(children: [MarkdownBlock])
    case bulletedList(isTight: Bool, items: [MarkdownListItem])
    case numberedList(isTight: Bool, start: Int, items: [MarkdownListItem])
    case taskList(isTight: Bool, items: [MarkdownTaskListItem])
    case codeBlock(fenceInfo: String?, content: String)
    case htmlBlock(content: String)
    case paragraph(content: [MarkdownInline])
    case heading(level: Int, content: [MarkdownInline])
    case table(columnAlignments: [MarkdownTableColumnAlignment], rows: [MarkdownTableRow])
    case thematicBreak
}

enum MarkdownInline: Hashable, Sendable {
    case text(String)
    case softBreak
    case lineBreak
    case code(String)
    case html(String)
    case emphasis(children: [MarkdownInline])
    case strong(children: [MarkdownInline])
    case strikethrough(children: [MarkdownInline])
    case link(destination: String, children: [MarkdownInline])
    case image(source: String, children: [MarkdownInline])
}

struct MarkdownListItem: Hashable, Sendable {
    let children: [MarkdownBlock]
}

struct MarkdownTaskListItem: Hashable, Sendable {
    let isCompleted: Bool
    let children: [MarkdownBlock]
}

enum MarkdownTableColumnAlignment: Character, Sendable {
    case none = "\0"
    case left = "l"
    case center = "c"
    case right = "r"
}

struct MarkdownTableRow: Hashable, Sendable {
    let cells: [MarkdownTableCell]
}

struct MarkdownTableCell: Hashable, Sendable {
    let content: [MarkdownInline]
}

struct MarkdownImageData: Hashable, Sendable {
    var source: String
    var alt: String
    var destination: String?
}

extension MarkdownInline {
    var imageData: MarkdownImageData? {
        switch self {
        case .image(let source, let children):
            return .init(source: source, alt: children.renderPlainText(), destination: nil)
        case .link(let destination, let children) where children.count == 1:
            guard var imageData = children.first?.imageData else { return nil }
            imageData.destination = destination
            return imageData
        default:
            return nil
        }
    }
}

extension Sequence where Element == MarkdownInline {
    func renderPlainText() -> String {
        flatMap { inline -> [String] in
            switch inline {
            case .text(let content), .code(let content), .html(let content):
                return [content]
            case .softBreak:
                return [" "]
            case .lineBreak:
                return ["\n"]
            default:
                return []
            }
        }
        .joined()
    }
}
