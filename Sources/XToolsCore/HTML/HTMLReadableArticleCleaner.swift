import Foundation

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
        let document = try FastHTMLDocument.parse(
            article.contentHTML,
            baseURI: baseURL.absoluteString,
            isFragment: true
        )
        let body = document.bodyIndex

        cleanSubtree(body, in: document, baseURL: baseURL, stripParityStructures: policy == .readableArticleParity)

        let title = normalizedText(article.title)
        if !title.isEmpty {
            _ = removeEquivalentTitleHeading(title, in: body, doc: document)
        }

        guard hasMeaningfulContent(in: body, doc: document) else {
            throw HTMLReadableArticleExtractionError.articleBecameEmptyAfterCleaning
        }

        if !title.isEmpty {
            let titleContainer = preferredTitleContainer(in: body, doc: document)
            document.prependElement(tag: "h2", text: title, to: titleContainer)
        }

        let contentHTML = serializedReadableRoot(from: body, doc: document)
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
        _ parent: Int32,
        in doc: FastHTMLDocument,
        baseURL: URL,
        stripParityStructures: Bool
    ) {
        var child = doc.nodes[Int(parent)].firstChild
        while child >= 0 {
            let next = doc.nodes[Int(child)].nextSibling
            guard let tag = doc.tagName(of: child) else {
                child = next
                continue
            }

            if shouldRemoveElement(child, tag: tag, in: doc, stripParityStructures: stripParityStructures) {
                doc.removeNode(child)
                child = next
                continue
            }

            if tag == "a", let raw = doc.attribute("href", on: child) {
                if let absolute = resolvedURLString(raw, relativeTo: baseURL) {
                    doc.setAttribute("href", value: absolute, on: child)
                }
            } else if tag == "img", let raw = doc.attribute("src", on: child) {
                if let absolute = resolvedURLString(raw, relativeTo: baseURL) {
                    doc.setAttribute("src", value: absolute, on: child)
                }
            }

            cleanSubtree(child, in: doc, baseURL: baseURL, stripParityStructures: stripParityStructures)

            if stripParityStructures && tag == "code" {
                doc.unwrapNode(child)
            }
            child = next
        }
    }

    private static func shouldRemoveElement(
        _ element: Int32,
        tag: String,
        in doc: FastHTMLDocument,
        stripParityStructures: Bool
    ) -> Bool {
        if unsafeTags.contains(tag) {
            return true
        }
        if stripParityStructures && parityRemovedTags.contains(tag) {
            return true
        }
        if doc.hasAttribute("hidden", on: element) {
            return true
        }
        if let ariaHidden = doc.attribute("aria-hidden", on: element),
           Self.trimmedASCIIEqualsTrue(ariaHidden) {
            return true
        }
        if doc.attribute("id", on: element) == "toc" {
            return true
        }
        if let rawClass = doc.attribute("class", on: element),
           !rawClass.isEmpty {
            let lowerClass = rawClass.lowercased()
            for needle in substringRemovedClasses where lowerClass.contains(needle) {
                return true
            }
            if tag == "a" && lowerClass.contains("permalink") {
                return true
            }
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
        return (utf8[i0] | 0x20) == 0x74
            && (utf8[i1] | 0x20) == 0x72
            && (utf8[i2] | 0x20) == 0x75
            && (utf8[i3] | 0x20) == 0x65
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

    private static func removeEquivalentTitleHeading(_ title: String, in parent: Int32, doc: FastHTMLDocument) -> Bool {
        var child = doc.nodes[Int(parent)].firstChild
        while child >= 0 {
            let next = doc.nodes[Int(child)].nextSibling
            if let tag = doc.tagName(of: child) {
                if headingTags.contains(tag),
                   normalizedText(doc.textContent(of: child)) == title {
                    doc.removeNode(child)
                    return true
                }
                if removeEquivalentTitleHeading(title, in: child, doc: doc) {
                    return true
                }
            }
            child = next
        }
        return false
    }

    private static func hasMeaningfulContent(in root: Int32, doc: FastHTMLDocument) -> Bool {
        if containsMeaningfulElement(in: root, doc: doc) {
            return true
        }
        return !normalizedText(doc.textContent(of: root)).isEmpty
    }

    private static func containsMeaningfulElement(in parent: Int32, doc: FastHTMLDocument) -> Bool {
        var child = doc.nodes[Int(parent)].firstChild
        while child >= 0 {
            if let tag = doc.tagName(of: child) {
                if meaningfulTags.contains(tag) {
                    return true
                }
                if containsMeaningfulElement(in: child, doc: doc) {
                    return true
                }
            }
            child = doc.nodes[Int(child)].nextSibling
        }
        return false
    }

    private static func firstElementChild(of parent: Int32, doc: FastHTMLDocument) -> Int32? {
        var child = doc.nodes[Int(parent)].firstChild
        while child >= 0 {
            if doc.tagName(of: child) != nil { return child }
            child = doc.nodes[Int(child)].nextSibling
        }
        return nil
    }

    private static func elementChildCount(of parent: Int32, doc: FastHTMLDocument) -> Int {
        var count = 0
        var child = doc.nodes[Int(parent)].firstChild
        while child >= 0 {
            if doc.tagName(of: child) != nil { count += 1 }
            child = doc.nodes[Int(child)].nextSibling
        }
        return count
    }

    private static func preferredTitleContainer(in body: Int32, doc: FastHTMLDocument) -> Int32 {
        if let readabilityRoot = findElementByID("readability-page-1", in: body, doc: doc) {
            return firstElementChild(of: readabilityRoot, doc: doc) ?? readabilityRoot
        }
        if elementChildCount(of: body, doc: doc) == 1, let onlyChild = firstElementChild(of: body, doc: doc) {
            return onlyChild
        }
        return body
    }

    private static func serializedReadableRoot(from body: Int32, doc: FastHTMLDocument) -> String {
        if let readabilityRoot = findElementByID("readability-page-1", in: body, doc: doc) {
            return doc.outerHTML(of: readabilityRoot)
        }
        return "<div id=\"readability-page-1\" class=\"page\">\(doc.innerHTML(of: body))</div>"
    }

    private static func findElementByID(_ targetID: String, in parent: Int32, doc: FastHTMLDocument) -> Int32? {
        var child = doc.nodes[Int(parent)].firstChild
        while child >= 0 {
            if doc.tagName(of: child) != nil {
                if doc.attribute("id", on: child) == targetID {
                    return child
                }
                if let found = findElementByID(targetID, in: child, doc: doc) {
                    return found
                }
            }
            child = doc.nodes[Int(child)].nextSibling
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
