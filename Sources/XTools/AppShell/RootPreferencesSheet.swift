import AppKit
import Combine

@MainActor
final class RootPreferencesSheet: NSPanel {
    private let defaults: UserDefaults
    private let model: RootViewModel
    private let resume = ToolCapsuleSwitch(accessibilityLabel: "启动时继续上次工具")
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
        let done = ToolActionButton("完成", style: .secondary) { [weak self] in self?.finish() }
        done.frame = NSRect(origin: NSPoint(x: 416 - done.intrinsicContentSize.width, y: 24), size: done.intrinsicContentSize)
        defaultButtonCell = done.cell as? NSButtonCell
        panel.addSubview(done)

        for ruleY in [80.0, 224.0] as [CGFloat] {
            let rule = ToolSurface(frame: NSRect(x: 24, y: ruleY, width: 392, height: 0.5))
            rule.fill = ToolPalette.border
            rule.strokeWidth = 0
            rule.setAccessibilityElement(false)
            panel.addSubview(rule)
        }

        label("外观", 96, ToolFonts.label, ToolPalette.textSecondary)
        label("主题", 128, ToolFonts.bodyMedium())
        weak var themesRef: NumberConversionOptions?
        let themes = NumberConversionOptions(
            items: AppThemePreference.allCases.map { ($0.rawValue, $0.menuTitle) },
            accessibilityLabel: "主题"
        ) { [weak self] raw in
            guard let self, let preference = AppThemePreference(rawValue: raw) else { return }
            themesRef?.select(preference.rawValue, reduceMotion: ToolMotion.systemReduceMotionEnabled)
            self.defaults.set(preference.preferenceValue, forKey: AppThemePreference.defaultsKey)
            preference.apply(to: self)
            if let parent = self.sheetParent { preference.apply(to: parent) }
        }
        themesRef = themes
        themes.select(selected.rawValue, reduceMotion: true)
        let themeSize = themes.intrinsicContentSize
        themes.frame = NSRect(origin: NSPoint(x: 416 - themeSize.width, y: 120), size: themeSize)
        panel.addSubview(themes)
        themeObservation = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: defaults)
            .receive(on: RunLoop.main)
            .sink { [weak self, weak themes] _ in
                guard let self, self.sheetParent != nil else { return }
                let value = self.defaults.string(forKey: AppThemePreference.defaultsKey) ?? ""
                let preference = AppThemePreference(preferenceValue: value)
                themes?.select(preference.rawValue, reduceMotion: ToolMotion.systemReduceMotionEnabled)
                preference.apply(to: self)
            }

        label("启动时继续上次工具", 180, ToolFonts.bodyMedium())
        label("关闭时，XTools 会直接打开个人工作台。", 198, ToolFonts.caption(), ToolPalette.textSecondary)
        resume.frame = NSRect(x: 382, y: 184, width: 34, height: 24)
        resume.target = self
        resume.action = #selector(changeResume)
        panel.addSubview(resume)
        resumeObservation = model.$autoResumeLastTool.removeDuplicates().sink { [weak resume] enabled in
            resume?.display(enabled)
        }

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        label("版本 \(version)", 242, ToolFonts.caption(), ToolPalette.textTertiary, x: 24, width: 180)
        let about = ToolActionButton("关于 XTools", style: .quiet) {
            NSApp.orderFrontStandardAboutPanel(nil)
        }
        let aboutSize = about.intrinsicContentSize
        about.frame = NSRect(x: 416 - aboutSize.width, y: 236, width: aboutSize.width, height: aboutSize.height)
        panel.addSubview(about)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func present(in parent: NSWindow) {
        parent.beginSheet(self)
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
