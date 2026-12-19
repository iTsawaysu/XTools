import Foundation
import SwiftSoup

public enum HTMLReadableArticleCleaner {
    private static let unsafeTags: Set<String> = [
        "script", "style", "template", "noscript", "iframe", "object", "embed", "canvas", "svg",
        "nav", "aside", "footer", "header", "form"
    ]

    private static let parityRemovedTags: Set<String> = ["pre", "ul", "ol"]

    private static let exactRemovedClasses: Set<String> = [
        "toc", "advert", "ads", "related"
    ]

    private static let substringRemovedClasses: [String] = [
        "table-of-contents",
        "breadcrumb",
        "sidebar",
        "navigation",
        "share",
        "qrcode",
        "qr-code",
        "advertisement",
        "recommendation",
        "comments"
    ]

    private static let exactPermalinkClasses: Set<String> = [
        "header-anchor", "anchor", "anchor-link"
    ]

    private static let headingTags: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]

    private static let meaningfulTags: Set<String> = [
        "p", "blockquote", "table", "img", "h1", "h2", "h3", "h4", "h5", "h6"
    ]

    public static func clean(
        _ article: HTMLReadableArticle,
        baseURL: URL,
        policy: HTMLReadableArticleCleaningPolicy
    ) throws -> HTMLReadableArticle {
        let document = try SwiftSoup.parseBodyFragment(
            article.contentHTML,
            baseURL.absoluteString
        )
        document.outputSettings().prettyPrint(pretty: true)
        guard let body = document.body() else {
            throw HTMLReadableArticleExtractionError.articleNotFound
        }

        // 将原先 41 遍全树 CSS 选择器与链接解析合并为单遍剪枝深度优先遍历，
        // 被移除子树不再向下扫描，同时保持逐元素语义完全一致。
        try cleanSubtree(body, baseURL: baseURL, stripParityStructures: policy == .readableArticleParity)

        let title = normalizedText(article.title)
        if !title.isEmpty {
            _ = try removeEquivalentTitleHeading(title, in: body)
        }

        guard hasMeaningfulContent(in: body) else {
            throw HTMLReadableArticleExtractionError.articleBecameEmptyAfterCleaning
        }

        if !title.isEmpty {
            let titleContainer = try preferredTitleContainer(in: body)
            try titleContainer.prependElement("h2").text(title)
        }

        let contentHTML = try serializedReadableRoot(from: body)
        return HTMLReadableArticle(
            title: title,
            contentHTML: contentHTML,
            excerpt: article.excerpt,
            byline: article.byline,
            siteName: article.siteName,
            language: article.language
        )
    }

    private static func cleanSubtree(
        _ parent: Element,
        baseURL: URL,
        stripParityStructures: Bool
    ) throws {
        let children = parent.children().array()
        for child in children {
            let tag = child.tagNameNormal()
            if shouldRemoveElement(child, tag: tag, stripParityStructures: stripParityStructures) {
                try child.remove()
                continue
            }

            if tag == "a", child.hasAttr("href") {
                let raw = try child.attr("href")
                if let absolute = resolvedURLString(raw, relativeTo: baseURL) {
                    try child.attr("href", absolute)
                }
            } else if tag == "img", child.hasAttr("src") {
                let raw = try child.attr("src")
                if let absolute = resolvedURLString(raw, relativeTo: baseURL) {
                    try child.attr("src", absolute)
                }
            }

            try cleanSubtree(child, baseURL: baseURL, stripParityStructures: stripParityStructures)

            if stripParityStructures && tag == "code" {
                _ = try child.unwrap()
            }
        }
    }

    private static func shouldRemoveElement(
        _ element: Element,
        tag: String,
        stripParityStructures: Bool
    ) -> Bool {
        if unsafeTags.contains(tag) {
            return true
        }
        if stripParityStructures && parityRemovedTags.contains(tag) {
            return true
        }
        if element.hasAttr("hidden") {
            return true
        }
        if element.hasAttr("aria-hidden"),
           let ariaHidden = try? element.attr("aria-hidden"),
           Self.trimmedASCIIEqualsTrue(ariaHidden) {
            return true
        }
        // HTML/CSS `#toc` ID 选择器按大小写敏感精确匹配，保持与 SwiftSoup `Evaluator.Id` 一致。
        if element.hasAttr("id"),
           element.id() == "toc" {
            return true
        }
        if element.hasAttr("class"),
           let rawClass = try? element.attr("class"),
           !rawClass.isEmpty {
            let lowerClass = rawClass.lowercased()
            for needle in substringRemovedClasses where lowerClass.contains(needle) {
                return true
            }
            if tag == "a" && lowerClass.contains("permalink") {
                return true
            }
            // HTML5 / SwiftSoup `hasClass` 按 UTF-8 字节级的 ASCII 空白分词（避免 Swift 将
            // `\r\n` 合并为单个扩展字形簇，同时不将 U+00A0 等非 ASCII 空白当作类分隔符）。
            if Self.containsMatchingExactClass(in: lowerClass, isAnchor: tag == "a") {
                return true
            }
        }
        return false
    }

    @inline(__always)
    private static func isHTMLASCIIWhitespaceByte(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0C || byte == 0x0D
    }

    private static func trimmedASCIIEqualsTrue(_ text: String) -> Bool {
        let utf8 = text.utf8
        var start = utf8.startIndex
        var end = utf8.endIndex
        while start < end && isHTMLASCIIWhitespaceByte(utf8[start]) {
            start = utf8.index(after: start)
        }
        while end > start {
            let prev = utf8.index(before: end)
            if isHTMLASCIIWhitespaceByte(utf8[prev]) {
                end = prev
            } else {
                break
            }
        }
        guard utf8.distance(from: start, to: end) == 4 else { return false }
        let i0 = start
        let i1 = utf8.index(after: i0)
        let i2 = utf8.index(after: i1)
        let i3 = utf8.index(after: i2)
        return (utf8[i0] | 0x20) == 0x74 // t
            && (utf8[i1] | 0x20) == 0x72 // r
            && (utf8[i2] | 0x20) == 0x75 // u
            && (utf8[i3] | 0x20) == 0x65 // e
    }

    private static func containsMatchingExactClass(in lowerClass: String, isAnchor: Bool) -> Bool {
        let utf8 = lowerClass.utf8
        var index = utf8.startIndex
        let end = utf8.endIndex
        while index < end {
            while index < end && isHTMLASCIIWhitespaceByte(utf8[index]) {
                index = utf8.index(after: index)
            }
            let tokenStart = index
            while index < end && !isHTMLASCIIWhitespaceByte(utf8[index]) {
                index = utf8.index(after: index)
            }
            if tokenStart < index {
                let name = String(decoding: utf8[tokenStart..<index], as: UTF8.self)
                if exactRemovedClasses.contains(name) {
                    return true
                }
                if isAnchor && exactPermalinkClasses.contains(name) {
                    return true
                }
            }
        }
        return false
    }

    private static func resolvedURLString(_ value: String, relativeTo baseURL: URL) -> String? {
        guard !value.isEmpty,
              let resolved = URL(string: value, relativeTo: baseURL)?.absoluteURL else {
            return nil
        }
        return resolved.absoluteString
    }

    private static func removeEquivalentTitleHeading(_ title: String, in parent: Element) throws -> Bool {
        for child in parent.children().array() {
            if headingTags.contains(child.tagNameNormal()),
               normalizedText(try child.text()) == title {
                try child.remove()
                return true
            }
            if try removeEquivalentTitleHeading(title, in: child) {
                return true
            }
        }
        return false
    }

    private static func hasMeaningfulContent(in root: Element) -> Bool {
        if containsMeaningfulElement(in: root) {
            return true
        }
        return !normalizedText((try? root.text()) ?? "").isEmpty
    }

    private static func containsMeaningfulElement(in parent: Element) -> Bool {
        for child in parent.children().array() {
            if meaningfulTags.contains(child.tagNameNormal()) {
                return true
            }
            if containsMeaningfulElement(in: child) {
                return true
            }
        }
        return false
    }

    private static func preferredTitleContainer(in body: Element) throws -> Element {
        if let readabilityRoot = findElementByID("readability-page-1", in: body) {
            return readabilityRoot.children().first ?? readabilityRoot
        }
        if body.children().count == 1, let onlyChild = body.children().first() {
            return onlyChild
        }
        return body
    }

    private static func serializedReadableRoot(from body: Element) throws -> String {
        if let readabilityRoot = findElementByID("readability-page-1", in: body) {
            return try readabilityRoot.outerHtml()
        }
        return "<div id=\"readability-page-1\" class=\"page\">\(try body.html())</div>"
    }

    private static func findElementByID(_ targetID: String, in parent: Element) -> Element? {
        for child in parent.children().array() {
            if child.id() == targetID {
                return child
            }
            if let found = findElementByID(targetID, in: child) {
                return found
            }
        }
        return nil
    }

    private static func normalizedText(_ text: String) -> String {
        text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }
}
