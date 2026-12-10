import AppKit
import struct SwiftUI.Binding

/// 原生搜索框跨会话复用。首开时在挂窗当帧尝试聚焦，重开时由生命周期同步接管。
final class CommandPaletteTextField: IndexPaddedTextField {
    private weak var palette: CommandPaletteView?
    private var coordinator: AppKitSearchFieldCoordinator?
    private let configuration = AppKitSearchFieldConfiguration(
        placeholder: "搜索工具或命令…", font: .systemFont(ofSize: 18)
    )

    func connect(to palette: CommandPaletteView) {
        self.palette = palette
        setAccessibilityIdentifier("command-palette.search")
        let coordinator = AppKitSearchFieldCoordinator(
            text: query, processedFocusToken: nil, focusRetryDelays: [0.05, 0.15],
            requestFocus: { [weak palette] field, delays, isValid in
                guard let palette else { return }
                AppKitSearchFieldLifecycle.requestFocus(
                    field, delayedRetries: delays, isValid: isValid,
                    observer: CommandPaletteTrace.focusAttemptObserver(session: palette.session)
                )
            }
        )
        self.coordinator = coordinator
        AppKitSearchFieldLifecycle.attach(
            self, configuration: configuration, text: query, focusToken: palette.presentation.focusToken,
            coordinator: coordinator,
            commandHandler: { [weak self] in self?.handle($0, $1) ?? false },
            canRequestFocus: { [weak palette] in palette?.isLive == true }
        )
        palette.contentLifecycle.attachSearchField(self, coordinator: coordinator, session: palette.session)
    }

    // 共享搜索框协调器仍使用 Binding 传递读写。先同步更新快照再处理后续 Return。
    private var query: Binding<String> {
        Binding(get: { [weak self] in self?.palette?.sessionModel.query ?? "" },
                set: { [weak self] in self?.palette?.updateQuery($0) })
    }

    func refreshFocus() {
        guard let palette, palette.isLive, let coordinator else { return }
        coordinator.focus(self, focusToken: palette.presentation.focusToken)
        let session = palette.session
        palette.contentLifecycle.attachSearchField(self, coordinator: coordinator, session: session)
        CommandPaletteTrace.observeNativeReady(self, session: session) { [weak palette] in
            palette?.isLive == true && palette?.session == session
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, let coordinator else { return }
        AppKitSearchFieldLifecycle.grabFocusOnWindowAttach(self) { [weak coordinator] in
            coordinator?.canRequestFocusNow() == true
        }
    }

    private func handle(_ editor: NSTextView, _ command: Selector) -> Bool {
        guard !editor.hasMarkedText(), let palette else { return false }
        switch command {
        case #selector(NSResponder.moveUp(_:)):
            palette.moveActive(by: -1)
        case #selector(NSResponder.moveDown(_:)):
            palette.moveActive(by: 1)
        case #selector(NSResponder.moveToBeginningOfDocument(_:)):
            palette.moveActiveToBoundary(delta: -1, targetIndex: 0)
        case #selector(NSResponder.moveToEndOfDocument(_:)):
            palette.moveActiveToBoundary(delta: 1, targetIndex: .max)
        case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)):
            palette.moveActiveByPage(delta: -1)
        case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)):
            palette.moveActiveByPage(delta: 1)
        case #selector(NSResponder.insertNewline(_:)):
            palette.activateActive()
        case #selector(NSResponder.cancelOperation(_:)):
            if palette.isLive { palette.callbacks.dismiss() }
        default:
            return false
        }
        return true
    }
}
