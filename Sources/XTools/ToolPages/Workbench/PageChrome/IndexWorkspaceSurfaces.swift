import AppKit
import XToolsCore

extension IndexWorkspaceBehaviorContract {
    var semanticLineBreakMode: NSLineBreakMode {
        wrapsLongTokensToAvailableWidth ? .byCharWrapping : .byWordWrapping
    }
}

enum IndexInputCountPresentation: Equatable {
    case characters
    case charactersOrUTF8Size(largeTextByteLimit: Int)

    func label(for text: String) -> String {
        switch self {
        case .characters:
            return "\(text.count) 字符"
        case let .charactersOrUTF8Size(largeTextByteLimit):
            let byteCount = text.utf8.count
            guard byteCount > max(0, largeTextByteLimit) else {
                return "\(text.count) 字符"
            }
            return "\(ByteSizeFormatter.format(bytes: byteCount)) UTF-8"
        }
    }
}
