import AppKit
import Combine
import XToolsCore

func colorSliderValueText(_ value: Double, suffix: String) -> String {
    "\(Int(value.rounded()))\(suffix)"
}

@MainActor
final class ColorToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "color-picker"

    static let key = ToolWorkspaceKey<ColorToolWorkspaceModel>(toolID: toolID) { _ in
        ColorToolWorkspaceModel()
    }

    @Published private(set) var state = CSSColorWorkspaceState()

    func send(_ action: CSSColorWorkspaceAction) {
        var next = state
        CSSColorWorkspaceReducer.reduce(state: &next, action: action)
        if next != state { state = next }
    }
}

final class ColorPageController: ToolPageController {
    private let workspace: ColorToolWorkspaceModel
    private lazy var picker = ColorControls(workspace: workspace)
    private lazy var results = ColorResults(owner: self)

    init(workspace: ColorToolWorkspaceModel) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("颜色转换", subtitle: "解析现代 CSS 颜色，统一转换为带 Alpha 的多种格式。",
                                semantic: .naturalHeightShortResultPanel)
        view = page
        page.addSection(ToolPanelView("输入与预览", content: picker)) { [picker] width in
            ToolPanelView.height(forContent: picker.arrange(width - 2 * IndexPanelMetrics.contentPadding))
        }
        page.addSection(ToolPanelView("转换结果", content: results)) { [results] width in
            ToolPanelView.height(forContent: results.arrange(width - 2 * IndexPanelMetrics.contentPadding))
        }
        workspace.$state.sink { [weak self] state in
            self?.picker.display(state)
            self?.results.display(state.formattedValues)
            self?.view.needsLayout = true
        }.store(in: &observations)
    }

    override func setEntryGeneration(_ generation: Int) {
        super.setEntryGeneration(generation)
        picker.setLive(generation > 0)
    }
}

private final class ColorSwatch: ToolSurface {
    var color = NSColor.controlBackgroundColor { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let path = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        path.addClip()
        IndexSliderTrack.checkerboard(in: bounds)
        color.setFill()
        path.fill()
        ToolPalette.border.setStroke()
        path.stroke()
    }
}

private final class ColorControls: ToolSurface {
    private let workspace: ColorToolWorkspaceModel
    private let swatch = ColorSwatch()
    private let input: ToolInputView
    private lazy var pick = ToolActionButton("取色", symbol: "eyedropper", style: .secondary) {
        [weak self] in self?.openPicker()
    }
    private var popover: NSPopover?
    private weak var well: NSColorWell?
    private let warning = NSTextField.toolLabel("结果基于上次有效颜色，当前输入仍未完成或无效。",
                                                font: ToolFonts.body, color: ToolPalette.warning)
    private let gamut = NSTextField.toolLabel("超出 sRGB；HSL 调整将从映射后的显示颜色开始。",
                                              font: ToolFonts.caption(), color: ToolPalette.warning)
    private let panel = ToolSurface()
    private let divider = ToolSurface()
    private var channels: [(label: NSTextField, slider: IndexSlider, value: NSTextField)] = []

    init(workspace: ColorToolWorkspaceModel) {
        self.workspace = workspace
        input = ToolInputView("#7C8CFF、oklch(65% 0.2 40)、color(display-p3 1 0.2 0.1 / 0.8)") {
            workspace.send(.draftChanged($0))
        }
        super.init(frame: .zero)
        swatch.fill = ToolPalette.editorBackground
        swatch.radius = ToolMetrics.CornerRadius.field
        swatch.setAccessibilityElement(true)
        swatch.setAccessibilityRole(.image)
        swatch.setAccessibilityLabel("颜色预览")
        input.field.setAccessibilityLabel("CSS 颜色")
        input.field.setAccessibilityHelp("输入 HEX、命名颜色或现代 CSS 颜色函数")
        pick.setActionLabel("打开系统取色器")
        pick.setAccessibilityHelp("打开系统取色器（包含透明度）")
        warning.setAccessibilityLabel("上次有效颜色提示")
        gamut.setAccessibilityLabel("当前颜色超出 sRGB，HSL 调整将从映射后的显示颜色开始")
        panel.radius = ToolMetrics.CornerRadius.field
        panel.fill = ToolPalette.editorBackground
        panel.stroke = ToolPalette.border
        divider.fill = ToolPalette.border
        [swatch, pick, input, warning, panel].forEach { addSubview($0) }
        panel.addSubview(gamut)
        panel.addSubview(divider)
        for (index, title) in ["色相", "饱和度", "亮度", "Alpha"].enumerated() {
            let slider = IndexSlider(index == 3 ? "Alpha 透明度" : title, range: 0...(index == 0 ? 360 : 100), step: 1) {
                value in
                if index == 3 { workspace.send(.alphaChanged(value / 100)); return }
                var hsl = workspace.state.hsl
                hsl[index] = value
                workspace.send(.hslChanged(hue: hsl.x, saturation: hsl.y, lightness: hsl.z))
            }
            let label = NSTextField.toolLabel(title, font: ToolFonts.bodyPlain, color: ToolPalette.textSecondary)
            let value = NSTextField.toolLabel("", font: ToolFonts.monoLabel)
            value.alignment = .right
            channels.append((label, slider, value))
            [label, slider, value].forEach { panel.addSubview($0) }
        }
        channels[0].slider.track = .gradient((0...6).map {
            NSColor(calibratedHue: Double($0) / 6, saturation: 1, brightness: 1, alpha: 1)
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setLive(_ live: Bool) {
        for channel in channels { channel.slider.isLive = live }
        if !live {
            well?.deactivate()
            popover?.close()
            popover = nil
        }
    }

    private func openPicker() {
        if let popover, popover.isShown { popover.close(); return }
        let popover = NSPopover()
        let controller = NSViewController()
        let view = ToolSurface(frame: CGRect(x: 0, y: 0, width: 206, height: 85))
        let title = NSTextField.toolLabel("系统取色器", font: ToolFonts.groupHeader)
        title.frame = CGRect(x: 12, y: 12, width: 180, height: 18)
        let well = NSColorWell(frame: CGRect(x: 12, y: 38, width: 180, height: 34))
        well.setAccessibilityLabel("系统颜色和透明度")
        well.color = swatch.color
        well.supportsAlpha = true
        well.target = self
        well.action = #selector(picked(_:))
        view.addSubview(title)
        view.addSubview(well)
        controller.view = view
        popover.contentViewController = controller
        popover.behavior = .semitransient
        popover.show(relativeTo: pick.bounds, of: pick, preferredEdge: .minY)
        self.popover = popover
        self.well = well
    }

    @objc private func picked(_ sender: NSColorWell) {
        guard pick.isLive, let color = sender.color.usingColorSpace(.sRGB) else { return }
        workspace.send(.systemColorPicked(red: color.redComponent, green: color.greenComponent,
                                          blue: color.blueComponent, alpha: color.alphaComponent))
    }

    func display(_ state: CSSColorWorkspaceState) {
        input.display(state.draft)
        input.error = state.diagnostic?.message
        warning.isHidden = !state.isUsingLastValidResult
        gamut.isHidden = !state.isMappedToSRGB
        if let color = state.visibleColor {
            swatch.color = mappedColor(color)
            let alpha = String(format: "%.0f%%", color.alpha * 100)
            swatch.setAccessibilityValue("Alpha \(alpha)\(state.isMappedToSRGB ? "，已映射到 sRGB" : "")")
        } else {
            swatch.color = .controlBackgroundColor
            swatch.setAccessibilityValue("尚未输入颜色")
        }
        well?.color = swatch.color
        let hsl = state.hsl
        for (index, value) in [hsl.x, hsl.y, hsl.z, state.alpha * 100].enumerated() {
            let text = colorSliderValueText(value, suffix: index == 0 ? "°" : "%")
            channels[index].value.stringValue = text
            channels[index].slider.display(value, text: text)
        }
        channels[1].slider.track = .gradient([0.0, 100].map { hslColor(hsl.x, $0, hsl.z) })
        channels[2].slider.track = .gradient([0.0, 50, 100].map { hslColor(hsl.x, hsl.y, $0) })
        channels[3].slider.track = .alpha(color: swatch.color)
    }

    private func hslColor(_ hue: Double, _ saturation: Double, _ lightness: Double) -> NSColor {
        guard let color = try? CSSColor(components: SIMD3(hue, saturation, lightness), space: .hsl, alpha: 1) else {
            return .clear
        }
        return mappedColor(color)
    }

    private func mappedColor(_ color: CSSColor) -> NSColor {
        let mapped = CSSColorGamutMapping.sRGB(for: color)
        return NSColor(srgbRed: mapped.components.x, green: mapped.components.y, blue: mapped.components.z, alpha: mapped.alpha)
    }

    func arrange(_ width: CGFloat) -> CGFloat {
        let stacked = width < 480
        swatch.frame = CGRect(x: 0, y: 0, width: 132, height: 132)
        let x: CGFloat = stacked ? 0 : 148
        let w = max(0, width - x)
        var y: CGFloat = stacked ? 148 : 0
        pick.frame = CGRect(x: x, y: y, width: pick.intrinsicContentSize.width, height: ToolMetrics.ControlHeight.field38)
        input.frame = CGRect(x: pick.frame.maxX + 8, y: y, width: max(0, width - pick.frame.maxX - 8),
                             height: input.height(forWidth: w))
        y = input.frame.maxY + 12
        if !warning.isHidden {
            warning.frame = CGRect(x: x, y: y, width: w, height: 18)
            y += 30
        }
        var rowY: CGFloat = 12
        if !gamut.isHidden {
            gamut.frame = CGRect(x: 12, y: rowY, width: max(0, w - 24), height: 18)
            rowY += 28
        }
        for (index, row) in channels.enumerated() {
            if index == 3 {
                divider.frame = CGRect(x: 12, y: rowY, width: max(0, w - 24), height: 1)
                rowY += 12
            }
            row.label.frame = CGRect(x: 12, y: rowY + 4, width: 64, height: 18)
            row.slider.frame = CGRect(x: 88, y: rowY, width: max(0, w - 160), height: 24)
            row.value.frame = CGRect(x: w - 60, y: rowY + 4, width: 48, height: 18)
            rowY += 36
        }
        panel.frame = CGRect(x: x, y: y, width: w, height: rowY)
        return panel.frame.maxY
    }
}

private final class ColorResults: ToolSurface {
    private weak var owner: ToolPageController?
    private var rows: [ColorResultRow] = []
    private var common = 0
    private var expanded = false
    private var empty = ToolResultStatus()
    private var advancedEmpty = ToolResultStatus()
    private let summary = NSTextField.toolLabel("", font: ToolFonts.caption(), color: ToolPalette.textSecondary)
    private lazy var toggle: ToolActionButton = ToolActionButton("更多颜色空间", symbol: "chevron.right", style: .quiet) { [weak self] in
        guard let self else { return }
        expanded.toggle()
        toggle.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
        toggle.setAccessibilityExpanded(expanded)
        owner?.view.needsLayout = true
    }

    init(owner: ToolPageController) {
        self.owner = owner
        super.init(frame: .zero)
        for status in [empty, advancedEmpty] {
            status.display(IndexEmptyStateCopy.autoShow("有效 CSS 颜色"), title: "无结果", icon: "paintpalette")
            addSubview(status)
        }
        addSubview(toggle)
        addSubview(summary)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ values: [CSSColorFormattedValue]) {
        let first = values.filter { $0.group == .common }
        let all = first + values.filter { $0.group == .perceptual } + values.filter { $0.group == .extended }
        common = first.count
        while rows.count > all.count { rows.removeLast().removeFromSuperview() }
        for (index, value) in all.enumerated() {
            if rows.count == index {
                let row = ColorResultRow(owner: owner)
                addSubview(row)
                rows.append(row)
            }
            rows[index].display(value)
        }
        summary.stringValue = all.count == common ? "输入颜色后显示 Lab、OKLCH、color() 等格式"
            : "Lab、OKLCH、color() 等 \(all.count - common) 种格式"
    }

    func arrange(_ width: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        empty.isHidden = common > 0
        if !empty.isHidden {
            empty.frame = CGRect(x: 0, y: y, width: width, height: 70)
            y += 70
        }
        for row in rows.prefix(common) { y += row.place(at: y, width: width) }
        toggle.frame = CGRect(x: 0, y: y + 4, width: toggle.intrinsicContentSize.width, height: 28)
        summary.isHidden = expanded
        summary.frame = CGRect(x: toggle.frame.maxX + 8, y: y + 10, width: max(0, width - toggle.frame.maxX - 8), height: 18)
        y += 36
        for row in rows.dropFirst(common) {
            row.isHidden = !expanded
            if expanded { y += row.place(at: y, width: width) }
        }
        advancedEmpty.isHidden = !expanded || common != rows.count
        if !advancedEmpty.isHidden {
            advancedEmpty.frame = CGRect(x: 0, y: y, width: width, height: 70)
            y += 70
        }
        return y
    }
}

private final class ColorResultRow: ToolSurface {
    private let label = NSTextField.toolLabel("", font: ToolFonts.label, color: ToolPalette.textSecondary)
    private let value = ToolResultLabel(wrappingLabelWithString: "")
    private let mapped = NSTextField.toolLabel("映射到 sRGB", font: ToolFonts.caption(), color: ToolPalette.warning)
    private weak var owner: ToolPageController?
    private var fullText = ""
    private lazy var copyButton: ToolActionButton = ToolActionButton("复制", symbol: IndexActionSymbol.copy, style: .icon) { [weak self] in
        guard let self else { return }
        owner?.copyText(fullText, from: copyButton)
    }

    init(owner: ToolPageController?) {
        self.owner = owner
        super.init(frame: .zero)
        value.font = ToolFonts.monoLabel
        value.textColor = ToolPalette.textPrimary
        value.isSelectable = true
        value.lineBreakMode = .byCharWrapping
        [label, value, mapped, copyButton].forEach { addSubview($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ item: CSSColorFormattedValue) {
        fullText = item.text
        label.stringValue = item.label
        value.stringValue = item.label == "HSL" || item.label == "HWB"
            ? item.text.replacingOccurrences(of: #"(\.\d)\d+"#, with: "$1", options: .regularExpression)
            : item.text
        value.setAccessibilityLabel("\(item.label) 结果")
        value.setAccessibilityValue(item.text)
        mapped.isHidden = item.mappingStatus != .mappedToSRGB
        copyButton.setActionLabel("复制 \(item.label)")
    }

    func place(at y: CGFloat, width: CGFloat) -> CGFloat {
        let trailing: CGFloat = mapped.isHidden ? 34 : 124
        value.preferredMaxLayoutWidth = max(1, width - 98 - trailing)
        let h = max(36, value.intrinsicContentSize.height + 16)
        frame = CGRect(x: 0, y: y, width: width, height: h)
        label.frame = CGRect(x: 0, y: h / 2 - 8, width: 88, height: 16)
        value.frame = CGRect(x: 98, y: 8, width: value.preferredMaxLayoutWidth, height: h - 16)
        mapped.frame = CGRect(x: width - 114, y: h / 2 - 8, width: 80, height: 16)
        copyButton.frame = CGRect(x: width - 24, y: h / 2 - 12, width: 24, height: 24)
        return h
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        ToolPalette.border.setFill()
        CGRect(x: 0, y: bounds.height - 0.5, width: bounds.width, height: 0.5).fill()
    }
}
