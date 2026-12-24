import Foundation

enum OutputFileNaming {
    static func timestamp(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    static func timestampedBase(source: String?, fallback: String, date: Date = Date()) -> String {
        let stem = source
            .map { ($0 as NSString).deletingPathExtension }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        let base = stem.isEmpty ? fallback : stem
        return "\(base)-\(timestamp(date))"
    }
}
