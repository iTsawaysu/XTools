import Foundation
import EmojiModel

// 目录由独立的构建工具生成，应用侧继续通过 XToolsCore 使用原有类型。
public typealias EmojiEntry = EmojiModel.EmojiEntry
public typealias EmojiSearchResult = EmojiModel.EmojiSearchResult
public typealias EmojiSubsection = EmojiModel.EmojiSubsection
public typealias EmojiSection = EmojiModel.EmojiSection
public typealias EmojiGroup = EmojiModel.EmojiGroup
public typealias EmojiSkinTone = EmojiModel.EmojiSkinTone
public typealias EmojiCatalog = EmojiModel.EmojiCatalog

extension EmojiCatalog {
    private static let precompiledCatalogResourceName = "emoji-catalog-v1"

    /// 使用构建时生成的目录。资源缺失、损坏或版本不兼容时仍从标量属性恢复。
    public static let groups: [EmojiGroup] = {
        guard let data = bundledPrecompiledCatalogData(),
              let groups = decodePrecompiledCatalog(data) else {
            return fallbackCatalog()
        }
        return groups
    }()

    /// Flat list of every entry across all groups, cached so search doesn't
    /// reallocate the combined array on each keystroke.
    public static let allEntries: [EmojiEntry] = groups.flatMap(\.entries)

    /// 在后台预热目录和扁平列表，避免第一次进入选择器时同步解码。
    public static func prewarmCatalog(priority: TaskPriority) {
        Task.detached(priority: priority) {
            _ = groups
            _ = searchText
        }
    }

    public static let totalProducible: Int = {
        groups.filter { $0.name != specialSymbolGroupName }.reduce(0) { acc, group in
            acc + group.entries.reduce(0) { $0 + ($1.skinToneCapable ? skinTones.count : 1) }
        }
    }()

    public static let specialSymbolCount: Int = {
        groups.first { $0.name == specialSymbolGroupName }?.entries.count ?? 0
    }()

    // 只对静态目录建索引，不保存用户查询。分隔两字段，避免跨字段命中。
    private static let searchText = allEntries.map {
        ($0.searchText + "\u{0}" + $0.base).decomposedStringWithCanonicalMapping
    }

    public static func search(matching query: String, limit: Int) -> EmojiSearchResult {
        let trimmed = normalizedEmojiSearchText(query)
        guard !trimmed.isEmpty, limit > 0 else {
            return EmojiSearchResult(entries: [], isTruncated: false)
        }

        // 规范分解后有可重排的组合标记时沿用逐项匹配。其他查询先按连续字节筛选，
        // 再检查原始文本，保留组合字形、规范等价、去重和截断语义。
        var needle = trimmed.decomposedStringWithCanonicalMapping
        let canFilter = needle.unicodeScalars.allSatisfy { $0.properties.canonicalCombiningClass == .notReordered }
        return needle.withUTF8 { bytes in
            var matches: [EmojiEntry] = []
            var seen = Set<String>()
            matches.reserveCapacity(min(limit, allEntries.count))
            for index in allEntries.indices {
                if canFilter {
                    var text = searchText[index]
                    guard text.withUTF8({ memmem($0.baseAddress, $0.count, bytes.baseAddress, bytes.count) != nil }) else { continue }
                }
                let entry = allEntries[index]
                guard entry.matches(normalized: trimmed), seen.insert(canonicalGlyphKey(entry.base)).inserted else { continue }
                guard matches.count < limit else {
                    return EmojiSearchResult(entries: matches, isTruncated: true)
                }
                matches.append(entry)
            }
            return EmojiSearchResult(entries: matches, isTruncated: false)
        }
    }

    public static func entries(matching query: String, limit: Int) -> [EmojiEntry] {
        search(matching: query, limit: limit).entries
    }

    package static func bundledPrecompiledCatalogData() -> Data? {
        guard let url = XToolsCoreResources.url(
            forResource: precompiledCatalogResourceName,
            withExtension: "plist"
        ) else {
            return nil
        }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }
}
