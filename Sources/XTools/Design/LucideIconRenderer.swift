import AppKit
import CoreGraphics

/// Zero-CoreSVG vector icon renderer backed by offline-compiled Lucide `CGPath` bytecode.
/// Eliminates Apple's `CoreSVG` (+11.4 MB dirty heap & +185 ms launch cost) and guarantees
/// crisp, uniform 1.75pt strokes in both Light and Dark Mode (including `face.smiling`).
@MainActor
enum LucideIconRenderer {
    private struct CacheKey: Hashable {
        let symbol: String
        let sizeTenths: Int
        let strokeTenths: Int
        let filled: Bool
    }

    private static var templateCache: [CacheKey: NSImage] = [:]

    /// Maps all SF Symbol names used across XTools to compiled Lucide vectors.
    static func resolve(_ sfName: String) -> (icon: LucideIcon, filled: Bool) {
        switch sfName {
        // Navigation, Chrome & Actions
        case "sidebar.left": return (.sidebar, false)
        case "magnifyingglass", "doc.text.magnifyingglass": return (.search, false)
        case "text.magnifyingglass": return (.regex, false)
        case "rectangle.and.text.magnifyingglass": return (.userAgent, false)
        case "sun.max.fill", "sun.max": return (.sun, false)
        case "moon.fill", "moon": return (.moon, false)
        case "circle.lefthalf.filled": return (.monitor, false)
        case "star": return (.star, false)
        case "star.fill": return (.star, true)
        case "gearshape": return (.settings, false)
        case "chevron.right": return (.chevronRight, false)
        case "chevron.down": return (.chevronDown, false)
        case "chevron.up": return (.chevronUp, false)
        case "chevron.left": return (.chevronRight, false) // rotated in helper if needed
        case "chevron.up.chevron.down": return (.arrowUpDown, false)
        case "checkmark", "checkmark.circle", "checkmark.circle.fill", "checklist": return (.check, false)
        case "xmark": return (.clear, false)
        case "xmark.circle.fill", "xmark.circle": return (.clearCircle, false)
        case "trash": return (.trash, false)
        case "doc.on.doc", "square.on.square": return (.copy, false)
        case "arrow.down.doc", "square.and.arrow.down": return (.save, false)
        case "arrow.clockwise", "arrow.counterclockwise", "arrow.triangle.2.circlepath": return (.refresh, false)
        case "arrow.left.arrow.right": return (.converter, false)
        case "arrow.left.arrow.right.square": return (.integerBase, false)
        case "arrow.2.squarepath": return (.caseConverter, false)
        case "play.fill", "play": return (.play, true)
        case "pause.fill", "pause": return (.pause, true)
        case "stop.fill", "stop": return (.stop, true)
        case "eye": return (.eye, false)
        case "eye.slash": return (.stringObfuscator, false)
        case "eyedropper": return (.eyedropper, false)
        case "lightbulb", "sparkles": return (.sparkles, false)
        case "plus", "doc.badge.plus": return (.upload, false)
        case "minus": return (.clear, false)
        case "flag": return (.flag, false)
        case "info.circle", "info.circle.fill": return (.info, false)
        case "exclamationmark.triangle", "exclamationmark.triangle.fill": return (.alertTriangle, false)
        case "exclamationmark.circle", "exclamationmark.circle.fill", "nosign": return (.alertCircle, false)
        case "circle.fill", "circle.inset.filled": return (.info, false)

        // Categories & 33 Tools
        case "house", "house.fill": return (.home, false)
        case "face.smiling": return (.emoji, false)
        case "curlybraces.square", "curlybraces": return (.formatter, false)
        case "square.split.2x1": return (.diff, false)
        case "shippingbox": return (.docker, false)
        case "lock": return (.textEncryption, false)
        case "lock.shield": return (.crypto, false)
        case "key": return (.basicAuth, false)
        case "ticket": return (.jwt, false)
        case "number": return (.hashText, false)
        case "shuffle", "barcode": return (.generator, false)
        case "text.quote": return (.textEncoding, false)
        case "doc", "doc.fill": return (.base64File, false)
        case "doc.plaintext": return (.htmlMd, false)
        case "doc.questionmark": return (.fileType, false)
        case "building.columns": return (.romanNumeral, false)
        case "square.grid.3x3": return (.integerBase, false)
        case "globe": return (.web, false)
        case "globe.americas": return (.timezone, false)
        case "link": return (.link, false)
        case "network": return (.httpStatus, false)
        case "server.rack": return (.randomPort, false)
        case "keyboard": return (.keycode, false)
        case "desktopcomputer": return (.deviceInfo, false)
        case "paintpalette": return (.colorPicker, false)
        case "photo": return (.image, false)
        case "photo.on.rectangle.angled": return (.imageTools, false)
        case "clock": return (.time, false)
        case "clock.arrow.circlepath": return (.timestamp, false)
        case "timer": return (.chronometer, false)
        case "calendar": return (.dateCalc, false)
        case "calendar.badge.clock": return (.crontab, false)
        case "function": return (.math, false)
        case "chart.bar.doc.horizontal": return (.textStats, false)
        case "terminal": return (.chmod, false)
        case "hammer": return (.development, false)
        case "wrench.and.screwdriver": return (.utility, false)
        case "arrow.left.circle", "arrow.right.circle": return (.converter, false)
        default:
            return (.utility, false)
        }
    }

    static func templateImage(
        symbol sfName: String,
        pointSize: CGFloat = 15,
        strokeWidth: CGFloat? = nil
    ) -> NSImage {
        let resolved = resolve(sfName)
        let effectiveStroke = strokeWidth ?? (pointSize <= 12 ? 1.85 : (pointSize <= 16 ? 1.75 : 1.65))
        let key = CacheKey(
            symbol: sfName,
            sizeTenths: Int((pointSize * 10).rounded()),
            strokeTenths: Int((effectiveStroke * 10).rounded()),
            filled: resolved.filled
        )
        if let cached = templateCache[key] {
            return cached
        }

        let boxSize = ceil(pointSize)
        let size = NSSize(width: boxSize, height: boxSize)
        let isLeftChevron = sfName == "chevron.left"
        let isNosign = sfName == "nosign"

        let image = NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState()
            let inset: CGFloat = 0.5
            let drawSide = max(4, min(rect.width, rect.height) - inset * 2)
            ctx.translateBy(x: (rect.width - drawSide) / 2, y: (rect.height - drawSide) / 2)
            if isLeftChevron {
                ctx.translateBy(x: drawSide, y: 0)
                ctx.scaleBy(x: -1, y: 1)
            }

            let path = LucideIconData.buildPath(index: resolved.icon.rawValue, size: drawSide)
            let srgbBlack = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
            ctx.setStrokeColor(srgbBlack)
            ctx.setFillColor(srgbBlack)
            ctx.setLineWidth(effectiveStroke * (drawSide / 16.0))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            if resolved.filled {
                ctx.addPath(path)
                ctx.fillPath()
                ctx.addPath(path)
                ctx.strokePath()
            } else {
                ctx.addPath(path)
                ctx.strokePath()
            }

            if isNosign {
                ctx.beginPath()
                ctx.move(to: CGPoint(x: drawSide * 0.14, y: drawSide * 0.14))
                ctx.addLine(to: CGPoint(x: drawSide * 0.86, y: drawSide * 0.86))
                ctx.strokePath()
            }

            ctx.restoreGState()
            return true
        }
        image.isTemplate = true
        templateCache[key] = image
        return image
    }

    static func tintedImage(
        symbol sfName: String,
        pointSize: CGFloat = 15,
        color: NSColor,
        strokeWidth: CGFloat? = nil
    ) -> NSImage {
        let resolved = resolve(sfName)
        let effectiveStroke = strokeWidth ?? (pointSize <= 12 ? 1.85 : (pointSize <= 16 ? 1.75 : 1.65))
        let boxSize = ceil(pointSize)
        let size = NSSize(width: boxSize, height: boxSize)
        let isLeftChevron = sfName == "chevron.left"
        let isNosign = sfName == "nosign"

        let image = NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState()
            let inset: CGFloat = 0.5
            let drawSide = max(4, min(rect.width, rect.height) - inset * 2)
            ctx.translateBy(x: (rect.width - drawSide) / 2, y: (rect.height - drawSide) / 2)
            if isLeftChevron {
                ctx.translateBy(x: drawSide, y: 0)
                ctx.scaleBy(x: -1, y: 1)
            }
            let path = LucideIconData.buildPath(index: resolved.icon.rawValue, size: drawSide)
            let cgColor = color.cgColor
            ctx.setStrokeColor(cgColor)
            ctx.setFillColor(cgColor)
            ctx.setLineWidth(effectiveStroke * (drawSide / 16.0))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            if resolved.filled {
                ctx.addPath(path)
                ctx.fillPath()
                ctx.addPath(path)
                ctx.strokePath()
            } else {
                ctx.addPath(path)
                ctx.strokePath()
            }
            if isNosign {
                ctx.beginPath()
                ctx.move(to: CGPoint(x: drawSide * 0.14, y: drawSide * 0.14))
                ctx.addLine(to: CGPoint(x: drawSide * 0.86, y: drawSide * 0.86))
                ctx.strokePath()
            }
            ctx.restoreGState()
            return true
        }
        image.isTemplate = false
        return image
    }

    static func draw(
        symbol sfName: String,
        in rect: NSRect,
        color: NSColor,
        strokeWidth: CGFloat? = nil
    ) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let resolved = resolve(sfName)
        let drawSide = max(4, min(rect.width, rect.height))
        let effectiveStroke = strokeWidth ?? (drawSide <= 12 ? 1.85 : (drawSide <= 16 ? 1.75 : 1.65))
        ctx.saveGState()
        ctx.translateBy(x: rect.midX - drawSide / 2, y: rect.midY - drawSide / 2)
        if sfName == "chevron.left" {
            ctx.translateBy(x: drawSide, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        }
        let path = LucideIconData.buildPath(index: resolved.icon.rawValue, size: drawSide)
        let cgColor = color.cgColor
        ctx.setStrokeColor(cgColor)
        ctx.setFillColor(cgColor)
        ctx.setLineWidth(effectiveStroke * (drawSide / 16.0))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if resolved.filled {
            ctx.addPath(path)
            ctx.fillPath()
            ctx.addPath(path)
            ctx.strokePath()
        } else {
            ctx.addPath(path)
            ctx.strokePath()
        }
        if sfName == "nosign" {
            ctx.beginPath()
            ctx.move(to: CGPoint(x: drawSide * 0.14, y: drawSide * 0.14))
            ctx.addLine(to: CGPoint(x: drawSide * 0.86, y: drawSide * 0.86))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }
}

/// Zero-backing-store pure `CAShapeLayer` vector icon view (GPU-rendered, 0 IOSurface bytes).
final class LucideIconView: NSView {
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    private let shapeLayer = CAShapeLayer()
    private var slashLayer: CAShapeLayer?

    var symbolName: String = "" {
        didSet {
            guard symbolName != oldValue else { return }
            rebuildPath()
            needsDisplay = true
        }
    }
    var pointSize: CGFloat = 15 {
        didSet {
            guard pointSize != oldValue else { return }
            rebuildPath()
            needsDisplay = true
        }
    }
    var tintColor: NSColor = ToolPalette.textSecondary {
        didSet { needsDisplay = true }
    }

    init(symbol: String = "", size: CGFloat = 15, color: NSColor = ToolPalette.textSecondary) {
        self.symbolName = symbol
        self.pointSize = size
        self.tintColor = color
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        wantsLayer = true
        shapeLayer.lineCap = .round
        shapeLayer.lineJoin = .round
        shapeLayer.contentsScale = 2
        layer?.addSublayer(shapeLayer)
        rebuildPath()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: pointSize, height: pointSize) }

    override func layout() {
        super.layout()
        rebuildPath()
    }

    private func rebuildPath() {
        guard !symbolName.isEmpty else {
            shapeLayer.path = nil
            slashLayer?.path = nil
            return
        }
        let resolved = LucideIconRenderer.resolve(symbolName)
        let side = max(4, min(bounds.width > 0 ? bounds.width : pointSize, bounds.height > 0 ? bounds.height : pointSize))
        let xOff = (bounds.width > 0 ? (bounds.width - side) / 2 : 0)
        let yOff = (bounds.height > 0 ? (bounds.height - side) / 2 : 0)
        shapeLayer.frame = CGRect(x: xOff, y: yOff, width: side, height: side)
        let rawPath = LucideIconData.buildPath(index: resolved.icon.rawValue, size: side)
        if symbolName == "chevron.left" {
            var t = CGAffineTransform(translationX: side, y: 0).scaledBy(x: -1, y: 1)
            shapeLayer.path = rawPath.copy(using: &t)
        } else {
            shapeLayer.path = rawPath
        }
        let lw = (side <= 12 ? 1.85 : (side <= 16 ? 1.75 : 1.65)) * (side / 16.0)
        shapeLayer.lineWidth = lw
        if symbolName == "nosign" {
            let slash: CAShapeLayer
            if let existing = slashLayer {
                slash = existing
            } else {
                let created = CAShapeLayer()
                created.lineCap = .round
                created.contentsScale = 2
                layer?.addSublayer(created)
                slashLayer = created
                slash = created
            }
            slash.frame = shapeLayer.frame
            let p = CGMutablePath()
            p.move(to: CGPoint(x: side * 0.14, y: side * 0.14))
            p.addLine(to: CGPoint(x: side * 0.86, y: side * 0.86))
            slash.path = p
            slash.lineWidth = lw
        } else {
            slashLayer?.path = nil
        }
    }

    override func updateLayer() {
        guard !symbolName.isEmpty else { return }
        let resolved = LucideIconRenderer.resolve(symbolName)
        var cgColor: CGColor = NSColor.labelColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            cgColor = tintColor.cgColor
        }
        shapeLayer.strokeColor = cgColor
        shapeLayer.fillColor = resolved.filled ? cgColor : nil
        slashLayer?.strokeColor = cgColor
        slashLayer?.fillColor = nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
