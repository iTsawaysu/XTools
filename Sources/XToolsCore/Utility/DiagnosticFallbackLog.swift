import Foundation
import os

public enum DiagnosticFallbackLog {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "XTools",
        category: "diagnostics-fallback"
    )

    public static func record(_ error: Error, context: StaticString) {
        logger.error(
            "Fallback at \(context, privacy: .public): \(String(describing: type(of: error)), privacy: .public) — \(error.localizedDescription)"
        )
    }
}
