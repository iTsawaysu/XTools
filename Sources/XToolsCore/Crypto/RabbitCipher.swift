import Foundation

/// RFC 4503（Rabbit 流密码，eSTREAM）实现，结构与命名对齐同目录 RIPEMD160。
/// 仅用于 TextEncryptionService 的传统兼容格式：现有历史密文依赖该算法输出，
/// 因此本实现与被移除的 CryptoSwift 版本逐字节等价，并受 RFC 4503 官方向量与
/// 迁移期固化的金标双重保护。
/// 流密码加解密同为密钥流异或，encrypt/decrypt 共用同一路径。
public struct RabbitCipher {
    public enum Error: Swift.Error {
        case invalidKeyOrIV
    }

    /// 与 TextEncryptionService 传统派生路径（EVP_BytesToKey）的固定长度一致：
    /// Rabbit 恒为 16 字节 key + 8 字节 IV。
    static let keySize = 16
    static let ivSize = 8
    /// 密钥流以 128 位（16 字节）块产出。
    private static let blockSize = 16

    private var x: [UInt32]
    private var c: [UInt32]
    /// 计数器进位位须跨迭代保留（RFC 4503 计数器系统）。
    private var carryBit: UInt32

    /// key setup（RFC 4503 2.1）+ IV setup（RFC 4503 2.4）。
    public init(key: [UInt8], iv: [UInt8]) throws {
        guard key.count == Self.keySize, iv.count == Self.ivSize else {
            throw Error.invalidKeyOrIV
        }

        // 子密钥 k_j = key[14-2j]<<8 | key[15-2j]（k[127..0] 按 16 位小端切分）。
        var k = [UInt32](repeating: 0, count: 8)
        for j in 0..<8 {
            k[j] = UInt32(key[15 - 2 * j]) | (UInt32(key[14 - 2 * j]) << 8)
        }

        // 初始化状态与计数器：奇偶下标使用不同的子密钥拼装公式。
        var x = [UInt32](repeating: 0, count: 8)
        var c = [UInt32](repeating: 0, count: 8)
        for j in 0..<8 {
            if j % 2 == 0 {
                x[j] = (k[(j + 1) % 8] << 16) | k[j]
                c[j] = (k[(j + 4) % 8] << 16) | k[(j + 5) % 8]
            } else {
                x[j] = (k[(j + 5) % 8] << 16) | k[(j + 4) % 8]
                c[j] = (k[j] << 16) | k[(j + 1) % 8]
            }
        }
        var carry: UInt32 = 0

        // key setup 迭代系统四次，再用 x[j+4] 重置计数器。
        for _ in 0..<4 {
            Self.nextState(x: &x, c: &c, carry: &carry)
        }
        for j in 0..<8 {
            c[j] ^= x[(j + 4) % 8]
        }

        // IV 按位段交叉混入计数器（C0/C4←IV[31..0]，C1/C5←IV[63..48]||IV[31..16]，
        // C2/C6←IV[63..32]，C3/C7←IV[47..32]||IV[15..0]），再迭代四次。
        let iv0 = Self.bigEndian(iv[4], iv[5], iv[6], iv[7])
        let iv1 = Self.bigEndian(iv[0], iv[1], iv[4], iv[5])
        let iv2 = Self.bigEndian(iv[0], iv[1], iv[2], iv[3])
        let iv3 = Self.bigEndian(iv[2], iv[3], iv[6], iv[7])
        c[0] ^= iv0
        c[1] ^= iv1
        c[2] ^= iv2
        c[3] ^= iv3
        c[4] ^= iv0
        c[5] ^= iv1
        c[6] ^= iv2
        c[7] ^= iv3
        for _ in 0..<4 {
            Self.nextState(x: &x, c: &c, carry: &carry)
        }

        self.x = x
        self.c = c
        self.carryBit = carry
    }

    /// 加密：明文与密钥流逐字节异或。全状态驻留栈/寄存器，每 16 字节块零堆分配。
    public func encrypt(_ bytes: [UInt8]) -> [UInt8] {
        guard !bytes.isEmpty else { return [] }

        var x0 = x[0], x1 = x[1], x2 = x[2], x3 = x[3]
        var x4 = x[4], x5 = x[5], x6 = x[6], x7 = x[7]
        var c0 = c[0], c1 = c[1], c2 = c[2], c3 = c[3]
        var c4 = c[4], c5 = c[5], c6 = c[6], c7 = c[7]
        var carry = carryBit

        let count = bytes.count
        var output = [UInt8](repeating: 0, count: count)

        bytes.withUnsafeBufferPointer { src in
            output.withUnsafeMutableBufferPointer { dst in
                var offset = 0
                while offset < count {
                    Self.stepState(
                        x0: &x0, x1: &x1, x2: &x2, x3: &x3, x4: &x4, x5: &x5, x6: &x6, x7: &x7,
                        c0: &c0, c1: &c1, c2: &c2, c3: &c3, c4: &c4, c5: &c5, c6: &c6, c7: &c7,
                        carry: &carry
                    )

                    let w0 = UInt16(truncatingIfNeeded: x6 >> 16) ^ UInt16(truncatingIfNeeded: x1)
                    let w1 = UInt16(truncatingIfNeeded: x6) ^ UInt16(truncatingIfNeeded: x3 >> 16)
                    let w2 = UInt16(truncatingIfNeeded: x4 >> 16) ^ UInt16(truncatingIfNeeded: x7)
                    let w3 = UInt16(truncatingIfNeeded: x4) ^ UInt16(truncatingIfNeeded: x1 >> 16)
                    let w4 = UInt16(truncatingIfNeeded: x2 >> 16) ^ UInt16(truncatingIfNeeded: x5)
                    let w5 = UInt16(truncatingIfNeeded: x2) ^ UInt16(truncatingIfNeeded: x7 >> 16)
                    let w6 = UInt16(truncatingIfNeeded: x0 >> 16) ^ UInt16(truncatingIfNeeded: x3)
                    let w7 = UInt16(truncatingIfNeeded: x0) ^ UInt16(truncatingIfNeeded: x5 >> 16)

                    if offset + 16 <= count {
                        dst[offset]      = src[offset]      ^ UInt8(truncatingIfNeeded: w0 >> 8)
                        dst[offset + 1]  = src[offset + 1]  ^ UInt8(truncatingIfNeeded: w0)
                        dst[offset + 2]  = src[offset + 2]  ^ UInt8(truncatingIfNeeded: w1 >> 8)
                        dst[offset + 3]  = src[offset + 3]  ^ UInt8(truncatingIfNeeded: w1)
                        dst[offset + 4]  = src[offset + 4]  ^ UInt8(truncatingIfNeeded: w2 >> 8)
                        dst[offset + 5]  = src[offset + 5]  ^ UInt8(truncatingIfNeeded: w2)
                        dst[offset + 6]  = src[offset + 6]  ^ UInt8(truncatingIfNeeded: w3 >> 8)
                        dst[offset + 7]  = src[offset + 7]  ^ UInt8(truncatingIfNeeded: w3)
                        dst[offset + 8]  = src[offset + 8]  ^ UInt8(truncatingIfNeeded: w4 >> 8)
                        dst[offset + 9]  = src[offset + 9]  ^ UInt8(truncatingIfNeeded: w4)
                        dst[offset + 10] = src[offset + 10] ^ UInt8(truncatingIfNeeded: w5 >> 8)
                        dst[offset + 11] = src[offset + 11] ^ UInt8(truncatingIfNeeded: w5)
                        dst[offset + 12] = src[offset + 12] ^ UInt8(truncatingIfNeeded: w6 >> 8)
                        dst[offset + 13] = src[offset + 13] ^ UInt8(truncatingIfNeeded: w6)
                        dst[offset + 14] = src[offset + 14] ^ UInt8(truncatingIfNeeded: w7 >> 8)
                        dst[offset + 15] = src[offset + 15] ^ UInt8(truncatingIfNeeded: w7)
                        offset += 16
                    } else {
                        let ks: (
                            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
                        ) = (
                            UInt8(truncatingIfNeeded: w0 >> 8), UInt8(truncatingIfNeeded: w0),
                            UInt8(truncatingIfNeeded: w1 >> 8), UInt8(truncatingIfNeeded: w1),
                            UInt8(truncatingIfNeeded: w2 >> 8), UInt8(truncatingIfNeeded: w2),
                            UInt8(truncatingIfNeeded: w3 >> 8), UInt8(truncatingIfNeeded: w3),
                            UInt8(truncatingIfNeeded: w4 >> 8), UInt8(truncatingIfNeeded: w4),
                            UInt8(truncatingIfNeeded: w5 >> 8), UInt8(truncatingIfNeeded: w5),
                            UInt8(truncatingIfNeeded: w6 >> 8), UInt8(truncatingIfNeeded: w6),
                            UInt8(truncatingIfNeeded: w7 >> 8), UInt8(truncatingIfNeeded: w7)
                        )
                        withUnsafeBytes(of: ks) { ksBuf in
                            let rem = count - offset
                            for j in 0..<rem {
                                dst[offset + j] = src[offset + j] ^ ksBuf[j]
                            }
                        }
                        offset = count
                    }
                }
            }
        }
        return output
    }

    /// 解密与加密同构（异或自反）。
    public func decrypt(_ bytes: [UInt8]) -> [UInt8] {
        encrypt(bytes)
    }

    @inline(__always)
    private static func gFunc(_ u: UInt32) -> UInt32 {
        let sq = UInt64(u) &* UInt64(u)
        return UInt32(truncatingIfNeeded: sq ^ (sq >> 32))
    }

    @inline(__always)
    private static func stepState(
        x0: inout UInt32, x1: inout UInt32, x2: inout UInt32, x3: inout UInt32,
        x4: inout UInt32, x5: inout UInt32, x6: inout UInt32, x7: inout UInt32,
        c0: inout UInt32, c1: inout UInt32, c2: inout UInt32, c3: inout UInt32,
        c4: inout UInt32, c5: inout UInt32, c6: inout UInt32, c7: inout UInt32,
        carry: inout UInt32
    ) {
        var b = carry
        var prev: UInt32

        prev = c0; c0 = prev &+ 0x4D34D34D &+ b; b = prev > c0 ? 1 : 0
        prev = c1; c1 = prev &+ 0xD34D34D3 &+ b; b = prev > c1 ? 1 : 0
        prev = c2; c2 = prev &+ 0x34D34D34 &+ b; b = prev > c2 ? 1 : 0
        prev = c3; c3 = prev &+ 0x4D34D34D &+ b; b = prev > c3 ? 1 : 0
        prev = c4; c4 = prev &+ 0xD34D34D3 &+ b; b = prev > c4 ? 1 : 0
        prev = c5; c5 = prev &+ 0x34D34D34 &+ b; b = prev > c5 ? 1 : 0
        prev = c6; c6 = prev &+ 0x4D34D34D &+ b; b = prev > c6 ? 1 : 0
        prev = c7; c7 = prev &+ 0xD34D34D3 &+ b; b = prev > c7 ? 1 : 0
        carry = b

        let g0 = gFunc(x0 &+ c0)
        let g1 = gFunc(x1 &+ c1)
        let g2 = gFunc(x2 &+ c2)
        let g3 = gFunc(x3 &+ c3)
        let g4 = gFunc(x4 &+ c4)
        let g5 = gFunc(x5 &+ c5)
        let g6 = gFunc(x6 &+ c6)
        let g7 = gFunc(x7 &+ c7)

        x0 = g0 &+ rotl(g7, 16) &+ rotl(g6, 16)
        x1 = g1 &+ rotl(g0, 8)  &+ g7
        x2 = g2 &+ rotl(g1, 16) &+ rotl(g0, 16)
        x3 = g3 &+ rotl(g2, 8)  &+ g1
        x4 = g4 &+ rotl(g3, 16) &+ rotl(g2, 16)
        x5 = g5 &+ rotl(g4, 8)  &+ g3
        x6 = g6 &+ rotl(g5, 16) &+ rotl(g4, 16)
        x7 = g7 &+ rotl(g6, 8)  &+ g5
    }

    /// 计数器先递增（进位跨迭代保留），再按 g_j = (x_j + c_j)^2 折叠（供 init 使用）。
    private static func nextState(x: inout [UInt32], c: inout [UInt32], carry: inout UInt32) {
        var x0 = x[0], x1 = x[1], x2 = x[2], x3 = x[3]
        var x4 = x[4], x5 = x[5], x6 = x[6], x7 = x[7]
        var c0 = c[0], c1 = c[1], c2 = c[2], c3 = c[3]
        var c4 = c[4], c5 = c[5], c6 = c[6], c7 = c[7]
        stepState(
            x0: &x0, x1: &x1, x2: &x2, x3: &x3, x4: &x4, x5: &x5, x6: &x6, x7: &x7,
            c0: &c0, c1: &c1, c2: &c2, c3: &c3, c4: &c4, c5: &c5, c6: &c6, c7: &c7,
            carry: &carry
        )
        x[0] = x0; x[1] = x1; x[2] = x2; x[3] = x3
        x[4] = x4; x[5] = x5; x[6] = x6; x[7] = x7
        c[0] = c0; c[1] = c1; c[2] = c2; c[3] = c3
        c[4] = c4; c[5] = c5; c[6] = c6; c[7] = c7
    }

    private static func bigEndian(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> UInt32 {
        (UInt32(b0) << 24) | (UInt32(b1) << 16) | (UInt32(b2) << 8) | UInt32(b3)
    }

    private static func rotl(_ value: UInt32, _ count: Int) -> UInt32 {
        (value << count) | (value >> (32 - count))
    }
}
