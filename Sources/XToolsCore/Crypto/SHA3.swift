import CryptoKit

/// FIPS 202 SHA3-512，兼容 macOS 14 及 Xcode 16。
public enum SHA3_512 {
    /// rate = 1600 - 2*512 = 576 位 = 72 字节；输出 64 字节。
    private static let rateBytes = 72
    private static let digestLength = 64

    public static func hash(_ bytes: [UInt8]) -> [UInt8] {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            return Array(CryptoKit.SHA3_512.hash(data: bytes))
        }
        #endif
        return hashInSwift(bytes)
    }

    static func hashInSwift(_ bytes: [UInt8]) -> [UInt8] {
        // 25-lane 寄存器标量展开（a00..a24 对应 state[x + 5*y]），消除 24 轮数组越界检查与 % 5 除法。
        var a00: UInt64 = 0, a01: UInt64 = 0, a02: UInt64 = 0, a03: UInt64 = 0, a04: UInt64 = 0
        var a05: UInt64 = 0, a06: UInt64 = 0, a07: UInt64 = 0, a08: UInt64 = 0, a09: UInt64 = 0
        var a10: UInt64 = 0, a11: UInt64 = 0, a12: UInt64 = 0, a13: UInt64 = 0, a14: UInt64 = 0
        var a15: UInt64 = 0, a16: UInt64 = 0, a17: UInt64 = 0, a18: UInt64 = 0, a19: UInt64 = 0
        var a20: UInt64 = 0, a21: UInt64 = 0, a22: UInt64 = 0, a23: UInt64 = 0, a24: UInt64 = 0

        @inline(__always)
        func permute() {
            for round in 0..<24 {
                // θ
                let c0 = a00 ^ a05 ^ a10 ^ a15 ^ a20
                let c1 = a01 ^ a06 ^ a11 ^ a16 ^ a21
                let c2 = a02 ^ a07 ^ a12 ^ a17 ^ a22
                let c3 = a03 ^ a08 ^ a13 ^ a18 ^ a23
                let c4 = a04 ^ a09 ^ a14 ^ a19 ^ a24

                let d0 = c4 ^ ((c1 &<< 1) | (c1 &>> 63))
                let d1 = c0 ^ ((c2 &<< 1) | (c2 &>> 63))
                let d2 = c1 ^ ((c3 &<< 1) | (c3 &>> 63))
                let d3 = c2 ^ ((c4 &<< 1) | (c4 &>> 63))
                let d4 = c3 ^ ((c0 &<< 1) | (c0 &>> 63))

                a00 ^= d0; a05 ^= d0; a10 ^= d0; a15 ^= d0; a20 ^= d0
                a01 ^= d1; a06 ^= d1; a11 ^= d1; a16 ^= d1; a21 ^= d1
                a02 ^= d2; a07 ^= d2; a12 ^= d2; a17 ^= d2; a22 ^= d2
                a03 ^= d3; a08 ^= d3; a13 ^= d3; a18 ^= d3; a23 ^= d3
                a04 ^= d4; a09 ^= d4; a14 ^= d4; a19 ^= d4; a24 ^= d4

                // ρ + π：B[y + 5 * ((2x + 3y) % 5)] = rotl(A[x + 5y], r[x + 5y])
                let b00 = a00
                let b10 = (a01 &<< 1) | (a01 &>> 63)
                let b20 = (a02 &<< 62) | (a02 &>> 2)
                let b05 = (a03 &<< 28) | (a03 &>> 36)
                let b15 = (a04 &<< 27) | (a04 &>> 37)

                let b16 = (a05 &<< 36) | (a05 &>> 28)
                let b01 = (a06 &<< 44) | (a06 &>> 20)
                let b11 = (a07 &<< 6) | (a07 &>> 58)
                let b21 = (a08 &<< 55) | (a08 &>> 9)
                let b06 = (a09 &<< 20) | (a09 &>> 44)

                let b07 = (a10 &<< 3) | (a10 &>> 61)
                let b17 = (a11 &<< 10) | (a11 &>> 54)
                let b02 = (a12 &<< 43) | (a12 &>> 21)
                let b12 = (a13 &<< 25) | (a13 &>> 39)
                let b22 = (a14 &<< 39) | (a14 &>> 25)

                let b23 = (a15 &<< 41) | (a15 &>> 23)
                let b08 = (a16 &<< 45) | (a16 &>> 19)
                let b18 = (a17 &<< 15) | (a17 &>> 49)
                let b03 = (a18 &<< 21) | (a18 &>> 43)
                let b13 = (a19 &<< 8) | (a19 &>> 56)

                let b14 = (a20 &<< 18) | (a20 &>> 46)
                let b24 = (a21 &<< 2) | (a21 &>> 62)
                let b09 = (a22 &<< 61) | (a22 &>> 3)
                let b19 = (a23 &<< 56) | (a23 &>> 8)
                let b04 = (a24 &<< 14) | (a24 &>> 50)

                // χ + ι
                a00 = b00 ^ (~b01 & b02) ^ roundConstants[round]
                a01 = b01 ^ (~b02 & b03)
                a02 = b02 ^ (~b03 & b04)
                a03 = b03 ^ (~b04 & b00)
                a04 = b04 ^ (~b00 & b01)

                a05 = b05 ^ (~b06 & b07)
                a06 = b06 ^ (~b07 & b08)
                a07 = b07 ^ (~b08 & b09)
                a08 = b08 ^ (~b09 & b05)
                a09 = b09 ^ (~b05 & b06)

                a10 = b10 ^ (~b11 & b12)
                a11 = b11 ^ (~b12 & b13)
                a12 = b12 ^ (~b13 & b14)
                a13 = b13 ^ (~b14 & b10)
                a14 = b14 ^ (~b10 & b11)

                a15 = b15 ^ (~b16 & b17)
                a16 = b16 ^ (~b17 & b18)
                a17 = b17 ^ (~b18 & b19)
                a18 = b18 ^ (~b19 & b15)
                a19 = b19 ^ (~b15 & b16)

                a20 = b20 ^ (~b21 & b22)
                a21 = b21 ^ (~b22 & b23)
                a22 = b22 ^ (~b23 & b24)
                a23 = b23 ^ (~b24 & b20)
                a24 = b24 ^ (~b20 & b21)
            }
        }

        let total = bytes.count
        var offset = 0
        bytes.withUnsafeBytes { raw in
            while total - offset >= rateBytes {
                a00 ^= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                a01 ^= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 8, as: UInt64.self))
                a02 ^= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 16, as: UInt64.self))
                a03 ^= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 24, as: UInt64.self))
                a04 ^= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 32, as: UInt64.self))
                a05 ^= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 40, as: UInt64.self))
                a06 ^= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 48, as: UInt64.self))
                a07 ^= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 56, as: UInt64.self))
                a08 ^= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 64, as: UInt64.self))
                permute()
                offset += rateBytes
            }
        }

        // 最后一个不满块补 pad10*1：消息后跟 0x06，末字节再按位或 0x80。
        let remainder = total - offset
        var finalBlock = [UInt8](repeating: 0, count: rateBytes)
        if remainder > 0 {
            finalBlock[0..<remainder] = bytes[offset...]
        }
        finalBlock[remainder] = 0x06
        finalBlock[rateBytes - 1] |= 0x80
        finalBlock.withUnsafeBytes { raw in
            a00 ^= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt64.self))
            a01 ^= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self))
            a02 ^= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 16, as: UInt64.self))
            a03 ^= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 24, as: UInt64.self))
            a04 ^= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 32, as: UInt64.self))
            a05 ^= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 40, as: UInt64.self))
            a06 ^= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 48, as: UInt64.self))
            a07 ^= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 56, as: UInt64.self))
            a08 ^= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 64, as: UInt64.self))
        }
        permute()

        // 64 字节 ≤ rate，一次挤出前 8 个 lane（little-endian）。
        return [UInt8](unsafeUninitializedCapacity: digestLength) { out, initialized in
            let vals = [a00, a01, a02, a03, a04, a05, a06, a07]
            for i in 0..<8 {
                var le = vals[i].littleEndian
                withUnsafeBytes(of: &le) { b in
                    for k in 0..<8 { out[i * 8 + k] = b[k] }
                }
            }
            initialized = digestLength
        }
    }

    private static let roundConstants: [UInt64] = [
        0x0000000000000001, 0x0000000000008082, 0x800000000000808A, 0x8000000080008000,
        0x000000000000808B, 0x0000000080000001, 0x8000000080008081, 0x8000000000008009,
        0x000000000000008A, 0x0000000000000088, 0x0000000080008009, 0x000000008000000A,
        0x000000008000808B, 0x800000000000008B, 0x8000000000008089, 0x8000000000008003,
        0x8000000000008002, 0x8000000000000080, 0x000000000000800A, 0x800000008000000A,
        0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008,
    ]
}
