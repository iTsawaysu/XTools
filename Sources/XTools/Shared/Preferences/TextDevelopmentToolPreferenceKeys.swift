import Foundation
import XToolsCore

/// JSON/XML/SQL 格式化分段共用的缩进模式分段：2 空格 | 4 空格 | 压缩。
/// rawValue 即偏好存储键值与 IndexSegmentedControl 的 item id。
enum FormatterIndentMode: String, CaseIterable, Sendable {
    case two = "2"
    case four = "4"
    case compact = "compact"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .two: return "2"
        case .four: return "4"
        case .compact: return "压缩"
        }
    }
}

@MainActor
enum TextDevelopmentToolPreferenceKeys {
    /// 「格式化」Hub 上次使用的分段（json/xml/yaml/sql），重启后恢复。
    static let formatterSegment = ToolPreferenceKey<String>.string(
        "tools.formatter.segment.v1",
        default: "json",
        allowedValues: ["json", "xml", "yaml", "sql"]
    )
    /// 「对比」Hub 上次使用的分段（json/text），重启后恢复。
    static let diffSegment = ToolPreferenceKey<String>.string(
        "tools.diff.segment.v1",
        default: "json",
        allowedValues: ["json", "text"]
    )
    /// 「生成器」Hub 上次使用的分段（token/uuid/password），重启后恢复。
    static let generatorSegment = ToolPreferenceKey<String>.string(
        "tools.generator.segment.v1",
        default: "token",
        allowedValues: ["token", "uuid", "password"]
    )
    /// 「文本编码」Hub 上次使用的分段（base64/url/ascii/unicode），重启后恢复。
    static let encodingSegment = ToolPreferenceKey<String>.string(
        "tools.encoding.segment.v1",
        default: "base64",
        allowedValues: ["base64", "url", "ascii", "unicode"]
    )
    /// 「日期计算」上次使用的模式（interval/offset），重启后恢复。
    static let dateCalcMode = ToolPreferenceKey<String>.string(
        "tools.dateCalc.mode.v1",
        default: "interval",
        allowedValues: ["interval", "offset"]
    )
    static let integerBase = ToolPreferenceKey<String>.string(
        "tools.integerBase.inputBase.v1",
        default: "10",
        allowedValues: ["2", "8", "10", "16"]
    )
    static let jsonIndent = ToolPreferenceKey<FormatterIndentMode>.rawRepresentable(
        "tools.jsonFormatter.indent.v1",
        default: .four
    )
    static let jsonUnescape = ToolPreferenceKey<Bool>.bool(
        "tools.jsonFormatter.unescape.v1",
        default: false
    )
    static let jsonEscape = ToolPreferenceKey<Bool>.bool(
        "tools.jsonFormatter.escape.v1",
        default: false
    )
    static let jsonSortKeys = ToolPreferenceKey<Bool>.bool(
        "tools.jsonFormatter.sortKeys.v1",
        default: false
    )
    static let htmlMarkdownRenderedPreview = ToolPreferenceKey<Bool>.bool(
        "tools.htmlToMarkdown.renderedPreview.v1",
        default: true
    )
    static let dockerConversionDirection = ToolPreferenceKey<String>.string(
        "tools.dockerConversion.direction.v1",
        default: "run-to-compose",
        allowedValues: ["run-to-compose", "compose-to-run"]
    )
    static let sqlKeywordCase = ToolPreferenceKey<SQLFormatting.KeywordCase>.rawRepresentable(
        "tools.sqlFormatter.keywordCase.v1",
        default: .upper
    )
    static let sqlIndent = ToolPreferenceKey<FormatterIndentMode>.rawRepresentable(
        "tools.sqlFormatter.indent.v2",
        default: .two
    )
    static let yamlSortKeys = ToolPreferenceKey<Bool>.bool(
        "tools.yamlFormatter.sortKeys.v1",
        default: false
    )
    static let xmlIndent = ToolPreferenceKey<FormatterIndentMode>.rawRepresentable(
        "tools.xmlFormatter.indent.v1",
        default: .two
    )
    static let emojiToneIndex = ToolPreferenceKey<Int>.integer(
        "tools.emoji.toneIndex.v1",
        default: 0,
        range: 0...5,
        outOfRangePolicy: .useDefault
    )

    static var allRawKeys: [String] {
        [
            integerBase.rawKey,
            jsonIndent.rawKey,
            jsonUnescape.rawKey,
            sqlKeywordCase.rawKey,
            sqlIndent.rawKey,
            emojiToneIndex.rawKey
        ]
    }
}
