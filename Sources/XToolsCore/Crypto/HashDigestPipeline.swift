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

    public static func computeConcurrently(
        _ bytes: [UInt8],
        shouldCancel: @escaping @Sendable () -> Bool = { Task.isCancelled }
    ) throws -> [DigestItem] {
        try compute(bytes, shouldCancel: shouldCancel)
    }

    public static func compute(
        text: String,
        shouldCancel: () -> Bool = { Task.isCancelled }
    ) throws -> [DigestItem] {
        try compute(Array(text.utf8), shouldCancel: shouldCancel)
    }
}
