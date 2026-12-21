import Foundation
import os

public enum HTMLReadabilityScriptResource {
    public static let version = "0.6.0"

    public enum ResourceError: Error, Equatable, Sendable {
        case missing
        case unreadable
    }

    private static let cachedScript = OSAllocatedUnfairLock<String?>(initialState: nil)

    public static func load() throws -> String {
        if let cached = cachedScript.withLock({ $0 }) {
            return cached
        }
        let script = try readFromBundle()
        cachedScript.withLock { $0 = script }
        return script
    }

    private static func readFromBundle() throws -> String {
        guard let url = XToolsCoreResources.url(
            forResource: "Readability-\(version)",
            withExtension: "js"
        ) else {
            throw ResourceError.missing
        }

        do {
            return try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw ResourceError.unreadable
        }
    }
}
