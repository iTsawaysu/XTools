import AppKit

@MainActor
enum AppKitFindCommandRouter {
    enum Action {
        case showFindInterface
        case nextMatch
        case previousMatch

        var finderAction: NSTextFinder.Action {
            switch self {
            case .showFindInterface:
                return .showFindInterface
            case .nextMatch:
                return .nextMatch
            case .previousMatch:
                return .previousMatch
            }
        }
    }

    @discardableResult
    static func perform(_ action: Action) -> Bool {
        let window = NSApp.keyWindow ?? NSApp.mainWindow
        guard let textView = window?.firstResponder as? NSTextView,
              textView.usesFindBar else {
            return false
        }

        let item = NSMenuItem()
        item.tag = action.finderAction.rawValue
        textView.performTextFinderAction(item)
        return true
    }
}
