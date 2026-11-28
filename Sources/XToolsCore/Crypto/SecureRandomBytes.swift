import Security

public enum SecureRandomBytes {
    public enum GenerationError: Error, Equatable, Sendable {
        case invalidByteCount
        case randomSourceUnavailable
    }

    public typealias Source = (Int) throws -> [UInt8]

    public static func generate(
        count: Int,
        source: Source? = nil
    ) throws -> [UInt8] {
        guard count >= 0 else {
            throw GenerationError.invalidByteCount
        }
        guard count > 0 else { return [] }

        if let source {
            let bytes = try source(count)
            guard bytes.count == count else {
                throw GenerationError.invalidByteCount
            }
            return bytes
        }

        var bytes = [UInt8](repeating: 0, count: count)
        guard bytes.withUnsafeMutableBytes(fill) else {
            throw GenerationError.randomSourceUnavailable
        }
        return bytes
    }

    static func fill(_ buffer: UnsafeMutableRawBufferPointer) -> Bool {
        guard !buffer.isEmpty else { return true }
        guard let address = buffer.baseAddress else { return false }
        return SecRandomCopyBytes(kSecRandomDefault, buffer.count, address) == errSecSuccess
    }
}
