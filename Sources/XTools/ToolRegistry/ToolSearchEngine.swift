import Foundation
import os

struct ToolSearchAliasSurface: Sendable {
    let label: String
    let segment: String?
    let labelText: ToolSearchText?
}

struct ToolSearchKeywordEntry: Sendable {
    let text: ToolSearchText
    let alias: ToolSearchAliasSurface?
}

final class ToolSearchRecord: Sendable {
    let titleText: ToolSearchText

    private struct PinyinSource {
        let source: String
        let alias: ToolSearchAliasSurface?
    }

    private struct KeywordState {
        var folded: [ToolSearchKeywordEntry]
        var pinyinSources: [PinyinSource]
        var combined: [ToolSearchKeywordEntry]?
    }

    private let keywordState: OSAllocatedUnfairLock<KeywordState>

    init(title: String, keywords: [String], aliases: [ToolAlias] = []) {
        self.titleText = ToolSearchText(title: title)

        var folded: [ToolSearchKeywordEntry] = []
        var pinyinSources: [PinyinSource] = [PinyinSource(source: title, alias: nil)]
        var seenFolded: Set<[Character]> = []

        func appendSurface(
            _ source: String,
            text: ToolSearchText,
            alias: ToolSearchAliasSurface?
        ) {
            guard !source.isEmpty, seenFolded.insert(text.folded).inserted else { return }
            folded.append(ToolSearchKeywordEntry(text: text, alias: alias))
            if source.containsIdeograph {
                pinyinSources.append(PinyinSource(source: source, alias: alias))
            }
        }

        for alias in aliases {
            let labelText = ToolSearchText(title: alias.label)
            appendSurface(
                alias.label,
                text: labelText,
                alias: ToolSearchAliasSurface(
                    label: alias.label,
                    segment: alias.segment,
                    labelText: labelText
                )
            )
            for variant in alias.matching {
                appendSurface(
                    variant,
                    text: ToolSearchText(foldedSource: variant),
                    alias: ToolSearchAliasSurface(
                        label: alias.label,
                        segment: alias.segment,
                        labelText: nil
                    )
                )
            }
        }
        for keyword in keywords {
            appendSurface(keyword, text: ToolSearchText(foldedSource: keyword), alias: nil)
        }

        self.keywordState = OSAllocatedUnfairLock(
            initialState: KeywordState(
                folded: folded,
                pinyinSources: pinyinSources,
                combined: nil
            )
        )
    }

    func keywordEntriesForMatching() -> [ToolSearchKeywordEntry] {
        keywordState.withLock { state in
            if let combined = state.combined {
                return combined
            }
            let combined = state.folded
                + Self.pinyinKeywordEntries(for: state.pinyinSources)
            state.combined = combined
            return combined
        }
    }

    private static func pinyinKeywordEntries(
        for sources: [PinyinSource]
    ) -> [ToolSearchKeywordEntry] {
        var variants: [(String, ToolSearchAliasSurface?)] = []
        var seen: Set<String> = []

        func append(_ variant: String, alias: ToolSearchAliasSurface?) {
            guard !variant.isEmpty, seen.insert(variant).inserted else { return }
            variants.append((variant, alias))
        }

        for entry in sources {
            guard entry.source.containsIdeograph else { continue }
            let aliasWithoutLabel = entry.alias.map { alias in
                ToolSearchAliasSurface(label: alias.label, segment: alias.segment, labelText: nil)
            }
            if let cached = Self.precomputedPinyinTable[entry.source] {
                append(cached.full, alias: aliasWithoutLabel)
                append(cached.initials, alias: aliasWithoutLabel)
                continue
            }
            guard let latin = entry.source
                .applyingTransform(.toLatin, reverse: false)?
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            else { continue }
            let syllables = latin.split { $0.isWhitespace }
            guard !syllables.isEmpty else { continue }

            append(
                syllables.map(String.init).joined(),
                alias: aliasWithoutLabel
            )
            append(
                syllables.compactMap { $0.first { $0.isLetter } }.map(String.init).joined(),
                alias: aliasWithoutLabel
            )
        }

        return variants.map { variant, alias in
            ToolSearchKeywordEntry(
                text: ToolSearchText(foldedSource: variant),
                alias: alias
            )
        }
    }

    static let precomputedPinyinTable: [String: (full: String, initials: String)] = [
        "Base64 文件": ("base64wenjian", "bwj"),
        "文件": ("wenjian", "wj"),
        "文本编码": ("wenbenbianma", "wbbm"),
        "ASCII/二进制": ("ascii/erjinzhi", "ajz"),
        "二进制": ("erjinzhi", "ejz"),
        "进制转换": ("jinzhizhuanhuan", "jzzh"),
        "进制": ("jinzhi", "jz"),
        "八进制": ("bajinzhi", "bjz"),
        "十进制": ("shijinzhi", "sjz"),
        "十六进制": ("shiliujinzhi", "sljz"),
        "罗马数字": ("luomashuzi", "lmsz"),
        "大小写转换": ("daxiaoxiezhuanhuan", "dxxzh"),
        "大小写": ("daxiaoxie", "dxx"),
        "大写": ("daxie", "dx"),
        "小写": ("xiaoxie", "xx"),
        "Hash 文本": ("hashwenben", "hwb"),
        "摘要": ("zhaiyao", "zy"),
        "文本加密": ("wenbenjiami", "wbjm"),
        "加密": ("jiami", "jm"),
        "解密": ("jiemi", "jm"),
        "字符串遮蔽": ("zifuchuanzhebi", "zfczb"),
        "混淆": ("hunxiao", "hx"),
        "脱敏": ("tuomin", "tm"),
        "遮蔽": ("zhebi", "zb"),
        "生成器": ("shengchengqi", "scq"),
        "随机": ("suiji", "sj"),
        "生成": ("shengcheng", "sc"),
        "强度": ("qiangdu", "qd"),
        "密码": ("mima", "mm"),
        "格式化": ("geshihua", "gsh"),
        "美化": ("meihua", "mh"),
        "压缩": ("yasuo", "ys"),
        "对比": ("duibi", "db"),
        "文本": ("wenben", "wb"),
        "正则测试": ("zhengzeceshi", "zzcs"),
        "正则": ("zhengze", "zz"),
        "容器": ("rongqi", "rq"),
        "双向转换": ("shuangxiangzhuanhuan", "sxzh"),
        "转换": ("zhuanhuan", "zh"),
        "Crontab 生成": ("crontabshengcheng", "csc"),
        "定时": ("dingshi", "ds"),
        "随机端口": ("suijiduankou", "sjdk"),
        "可用端口": ("keyongduankou", "kydk"),
        "Chmod 计算器": ("chmodjisuanqi", "cjsq"),
        "权限": ("quanxian", "qx"),
        "签名": ("qianming", "qm"),
        "解析": ("jiexi", "jx"),
        "解码": ("jiema", "jm"),
        "HTTP 状态码": ("httpzhuangtaima", "hztm"),
        "User-Agent 解析": ("user-agentjiexi", "ujx"),
        "浏览器": ("liulanqi", "llq"),
        "键盘事件": ("jianpanshijian", "jpsj"),
        "按键": ("anjian", "aj"),
        "图片处理": ("tupianchuli", "tpcl"),
        "图片": ("tupian", "tp"),
        "水印": ("shuiyin", "sy"),
        "格式转换": ("geshizhuanhuan", "gszh"),
        "灰度": ("huidu", "hd"),
        "图标": ("tubiao", "tb"),
        "颜色转换": ("yansezhuanhuan", "yszh"),
        "时间戳转换": ("shijianchuozhuanhuan", "sjczh"),
        "时间戳": ("shijianchuo", "sjc"),
        "时区查看器": ("shiquchakanqi", "sqckq"),
        "时区": ("shiqu", "sq"),
        "时间": ("shijian", "sj"),
        "日期计算": ("riqijisuan", "rqjs"),
        "日期": ("riqi", "rq"),
        "计时器": ("jishiqi", "jsq"),
        "计时": ("jishi", "js"),
        "秒表": ("miaobiao", "mb"),
        "设备信息": ("shebeixinxi", "sbxx"),
        "设备": ("shebei", "sb"),
        "系统": ("xitong", "xt"),
        "文件类型探测器": ("wenjianleixingtanceqi", "wjlxtcq"),
        "类型": ("leixing", "lx"),
        "数学计算": ("shuxuejisuan", "sxjs"),
        "文本统计": ("wenbentongji", "wbtj"),
        "统计": ("tongji", "tj"),
        "Emoji 与符号": ("emojiyufuhao", "eyfh"),
        "表情": ("biaoqing", "bq"),
        "符号": ("fuhao", "fh"),
        "特殊符号": ("teshufuhao", "tsfh"),
        "切换主题": ("qiehuanzhuti", "qhzt"),
        "外观": ("waiguan", "wg"),
        "深色": ("shense", "ss"),
        "浅色": ("qianse", "qs"),
        "跟随系统": ("gensuixitong", "gsxt"),
        "显示侧边栏": ("xianshicebianlan", "xscbl"),
        "隐藏侧边栏": ("yincangcebianlan", "yccbl"),
        "侧栏": ("celan", "cl"),
        "打开设置": ("dakaishezhi", "dksz"),
        "偏好": ("pianhao", "ph"),
        "设置": ("shezhi", "sz"),
        "生成并复制 UUID": ("shengchengbingfuzhiuuid", "scbfzu"),
        "复制": ("fuzhi", "fz"),
        "侧边栏": ("cebianlan", "cbl"),
        "外观与启动行为": ("waiguanyuqidongxingwei", "wgyqdxw"),
        "随机唯一标识符": ("suijiweiyibiaoshifu", "sjwybsf"),
        "加密与生成": ("jiamiyushengcheng", "jmysc"),
        "图像与颜色": ("tuxiangyuyanse", "txyys"),
        "开发": ("kaifa", "kf"),
        "时间与日期": ("shijianyuriqi", "sjyrq"),
        "编码与转换": ("bianmayuzhuanhuan", "bmyzh"),
        "辅助工具": ("fuzhugongju", "fzgj"),
    ]
}

struct ToolSearchText: Equatable {
    let folded: [Character]
    let graphemes: [Range<String.Index>]
    let bonuses: [Int]
    let characterMask: UInt64

    static func mask(_ characters: [Character]) -> UInt64 {
        characters.reduce(0) { $0 | (1 &<< $1.hashValue) }
    }

    init(title: String) {
        self.init(source: title, keepsRanges: true)
    }

    init(foldedSource: String) {
        self.init(source: foldedSource, keepsRanges: false)
    }

    private init(source: String, keepsRanges: Bool) {
        let original = Array(source)
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let locale = Locale.current
        let folded = Array(source.folding(options: options, locale: locale))
        if folded.count == original.count {
            self.folded = folded
            self.characterMask = Self.mask(folded)
            self.graphemes = keepsRanges ? source.indices.map { $0..<source.index(after: $0) } : []
            self.bonuses = Self.boundaryBonuses(for: original)
            return
        }

        var foldedCharacters: [Character] = []
        var graphemeRanges: [Range<String.Index>] = []
        var foldedBonuses: [Int] = []
        var previous: Character?
        for index in source.indices {
            let current = source[index]
            let expansion = String(current).folding(options: options, locale: locale)
            for (offset, character) in expansion.enumerated() {
                foldedCharacters.append(character)
                foldedBonuses.append(offset == 0 ? Self.bonus(for: current, after: previous) : 0)
                if keepsRanges {
                    graphemeRanges.append(index..<source.index(after: index))
                }
            }
            previous = current
        }
        self.folded = foldedCharacters
        self.characterMask = Self.mask(foldedCharacters)
        self.graphemes = graphemeRanges
        self.bonuses = foldedBonuses
    }

    private static func boundaryBonuses(for graphemes: [Character]) -> [Int] {
        var bonuses: [Int] = []
        bonuses.reserveCapacity(graphemes.count)

        var previous: Character?
        for current in graphemes {
            bonuses.append(Self.bonus(for: current, after: previous))
            previous = current
        }
        return bonuses
    }

    private static func bonus(for current: Character, after previous: Character?) -> Int {
        guard let previous else { return ToolSearchEngine.bonusBoundaryWhite }
        if previous.isWhitespace { return ToolSearchEngine.bonusBoundaryWhite }
        if !previous.isLetter && !previous.isNumber { return ToolSearchEngine.bonusBoundary }
        if previous.isLowercase && current.isUppercase { return ToolSearchEngine.bonusCamel }
        if previous.isLetter && current.isNumber { return ToolSearchEngine.bonusCamel }
        if previous.isNumber && current.isLetter { return ToolSearchEngine.bonusCamel }
        return 0
    }
}

enum ToolSearchEngine {
    enum Tier: Int, Comparable, Equatable {
        case titlePrefix = 0
        case titleContains = 1
        case keywordContains = 2
        case titleSubsequence = 3
        case keywordSubsequence = 4

        static func < (lhs: Tier, rhs: Tier) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    struct AliasMatch: Equatable {
        let label: String
        let segment: String?
        let labelRanges: [Range<String.Index>]
    }

    struct Match: Equatable {
        let tier: Tier
        let score: Int
        let titleRanges: [Range<String.Index>]
        let aliasMatches: [AliasMatch]
        let deepLinkSegment: String?
    }

    static let aliasDisplayLimit = 2

    static let scoreMatch = 16
    static let bonusBoundaryWhite = 10
    static let bonusBoundary = 8
    static let bonusCamel = 7
    static let bonusConsecutive = 4
    static let penaltyGapStart = -3
    static let penaltyGapExtension = -1
    static let firstCharMultiplier = 2

    /// No-op: static `precomputedPinyinTable` already covers all built-in Chinese tool titles/keywords
    /// without loading ICU `CFStringTransform(.toLatin)` (+66 ms, +3.44 MB) at startup.
    static func prewarmTransliterationEngine() {}

    struct Query {
        fileprivate struct Token {
            let characters: [Character]
            let characterMask: UInt64
            var count = 1

            init(characters: [Character]) {
                self.characters = characters
                characterMask = ToolSearchText.mask(characters)
            }
        }

        let isBlank: Bool
        fileprivate let tokens: [Token]

        init(_ rawQuery: String) {
            let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            isBlank = trimmed.isEmpty
            let foldedTokens = trimmed
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .split { $0.isWhitespace }
            guard foldedTokens.count > 1 else {
                tokens = foldedTokens.map { Token(characters: Array($0)) }
                return
            }

            var unique: [Token] = []
            var indexByToken: [Substring: Int] = [:]
            for token in foldedTokens {
                if let index = indexByToken[token] {
                    unique[index].count += 1
                } else {
                    indexByToken[token] = unique.count
                    unique.append(Token(characters: Array(token)))
                }
            }
            tokens = unique
        }
    }

    static func match(record: ToolSearchRecord, query rawQuery: String) -> Match? {
        match(record: record, query: Query(rawQuery))
    }

    static func match(record: ToolSearchRecord, query: Query) -> Match? {
        guard !query.tokens.isEmpty else { return nil }

        var tier = Tier.titlePrefix
        var score = 0
        var titleRanges: [Range<String.Index>] = []
        var aliasContributions: [(alias: AliasMatch, score: Int, position: Int)] = []

        for token in query.tokens {
            guard let tokenMatch = matchToken(token, in: record) else { return nil }
            tier = max(tier, tokenMatch.tier)
            score += tokenMatch.score * token.count
            titleRanges.append(contentsOf: tokenMatch.titleRanges)
            if let alias = tokenMatch.alias {
                aliasContributions.append((alias, tokenMatch.score, aliasContributions.count))
            }
        }

        let aliases = aggregateAliases(aliasContributions)

        return Match(
            tier: tier,
            score: score,
            titleRanges: mergeSorted(titleRanges),
            aliasMatches: Array(aliases.prefix(aliasDisplayLimit)).map(\.alias),
            deepLinkSegment: aliases
                .first(where: { $0.alias.segment != nil })?.alias.segment
        )
    }

    private static func aggregateAliases(
        _ contributions: [(alias: AliasMatch, score: Int, position: Int)]
    ) -> [(alias: AliasMatch, score: Int, position: Int)] {
        var bestByLabel: [String: (alias: AliasMatch, score: Int, position: Int)] = [:]
        bestByLabel.reserveCapacity(contributions.count)

        for contribution in contributions {
            guard var accumulated = bestByLabel[contribution.alias.label] else {
                bestByLabel[contribution.alias.label] = contribution
                continue
            }
            if !contribution.alias.labelRanges.isEmpty {
                accumulated.alias = AliasMatch(
                    label: accumulated.alias.label,
                    segment: accumulated.alias.segment,
                    labelRanges: mergeSorted(
                        accumulated.alias.labelRanges + contribution.alias.labelRanges
                    )
                )
            }
            if contribution.score > accumulated.score {
                accumulated.score = contribution.score
            }
            bestByLabel[contribution.alias.label] = accumulated
        }

        return bestByLabel.values.sorted { left, right in
            if left.score != right.score {
                return left.score > right.score
            }
            return left.position < right.position
        }
    }

    private struct TokenMatch {
        let tier: Tier
        let score: Int
        let titleRanges: [Range<String.Index>]
        let alias: AliasMatch?
    }

    private static func matchToken(
        _ query: Query.Token,
        in record: ToolSearchRecord
    ) -> TokenMatch? {
        let token = query.characters
        let title = record.titleText

        if let best = bestContiguous(token, in: title) {
            let tier: Tier = best.range.lowerBound == 0 ? .titlePrefix : .titleContains
            return TokenMatch(
                tier: tier,
                score: best.score,
                titleRanges: [title.originalRange(for: best.range)],
                alias: nil
            )
        }

        let candidates = record.keywordEntriesForMatching().lazy.filter {
            $0.text.characterMask & query.characterMask == query.characterMask
        }
        var contiguous: (entry: ToolSearchKeywordEntry, match: ContiguousMatch)?
        for entry in candidates {
            if let match = bestContiguous(token, in: entry.text),
               match.score > (contiguous?.match.score ?? Int.min) {
                contiguous = (entry, match)
            }
        }
        if let best = contiguous {
            return TokenMatch(
                tier: .keywordContains,
                score: best.match.score,
                titleRanges: [],
                alias: aliasMatch(for: best.entry, contiguous: best.match)
            )
        }

        if let alignment = fuzzyAlign(token, in: title) {
            return TokenMatch(
                tier: .titleSubsequence,
                score: alignment.score,
                titleRanges: alignment.positions.map { title.originalRange(for: $0..<$0 + 1) },
                alias: nil
            )
        }

        var fuzzy: (entry: ToolSearchKeywordEntry, alignment: Alignment)?
        for entry in candidates {
            if let alignment = fuzzyAlign(token, in: entry.text),
               alignment.score > (fuzzy?.alignment.score ?? Int.min) {
                fuzzy = (entry, alignment)
            }
        }
        if let best = fuzzy {
            return TokenMatch(
                tier: .keywordSubsequence,
                score: best.alignment.score,
                titleRanges: [],
                alias: aliasMatch(for: best.entry, alignment: best.alignment)
            )
        }

        return nil
    }

    private static func aliasMatch(
        for entry: ToolSearchKeywordEntry,
        contiguous: ContiguousMatch
    ) -> AliasMatch? {
        guard let alias = entry.alias else { return nil }
        let ranges: [Range<String.Index>]
        if let labelText = alias.labelText {
            ranges = [labelText.originalRange(for: contiguous.range)]
        } else {
            ranges = []
        }
        return AliasMatch(label: alias.label, segment: alias.segment, labelRanges: ranges)
    }

    private static func aliasMatch(
        for entry: ToolSearchKeywordEntry,
        alignment: Alignment
    ) -> AliasMatch? {
        guard let alias = entry.alias else { return nil }
        let ranges: [Range<String.Index>]
        if let labelText = alias.labelText {
            ranges = mergeSorted(
                alignment.positions.map { labelText.originalRange(for: $0..<$0 + 1) }
            )
        } else {
            ranges = []
        }
        return AliasMatch(label: alias.label, segment: alias.segment, labelRanges: ranges)
    }

    private struct ContiguousMatch {
        let range: Range<Int>
        let score: Int
    }

    private static func bestContiguous(
        _ token: [Character],
        in text: ToolSearchText
    ) -> ContiguousMatch? {
        let folded = text.folded
        guard !token.isEmpty, token.count <= folded.count else { return nil }

        var best: ContiguousMatch?
        var searchStart = folded.startIndex

        while searchStart + token.count <= folded.count {
            guard let offset = firstOccurrence(of: token, in: folded, from: searchStart) else {
                break
            }
            let range = offset..<(offset + token.count)
            let score = contiguousScore(token: token, in: text, range: range)
            if best == nil || score > best!.score {
                best = ContiguousMatch(range: range, score: score)
            }
            searchStart = range.lowerBound + 1
        }

        return best
    }

    private static func firstOccurrence(
        of token: [Character],
        in folded: [Character],
        from start: Int
    ) -> Int? {
        guard !token.isEmpty else { return nil }
        var index = start
        while index + token.count <= folded.count {
            if folded[index] == token[0],
               folded[index..<(index + token.count)] == token[0...] {
                return index
            }
            index += 1
        }
        return nil
    }

    private static func contiguousScore(
        token: [Character],
        in text: ToolSearchText,
        range: Range<Int>
    ) -> Int {
        let rawFirstBonus = text.bonuses[range.lowerBound]
        let runBonus = max(bonusConsecutive, rawFirstBonus)
        return scoreMatch + rawFirstBonus * firstCharMultiplier
            + (token.count - 1) * (scoreMatch + runBonus)
    }

    struct Alignment {
        let score: Int
        let positions: [Int]
    }

    static func fuzzyAlign(
        _ token: [Character],
        in text: ToolSearchText
    ) -> Alignment? {
        let folded = text.folded
        guard !token.isEmpty, token.count <= folded.count else { return nil }

        var score = 0
        var positions: [Int] = []
        positions.reserveCapacity(token.count)
        var patternIndex = 0
        var consecutive = 0
        var runFirstBonus = 0
        var inGap = false

        for index in folded.indices {
            guard patternIndex < token.count else { break }

            if folded[index] == token[patternIndex] {
                var bonus = text.bonuses[index]
                if consecutive == 0 {
                    runFirstBonus = bonus
                } else {
                    bonus = max(bonus, bonusConsecutive, runFirstBonus)
                }
                if patternIndex == 0 {
                    bonus *= firstCharMultiplier
                }
                score += scoreMatch + bonus
                positions.append(index)
                patternIndex += 1
                consecutive += 1
                inGap = false
            } else {
                consecutive = 0
                if !positions.isEmpty {
                    score += inGap ? penaltyGapExtension : penaltyGapStart
                    inGap = true
                }
            }
        }

        guard patternIndex == token.count else { return nil }
        return Alignment(score: score, positions: positions)
    }

    private static func mergeSorted(
        _ ranges: [Range<String.Index>]
    ) -> [Range<String.Index>] {
        let sorted = ranges.sorted { lhs, rhs in
            lhs.lowerBound < rhs.lowerBound
        }

        var merged: [Range<String.Index>] = []
        merged.reserveCapacity(sorted.count)
        for range in sorted {
            guard let last = merged.last else {
                merged.append(range)
                continue
            }
            if range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<Swift.max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }
}

private extension ToolSearchText {
    func originalRange(for foldedRange: Range<Int>) -> Range<String.Index> {
        graphemes[foldedRange.lowerBound].lowerBound
            ..< graphemes[foldedRange.upperBound - 1].upperBound
    }
}

private extension String {
    var containsIdeograph: Bool {
        unicodeScalars.contains { $0.properties.isIdeographic }
    }
}
