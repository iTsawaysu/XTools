import AppKit
import XToolsCore

/// 注册声明和本地检查各自保留自己的视图，外层面板按换行后的高度参与页面滚动。
final class JWTResultDetails: ToolSurface {
    private let empty = ToolResultStatus()
    private let table = ToolSurface()
    private let divider = ToolSurface()
    private let heading = NSTextField.toolLabel("检查明细", font: ToolFonts.bodyMedium(), color: ToolPalette.textSecondary)
    private let footer = NSTextField(wrappingLabelWithString: "")
    private var rows: [JWTDetailRow] = []
    private var claims: [JWTRegisteredClaimInsight]?
    private var waitingForPayload = true
    private var check: JWTWorkspaceSession.LocalCheckPresentation?

    override init(frame: NSRect) {
        super.init(frame: frame)
        table.radius = ToolMetrics.CornerRadius.field
        table.stroke = ToolPalette.border
        divider.fill = ToolPalette.border
        divider.strokeWidth = 0
        footer.font = ToolFonts.caption()
        footer.textColor = ToolPalette.textSecondary
        footer.maximumNumberOfLines = 0
        for view in [empty, table, divider, heading, footer] as [NSView] {
            view.isHidden = true
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func displayClaims(_ insights: [JWTRegisteredClaimInsight], waiting: Bool) {
        // 同一份解析结果在其他控件变化时保留文本选区。规范等价的 Unicode 仍需按原字节更新。
        if let claims, waitingForPayload == waiting, claims == insights,
           zip(claims, insights).allSatisfy({ ExactUTF8Identity.isExactlyEqual($0.0.displayValue, $0.1.displayValue) }) {
            return
        }
        claims = insights
        waitingForPayload = waiting
        check = nil
        resetRows(isEmpty: insights.isEmpty)
        if insights.isEmpty {
            empty.display(
                waiting ? "解析 JWT 后将在此显示注册声明。" : "当前 Payload 中没有可解释的注册声明。",
                title: waiting ? "等待解析" : "无注册声明", icon: "doc.text.magnifyingglass"
            )
            return
        }
        for insight in insights {
            let row = JWTDetailRow(
                chrome: JWTStatusChrome(insight.status), title: insight.displayValue,
                message: insight.explanation, kind: insight.kind
            )
            rows.append(row)
            table.addSubview(row)
        }
        footer.stringValue = "时间状态按本机当前时间判断；iss、sub、aud、jti 仅解释原始值，不执行应用级验证。"
    }

    func displayCheck(_ presentation: JWTWorkspaceSession.LocalCheckPresentation?) {
        guard claims != nil || check != presentation || (empty.isHidden && presentation == nil) else { return }
        if (check == nil) != (presentation == nil), window != nil,
           let owner = sequence(first: self as NSResponder, next: \.nextResponder)
            .first(where: { $0 is ToolPageController }) as? ToolPageController,
           owner.entryGeneration > 0, !owner.reduceMotion, !ToolMotion.systemReduceMotionEnabled {
            let fade = CATransition()
            fade.duration = presentation == nil ? ToolMotion.ResultPresence.exitDuration : ToolMotion.ResultPresence.appearanceDuration
            layer?.add(fade, forKey: "results")
        }
        claims = nil
        check = presentation
        resetRows(isEmpty: presentation == nil)
        guard let presentation else {
            empty.display("输入 JWT 后将在此显示本地检查结果。", title: "等待检查", icon: "checklist")
            return
        }
        for axis in [presentation.signature, presentation.timeClaims] {
            rows.append(JWTDetailRow(chrome: JWTStatusChrome(axis.status), title: axis.title, message: axis.message))
        }
        for item in presentation.details {
            rows.append(JWTDetailRow(chrome: JWTStatusChrome(item.status), message: "\(item.name)：\(item.message)"))
        }
        for row in rows { addSubview(row) }
        footer.stringValue = presentation.scopeStatement
        footer.setAccessibilityLabel("检查范围：\(presentation.scopeStatement)")
    }

    private func resetRows(isEmpty: Bool) {
        for row in rows { row.removeFromSuperview() }
        rows.removeAll(keepingCapacity: true)
        empty.isHidden = !isEmpty
        table.isHidden = isEmpty || claims == nil
        divider.isHidden = check?.details.isEmpty != false
        heading.isHidden = divider.isHidden
        footer.isHidden = isEmpty
        footer.stringValue = ""
        footer.setAccessibilityLabel(nil)
        needsLayout = true
        needsDisplay = true
    }

    func height(for width: CGFloat) -> CGFloat {
        let isTable = claims != nil
        let minimum: CGFloat = isTable ? 192 : 0
        if rows.isEmpty {
            let height = empty.intrinsicContentSize.height
            empty.frame = NSRect(x: 0, y: isTable ? max(0, (164 - height) / 2) : 0, width: width, height: height)
            return max(minimum, height)
        }
        var y: CGFloat = 0
        for (index, row) in rows.enumerated() {
            if index > 0 { y += isTable ? 1 : 10 }
            if index == 2 && !heading.isHidden {
                divider.frame = NSRect(x: 0, y: y, width: width, height: 0.5)
                heading.frame = NSRect(x: 0, y: divider.frame.maxY + 10, width: width, height: heading.intrinsicContentSize.height)
                y = heading.frame.maxY + 10
            }
            row.frame = NSRect(x: 0, y: y, width: width, height: row.height(for: width))
            y = row.frame.maxY
        }
        if isTable { table.frame = NSRect(x: 0, y: 0, width: width, height: y) }
        footer.preferredMaxLayoutWidth = max(1, width)
        footer.frame = NSRect(x: 0, y: y + (isTable ? 8 : 10), width: width, height: ceil(footer.intrinsicContentSize.height))
        return max(minimum, footer.frame.maxY)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !table.isHidden else { return }
        ToolPalette.border.setFill()
        for row in rows.dropFirst() {
            NSRect(x: 0, y: row.frame.minY - 1, width: bounds.width, height: 1).fill()
        }
    }
}

private final class JWTDetailRow: ToolSurface {
    private let icon = NSImageView()
    private let key: NSTextField?
    private let code: NSTextField?
    private let primary: NSTextField
    private let secondary: NSTextField?

    init(chrome: JWTStatusChrome, title: String? = nil, message: String, kind: JWTRegisteredClaimInsight.Kind? = nil) {
        key = kind.map { .toolLabel($0.title, font: ToolFonts.label) }
        code = kind.map { .toolLabel($0.rawValue, font: ToolFonts.monoCaption, color: ToolPalette.textTertiary) }
        primary = kind == nil ? NSTextField(wrappingLabelWithString: title ?? message) : ToolResultLabel(wrappingLabelWithString: title ?? "")
        secondary = title == nil ? nil : NSTextField(wrappingLabelWithString: message)
        super.init(frame: .zero)
        icon.image = NSImage(systemSymbolName: chrome.symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: ToolMetrics.IconSize.medium, weight: kind == nil ? .regular : .semibold)
        icon.contentTintColor = chrome.color
        icon.setAccessibilityElement(false)
        addSubview(icon)
        primary.font = kind != nil ? ToolFonts.monoLabel : (title == nil ? ToolFonts.body : ToolFonts.label)
        primary.textColor = ToolPalette.textPrimary
        primary.maximumNumberOfLines = 0
        primary.lineBreakMode = .byCharWrapping
        if let kind, let key, let code {
            addSubview(key)
            addSubview(code)
            key.setAccessibilityElement(false)
            code.setAccessibilityElement(false)
            secondary?.setAccessibilityElement(false)
            primary.setAccessibilityLabel("\(kind.title) \(kind.rawValue)：\(primary.stringValue)，\(message)")
        }
        addSubview(primary)
        if let secondary {
            secondary.font = kind == nil ? ToolFonts.body : ToolFonts.caption()
            secondary.textColor = kind == nil ? ToolPalette.textSecondary : chrome.color
            secondary.maximumNumberOfLines = 0
            addSubview(secondary)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func height(for width: CGFloat) -> CGFloat {
        let inset: CGFloat = key == nil ? 0 : 8
        icon.frame = NSRect(x: key == nil ? 0 : 11, y: inset, width: 16, height: 16)
        var x = icon.frame.maxX + 6
        if let key, let code {
            key.frame = NSRect(origin: NSPoint(x: icon.frame.maxX + 9, y: inset), size: key.intrinsicContentSize)
            code.frame = NSRect(origin: NSPoint(x: key.frame.maxX + 5, y: inset), size: code.intrinsicContentSize)
            x = key.frame.minX + 92 + 9
        }
        let available = max(1, width - x - (key == nil ? 0 : 11))
        primary.preferredMaxLayoutWidth = available
        primary.frame = NSRect(x: x, y: inset, width: available, height: ceil(primary.intrinsicContentSize.height))
        if let secondary {
            secondary.preferredMaxLayoutWidth = available
            secondary.frame = NSRect(x: x, y: primary.frame.maxY + (key == nil ? 2 : 3),
                                     width: available, height: ceil(secondary.intrinsicContentSize.height))
        }
        return max(icon.frame.maxY, secondary?.frame.maxY ?? primary.frame.maxY) + inset
    }
}

private enum JWTStatusChrome {
    case informational
    case informationalMuted
    case passed
    case warning
    case failed

    init(_ status: JWTWorkspaceSession.LocalCheckPresentation.Axis.Status) {
        switch status {
        case .informational: self = .informational
        case .passed: self = .passed
        case .warning: self = .warning
        case .failed: self = .failed
        }
    }

    init(_ status: JWTVerifier.VerificationItem.Status) {
        switch status {
        case .informational: self = .informational
        case .passed: self = .passed
        case .warning: self = .warning
        case .failed: self = .failed
        }
    }

    init(_ status: JWTRegisteredClaimInsight.Status) {
        switch status {
        case .informational: self = .informationalMuted
        case .passed: self = .passed
        case .warning: self = .warning
        case .failed: self = .failed
        }
    }

    var symbol: String {
        switch self {
        case .informational: return "info.circle.fill"
        case .informationalMuted: return "info.circle"
        case .passed: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .failed: return "xmark.circle.fill"
        }
    }

    var color: NSColor {
        switch self {
        case .informational: return ToolPalette.accent
        case .informationalMuted: return ToolPalette.textSecondary
        case .passed: return ToolPalette.success
        case .warning: return ToolPalette.warning
        case .failed: return ToolPalette.error
        }
    }
}
