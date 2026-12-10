import AppKit

enum IndexGenerateParseMode: String, CaseIterable, Identifiable {
    case generate
    case parse

    var id: String { rawValue }

    var label: String {
        switch self {
        case .generate: return "生成"
        case .parse: return "解析"
        }
    }

    static var segmentedItems: [(String, String)] {
        allCases.map { ($0.rawValue, $0.label) }
    }
}

final class IndexGenerateParseModeBar: ToolSurface {
    private let modes: NumberConversionOptions
    private let clear: ToolActionButton

    init(onClearAll: @escaping () -> Void, onSelect: @escaping (IndexGenerateParseMode) -> Void) {
        modes = NumberConversionOptions(items: IndexGenerateParseMode.segmentedItems, accessibilityLabel: "操作模式") { id in
            if let mode = IndexGenerateParseMode(rawValue: id) { onSelect(mode) }
        }
        clear = ToolActionButton("清空", symbol: IndexActionSymbol.clear, style: .secondary, action: onClearAll)
        super.init(frame: .zero)
        clear.setActionLabel("清空所有内容")
        addSubview(modes)
        addSubview(clear)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ mode: IndexGenerateParseMode, clearAllDisabled: Bool, reduceMotion: Bool) {
        modes.select(mode.rawValue, reduceMotion: reduceMotion)
        clear.isEnabled = !clearAllDisabled
    }

    private var minimumWidth: CGFloat {
        modes.intrinsicContentSize.width + clear.intrinsicContentSize.width + 9
    }

    func height(for width: CGFloat) -> CGFloat {
        let h = modes.intrinsicContentSize.height
        return width >= minimumWidth ? h : h + 9 + clear.intrinsicContentSize.height
    }

    override func layout() {
        super.layout()
        modes.frame = NSRect(origin: .zero, size: modes.intrinsicContentSize)
        let size = clear.intrinsicContentSize
        let origin = bounds.width >= minimumWidth
            ? NSPoint(x: bounds.width - size.width, y: (bounds.height - size.height) / 2)
            : NSPoint(x: 0, y: modes.frame.maxY + 9)
        clear.frame = NSRect(origin: origin, size: size)
    }
}
