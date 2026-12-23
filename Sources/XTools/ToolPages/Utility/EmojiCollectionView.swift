import AppKit
import Darwin
import XToolsCore
import QuartzCore

struct IndexEmojiCollectionSnapshot: Equatable {
    struct Item: Equatable, Identifiable {
        let id: String
        let glyph: String
        private let entry: EmojiEntry?
        private let explicitHelpText: String?

        var helpText: String {
            explicitHelpText ?? entry?.helpText(for: glyph) ?? ""
        }

        init(id: String, glyph: String, helpText: String) {
            self.id = id
            self.glyph = glyph
            self.entry = nil
            self.explicitHelpText = helpText
        }

        init(id: String, glyph: String, entry: EmojiEntry) {
            self.id = id
            self.glyph = glyph
            self.entry = entry
            self.explicitHelpText = nil
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            guard lhs.id == rhs.id && lhs.glyph == rhs.glyph else { return false }
            if let lExplicit = lhs.explicitHelpText, let rExplicit = rhs.explicitHelpText {
                return lExplicit == rExplicit
            }
            if let lEntry = lhs.entry, let rEntry = rhs.entry {
                return lEntry.base == rEntry.base && lEntry.name == rEntry.name
            }
            return lhs.helpText == rhs.helpText
        }
    }

    struct Section: Equatable, Identifiable {
        let id: String
        let groupTitle: String?
        let subsectionTitle: String?
        let startsGroup: Bool
        let items: [Item]
    }

    let sections: [Section]

    var isSectioned: Bool {
        sections.count > 1 || sections.first?.subsectionTitle != nil
    }

    static func flat(entries: [EmojiEntry], tone: Unicode.Scalar?) -> Self {
        IndexEmojiCollectionSnapshot(sections: [
            Section(
                id: "flat",
                groupTitle: nil,
                subsectionTitle: nil,
                startsGroup: false,
                items: entries.map { entry in
                    let glyph = EmojiCatalog.apply(tone: tone, to: entry)
                    return Item(
                        id: entry.base,
                        glyph: glyph,
                        entry: entry
                    )
                }
            )
        ])
    }

    static func sectioned(sections: [EmojiSection], tone: Unicode.Scalar?) -> Self {
        var projected: [Section] = []
        for section in sections {
            for (subsectionIndex, subsection) in section.subsections.enumerated() {
                projected.append(
                    Section(
                        id: "\(section.name)/\(subsection.name)/\(subsectionIndex)",
                        groupTitle: subsectionIndex == 0 ? section.name : nil,
                        subsectionTitle: subsection.name,
                        startsGroup: subsectionIndex == 0,
                        items: subsection.entries.enumerated().map { index, entry in
                            let glyph = EmojiCatalog.apply(tone: tone, to: entry)
                            return Item(
                                id: "\(section.name)/\(subsection.name)/\(index)/\(entry.base)",
                                glyph: glyph,
                                entry: entry
                            )
                        }
                    )
                )
            }
        }
        return IndexEmojiCollectionSnapshot(sections: projected)
    }
}

@MainActor
final class IndexEmojiCollectionView: NSScrollView {
    private var onViewportSizeChange: (() -> Void)?
    private var onViewportBoundsChange: (() -> Void)?
    private var previousViewportSize = NSSize.zero

    override func layout() {
        super.layout()
        let viewportSize = contentSize
        guard viewportSize != previousViewportSize else { return }
        previousViewportSize = viewportSize
        onViewportSizeChange?()
    }

    override func reflectScrolledClipView(_ cView: NSClipView) {
        super.reflectScrolledClipView(cView)
        onViewportBoundsChange?()
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource {
        private let collectionView = IndexEmojiCollectionDocumentView()
        private let layout = NSCollectionViewFlowLayout()
        private let flowLayoutDelegate = IndexEmojiCollectionFlowLayoutDelegate()
        private let pointerLocationProvider: IndexEmojiCollectionPointerLocationProvider
        private var currentSnapshot: IndexEmojiCollectionSnapshot?
        private var lastScrollResetIdentity: String?
        private var hoveredIndexPath: IndexPath?
        private let items = NSHashTable<IndexEmojiCollectionItem>.weakObjects()
        private let buttons = NSHashTable<IndexEmojiCollectionButton>.weakObjects()
        private var reduceMotion = false
        private var isLive = true
        private var onCopy: @MainActor (String) -> Void
        private var needsLayoutRefresh = true
        private var lastViewportWidth: CGFloat = 0
        private var lastViewportHeight: CGFloat = 0
        private var isRefreshingLayout = false
        private var isLiveScrolling = false
        private var isUnloadedWhileParked = false
        private var parkedScrollOrigin = NSPoint.zero
        private var itemReuseEpoch = 0
        private var currentItemIdentifier: NSUserInterfaceItemIdentifier {
            NSUserInterfaceItemIdentifier("IndexEmojiCollectionItem.\(itemReuseEpoch)")
        }
        private nonisolated(unsafe) var liveScrollObservers: [any NSObjectProtocol] = []

        init(
            onCopy: @escaping @MainActor (String) -> Void,
            pointerLocationProvider: @escaping IndexEmojiCollectionPointerLocationProvider = {
                $0.currentPointerLocation
            }
        ) {
            self.onCopy = onCopy
            self.pointerLocationProvider = pointerLocationProvider
            super.init()
            collectionView.onPointerLocationChange = { [weak self] point in
                guard let self, !self.isLiveScrolling else { return }
                self.updatePointerLocation(point, animated: true)
            }
        }

        deinit {
            for observer in liveScrollObservers {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        func makeScrollView() -> NSScrollView {
            layout.itemSize = IndexEmojiCollectionMetrics.itemSize
            layout.minimumInteritemSpacing = 4
            layout.minimumLineSpacing = 4
            layout.sectionInset = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
            layout.headerReferenceSize = .zero
            layout.estimatedItemSize = .zero

            collectionView.collectionViewLayout = layout
            collectionView.dataSource = self
            collectionView.backgroundColors = [.clear]
            collectionView.isSelectable = false
            collectionView.register(
                IndexEmojiCollectionItem.self,
                forItemWithIdentifier: currentItemIdentifier
            )
            collectionView.register(
                IndexEmojiCollectionHeader.self,
                forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                withIdentifier: IndexEmojiCollectionHeader.identifier
            )

            let scrollView = IndexEmojiCollectionView()
            scrollView.drawsBackground = false
            scrollView.contentView.drawsBackground = false
            scrollView.hasHorizontalScroller = false
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            scrollView.scrollerStyle = .overlay
            scrollView.horizontalScrollElasticity = .none
            scrollView.verticalScrollElasticity = .automatic
            scrollView.documentView = collectionView
            collectionView.frame = NSRect(origin: .zero, size: scrollView.contentSize)
            scrollView.onViewportSizeChange = { [weak self, weak scrollView] in
                guard let self, let scrollView else { return }
                self.resizeCollectionView(in: scrollView)
                self.reconcilePointerLocation(animated: false)
            }
            scrollView.onViewportBoundsChange = { [weak self] in
                guard let self, !self.isLiveScrolling else { return }
                self.reconcilePointerLocation(animated: true)
            }
            let center = NotificationCenter.default
            liveScrollObservers.append(center.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isLiveScrolling = true
                    self?.setHoveredIndexPath(nil, animated: false)
                }
            })
            liveScrollObservers.append(center.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isLiveScrolling = false
                    self?.reconcilePointerLocation(animated: false)
                }
            })

            return scrollView
        }

        func update(
            scrollView: NSScrollView,
            snapshot: IndexEmojiCollectionSnapshot,
            scrollResetIdentity: String,
            reduceMotion: Bool,
            isLive: Bool = true,
            onCopy: (@MainActor (String) -> Void)? = nil
        ) {
            let motionChanged = self.reduceMotion != reduceMotion
            self.reduceMotion = reduceMotion
            let liveChanged = self.isLive != isLive
            self.isLive = isLive
            if let onCopy { self.onCopy = onCopy }
            let changed = currentSnapshot != snapshot
            let shouldResetScroll = lastScrollResetIdentity != nil
                && lastScrollResetIdentity != scrollResetIdentity
            if changed || !isLive {
                setHoveredIndexPath(nil, animated: false)
            }
            currentSnapshot = snapshot
            lastScrollResetIdentity = scrollResetIdentity
            configureLayout(for: snapshot)

            if liveChanged && !isLive {
                isLiveScrolling = false
                parkedScrollOrigin = scrollView.contentView.bounds.origin
                for button in buttons.allObjects { button.park() }
                let oldIdentifier = currentItemIdentifier
                isUnloadedWhileParked = true
                collectionView.reloadData()
                collectionView.collectionViewLayout?.invalidateLayout()
                collectionView.setFrameSize(.zero)
                collectionView.layoutSubtreeIfNeeded()
                // Unregister old reuse identifier, detach recycled subviews, and rotate epoch so AppKit releases all 170+ cached items + ImageIO bitmaps
                collectionView.register(nil as AnyClass?, forItemWithIdentifier: oldIdentifier)
                for subview in collectionView.subviews {
                    subview.removeFromSuperview()
                }
                itemReuseEpoch &+= 1
                collectionView.register(
                    IndexEmojiCollectionItem.self,
                    forItemWithIdentifier: currentItemIdentifier
                )
                needsLayoutRefresh = true
                malloc_zone_pressure_relief(nil, 0)
                return
            }
            let restoringFromPark = isUnloadedWhileParked && isLive
            if restoringFromPark {
                isUnloadedWhileParked = false
            }
            if changed || restoringFromPark {
                collectionView.reloadData()
                collectionView.collectionViewLayout?.invalidateLayout()
                needsLayoutRefresh = true
            } else if isLive && (motionChanged || liveChanged) {
                for item in items.allObjects {
                    guard let path = collectionView.indexPath(for: item),
                          let model = currentSnapshot?.sections[safe: path.section]?.items[safe: path.item] else {
                        continue
                    }
                    item.configure(
                        model: model,
                        isHovering: hoveredIndexPath == path,
                        reduceMotion: reduceMotion,
                        isLive: isLive,
                        onCopy: self.onCopy
                    )
                }
            }
            resizeCollectionView(in: scrollView)
            if shouldResetScroll, scrollView.contentView.bounds.minY > 0 {
                scrollView.contentView.scroll(to: .zero)
                parkedScrollOrigin = .zero
            } else if restoringFromPark, !shouldResetScroll, parkedScrollOrigin.y > 0 {
                scrollView.contentView.scroll(to: parkedScrollOrigin)
            }
            reconcilePointerLocation(animated: false)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        func setInteraction(in scrollView: NSScrollView, isLive: Bool, reduceMotion: Bool) {
            guard self.isLive != isLive || self.reduceMotion != reduceMotion,
                  let currentSnapshot, let lastScrollResetIdentity else { return }
            update(scrollView: scrollView, snapshot: currentSnapshot, scrollResetIdentity: lastScrollResetIdentity,
                   reduceMotion: reduceMotion, isLive: isLive)
        }

        private func configureLayout(for snapshot: IndexEmojiCollectionSnapshot) {
            if snapshot.isSectioned {
                flowLayoutDelegate.snapshot = snapshot
                collectionView.delegate = flowLayoutDelegate
            } else {
                flowLayoutDelegate.snapshot = nil
                collectionView.delegate = nil
            }
        }

        private func resizeCollectionView(in scrollView: NSScrollView) {
            let viewportSize = scrollView.contentSize
            guard viewportSize.width > 0, viewportSize.height > 0 else { return }

            let widthChanged = abs(lastViewportWidth - viewportSize.width) > 0.5
            let heightChanged = abs(lastViewportHeight - viewportSize.height) > 0.5
            guard (widthChanged || heightChanged || needsLayoutRefresh), !isRefreshingLayout else { return }

            isRefreshingLayout = true
            defer { isRefreshingLayout = false }
            lastViewportWidth = viewportSize.width
            lastViewportHeight = viewportSize.height

            if widthChanged || abs(collectionView.frame.width - viewportSize.width) > 0.5 {
                collectionView.setFrameSize(
                    NSSize(width: viewportSize.width, height: max(collectionView.frame.height, viewportSize.height))
                )
                layout.invalidateLayout()
            }

            let contentHeight = layout.collectionViewContentSize.height
            let targetHeight = max(viewportSize.height, contentHeight)
            if abs(collectionView.frame.height - targetHeight) > 0.5 {
                collectionView.setFrameSize(
                    NSSize(width: viewportSize.width, height: targetHeight)
                )
            }
            needsLayoutRefresh = false
        }

        func debugUpdatePointerLocation(_ point: NSPoint?) {
            updatePointerLocation(point, animated: false)
        }

        var debugHoveredIndexPath: IndexPath? {
            hoveredIndexPath
        }

        var debugVisibleHoveredItemCount: Int {
            collectionView.visibleItems().compactMap { $0 as? IndexEmojiCollectionItem }
                .filter(\.isHovering)
                .count
        }

        private func updatePointerLocation(_ point: NSPoint?, animated: Bool) {
            let nextIndexPath = isLive ? point.flatMap { collectionView.indexPathForItem(at: $0) } : nil
            setHoveredIndexPath(nextIndexPath, animated: animated)
        }

        private func reconcilePointerLocation(animated: Bool) {
            updatePointerLocation(pointerLocationProvider(collectionView), animated: animated)
        }

        private func setHoveredIndexPath(_ nextIndexPath: IndexPath?, animated: Bool) {
            guard hoveredIndexPath != nextIndexPath else { return }

            if let hoveredIndexPath,
               let item = collectionView.item(at: hoveredIndexPath) as? IndexEmojiCollectionItem {
                item.setHovering(false, animated: animated)
            }
            hoveredIndexPath = nextIndexPath
            if let nextIndexPath,
               let item = collectionView.item(at: nextIndexPath) as? IndexEmojiCollectionItem {
                item.setHovering(true, animated: animated)
            }
        }

        func numberOfSections(in collectionView: NSCollectionView) -> Int {
            isUnloadedWhileParked ? 0 : (currentSnapshot?.sections.count ?? 0)
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            numberOfItemsInSection section: Int
        ) -> Int {
            currentSnapshot?.sections[safe: section]?.items.count ?? 0
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            itemForRepresentedObjectAt indexPath: IndexPath
        ) -> NSCollectionViewItem {
            let item = collectionView.makeItem(
                withIdentifier: currentItemIdentifier,
                for: indexPath
            ) as! IndexEmojiCollectionItem
            items.add(item)
            buttons.add(item.emojiButton)
            if let model = currentSnapshot?.sections[safe: indexPath.section]?.items[safe: indexPath.item] {
                item.configure(
                    model: model,
                    isHovering: hoveredIndexPath == indexPath,
                    reduceMotion: reduceMotion,
                    isLive: isLive,
                    onCopy: onCopy
                )
            }
            return item
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
            at indexPath: IndexPath
        ) -> NSView {
            let header = collectionView.makeSupplementaryView(
                ofKind: kind,
                withIdentifier: IndexEmojiCollectionHeader.identifier,
                for: indexPath
            ) as! IndexEmojiCollectionHeader
            if let section = currentSnapshot?.sections[safe: indexPath.section] {
                let isFirstSection = indexPath.section == 0
                header.configure(
                    groupTitle: section.groupTitle,
                    subsectionTitle: section.subsectionTitle,
                    topSpacing: IndexEmojiCollectionMetrics.headerTopSpacing(
                        for: section,
                        isFirstSection: isFirstSection
                    )
                )
            }
            return header
        }
    }
}

typealias IndexEmojiCollectionPointerLocationProvider = @MainActor (
    IndexEmojiCollectionDocumentView
) -> NSPoint?

@MainActor
final class IndexEmojiCollectionDocumentView: NSCollectionView {
    var onPointerLocationChange: ((NSPoint?) -> Void)?
    private var pointerTrackingArea: NSTrackingArea?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onPointerLocationChange?(currentPointerLocation)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTrackingArea {
            removeTrackingArea(pointerTrackingArea)
        }

        let trackingArea = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(trackingArea)
        pointerTrackingArea = trackingArea
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        publishPointerLocation(from: event)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        publishPointerLocation(from: event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onPointerLocationChange?(nil)
    }

    var currentPointerLocation: NSPoint? {
        guard let window, window.isKeyWindow else { return nil }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return visibleRect.contains(point) ? point : nil
    }

    private func publishPointerLocation(from event: NSEvent) {
        onPointerLocationChange?(convert(event.locationInWindow, from: nil))
    }
}

@MainActor
private final class IndexEmojiCollectionFlowLayoutDelegate: NSObject, NSCollectionViewDelegateFlowLayout {
    var snapshot: IndexEmojiCollectionSnapshot?

    func collectionView(
        _ collectionView: NSCollectionView,
        layout collectionViewLayout: NSCollectionViewLayout,
        referenceSizeForHeaderInSection section: Int
    ) -> NSSize {
        guard let section = snapshot?.sections[safe: section] else { return .zero }

        return NSSize(
            width: 0,
            height: IndexEmojiCollectionMetrics.headerHeight(
                for: section,
                isFirstSection: section.id == snapshot?.sections.first?.id
            )
        )
    }
}

private enum IndexEmojiCollectionMetrics {
    static let itemSize = NSSize(width: 46, height: 46)
    static let groupTitleHeight: CGFloat = 17
    static let subsectionTitleHeight: CGFloat = 14
    static let groupToSubsectionSpacing: CGFloat = 10
    static let subsectionToGridSpacing: CGFloat = 6
    static let subsectionSpacing: CGFloat = 10
    static let groupSpacing: CGFloat = 16

    static func headerTopSpacing(
        for section: IndexEmojiCollectionSnapshot.Section,
        isFirstSection: Bool
    ) -> CGFloat {
        if section.groupTitle != nil {
            return section.startsGroup && !isFirstSection ? groupSpacing : 0
        }
        return subsectionSpacing
    }

    static func headerHeight(
        for section: IndexEmojiCollectionSnapshot.Section,
        isFirstSection: Bool
    ) -> CGFloat {
        headerTopSpacing(for: section, isFirstSection: isFirstSection)
            + (section.groupTitle == nil ? 0 : groupTitleHeight + groupToSubsectionSpacing)
            + (section.subsectionTitle == nil ? 0 : subsectionTitleHeight + subsectionToGridSpacing)
    }
}

@MainActor
private final class IndexEmojiCollectionItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("IndexEmojiCollectionItem")
    fileprivate let emojiButton = IndexEmojiCollectionButton()

    override func loadView() {
        let container = NSView(frame: NSRect(origin: .zero, size: IndexEmojiCollectionMetrics.itemSize))
        emojiButton.frame = container.bounds
        emojiButton.autoresizingMask = [.width, .height]
        container.addSubview(emojiButton)
        view = container
    }

    func configure(
        model: IndexEmojiCollectionSnapshot.Item,
        isHovering: Bool,
        reduceMotion: Bool,
        isLive: Bool,
        onCopy: @escaping @MainActor (String) -> Void
    ) {
        emojiButton.configure(
            glyph: model.glyph,
            helpText: model.helpText,
            isHovering: isHovering,
            reduceMotion: reduceMotion,
            isLive: isLive,
            onCopy: onCopy
        )
    }

    var isHovering: Bool {
        emojiButton.isHovering
    }

    func setHovering(_ isHovering: Bool, animated: Bool) {
        emojiButton.setHovering(isHovering, animated: animated)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        emojiButton.reset()
    }
}

@MainActor
private final class EmojiGlyphButtonCell: NSButtonCell {
    private static let glyphFont = NSFont.systemFont(ofSize: 24)

    override func drawBezel(withFrame frame: NSRect, in controlView: NSView) {}

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard let glyph = title, !glyph.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: Self.glyphFont,
            .foregroundColor: ToolPalette.textPrimary
        ]
        let ns = glyph as NSString
        let size = ns.size(withAttributes: attrs)
        let origin = NSPoint(
            x: cellFrame.midX - size.width / 2,
            y: cellFrame.midY - size.height / 2
        )
        ns.draw(at: origin, withAttributes: attrs)
    }
}

@MainActor
private final class IndexEmojiCollectionButton: NSButton {
    override class var cellClass: AnyClass? {
        get { EmojiGlyphButtonCell.self }
        set {}
    }

    private static let smoothTimingFunction: CAMediaTimingFunction = {
        let smooth = ToolMotion.Curve.standardControlPoints
        return CAMediaTimingFunction(
            controlPoints: Float(smooth.x1), Float(smooth.y1), Float(smooth.x2), Float(smooth.y2)
        )
    }()

    private struct VisualState: Equatable {
        let isHighlighted: Bool
        let isHovering: Bool
        let appearanceName: NSAppearance.Name
    }

    private(set) var isHovering = false
    private var reduceMotion = false
    private var onCopy: (@MainActor (String) -> Void)?
    private var appliedVisualState: VisualState?

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            updateAppearance(animated: true)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureAppearance()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureAppearance()
    }

    private func configureAppearance() {
        setButtonType(.momentaryPushIn)
        isBordered = false
        bezelStyle = .regularSquare
        alignment = .center
        font = .systemFont(ofSize: 24)
        focusRingType = .default
        target = self
        action = #selector(handlePress)
        wantsLayer = true
        layer?.cornerRadius = ToolMetrics.CornerRadius.field
        layer?.cornerCurve = .continuous
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    func configure(
        glyph: String,
        helpText: String,
        isHovering: Bool,
        reduceMotion: Bool,
        isLive: Bool,
        onCopy: @escaping @MainActor (String) -> Void
    ) {
        title = glyph
        toolTip = isLive ? helpText : nil
        setAccessibilityRole(.button)
        setAccessibilityLabel(glyph)
        setAccessibilityHelp("按下以复制字符")
        self.isHovering = isHovering
        self.reduceMotion = reduceMotion
        self.onCopy = isLive ? onCopy : nil
        refusesFirstResponder = !isLive
        updateAppearance(animated: false)
    }

    func park() {
        toolTip = nil
        refusesFirstResponder = true
        onCopy = nil
        setHovering(false, animated: false)
    }

    func reset() {
        park()
        title = ""
        setAccessibilityLabel(nil)
        setAccessibilityHelp(nil)
        isHighlighted = false
        updateAppearance(animated: false)
    }

    func setHovering(_ isHovering: Bool, animated: Bool) {
        guard self.isHovering != isHovering else { return }
        self.isHovering = isHovering
        updateAppearance(animated: animated)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        appliedVisualState = nil
        updateAppearance(animated: false)
    }

    override func accessibilityPerformPress() -> Bool {
        guard onCopy != nil, window != nil, !isHiddenOrHasHiddenAncestor else { return false }
        return sendAction(action, to: target)
    }

    @objc private func handlePress() {
        guard window != nil, !isHiddenOrHasHiddenAncestor else { return }
        onCopy?(title)
    }

    private func updateAppearance(animated: Bool) {
        let state = VisualState(
            isHighlighted: isHighlighted,
            isHovering: isHovering,
            appearanceName: effectiveAppearance.name
        )
        guard appliedVisualState != state else { return }
        appliedVisualState = state

        let shouldAnimate = animated && !reduceMotion
        CATransaction.begin()
        CATransaction.setAnimationDuration(shouldAnimate ? ToolMotion.Duration.micro : 0)
        CATransaction.setAnimationTimingFunction(Self.smoothTimingFunction)
        let fillColor: NSColor = isHighlighted ? ToolPalette.activeFill : (
            isHovering ? ToolPalette.hoverFill : .clear
        )
        layer?.backgroundColor = fillColor.cgColor
        layer?.borderWidth = 0
        let scale: CGFloat = (isHighlighted && !reduceMotion) ? ToolMotion.Scale.pressed : 1
        layer?.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        CATransaction.commit()
    }
}

@MainActor
private final class IndexEmojiCollectionHeader: NSView {
    static let identifier = NSUserInterfaceItemIdentifier("IndexEmojiCollectionHeader")

    private let groupLabel = NSTextField(labelWithString: "")
    private let subsectionLabel = NSTextField(labelWithString: "")
    private var topSpacing: CGFloat = 0

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        groupLabel.font = ToolTypography.AppKitMirror.bodyMedium()
        subsectionLabel.font = ToolTypography.AppKitMirror.caption()
        groupLabel.textColor = ToolPalette.textPrimary
        subsectionLabel.textColor = ToolPalette.textSecondary
        addSubview(groupLabel)
        addSubview(subsectionLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(groupTitle: String?, subsectionTitle: String?, topSpacing: CGFloat) {
        groupLabel.stringValue = groupTitle ?? ""
        subsectionLabel.stringValue = subsectionTitle ?? ""
        groupLabel.isHidden = groupTitle == nil
        subsectionLabel.isHidden = subsectionTitle == nil
        self.topSpacing = topSpacing
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let leftInset: CGFloat = 0
        let groupHeight: CGFloat = groupLabel.isHidden ? 0 : IndexEmojiCollectionMetrics.groupTitleHeight
        let groupSpacing: CGFloat = groupLabel.isHidden ? 0 : IndexEmojiCollectionMetrics.groupToSubsectionSpacing
        let subsectionHeight: CGFloat = subsectionLabel.isHidden ? 0 : IndexEmojiCollectionMetrics.subsectionTitleHeight
        groupLabel.frame = NSRect(x: leftInset, y: topSpacing, width: bounds.width, height: groupHeight)
        subsectionLabel.frame = NSRect(
            x: leftInset,
            y: topSpacing + groupHeight + groupSpacing,
            width: bounds.width,
            height: subsectionHeight
        )
    }
}
