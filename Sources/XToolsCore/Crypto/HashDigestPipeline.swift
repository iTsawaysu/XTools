import CommonCrypto
import CryptoKit
import Foundation

/// Declaration order is the product order: generally suitable digests appear
/// before compatibility-only algorithms.
public enum HashDigestAlgorithm: String, CaseIterable, Identifiable, Sendable {
    case sha256
    case sha512
    case sha384
    case sha224
    case sha3_512
    case ripemd160
    case sha1
    case md5

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .sha256:
            return "SHA-256"
        case .sha512:
            return "SHA-512"
        case .sha384:
            return "SHA-384"
        case .sha224:
            return "SHA-224"
        case .sha3_512:
            return "SHA3-512"
        case .ripemd160:
            return "RIPEMD-160"
        case .sha1:
            return "SHA-1"
        case .md5:
            return "MD5"
        }
    }

    public var isCompatibilityOnly: Bool {
        switch self {
        case .sha1, .md5:
            return true
        case .sha256, .sha512, .sha384, .sha224, .sha3_512, .ripemd160:
            return false
        }
    }
}

public enum HashDigestPipeline {
    public struct DigestItem: Equatable, Sendable {
        public let algorithm: HashDigestAlgorithm
        public let bytes: [UInt8]

        public init(algorithm: HashDigestAlgorithm, bytes: [UInt8]) {
            self.algorithm = algorithm
            self.bytes = bytes
        }

        public var name: String { algorithm.displayName }
        public var isCompatibilityOnly: Bool { algorithm.isCompatibilityOnly }
    }

    /// Cancellation is checked before and after each synchronous algorithm so
    /// an invalidated request stops at the next algorithm boundary.
    public static func compute(
        _ bytes: [UInt8],
        shouldCancel: () -> Bool = { Task.isCancelled }
    ) throws -> [DigestItem] {
        var items: [DigestItem] = []
        items.reserveCapacity(HashDigestAlgorithm.allCases.count)

        for algorithm in HashDigestAlgorithm.allCases {
            try checkCancellation(using: shouldCancel)
            let digest = algorithm.digest(bytes: bytes)
            try checkCancellation(using: shouldCancel)
            items.append(DigestItem(algorithm: algorithm, bytes: digest))
        }

        return items
    }

    /// 供后台可发送取消探针使用的并发入口：大输入（≥ 64 KB）并行计算 8 个独立算法，
    /// 同时在每个算法执行前后均检查 `shouldCancel`，保留边界取消与确定性输出顺序。
    /// 注意：并发分支运行在 GCD 线程（不继承父 `Task` 上下文），需要中途中止时应显式传入
    /// 跨线程安全的取消探针（如 `WorkerCancellationToken`）。
    public static func computeConcurrently(
        _ bytes: [UInt8],
        shouldCancel: @escaping @Sendable () -> Bool = { Task.isCancelled }
    ) throws -> [DigestItem] {
        guard bytes.count >= 65_536 else {
            return try compute(bytes, shouldCancel: shouldCancel)
        }
        let algorithms = HashDigestAlgorithm.allCases
        try checkCancellation(using: shouldCancel)

        final class ResultBuffer: @unchecked Sendable {
            private let lock = NSLock()
            private var slots: [DigestItem?]
            private var cancelled = false
            init(count: Int) { slots = [DigestItem?](repeating: nil, count: count) }
            func markCancelled() {
                lock.lock(); cancelled = true; lock.unlock()
            }
            var isCancelled: Bool {
                lock.lock(); defer { lock.unlock() }; return cancelled
            }
            func set(_ item: DigestItem, at index: Int) {
                lock.lock(); slots[index] = item; lock.unlock()
            }
            func compactItems() -> [DigestItem]? {
                lock.lock(); defer { lock.unlock() }
                guard !cancelled else { return nil }
                return slots.compactMap { $0 }
            }
        }

        let buffer = ResultBuffer(count: algorithms.count)
        DispatchQueue.concurrentPerform(iterations: algorithms.count) { index in
            if buffer.isCancelled || shouldCancel() {
                buffer.markCancelled()
                return
            }
            let algorithm = algorithms[index]
            let digest = algorithm.digest(bytes: bytes)
            if shouldCancel() {
                buffer.markCancelled()
                return
            }
            buffer.set(DigestItem(algorithm: algorithm, bytes: digest), at: index)
        }

        try checkCancellation(using: shouldCancel)
        guard let items = buffer.compactItems(), items.count == algorithms.count else {
            throw CancellationError()
        }
        return items
    }

    public static func compute(
        text: String,
        shouldCancel: () -> Bool = { Task.isCancelled }
    ) throws -> [DigestItem] {
        try compute(Array(text.utf8), shouldCancel: shouldCancel)
    }

    private static func checkCancellation(using shouldCancel: () -> Bool) throws {
        if shouldCancel() {
            throw CancellationError()
        }
    }
}

private extension HashDigestAlgorithm {
    func digest(bytes: [UInt8]) -> [UInt8] {
        switch self {
        case .sha256:
            return Array(SHA256.hash(data: bytes))
        case .sha512:
            return Array(SHA512.hash(data: bytes))
        case .sha384:
            return Array(SHA384.hash(data: bytes))
        case .sha224:
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA224_DIGEST_LENGTH))
            bytes.withUnsafeBytes { buffer in
                _ = CC_SHA224(buffer.baseAddress, CC_LONG(buffer.count), &digest)
            }
            return digest
        case .sha3_512:
            return SHA3_512.hash(bytes)
        case .ripemd160:
            return RIPEMD160.hash(bytes)
        case .sha1:
            return Array(Insecure.SHA1.hash(data: bytes))
        case .md5:
            return Array(Insecure.MD5.hash(data: bytes))
        }
    }
}
