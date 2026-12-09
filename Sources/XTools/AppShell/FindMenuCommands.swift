import AppKit

/// Routes menu find commands into the focused `NSTextView`'s native find bar
/// (the Safari/Xcode-style inline bar with incremental search). Text surfaces
/// opt in by setting `usesFindBar = true`; other responders never see these
/// actions, so the sidebar field editor can never grow a stray find bar.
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

    /// Returns false when no find-bar text view owns keyboard focus, so the
    /// caller can keep its previous meaning for the shortcut.
    @discardableResult
    static func perform(_ action: Action) -> Bool {
        let window = NSApp.keyWindow ?? NSApp.mainWindow
        guard let textView = window?.firstResponder as? NSTextView,
              textView.usesFindBar else {
            return false
        }

        // performTextFinderAction reads the finder action off sender.tag.
        let item = NSMenuItem()
        item.tag = action.finderAction.rawValue
        textView.performTextFinderAction(item)
        return true
    }
}
