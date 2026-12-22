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
    private static let precompiledBinaryCatalogResourceName = "emoji-catalog-v2"

    package static let mappedBinaryCatalog: EmojiBinaryCatalog.MappedCatalog? = {
        guard let data = bundledBinaryCatalogData() else { return nil }
        return EmojiBinaryCatalog.MappedCatalog(data: data)
    }()

    public static var groups: [EmojiGroup] {
        mappedBinaryCatalog?.groups ?? fallbackCatalog()
    }

    public static var allEntries: [EmojiEntry] {
        mappedBinaryCatalog?.allEntries ?? fallbackCatalog().flatMap(\.entries)
    }

    /// Zero-cost no-op: mmap catalog opens in <0.1 ms lazily on first Emoji access.
    public static func prewarmCatalog(priority: TaskPriority) {}

    public static let totalProducible: Int = {
        if let mapped = mappedBinaryCatalog {
            return mapped.totalProducible
        }
        return fallbackCatalog().filter { $0.name != specialSymbolGroupName }.reduce(0) { acc, group in
            acc + group.entries.reduce(0) { $0 + ($1.skinToneCapable ? skinTones.count : 1) }
        }
    }()

    public static let specialSymbolCount: Int = {
        if let mapped = mappedBinaryCatalog {
            return mapped.specialSymbolCount
        }
        return fallbackCatalog().first { $0.name == specialSymbolGroupName }?.entries.count ?? 0
    }()

    public static func search(matching query: String, limit: Int) -> EmojiSearchResult {
        let trimmed = normalizedEmojiSearchText(query)
        guard !trimmed.isEmpty, limit > 0 else {
            return EmojiSearchResult(entries: [], isTruncated: false)
        }

        if let mapped = mappedBinaryCatalog {
            let nfdQuery = trimmed.decomposedStringWithCanonicalMapping
            let canUseRustSIMD = nfdQuery.unicodeScalars.allSatisfy {
                $0.properties.canonicalCombiningClass == .notReordered
            }
            if canUseRustSIMD,
               let rustHit = RustCoreBridge.emojiSearchMmap(catalogData: mapped.data, query: nfdQuery, limit: limit) {
                var results: [EmojiEntry] = []
                results.reserveCapacity(rustHit.indices.count)
                for idx in rustHit.indices {
                    if let entry = mapped.entry(at: idx), entry.matches(normalized: trimmed) {
                        results.append(entry)
                    }
                }
                return EmojiSearchResult(entries: results, isTruncated: rustHit.truncated)
            }
            return mapped.search(normalizedQuery: trimmed, limit: limit)
        }

        var matches: [EmojiEntry] = []
        var seen = Set<String>()
        for entry in allEntries {
            guard entry.matches(normalized: trimmed), seen.insert(canonicalGlyphKey(entry.base)).inserted else { continue }
            guard matches.count < limit else {
                return EmojiSearchResult(entries: matches, isTruncated: true)
            }
            matches.append(entry)
        }
        return EmojiSearchResult(entries: matches, isTruncated: false)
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
}
