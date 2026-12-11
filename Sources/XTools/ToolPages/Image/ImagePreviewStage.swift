import AppKit

enum IndexImagePreviewReplacementMotion {
    case animated
    case immediate
}

enum IndexImagePreviewStageMetrics {
    static let defaultMaxDisplayWidth: CGFloat = 720
    static let defaultMaxDisplayHeight: CGFloat = 480
}

final class IndexImagePreviewStage: ToolSurface {
    private let imageView = NSImageView()
    private let placeholder = NSTextField.toolLabel("", font: ToolFonts.bodyPlain, color: ToolPalette.textSecondary)
    var maximumWidth = IndexImagePreviewStageMetrics.defaultMaxDisplayWidth
    var maximumHeight = IndexImagePreviewStageMetrics.defaultMaxDisplayHeight

    override init(frame: NSRect) {
        super.init(frame: frame)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = ToolMetrics.CornerRadius.field
        imageView.layer?.masksToBounds = true
        imageView.layer?.borderWidth = 0.5
        placeholder.alignment = .center
        addSubview(imageView)
        addSubview(placeholder)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        imageView.layer?.borderColor = ToolPalette.border.cgColor
    }

    func display(_ image: NSImage?, label: String, value: String, placeholder: String,
                 motion: IndexImagePreviewReplacementMotion = .animated) {
        let changed = image !== imageView.image
        let animated = motion == .animated && image != nil && window != nil && !ToolMotion.systemReduceMotionEnabled
        if changed || !animated {
            imageView.layer?.removeAnimation(forKey: kCATransition)
            imageView.layer?.removeAnimation(forKey: "imageScale")
        }
        if changed { imageView.image = image }
        if changed && animated {
            let reveal = ToolMotion.AppKitPreset.imageReveal
            let fade = CATransition()
            fade.duration = reveal.duration
            fade.timingFunction = reveal.timingFunction
            imageView.layer?.add(fade, forKey: kCATransition)
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = ToolMotion.Scale.imageReveal
            scale.toValue = 1
            scale.duration = reveal.duration
            scale.timingFunction = reveal.timingFunction
            imageView.layer?.add(scale, forKey: "imageScale")
        }
        imageView.layer?.borderColor = ToolPalette.border.cgColor
        imageView.isHidden = image == nil
        imageView.setAccessibilityLabel(label)
        imageView.setAccessibilityValue(value)
        self.placeholder.isHidden = image != nil
        self.placeholder.stringValue = placeholder
        needsLayout = true
    }

    override func layout() {
        super.layout()
        placeholder.frame = CGRect(x: 0, y: bounds.midY - 10, width: bounds.width, height: 20)
        guard let size = imageView.image?.size, size.width > 0, size.height > 0 else { return }
        let scale = min(min(bounds.width, maximumWidth) / size.width, min(bounds.height, maximumHeight) / size.height)
        let width = size.width * scale
        let height = size.height * scale
        imageView.frame = CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }
}
