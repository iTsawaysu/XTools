import Foundation
import XToolsCore

enum MarkdownDocument {
    private enum RawBlock: Decodable {
        case paragraph(c: [RawInline])
        case heading(l: Int, c: [RawInline])
        case blockquote(b: [RawBlock])
        case bulletList(tight: Bool, items: [[RawBlock]])
        case orderedList(tight: Bool, start: Int, items: [[RawBlock]])
        case taskList(tight: Bool, items: [RawTaskItem])
        case codeBlock(info: String?, text: String)
        case htmlBlock(text: String)
        case table(align: [Int], rows: [[[RawInline]]])
        case rule

        enum CodingKeys: String, CodingKey {
            case t, c, l, b, tight, items, start, info, text, align, rows
        }

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            let kind = try box.decode(String.self, forKey: .t)
            switch kind {
            case "p":
                self = .paragraph(c: try box.decode([RawInline].self, forKey: .c))
            case "h":
                self = .heading(
                    l: try box.decode(Int.self, forKey: .l),
                    c: try box.decode([RawInline].self, forKey: .c)
                )
            case "q":
                self = .blockquote(b: try box.decode([RawBlock].self, forKey: .b))
            case "ul":
                self = .bulletList(
                    tight: try box.decode(Bool.self, forKey: .tight),
                    items: try box.decode([[RawBlock]].self, forKey: .items)
                )
            case "ol":
                self = .orderedList(
                    tight: try box.decode(Bool.self, forKey: .tight),
                    start: try box.decode(Int.self, forKey: .start),
                    items: try box.decode([[RawBlock]].self, forKey: .items)
                )
            case "tl":
                self = .taskList(
                    tight: try box.decode(Bool.self, forKey: .tight),
                    items: try box.decode([RawTaskItem].self, forKey: .items)
                )
            case "code":
                self = .codeBlock(
                    info: try box.decodeIfPresent(String.self, forKey: .info),
                    text: try box.decode(String.self, forKey: .text)
                )
            case "html":
                self = .htmlBlock(text: try box.decode(String.self, forKey: .text))
            case "tbl":
                self = .table(
                    align: try box.decode([Int].self, forKey: .align),
                    rows: try box.decode([[[RawInline]]].self, forKey: .rows)
                )
            default:
                self = .rule
            }
        }

        func toBlock() -> MarkdownBlock {
            switch self {
            case .paragraph(let c):
                return .paragraph(content: c.map { $0.toInline() })
            case .heading(let l, let c):
                return .heading(level: l, content: c.map { $0.toInline() })
            case .blockquote(let b):
                return .blockquote(children: b.map { $0.toBlock() })
            case .bulletList(let tight, let items):
                return .bulletedList(
                    isTight: tight,
                    items: items.map { MarkdownListItem(children: $0.map { $0.toBlock() }) }
                )
            case .orderedList(let tight, let start, let items):
                return .numberedList(
                    isTight: tight,
                    start: start,
                    items: items.map { MarkdownListItem(children: $0.map { $0.toBlock() }) }
                )
            case .taskList(let tight, let items):
                return .taskList(
                    isTight: tight,
                    items: items.map { MarkdownTaskListItem(isCompleted: $0.checked, children: $0.b.map { $0.toBlock() }) }
                )
            case .codeBlock(let info, let text):
                return .codeBlock(fenceInfo: info, content: text)
            case .htmlBlock(let text):
                return .htmlBlock(content: text)
            case .table(let align, let rows):
                let cols: [MarkdownTableColumnAlignment] = align.map {
                    switch $0 {
                    case 1: return .left
                    case 2: return .center
                    case 3: return .right
                    default: return .none
                    }
                }
                return .table(
                    columnAlignments: cols,
                    rows: rows.map { row in
                        MarkdownTableRow(cells: row.map { cell in
                            MarkdownTableCell(content: cell.map { $0.toInline() })
                        })
                    }
                )
            case .rule:
                return .thematicBreak
            }
        }
    }

    private struct RawTaskItem: Decodable {
        let checked: Bool
        let b: [RawBlock]
    }

    private enum RawInline: Decodable {
        case text(String)
        case softBreak
        case hardBreak
        case code(String)
        case html(String)
        case em([RawInline])
        case strong([RawInline])
        case strike([RawInline])
        case link(String, [RawInline])
        case image(String, [RawInline])

        enum CodingKeys: String, CodingKey {
            case t, v, c, u
        }

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            let kind = try box.decode(String.self, forKey: .t)
            switch kind {
            case "tx": self = .text(try box.decode(String.self, forKey: .v))
            case "sb": self = .softBreak
            case "lb": self = .hardBreak
            case "cd": self = .code(try box.decode(String.self, forKey: .v))
            case "ht": self = .html(try box.decode(String.self, forKey: .v))
            case "em": self = .em(try box.decode([RawInline].self, forKey: .c))
            case "st": self = .strong(try box.decode([RawInline].self, forKey: .c))
            case "dl": self = .strike(try box.decode([RawInline].self, forKey: .c))
            case "lk": self = .link(try box.decode(String.self, forKey: .u), try box.decode([RawInline].self, forKey: .c))
            case "im": self = .image(try box.decode(String.self, forKey: .u), try box.decode([RawInline].self, forKey: .c))
            default: self = .text("")
            }
        }

        func toInline() -> MarkdownInline {
            switch self {
            case .text(let v): return .text(v)
            case .softBreak: return .softBreak
            case .hardBreak: return .lineBreak
            case .code(let v): return .code(v)
            case .html(let v): return .html(v)
            case .em(let c): return .emphasis(children: c.map { $0.toInline() })
            case .strong(let c): return .strong(children: c.map { $0.toInline() })
            case .strike(let c): return .strikethrough(children: c.map { $0.toInline() })
            case .link(let u, let c): return .link(destination: u, children: c.map { $0.toInline() })
            case .image(let u, let c): return .image(source: u, children: c.map { $0.toInline() })
            }
        }
    }

    static func parse(_ markdown: String) -> [MarkdownBlock] {
        guard !markdown.isEmpty else { return [] }
        let res = RustCoreBridge.markdownParseJSON(markdown)
        guard res.code == 0, let data = res.json.data(using: .utf8),
              let raw = try? JSONDecoder().decode([RawBlock].self, from: data) else {
            return []
        }
        return raw.map { $0.toBlock() }
    }
}
