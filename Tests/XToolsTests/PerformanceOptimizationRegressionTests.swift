import AppKit
import CoreImage
import CryptoKit
import EmojiModel
import Foundation
import os
import Testing
@testable import XTools
@testable import XToolsCore

/// 验证 Phase 0 / Phase 1 性能优化的黄金等价性、不变量与边界契约。
struct PerformanceOptimizationRegressionTests {
    // MARK: - 1. LinearMyersDiff 黄金对拍（重建不变量 + 与朴素二维 LCS DP 最短编辑距离逐例相等）

    @Test func linearMyersDiffMatchesNaiveLCSLengthAndReconstructsRightAcrossRandomInputs() throws {
        var rng = DeterministicRNG(seed: 0x5EED_1001)
        for trial in 0..<200 {
            let alphabetSize = 2 + Int(rng.next() % 6)
            let leftLen = Int(rng.next() % 28)
            let rightLen = Int(rng.next() % 28)
            let left = (0..<leftLen).map { _ in Int32(rng.next() % UInt64(alphabetSize)) }
            let right = (0..<rightLen).map { _ in Int32(rng.next() % UInt64(alphabetSize)) }

            let ops = try LinearMyersDiff.diff(
                left: left,
                right: right,
                maxWorkUnits: nil,
                cancellation: .disabled
            )

            // 不变量 1：应用编辑脚本必须精确还原 right，且消耗全部 left。
            var rebuiltLeft: [Int32] = []
            var rebuiltRight: [Int32] = []
            var equalCount = 0
            for op in ops {
                switch op {
                case let .equal(lRange, rRange):
                    #expect(lRange.count == rRange.count, "Trial \(trial) equal range length mismatch")
                    #expect(Array(left[lRange]) == Array(right[rRange]), "Trial \(trial) equal content mismatch")
                    rebuiltLeft.append(contentsOf: left[lRange])
                    rebuiltRight.append(contentsOf: right[rRange])
                    equalCount += lRange.count
                case let .removed(range):
                    rebuiltLeft.append(contentsOf: left[range])
                case let .added(range):
                    rebuiltRight.append(contentsOf: right[range])
                }
            }
            #expect(rebuiltLeft == left, "Trial \(trial) failed to cover left")
            #expect(rebuiltRight == right, "Trial \(trial) failed to reconstruct right")

            // 不变量 2：公共元素数必须严格等于朴素二维 DP 算出的精确 LCS 长度（最优最短编辑脚本）。
            let naiveLCS = Self.naiveLCSLength(left, right)
            #expect(equalCount == naiveLCS, "Trial \(trial) non-optimal LCS: got \(equalCount), expected \(naiveLCS)")
        }
    }

    @Test func linearMyersDivideAndConquerPathAbove512PreservesOptimalLCS() throws {
        // 独立检查者 A 构造的精确反例：512 对互异前缀强制 D > 512 跳过前向快路径进入 solve/findMiddleSnake，
        // 尾段 [P, X, Y, B, A] vs [Q, X, Y, A, C] 精确 LCS 必须为 3（[X, Y, A]），绝不可劣化丢掉 A。
        let prefixLeft = (0..<512).map { Int32(10_000 + $0) }
        let prefixRight = (0..<512).map { Int32(20_000 + $0) }
        let tailLeft: [Int32] = [1, 2, 3, 4, 5]   // P, X, Y, B, A
        let tailRight: [Int32] = [6, 2, 3, 5, 7]  // Q, X, Y, A, C
        let left = prefixLeft + tailLeft
        let right = prefixRight + tailRight

        let ops = try LinearMyersDiff.diff(left: left, right: right, maxWorkUnits: nil, cancellation: .disabled)
        var equalValues: [Int32] = []
        var rebuiltLeft: [Int32] = []
        var rebuiltRight: [Int32] = []
        for op in ops {
            switch op {
            case let .equal(lRange, rRange):
                #expect(Array(left[lRange]) == Array(right[rRange]))
                equalValues.append(contentsOf: left[lRange])
                rebuiltLeft.append(contentsOf: left[lRange])
                rebuiltRight.append(contentsOf: right[rRange])
            case let .removed(range):
                rebuiltLeft.append(contentsOf: left[range])
            case let .added(range):
                rebuiltRight.append(contentsOf: right[range])
            }
        }
        #expect(rebuiltLeft == left)
        #expect(rebuiltRight == right)
        #expect(equalValues == [2, 3, 5])

        // 额外随机 15 组 D > 512 序列与朴素 DP 核验精确 LCS 长度与重建不变量。
        var rng = DeterministicRNG(seed: 0x5EED_5120)
        for trial in 0..<15 {
            let extraLeft = (0..<260).map { Int32(30_000 + $0) }
            let extraRight = (0..<260).map { Int32(40_000 + $0) }
            let bodyLeft = (0..<24).map { _ in Int32(rng.next() % 5) }
            let bodyRight = (0..<24).map { _ in Int32(rng.next() % 5) }
            let fullLeft = extraLeft + bodyLeft
            let fullRight = extraRight + bodyRight

            let ops = try LinearMyersDiff.diff(left: fullLeft, right: fullRight, maxWorkUnits: nil, cancellation: .disabled)
            var eqCount = 0
            var rL: [Int32] = []
            var rR: [Int32] = []
            for op in ops {
                switch op {
                case let .equal(lr, rr):
                    eqCount += lr.count
                    rL.append(contentsOf: fullLeft[lr])
                    rR.append(contentsOf: fullRight[rr])
                case let .removed(r): rL.append(contentsOf: fullLeft[r])
                case let .added(r): rR.append(contentsOf: fullRight[r])
                }
            }
            #expect(rL == fullLeft)
            #expect(rR == fullRight)
            #expect(eqCount == Self.naiveLCSLength(bodyLeft, bodyRight), "D>512 trial \(trial) non-optimal LCS")
        }
    }

    @Test func lineDifferHandlesTenThousandLinesWithTopAndBottomEditsUnderStandardBudget() throws {
        let base = (0..<10_000).map { "let record_\($0) = Payload(id: \($0), tag: \"stable\")" }
        var modified = base
        modified[3] = "let record_3 = Payload(id: 3, tag: \"updated_top\")"
        modified[9_996] = "let record_9996 = Payload(id: 9996, tag: \"updated_bottom\")"

        let rows = try LineDiffer.safeAlignedDiff(
            left: base.joined(separator: "\n"),
            right: modified.joined(separator: "\n")
        )
        #expect(rows.count == 10_000)
        let diffs = rows.filter(\.kind.isDifference)
        #expect(diffs.count == 2)
        #expect(diffs[0].left?.lineNumber == 4)
        #expect(diffs[1].left?.lineNumber == 9_997)
    }

    // MARK: - 2. DiffRowAlignment 位并行 LCS 与朴素二维 DP 逐例等价性

    @Test func rowAlignmentBitParallelSimilarityMatchesNaiveLCSAcross1To128ASCII() throws {
        var rng = DeterministicRNG(seed: 0x5EED_2002)
        let chars = Array("abcdefgh012345_")
        var lcsProbedCount = 0
        for trial in 0..<250 {
            let lenA = 1 + Int(rng.next() % 110)
            let lenB = 1 + Int(rng.next() % 110)
            guard lenA * lenB <= DiffAlignedRow.maximumLineSimilarityLCSCells else { continue }

            // 构造共享前半段 token 使 cheapSimilarity 稳定落入 [0.45, 0.72) 从而必走单字与双字位并行 LCS。
            let sharedPrefix = trial.isMultiple(of: 2) ? "tok_a tok_b tok_c " : ""
            let sA = sharedPrefix + String((0..<lenA).map { _ in chars[Int(rng.next() % UInt64(chars.count))] })
            let sB = sharedPrefix + String((0..<lenB).map { _ in chars[Int(rng.next() % UInt64(chars.count))] })

            let profileA = DiffAlignedRow.linePairingProfile(for: sA)
            let profileB = DiffAlignedRow.linePairingProfile(for: sB)
            let fastSim = try DiffAlignedRow.linePairSimilarity(left: profileA, right: profileB, cancellation: .disabled)

            let lChars = Array(profileA.normalized)
            let rChars = Array(profileB.normalized)
            let anchored = try DiffAlignedRow.anchoredLineSimilarity(left: lChars, right: rChars, cancellation: .disabled)
            let tokenSim = DiffAlignedRow.tokenDiceSimilarity(left: profileA.tokens, right: profileB.tokens)
            let cheap = max(anchored, tokenSim)
            let expected: Double
            if profileA.normalized == profileB.normalized {
                expected = 1.0
            } else if cheap >= DiffAlignedRow.highConfidenceLinePairSimilarity
                || cheap < DiffAlignedRow.minimumSimilarityForLCSProbe
                || lChars.count * rChars.count > DiffAlignedRow.maximumLineSimilarityLCSCells {
                expected = cheap
            } else {
                lcsProbedCount += 1
                let lcsLen = Self.naiveLCSLength(lChars, rChars)
                let lcsSim = (2.0 * Double(lcsLen)) / Double(lChars.count + rChars.count)
                expected = max(cheap, lcsSim * 0.65 + tokenSim * 0.35)
            }
            #expect(abs(fastSim - expected) < 1e-12, "Trial \(trial) similarity mismatch: \(fastSim) vs \(expected)")
        }
        #expect(lcsProbedCount > 20, "Expected at least 20 trials to exercise the bit-parallel LCS probe")
    }

    // MARK: - 3. Base64 单遍零放大解码边界（Unicode 空白 / URL-safe / 截断上限 / Data URL）

    @Test func base64SinglePassDecoderCoversWhitespaceURLSafePaddingAndBounds() throws {
        let samples: [Data] = [
            Data(),
            Data([0x00]),
            Data([0xFF, 0xFE]),
            Data("Hello, XTools 100x!".utf8),
            Data((0..<1027).map { UInt8($0 & 0xFF) })
        ]
        for raw in samples {
            let std = raw.base64EncodedString()
            // 混入 ASCII 空白、不间断空格 U+00A0 与中文全角空格 U+3000
            let withUnicodeWS = " \t\n\u{00A0}" + std.prefix(4) + "\u{3000}\r\n" + std.dropFirst(4) + " \u{00A0}"
            #expect(try Base64Conversion.decodeData(withUnicodeWS) == raw)

            let urlSafeUnpadded = Base64Conversion.encodeBase64URL(raw)
            #expect(try Base64Conversion.decodeData(urlSafeUnpadded) == raw)
            #expect(try Base64Conversion.decodeBase64URLData(urlSafeUnpadded) == raw)

            let dataURL = "  DATA:image/png;charset=utf-8;base64,\n\(std)\n"
            let payload = try Base64Conversion.decodeFilePayload(dataURL, maxDecodedBytes: raw.count)
            #expect(payload.data == raw)
            #expect(payload.mimeType == "image/png;charset=utf-8")
        }

        // 超出上限在写出前即中止
        let encoded12 = Data(repeating: 0x41, count: 12).base64EncodedString()
        #expect(throws: Base64Conversion.BoundedDecodeError.decodedTooLarge) {
            _ = try Base64Conversion.decodeFilePayload(encoded12, maxDecodedBytes: 11)
        }
        // 非法非 ASCII 字符必须报错
        #expect(throws: Base64Conversion.ConversionError.invalidBase64) {
            _ = try Base64Conversion.decodeData("SGVs中文bG8=")
        }
        // padding 后出现有效字符必须报错
        #expect(throws: Base64Conversion.ConversionError.invalidBase64) {
            _ = try Base64Conversion.decodeData("SGVs=bG8=")
        }
    }

    // MARK: - 4. HashDigestPipeline 大输入并发与小输入串行及多尺寸块对齐

    @Test func hashPipelineParallelPathMatchesSequentialAlgorithmsAndEdgeBlockSizes() throws {
        // 覆盖 64B 块填充边界（55/56/63/64/65）及并发阈值之上（70,000B）
        for size in [0, 1, 55, 56, 63, 64, 65, 128, 70_000] {
            let input = (0..<size).map { UInt8(($0 &* 31 &+ 7) & 0xFF) }
            let items = try HashDigestPipeline.compute(input)
            let concurrentItems = try HashDigestPipeline.computeConcurrently(input)
            #expect(items.map(\.algorithm) == HashDigestAlgorithm.allCases)
            #expect(concurrentItems == items)
            let byAlgo = Dictionary(uniqueKeysWithValues: items.map { ($0.algorithm, $0.bytes) })
            #expect(byAlgo[.sha256] == Array(CryptoKit.SHA256.hash(data: input)))
            #expect(byAlgo[.sha512] == Array(CryptoKit.SHA512.hash(data: input)))
            #expect(byAlgo[.sha3_512] == SHA3_512.hash(input))
            #expect(byAlgo[.ripemd160] == RIPEMD160.hash(input))
        }

        // 大输入同步路径仍严格遵守逐算法边界取消；并发路径立即响应取消。
        let largeInput = [UInt8](repeating: 0x2A, count: 70_000)
        var checks = 0
        #expect(throws: CancellationError.self) {
            _ = try HashDigestPipeline.compute(largeInput) {
                checks += 1
                return checks >= 3
            }
        }
        #expect(checks == 3)
        #expect(throws: CancellationError.self) {
            _ = try HashDigestPipeline.computeConcurrently(largeInput) { true }
        }

        // RabbitCipher 非 16B 对齐尾块往返一致性
        let cipher = try RabbitCipher(key: Array(0..<16), iv: Array(100..<108))
        for size in [0, 1, 15, 16, 17, 31, 32, 33, 4099] {
            let plain = (0..<size).map { UInt8(($0 &* 17) & 0xFF) }
            let encrypted = cipher.encrypt(plain)
            #expect(cipher.decrypt(encrypted) == plain)
        }
    }

    // MARK: - 5. JSON sortArrays 深层嵌套数组排序等价性

    @Test func jsonNestedSortArraysProducesIdenticalCanonicalOrderBetweenPrettyAndCompact() throws {
        let input = #"[[[3,1],[2,0]],[[4,2],[1,1]],{"b":[9,1],"a":[3,2]}]"#
        let pretty = try JSONFormatting.format(input, sortKeys: true, sortArrays: true, indentWidth: 2)
        let compactFromPretty = try JSONFormatting.minify(pretty)
        let compactDirect = try JSONFormatting.minifyResult(input, sortKeys: true, sortArrays: true).text
        #expect(compactFromPretty == compactDirect)
    }

    // MARK: - 6. String.hasNonWhitespaceContent 与 ViewportRangeIndex 精确查询

    @Test func hasNonWhitespaceContentMatchesFoundationTrimming() {
        let samples = ["", " ", "\t\r\n", "\u{00A0}\u{3000}", "  a", "a  ", "\u{3000}中", "   \n  !"]
        for sample in samples {
            let expected = !sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            #expect(sample.hasNonWhitespaceContent == expected, "Mismatch for \(sample.debugDescription)")
        }
    }

    @Test func viewportRangeIndexMatchesLinearIntersectionWithNestedAndSpanningRanges() {
        var ranges: [IndexTextAreaStyledRange] = []
        // 含一个跨越全文档的超长匹配 + 1,000 个分散匹配 + 嵌套捕获组
        ranges.append(.init(range: NSRange(location: 0, length: 20_000), style: .match))
        for i in 0..<1_000 {
            let loc = i * 20 + 2
            ranges.append(.init(range: NSRange(location: loc, length: 12), style: .match))
            ranges.append(.init(range: NSRange(location: loc + 2, length: 4), style: .capture(0)))
            ranges.append(.init(range: NSRange(location: loc + 3, length: 2), style: .capture(1)))
        }

        let index = ViewportRangeIndex(styledRanges: ranges)
        let windows = [
            NSRange(location: 0, length: 50),
            NSRange(location: 4_000, length: 500),
            NSRange(location: 19_900, length: 300)
        ]
        for win in windows {
            let indexed = index.intersectingOriginalIndices(in: win)
            let brute = ranges.indices.filter { NSIntersectionRange(ranges[$0].range, win).length > 0 }
            #expect(indexed == brute)
        }
    }

    // MARK: - 7. HTML 多行行首转义、SQL 组合字符与正则视口零残影（双检查者反例固化）

    @Test func htmlLineStartMarkerEscapingHandlesMultilineListsThematicBreaksAndCRLF() {
        // 列表标记紧跟换行必须仍触发 (?=\s) 转义
        let ordered = HTMLToMarkdownConverter.convert("<div><span>1.</span><p>hello</p></div>")
        #expect(ordered.contains("1\\."))
        let unordered = HTMLToMarkdownConverter.convert("<div><span>-</span><p>hello</p></div>")
        #expect(unordered.contains("\\-"))
        // 跨内联节点拼出多行文本 "---\n\nsecond line\n\n"：首行虽为 "---" 但整串含后续正文，
        // 不能误触发整串分割线正则。
        let multilineRule = HTMLToMarkdownConverter.convert("<div><span>--</span><span>-</span><p>second line</p></div>")
        #expect(!multilineRule.hasPrefix("\\---"))
        #expect(multilineRule.hasPrefix("---"))
        // 全角数字有序列表仍走正则转义路径
        let fullwidth = HTMLToMarkdownConverter.convert("<p>１. hello</p>")
        #expect(fullwidth.contains("\\."))
        // 检查者 A 精确反例：CRLF 水平分割线绝不可凭空多出一个 \n，尾随 Unicode 空白仍须正常转义
        let renderer = HTMLToMarkdownDOMRenderer(options: .manual, shouldCancel: { false })
        #expect(renderer.escapeLineStartMarkers(in: "---\r\n") == "\\---\r\n")
        #expect(renderer.escapeLineStartMarkers(in: "***\r\n") == "\\***\r\n")
        #expect(renderer.escapeLineStartMarkers(in: "---\n\u{3000}") == "\\---\n\u{3000}")
        #expect(renderer.escapeLineStartMarkers(in: "---\n\u{00A0}") == "\\---\n\u{00A0}")
        #expect(renderer.escapeLineStartMarkers(in: "---\n中文正文") == "---\n中文正文")
    }

    @Test func sqlLexerPreservesCombiningMarkAndKeycapEmojiSymbols() throws {
        let combining = try SQLFormatting.format("SELECT 1 =\u{0338} 2;")
        #expect(combining.contains("=\u{0338}"))
        let keycap = try SQLFormatting.format("SELECT #️⃣;")
        #expect(keycap.contains("#️⃣"))
    }

    @MainActor
    @Test func regexViewportHighlightClipsSpanningRangesAndClearsCleanlyAfterEdits() throws {
        let editor = ToolTextEditor(placeholder: "", semantic: .regexResultWorkspace) { _ in }
        editor.frame = NSRect(x: 0, y: 0, width: 320, height: 120)
        editor.layoutSubtreeIfNeeded()

        let doc = (0..<400).map { String(format: "line_%04d token_value", $0) }.joined(separator: "\n")
        editor.display(doc)
        let tv = editor.textView
        let lm = try #require(tv.layoutManager)
        let nsDoc = doc as NSString

        // 包含 1 条跨越整份文档的超长匹配 + 300 条常规匹配，强制触发视口裁剪模式（> 256）
        var styled: [IndexTextAreaStyledRange] = [
            .init(range: NSRange(location: 0, length: nsDoc.length), style: .match)
        ]
        for i in 0..<300 {
            styled.append(.init(range: NSRange(location: i * 22, length: 9), style: .capture(i % 3)))
        }
        let highlights = IndexTextAreaTemporaryHighlights(sourceText: doc, styledRanges: styled)
        editor.refreshTemporaryHighlights(highlights)

        // 模拟用户在文档开头插入文字并触发 textDidChange：必须全文档零残影！
        tv.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 0), with: "INSERTED_PREFIX_TEXT\n")
        editor.textDidChange(Notification(name: NSText.didChangeNotification, object: tv))

        let newLen = tv.textStorage?.length ?? 0
        var leftoverFound = false
        var pos = 0
        while pos < newLen {
            var eff = NSRange(location: 0, length: 0)
            if lm.temporaryAttribute(.backgroundColor, atCharacterIndex: pos, effectiveRange: &eff) != nil {
                leftoverFound = true
                break
            }
            pos = max(pos + 1, NSMaxRange(eff))
        }
        #expect(!leftoverFound, "Temporary highlight leaked after editing/clearing")
    }

    @Test func generateIconsEnforcesMaxPixelBudget() throws {
        // 构造一个 10,000 × 6,000 = 60MP (> 50MP 上限) 但压缩后体积很小的纯色 PNG
        let width = 10_000
        let height = 6_000
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width,
            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue
        ), let cg = ctx.makeImage() else {
            Issue.record("Failed to build 60MP test image")
            return
        }
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cg, nil)
        #expect(CGImageDestinationFinalize(dest))

        #expect(throws: ImageProcessorError.self) {
            _ = try ImageProcessor.generateIcons(data: data as Data, sizes: [32, 64])
        }
    }

    // MARK: - 14. Batch 2：Emoji 扁平二进制零拷贝目录等价性与篡改拒绝

    @Test func emojiBinaryCatalogMatchesPlistAndRejectsCorruptPayloads() throws {
        let plistData = try #require(EmojiCatalog.bundledPrecompiledCatalogData())
        let plistGroups = try #require(EmojiCatalog.decodePrecompiledCatalog(plistData))
        let binData = try #require(EmojiCatalog.bundledBinaryCatalogData())
        let mapped = try #require(EmojiBinaryCatalog.MappedCatalog(data: binData))

        #expect(mapped.groups == plistGroups)
        #expect(mapped.allEntries == plistGroups.flatMap(\.entries))
        #expect(mapped.totalProducible == EmojiCatalog.totalProducible)
        #expect(mapped.specialSymbolCount == EmojiCatalog.specialSymbolCount)
        #expect(EmojiCatalog.mappedBinaryCatalog != nil)

        // 篡改 magic、version、checksum 与截断均必须严格返回 nil
        #expect(EmojiBinaryCatalog.MappedCatalog(data: Data()) == nil)
        #expect(EmojiBinaryCatalog.MappedCatalog(data: Data(binData.prefix(40))) == nil)

        var badMagic = binData
        badMagic[0] ^= 0xFF
        #expect(EmojiBinaryCatalog.MappedCatalog(data: badMagic) == nil)

        var badVersion = binData
        badVersion[4] = 99
        #expect(EmojiBinaryCatalog.MappedCatalog(data: badVersion) == nil)

        // Header 中的 totalProducible/specialSymbolCount 被篡改也必须被 checksum 拒绝
        var badHeaderCount = binData
        badHeaderCount[8] ^= 0x01
        #expect(EmojiBinaryCatalog.MappedCatalog(data: badHeaderCount) == nil)

        var badPayloadByte = binData
        badPayloadByte[binData.count - 1] ^= 0x01
        #expect(EmojiBinaryCatalog.MappedCatalog(data: badPayloadByte) == nil)

        // MappedCatalog.search 边界守卫：空查询、limit == 0、limit < 0 均安全返回空结果
        #expect(mapped.search(normalizedQuery: "", limit: 10).entries.isEmpty)
        #expect(mapped.search(normalizedQuery: "e", limit: 0) == EmojiSearchResult(entries: [], isTruncated: false))
        #expect(mapped.search(normalizedQuery: "e", limit: -5) == EmojiSearchResult(entries: [], isTruncated: false))
    }

    // MARK: - 15. Batch 2：16-bit RGBA/ARGB 零拷贝透明度精确边界（对齐 CIContext .A8）

    @Test func sixteenBitDirectAlphaScanMatchesCIContextThresholdAcrossLayouts() throws {
        let cs = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ciContext = CIContext(options: [.cacheIntermediates: false])
        let configs: [(alpha: CGImageAlphaInfo, order: CGBitmapInfo, littleEndian: Bool, alphaSlot: Int, threshold: UInt16)] = [
            (.premultipliedLast, .byteOrder16Little, true, 3, 65_407),
            (.last, .byteOrder16Little, true, 3, 65_407),
            (.premultipliedFirst, .byteOrder16Little, true, 0, 65_407),
            (.first, .byteOrder16Little, true, 0, 65_407),
            // 大端回退至 CIContext .A8，精确对齐 Core Image 的 fp16 转换阈值 65_392
            (.premultipliedLast, .byteOrder16Big, false, 3, 65_392),
            (.first, .byteOrder16Big, false, 0, 65_392)
        ]

        func make16BitImage(alphaValue: UInt16, config: (alpha: CGImageAlphaInfo, order: CGBitmapInfo, littleEndian: Bool, alphaSlot: Int, threshold: UInt16)) throws -> CGImage {
            let width = 8, height = 8
            var raw = [UInt8](repeating: 0, count: width * height * 8)
            for pixel in 0..<(width * height) {
                let sample: UInt16 = (pixel == width * height - 1) ? alphaValue : 0xFFFF
                let encoded = config.littleEndian ? sample.littleEndian : sample.bigEndian
                let base = pixel * 8 + config.alphaSlot * 2
                withUnsafeBytes(of: encoded) { b in
                    raw[base] = b[0]
                    raw[base + 1] = b[1]
                }
            }
            let provider = try #require(CGDataProvider(data: Data(raw) as CFData))
            return try #require(CGImage(
                width: width,
                height: height,
                bitsPerComponent: 16,
                bitsPerPixel: 64,
                bytesPerRow: width * 8,
                space: cs,
                bitmapInfo: CGBitmapInfo(rawValue: config.alpha.rawValue | config.order.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            ))
        }

        func ciReferenceState(_ image: CGImage) -> ImageTransparencyState {
            var alpha = [UInt8](repeating: 0, count: image.width * image.height)
            alpha.withUnsafeMutableBytes { buf in
                ciContext.render(
                    CIImage(cgImage: image),
                    toBitmap: buf.baseAddress!,
                    rowBytes: image.width,
                    bounds: CGRect(x: 0, y: 0, width: image.width, height: image.height),
                    format: .A8,
                    colorSpace: nil
                )
            }
            return alpha.allSatisfy({ $0 == 255 }) ? .opaque : .transparent
        }

        for config in configs {
            let opaqueImg = try make16BitImage(alphaValue: config.threshold, config: config)
            let transparentImg = try make16BitImage(alphaValue: config.threshold - 1, config: config)
            #expect(try ImageProcessor.transparencyState(for: opaqueImg) == ciReferenceState(opaqueImg))
            #expect(try ImageProcessor.transparencyState(for: transparentImg) == ciReferenceState(transparentImg))
            #expect(try ImageProcessor.transparencyState(for: opaqueImg) == .opaque)
            #expect(try ImageProcessor.transparencyState(for: transparentImg) == .transparent)
        }
    }

    // MARK: - 16. Batch 2：APFS fclonefileat 零拷贝保存（冲突重命名与独立副本语义）

    @Test func defaultImageFileWriterClonesFromDescriptorWithCollisionHandling() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xtools-clone-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sourceURL = dir.appendingPathComponent("spool.bin")
        let payload = Data((0..<4096).map { UInt8($0 & 0xFF) })
        try payload.write(to: sourceURL)

        let handle = try FileHandle(forReadingFrom: sourceURL)
        defer { try? handle.close() }

        let writer = ImageWorkflowFileWriter()
        let firstDest = dir.appendingPathComponent("out.png")
        #expect(try writer.cloneFromFileDescriptor(handle.fileDescriptor, to: firstDest, replacingExisting: false))
        #expect(try Data(contentsOf: firstDest) == payload)

        // replacingExisting == false 遇到已有目标必须报 EEXIST，保障批量保存自动重命名 " 2"
        #expect(throws: NSError.self) {
            _ = try writer.cloneFromFileDescriptor(handle.fileDescriptor, to: firstDest, replacingExisting: false)
        }

        // replacingExisting == true 必须原子覆盖已有目标
        let updatedPayload = Data("updated-payload".utf8)
        let secondSource = dir.appendingPathComponent("spool2.bin")
        try updatedPayload.write(to: secondSource)
        let secondHandle = try FileHandle(forReadingFrom: secondSource)
        defer { try? secondHandle.close() }
        #expect(try writer.cloneFromFileDescriptor(secondHandle.fileDescriptor, to: firstDest, replacingExisting: true))
        #expect(try Data(contentsOf: firstDest) == updatedPayload)
    }

    // MARK: - 17. Batch 2：ToolSearchRecord 静态拼音表与 ICU .toLatin 零漂移校验

    @Test func precomputedPinyinTableMatchesICUTransliterationExactly() throws {
        let posix = Locale(identifier: "en_US_POSIX")
        for (source, cached) in ToolSearchRecord.precomputedPinyinTable {
            let latin = try #require(
                source.applyingTransform(.toLatin, reverse: false)?
                    .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: posix)
            )
            let syllables = latin.split { $0.isWhitespace }
            let expectedFull = syllables.map(String.init).joined()
            let expectedInitials = syllables.compactMap { $0.first { $0.isLetter } }.map(String.init).joined()
            #expect(cached.full == expectedFull, "full mismatch for \(source)")
            #expect(cached.initials == expectedInitials, "initials mismatch for \(source)")
        }

        // 验证默认注册表全部中文工具标题均命中静态表
        for group in ToolRegistry.default.categoryGroups() {
            for tool in group.tools where tool.title.unicodeScalars.contains(where: { $0.properties.isIdeographic }) {
                #expect(ToolSearchRecord.precomputedPinyinTable[tool.title] != nil, "missing title \(tool.title)")
            }
        }
    }

    // MARK: - 18. Batch 2：FastXMLFormatter 与 Foundation XMLDocument 等价边界

    @Test func fastXMLFormatterPreservesQuotesNamespacesMixedContentAndEntities() throws {
        let samples: [(input: String, pretty: String, minified: String)] = [
            (
                #"<ns:root ns:b='2' xmlns:ns="urn:demo" a="x>y"><ns:item empty=""/><ns:pair></ns:pair></ns:root>"#,
                """
                <ns:root xmlns:ns="urn:demo" ns:b='2' a="x&gt;y">
                  <ns:item empty=""/>
                  <ns:pair></ns:pair>
                </ns:root>
                """,
                #"<ns:root xmlns:ns="urn:demo" ns:b='2' a="x&gt;y"><ns:item empty=""/><ns:pair></ns:pair></ns:root>"#
            ),
            (
                #"<?xml version="1.0" encoding="utf-8"?><!-- top --><doc><p>Hello <b>world</b>!</p><raw><![CDATA[1 < 2 & 3]]></raw></doc><!-- tail -->"#,
                """
                <?xml version="1.0" encoding="utf-8"?>
                <!-- top -->
                <doc>
                  <p>Hello <b>world</b>!</p>
                  <raw><![CDATA[1 < 2 & 3]]></raw>
                </doc>
                <!-- tail -->
                """,
                """
                <?xml version="1.0" encoding="utf-8"?>
                <!-- top -->
                <doc><p>Hello <b>world</b>!</p><raw><![CDATA[1 < 2 & 3]]></raw></doc>
                <!-- tail -->
                """
            ),
            // 含非空白 CDATA 的混合内容必须保持紧凑，不得在元素与 CDATA 间注入换行缩进
            (
                #"<p><b>Hello</b><![CDATA[ world]]></p>"#,
                #"<p><b>Hello</b><![CDATA[ world]]></p>"#,
                #"<p><b>Hello</b><![CDATA[ world]]></p>"#
            ),
            // 纯空白 CDATA 与元素混排应按空白文本节点过滤，对齐 Foundation XMLDocument
            (
                #"<root><a/><![CDATA[   ]]></root>"#,
                "<root>\n  <a/>\n</root>",
                #"<root><a/></root>"#
            ),
            // 仅含空白字符引用的文本节点必须与 Foundation 保持一致（过滤空白而非锁死紧凑）
            (
                #"<root><a/>&#10;<b/></root>"#,
                "<root>\n  <a/>\n  <b/>\n</root>",
                #"<root><a/><b/></root>"#
            ),
            // 单引号 xmlns 声明与文本中的裸 '>' 在 LF 与 CRLF 路径下均须逐字节一致
            (
                #"<ns:root xmlns:ns='urn:test'>a > b</ns:root>"#,
                #"<ns:root xmlns:ns="urn:test">a &gt; b</ns:root>"#,
                #"<ns:root xmlns:ns="urn:test">a &gt; b</ns:root>"#
            )
        ]

        for sample in samples {
            #expect(try XMLFormatting.format(sample.input, indentWidth: 2) == sample.pretty)
            #expect(try XMLFormatting.minify(sample.input) == sample.minified)
            // LF 与 CRLF 输入（后者走 Foundation fallback）必须产出逐字节一致结果
            let crlfInput = sample.input + "\r\n"
            #expect(try XMLFormatting.format(crlfInput, indentWidth: 2) == sample.pretty)
            #expect(try XMLFormatting.minify(crlfInput) == sample.minified)
        }
    }

    // MARK: - 19. Batch 2：OrderedJSONParser UTF-8 扫描、代理对、大量转义线性性能与错误位置精度

    @Test func orderedJSONParserUTF8HandlesSurrogatesUnicodeAndDiagnostics() throws {
        let input = #"{"emoji":"😀","surrogate":"\uD83D\uDE80","esc":"a\nb\tc\"\\\/","num":-12.34e+5,"dup":1,"dup":2}"#
        let result = try JSONFormatting.formatResult(input, sortKeys: false, indentWidth: 2)
        #expect(result.duplicateKeys == ["dup"])
        #expect(result.text.contains("\"surrogate\": \"🚀\""))
        #expect(result.text.contains("\"emoji\": \"😀\""))
        #expect(result.text.contains("-12.34e+5"))

        // 大量连续转义必须保持 O(N) 线性时间（验证 assembled.take() 消除 O(k^2) CoW 拷贝）
        let manyEscapes = "\"" + String(repeating: "\\n", count: 40_000) + "\""
        let escapedOut = try JSONFormatting.minify(manyEscapes)
        #expect(escapedOut == manyEscapes)

        // 多字节 UTF-8 与全角数字错误定位须精确对齐原标量列号
        let nonASCIIError = #expect(throws: JSONFormatting.FormattingError.self) {
            _ = try JSONFormatting.format("{\"中文\": ١٢٣}", sortKeys: false, indentWidth: 2)
        }
        #expect(nonASCIIError?.diagnostic.message.contains("半角 0 到 9") == true)
        #expect(nonASCIIError?.diagnostic.line == 1)
        #expect(nonASCIIError?.diagnostic.column == 8)
    }

    // MARK: - 20. Batch 2：HTMLReadableArticleCleaner 单遍 DFS 精确清理与链接解析

    @Test func htmlReadableArticleCleanerSinglePassMatchesAllRules() throws {
        let html = """
        <div id="readability-page-1" class="page">
          <h1>Article Title</h1>
          <nav>skip nav</nav>
          <div class="my-sidebar">skip sidebar</div>
          <div id="toc">skip toc</div>
          <div id="TOC">keep uppercase TOC</div>
          <div class="foo\u{00A0}toc">keep nbsp non-separator toc</div>
          <div class="foo\r\ntoc">skip crlf toc</div>
          <div hidden>skip hidden</div>
          <div aria-hidden="true">skip aria</div>
          <div aria-hidden="\r\ntrue\r\n">skip crlf aria</div>
          <p>Keep <a class="header-anchor" href="#h">¶</a><a href="/docs/a">Link</a> and <img src="../img/b.png"/> and <code>x</code></p>
          <pre>code block</pre>
        </div>
        """
        let baseURL = try #require(URL(string: "https://example.com/blog/post"))
        let article = HTMLReadableArticle(
            title: "Article Title", contentHTML: html,
            excerpt: nil, byline: nil, siteName: nil, language: nil
        )

        let fidelity = try HTMLReadableArticleCleaner.clean(article, baseURL: baseURL, policy: .sourceFidelity)
        #expect(!fidelity.contentHTML.contains("skip nav"))
        #expect(!fidelity.contentHTML.contains("skip sidebar"))
        #expect(!fidelity.contentHTML.contains("skip toc"))
        #expect(fidelity.contentHTML.contains("keep uppercase TOC"))
        #expect(fidelity.contentHTML.contains("keep nbsp non-separator toc"))
        #expect(!fidelity.contentHTML.contains("skip crlf toc"))
        #expect(!fidelity.contentHTML.contains("skip hidden"))
        #expect(!fidelity.contentHTML.contains("skip aria"))
        #expect(!fidelity.contentHTML.contains("skip crlf aria"))
        #expect(!fidelity.contentHTML.contains("header-anchor"))
        #expect(fidelity.contentHTML.contains("https://example.com/docs/a"))
        #expect(fidelity.contentHTML.contains("https://example.com/img/b.png"))
        #expect(fidelity.contentHTML.contains("<pre>"))
        #expect(fidelity.contentHTML.contains("<h2>Article Title</h2>"))

        let parity = try HTMLReadableArticleCleaner.clean(article, baseURL: baseURL, policy: .readableArticleParity)
        #expect(!parity.contentHTML.contains("<pre>"))
        #expect(!parity.contentHTML.contains("<code>"))
        #expect(parity.contentHTML.contains("and x"))
    }

    // MARK: - 21. Batch 2：SHA3_512.hashInSwift NIST FIPS 202 黄金向量与 CryptoKit 逐字节等价

    @Test func sha3UnrolledSwiftMatchesNISTVectorsAndCryptoKit() {
        func hex(_ bytes: [UInt8]) -> String {
            bytes.map { String(format: "%02x", $0) }.joined()
        }

        // NIST FIPS 202 固定黄金向量（不依赖 macOS 26+ CryptoKit，全平台生效）
        #expect(
            hex(SHA3_512.hashInSwift([]))
                == "a69f73cca23a9ac5c8b567dc185a756e97c982164fe25859e0d1dcc1475c80a615b2123af1f5f94c11e3e9402c3ac558f500199d95b6d3e301758586281dcd26"
        )
        #expect(
            hex(SHA3_512.hashInSwift(Array("abc".utf8)))
                == "b751850b1a57168a5693cd924b6b096e08f621827444f70d884f5d0240d2712e10e116e9192af3c91a7ec57647e3934057340b4cf408d5a56592f8274eec53f0"
        )

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let sizes = [0, 1, 7, 71, 72, 73, 143, 144, 145, 1_024, 10_000]
            for size in sizes {
                let input = (0..<size).map { UInt8(($0 &* 37 &+ 13) & 0xFF) }
                let expected = Array(CryptoKit.SHA3_512.hash(data: input))
                let actual = SHA3_512.hashInSwift(input)
                #expect(actual == expected, "SHA3-512 mismatch for length \(size)")
            }
        }
        #endif
    }

    // MARK: - 22. Batch 2：ToolPageStageController Reduce Motion 保留 LRU 停靠页并隔离焦点与无障碍

    @Test @MainActor func toolPageStageRetainsParkedControllersWhenReduceMotionIsEnabled() {
        let stage = ToolPageStageController(repository: nil)
        stage.view.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        var created: [ToolPageKey: Int] = [:]
        var generations: [(ToolPageKey, Int)] = []
        func make(_ key: ToolPageKey) -> NSViewController {
            created[key, default: 0] += 1
            let vc = NSViewController()
            let v = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
            v.setAccessibilityElement(true)
            v.setAccessibilityLabel("\(key.payload)")
            vc.view = v
            return vc
        }

        let a = ToolPageKey.tool("a")
        let b = ToolPageKey.tool("b")
        stage.show(a, reduceMotion: true, make: make, configure: { _, gen in generations.append((a, gen)) })
        let controllerA = stage.controller(for: a)
        #expect(controllerA?.view.superview?.isHidden == false)
        #expect(controllerA?.view.superview?.alphaValue == 1)

        stage.show(b, reduceMotion: true, make: make, configure: { vc, gen in
            generations.append((vc === controllerA ? a : b, gen))
        })
        let controllerB = stage.controller(for: b)
        // 退场页保留在 LRU 槽位中，但同步隐藏、透明并屏蔽无障碍与命中测试
        #expect(controllerA?.view.superview?.isHidden == true)
        #expect(controllerA?.view.superview?.alphaValue == 0)
        #expect(controllerA?.view.superview?.isAccessibilityHidden() == true)
        #expect(controllerB?.view.superview?.isHidden == false)
        #expect(controllerB?.view.superview?.alphaValue == 1)
        #expect(stage.view.accessibilityChildren()?.count == 1)

        stage.show(a, reduceMotion: true, make: make, configure: { vc, gen in
            generations.append((vc === controllerA ? a : b, gen))
        })
        #expect(stage.controller(for: a) === controllerA)
        #expect(controllerA?.view.superview?.isHidden == false)
        #expect(controllerA?.view.superview?.alphaValue == 1)
        #expect(controllerB?.view.superview?.isHidden == true)
        #expect(created[a] == 1)
        #expect(created[b] == 1)
        stage.dismantle()
    }

    // MARK: - 23. Batch 2：EmojiCollectionView 停靠再恢复时已挂载按钮全部恢复可点击与 tooltip

    @Test @MainActor func emojiCollectionParkingAndResumeRestoresAllMountedButtons() throws {
        var copied: [String] = []
        let coordinator = IndexEmojiCollectionView.Coordinator(onCopy: { copied.append($0) })
        let scrollView = coordinator.makeScrollView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = scrollView
        scrollView.frame = window.contentLayoutRect
        defer { window.close() }

        let entries = Array(EmojiCatalog.allEntries.prefix(240))
        let snapshot = IndexEmojiCollectionSnapshot.flat(entries: entries, tone: nil)
        coordinator.update(scrollView: scrollView, snapshot: snapshot, scrollResetIdentity: "all", reduceMotion: false, isLive: true)
        scrollView.layoutSubtreeIfNeeded()

        let collectionView = try #require(scrollView.documentView as? NSCollectionView)
        // 停靠并切回活跃，不触发全量重建但必须恢复所有已挂载项（包括屏幕外预渲染项）
        coordinator.setInteraction(in: scrollView, isLive: false, reduceMotion: false)
        coordinator.setInteraction(in: scrollView, isLive: true, reduceMotion: false)

        // 向下滚动半屏使原本位于 preparedContentRect 的按钮滑入视口
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 200))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        scrollView.layoutSubtreeIfNeeded()

        let visibleButtons = collectionView.visibleItems().compactMap { $0.view.subviews.first as? NSButton }
        #expect(!visibleButtons.isEmpty)
        for button in visibleButtons {
            #expect(!button.refusesFirstResponder)
            #expect(button.toolTip?.isEmpty == false)
        }
        let sampleButton = try #require(visibleButtons.first)
        #expect(sampleButton.accessibilityPerformPress())
        #expect(copied == [sampleButton.title])
    }

    // MARK: - 24. Batch 2：StructuredSyntaxHighlighter ASCII 快速路径与字符路径等价

    @Test func structuredSyntaxHighlighterASCIIMatchesGeneralPath() {
        let yamlLines = [
            "  - key: 'value' # trailing comment",
            "  - 8080:80",
            "flags: [true, false, null, -3.14, +42, 1.2.3, .5, 5.]",
            "\"quoted:key\": \"unclosed"
        ]
        for line in yamlLines {
            // 在末尾附加非 ASCII 注释强制走通用路径，前缀部分 token 必须逐个一致
            let asciiTokens = StructuredSyntaxHighlighter.yamlTokens(line: line)
            let generalTokens = StructuredSyntaxHighlighter.yamlTokens(line: line + " # 中")
            if !line.contains("#") && !line.hasSuffix("\"unclosed") {
                #expect(asciiTokens == generalTokens.dropLast(), "YAML mismatch on: \(line)")
            }
        }

        let sqlLines = [
            "SELECT id, name FROM users WHERE score >= -12.5 AND active = true -- note",
            "SELECT /* inline */ 'str', 0, .5, 5., 1.2.3 FROM t;"
        ]
        for line in sqlLines {
            let asciiTokens = StructuredSyntaxHighlighter.sqlTokens(line: line)
            let generalTokens = StructuredSyntaxHighlighter.sqlTokens(line: line + " -- 中")
            if !line.contains("--") {
                #expect(asciiTokens == generalTokens.dropLast(), "SQL mismatch on: \(line)")
            }
        }

        let xmlLines = [
            #"<user id="123" role='admin'/>"#,
            #"<!-- comment --><root a="x>y">text</root><?pi v="1"?>"#
        ]
        for line in xmlLines {
            let asciiTokens = StructuredSyntaxHighlighter.xmlTokens(line: line)
            let generalTokens = StructuredSyntaxHighlighter.xmlTokens(line: line + "<!-- 中 -->")
            #expect(asciiTokens == generalTokens.dropLast(), "XML mismatch on: \(line)")
        }
    }

    // MARK: - 25. Batch 2：ImageBatchConversionSession Worker 串行不重入（多图导入与转换不并发交叠）

    @Test @MainActor func imageBatchConversionSerializesMultiImportAndConversionWithoutReentrancy() async throws {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try #require(CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let cg = try #require(ctx.makeImage())
        let pngData = try ImageProcessor.encode(image: cg, format: .png, quality: nil)

        let url1 = URL(fileURLWithPath: "/tmp/reentry-1.png")
        let url2 = URL(fileURLWithPath: "/tmp/reentry-2.png")
        let url3 = URL(fileURLWithPath: "/tmp/reentry-3.png")

        let state = OSAllocatedUnfairLock(initialState: (activeImports: 0, activeConverts: 0, overlapped: false, batchEntered: false))
        let releaseBatch = DispatchSemaphore(value: 0)
        defer { releaseBatch.signal(); releaseBatch.signal() }

        let reader = ImageWorkflowFileReader(
            isRegularFile: { _ in true },
            byteCount: { _ in pngData.count },
            readDataWithLimit: { url, _ in
                if url == url2 || url == url3 {
                    state.withLock { s in
                        s.activeImports += 1
                        s.batchEntered = true
                        if s.activeConverts > 0 { s.overlapped = true }
                    }
                    _ = releaseBatch.wait(timeout: .now() + 5)
                    state.withLock { $0.activeImports -= 1 }
                }
                return pngData
            }
        )
        let client = ImageWorkflowClient(reader: reader)
        let session = ImageBatchConversionSession()

        // 先导入 1 张并等待完成
        session.receiveImageURLs([url1], allowedContentTypes: [.png], client: client)
        for _ in 0..<200 where session.items.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(session.items.count == 1)

        // 启动 2 张多图导入（进入 runBatch TaskGroup）
        session.receiveImageURLs([url2, url3], allowedContentTypes: [.png], client: client)
        for _ in 0..<200 where !state.withLock(\.batchEntered) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let entered = state.withLock(\.batchEntered)
        try #require(entered)

        // 在多图导入尚未结束时触发 convertAll，Worker 必须串行排队而非重入并发
        let output = ProcessedImage(
            data: pngData, format: .png, pixelWidth: 16, pixelHeight: 16,
            originalByteCount: pngData.count, quality: nil, wasResized: false
        )
        session.convertAll {
            { _ in
                state.withLock { s in
                    s.activeConverts += 1
                    if s.activeImports > 0 { s.overlapped = true }
                }
                defer { state.withLock { $0.activeConverts -= 1 } }
                return output
            }
        }

        try await Task.sleep(for: .milliseconds(50))
        releaseBatch.signal()
        releaseBatch.signal()
        for _ in 0..<300 where session.isImporting || session.isProcessing {
            try await Task.sleep(for: .milliseconds(10))
        }

        let overlapped = state.withLock(\.overlapped)
        #expect(!overlapped, "Multi-image import and conversion must never overlap inside Worker")
    }

    // MARK: - 26. Batch 3：Markdown 大文档非均匀后台收敛、图片失效收敛与 GFM 全节点/行内边界

    @Test @MainActor func markdownLargeDocumentIncrementalLayoutConvergesWithoutTruncationOrBlowup() async throws {
        // 1) 非均匀大文档 A（前密后疏：前 120 段紧凑正文 + 后 260 个 H1 大标题）— 验证绝不发生底部截断
        var denseHeadParts: [String] = []
        for i in 0..<120 {
            denseHeadParts.append("Compact body paragraph \(i) with ordinary text to make the top half dense and low height per character.")
        }
        for i in 0..<260 {
            denseHeadParts.append("# Giant Heading Section \(i) With Extra Vertical Spacing")
        }
        let nonUniformA = denseHeadParts.joined(separator: "\n\n")
        let contentA = IndexMarkdownPreviewContent(blocks: MarkdownDocument.parse(nonUniformA))
        let storageA = try #require(contentA.textView.textStorage)
        #expect(storageA.length > 16_384)
        // 挂载前保持非连续布局，避免 `scroll.documentView = contentA` 触发 0 宽整文档同步排版
        #expect(contentA.textView.layoutManager?.allowsNonContiguousLayout == true)

        let scrollA = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 300))
        scrollA.documentView = contentA
        scrollA.hasVerticalScroller = true
        #expect(contentA.textView.layoutManager?.firstUnlaidCharacterIndex() == 0)
        let windowA = NSWindow(contentRect: scrollA.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        windowA.isReleasedWhenClosed = false
        windowA.contentView = scrollA
        defer { contentA.cancelImages(); windowA.contentView = nil; windowA.close() }

        var heightNotificationsA = 0
        contentA.onHeightChange = {
            heightNotificationsA += 1
            contentA.fit(to: scrollA.contentSize)
            contentA.layoutSubtreeIfNeeded()
        }
        contentA.fit(to: scrollA.contentSize)
        contentA.layoutSubtreeIfNeeded()
        // 首帧 layout 后自动切回连续布局并启动后台渐进收敛，且首帧保持增量（未同步排完整篇）
        #expect(contentA.textView.layoutManager?.allowsNonContiguousLayout == false)
        #expect(contentA.textView.layoutManager?.backgroundLayoutEnabled == true)
        #expect((contentA.textView.layoutManager?.firstUnlaidCharacterIndex() ?? storageA.length) < storageA.length)
        let initialHeightA = contentA.frame.height
        #expect(initialHeightA.isFinite && initialHeightA > scrollA.contentSize.height)

        // 泵送主事件循环等待 AppKit 后台排版自然收敛至精确总高
        let deadlineA = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadlineA {
            try await Task.sleep(for: .milliseconds(20))
            if contentA.textView.layoutManager?.firstUnlaidCharacterIndex() == storageA.length {
                try await Task.sleep(for: .milliseconds(50))
                break
            }
        }
        #expect(contentA.textView.layoutManager?.firstUnlaidCharacterIndex() == storageA.length)
        #expect(heightNotificationsA > 0)
        let exactHeightA = contentA.fittingSize.height
        #expect(abs(contentA.frame.height - exactHeightA) <= 2,
                "Expected converged height \(contentA.frame.height) to match exact \(exactHeightA)")

        // 滚至末尾验证末段完全位于文档边界内未被截断
        let lastRange = NSRange(location: storageA.length - 2, length: 1)
        contentA.textView.scrollRangeToVisible(lastRange)
        #expect(scrollA.contentView.bounds.minY > 0)
        if let managerA = contentA.textView.layoutManager {
            let lastGlyph = managerA.glyphIndexForCharacter(at: storageA.length - 2)
            let lastRect = managerA.lineFragmentRect(forGlyphAt: lastGlyph, effectiveRange: nil)
            #expect(lastRect.maxY + 28 <= contentA.bounds.height + 2)
        }

        // 宽变缩放也保持增量首帧（不发生整文档同步卡顿）并能再次后台收敛至新精确高度
        scrollA.frame = NSRect(x: 0, y: 0, width: 640, height: 300)
        windowA.setContentSize(scrollA.frame.size)
        contentA.fit(to: scrollA.contentSize)
        contentA.layoutSubtreeIfNeeded()
        #expect(contentA.textView.layoutManager?.allowsNonContiguousLayout == false)
        #expect((contentA.textView.layoutManager?.firstUnlaidCharacterIndex() ?? storageA.length) < storageA.length)
        let deadlineResize = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadlineResize {
            try await Task.sleep(for: .milliseconds(20))
            if contentA.textView.layoutManager?.firstUnlaidCharacterIndex() == storageA.length,
               contentA.textView.layoutManager?.backgroundLayoutEnabled == false {
                try await Task.sleep(for: .milliseconds(50))
                break
            }
        }
        #expect(contentA.textView.layoutManager?.firstUnlaidCharacterIndex() == storageA.length)
        #expect(abs(contentA.frame.height - contentA.fittingSize.height) <= 2)

        // 2) 非均匀大文档 B（顶部高图 + 30KB 紧凑正文）— 验证初始外推有界不暴冲且后台收敛
        let tallImage = NSImage(size: NSSize(width: 300, height: 600))
        tallImage.lockFocus()
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 300, height: 600).fill()
        tallImage.unlockFocus()

        let bannerDoc = "![Banner](https://example.com/banner.png)\n\n"
            + (0..<260).map { "Dense body line \($0) with compact text repeated across the entire document body." }.joined(separator: "\n\n")
        let contentB = IndexMarkdownPreviewContent(
            blocks: MarkdownDocument.parse(bannerDoc),
            imageProvider: MarkdownPreviewImageProvider(
                authorized: true,
                policy: .httpAndHTTPSOnly,
                loader: { _ in MarkdownRemoteImageView(image: tallImage) }
            )
        )
        let scrollB = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 300))
        scrollB.documentView = contentB
        let windowB = NSWindow(contentRect: scrollB.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        windowB.isReleasedWhenClosed = false
        windowB.contentView = scrollB
        defer { contentB.cancelImages(); windowB.contentView = nil; windowB.close() }

        contentB.onHeightChange = {
            contentB.fit(to: scrollB.contentSize)
            contentB.layoutSubtreeIfNeeded()
        }
        contentB.fit(to: scrollB.contentSize)
        contentB.layoutSubtreeIfNeeded()
        let initialHeightB = contentB.frame.height
        #expect(initialHeightB.isFinite && initialHeightB < 250_000, "Initial height must be bounded even with top banner image")

        let deadlineB = ContinuousClock.now + .seconds(3)
        let storageB = try #require(contentB.textView.textStorage)
        while ContinuousClock.now < deadlineB {
            try await Task.sleep(for: .milliseconds(20))
            if contentB.textView.layoutManager?.firstUnlaidCharacterIndex() == storageB.length {
                try await Task.sleep(for: .milliseconds(50))
                break
            }
        }
        let exactHeightB = contentB.fittingSize.height
        #expect(abs(contentB.frame.height - exactHeightB) <= 2)

        // 3) 大文档末尾异步远程图片加载完成后 invalidateImageAttachment 必须重新收敛
        let remoteImage: MarkdownRemoteImage = try {
            let cs = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let ctx = try #require(CGContext(data: nil, width: 200, height: 320, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.setFillColor(CGColor(red: 0.1, green: 0.6, blue: 0.4, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 320))
            let cg = try #require(ctx.makeImage())
            return MarkdownRemoteImage(image: cg, decodedByteCount: 200 * 320 * 4)
        }()
        let remoteSession = MarkdownRemoteImageSession(loader: { _ in remoteImage })
        defer { remoteSession.cancel() }
        let trailingImageDoc = (0..<240).map { "Paragraph \($0) filling more than sixteen kilobytes of UTF-16 content cleanly." }.joined(separator: "\n\n")
            + "\n\n![Tail](https://images.example.com/tail.png)"
        let contentC = IndexMarkdownPreviewContent(
            blocks: MarkdownDocument.parse(trailingImageDoc),
            imageProvider: MarkdownPreviewImageProvider(authorized: true, policy: .httpAndHTTPSOnly, session: remoteSession)
        )
        let scrollC = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 300))
        scrollC.documentView = contentC
        let windowC = NSWindow(contentRect: scrollC.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        windowC.isReleasedWhenClosed = false
        windowC.contentView = scrollC
        defer { contentC.cancelImages(); windowC.contentView = nil; windowC.close() }

        contentC.onHeightChange = {
            contentC.fit(to: scrollC.contentSize)
            contentC.layoutSubtreeIfNeeded()
        }
        contentC.fit(to: scrollC.contentSize)
        contentC.layoutSubtreeIfNeeded()
        let storageC = try #require(contentC.textView.textStorage)
        let deadlineLoadC = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadlineLoadC {
            if await remoteSession.resourceUsage.urlCount == 1 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(await remoteSession.resourceUsage.urlCount == 1)
        // 等待 resolve() 主线程续体执行 invalidateImageAttachment 后再等待后台重排完成
        try await Task.sleep(for: .milliseconds(50))
        let deadlineC = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadlineC {
            if contentC.textView.layoutManager?.firstUnlaidCharacterIndex() == storageC.length,
               contentC.textView.layoutManager?.backgroundLayoutEnabled == false {
                try await Task.sleep(for: .milliseconds(40))
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(contentC.textView.layoutManager?.firstUnlaidCharacterIndex() == storageC.length)
        #expect(abs(contentC.frame.height - contentC.fittingSize.height) <= 2)

        // 4) 全节点覆盖（blockquote/thematicBreak/numberedList/html/image/特殊列表项/空串）与 <br> 后 Unicode 空白裁剪
        #expect(MarkdownDocument.parse("").isEmpty)
        let fullNodeMD = """
        > 引用块 中文

        1. 第一项
           - 嵌套项
        2.
        3. ```swift
           let inList = 1
           ```

        ---

        <div>raw html block</div>

        Line one<br>\u{00A0}\u{3000}  Line two
        """
        let fullContent = IndexMarkdownPreviewContent(blocks: MarkdownDocument.parse(fullNodeMD))
        let fullRendered = try #require(fullContent.textView.textStorage?.string)
        #expect(fullRendered.contains("引用块 中文"))
        #expect(fullRendered.contains("1.\t第一项"))
        #expect(fullRendered.contains("◦\t嵌套项"))
        #expect(fullRendered.contains("let inList = 1"))
        #expect(fullRendered.contains("<div>raw html block</div>"))
        #expect(fullRendered.contains("Line one\nLine two"))
    }

    // MARK: - 27. Batch 3：CronScheduler 纯公历整数算术与 DST/闰年/跨纪元/极值边界等价

    @Test func cronSchedulerFastCalendarMatchesDSTLeapYearAndHistoricalEdges() throws {
        var nyCalendar = Calendar(identifier: .gregorian)
        nyCalendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))

        // 2024-03-10 美国东部夏令时前跳：02:30 不存在，应跳至 03-11 02:30 EDT
        let beforeSpringForward = try #require(nyCalendar.date(from: DateComponents(year: 2024, month: 3, day: 10, hour: 1, minute: 0)))
        let springRuns = CronScheduler.nextRuns("30 2 * * *", count: 2, after: beforeSpringForward, calendar: nyCalendar)
        try #require(springRuns.count == 2)
        let c0 = nyCalendar.dateComponents([.year, .month, .day, .hour, .minute], from: springRuns[0])
        #expect(c0.year == 2024 && c0.month == 3 && c0.day == 11 && c0.hour == 2 && c0.minute == 30)

        // 2024-11-03 美国东部夏令时回拨：01:30 出现两次（EDT 与 EST 相差 3600 秒）
        let beforeFallBack = try #require(nyCalendar.date(from: DateComponents(year: 2024, month: 11, day: 3, hour: 0, minute: 30)))
        let fallRuns = CronScheduler.nextRuns("30 1 * * *", count: 2, after: beforeFallBack, calendar: nyCalendar)
        try #require(fallRuns.count == 2)
        #expect(fallRuns[1].timeIntervalSince(fallRuns[0]) == 3600)

        // 闰年 2 月 29 日跨月快跳
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let after2024Feb = try #require(utcCalendar.date(from: DateComponents(year: 2024, month: 3, day: 1, hour: 0, minute: 0)))
        let leapRuns = CronScheduler.nextRuns("0 9 29 2 *", count: 1, after: after2024Feb, calendar: utcCalendar)
        try #require(leapRuns.count == 1)
        let lc = utcCalendar.dateComponents([.year, .month, .day, .hour, .minute], from: leapRuns[0])
        #expect(lc.year == 2028 && lc.month == 2 && lc.day == 29 && lc.hour == 9 && lc.minute == 0)

        // 1970 年前负时间戳（1969-12-30）与小数秒 after 严格大于判断
        let preEpoch = Date(timeIntervalSince1970: -86_400.5) // 1969-12-30 23:59:59.5 UTC
        let preEpochRuns = CronScheduler.nextRuns("0 0 31 12 *", count: 1, after: preEpoch, calendar: utcCalendar)
        try #require(preEpochRuns.count == 1)
        #expect(preEpochRuns[0].timeIntervalSince1970 == -86_400.0)

        // 1582 年前儒略历回退路径
        let ancient = try #require(utcCalendar.date(from: DateComponents(year: 1580, month: 1, day: 1, hour: 0, minute: 0)))
        let ancientRuns = CronScheduler.nextRuns("0 12 2 1 *", count: 1, after: ancient, calendar: utcCalendar)
        try #require(ancientRuns.count == 1)
        let ac = utcCalendar.dateComponents([.year, .month, .day, .hour], from: ancientRuns[0])
        #expect(ac.year == 1580 && ac.month == 1 && ac.day == 2 && ac.hour == 12)

        // 极大负时间戳不得触发 Int64 溢出崩溃
        let extremePast = Date(timeIntervalSince1970: -1e24)
        _ = CronScheduler.nextRuns("0 0 1 1 *", count: 1, after: extremePast, calendar: utcCalendar)
    }

    // MARK: - 28. Batch 3：Base64URL 单遍查表编码全模数与标准实现逐字节等价

    @Test func base64URLEncodeMatchesReferenceAcrossAllRemainders() {
        let lengths = [0, 1, 2, 3, 4, 5, 6, 7, 15, 16, 17, 63, 64, 65, 255, 256, 257, 4097]
        for length in lengths {
            let data = Data((0..<length).map { UInt8(($0 * 131 + 17) & 0xFF) })
            let actual = Base64Conversion.encodeBase64URL(data)
            let expected = data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            #expect(actual == expected, "Mismatch at length \(length)")
            #expect((try? Base64Conversion.decodeBase64URLData(actual)) == data)
        }
    }

    // MARK: - 29. Batch 3：JSONHighlighting 路径等价与 JSONSyntaxHighlighter 精确颜色/偏移/动态主题校验

    @Test @MainActor func jsonHighlightingAndSyntaxHighlighterPreserveOffsetsAndColors() throws {
        // 1) ASCII 全 token 种类精确 UTF-16 范围与颜色校验
        let asciiLine = #"  "k": "v", "n": -3.5e+2, "b": true, "z": null"#
        let asciiAttr = JSONSyntaxHighlighter.highlight(line: asciiLine)
        #expect(String(asciiAttr.characters) == asciiLine)
        let asciiNS = NSAttributedString(asciiAttr)
        let asciiSrc = asciiLine as NSString

        func color(at substring: String, in nsAttr: NSAttributedString, source: NSString) throws -> NSColor {
            let range = source.range(of: substring)
            try #require(range.location != NSNotFound)
            return try #require(nsAttr.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor)
        }

        #expect(try color(at: "  ", in: asciiNS, source: asciiSrc) == ToolPalette.textPrimary)
        #expect(try color(at: #""k""#, in: asciiNS, source: asciiSrc) == IndexSyntaxToken.Kind.key.nsColor)
        #expect(try color(at: ":", in: asciiNS, source: asciiSrc) == IndexSyntaxToken.Kind.punctuation.nsColor)
        #expect(try color(at: #""v""#, in: asciiNS, source: asciiSrc) == IndexSyntaxToken.Kind.string.nsColor)
        #expect(try color(at: "-3.5e+2", in: asciiNS, source: asciiSrc) == IndexSyntaxToken.Kind.number.nsColor)
        #expect(try color(at: "true", in: asciiNS, source: asciiSrc) == IndexSyntaxToken.Kind.literal.nsColor)
        #expect(try color(at: "null", in: asciiNS, source: asciiSrc) == IndexSyntaxToken.Kind.literal.nsColor)

        // 2) 非 ASCII（组合音标、中文、ZWJ Emoji、CRLF）后方 token 的 UTF-16 范围与颜色必须精确对齐
        let unicodeLine = "{\"\u{0301}\": \"中文👨‍👩‍👧‍👦🙂\", \"n\": 42}\r\n"
        let unicodeAttr = JSONSyntaxHighlighter.highlight(line: unicodeLine)
        #expect(String(unicodeAttr.characters) == unicodeLine)
        let unicodeNS = NSAttributedString(unicodeAttr)
        let unicodeSrc = unicodeLine as NSString
        #expect(try color(at: "\"\u{0301}\"", in: unicodeNS, source: unicodeSrc) == IndexSyntaxToken.Kind.key.nsColor)
        #expect(try color(at: "\"中文👨‍👩‍👧‍👦🙂\"", in: unicodeNS, source: unicodeSrc) == IndexSyntaxToken.Kind.string.nsColor)
        #expect(try color(at: #""n""#, in: unicodeNS, source: unicodeSrc) == IndexSyntaxToken.Kind.key.nsColor)
        #expect(try color(at: "42", in: unicodeNS, source: unicodeSrc) == IndexSyntaxToken.Kind.number.nsColor)

        // 3) 空串、无 token 纯文本与 Light/Dark 动态外观颜色保留
        #expect(JSONSyntaxHighlighter.highlight(line: "").characters.isEmpty)
        let plainAttr = NSAttributedString(JSONSyntaxHighlighter.highlight(line: "plain text"))
        #expect(plainAttr.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == ToolPalette.textPrimary)

        let keyColor = try color(at: #""k""#, in: asciiNS, source: asciiSrc)
        var lightRGB: NSColor?
        var darkRGB: NSColor?
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            lightRGB = keyColor.usingColorSpace(.sRGB)
        }
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
            darkRGB = keyColor.usingColorSpace(.sRGB)
        }
        #expect(lightRGB != nil && darkRGB != nil && lightRGB != darkRGB, "Dynamic theme color must survive AttributedString conversion")

        // 4) 10KB 单行压缩 JSON 末尾 token 颜色校验
        let longLine = "{" + (0..<250).map { "\"k\($0)\":{\"v\":\($0),\"ok\":true}" }.joined(separator: ",") + "}"
        let longNS = NSAttributedString(JSONSyntaxHighlighter.highlight(line: longLine))
        let longSrc = longLine as NSString
        #expect(try color(at: #""k249""#, in: longNS, source: longSrc) == IndexSyntaxToken.Kind.key.nsColor)
        let numPairRange = longSrc.range(of: #""v":249"#)
        try #require(numPairRange.location != NSNotFound)
        let numColor = try #require(longNS.attribute(.foregroundColor, at: numPairRange.location + 4, effectiveRange: nil) as? NSColor)
        #expect(numColor == IndexSyntaxToken.Kind.number.nsColor)
    }

    // MARK: - 30. Batch 3：SQLFormatter 全关键字集、minify 非 ASCII 边界与 SQLLexer 取消步进

    @Test func sqlFormatterOptimizedLexerAndKeywordsPreserveAllSemantics() throws {
        let query = """
        with cte as (
          select distinct u.id, count(*), t.*, u.meta->'k' as k, u.id::text
          from users u
          left outer join orders o on u.id = o.user_id
          right outer join regions r on u.rid = r.id
          full outer join logs l on l.uid = u.id
          where u.status is not null
            and u.score between 10 and 20
            and u.id in (1, 2, 3)
            and exists (select 1 from flags f where f.uid = u.id)
          group by u.id
          order by u.id desc
        )
        select sum(id) over (partition by k order by id)
        from cte -- trailing comment
        union all
        select 1;
        insert into audit (a, b) values (1, 'hello'
        ' world') on conflict do update set a = set default;
        """
        let pretty = try SQLFormatting.format(query, options: .init(keywordCase: .upper, indentWidth: 2, minify: false))
        #expect(pretty.contains("LEFT OUTER JOIN"))
        #expect(pretty.contains("RIGHT OUTER JOIN"))
        #expect(pretty.contains("FULL OUTER JOIN"))
        #expect(pretty.contains("IS NOT NULL"))
        #expect(pretty.contains("BETWEEN 10 AND 20"))
        #expect(pretty.contains("IN (1, 2, 3)"))
        #expect(pretty.contains("PARTITION BY"))
        #expect(pretty.contains("UNION ALL"))
        #expect(pretty.contains("ON CONFLICT"))
        #expect(pretty.contains("SET DEFAULT"))
        #expect(pretty.contains("count(*)"))
        #expect(pretty.contains("t.*"))
        #expect(pretty.contains("u.meta-> 'k'"))
        #expect(pretty.contains("u.id::text"))
        #expect(pretty.contains("'hello'\n' world'"))

        let lower = try SQLFormatting.format(query, options: .init(keywordCase: .lower, indentWidth: 2, minify: false))
        #expect(lower.contains("left outer join"))
        #expect(lower.contains("union all"))
        #expect(lower.contains("on conflict"))

        let minified = try SQLFormatting.format(query, options: .init(keywordCase: .upper, indentWidth: 2, minify: true))
        #expect(minified.contains("-- trailing comment\n"))

        // minify 非 ASCII 空白与组合音标括号边界
        let unicodeCommentSQL = "SELECT 1 -- note\u{00A0}\nFROM t"
        let unicodeMinified = try SQLFormatting.format(unicodeCommentSQL, options: .init(minify: true))
        #expect(unicodeMinified == "SELECT 1 -- note\nFROM t")

        // SQLLexer 面对连续双字节运算符（偶数步长）途中触发取消必须及时抛出 CancellationError
        let repeatedOperators = " " + String(repeating: "||", count: 8_000)
        let checks = OSAllocatedUnfairLock(initialState: 0)
        #expect(throws: CancellationError.self) {
            try StructuredTextExecution.withCancellation({
                checks.withLock { c in
                    c += 1
                    return c >= 2
                }
            }) {
                var lexer = SQLLexer(repeatedOperators)
                _ = try lexer.tokenizeWithPositions()
            }
        }
    }

    // MARK: - 31. Batch 3：SmartPasteDetector 严格边界（JSON/XML 非字符与深度/ZWJ Emoji 百分号编码/Base64 规范填充）

    @Test func smartPasteDetectorFastPathsEnforceStrictValidationEdges() {
        // JSON 深度边界（32 允许，33 拒绝）与代理对校验
        let depth32 = String(repeating: "[", count: 32) + "1" + String(repeating: "]", count: 32)
        let depth33 = String(repeating: "[", count: 33) + "1" + String(repeating: "]", count: 33)
        #expect(SmartPasteDetector.detect(depth32) == .json)
        #expect(SmartPasteDetector.detect(depth33) == nil)
        #expect(SmartPasteDetector.detect(#"{"s":"\uD83D\uDE00"}"#) == .json)
        #expect(SmartPasteDetector.detect(#"{"s":"\uD800"}"#) == nil)
        #expect(SmartPasteDetector.detect(#"{"a":1,}"#) == nil)

        // XML 良构与非法边界（含 U+FFFE/U+FFFF 非字符、258 层深度、重复属性、注释 --、]]>）
        #expect(SmartPasteDetector.detect(#"<root a="1" b='2'><!-- ok --><![CDATA[x<y]]>&amp;&#65;&#x42;</root>"#) == .xml)
        #expect(SmartPasteDetector.detect(#"<?xml version="1.0" encoding="UTF-8"?><root><child/></root>"#) == .xml)
        #expect(SmartPasteDetector.detect("<根><子>文本</子></根>") == .xml)
        #expect(SmartPasteDetector.detect(#"<root a="1" a="2"/>"#) == nil)
        #expect(SmartPasteDetector.detect("<root><!-- bad -- comment --></root>") == nil)
        #expect(SmartPasteDetector.detect("<root>bad]]>text</root>") == nil)
        #expect(SmartPasteDetector.detect("<a/><b/>") == nil)
        #expect(SmartPasteDetector.detect(#"<root a="x<y"/>"#) == nil)
        #expect(SmartPasteDetector.detect("<a>\u{FFFE}</a>") == nil)
        #expect(SmartPasteDetector.detect("<a b=\"\u{FFFF}\"/>") == nil)
        #expect(SmartPasteDetector.detect("<!--\u{FFFF}--><a/>") == nil)
        #expect(SmartPasteDetector.detect("<a><![CDATA[\u{FFFF}]]></a>") == nil)
        let deepXML258 = String(repeating: "<a>", count: 258) + String(repeating: "</a>", count: 258)
        #expect(SmartPasteDetector.detect(deepXML258) == nil)
        #expect(SmartPasteDetector.detect("<div><p>Hello</p></div>") == .html)

        // 多字节 ZWJ Emoji 百分号编码（字符数 2006 <= 8192，但 UTF-8 超过 32KB）不得误杀
        let emojiPercentEncoded = "%20%20" + String(repeating: "👨‍👩‍👧‍👦", count: 2_000)
        #expect(SmartPasteDetector.detect(emojiPercentEncoded) == .urlEncoded)

        // Data URL 组合音标边界
        #expect(SmartPasteDetector.detect("data:\u{0301};base64,SGVsbG8=") == nil)

        // Base64 严格规范填充位与 UTF-8 合法性
        let validB64 = Data("Hello SmartPaste UTF-8 世界!".utf8).base64EncodedString()
        #expect(SmartPasteDetector.detect(validB64) == .base64)
        let nonCanonicalPad1 = "MTIzNDU2Nzg5MDEyMzR="
        #expect(SmartPasteDetector.detect(nonCanonicalPad1) == nil)
        let nonCanonicalPad2 = "MTIzNDU2Nzg5MDEyM0=="
        #expect(SmartPasteDetector.detect(nonCanonicalPad2) == nil)
        let invalidUTF8B64 = Data([0xFF, 0xFE, 0x80, 0x81, 0xC0, 0xAF, 0xED, 0xA0, 0x80, 0xF4, 0x90, 0x80]).base64EncodedString()
        #expect(SmartPasteDetector.detect(invalidUTF8B64) == nil)
    }

    // MARK: - 32. Batch 3：HTMLToMarkdownDOMRenderer 嵌套表格、head/body 安全告警顺序与 <base href>

    @Test func htmlToMarkdownDOMRendererHandlesNestedTablesBaseTagAndUnsafeOrder() {
        let html = """
        <html>
          <head>
            <base href="https://docs.example.com/guide/">
            <script>alert(1)</script>
          </head>
          <body>
            <style>.x{}</style>
            <template><p>hidden</p></template>
            <p>Link <a href="intro.html">Intro</a>, email a@b.com, web www.example.org and w\u{0301}ww.keep</p>
            <p><br></p>
            <table>
              <tr><th>Outer</th><th>Nested</th></tr>
              <tr><td>L1</td><td><table><tr><th>In</th></tr><tr><td>V1</td></tr></table></td></tr>
            </table>
          </body>
        </html>
        """
        let result: HTMLToMarkdownConversionResult = HTMLToMarkdownConverter.convert(html)
        let droppedTags = result.warnings.compactMap { warning -> String? in
            guard case .droppedUnsafeElement(let tag) = warning else { return nil }
            return tag
        }
        #expect(droppedTags == ["script", "style", "template"])
        #expect(result.markdown.contains("[Intro](https://docs.example.com/guide/intro.html)"))
        #expect(result.markdown.contains("a@<!-- -->b.com"))
        #expect(result.markdown.contains("www\\.example.org"))
        #expect(result.markdown.contains("w\u{0301}ww.keep"))
        #expect(result.markdown.contains("<br><!-- -->"))
        // 外层表格必须严格只有 3 行（表头、分隔行、单条数据行），不把内层表格行提升到外层
        let tableLines = result.markdown.split(separator: "\n").filter { $0.hasPrefix("|") }
        #expect(tableLines.count == 3)
        #expect(tableLines[0] == "| Outer | Nested |")
        #expect(tableLines[2].contains("L1") && tableLines[2].contains("In") && tableLines[2].contains("V1"))

        // 空相对链接 `href=""` 在 `<base href>` 与 `options.baseURL` 下均按 RFC 3986 解析为文档基址，
        // 而无 `href` 属性的 `<a>` 仍降级为纯文本；无 baseURL 时含 scheme 的绝对链接保留 CFURL 规范化
        let baseEmptyHrefHTML = """
        <base href="https://docs.example.com/guide/page.html"><a href="">Self</a> <a>NoHref</a>
        """
        let baseEmptyHrefResult: HTMLToMarkdownConversionResult = HTMLToMarkdownConverter.convert(baseEmptyHrefHTML)
        #expect(baseEmptyHrefResult.markdown.contains("[Self](https://docs.example.com/guide/page.html)"))
        #expect(baseEmptyHrefResult.markdown.contains("NoHref"))
        #expect(!baseEmptyHrefResult.markdown.contains("[NoHref]("))

        let optionBaseURL = URL(string: "https://docs.example.com/guide/page.html")!
        let optionEmptyHrefResult: HTMLToMarkdownConversionResult = HTMLToMarkdownConverter.convert(
            "<a href=\"\">Self</a>",
            options: .init(baseURL: optionBaseURL)
        )
        #expect(optionEmptyHrefResult.markdown == "[Self](https://docs.example.com/guide/page.html)")

        let schemeNormResult: HTMLToMarkdownConversionResult = HTMLToMarkdownConverter.convert(
            "<a href=\"https://example.com/?ids[]=1\">Arr</a>"
        )
        #expect(schemeNormResult.markdown == "[Arr](https://example.com/?ids%5B%5D=1)")
    }

    // MARK: - 33. Batch 3：TextStatistics 并行大文本与 CRLF/Unicode 及 YAMLPrettifier 保注释/预检

    @Test func textStatisticsAndYAMLPrettifierFastPathsMatchReference() throws {
        // TextStatistics: CRLF 合并为单字符单换行、控制符非空白、CJK 混合、>64KB 大文本并行
        let crlf = "ab\r\ncd\r\n"
        let crlfStats = TextStatistics.analyze(crlf)
        #expect(crlfStats.characters == 6)
        #expect(crlfStats.nonWhitespaceCharacters == 4)
        #expect(crlfStats.lines == 2)
        #expect(crlfStats.bytes == 8)

        let unit = "Hello world! Testing fast stats.\n"
        let smallStats = TextStatistics.analyze(unit)
        let repeatCount = 2_500 // ~82KB, triggers parallel word+sentence NLTokenizer
        let largeStats = TextStatistics.analyze(String(repeating: unit, count: repeatCount))
        #expect(largeStats.characters == smallStats.characters * repeatCount)
        #expect(largeStats.nonWhitespaceCharacters == smallStats.nonWhitespaceCharacters * repeatCount)
        #expect(largeStats.lines == smallStats.lines * repeatCount)
        #expect(largeStats.words == smallStats.words * repeatCount)
        #expect(largeStats.sentences == smallStats.sentences * repeatCount)
        #expect(largeStats.bytes == smallStats.bytes * repeatCount)

        // YAMLPrettifier 保注释缩进重排 + 块标量 + 非 ASCII 预检 + Tab 缩进展开
        let yamlWithComment = """
        # header comment
        app:
          name:   "demo 😀"
          script: |
            echo "hello"
            echo "world"
        """
        let formatted = try YAMLPrettifier.formatValidated(yamlWithComment, options: .init(indent: 4))
        #expect(formatted.contains("# header comment"))
        #expect(formatted.contains("    name: \"demo 😀\""))
        #expect(formatted.contains("    script: |"))
        #expect(formatted.contains("      echo \"hello\""))

        let tabIndented = "app:\n\tkey:   \"a\tb\"\n"
        let tabExpanded = YAMLPrettifier.format(tabIndented)
        #expect(tabExpanded == "app:\n  key: \"a\tb\"")
    }

    // MARK: - Helpers

    private static func naiveLCSLength<T: Equatable>(_ a: [T], _ b: [T]) -> Int {
        var dp = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                if a[i] == b[j] {
                    dp[i][j] = dp[i + 1][j + 1] + 1
                } else {
                    dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                }
            }
        }
        return dp[0][0]
    }

    private struct DeterministicRNG {
        var state: UInt64
        init(seed: UInt64) { self.state = seed }
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 16
        }
    }
}
