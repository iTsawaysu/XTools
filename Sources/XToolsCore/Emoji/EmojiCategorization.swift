import Foundation
import EmojiModel

public typealias EmojiEntry = EmojiModel.EmojiEntry
public typealias EmojiSearchResult = EmojiModel.EmojiSearchResult
public typealias EmojiSubsection = EmojiModel.EmojiSubsection
public typealias EmojiSection = EmojiModel.EmojiSection
public typealias EmojiGroup = EmojiModel.EmojiGroup
public typealias EmojiSkinTone = EmojiModel.EmojiSkinTone
public typealias EmojiCatalog = EmojiModel.EmojiCatalog

extension EmojiCatalog {
    private static let precompiledCatalogResourceName = "emoji-catalog-v1"
    private static let precompiledBinaryCatalogResourceName = "emoji-catalog-v2"

    package static let mappedBinaryCatalog: EmojiBinaryCatalog.MappedCatalog? = {
        guard let data = bundledBinaryCatalogData() else { return nil }
        return EmojiBinaryCatalog.MappedCatalog(data: data)
    }()

    public static let groups: [EmojiGroup] = {
        if let mapped = mappedBinaryCatalog {
            return mapped.groups
        }
        guard let data = bundledPrecompiledCatalogData(),
              let groups = decodePrecompiledCatalog(data) else {
            return fallbackCatalog()
        }
        return groups
    }()

    public static let allEntries: [EmojiEntry] = mappedBinaryCatalog?.allEntries ?? groups.flatMap(\.entries)

    public static func prewarmCatalog(priority: TaskPriority) {
        Task.detached(priority: priority) {
            if mappedBinaryCatalog == nil {
                _ = groups
                _ = fallbackSearchText
            } else {
                _ = groups
            }
        }
    }

    public static let totalProducible: Int = {
        if let mapped = mappedBinaryCatalog {
            return mapped.totalProducible
        }
        return groups.filter { $0.name != specialSymbolGroupName }.reduce(0) { acc, group in
            acc + group.entries.reduce(0) { $0 + ($1.skinToneCapable ? skinTones.count : 1) }
        }
    }()

    public static let specialSymbolCount: Int = {
        if let mapped = mappedBinaryCatalog {
            return mapped.specialSymbolCount
        }
        return groups.first { $0.name == specialSymbolGroupName }?.entries.count ?? 0
    }()

    private static let fallbackSearchText = allEntries.map {
        ($0.searchText + "\u{0}" + $0.base).decomposedStringWithCanonicalMapping
    }

    public static func search(matching query: String, limit: Int) -> EmojiSearchResult {
        let trimmed = normalizedEmojiSearchText(query)
        guard !trimmed.isEmpty, limit > 0 else {
            return EmojiSearchResult(entries: [], isTruncated: false)
        }

        if let mapped = mappedBinaryCatalog {
            return mapped.search(normalizedQuery: trimmed, limit: limit)
        }

        var needle = trimmed.decomposedStringWithCanonicalMapping
        let canFilter = needle.unicodeScalars.allSatisfy { $0.properties.canonicalCombiningClass == .notReordered }
        return needle.withUTF8 { bytes in
            var matches: [EmojiEntry] = []
            var seen = Set<String>()
            matches.reserveCapacity(min(limit, allEntries.count))
            for index in allEntries.indices {
                if canFilter {
                    var text = fallbackSearchText[index]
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

    package static func bundledBinaryCatalogData() -> Data? {
        guard let url = XToolsCoreResources.url(
            forResource: precompiledBinaryCatalogResourceName,
            withExtension: "bin"
        ) else {
            return nil
        }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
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
