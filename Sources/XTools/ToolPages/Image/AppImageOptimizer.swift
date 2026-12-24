import Foundation
import XToolsCore

enum AppImageOptimizer {
    static var searchDirectories: [String] {
        var directories: [String] = []

        if let helpers = Bundle.main.url(forResource: nil, withExtension: nil, subdirectory: "Helpers")?.path {
            directories.append(helpers)
        }
        if let resourcePath = Bundle.main.resourcePath {
            directories.append((resourcePath as NSString).appendingPathComponent("Helpers"))
        }
        directories.append(Bundle.main.bundlePath + "/Contents/Helpers")

        directories.append("/opt/homebrew/bin")
        directories.append("/usr/local/bin")

        return directories
    }

    static func make() -> any ExternalImageOptimizing {
        ProcessImageOptimizer(
            locator: FileSystemImageOptimizerToolLocator(searchDirectories: searchDirectories)
        )
    }
}
