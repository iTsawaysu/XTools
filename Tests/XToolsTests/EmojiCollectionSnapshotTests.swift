@testable import XTools
import XToolsCore
import Testing

struct EmojiCollectionSnapshotTests {
    @Test @MainActor func displayCacheTracksQueryToneAndCategory() {
        let cache = EmojiDisplayCache()
        let special = EmojiCatalog.specialSymbolGroupName
        let original = cache.display(query: "", category: special, toneIndex: 0)
        #expect(original.snapshot.isSectioned)
        let waving = cache.display(query: "👋", category: special, toneIndex: 0)
        #expect(waving.isSearching && waving.showsSkinToneControl)
        #expect(waving.snapshot.sections.first?.items.first?.glyph == "👋")
        let tinted = cache.display(query: " 👋 ", category: special, toneIndex: 3)
        #expect(tinted.snapshot.sections.first?.items.first?.glyph == "👋🏽")
        #expect(cache.display(query: "e", category: special, toneIndex: 3).isTruncated)
        #expect(cache.display(query: "zzzzzzzzzzz", category: special, toneIndex: 3).isEmpty)
        #expect(cache.display(query: "  ", category: special, toneIndex: 0).snapshot == original.snapshot)
        #expect(!cache.display(query: "", category: "动物与自然", toneIndex: 0).snapshot.isSectioned)
    }

    @Test func flatSnapshotAppliesToneAndUsesExactRenderedHelpText() throws {
        let wave = try #require(EmojiCatalog.allEntries.first { $0.base == "👋" })
        let rocket = try #require(EmojiCatalog.allEntries.first { $0.base == "🚀" })
        let tone = EmojiCatalog.skinTones[3].scalar

        let snapshot = IndexEmojiCollectionSnapshot.flat(entries: [wave, rocket], tone: tone)

        #expect(!snapshot.isSectioned)
        #expect(snapshot.sections.count == 1)
        #expect(snapshot.sections[0].items.map(\.glyph) == ["👋🏽", "🚀"])
        #expect(snapshot.sections[0].items[0].helpText.contains("U+1F3FD"))
    }

    @Test func sectionedSnapshotPreservesCatalogHierarchyOrderAndDuplicates() throws {
        let group = try #require(
            EmojiCatalog.groups.first { $0.name == EmojiCatalog.specialSymbolGroupName }
        )
        let snapshot = IndexEmojiCollectionSnapshot.sectioned(
            sections: group.sections,
            tone: EmojiCatalog.skinTones[1].scalar
        )

        #expect(snapshot.isSectioned)
        #expect(snapshot.sections.count == group.sections.flatMap(\.subsections).count)
        #expect(snapshot.sections.first?.groupTitle == group.sections.first?.name)
        #expect(snapshot.sections.first?.subsectionTitle == group.sections.first?.subsections.first?.name)
        #expect(snapshot.sections.filter(\.startsGroup).count == group.sections.count)
        #expect(snapshot.sections.flatMap(\.items).filter { $0.glyph == "▶" }.count == 2)
        #expect(Set(snapshot.sections.flatMap(\.items).map(\.id)).count == snapshot.sections.flatMap(\.items).count)
        #expect(snapshot.sections.flatMap(\.items).allSatisfy { !$0.helpText.isEmpty })
    }
}
