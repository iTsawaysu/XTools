import Foundation

public struct HTMLReadableArticle: Equatable, Sendable {
    public let title: String
    public let contentHTML: String
    public let excerpt: String?
    public let byline: String?
    public let siteName: String?
    public let language: String?

    public init(
        title: String,
        contentHTML: String,
        excerpt: String? = nil,
        byline: String? = nil,
        siteName: String? = nil,
        language: String? = nil
    ) {
        self.title = title
        self.contentHTML = contentHTML
        self.excerpt = excerpt
        self.byline = byline
        self.siteName = siteName
        self.language = language
    }
}

public enum HTMLReadableArticleCleaningPolicy: Equatable, Sendable {
    case sourceFidelity
    case readableArticleParity
}

public enum HTMLReadableArticleExtractionError: Error, Equatable, Sendable, LocalizedError {
    case readabilityUnavailable
    case readabilityTimedOut
    case readabilityMalformedResult
    case articleNotFound
    case articleBecameEmptyAfterCleaning

    public var errorDescription: String? {
        switch self {
        case .readabilityUnavailable, .articleNotFound:
            return "未能识别网页正文。"
        case .readabilityTimedOut:
            return "网页正文解析超时。"
        case .readabilityMalformedResult:
            return "网页正文解析结果无效。"
        case .articleBecameEmptyAfterCleaning:
            return "网页正文清理后没有可转换内容。"
        }
    }
}

public protocol HTMLReadableArticleExtracting: Sendable {
    func extractArticle(from html: String, baseURL: URL) async throws -> HTMLReadableArticle
}

/// Pure-Rust Readability extractor powered by `dom_smoothie` (0 WebKit processes, ~1-2 ms).
public struct RustHTMLReadableArticleExtractor: HTMLReadableArticleExtracting {
    public init() {}

    private struct RawPayload: Decodable {
        let title: String
        let content: String
        let excerpt: String?
        let byline: String?
        let site_name: String?
        let lang: String?
    }

    public func extractArticle(from html: String, baseURL: URL) async throws -> HTMLReadableArticle {
        try Task.checkCancellation()
        return try extractSynchronously(from: html, baseURL: baseURL)
    }

    public func extractSynchronously(from html: String, baseURL: URL) throws -> HTMLReadableArticle {
        try Task.checkCancellation()
        let result = RustCoreBridge.htmlReadability(html: html, baseURL: baseURL.absoluteString)
        if result.code != 0 {
            throw HTMLReadableArticleExtractionError.articleNotFound
        }
        guard let data = result.json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(RawPayload.self, from: data) else {
            throw HTMLReadableArticleExtractionError.readabilityMalformedResult
        }
        let content = decoded.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else {
            throw HTMLReadableArticleExtractionError.articleNotFound
        }
        return HTMLReadableArticle(
            title: decoded.title,
            contentHTML: content,
            excerpt: decoded.excerpt,
            byline: decoded.byline,
            siteName: decoded.site_name,
            language: decoded.lang
        )
    }
}

public struct HTMLToMarkdownURLResult: Equatable, Sendable {
    public let finalURL: URL
    public let title: String
    public let cleanedHTML: String
    public let markdown: String
    public let warnings: [HTMLToMarkdownWarning]

    public init(
        finalURL: URL,
        title: String,
        cleanedHTML: String,
        markdown: String,
        warnings: [HTMLToMarkdownWarning]
    ) {
        self.finalURL = finalURL
        self.title = title
        self.cleanedHTML = cleanedHTML
        self.markdown = markdown
        self.warnings = warnings
    }
}

public enum HTMLToMarkdownURLPipelineStage: Equatable, Sendable {
    case fetching
    case extracting
    case converting
}
