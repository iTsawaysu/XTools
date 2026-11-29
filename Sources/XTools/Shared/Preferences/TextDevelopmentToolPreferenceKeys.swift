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
    static let integerBase = ToolPreferenceKey<String>.string(
        "tools.integerBase.inputBase.v1",
        default: "10",
        allowedValues: Set(IntegerBaseConverter.InputBase.allCases.map { String($0.rawValue) })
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
        range: EmojiCatalog.skinTones.startIndex...(EmojiCatalog.skinTones.endIndex - 1),
        outOfRangePolicy: .useDefault
    )
}
