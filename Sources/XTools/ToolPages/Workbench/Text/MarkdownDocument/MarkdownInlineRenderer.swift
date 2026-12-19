// Adapted from MarkdownUI (https://github.com/gonzalezreal/swift-markdown-ui),
// The MIT License, Copyright (c) 2020 Guillermo Gonzalez.
// 行内渲染：把文档模型的行内节点组合成 NSAttributedString。
// 上游用 TextStyle DSL + FontProperties 属性延后解析；这里以字段级字体组合
// （MarkdownFontProperties）表达同样的嵌套语义——子样式只覆盖它显式设置的字段，
// 例如 ***粗斜体*** 必须同时保留斜体与 semibold。预览的 Clay 令牌与测试 oracle
// 的 plain 集合都通过 MarkdownInlineStyleSet 注入。

import AppKit

/// 字体属性的字段级组合：nil/false 表示从外层继承。
/// 语义与上游 FontProperties 一致，只是不借助 AttributeContainer 延后解析。
struct MarkdownFontProperties: Sendable, Equatable, Hashable {
    var size: Double?
    var weight: NSFont.Weight?
    var design: NSFontDescriptor.SystemDesign?
    var italic = false

    func merging(_ other: MarkdownFontProperties) -> MarkdownFontProperties {
        var merged = self
        if let size = other.size { merged.size = size }
        if let weight = other.weight { merged.weight = weight }
        if let design = other.design { merged.design = design }
        if other.italic { merged.italic = true }
        return merged
    }

    var isEmpty: Bool {
        size == nil && weight == nil && design == nil && !italic
    }

    private final class FontCacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cache: [MarkdownFontProperties: NSFont] = [:]

        func font(for key: MarkdownFontProperties) -> NSFont {
            lock.lock()
            if let existing = cache[key] {
                lock.unlock()
                return existing
            }
            lock.unlock()

            let points = key.size ?? MarkdownFontProperties.defaultSize
            let base = key.design == .monospaced
                ? NSFont.monospacedSystemFont(ofSize: points, weight: key.weight ?? .regular)
                : NSFont.systemFont(ofSize: points, weight: key.weight ?? .regular)
            let resolved: NSFont
            if key.italic {
                let descriptor = base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(.italic))
                resolved = NSFont(descriptor: descriptor, size: points) ?? base
            } else {
                resolved = base
            }

            lock.lock()
            if cache.count < 256 {
                cache[key] = resolved
            }
            lock.unlock()
            return resolved
        }
    }

    private static let fontCache = FontCacheBox()

    var font: NSFont {
        Self.fontCache.font(for: self)
    }

    /// 与上游 FontProperties.defaultSize 一致（macOS 为 13）。
    static let defaultSize = 13.0
}

/// 一组行内样式。`Style` 只描述相对外层的覆盖项；渲染时先合并字体属性，
/// 再把非字体属性并入富文本属性表（显式设置的键覆盖继承值）。
struct MarkdownInlineStyleSet: Sendable {
    struct Style: Sendable {
        var fontProperties = MarkdownFontProperties()
        var foregroundColor: NSColor?
        var backgroundColor: NSColor?
        var underlineStyle: NSUnderlineStyle?
        var strikethroughStyle: NSUnderlineStyle?
    }

    var baseFont = MarkdownFontProperties()
    var baseForegroundColor: NSColor?
    var code = Style()
    var emphasis = Style()
    var strong = Style()
    var strikethrough = Style()
    var link = Style()

    /// vendored 默认 Theme() 的等价集合：无主题色、无字号覆盖，供测试 oracle 使用。
    static let plain = MarkdownInlineStyleSet(
        code: Style(fontProperties: .init(design: .monospaced)),
        emphasis: Style(fontProperties: .init(italic: true)),
        strong: Style(fontProperties: .init(weight: .semibold)),
        strikethrough: Style(strikethroughStyle: .single)
    )
}

extension MarkdownInline {
    func renderAttributedString(styleSet: MarkdownInlineStyleSet) -> AttributedString {
        var renderer = MarkdownAttributedStringInlineRenderer(styleSet: styleSet)
        renderer.render(self)
        return AttributedString(renderer.result)
    }
}

struct MarkdownAttributedStringInlineRenderer {
    private(set) var result: NSMutableAttributedString
    private let styleSet: MarkdownInlineStyleSet
    private var fontProperties: MarkdownFontProperties
    private var attributes: [NSAttributedString.Key: Any]
    private var shouldSkipNextWhitespace = false
    var image: ((String, String) -> NSAttributedString)?

    init(
        styleSet: MarkdownInlineStyleSet,
        target: NSMutableAttributedString = NSMutableAttributedString(),
        baseAttributes: [NSAttributedString.Key: Any]? = nil
    ) {
        self.result = target
        self.styleSet = styleSet
        self.fontProperties = styleSet.baseFont
        if let baseAttributes {
            self.attributes = baseAttributes
        } else {
            var attrs: [NSAttributedString.Key: Any] = [.font: styleSet.baseFont.font]
            if let color = styleSet.baseForegroundColor { attrs[.foregroundColor] = color }
            self.attributes = attrs
        }
    }

    mutating func render(_ inline: MarkdownInline) {
        switch inline {
        case .text(let content):
            self.renderText(content)
        case .softBreak:
            self.renderSoftBreak()
        case .lineBreak:
            self.renderLineBreak()
        case .code(let content):
            self.renderCode(content)
        case .html(let content):
            self.renderHTML(content)
        case .emphasis(let children):
            self.renderStyled(children, style: styleSet.emphasis)
        case .strong(let children):
            self.renderStyled(children, style: styleSet.strong)
        case .strikethrough(let children):
            self.renderStyled(children, style: styleSet.strikethrough)
        case .link(let destination, let children):
            self.renderLink(destination: destination, children: children)
        case .image(let source, let children):
            guard let image else { return }
            let start = result.length
            result.append(image(source, children.renderPlainText()))
            if let link = attributes[.link] {
                result.addAttribute(.link, value: link, range: NSRange(location: start, length: result.length - start))
            }
        }
    }

    private mutating func renderText(_ text: String) {
        self.append(text)
    }

    private mutating func renderSoftBreak() {
        if self.shouldSkipNextWhitespace {
            self.shouldSkipNextWhitespace = false
        } else {
            self.append(" ")
        }
    }

    private mutating func renderLineBreak() {
        self.append("\n")
    }

    private mutating func renderCode(_ code: String) {
        let savedProperties = self.fontProperties
        let savedAttributes = self.attributes
        self.enter(style: styleSet.code)
        self.append(code)
        self.fontProperties = savedProperties
        self.attributes = savedAttributes
    }

    private mutating func renderHTML(_ html: String) {
        guard !html.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<!--") else {
            return
        }
        let tag = MarkdownHTMLTag(html)
        switch tag?.name.lowercased() {
        case "br":
            self.renderLineBreak()
            self.shouldSkipNextWhitespace = true
        default:
            // 行内 HTML 按字面文本渲染（与上游预览一致，原始 HTML 不执行）。
            self.append(html)
        }
    }

    private mutating func renderStyled(_ children: [MarkdownInline], style: MarkdownInlineStyleSet.Style) {
        let savedProperties = self.fontProperties
        let savedAttributes = self.attributes
        self.enter(style: style)
        for child in children {
            self.render(child)
        }
        self.fontProperties = savedProperties
        self.attributes = savedAttributes
    }

    private mutating func renderLink(destination: String, children: [MarkdownInline]) {
        let savedProperties = self.fontProperties
        let savedAttributes = self.attributes
        self.enter(style: styleSet.link)
        self.attributes[.link] = URL(string: destination)
        for child in children {
            self.render(child)
        }
        self.fontProperties = savedProperties
        self.attributes = savedAttributes
    }

    private mutating func enter(style: MarkdownInlineStyleSet.Style) {
        if !style.fontProperties.isEmpty {
            let nextProperties = self.fontProperties.merging(style.fontProperties)
            if nextProperties != self.fontProperties {
                self.fontProperties = nextProperties
                self.attributes[.font] = nextProperties.font
            }
        }
        if let color = style.foregroundColor {
            self.attributes[.foregroundColor] = color
        }
        if let backgroundColor = style.backgroundColor {
            self.attributes[.backgroundColor] = backgroundColor
        }
        if let underlineStyle = style.underlineStyle {
            self.attributes[.underlineStyle] = underlineStyle.rawValue
        }
        if let strikethroughStyle = style.strikethroughStyle {
            self.attributes[.strikethroughStyle] = strikethroughStyle.rawValue
        }
    }

    private mutating func append(_ text: String) {
        var text = text
        if self.shouldSkipNextWhitespace {
            self.shouldSkipNextWhitespace = false
            let trimmed = text.unicodeScalars.drop { $0.properties.isWhitespace }
            if trimmed.startIndex != text.unicodeScalars.startIndex {
                text = String(trimmed)
            }
        }
        guard !text.isEmpty else { return }
        let start = result.length
        result.replaceCharacters(in: NSRange(location: start, length: 0), with: text)
        let addedLength = result.length - start
        if addedLength > 0 {
            result.setAttributes(attributes, range: NSRange(location: start, length: addedLength))
        }
    }
}

private struct MarkdownHTMLTag {
    let name: String

    private enum Constants {
        static let tagExpression = try! NSRegularExpression(pattern: "<\\/?([a-zA-Z0-9]+)[^>]*>")
    }

    init?(_ description: String) {
        guard description.utf8.contains(UInt8(ascii: "<")) else { return nil }
        guard
            let match = Constants.tagExpression.firstMatch(
                in: description,
                range: NSRange(description.startIndex..., in: description)
            ),
            let nameRange = Range(match.range(at: 1), in: description)
        else {
            return nil
        }
        self.name = String(description[nameRange])
    }
}
