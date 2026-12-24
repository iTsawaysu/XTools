import AppKit
import XToolsCore

enum IndexEditorLineNumberGutter {
    static let width: CGFloat = 44
}

@MainActor
class IndexLineNumberColumnView: NSView {
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    func drawTrailingHairline() {
        let hairline = NSRect(x: bounds.width - 0.5, y: 0, width: 0.5, height: bounds.height)
        ToolPalette.border.setFill()
        NSBezierPath(rect: hairline).fill()
    }

    static func labelAttributes(color: NSColor) -> [NSAttributedString.Key: Any] {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .right
        return [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: color,
            .paragraphStyle: paragraphStyle
        ]
    }
}

final class IndexEditorLineNumberGutterView: IndexLineNumberColumnView {
    static let numberColumnWidth: CGFloat = 34

    weak var scrollView: NSScrollView?
    weak var textView: NSTextView?
    var diagnosticLine: Int? { didSet { if oldValue != diagnosticLine { needsDisplay = true } } }
    private var newlineOffsetsDirty = true
    private var newlineOffsets: [Int] = []
    private weak var observedStorage: NSTextStorage?
    private nonisolated(unsafe) var boundsObserver: NSObjectProtocol?
    private nonisolated(unsafe) var storageObserver: NSObjectProtocol?

    init(scrollView: NSScrollView, textView: NSTextView) {
        self.scrollView = scrollView
        self.textView = textView
        super.init(frame: .zero)
        bindStorageObserverIfNeeded()
        setNeedsDisplay(self.bounds)
    }

    private func bindStorageObserverIfNeeded() {
        let currentStorage = textView?.textStorage
        guard currentStorage !== observedStorage else { return }
        if let storageObserver {
            NotificationCenter.default.removeObserver(storageObserver)
            self.storageObserver = nil
        }
        observedStorage = currentStorage
        newlineOffsetsDirty = true
        guard let storage = currentStorage else { return }
        storageObserver = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification,
            object: storage,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let activeStorage = self.textView?.textStorage,
                      activeStorage.editedMask.contains(.editedCharacters) else { return }
                self.applyIncrementalEdit(
                    editedRange: activeStorage.editedRange,
                    changeInLength: activeStorage.changeInLength,
                    storage: activeStorage
                )
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()

        if let boundsObserver {
            NotificationCenter.default.removeObserver(boundsObserver)
            self.boundsObserver = nil
        }
        guard window != nil, let scrollView else { return }
        let contentView = scrollView.contentView

        DispatchQueue.main.async { [weak self] in
            self?.syncFrameWithScrollView()
        }

        contentView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: contentView,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.needsDisplay = true
            }
        }
        if !didInstallLiveScrollObserver {
            didInstallLiveScrollObserver = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(scrollViewDidLiveScroll),
                name: NSScrollView.didLiveScrollNotification,
                object: scrollView
            )
        }
    }

    private nonisolated(unsafe) var didInstallLiveScrollObserver = false

    @objc private func scrollViewDidLiveScroll() {
        needsDisplay = true
    }

    deinit {
        if let boundsObserver {
            NotificationCenter.default.removeObserver(boundsObserver)
        }
        if let storageObserver {
            NotificationCenter.default.removeObserver(storageObserver)
        }
    }

    func refresh() {
        bindStorageObserverIfNeeded()
        needsDisplay = true
    }

    private func applyIncrementalEdit(editedRange: NSRange, changeInLength: Int, storage: NSTextStorage) {
        let totalLength = storage.length
        if newlineOffsetsDirty || editedRange.location == NSNotFound || editedRange.length > max(4_096, totalLength / 4) {
            newlineOffsetsDirty = true
            needsDisplay = true
            return
        }

        let nsText = storage.mutableString
        let oldLength = max(0, editedRange.length - changeInLength)
        let oldStart = editedRange.location
        let oldEnd = oldStart + oldLength
        let scanOldStart = max(0, oldStart - 1)
        let scanOldEnd = min(totalLength - changeInLength, oldEnd + 1)
        let scanNewStart = scanOldStart
        let scanNewEnd = min(totalLength, editedRange.location + editedRange.length + 1)

        let removeFrom = lowerBound(in: newlineOffsets, target: scanOldStart)
        let removeTo = lowerBound(in: newlineOffsets, target: scanOldEnd)

        if changeInLength != 0 && removeTo < newlineOffsets.count {
            for idx in removeTo..<newlineOffsets.count {
                newlineOffsets[idx] += changeInLength
            }
        }

        let replacement = Self.scanNewlineOffsets(in: nsText, start: scanNewStart, end: scanNewEnd)
        newlineOffsets.replaceSubrange(removeFrom..<removeTo, with: replacement)
        needsDisplay = true
    }

    private func lowerBound(in array: [Int], target: Int) -> Int {
        var low = 0
        var high = array.count
        while low < high {
            let mid = (low + high) >> 1
            if array[mid] < target {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    private func syncFrameWithScrollView() {
        guard let scrollView, scrollView.bounds.height > 0 else { return }
        let target = NSRect(
            x: 0,
            y: 0,
            width: IndexEditorLineNumberGutter.width,
            height: scrollView.bounds.height
        )
        if frame != target {
            frame = target
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        syncFrameWithScrollView()
        guard let textView, let scrollView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            return
        }

        drawTrailingHairline()

        let nsText = textView.string as NSString
        if newlineOffsetsDirty {
            rebuildNewlineOffsets(for: nsText)
        }

        let visibleRect = scrollView.contentView.bounds
        let origin = textView.textContainerOrigin
        let containerRect = NSRect(
            x: visibleRect.minX - origin.x,
            y: visibleRect.minY - origin.y,
            width: visibleRect.width,
            height: visibleRect.height
        )
        let glyphRange = layoutManager.glyphRange(forBoundingRect: containerRect, in: textContainer)
        let terminal = terminalLineNumberFragment()
        guard glyphRange.length > 0 || nsText.length == 0 || terminal != nil else { return }

        let attributes = IndexLineNumberColumnView.labelAttributes(color: ToolPalette.textTertiary)

        if nsText.length == 0 {
            let defaultLineHeight = layoutManager.defaultLineHeight(for: textView.font ?? .monospacedSystemFont(ofSize: 12.5, weight: .regular))
            let y = origin.y - visibleRect.minY
            let label = "1" as NSString
            label.draw(
                in: NSRect(
                    x: 6,
                    y: y + 3,
                    width: Self.numberColumnWidth - 6,
                    height: max(1, defaultLineHeight)
                ),
                withAttributes: attributes
            )
            return
        }

        layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { [weak self] fragmentRect, _, _, fragmentGlyphRange, _ in
            guard let self else { return }
            let characterIndex = layoutManager.characterIndexForGlyph(at: fragmentGlyphRange.location)
            guard self.isLogicalLineStart(at: characterIndex, in: nsText) else { return }

            let y = fragmentRect.minY + origin.y - visibleRect.minY
            let height = max(1, fragmentRect.height)
            guard y + height >= 0, y <= bounds.height else { return }

            self.drawLineNumber(self.lineNumber(at: characterIndex), y: y, height: height, attributes: attributes)
        }
        if let terminal {
            let y = terminal.rect.minY - visibleRect.minY
            if y + terminal.rect.height >= 0, y <= bounds.height {
                drawLineNumber(terminal.line, y: y, height: terminal.rect.height, attributes: attributes)
            }
        }
    }

    private func drawLineNumber(_ line: Int, y: CGFloat, height: CGFloat,
                                attributes: [NSAttributedString.Key: Any]) {
        var attributes = attributes
        if line == diagnosticLine {
            attributes[.foregroundColor] = ToolPalette.error
            ToolPalette.error.setFill()
            NSBezierPath(ovalIn: NSRect(x: 1, y: y + 7, width: 4, height: 4)).fill()
        }
        ("\(line)" as NSString).draw(
            in: NSRect(x: 6, y: y + 3, width: Self.numberColumnWidth - 6, height: max(1, height)),
            withAttributes: attributes
        )
    }

    func terminalLineNumberFragment() -> (line: Int, rect: NSRect)? {
        guard let textView, let manager = textView.layoutManager,
              let container = textView.textContainer,
              manager.extraLineFragmentTextContainer === container else { return nil }
        let text = textView.string as NSString
        if newlineOffsetsDirty { rebuildNewlineOffsets(for: text) }
        guard text.length > 0, newlineOffsets.last == text.length - 1,
              manager.extraLineFragmentRect.height > 0 else { return nil }
        let origin = textView.textContainerOrigin
        return (newlineOffsets.count + 1, manager.extraLineFragmentRect.offsetBy(dx: origin.x, dy: origin.y))
    }

    private func rebuildNewlineOffsets(for nsText: NSString) {
        newlineOffsets = Self.scanNewlineOffsets(in: nsText, start: 0, end: nsText.length)
        newlineOffsetsDirty = false
    }

    private static func scanNewlineOffsets(in nsText: NSString, start: Int, end: Int) -> [Int] {
        guard start < end else { return [] }
        let span = end - start
        var offsets: [Int] = []
        offsets.reserveCapacity(min(span, span / 32 + 1))

        let chunkCapacity = 4_096
        var buffer = [unichar](repeating: 0, count: min(chunkCapacity, span))
        var cursor = start
        while cursor < end {
            let count = min(chunkCapacity, end - cursor)
            nsText.getCharacters(&buffer, range: NSRange(location: cursor, length: count))
            var i = 0
            while i < count {
                let ch = buffer[i]
                if ch == 0x000A || ch == 0x0085 || ch == 0x2028 || ch == 0x2029 {
                    offsets.append(cursor + i)
                } else if ch == 0x000D {
                    let nextPos = cursor + i + 1
                    let followedByLF: Bool
                    if i + 1 < count {
                        followedByLF = buffer[i + 1] == 0x000A
                    } else if nextPos < nsText.length {
                        followedByLF = nsText.character(at: nextPos) == 0x000A
                    } else {
                        followedByLF = false
                    }
                    if !followedByLF {
                        offsets.append(cursor + i)
                    }
                }
                i += 1
            }
            cursor += count
        }
        return offsets
    }

    private func isLogicalLineStart(at characterIndex: Int, in nsText: NSString) -> Bool {
        guard characterIndex > 0 else { return true }
        guard characterIndex <= nsText.length else { return false }
        let line = lineNumber(at: characterIndex)
        return line > 1 && newlineOffsets[line - 2] == characterIndex - 1
    }

    private func lineNumber(at characterIndex: Int) -> Int {
        var low = 0
        var high = newlineOffsets.count
        while low < high {
            let mid = (low + high) / 2
            if newlineOffsets[mid] < characterIndex {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low + 1
    }
}
