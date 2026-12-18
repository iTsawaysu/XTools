import Foundation

/// The compression rounds follow the published RIPEMD-160 specification and
/// are protected by standard vectors.
public enum RIPEMD160 {
    /// 零整份输入拷贝、零每块堆分配、展开 5 组 16 轮内联位运算（零闭包间接分发）。
    public static func hash(_ bytes: [UInt8]) -> [UInt8] {
        var h0: UInt32 = 0x67452301
        var h1: UInt32 = 0xEFCDAB89
        var h2: UInt32 = 0x98BADCFE
        var h3: UInt32 = 0x10325476
        var h4: UInt32 = 0xC3D2E1F0

        let totalBytes = bytes.count
        let fullBlocksEnd = totalBytes & ~63

        bytes.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            var offset = 0
            while offset < fullBlocksEnd {
                compressBlock(base.advanced(by: offset), h0: &h0, h1: &h1, h2: &h2, h3: &h3, h4: &h4)
                offset += 64
            }
        }

        // 仅对尾部剩余 <64 字节构造 1 或 2 个栈上填充块，避免拷贝整份输入。
        let rem = totalBytes - fullBlocksEnd
        let padLength = rem < 56 ? 64 : 128
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: padLength) { tail in
            tail.initialize(repeating: 0)
            if rem > 0 {
                bytes.withUnsafeBufferPointer { buf in
                    if let src = buf.baseAddress, let dst = tail.baseAddress {
                        dst.update(from: src.advanced(by: fullBlocksEnd), count: rem)
                    }
                }
            }
            tail[rem] = 0x80
            let msgBitLen = UInt64(totalBytes) &* 8
            let lenOffset = padLength - 8
            for i in 0..<8 {
                tail[lenOffset + i] = UInt8(truncatingIfNeeded: msgBitLen >> (i * 8))
            }
            if let base = tail.baseAddress {
                compressBlock(base, h0: &h0, h1: &h1, h2: &h2, h3: &h3, h4: &h4)
                if padLength == 128 {
                    compressBlock(base.advanced(by: 64), h0: &h0, h1: &h1, h2: &h2, h3: &h3, h4: &h4)
                }
            }
        }

        var result = [UInt8](repeating: 0, count: 20)
        let words = (h0, h1, h2, h3, h4)
        let list = [words.0, words.1, words.2, words.3, words.4]
        for i in 0..<5 {
            let h = list[i]
            let idx = i * 4
            result[idx] = UInt8(truncatingIfNeeded: h)
            result[idx + 1] = UInt8(truncatingIfNeeded: h >> 8)
            result[idx + 2] = UInt8(truncatingIfNeeded: h >> 16)
            result[idx + 3] = UInt8(truncatingIfNeeded: h >> 24)
        }
        return result
    }

    @inline(__always)
    private static func loadLE32(_ ptr: UnsafePointer<UInt8>, _ wordIndex: Int) -> UInt32 {
        let o = wordIndex << 2
        return UInt32(ptr[o])
            | (UInt32(ptr[o + 1]) << 8)
            | (UInt32(ptr[o + 2]) << 16)
            | (UInt32(ptr[o + 3]) << 24)
    }

    private static func compressBlock(
        _ ptr: UnsafePointer<UInt8>,
        h0: inout UInt32,
        h1: inout UInt32,
        h2: inout UInt32,
        h3: inout UInt32,
        h4: inout UInt32
    ) {
        var words: (
            UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32,
            UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32
        ) = (
            loadLE32(ptr, 0), loadLE32(ptr, 1), loadLE32(ptr, 2), loadLE32(ptr, 3),
            loadLE32(ptr, 4), loadLE32(ptr, 5), loadLE32(ptr, 6), loadLE32(ptr, 7),
            loadLE32(ptr, 8), loadLE32(ptr, 9), loadLE32(ptr, 10), loadLE32(ptr, 11),
            loadLE32(ptr, 12), loadLE32(ptr, 13), loadLE32(ptr, 14), loadLE32(ptr, 15)
        )

        var al = h0, bl = h1, cl = h2, dl = h3, el = h4
        var ar = h0, br = h1, cr = h2, dr = h3, er = h4

        withUnsafePointer(to: &words) { tuplePtr in
            tuplePtr.withMemoryRebound(to: UInt32.self, capacity: 16) { x in
                r_left.withUnsafeBufferPointer { rl in
                    s_left.withUnsafeBufferPointer { sl in
                        for j in 0..<16 {
                            let t = rotl(al &+ (bl ^ cl ^ dl) &+ x[rl[j]], sl[j]) &+ el
                            al = el; el = dl; dl = rotl(cl, 10); cl = bl; bl = t
                        }
                        for j in 16..<32 {
                            let t = rotl(al &+ ((bl & cl) | (~bl & dl)) &+ x[rl[j]] &+ 0x5A827999, sl[j]) &+ el
                            al = el; el = dl; dl = rotl(cl, 10); cl = bl; bl = t
                        }
                        for j in 32..<48 {
                            let t = rotl(al &+ ((bl | ~cl) ^ dl) &+ x[rl[j]] &+ 0x6ED9EBA1, sl[j]) &+ el
                            al = el; el = dl; dl = rotl(cl, 10); cl = bl; bl = t
                        }
                        for j in 48..<64 {
                            let t = rotl(al &+ ((bl & dl) | (cl & ~dl)) &+ x[rl[j]] &+ 0x8F1BBCDC, sl[j]) &+ el
                            al = el; el = dl; dl = rotl(cl, 10); cl = bl; bl = t
                        }
                        for j in 64..<80 {
                            let t = rotl(al &+ (bl ^ (cl | ~dl)) &+ x[rl[j]] &+ 0xA953FD4E, sl[j]) &+ el
                            al = el; el = dl; dl = rotl(cl, 10); cl = bl; bl = t
                        }
                    }
                }
                r_right.withUnsafeBufferPointer { rr in
                    s_right.withUnsafeBufferPointer { sr in
                        for j in 0..<16 {
                            let t = rotl(ar &+ (br ^ (cr | ~dr)) &+ x[rr[j]] &+ 0x50A28BE6, sr[j]) &+ er
                            ar = er; er = dr; dr = rotl(cr, 10); cr = br; br = t
                        }
                        for j in 16..<32 {
                            let t = rotl(ar &+ ((br & dr) | (cr & ~dr)) &+ x[rr[j]] &+ 0x5C4DD124, sr[j]) &+ er
                            ar = er; er = dr; dr = rotl(cr, 10); cr = br; br = t
                        }
                        for j in 32..<48 {
                            let t = rotl(ar &+ ((br | ~cr) ^ dr) &+ x[rr[j]] &+ 0x6D703EF3, sr[j]) &+ er
                            ar = er; er = dr; dr = rotl(cr, 10); cr = br; br = t
                        }
                        for j in 48..<64 {
                            let t = rotl(ar &+ ((br & cr) | (~br & dr)) &+ x[rr[j]] &+ 0x7A6D76E9, sr[j]) &+ er
                            ar = er; er = dr; dr = rotl(cr, 10); cr = br; br = t
                        }
                        for j in 64..<80 {
                            let t = rotl(ar &+ (br ^ cr ^ dr) &+ x[rr[j]], sr[j]) &+ er
                            ar = er; er = dr; dr = rotl(cr, 10); cr = br; br = t
                        }
                    }
                }
            }
        }

        let t = h1 &+ cl &+ dr
        h1 = h2 &+ dl &+ er
        h2 = h3 &+ el &+ ar
        h3 = h4 &+ al &+ br
        h4 = h0 &+ bl &+ cr
        h0 = t
    }

    @inline(__always)
    private static func rotl(_ x: UInt32, _ n: Int) -> UInt32 {
        (x << n) | (x >> (32 - n))
    }

    private static let r_left = [
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
        7, 4, 13, 1, 10, 6, 15, 3, 12, 0, 9, 5, 2, 14, 11, 8,
        3, 10, 14, 4, 9, 15, 8, 1, 2, 7, 0, 6, 13, 11, 5, 12,
        1, 9, 11, 10, 0, 8, 12, 4, 13, 3, 7, 15, 14, 5, 6, 2,
        4, 0, 5, 9, 7, 12, 2, 10, 14, 1, 3, 8, 11, 6, 15, 13
    ]

    private static let r_right = [
        5, 14, 7, 0, 9, 2, 11, 4, 13, 6, 15, 8, 1, 10, 3, 12,
        6, 11, 3, 7, 0, 13, 5, 10, 14, 15, 8, 12, 4, 9, 1, 2,
        15, 5, 1, 3, 7, 14, 6, 9, 11, 8, 12, 2, 10, 0, 4, 13,
        8, 6, 4, 1, 3, 11, 15, 0, 5, 12, 2, 13, 9, 7, 10, 14,
        12, 15, 10, 4, 1, 5, 8, 7, 6, 2, 13, 14, 0, 3, 9, 11
    ]

    private static let s_left = [
        11, 14, 15, 12, 5, 8, 7, 9, 11, 13, 14, 15, 6, 7, 9, 8,
        7, 6, 8, 13, 11, 9, 7, 15, 7, 12, 15, 9, 11, 7, 13, 12,
        11, 13, 6, 7, 14, 9, 13, 15, 14, 8, 13, 6, 5, 12, 7, 5,
        11, 12, 14, 15, 14, 15, 9, 8, 9, 14, 5, 6, 8, 6, 5, 12,
        9, 15, 5, 11, 6, 8, 13, 12, 5, 12, 13, 14, 11, 8, 5, 6
    ]

    private static let s_right = [
        8, 9, 9, 11, 13, 15, 15, 5, 7, 7, 8, 11, 14, 14, 12, 6,
        9, 13, 15, 7, 12, 8, 9, 11, 7, 7, 12, 7, 6, 15, 13, 11,
        9, 7, 15, 11, 8, 6, 6, 14, 12, 13, 5, 14, 13, 13, 7, 5,
        15, 5, 8, 11, 14, 14, 6, 14, 6, 9, 12, 9, 12, 5, 15, 8,
        8, 5, 12, 9, 12, 5, 14, 6, 8, 13, 6, 5, 15, 13, 11, 11
    ]
}
