import Foundation
import Testing
@testable import XTools
@testable import XToolsCore

struct HTMLReadableArticleExtractorTests {
    @Test func extractsArticleWithoutReturningPageScripts() async throws {
        let baseURL = try #require(URL(string: "https://example.com/articles/test"))
        let longBody = String(repeating: "Readable article sentence with enough words for candidate scoring. ", count: 18)
        let html = """
        <!doctype html>
        <html>
          <head><title>Readable Test</title></head>
          <body>
            <nav>Navigation links that are not article content.</nav>
            <script>document.body.innerHTML = '<p>Script executed</p>';</script>
            <article>
              <h1>Readable Test</h1>
              <p>\(longBody)</p>
            </article>
            <footer>Footer template.</footer>
          </body>
        </html>
        """
        let extractor = RustHTMLReadableArticleExtractor()

        let article = try await extractor.extractArticle(from: html, baseURL: baseURL)

        #expect(article.title.contains("Readable Test"))
        #expect(article.contentHTML.contains("Readable article sentence"))
        #expect(!article.contentHTML.contains("Script executed"))
        #expect(!article.contentHTML.contains("Navigation links"))
        #expect(!article.contentHTML.contains("Footer template"))
    }

    @Test func cancellationDoesNotPublishAReadabilityFailure() async throws {
        let baseURL = try #require(URL(string: "https://example.com"))
        let extractor = RustHTMLReadableArticleExtractor()
        let task = Task {
            try await extractor.extractArticle(
                from: "<html><body><article><p>\(String(repeating: "content ", count: 500))</p></article></body></html>",
                baseURL: baseURL
            )
        }

        task.cancel()

        await #expect {
            _ = try await task.value
        } throws: { error in
            error is CancellationError
        }
    }
}
