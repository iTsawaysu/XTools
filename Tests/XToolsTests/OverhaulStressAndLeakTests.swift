import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import XTools
@testable import XToolsCore

struct OverhaulStressAndLeakTests {

    @Test func tenMegabyteJSONFormatsAndMinifiesCleanly() throws {
        // ~10 MB realistic JSON payload (array of structured objects)
        var parts: [String] = []
        parts.reserveCapacity(55_000)
        for i in 0..<55_000 {
            parts.append(#"{"z_id":\#(i),"a_name":"item_number_\#(i)","meta":{"active":true,"score":\#(i % 1000),"tags":["alpha","beta","gamma","delta"]},"desc":"stress_payload_row_value_0123456789abcdefghijklmnopqrstuvwxyz"}"#)
        }
        let payload = "[\(parts.joined(separator: ","))]"
        #expect(payload.utf8.count > 10_000_000)

        let minified = try JSONFormatting.minifyResult(payload)
        #expect(minified.text.utf8.count == payload.utf8.count)
        #expect(minified.duplicateKeys.isEmpty)

        let formatted = try JSONFormatting.formatResult(payload, sortKeys: true, indentWidth: 2)
        #expect(formatted.text.hasPrefix("[\n  {\n    \"a_name\":"))
        #expect(formatted.duplicateKeys.isEmpty)
    }

    @Test func fiftyThousandLineDiffCompletesAccurately() throws {
        var leftLines: [String] = []
        var rightLines: [String] = []
        leftLines.reserveCapacity(50_000)
        rightLines.reserveCapacity(50_000)
        for i in 0..<50_000 {
            let line = "row_\(i)_payload_abcdefghijklmnopqrstuvwxyz"
            leftLines.append(line)
            if i % 500 == 0 {
                rightLines.append("row_\(i)_MODIFIED_abcdefghijklmnopqrstuvwxyz")
            } else {
                rightLines.append(line)
            }
        }
        let left = leftLines.joined(separator: "\n")
        let right = rightLines.joined(separator: "\n")

        let rows = try LineDiffer.safeAlignedDiff(left: left, right: right)
        let changedCount = rows.filter { $0.kind != .unchanged }.count
        #expect(changedCount == 100)
        #expect(rows.count == 50_000)
    }

    @Test func catastrophicBacktrackingRegexSolvesInLinearTimeViaRustDFA() throws {
        let text = String(repeating: "a", count: 50_000) + "c"
        let clock = ContinuousClock()
        let start = clock.now
        let report = try RegexMatcher.analyze(pattern: "(a+)+b", in: text, flags: "g")
        let elapsed = start.duration(to: clock.now)

        #expect(report.matches.isEmpty)
        #expect(elapsed < .milliseconds(500))
    }

    @Test func fourKLikeImageFaviconBatchGeneratesAllSixSizes() throws {
        let side = 2_048
        let cs = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try #require(CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8,
            bytesPerRow: side * 4, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(srgbRed: 0.77, green: 0.33, blue: 0.17, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let cgImage = try #require(ctx.makeImage())
        let pngData = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(pngData, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))

        let sizes = [16, 32, 48, 64, 128, 256]
        let icons = try ImageProcessor.generateIcons(data: pngData as Data, sizes: sizes)
        #expect(icons.count == sizes.count)
        for (icon, expected) in zip(icons, sizes) {
            #expect(icon.pixelWidth == expected)
            #expect(icon.pixelHeight == expected)
            #expect(!icon.data.isEmpty)
        }
    }

    @Test func pureRustReadabilityExtracts45KBArticleWithoutWebKit() async throws {
        var paragraphs = ""
        for i in 0..<220 {
            paragraphs += "<p>Paragraph \(i): Pure Rust Readability extracts clean semantic article structure without spawning WKWebView or JavaScriptCore processes on macOS, slashing memory footprint and latency dramatically.</p>\n"
        }
        let html = """
        <!doctype html>
        <html lang="en">
        <head><title>XTools 100x Overhaul Article</title></head>
        <body>
            <header><nav><a href="/">Home</a><a href="/about">About</a></nav></header>
            <main><article>
                <h1>XTools Pure-Rust Readability</h1>
                \(paragraphs)
            </article></main>
            <footer><p>Copyright 2026 Example Corp</p></footer>
        </body>
        </html>
        """
        #expect(html.utf8.count > 40_000)

        let extractor = RustHTMLReadableArticleExtractor()
        let clock = ContinuousClock()
        let start = clock.now
        let article = try await extractor.extractArticle(from: html, baseURL: URL(string: "https://example.com/post")!)
        let elapsed = start.duration(to: clock.now)

        #expect(article.title.contains("XTools"))
        #expect(article.contentHTML.contains("Paragraph 0"))
        #expect(article.contentHTML.contains("Paragraph 219"))
        #expect(elapsed < .milliseconds(500))
    }

    @Test func ssrfPolicyStillBlocksPrivateAndLoopbackTargets() {
        for blocked in [
            "http://127.0.0.1/",
            "http://localhost:8080/",
            "http://169.254.169.254/latest/meta-data/",
            "http://10.0.0.1/admin",
            "http://192.168.1.1/",
            "http://[::1]/",
            "http://[::ffff:127.0.0.1]/"
        ] {
            let url = URL(string: blocked)!
            #expect(URLFetchHostPolicy.evaluate(host: url.host ?? "") == .deny, "Expected SSRF block for \(blocked)")
        }
    }

    @Test func pbkdf2SecurityIterationsRemainAt600kAndRoundTripWorks() throws {
        let cipher = try TextEncryptionService.encrypt("XTools 100x secret payload 中文", password: "strong-passphrase", algorithm: .aesGCM)
        #expect(cipher.hasPrefix("DT-AES-GCM-v1:"))
        let b64 = String(cipher.dropFirst("DT-AES-GCM-v1:".count))
        let payload = try #require(Data(base64Encoded: b64))
        // Metadata layout: [rounds:4 BE][salt:16][nonce:12]...
        let rounds = payload.withUnsafeBytes { raw -> UInt32 in
            UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
        }
        #expect(rounds == 600_000)
        let plain = try TextEncryptionService.decrypt(cipher, password: "strong-passphrase", algorithm: .aesGCM)
        #expect(plain == "XTools 100x secret payload 中文")
    }

    @Test func zeroFileDescriptorLeakAcrossCoreWorkloads() throws {
        func openFDCount() -> Int {
            (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1
        }
        let baseline = openFDCount()
        #expect(baseline > 0)

        for i in 0..<20 {
            _ = try JSONFormatting.format("{\"k\":\(i)}", sortKeys: true, indentWidth: 2)
            _ = try YAMLPrettifier.formatValidated("a: \(i)\nb: [1, 2]", options: .init())
            _ = EmojiCatalog.search(matching: "rocket", limit: 10)
            _ = try HashDigestPipeline.compute(text: "fd-leak-check-\(i)")
            _ = TextStatistics.analyze("Hello world 你好世界 \(i)")
        }

        let after = openFDCount()
        #expect(after <= baseline + 2, "FD drift detected: before=\(baseline), after=\(after)")
    }

    @Test @MainActor func rapidAll33ToolSwitchesLeakZeroControllersAfterTeardown() async throws {
        final class WeakBox {
            weak var controller: ToolPageController?
            init(_ controller: ToolPageController) { self.controller = controller }
        }

        var weakControllers: [WeakBox] = []
        let domain = "OverhaulLeakTest-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: domain)
        }

        do {
            let controller = MainWindowController(defaults: defaults, pasteboard: board)
            let window = try #require(controller.window)
            let root = try #require(window.contentView as? RootView)
            window.setContentSize(NSSize(width: 1100, height: 760))
            controller.showWindow(nil)

            let tools = ToolRegistry.default.categoryGroups().flatMap(\.tools)
            #expect(tools.count == 33)

            // Rapidly cycle through all 33 tools × 2 passes (66 switches)
            for _ in 0..<2 {
                for tool in tools {
                    try #require(controller.navigation.selectTool(tool.id))
                    let key = ToolPageKey.tool(tool.id)
                    let deadline = ContinuousClock.now + .seconds(2)
                    while root.detail.stage.controller(for: key) == nil, ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(1))
                    }
                    if let pageVC = root.detail.stage.controller(for: key) as? ToolPageController {
                        if !weakControllers.contains(where: { $0.controller === pageVC }) {
                            weakControllers.append(WeakBox(pageVC))
                        }
                    }
                }
            }

            // Phase 3 single-active-page stage strictly bounds retained children to 1 active + 0 parked = 1
            #expect(root.detail.stage.children.count <= 1)
            #expect(weakControllers.count >= 33)

            window.contentViewController = nil
            window.contentView = nil
            window.close()
        }

        // Allow RunLoop ticks for AppKit autorelease pool cleanup
        for _ in 0..<5 {
            try await Task.sleep(for: .milliseconds(25))
        }
        let surviving = weakControllers.compactMap(\.controller).count
        #expect(surviving == 0, "Expected 0 leaked ToolPageControllers after window teardown, found \(surviving)")
    }
}
