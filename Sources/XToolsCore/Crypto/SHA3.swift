import Foundation

public enum SHA3_512 {
    public static func hash(_ bytes: [UInt8]) -> [UInt8] {
        RustCoreBridge.sha3_512(bytes)
    }
}
