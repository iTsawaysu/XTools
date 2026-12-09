import AppKit
import Combine

/// 设置使用所属窗口的偏好和导航会话。面板只在展示期间存活。
@MainActor
final class RootPreferencesSheet: NSPanel {
    private let defaults: UserDefaults
    private let model: RootViewModel
    private let resume = PreferencesSwitch()
    private var resumeObservation: AnyCancellable?
    private var themeObservation: AnyCancellable?

    init(defaults: UserDefaults, model: RootViewModel) {
        self.defaults = defaults
        self.model = model
        let frame = NSRect(x: 0, y: 0, width: 440, height: 280)
        super.init(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        title = "设置"
        titleVisibility = .hidden
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        let selected = AppThemePreference(preferenceValue: defaults.string(forKey: AppThemePreference.defaultsKey) ?? "")
        selected.apply(to: self)
        let panel = ToolSurface(frame: frame)
        panel.fill = ToolPalette.panelBackground
        contentView = panel

        func label(_ text: String, _ y: CGFloat, _ font: NSFont, _ color: NSColor = ToolPalette.textPrimary,
                   x: CGFloat = 24, width: CGFloat = 310) {
            let field = NSTextField.toolLabel(text, font: font, color: color)
            field.frame = NSRect(x: x - 2, y: y, width: width, height: field.intrinsicContentSize.height)
            panel.addSubview(field)
        }
        label("设置", 24, ToolFonts.sectionHeader)
        label("调整 XTools 的外观和启动行为。", 47, ToolFonts.body, ToolPalette.textSecondary)
        let done = ToolActionButton("完成", style: .primary) { [weak self] in self?.finish() }
        done.frame = NSRect(origin: NSPoint(x: 416 - done.intrinsicContentSize.width, y: 24), size: done.intrinsicContentSize)
        defaultButtonCell = done.cell as? NSButtonCell
        panel.addSubview(done)

        for y in [82.0, 177.5] {
            let divider = ToolSurface(frame: NSRect(x: 24, y: y, width: 392, height: 0.5))
            divider.strokeWidth = 0
            divider.fill = ToolPalette.border
            divider.setAccessibilityElement(false)
            panel.addSubview(divider)
        }

        label("外观", 102.5, ToolFonts.label, ToolPalette.textSecondary)
        label("主题", 136, ToolFonts.bodyMedium())
        let themes = PreferencesThemePicker(selected: selected) { [weak self] preference in
            guard let self else { return }
            self.defaults.set(preference.preferenceValue, forKey: AppThemePreference.defaultsKey)
            preference.apply(to: self)
            if let parent = self.sheetParent { preference.apply(to: parent) }
        }
        themes.setFrameOrigin(NSPoint(x: 416 - themes.frame.width, y: 127.5))
        panel.addSubview(themes)
        themeObservation = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: defaults)
            .receive(on: RunLoop.main)
            .sink { [weak self, weak themes] _ in
                guard let self, self.sheetParent != nil else { return }
                let value = self.defaults.string(forKey: AppThemePreference.defaultsKey) ?? ""
                let preference = AppThemePreference(preferenceValue: value)
                themes?.select(preference, animated: !ToolMotion.systemReduceMotionEnabled)
                preference.apply(to: self)
            }

        label("启动时继续上次工具", 196.5, ToolFonts.bodyMedium())
        label("关闭时，XTools 会直接打开个人工作台。", 214, ToolFonts.caption(), ToolPalette.textSecondary)
        resume.frame = NSRect(x: 382, y: 200, width: 34, height: 24)
        resume.target = self
        resume.action = #selector(changeResume)
        panel.addSubview(resume)
        resumeObservation = model.$autoResumeLastTool.removeDuplicates().sink { [weak resume] enabled in
            resume?.display(enabled)
        }

        let lock = NSImageView(frame: NSRect(x: 24, y: 242, width: 12, height: 14))
        lock.image = NSImage(systemSymbolName: "lock.shield", accessibilityDescription: nil)
        lock.contentTintColor = ToolPalette.textTertiary
        lock.setAccessibilityElement(false)
        panel.addSubview(lock)
        label("所有设置只保存在本机。", 242, ToolFonts.caption(), ToolPalette.textTertiary, x: 42, width: 216)
        let about = NSButton(title: "关于 XTools", target: NSApp, action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        about.isBordered = false
        about.attributedTitle = NSAttributedString(string: about.title, attributes: [
            .font: ToolFonts.caption(), .foregroundColor: ToolPalette.textSecondary
        ])
        let width = ceil(about.attributedTitle.size().width) + 2
        about.frame = NSRect(x: 417 - width, y: 240, width: width, height: 18)
        panel.addSubview(about)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let versionLabel = NSTextField.toolLabel("版本 \(version)", font: ToolFonts.caption(), color: ToolPalette.textTertiary)
        versionLabel.alignment = .right
        versionLabel.frame = NSRect(x: 265, y: 242, width: about.frame.minX - 269, height: 16)
        panel.addSubview(versionLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func present(in parent: NSWindow) {
        parent.beginSheet(self)
        // 挂接工作表时 AppKit 会重置默认按钮的等效键。
        defaultButtonCell?.keyEquivalent = "\r"
    }

    @objc private func changeResume() { model.autoResumeLastTool = resume.state == .on }

    override func keyDown(with event: NSEvent) {
        if event.isPlainEscape { cancelOperation(nil) }
        else { super.keyDown(with: event) }
    }

    private func finish() { sheetParent?.endSheet(self, returnCode: .OK) }
    override func cancelOperation(_ sender: Any?) { sheetParent?.endSheet(self, returnCode: .cancel) }
}

private final class PreferencesSwitch: NSButton {
    private let thumb = ToolSurface()
    private var lastValue: Bool?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setButtonType(.switch)
        isBordered = false
        title = ""
        setAccessibilityLabel("启动时继续上次工具")
        thumb.radius = 7
        thumb.strokeWidth = 0
        thumb.setAccessibilityElement(false)
        addSubview(thumb)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    func display(_ enabled: Bool) {
        state = enabled ? .on : .off
        thumb.fill = enabled ? ToolPalette.accent : ToolPalette.textSecondary
        let frame = NSRect(x: enabled ? 17 : 3, y: 5, width: 14, height: 14)
        if lastValue != nil && !ToolMotion.systemReduceMotionEnabled {
            ToolMotion.AppKitPreset.controlFeedback.animate {
                thumb.animator().frame = frame
            }
        } else {
            thumb.frame = frame
        }
        lastValue = enabled
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 2.5), xRadius: 10, yRadius: 10)
        (state == .on ? ToolPalette.accentSoft : ToolPalette.editorBackground).setFill()
        shape.fill()
        (state == .on ? ToolPalette.accentBorder : ToolPalette.strongBorder).setStroke()
        shape.stroke()
    }
}

private final class PreferencesThemePicker: ToolSurface {
    private let cursor = ToolSurface()
    private var buttons: [ToolActionButton] = []
    private var selection: AppThemePreference?

    init(selected: AppThemePreference, onSelect: @escaping (AppThemePreference) -> Void) {
        super.init(frame: .zero)
        fill = ToolPalette.editorBackground
        stroke = ToolPalette.border
        strokeWidth = 1
        radius = ToolMetrics.CornerRadius.field
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("主题")
        cursor.fill = ToolPalette.elevatedBackground
        cursor.radius = ToolMetrics.CornerRadius.nestedControl
        cursor.strokeWidth = 0
        cursor.wantsLayer = true
        cursor.setAccessibilityElement(false)
        addSubview(cursor)
        var x: CGFloat = 2
        for theme in AppThemePreference.allCases {
            let button = ToolActionButton(theme.menuTitle, style: .segment) { [weak self] in
                self?.select(theme, animated: !ToolMotion.systemReduceMotionEnabled)
                onSelect(theme)
            }
            button.frame = NSRect(origin: NSPoint(x: x, y: 2), size: button.intrinsicContentSize)
            x = button.frame.maxX + 2
            buttons.append(button)
            addSubview(button)
        }
        setFrameSize(NSSize(width: x, height: ToolMetrics.ControlHeight.compact28 + 4))
        select(selected, animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func select(_ theme: AppThemePreference, animated: Bool) {
        guard theme != selection else { return }
        let previous = selection
        selection = theme
        for (button, item) in zip(buttons, AppThemePreference.allCases) {
            if animated && (item == previous || item == theme) {
                let fade = CATransition()
                fade.duration = ToolMotion.Duration.labelXfade
                button.layer?.add(fade, forKey: "selection")
            }
            button.state = theme == item ? .on : .off
            button.setAccessibilitySelected(theme == item)
            guard theme == item else { continue }
            if animated {
                let stretch = CAKeyframeAnimation(keyPath: "transform.scale.x")
                stretch.duration = ToolMotion.Duration.base
                stretch.values = [1, ToolMotion.SegmentedCursor.stretchPeak, 1]
                stretch.calculationMode = .cubic
                cursor.layer?.add(stretch, forKey: "stretch")
                ToolMotion.AppKitPreset.segmentedCursor.animate {
                    cursor.animator().frame = button.frame
                }
            } else {
                cursor.frame = button.frame
            }
        }
    }
}
