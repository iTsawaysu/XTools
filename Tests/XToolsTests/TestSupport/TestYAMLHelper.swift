import Foundation
@testable import XToolsCore

enum TestYAMLHelper {
    enum LoadError: Error {
        case invalidYAML(String)
    }

    static func load(yaml: String) throws -> Any? {
        let res = RustCoreBridge.yamlToJSON(yaml)
        guard res.code == 0 else {
            throw LoadError.invalidYAML(res.text)
        }
        guard let data = res.text.data(using: .utf8) else {
            throw LoadError.invalidYAML("invalid utf8")
        }
        let obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        if obj is NSNull { return nil }
        return obj
    }
}
