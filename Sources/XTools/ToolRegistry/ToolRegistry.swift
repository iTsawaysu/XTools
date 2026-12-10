import Foundation
import XToolsCore

struct ToolRegistryCategoryGroup: Hashable {
    let category: ToolCategory
    let tools: [RegisteredTool]
}

/// One ranked search hit: the tool plus the engine match that ranked it.
/// `match` is nil only for the unfiltered empty-query pass-through.
struct ToolRegistryRankedMatch {
    let tool: RegisteredTool
    let match: ToolSearchEngine.Match?
}

struct ToolRegistry {
    private let categories: [ToolCategory]
    private let tools: [RegisteredTool]
    private let categoryByID: [ToolCategoryID: ToolCategory]
    private let toolByID: [ToolID: RegisteredTool]
    private let pasteRouteByKind: [SmartPasteDetector.Kind: (tool: RegisteredTool, route: RegisteredTool.PasteRoute)]
    // Folded + pinyin search records are prebuilt once per registry; queries
    // only run comparisons against them (see `ToolSearchRecord`).
    private let searchRecordByID: [ToolID: ToolSearchRecord]
    // Preserve the original tool ordering within each category.
    private let toolsByCategory: [ToolCategoryID: [RegisteredTool]]

    init(categories: [ToolCategory], tools: [RegisteredTool]) {
        self.categories = categories
        self.tools = tools
        self.categoryByID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        self.toolByID = Dictionary(uniqueKeysWithValues: tools.map { ($0.id, $0) })
        self.toolsByCategory = Dictionary(grouping: tools) { $0.categoryID }
        self.pasteRouteByKind = Dictionary(uniqueKeysWithValues: tools.flatMap { tool in
            tool.pasteRoutes.map { route in (route.kind, (tool: tool, route: route)) }
        })
        self.searchRecordByID = Dictionary(uniqueKeysWithValues: tools.map { tool in
            (
                tool.id,
                ToolSearchRecord(
                    title: tool.title,
                    keywords: tool.keywords,
                    aliases: tool.aliases
                )
            )
        })
    }

    var toolCount: Int {
        tools.count
    }

    func category(for id: ToolCategoryID) -> ToolCategory? {
        categoryByID[id]
    }

    func categoryTitle(for id: ToolCategoryID) -> String? {
        category(for: id)?.title
    }

    func categoryGroups() -> [ToolRegistryCategoryGroup] {
        categories.map { category in
            ToolRegistryCategoryGroup(
                category: category,
                tools: toolsByCategory[category.id] ?? []
            )
        }
    }

    func tools(for ids: [ToolID]) -> [RegisteredTool] {
        ids.compactMap { toolByID[$0] }
    }

    func tool(for id: ToolID) -> RegisteredTool? {
        toolByID[id]
    }

    func pasteRoute(
        for kind: SmartPasteDetector.Kind
    ) -> (tool: RegisteredTool, route: RegisteredTool.PasteRoute)? {
        pasteRouteByKind[kind]
    }

    func firstToolIDInCategoryOrder() -> ToolID? {
        categoryGroups()
            .lazy
            .compactMap { $0.tools.first?.id }
            .first
    }

    /// Ranked matches for the palette projection: tier order first, fzf
    /// score within a tier, original registration order as the final stable
    /// tiebreak. An empty query passes every tool through unranked, which
    /// `matchingTools(query:)` preserves as plain registration order.
    func matchingToolMatches(query rawQuery: String) -> [ToolRegistryRankedMatch] {
        matchingToolMatches(query: ToolSearchEngine.Query(rawQuery))
    }

    func matchingToolMatches(query: ToolSearchEngine.Query) -> [ToolRegistryRankedMatch] {
        guard !query.isBlank else {
            return tools.map { ToolRegistryRankedMatch(tool: $0, match: nil) }
        }

        struct RankedHit {
            let tool: RegisteredTool
            let match: ToolSearchEngine.Match
            let originalIndex: Int
        }

        // Records are prebuilt for every tool in init; a miss means the tool
        // did not come from this registry, so it simply does not match.
        let hits = tools.enumerated().compactMap { originalIndex, tool -> RankedHit? in
            guard let record = searchRecordByID[tool.id],
                  let match = ToolSearchEngine.match(record: record, query: query)
            else { return nil }
            return RankedHit(tool: tool, match: match, originalIndex: originalIndex)
        }

        return hits
            .sorted { left, right in
                if left.match.tier != right.match.tier {
                    return left.match.tier < right.match.tier
                }
                if left.match.score != right.match.score {
                    return left.match.score > right.match.score
                }
                return left.originalIndex < right.originalIndex
            }
            .map { ToolRegistryRankedMatch(tool: $0.tool, match: $0.match) }
    }

    func matchingTools(query rawQuery: String) -> [RegisteredTool] {
        matchingToolMatches(query: rawQuery).map(\.tool)
    }
}

extension ToolRegistry {
    static let `default` = ToolRegistry(
        categories: [
            ToolCategory(
                id: .converter,
                title: "编码与转换",
                systemImage: "arrow.left.arrow.right"
            ),
            ToolCategory(
                id: .crypto,
                title: "加密与生成",
                systemImage: "lock.shield"
            ),
            ToolCategory(
                id: .development,
                title: "开发",
                systemImage: "hammer"
            ),
            ToolCategory(
                id: .web,
                title: "Web",
                systemImage: "globe"
            ),
            ToolCategory(
                id: .image,
                title: "图像与颜色",
                systemImage: "photo"
            ),
            ToolCategory(
                id: .time,
                title: "时间与日期",
                systemImage: "clock"
            ),
            ToolCategory(
                id: .utility,
                title: "辅助工具",
                systemImage: "wrench.and.screwdriver"
            )
        ],
        tools: [
            // MARK: - 编码与转换
            // Hub 别名的 label 与页面分段 label 一致、segment 即分段 rawValue；
            // matching 逐字吸收原有功能性关键词，保证命中 tier/score 不变。
            RegisteredTool(
                id: Base64FileWorkflowSession.toolID,
                title: "Base64 文件",
                categoryID: .converter,
                systemImage: "doc",
                keywords: ["base64", "file", "encode", "decode", "文件"],
                aliases: [
                    ToolAlias("Data URL", matching: ["dataurl", "data url"])
                ],
                pasteRoutes: [
                    .init(kind: .dataURL, message: "剪贴板里是 Data URL")
                ],
                pageFactory: .native { repository in
                    Base64FilePageController(workspace: repository.model(for: Base64FileWorkflowSession.workspaceKey))
                }
            ),
            RegisteredTool(
                id: EncodingHubWorkspaceModel.toolID,
                title: "文本编码",
                categoryID: .converter,
                systemImage: "text.quote",
                keywords: ["encode", "decode", "text", "convert"],
                aliases: [
                    ToolAlias(EncodingHubWorkspaceModel.Segment.base64.label, matching: ["base64"], segment: EncodingHubWorkspaceModel.Segment.base64.rawValue),
                    ToolAlias(EncodingHubWorkspaceModel.Segment.url.label, matching: ["url", "percent"], segment: EncodingHubWorkspaceModel.Segment.url.rawValue),
                    ToolAlias(EncodingHubWorkspaceModel.Segment.ascii.label, matching: ["ascii", "binary", "二进制"], segment: EncodingHubWorkspaceModel.Segment.ascii.rawValue),
                    ToolAlias(EncodingHubWorkspaceModel.Segment.unicode.label, matching: ["unicode", "escape"], segment: EncodingHubWorkspaceModel.Segment.unicode.rawValue)
                ],
                pasteRoutes: [
                    .init(kind: .urlEncoded, message: "剪贴板里是 URL 编码文本", hubSegment: EncodingHubWorkspaceModel.Segment.url.rawValue),
                    .init(kind: .base64, message: "剪贴板里是 Base64", hubSegment: EncodingHubWorkspaceModel.Segment.base64.rawValue)
                ],
                pageFactory: .native { repository in
                    EncodingHubPageController(repository: repository)
                }
            ),
            RegisteredTool(
                id: IntegerBaseToolWorkspaceModel.toolID,
                title: "进制转换",
                categoryID: .converter,
                systemImage: "arrow.left.arrow.right.square",
                keywords: ["integer", "base", "进制"],
                aliases: [
                    ToolAlias("二进制", matching: ["binary"]),
                    ToolAlias("八进制", matching: ["octal"]),
                    ToolAlias("十进制", matching: ["decimal"]),
                    ToolAlias("十六进制", matching: ["hex", "hexadecimal"])
                ],
                pageFactory: .native { repository in
                    IntegerBasePageController(workspace: repository.model(for: IntegerBaseToolWorkspaceModel.key))
                }
            ),
            RegisteredTool(
                id: RomanNumeralToolWorkspaceModel.toolID,
                title: "罗马数字",
                categoryID: .converter,
                systemImage: "building.columns",
                keywords: ["roman", "numeral", "convert"],
                pageFactory: .native { repository in
                    RomanNumeralPageController(workspace: repository.model(for: RomanNumeralToolWorkspaceModel.key))
                }
            ),
            RegisteredTool(
                id: CaseConverterToolWorkspaceModel.toolID,
                title: "大小写转换",
                categoryID: .converter,
                systemImage: "arrow.2.squarepath",
                keywords: ["case", "大小写"],
                aliases: [
                    ToolAlias("camelCase", matching: ["camel"]),
                    ToolAlias("snake_case", matching: ["snake"]),
                    ToolAlias("kebab-case", matching: ["kebab"]),
                    ToolAlias("大写", matching: ["upper"]),
                    ToolAlias("小写", matching: ["lower"])
                ],
                pageFactory: .native { repository in
                    CaseConverterPageController(workspace: repository.model(for: CaseConverterToolWorkspaceModel.key))
                }
            ),

            // MARK: - 加密与生成
            RegisteredTool(
                id: HashTextToolWorkspaceModel.toolID,
                title: "Hash 文本",
                categoryID: .crypto,
                systemImage: "number",
                keywords: ["hash", "digest", "摘要"],
                aliases: [
                    ToolAlias("MD5", matching: ["md5"]),
                    ToolAlias("SHA-1", matching: ["sha1", "sha-1"]),
                    ToolAlias("SHA-256", matching: ["sha256", "sha-256"]),
                    ToolAlias("SHA-512", matching: ["sha512", "sha-512"]),
                    ToolAlias("SHA-3", matching: ["sha3", "sha-3"])
                ],
                pageFactory: .native { repository in
                    HashTextPageController(workspace: repository.model(for: HashTextToolWorkspaceModel.key))
                }
            ),
            RegisteredTool(
                id: TextEncryptionToolWorkspaceModel.toolID,
                title: "文本加密",
                categoryID: .crypto,
                systemImage: "lock",
                keywords: ["encrypt", "decrypt", "cipher", "加密", "解密"],
                aliases: [
                    ToolAlias("AES", matching: ["aes"])
                ],
                pageFactory: .native { repository in
                    TextEncryptionPageController(workspace: repository.model(for: TextEncryptionToolWorkspaceModel.key))
                }
            ),
            RegisteredTool(
                id: StringObfuscatorToolWorkspaceModel.toolID,
                title: "字符串遮蔽",
                categoryID: .crypto,
                systemImage: "eye.slash",
                keywords: ["string", "obfuscate", "mask", "redact", "混淆", "脱敏", "遮蔽"],
                pageFactory: .native { repository in
                    StringObfuscatorPageController(workspace: repository.model(for: StringObfuscatorToolWorkspaceModel.key))
                }
            ),
            RegisteredTool(
                id: GeneratorHubWorkspaceModel.toolID,
                title: "生成器",
                categoryID: .crypto,
                systemImage: "shuffle",
                keywords: ["random", "secret", "generate", "unique", "identifier", "随机", "生成", "强度"],
                aliases: [
                    ToolAlias(GeneratorHubWorkspaceModel.Segment.token.label, matching: ["token"], segment: GeneratorHubWorkspaceModel.Segment.token.rawValue),
                    ToolAlias(GeneratorHubWorkspaceModel.Segment.uuid.label, matching: ["uuid", "guid"], segment: GeneratorHubWorkspaceModel.Segment.uuid.rawValue),
                    ToolAlias(GeneratorHubWorkspaceModel.Segment.password.label, matching: ["password"], segment: GeneratorHubWorkspaceModel.Segment.password.rawValue)
                ],
                pageFactory: .native { repository in
                    GeneratorHubPageController(repository: repository)
                }
            ),

            // MARK: - 开发
            RegisteredTool(
                id: FormatterHubWorkspaceModel.toolID,
                title: "格式化",
                categoryID: .development,
                systemImage: "curlybraces.square",
                keywords: ["format", "prettify", "beautify", "minify", "compress", "格式化", "美化", "压缩"],
                aliases: [
                    ToolAlias(FormatterHubWorkspaceModel.Segment.json.label, matching: ["json"], segment: FormatterHubWorkspaceModel.Segment.json.rawValue),
                    ToolAlias(FormatterHubWorkspaceModel.Segment.xml.label, matching: ["xml"], segment: FormatterHubWorkspaceModel.Segment.xml.rawValue),
                    ToolAlias(FormatterHubWorkspaceModel.Segment.yaml.label, matching: ["yaml", "yml"], segment: FormatterHubWorkspaceModel.Segment.yaml.rawValue),
                    ToolAlias(FormatterHubWorkspaceModel.Segment.sql.label, matching: ["sql"], segment: FormatterHubWorkspaceModel.Segment.sql.rawValue)
                ],
                pasteRoutes: [
                    .init(kind: .json, message: "剪贴板里是 JSON", hubSegment: FormatterHubWorkspaceModel.Segment.json.rawValue),
                    .init(kind: .xml, message: "剪贴板里是 XML", hubSegment: FormatterHubWorkspaceModel.Segment.xml.rawValue)
                ],
                pageFactory: .native { repository in
                    FormatterHubPageController(repository: repository)
                }
            ),
            RegisteredTool(
                id: DiffHubWorkspaceModel.toolID,
                title: "对比",
                categoryID: .development,
                systemImage: "square.split.2x1",
                keywords: ["diff", "compare", "difference", "对比"],
                aliases: [
                    ToolAlias(DiffHubWorkspaceModel.Segment.json.label, matching: ["json"], segment: DiffHubWorkspaceModel.Segment.json.rawValue),
                    ToolAlias(DiffHubWorkspaceModel.Segment.text.label, matching: ["text"], segment: DiffHubWorkspaceModel.Segment.text.rawValue)
                ],
                pageFactory: .native { repository in
                    DiffHubPageController(repository: repository)
                }
            ),
            RegisteredTool(
                id: RegexToolWorkspaceModel.toolID,
                title: "正则测试",
                categoryID: .development,
                systemImage: "text.magnifyingglass",
                keywords: ["regex", "regular expression", "pattern", "test", "正则"],
                pageFactory: .native { repository in
                    RegexPageController(workspace: repository.model(for: RegexToolWorkspaceModel.key))
                }
            ),
            RegisteredTool(
                id: DockerConversionToolWorkspaceModel.toolID,
                title: "Docker Run ↔ Compose",
                categoryID: .development,
                systemImage: "shippingbox",
                keywords: ["docker", "compose", "convert", "run", "容器", "双向转换"],
                pageFactory: .native { repository in
                    DockerPageController(workspace: repository.model(for: DockerConversionToolWorkspaceModel.key))
                }
            ),
            RegisteredTool(
                id: HTMLToMarkdownToolWorkspaceModel.toolID,
                title: "HTML → Markdown",
                categoryID: .development,
                systemImage: "doc.plaintext",
                keywords: ["html", "markdown", "convert", "url", "转换"],
                pasteRoutes: [.init(kind: .html, message: "剪贴板里是 HTML")],
                pageFactory: .native { repository in
                    HTMLToMarkdownPageController(workspace: repository.model(for: HTMLToMarkdownToolWorkspaceModel.key))
                }
            ),
            RegisteredTool(
                id: CrontabToolWorkspaceModel.toolID,
                title: "Crontab 生成",
                categoryID: .development,
                systemImage: "clock.arrow.circlepath",
                keywords: ["cron", "crontab", "schedule", "定时"],
                pageFactory: .native { repository in
                    CrontabPageController(workspace: repository.model(for: CrontabToolWorkspaceModel.key))
                }
            ),
            RegisteredTool(
                id: RandomPortToolWorkspaceModel.toolID,
                title: "随机端口",
                categoryID: .development,
                systemImage: "server.rack",
                keywords: ["port", "random", "network", "socket", "随机端口", "可用端口"],
                pageFactory: .native { repository in
                    RandomPortPageController(workspace: repository.model(for: RandomPortToolWorkspaceModel.key))
                }
            ),
            RegisteredTool(
                id: ChmodToolWorkspaceModel.toolID,
                title: "Chmod 计算器",
                categoryID: .development,
                systemImage: "terminal",
                keywords: ["chmod", "permission", "unix", "linux", "权限"],
                pageFactory: .native { repository in
                    ChmodPageController(workspace: repository.model(for: ChmodToolWorkspaceModel.key))
                }
            ),

            // MARK: - Web
            RegisteredTool(
                id: JWTToolWorkspaceModel.toolID,
                title: "JWT",
                categoryID: .web,
                systemImage: "ticket",
                keywords: ["jwt", "json web token", "generate", "sign", "encode", "parse", "decode", "生成", "签名", "解析"],
                pasteRoutes: [.init(kind: .jwt, message: "剪贴板里是 JWT")],
                pageFactory: .native { repository in
                    JWTPageController(workspace: repository.model(for: JWTToolWorkspaceModel.key))
                }
            ),
            RegisteredTool(
                id: BasicAuthToolWorkspaceModel.toolID,
                title: "Basic Auth",
                categoryID: .web,
                systemImage: "key",
                keywords: ["basic", "auth", "authorization", "header", "generate", "parse", "decode", "生成", "解析", "解码"],
                pageFactory: .native { repository in
                    BasicAuthPageController(workspace: repository.model(for: BasicAuthToolWorkspaceModel.key))
                }
            ),
            RegisteredTool(
                id: HTTPStatusToolWorkspaceModel.toolID,
                title: "HTTP 状态码",
                categoryID: .web,
                systemImage: "network",
                keywords: ["http", "status", "code", "response"],
                pageFactory: .native { repository in
                    HTTPStatusPageController(workspace: repository.model(for: HTTPStatusToolWorkspaceModel.key))
                }
            ),
            RegisteredTool(
                id: UserAgentToolWorkspaceModel.toolID,
                title: "User-Agent 解析",
                categoryID: .web,
                systemImage: "rectangle.and.text.magnifyingglass",
                keywords: ["useragent", "user agent", "browser", "parser", "浏览器"],
                pageFactory: .native { repository in
                    UserAgentParserPageController(workspace: repository.model(for: UserAgentToolWorkspaceModel.key))
                }
            ),
            RegisteredTool(
                id: KeycodeToolWorkspaceModel.toolID,
                title: "键盘事件",
                categoryID: .web,
                systemImage: "keyboard",
                keywords: ["keycode", "keyboard", "key", "event", "按键", "键盘事件"],
                pageFactory: .native { repository in
                    KeycodePageController(workspace: repository.model(for: KeycodeToolWorkspaceModel.key))
                }
            ),

            // MARK: - 图像与颜色
            RegisteredTool(
                id: ImageHubWorkspaceModel.toolID,
                title: "图片处理",
                categoryID: .image,
                systemImage: "photo.on.rectangle.angled",
                keywords: [
                    "image", "photo", "picture", "watermark", "图片",
                    "generate", "生成", "水印"
                ],
                aliases: [
                    ToolAlias(ImageHubWorkspaceModel.Segment.convert.label, matching: ["convert", "format", "转换", "png", "jpg", "webp"], segment: ImageHubWorkspaceModel.Segment.convert.rawValue),
                    ToolAlias(ImageHubWorkspaceModel.Segment.compress.label, matching: ["compress", "optimize", "压缩"], segment: ImageHubWorkspaceModel.Segment.compress.rawValue),
                    ToolAlias(ImageHubWorkspaceModel.Segment.grayscale.label, matching: ["grayscale", "filter", "灰度"], segment: ImageHubWorkspaceModel.Segment.grayscale.rawValue),
                    ToolAlias(ImageHubWorkspaceModel.Segment.watermark.label, matching: ["watermark", "水印"], segment: ImageHubWorkspaceModel.Segment.watermark.rawValue),
                    ToolAlias(ImageHubWorkspaceModel.Segment.favicon.label, matching: ["favicon", "icon", "图标"], segment: ImageHubWorkspaceModel.Segment.favicon.rawValue)
                ],
                pageFactory: .native { repository in
                    ImageHubPageController(repository: repository)
                }
            ),
            RegisteredTool(
                id: ColorToolWorkspaceModel.toolID,
                title: "颜色转换",
                categoryID: .image,
                systemImage: "paintpalette",
                keywords: ["color", "picker"],
                aliases: [
                    ToolAlias("HEX", matching: ["hex"]),
                    ToolAlias("RGB", matching: ["rgb"]),
                    ToolAlias("HSL", matching: ["hsl"])
                ],
                pasteRoutes: [
                    .init(kind: .cssColor, message: "剪贴板里是 CSS 颜色")
                ],
                pageFactory: .native { repository in
                    ColorPageController(workspace: repository.model(for: ColorToolWorkspaceModel.key))
                }
            ),

            // MARK: - 时间与日期
            RegisteredTool(
                id: DateTimeToolWorkspaceModel.toolID,
                title: "时间戳转换",
                categoryID: .time,
                systemImage: "calendar",
                keywords: ["date", "time", "timestamp", "unix", "epoch", "convert", "时间戳"],
                pasteRoutes: [.init(kind: .unixTimestamp, message: "剪贴板里是 Unix 时间戳")],
                pageFactory: .native { repository in
                    DateTimePageController(workspace: repository.model(for: DateTimeToolWorkspaceModel.key))
                }
            ),
            RegisteredTool(
                id: "timezone-viewer",
                title: "时区查看器",
                categoryID: .time,
                systemImage: "globe.americas",
                keywords: ["timezone", "time", "zone", "world", "时区", "时间"],
                pageFactory: .native { _ in
                    TimezoneViewerPageController()
                }
            ),
            RegisteredTool(
                id: DateCalcToolWorkspaceModel.toolID,
                title: "日期计算",
                categoryID: .time,
                systemImage: "calendar.badge.clock",
                keywords: ["date", "calculate", "difference", "add", "subtract", "日期"],
                pageFactory: .native { repository in
                    DateCalcPageController(workspace: repository.model(for: DateCalcToolWorkspaceModel.key))
                }
            ),
            RegisteredTool(
                id: ChronometerToolWorkspaceModel.toolID,
                title: "计时器",
                categoryID: .time,
                systemImage: "timer",
                keywords: ["timer", "stopwatch", "chronometer", "lap", "计时", "秒表"],
                pageFactory: .native { repository in
                    ChronometerPageController(workspace: repository.model(for: ChronometerToolWorkspaceModel.key))
                }
            ),

            // MARK: - 辅助工具
            RegisteredTool(
                id: "device-information",
                title: "设备信息",
                categoryID: .utility,
                systemImage: "desktopcomputer",
                keywords: ["device", "system", "info", "hardware", "设备", "系统"],
                pageFactory: .native { _ in
                    DeviceInfoPageController()
                }
            ),
            RegisteredTool(
                id: FileTypeDetectorSession.toolID,
                title: "文件类型探测器",
                categoryID: .utility,
                systemImage: "doc.questionmark",
                keywords: ["file", "type", "mime", "detect", "文件", "类型"],
                pageFactory: .native { repository in
                    FileTypeDetectorPageController(workspace: repository.model(for: FileTypeDetectorSession.workspaceKey))
                }
            ),
            RegisteredTool(
                id: MathToolWorkspaceModel.toolID,
                title: "数学计算",
                categoryID: .utility,
                systemImage: "function",
                keywords: ["math", "evaluate", "calculate", "expression"],
                pageFactory: .native { repository in
                    MathPageController(workspace: repository.model(for: MathToolWorkspaceModel.key))
                }
            ),
            RegisteredTool(
                id: TextStatisticsWorkspaceModel.toolID,
                title: "文本统计",
                categoryID: .utility,
                systemImage: "chart.bar.doc.horizontal",
                keywords: ["text", "statistics", "word count", "analyze", "统计"],
                pageFactory: .native { repository in
                    TextStatisticsPageController(workspace: repository.model(for: TextStatisticsWorkspaceModel.key))
                }
            ),
            RegisteredTool(
                id: EmojiToolWorkspaceModel.toolID,
                title: "Emoji 与符号",
                categoryID: .utility,
                systemImage: "face.smiling",
                keywords: ["emoji", "icon", "smiley", "symbol", "symbols", "表情", "符号", "特殊符号"],
                pageFactory: .native { repository in
                    EmojiPageController(workspace: repository.model(for: EmojiToolWorkspaceModel.key))
                }
            )
        ]
    )
}
