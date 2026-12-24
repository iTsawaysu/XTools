import Foundation

/// 扁平只读二进制 Emoji 目录（`XEMJ` v2）：
/// - 编译期一次性预计算字符串去重池、NFD 规范分解搜索池、去变体选择符的 canonical key、
///   `totalProducible` 与 `specialSymbolCount`；
/// - 运行时以 `.mappedIfSafe` 只读映射加载，彻底消除 ObjC `PropertyListDecoder` 与 2,166 次
///   运行时 ICU `decomposedStringWithCanonicalMapping`；
/// - 搜索直接在只读连续 UTF-8 搜索池上 `memmem`，不触发额外 NFD 与字符串堆分配。
public enum EmojiBinaryCatalog {
    private static let magic: UInt32 = 0x4A4D_4558 // "XEMJ" (little-endian)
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

    /// 将编译期构建的 `[EmojiGroup]` 编码为连续小端二进制格式。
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

        // 先写占位 header（checksum 在最后回填）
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
        appendUInt32(0) // checksum placeholder at offset 52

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

    /// 零拷贝校验后的只读映射索引：持有 `mmap` `Data`、预计算的元信息、分组/条目列表以及
    /// 搜索池内每条目的字节范围，使运行时搜索完全跳过 NFD 分配与重构。
    package final class MappedCatalog: @unchecked Sendable {
        package let data: Data
        package let totalProducible: Int
        package let specialSymbolCount: Int
        package let groups: [EmojiGroup]
        package let allEntries: [EmojiEntry]
        package let nfdSearchRanges: [(offset: Int, length: Int)]
        package let canonicalKeys: [String]

        package init?(data: Data) {
            guard data.count >= EmojiBinaryCatalog.headerBytes else { return nil }

            let headerAndPayload: (
                totalProducible: Int,
                specialSymbolCount: Int,
                groups: [EmojiGroup],
                allEntries: [EmojiEntry],
                nfdSearchRanges: [(offset: Int, length: Int)],
                canonicalKeys: [String]
            )? = data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return nil }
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

                // 严格溢出处校验各定长表与字节池边界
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

                let stringPoolBase = base.advanced(by: stringPoolOffset).assumingMemoryBound(to: UInt8.self)
                func decodeString(offset: Int, length: Int) -> String? {
                    guard offset >= 0, length >= 0, offset <= stringPoolByteCount, length <= stringPoolByteCount - offset else {
                        return nil
                    }
                    if length == 0 { return "" }
                    let buffer = UnsafeBufferPointer(start: stringPoolBase.advanced(by: offset), count: length)
                    // 严格校验 UTF-8：损坏字节必须返回 nil 触发回退，而非静默替换为 U+FFFD。
                    return String(bytes: buffer, encoding: .utf8)
                }

                // 1. 解码全量扁平条目与 NFD 字节范围、canonical key
                var allEntries: [EmojiEntry] = []
                allEntries.reserveCapacity(entryCount)
                var nfdRanges: [(offset: Int, length: Int)] = []
                nfdRanges.reserveCapacity(entryCount)
                var canonicalKeys: [String] = []
                canonicalKeys.reserveCapacity(entryCount)

                for i in 0..<entryCount {
                    let rec = entryTableStart + i * EmojiBinaryCatalog.entryRecordBytes
                    guard let baseStr = decodeString(offset: Int(readUInt32(at: rec)), length: Int(readUInt32(at: rec + 4))),
                          let nameStr = decodeString(offset: Int(readUInt32(at: rec + 8)), length: Int(readUInt32(at: rec + 12))),
                          let searchStr = decodeString(offset: Int(readUInt32(at: rec + 16)), length: Int(readUInt32(at: rec + 20))),
                          let canonicalStr = decodeString(offset: Int(readUInt32(at: rec + 32)), length: Int(readUInt32(at: rec + 36))) else {
                        return nil
                    }
                    let nfdOff = Int(readUInt32(at: rec + 24))
                    let nfdLen = Int(readUInt32(at: rec + 28))
                    guard nfdOff >= 0, nfdLen >= 0, nfdOff <= searchPoolByteCount, nfdLen <= searchPoolByteCount - nfdOff else {
                        return nil
                    }
                    let flags = readUInt32(at: rec + 40)
                    allEntries.append(EmojiEntry(
                        base: baseStr,
                        name: nameStr,
                        skinToneCapable: (flags & 1) != 0,
                        searchText: searchStr
                    ))
                    nfdRanges.append((offset: searchPoolOffset + nfdOff, length: nfdLen))
                    canonicalKeys.append(canonicalStr)
                }

                // 2. 解码 subsection 条目（仅特殊符号约 190 条）
                var subEntries: [EmojiEntry] = []
                subEntries.reserveCapacity(subsectionEntryCount)
                for i in 0..<subsectionEntryCount {
                    let rec = subsectionEntryTableStart + i * EmojiBinaryCatalog.subsectionEntryRecordBytes
                    guard let baseStr = decodeString(offset: Int(readUInt32(at: rec)), length: Int(readUInt32(at: rec + 4))),
                          let nameStr = decodeString(offset: Int(readUInt32(at: rec + 8)), length: Int(readUInt32(at: rec + 12))),
                          let searchStr = decodeString(offset: Int(readUInt32(at: rec + 16)), length: Int(readUInt32(at: rec + 20))) else {
                        return nil
                    }
                    let flags = readUInt32(at: rec + 24)
                    subEntries.append(EmojiEntry(
                        base: baseStr,
                        name: nameStr,
                        skinToneCapable: (flags & 1) != 0,
                        searchText: searchStr
                    ))
                }

                // 3. 解码 subsections
                var subsections: [EmojiSubsection] = []
                subsections.reserveCapacity(subsectionCount)
                for i in 0..<subsectionCount {
                    let rec = subsectionTableStart + i * EmojiBinaryCatalog.subsectionRecordBytes
                    guard let nameStr = decodeString(offset: Int(readUInt32(at: rec)), length: Int(readUInt32(at: rec + 4))) else {
                        return nil
                    }
                    let start = Int(readUInt32(at: rec + 8))
                    let count = Int(readUInt32(at: rec + 12))
                    guard start >= 0, count >= 0, start <= subsectionEntryCount, count <= subsectionEntryCount - start else {
                        return nil
                    }
                    subsections.append(EmojiSubsection(
                        name: nameStr,
                        entries: Array(subEntries[start..<(start + count)])
                    ))
                }

                // 4. 解码 sections
                var sections: [EmojiSection] = []
                sections.reserveCapacity(sectionCount)
                for i in 0..<sectionCount {
                    let rec = sectionTableStart + i * EmojiBinaryCatalog.sectionRecordBytes
                    guard let nameStr = decodeString(offset: Int(readUInt32(at: rec)), length: Int(readUInt32(at: rec + 4))) else {
                        return nil
                    }
                    let start = Int(readUInt32(at: rec + 8))
                    let count = Int(readUInt32(at: rec + 12))
                    guard start >= 0, count >= 0, start <= subsectionCount, count <= subsectionCount - start else {
                        return nil
                    }
                    sections.append(EmojiSection(
                        name: nameStr,
                        subsections: Array(subsections[start..<(start + count)])
                    ))
                }

                // 5. 解码 groups
                var groups: [EmojiGroup] = []
                groups.reserveCapacity(groupCount)
                for i in 0..<groupCount {
                    let rec = groupTableStart + i * EmojiBinaryCatalog.groupRecordBytes
                    guard let nameStr = decodeString(offset: Int(readUInt32(at: rec)), length: Int(readUInt32(at: rec + 4))) else {
                        return nil
                    }
                    let eStart = Int(readUInt32(at: rec + 8))
                    let eCount = Int(readUInt32(at: rec + 12))
                    let sStart = Int(readUInt32(at: rec + 16))
                    let sCount = Int(readUInt32(at: rec + 20))
                    guard eStart >= 0, eCount >= 0, eStart <= entryCount, eCount <= entryCount - eStart,
                          sStart >= 0, sCount >= 0, sStart <= sectionCount, sCount <= sectionCount - sStart else {
                        return nil
                    }
                    groups.append(EmojiGroup(
                        name: nameStr,
                        entries: Array(allEntries[eStart..<(eStart + eCount)]),
                        sections: sCount == 0 ? [] : Array(sections[sStart..<(sStart + sCount)])
                    ))
                }

                return (
                    totalProducible,
                    specialSymbolCount,
                    groups,
                    allEntries,
                    nfdRanges,
                    canonicalKeys
                )
            }

            guard let decoded = headerAndPayload else { return nil }
            self.data = data
            self.totalProducible = decoded.totalProducible
            self.specialSymbolCount = decoded.specialSymbolCount
            self.groups = decoded.groups
            self.allEntries = decoded.allEntries
            self.nfdSearchRanges = decoded.nfdSearchRanges
            self.canonicalKeys = decoded.canonicalKeys
        }

        /// 在只读映射的预 NFD 连续字节池中执行零拷贝筛选搜索。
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
                    matches.reserveCapacity(min(limit, allEntries.count))
                    let needleBase = needleBytes.baseAddress
                    let needleCount = needleBytes.count

                    for index in allEntries.indices {
                        if canFilter && needleCount > 0 {
                            let span = nfdSearchRanges[index]
                            if span.length < needleCount { continue }
                            if memmem(base.advanced(by: span.offset), span.length, needleBase, needleCount) == nil {
                                continue
                            }
                        }
                        let entry = allEntries[index]
                        guard entry.matches(normalized: trimmed),
                              seen.insert(canonicalKeys[index]).inserted else { continue }
                        guard matches.count < limit else {
                            return EmojiSearchResult(entries: matches, isTruncated: true)
                        }
                        matches.append(entry)
                    }
                    return EmojiSearchResult(entries: matches, isTruncated: false)
                }
            }
        }
    }

    /// 校验覆盖 header（0..<52，含 totalProducible/specialSymbolCount 与各表偏移）及全部载荷（56..<end）。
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
