import Foundation

public enum RIPEMD160 {
    public static func hash(_ bytes: [UInt8]) -> [UInt8] {
        RustCoreBridge.ripemd160(bytes)
    }
}
