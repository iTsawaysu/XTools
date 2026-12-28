import Foundation
@testable import XTools

extension Array where Element == MarkdownBlock {
    func renderPlainText() -> String {
        let joined = map { $0.renderPlainText() }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        return joined.hasSuffix("\n") ? String(joined.dropLast()) : joined
    }

    func renderHTML() -> String {
        map { $0.renderHTML() }.joined()
    }

    func renderFirstTextBlockAttributedString() -> AttributedString? {
        guard let block = first else { return nil }
        let inlines: [MarkdownInline]
        switch block {
        case .paragraph(let content), .heading(_, let content):
            inlines = content
        default:
            return nil
        }

        return inlines.reduce(into: AttributedString()) { result, inline in
            result += inline.renderAttributedString(styleSet: .plain)
        }
    }
}

private func escapeHTMLText(_ text: String) -> String {
    text
        .replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
}

private func escapeHTMLAttr(_ text: String) -> String {
    escapeHTMLText(text).replacingOccurrences(of: "\"", with: "&quot;")
}

private extension MarkdownBlock {
    func renderPlainText() -> String {
        switch self {
        case .blockquote(let children):
            return children.map { $0.renderPlainText() }.joined(separator: "\n")
        case .bulletedList(_, let items), .numberedList(_, _, let items):
            return items.map { $0.children.map { $0.renderPlainText() }.joined(separator: "\n") }.joined(separator: "\n")
        case .taskList(_, let items):
            return items.map { $0.children.map { $0.renderPlainText() }.joined(separator: "\n") }.joined(separator: "\n")
        case .codeBlock(_, let content):
            return content
        case .htmlBlock:
            return ""
        case .paragraph(let content), .heading(_, let content):
            return content.renderPlainTextDeep()
        case .table(_, let rows):
            return rows.map { $0.cells.map { $0.content.renderPlainTextDeep() }.joined(separator: "\t") }.joined(separator: "\n")
        case .thematicBreak:
            return ""
        }
    }

    func renderHTML() -> String {
        switch self {
        case .blockquote(let children):
            return "<blockquote>\n\(children.map { $0.renderHTML() }.joined())</blockquote>\n"
        case .bulletedList(let tight, let items):
            let body = items.map { item -> String in
                let inner = tight ? renderTightListItem(item.children) : item.children.map { $0.renderHTML() }.joined()
                return "<li>\(inner)</li>\n"
            }.joined()
            return "<ul>\n\(body)</ul>\n"
        case .numberedList(let tight, let start, let items):
            let startAttr = start == 1 ? "" : " start=\"\(start)\""
            let body = items.map { item -> String in
                let inner = tight ? renderTightListItem(item.children) : item.children.map { $0.renderHTML() }.joined()
                return "<li>\(inner)</li>\n"
            }.joined()
            return "<ol\(startAttr)>\n\(body)</ol>\n"
        case .taskList(let tight, let items):
            let body = items.map { item -> String in
                let check = item.isCompleted ? " checked=\"\"" : ""
                let inner = tight ? renderTightListItem(item.children) : item.children.map { $0.renderHTML() }.joined()
                return "<li><input type=\"checkbox\" disabled=\"\"\(check) /> \(inner)</li>\n"
            }.joined()
            return "<ul>\n\(body)</ul>\n"
        case .codeBlock(let fenceInfo, let content):
            let lang = fenceInfo?.split(whereSeparator: \.isWhitespace).first.map(String.init)
            let cls = (lang?.isEmpty == false) ? " class=\"language-\(escapeHTMLAttr(lang!))\"" : ""
            return "<pre><code\(cls)>\(escapeHTMLText(content))</code></pre>\n"
        case .htmlBlock:
            return "<!-- raw HTML omitted -->\n"
        case .paragraph(let content):
            return "<p>\(content.renderHTML())</p>\n"
        case .heading(let level, let content):
            return "<h\(level)>\(content.renderHTML())</h\(level)>\n"
        case .table(let alignments, let rows):
            guard let head = rows.first else { return "" }
            func alignAttr(_ idx: Int) -> String {
                guard alignments.indices.contains(idx) else { return "" }
                switch alignments[idx] {
                case .left: return " align=\"left\""
                case .center: return " align=\"center\""
                case .right: return " align=\"right\""
                case .none: return ""
                }
            }
            let ths = head.cells.enumerated().map { idx, c in "<th\(alignAttr(idx))>\(c.content.renderHTML())</th>\n" }.joined()
            var out = "<table>\n<thead>\n<tr>\n\(ths)</tr>\n</thead>\n"
            let bodyRows = rows.dropFirst()
            if !bodyRows.isEmpty {
                out += "<tbody>\n"
                for row in bodyRows {
                    let tds = row.cells.enumerated().map { idx, c in "<td\(alignAttr(idx))>\(c.content.renderHTML())</td>\n" }.joined()
                    out += "<tr>\n\(tds)</tr>\n"
                }
                out += "</tbody>\n"
            }
            out += "</table>\n"
            return out
        case .thematicBreak:
            return "<hr />\n"
        }
    }
}

private func renderTightListItem(_ blocks: [MarkdownBlock]) -> String {
    if blocks.count == 1, case .paragraph(let inlines) = blocks[0] {
        return inlines.renderHTML()
    }
    return blocks.map { $0.renderHTML() }.joined()
}

private extension Array where Element == MarkdownInline {
    func renderHTML() -> String {
        map { inline -> String in
            switch inline {
            case .text(let s): return escapeHTMLText(s)
            case .softBreak: return "\n"
            case .lineBreak: return "<br />\n"
            case .code(let s): return "<code>\(escapeHTMLText(s))</code>"
            case .html: return "<!-- raw HTML omitted -->"
            case .emphasis(let c): return "<em>\(c.renderHTML())</em>"
            case .strong(let c): return "<strong>\(c.renderHTML())</strong>"
            case .strikethrough(let c): return "<del>\(c.renderHTML())</del>"
            case .link(let dest, let c): return "<a href=\"\(escapeHTMLAttr(dest))\">\(c.renderHTML())</a>"
            case .image(let src, let c): return "<img src=\"\(escapeHTMLAttr(src))\" alt=\"\(escapeHTMLAttr(c.renderPlainTextDeep()))\" />"
            }
        }.joined()
    }

    func renderPlainTextDeep() -> String {
        map { inline -> String in
            switch inline {
            case .text(let s), .code(let s): return s
            case .html: return ""
            case .softBreak: return "\n"
            case .lineBreak: return "\n"
            case .emphasis(let c), .strong(let c), .strikethrough(let c), .link(_, let c), .image(_, let c):
                return c.renderPlainTextDeep()
            }
        }.joined()
    }
}
