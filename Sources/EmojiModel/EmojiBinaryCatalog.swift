import Foundation
import os

public enum EmojiBinaryCatalog {
    private static let magic: UInt32 = 0x4A4D_4558
    private static let schemaVersion: UInt32 = 2
    private static let headerBytes = 56
    private static let groupRecordBytes = 24
    private static let sectionRecordBytes = 16
    private static let subsectionRecordBytes = 16
    private static let entryRecordBytes = 44
    private static let subsectionEntryRecordBytes = 28

    private struct StringSlice {
        let offset: UInt32
        let length: UInt32
    }

    private struct StringPoolBuilder {
        var bytes: [UInt8] = []
        private var indexByValue: [String: StringSlice] = [:]

        mutating func intern(_ value: String) -> StringSlice {
            if let existing = indexByValue[value] {
                return existing
            }
            let offset = UInt32(bytes.count)
            bytes.append(contentsOf: value.utf8)
            let length = UInt32(bytes.count) - offset
            let slice = StringSlice(offset: offset, length: length)
            indexByValue[value] = slice
            return slice
        }
    }

    package static func encode(groups: [EmojiGroup]) -> Data {
        var stringPool = StringPoolBuilder()
        var searchPool: [UInt8] = []
        searchPool.reserveCapacity(groups.reduce(0) { $0 + $1.entries.count } * 96)

        var groupRecords: [UInt32] = []
        var sectionRecords: [UInt32] = []
        var subsectionRecords: [UInt32] = []
        var entryRecords: [UInt32] = []
        var subsectionEntryRecords: [UInt32] = []

        var totalProducible: UInt32 = 0
        var specialSymbolCount: UInt32 = 0
        var totalEntryCount: UInt32 = 0
        var totalSectionCount: UInt32 = 0
        var totalSubsectionCount: UInt32 = 0
        var totalSubsectionEntryCount: UInt32 = 0

        let skinToneCount = UInt32(EmojiCatalog.skinTones.count)

        for group in groups {
            let groupName = stringPool.intern(group.name)
            let entryStart = totalEntryCount
            let isSpecial = group.name == EmojiCatalog.specialSymbolGroupName
            if isSpecial {
                specialSymbolCount = UInt32(group.entries.count)
            }

            for entry in group.entries {
                if !isSpecial {
                    totalProducible &+= entry.skinToneCapable ? skinToneCount : 1
                }
                let baseSlice = stringPool.intern(entry.base)
                let nameSlice = stringPool.intern(entry.name)
                let searchSlice = stringPool.intern(entry.searchText)
                let canonicalSlice = stringPool.intern(EmojiCatalog.canonicalGlyphKey(entry.base))

                let nfdText = (entry.searchText + "\u{0}" + entry.base).decomposedStringWithCanonicalMapping
                let nfdOffset = UInt32(searchPool.count)
                searchPool.append(contentsOf: nfdText.utf8)
                let nfdLength = UInt32(searchPool.count) - nfdOffset

                let flags: UInt32 = entry.skinToneCapable ? 1 : 0
                entryRecords.append(contentsOf: [
                    baseSlice.offset, baseSlice.length,
                    nameSlice.offset, nameSlice.length,
                    searchSlice.offset, searchSlice.length,
                    nfdOffset, nfdLength,
                    canonicalSlice.offset, canonicalSlice.length,
                    flags
                ])
                totalEntryCount += 1
            }

            let sectionStart = totalSectionCount
            for section in group.sections {
                let sectionName = stringPool.intern(section.name)
                let subsectionStart = totalSubsectionCount
                for subsection in section.subsections {
                    let subsectionName = stringPool.intern(subsection.name)
                    let subEntryStart = totalSubsectionEntryCount
                    for entry in subsection.entries {
                        let baseSlice = stringPool.intern(entry.base)
                        let nameSlice = stringPool.intern(entry.name)
                        let searchSlice = stringPool.intern(entry.searchText)
                        let flags: UInt32 = entry.skinToneCapable ? 1 : 0
                        subsectionEntryRecords.append(contentsOf: [
                            baseSlice.offset, baseSlice.length,
                            nameSlice.offset, nameSlice.length,
                            searchSlice.offset, searchSlice.length,
                            flags
                        ])
                        totalSubsectionEntryCount += 1
                    }
                    subsectionRecords.append(contentsOf: [
                        subsectionName.offset, subsectionName.length,
                        subEntryStart, UInt32(subsection.entries.count)
                    ])
                    totalSubsectionCount += 1
                }
                sectionRecords.append(contentsOf: [
                    sectionName.offset, sectionName.length,
                    subsectionStart, UInt32(section.subsections.count)
                ])
                totalSectionCount += 1
            }

            groupRecords.append(contentsOf: [
                groupName.offset, groupName.length,
                entryStart, UInt32(group.entries.count),
                sectionStart, UInt32(group.sections.count)
            ])
        }

        let groupTableBytes = Int(groups.count) * groupRecordBytes
        let sectionTableBytes = Int(totalSectionCount) * sectionRecordBytes
        let subsectionTableBytes = Int(totalSubsectionCount) * subsectionRecordBytes
        let entryTableBytes = Int(totalEntryCount) * entryRecordBytes
        let subsectionEntryTableBytes = Int(totalSubsectionEntryCount) * subsectionEntryRecordBytes

        let stringPoolOffset = headerBytes
            + groupTableBytes
            + sectionTableBytes
            + subsectionTableBytes
            + entryTableBytes
            + subsectionEntryTableBytes
        let searchPoolOffset = stringPoolOffset + stringPool.bytes.count
        let totalSize = searchPoolOffset + searchPool.count

        var payload = Data()
        payload.reserveCapacity(totalSize)

        func appendUInt32(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { payload.append(contentsOf: $0) }
        }

        appendUInt32(magic)
        appendUInt32(schemaVersion)
        appendUInt32(totalProducible)
        appendUInt32(specialSymbolCount)
        appendUInt32(UInt32(groups.count))
        appendUInt32(totalEntryCount)
        appendUInt32(totalSectionCount)
        appendUInt32(totalSubsectionCount)
        appendUInt32(totalSubsectionEntryCount)
        appendUInt32(UInt32(stringPoolOffset))
        appendUInt32(UInt32(stringPool.bytes.count))
        appendUInt32(UInt32(searchPoolOffset))
        appendUInt32(UInt32(searchPool.count))
        appendUInt32(0)

        for word in groupRecords { appendUInt32(word) }
        for word in sectionRecords { appendUInt32(word) }
        for word in subsectionRecords { appendUInt32(word) }
        for word in entryRecords { appendUInt32(word) }
        for word in subsectionEntryRecords { appendUInt32(word) }
        payload.append(contentsOf: stringPool.bytes)
        payload.append(contentsOf: searchPool)

        let checksum = fnv1a32HeaderAndPayload(payload)
        var leChecksum = checksum.littleEndian
        withUnsafeBytes(of: &leChecksum) { bytes in
            payload.replaceSubrange(52..<56, with: bytes)
        }
        return payload
    }

    /// True zero-copy lazy mmap catalog: O(1) initialization with ZERO eager String allocations!
    package final class MappedCatalog: @unchecked Sendable {
        package let data: Data
        package let totalProducible: Int
        package let specialSymbolCount: Int
        package let groupCount: Int
        package let entryCount: Int

        private let sectionCount: Int
        private let subsectionCount: Int
        private let subsectionEntryCount: Int
        private let groupTableStart: Int
        private let sectionTableStart: Int
        private let subsectionTableStart: Int
        private let entryTableStart: Int
        private let subsectionEntryTableStart: Int
        private let stringPoolOffset: Int
        private let stringPoolByteCount: Int
        private let searchPoolOffset: Int
        private let searchPoolByteCount: Int

        private struct MaterializedCache {
            var allEntries: [EmojiEntry]?
            var groups: [EmojiGroup]?
        }
        private let cache = OSAllocatedUnfairLock(initialState: MaterializedCache())

        package init?(data: Data) {
            guard data.count >= EmojiBinaryCatalog.headerBytes else { return nil }

            let header: (
                totalProducible: Int,
                specialSymbolCount: Int,
                groupCount: Int,
                entryCount: Int,
                sectionCount: Int,
                subsectionCount: Int,
                subsectionEntryCount: Int,
                groupTableStart: Int,
                sectionTableStart: Int,
                subsectionTableStart: Int,
                entryTableStart: Int,
                subsectionEntryTableStart: Int,
                stringPoolOffset: Int,
                stringPoolByteCount: Int,
                searchPoolOffset: Int,
                searchPoolByteCount: Int
            )? = data.withUnsafeBytes { raw in
                guard raw.baseAddress != nil else { return nil }
                let totalBytes = raw.count

                func readUInt32(at byteOffset: Int) -> UInt32 {
                    UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: byteOffset, as: UInt32.self))
                }

                guard readUInt32(at: 0) == EmojiBinaryCatalog.magic,
                      readUInt32(at: 4) == EmojiBinaryCatalog.schemaVersion else {
                    return nil
                }

                let totalProducible = Int(readUInt32(at: 8))
                let specialSymbolCount = Int(readUInt32(at: 12))
                let groupCount = Int(readUInt32(at: 16))
                let entryCount = Int(readUInt32(at: 20))
                let sectionCount = Int(readUInt32(at: 24))
                let subsectionCount = Int(readUInt32(at: 28))
                let subsectionEntryCount = Int(readUInt32(at: 32))
                let stringPoolOffset = Int(readUInt32(at: 36))
                let stringPoolByteCount = Int(readUInt32(at: 40))
                let searchPoolOffset = Int(readUInt32(at: 44))
                let searchPoolByteCount = Int(readUInt32(at: 48))
                let expectedChecksum = readUInt32(at: 52)

                guard groupCount > 0, entryCount > 0 else { return nil }

                let (gBytes, gOv) = groupCount.multipliedReportingOverflow(by: EmojiBinaryCatalog.groupRecordBytes)
                let (sBytes, sOv) = sectionCount.multipliedReportingOverflow(by: EmojiBinaryCatalog.sectionRecordBytes)
                let (ssBytes, ssOv) = subsectionCount.multipliedReportingOverflow(by: EmojiBinaryCatalog.subsectionRecordBytes)
                let (eBytes, eOv) = entryCount.multipliedReportingOverflow(by: EmojiBinaryCatalog.entryRecordBytes)
                let (seBytes, seOv) = subsectionEntryCount.multipliedReportingOverflow(by: EmojiBinaryCatalog.subsectionEntryRecordBytes)
                guard !gOv, !sOv, !ssOv, !eOv, !seOv else { return nil }

                let groupTableStart = EmojiBinaryCatalog.headerBytes
                let sectionTableStart = groupTableStart + gBytes
                let subsectionTableStart = sectionTableStart + sBytes
                let entryTableStart = subsectionTableStart + ssBytes
                let subsectionEntryTableStart = entryTableStart + eBytes
                let expectedStringPoolOffset = subsectionEntryTableStart + seBytes

                guard stringPoolOffset == expectedStringPoolOffset,
                      stringPoolOffset <= totalBytes,
                      stringPoolByteCount <= totalBytes - stringPoolOffset,
                      searchPoolOffset == stringPoolOffset + stringPoolByteCount,
                      searchPoolByteCount <= totalBytes - searchPoolOffset,
                      searchPoolOffset + searchPoolByteCount == totalBytes else {
                    return nil
                }

                guard EmojiBinaryCatalog.fnv1a32HeaderAndPayload(raw) == expectedChecksum else {
                    return nil
                }

                return (
                    totalProducible, specialSymbolCount, groupCount, entryCount,
                    sectionCount, subsectionCount, subsectionEntryCount,
                    groupTableStart, sectionTableStart, subsectionTableStart,
                    entryTableStart, subsectionEntryTableStart,
                    stringPoolOffset, stringPoolByteCount,
                    searchPoolOffset, searchPoolByteCount
                )
            }

            guard let h = header else { return nil }
            self.data = data
            self.totalProducible = h.totalProducible
            self.specialSymbolCount = h.specialSymbolCount
            self.groupCount = h.groupCount
            self.entryCount = h.entryCount
            self.sectionCount = h.sectionCount
            self.subsectionCount = h.subsectionCount
            self.subsectionEntryCount = h.subsectionEntryCount
            self.groupTableStart = h.groupTableStart
            self.sectionTableStart = h.sectionTableStart
            self.subsectionTableStart = h.subsectionTableStart
            self.entryTableStart = h.entryTableStart
            self.subsectionEntryTableStart = h.subsectionEntryTableStart
            self.stringPoolOffset = h.stringPoolOffset
            self.stringPoolByteCount = h.stringPoolByteCount
            self.searchPoolOffset = h.searchPoolOffset
            self.searchPoolByteCount = h.searchPoolByteCount
        }

        // MARK: - O(1) Zero-Copy Random Access

        package func groupName(at index: Int) -> String {
            guard index >= 0 && index < groupCount else { return "" }
            return data.withUnsafeBytes { raw in
                let rec = groupTableStart + index * EmojiBinaryCatalog.groupRecordBytes
                let off = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: rec, as: UInt32.self)))
                let len = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: rec + 4, as: UInt32.self)))
                return decodeString(raw: raw, offset: off, length: len) ?? ""
            }
        }

        package func groupEntryRange(at index: Int) -> Range<Int> {
            guard index >= 0 && index < groupCount else { return 0..<0 }
            return data.withUnsafeBytes { raw in
                let rec = groupTableStart + index * EmojiBinaryCatalog.groupRecordBytes
                let start = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: rec + 8, as: UInt32.self)))
                let count = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: rec + 12, as: UInt32.self)))
                guard start >= 0, count >= 0, start + count <= entryCount else { return 0..<0 }
                return start..<(start + count)
            }
        }

        /// Decodes ONLY the section tree for a single group (e.g., "特殊符号") without materializing all 2,166 entries.
        package func groupSections(at index: Int) -> [EmojiSection] {
            guard index >= 0 && index < groupCount else { return [] }
            return data.withUnsafeBytes { raw in
                func readU32(_ off: Int) -> Int {
                    Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)))
                }
                let gRec = groupTableStart + index * EmojiBinaryCatalog.groupRecordBytes
                let sStart = readU32(gRec + 16)
                let sCount = readU32(gRec + 20)
                guard sCount > 0, sStart >= 0, sStart + sCount <= sectionCount else { return [] }

                var sections: [EmojiSection] = []
                sections.reserveCapacity(sCount)
                for si in sStart..<(sStart + sCount) {
                    let sRec = sectionTableStart + si * EmojiBinaryCatalog.sectionRecordBytes
                    let sName = decodeString(raw: raw, offset: readU32(sRec), length: readU32(sRec + 4)) ?? ""
                    let subStart = readU32(sRec + 8)
                    let subCount = readU32(sRec + 12)
                    var subsections: [EmojiSubsection] = []
                    if subCount > 0, subStart >= 0, subStart + subCount <= subsectionCount {
                        subsections.reserveCapacity(subCount)
                        for ssi in subStart..<(subStart + subCount) {
                            let ssRec = subsectionTableStart + ssi * EmojiBinaryCatalog.subsectionRecordBytes
                            let ssName = decodeString(raw: raw, offset: readU32(ssRec), length: readU32(ssRec + 4)) ?? ""
                            let seStart = readU32(ssRec + 8)
                            let seCount = readU32(ssRec + 12)
                            var subEntries: [EmojiEntry] = []
                            if seCount > 0, seStart >= 0, seStart + seCount <= subsectionEntryCount {
                                subEntries.reserveCapacity(seCount)
                                for sei in seStart..<(seStart + seCount) {
                                    let seRec = subsectionEntryTableStart + sei * EmojiBinaryCatalog.subsectionEntryRecordBytes
                                    guard let b = decodeString(raw: raw, offset: readU32(seRec), length: readU32(seRec + 4)),
                                          let n = decodeString(raw: raw, offset: readU32(seRec + 8), length: readU32(seRec + 12)),
                                          let s = decodeString(raw: raw, offset: readU32(seRec + 16), length: readU32(seRec + 20)) else {
                                        continue
                                    }
                                    let flags = readU32(seRec + 24)
                                    subEntries.append(EmojiEntry(base: b, name: n, skinToneCapable: (flags & 1) != 0, searchText: s))
                                }
                            }
                            subsections.append(EmojiSubsection(name: ssName, entries: subEntries))
                        }
                    }
                    sections.append(EmojiSection(name: sName, subsections: subsections))
                }
                return sections
            }
        }

        package func entry(at index: Int) -> EmojiEntry? {
            guard index >= 0 && index < entryCount else { return nil }
            return data.withUnsafeBytes { raw in
                decodeEntry(raw: raw, index: index)
            }
        }

        package var allEntries: [EmojiEntry] {
            if let existing = cache.withLock({ $0.allEntries }) {
                return existing
            }
            let built = materializeAllEntries()
            return cache.withLock { state in
                if let existing = state.allEntries { return existing }
                state.allEntries = built
                return built
            }
        }

        package var groups: [EmojiGroup] {
            if let existing = cache.withLock({ $0.groups }) {
                return existing
            }
            let entries = allEntries
            let built = materializeGroups(allEntries: entries)
            return cache.withLock { state in
                if let existing = state.groups { return existing }
                state.groups = built
                return built
            }
        }

        package func search(normalizedQuery trimmed: String, limit: Int) -> EmojiSearchResult {
            guard !trimmed.isEmpty, limit > 0 else {
                return EmojiSearchResult(entries: [], isTruncated: false)
            }
            var needle = trimmed.decomposedStringWithCanonicalMapping
            let canFilter = needle.unicodeScalars.allSatisfy { $0.properties.canonicalCombiningClass == .notReordered }
            return needle.withUTF8 { needleBytes in
                data.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else {
                        return EmojiSearchResult(entries: [], isTruncated: false)
                    }
                    var matches: [EmojiEntry] = []
                    var seen = Set<String>()
                    matches.reserveCapacity(min(limit, 64))
                    let needleBase = needleBytes.baseAddress
                    let needleCount = needleBytes.count

                    for i in 0..<entryCount {
                        let rec = entryTableStart + i * EmojiBinaryCatalog.entryRecordBytes
                        if canFilter && needleCount > 0 {
                            let nfdOff = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: rec + 24, as: UInt32.self)))
                            let nfdLen = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: rec + 28, as: UInt32.self)))
                            if nfdLen < needleCount || nfdOff + nfdLen > searchPoolByteCount { continue }
                            if memmem(base.advanced(by: searchPoolOffset + nfdOff), nfdLen, needleBase, needleCount) == nil {
                                continue
                            }
                        }
                        guard let entry = decodeEntry(raw: raw, index: i),
                              entry.matches(normalized: trimmed) else { continue }
                        let canonOff = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: rec + 32, as: UInt32.self)))
                        let canonLen = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: rec + 36, as: UInt32.self)))
                        let canonKey = decodeString(raw: raw, offset: canonOff, length: canonLen) ?? entry.base
                        guard seen.insert(canonKey).inserted else { continue }
                        guard matches.count < limit else {
                            return EmojiSearchResult(entries: matches, isTruncated: true)
                        }
                        matches.append(entry)
                    }
                    return EmojiSearchResult(entries: matches, isTruncated: false)
                }
            }
        }

        private func decodeString(raw: UnsafeRawBufferPointer, offset: Int, length: Int) -> String? {
            guard let base = raw.baseAddress,
                  offset >= 0, length >= 0,
                  offset <= stringPoolByteCount,
                  length <= stringPoolByteCount - offset else {
                return nil
            }
            if length == 0 { return "" }
            let ptr = base.advanced(by: stringPoolOffset + offset).assumingMemoryBound(to: UInt8.self)
            return String(decoding: UnsafeBufferPointer(start: ptr, count: length), as: UTF8.self)
        }

        private func decodeEntry(raw: UnsafeRawBufferPointer, index: Int) -> EmojiEntry? {
            let rec = entryTableStart + index * EmojiBinaryCatalog.entryRecordBytes
            let bOff = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: rec, as: UInt32.self)))
            let bLen = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: rec + 4, as: UInt32.self)))
            let nOff = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: rec + 8, as: UInt32.self)))
            let nLen = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: rec + 12, as: UInt32.self)))
            let sOff = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: rec + 16, as: UInt32.self)))
            let sLen = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: rec + 20, as: UInt32.self)))
            let flags = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: rec + 40, as: UInt32.self))
            guard let baseStr = decodeString(raw: raw, offset: bOff, length: bLen),
                  let nameStr = decodeString(raw: raw, offset: nOff, length: nLen),
                  let searchStr = decodeString(raw: raw, offset: sOff, length: sLen) else {
                return nil
            }
            return EmojiEntry(base: baseStr, name: nameStr, skinToneCapable: (flags & 1) != 0, searchText: searchStr)
        }

        private func materializeAllEntries() -> [EmojiEntry] {
            data.withUnsafeBytes { raw in
                var list: [EmojiEntry] = []
                list.reserveCapacity(entryCount)
                for i in 0..<entryCount {
                    if let entry = decodeEntry(raw: raw, index: i) {
                        list.append(entry)
                    }
                }
                return list
            }
        }

        private func materializeGroups(allEntries: [EmojiEntry]) -> [EmojiGroup] {
            data.withUnsafeBytes { raw in
                func readU32(_ off: Int) -> Int {
                    Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)))
                }

                var subEntries: [EmojiEntry] = []
                subEntries.reserveCapacity(subsectionEntryCount)
                for i in 0..<subsectionEntryCount {
                    let rec = subsectionEntryTableStart + i * EmojiBinaryCatalog.subsectionEntryRecordBytes
                    guard let b = decodeString(raw: raw, offset: readU32(rec), length: readU32(rec + 4)),
                          let n = decodeString(raw: raw, offset: readU32(rec + 8), length: readU32(rec + 12)),
                          let s = decodeString(raw: raw, offset: readU32(rec + 16), length: readU32(rec + 20)) else {
                        continue
                    }
                    let flags = readU32(rec + 24)
                    subEntries.append(EmojiEntry(base: b, name: n, skinToneCapable: (flags & 1) != 0, searchText: s))
                }

                var subsections: [EmojiSubsection] = []
                subsections.reserveCapacity(subsectionCount)
                for i in 0..<subsectionCount {
                    let rec = subsectionTableStart + i * EmojiBinaryCatalog.subsectionRecordBytes
                    let name = decodeString(raw: raw, offset: readU32(rec), length: readU32(rec + 4)) ?? ""
                    let start = readU32(rec + 8)
                    let count = readU32(rec + 12)
                    let slice = (start >= 0 && count >= 0 && start + count <= subEntries.count)
                        ? Array(subEntries[start..<(start + count)]) : []
                    subsections.append(EmojiSubsection(name: name, entries: slice))
                }

                var sections: [EmojiSection] = []
                sections.reserveCapacity(sectionCount)
                for i in 0..<sectionCount {
                    let rec = sectionTableStart + i * EmojiBinaryCatalog.sectionRecordBytes
                    let name = decodeString(raw: raw, offset: readU32(rec), length: readU32(rec + 4)) ?? ""
                    let start = readU32(rec + 8)
                    let count = readU32(rec + 12)
                    let slice = (start >= 0 && count >= 0 && start + count <= subsections.count)
                        ? Array(subsections[start..<(start + count)]) : []
                    sections.append(EmojiSection(name: name, subsections: slice))
                }

                var groups: [EmojiGroup] = []
                groups.reserveCapacity(groupCount)
                for i in 0..<groupCount {
                    let rec = groupTableStart + i * EmojiBinaryCatalog.groupRecordBytes
                    let name = decodeString(raw: raw, offset: readU32(rec), length: readU32(rec + 4)) ?? ""
                    let eStart = readU32(rec + 8)
                    let eCount = readU32(rec + 12)
                    let sStart = readU32(rec + 16)
                    let sCount = readU32(rec + 20)
                    let eSlice = (eStart >= 0 && eCount >= 0 && eStart + eCount <= allEntries.count)
                        ? Array(allEntries[eStart..<(eStart + eCount)]) : []
                    let sSlice = (sCount > 0 && sStart >= 0 && sStart + sCount <= sections.count)
                        ? Array(sections[sStart..<(sStart + sCount)]) : []
                    groups.append(EmojiGroup(name: name, entries: eSlice, sections: sSlice))
                }
                return groups
            }
        }
    }

    private static func fnv1a32HeaderAndPayload(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw in
            fnv1a32HeaderAndPayload(raw)
        }
    }

    private static func fnv1a32HeaderAndPayload(_ raw: UnsafeRawBufferPointer) -> UInt32 {
        var hash: UInt32 = 0x811C_9DC5
        let bytes = raw.bindMemory(to: UInt8.self)
        let count = bytes.count
        var i = 0
        while i < 52 && i < count {
            hash ^= UInt32(bytes[i])
            hash &*= 0x0100_0193
            i += 1
        }
        i = headerBytes
        while i < count {
            hash ^= UInt32(bytes[i])
            hash &*= 0x0100_0193
            i += 1
        }
        return hash
    }
}
