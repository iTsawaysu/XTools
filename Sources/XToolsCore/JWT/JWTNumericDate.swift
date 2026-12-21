import CoreFoundation
import Foundation

enum JWTNumericDate {
    static func timestamp(_ value: Any) -> TimeInterval? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }

        let timestamp = number.doubleValue
        return timestamp.isFinite ? timestamp : nil
    }
}
