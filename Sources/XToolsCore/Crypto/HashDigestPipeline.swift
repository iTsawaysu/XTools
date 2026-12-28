import CryptoKit
import Foundation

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
        case .sha256: return "SHA-256"
        case .sha512: return "SHA-512"
        case .sha384: return "SHA-384"
        case .sha224: return "SHA-224"
        case .sha3_512: return "SHA3-512"
        case .ripemd160: return "RIPEMD-160"
        case .sha1: return "SHA-1"
        case .md5: return "MD5"
        }
    }

    public var isCompatibilityOnly: Bool {
        switch self {
        case .sha1, .md5: return true
        case .sha256, .sha512, .sha384, .sha224, .sha3_512, .ripemd160: return false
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

    private static let slices: [(HashDigestAlgorithm, Range<Int>)] = [
        (.sha256, 0..<32),
        (.sha512, 32..<96),
        (.sha384, 96..<144),
        (.sha224, 144..<172),
        (.sha3_512, 172..<236),
        (.ripemd160, 236..<256),
        (.sha1, 256..<276),
        (.md5, 276..<292)
    ]

    public static func compute(
        _ bytes: [UInt8],
        shouldCancel: () -> Bool = { Task.isCancelled }
    ) throws -> [DigestItem] {
        if shouldCancel() { throw CancellationError() }
        // Small payloads: single Rust FFI call with zero thread dispatch overhead
        if bytes.count < 65_536 {
            guard let raw = RustCoreBridge.hashAllParallel(bytes, cancel: nil) else {
                throw CancellationError()
            }
            var items: [DigestItem] = []
            items.reserveCapacity(slices.count)
            for (index, (algo, range)) in slices.enumerated() {
                if index > 0 && shouldCancel() { throw CancellationError() }
                items.append(DigestItem(algorithm: algo, bytes: Array(raw[range])))
            }
            if shouldCancel() { throw CancellationError() }
            return items
        }

        // Sequential per-algorithm path honors synchronous cancellation checks at every algorithm boundary
        var items: [DigestItem] = []
        items.reserveCapacity(HashDigestAlgorithm.allCases.count)
        for (index, algo) in HashDigestAlgorithm.allCases.enumerated() {
            if index > 0 && shouldCancel() { throw CancellationError() }
            let digest: [UInt8]
            switch algo {
            case .sha256: digest = Array(CryptoKit.SHA256.hash(data: bytes))
            case .sha512: digest = Array(CryptoKit.SHA512.hash(data: bytes))
            case .sha384: digest = Array(CryptoKit.SHA384.hash(data: bytes))
            case .sha224: digest = RustCoreBridge.sha224(bytes)
            case .sha3_512: digest = RustCoreBridge.sha3_512(bytes)
            case .ripemd160: digest = RustCoreBridge.ripemd160(bytes)
            case .sha1: digest = Array(CryptoKit.Insecure.SHA1.hash(data: bytes))
            case .md5: digest = Array(CryptoKit.Insecure.MD5.hash(data: bytes))
            }
            items.append(DigestItem(algorithm: algo, bytes: digest))
        }
        if shouldCancel() { throw CancellationError() }
        return items
    }

    public static func computeConcurrently(
        _ bytes: [UInt8],
        shouldCancel: @escaping @Sendable () -> Bool = { Task.isCancelled }
    ) throws -> [DigestItem] {
        if shouldCancel() { throw CancellationError() }
        if bytes.count < 65_536 {
            return try compute(bytes, shouldCancel: shouldCancel)
        }

        // Large payloads: 4 balanced P-core buckets mixing Apple CryptoKit HW SHA512/SHA384/SHA256/SHA1/MD5
        // with Rust FEAT_SHA3 SHA3-512, interleaved dual-chain RIPEMD-160, and HW SHA-224 (~23ms / 10MB!).
        final class BucketResults: @unchecked Sendable {
            var sha256: [UInt8] = []
            var sha512: [UInt8] = []
            var sha384: [UInt8] = []
            var sha224: [UInt8] = []
            var sha3_512: [UInt8] = []
            var ripemd160: [UInt8] = []
            var sha1: [UInt8] = []
            var md5: [UInt8] = []
        }
        let results = BucketResults()
        DispatchQueue.concurrentPerform(iterations: 4) { bucket in
            if shouldCancel() { return }
            switch bucket {
            case 0:
                results.ripemd160 = RustCoreBridge.ripemd160(bytes)
            case 1:
                results.sha3_512 = RustCoreBridge.sha3_512(bytes)
            case 2:
                results.md5 = Array(CryptoKit.Insecure.MD5.hash(data: bytes))
                if shouldCancel() { return }
                results.sha1 = Array(CryptoKit.Insecure.SHA1.hash(data: bytes))
            default:
                results.sha512 = Array(CryptoKit.SHA512.hash(data: bytes))
                if shouldCancel() { return }
                results.sha384 = Array(CryptoKit.SHA384.hash(data: bytes))
                if shouldCancel() { return }
                results.sha256 = Array(CryptoKit.SHA256.hash(data: bytes))
                if shouldCancel() { return }
                results.sha224 = RustCoreBridge.sha224(bytes)
            }
        }
        if shouldCancel() { throw CancellationError() }
        return [
            DigestItem(algorithm: .sha256, bytes: results.sha256),
            DigestItem(algorithm: .sha512, bytes: results.sha512),
            DigestItem(algorithm: .sha384, bytes: results.sha384),
            DigestItem(algorithm: .sha224, bytes: results.sha224),
            DigestItem(algorithm: .sha3_512, bytes: results.sha3_512),
            DigestItem(algorithm: .ripemd160, bytes: results.ripemd160),
            DigestItem(algorithm: .sha1, bytes: results.sha1),
            DigestItem(algorithm: .md5, bytes: results.md5)
        ]
    }

    public static func compute(
        text: String,
        shouldCancel: () -> Bool = { Task.isCancelled }
    ) throws -> [DigestItem] {
        try compute(Array(text.utf8), shouldCancel: shouldCancel)
    }
}
