import AppKit
import Darwin
import XToolsCore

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
    final class Coordinator: NSObject {
        private let canvasView = IndexEmojiCollectionDocumentView()
        private let pointerLocationProvider: IndexEmojiCollectionPointerLocationProvider
        private var currentSnapshot: IndexEmojiCollectionSnapshot?
        private var lastScrollResetIdentity: String?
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
            canvasView.onCopy = { [weak self] glyph in
                self?.onCopy(glyph)
            }
            canvasView.onPointerLocationChange = { [weak self] point in
                guard let self, !self.isLiveScrolling else { return }
                self.updatePointerLocation(point)
            }
        }

        deinit {
            for observer in liveScrollObservers {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        func makeScrollView() -> NSScrollView {
            let scrollView = IndexEmojiCollectionView()
            scrollView.drawsBackground = false
            scrollView.contentView.drawsBackground = false
            scrollView.hasHorizontalScroller = false
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            scrollView.scrollerStyle = .overlay
            scrollView.horizontalScrollElasticity = .none
            scrollView.verticalScrollElasticity = .automatic
            scrollView.documentView = canvasView
            canvasView.frame = NSRect(origin: .zero, size: scrollView.contentSize)
            scrollView.onViewportSizeChange = { [weak self, weak scrollView] in
                guard let self, let scrollView else { return }
                self.resizeCanvasView(in: scrollView)
                self.reconcilePointerLocation()
            }
            scrollView.onViewportBoundsChange = { [weak self] in
                guard let self, !self.isLiveScrolling else { return }
                self.reconcilePointerLocation()
            }
            let center = NotificationCenter.default
            liveScrollObservers.append(center.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isLiveScrolling = true
                    self?.canvasView.setHoveredIndexPath(nil)
                }
            })
            liveScrollObservers.append(center.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isLiveScrolling = false
                    self?.reconcilePointerLocation()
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
                canvasView.setHoveredIndexPath(nil)
            }
            currentSnapshot = snapshot
            lastScrollResetIdentity = scrollResetIdentity

            if liveChanged && !isLive {
                isLiveScrolling = false
                parkedScrollOrigin = scrollView.contentView.bounds.origin
                isUnloadedWhileParked = true
                canvasView.park()
                needsLayoutRefresh = true
                malloc_zone_pressure_relief(nil, 0)
                return
            }

            let restoringFromPark = isUnloadedWhileParked && isLive
            if restoringFromPark {
                isUnloadedWhileParked = false
            }

            if changed || restoringFromPark || liveChanged || motionChanged {
                canvasView.configure(
                    snapshot: snapshot,
                    isLive: isLive,
                    reduceMotion: reduceMotion
                )
                if changed || restoringFromPark {
                    needsLayoutRefresh = true
                }
            }

            resizeCanvasView(in: scrollView)
            if shouldResetScroll, scrollView.contentView.bounds.minY > 0 {
                scrollView.contentView.scroll(to: .zero)
                parkedScrollOrigin = .zero
            } else if restoringFromPark, !shouldResetScroll, parkedScrollOrigin.y > 0 {
                scrollView.contentView.scroll(to: parkedScrollOrigin)
            }
            reconcilePointerLocation()
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        func setInteraction(in scrollView: NSScrollView, isLive: Bool, reduceMotion: Bool) {
            guard self.isLive != isLive || self.reduceMotion != reduceMotion,
                  let currentSnapshot, let lastScrollResetIdentity else { return }
            update(scrollView: scrollView, snapshot: currentSnapshot, scrollResetIdentity: lastScrollResetIdentity,
                   reduceMotion: reduceMotion, isLive: isLive)
        }

        private func resizeCanvasView(in scrollView: NSScrollView) {
            let viewportSize = scrollView.contentSize
            guard viewportSize.width > 0, viewportSize.height > 0 else { return }

            let widthChanged = abs(lastViewportWidth - viewportSize.width) > 0.5
            let heightChanged = abs(lastViewportHeight - viewportSize.height) > 0.5
            guard (widthChanged || heightChanged || needsLayoutRefresh), !isRefreshingLayout else { return }

            isRefreshingLayout = true
            defer { isRefreshingLayout = false }
            lastViewportWidth = viewportSize.width
            lastViewportHeight = viewportSize.height

            let contentHeight = canvasView.recomputeLayout(forWidth: viewportSize.width)
            let targetHeight = max(viewportSize.height, contentHeight)
            let targetSize = NSSize(width: viewportSize.width, height: targetHeight)
            if abs(canvasView.frame.width - targetSize.width) > 0.5
                || abs(canvasView.frame.height - targetSize.height) > 0.5 {
                canvasView.setFrameSize(targetSize)
            }
            canvasView.refreshToolTipRect()
            canvasView.needsDisplay = true
            needsLayoutRefresh = false
        }

        func debugUpdatePointerLocation(_ point: NSPoint?) {
            updatePointerLocation(point)
        }

        var debugHoveredIndexPath: IndexPath? {
            canvasView.hoveredIndexPath
        }

        var debugVisibleHoveredItemCount: Int {
            guard let hovered = canvasView.hoveredIndexPath,
                  let rect = canvasView.frameForItem(at: hovered),
                  canvasView.visibleRect.intersects(rect) else {
                return 0
            }
            return 1
        }

        private func updatePointerLocation(_ point: NSPoint?) {
            let nextIndexPath = isLive ? point.flatMap { canvasView.indexPath(at: $0) } : nil
            canvasView.setHoveredIndexPath(nextIndexPath)
        }

        private func reconcilePointerLocation() {
            updatePointerLocation(pointerLocationProvider(canvasView))
        }
    }
}

typealias IndexEmojiCollectionPointerLocationProvider = @MainActor (
    IndexEmojiCollectionDocumentView
) -> NSPoint?

private enum IndexEmojiCollectionMetrics {
    static let itemWidth: CGFloat = 46
    static let itemHeight: CGFloat = 46
    static let spacing: CGFloat = 4
    static let strideX: CGFloat = itemWidth + spacing
    static let strideY: CGFloat = itemHeight + spacing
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

/// Pure single-canvas virtualized Emoji & Symbol grid:
/// 0 NSCollectionViewItems, 0 NSButton subviews, 0 per-cell CALayers, 1 NSTrackingArea, lazy virtual NSAccessibilityElements.
@MainActor
final class IndexEmojiCollectionDocumentView: NSView, NSViewToolTipOwner {
    private struct SectionLayout {
        let sectionIndex: Int
        let minY: CGFloat
        let groupTitleY: CGFloat?
        let subsectionTitleY: CGFloat?
        let gridOriginY: CGFloat
        let itemCount: Int
        let rowCount: Int
        let maxY: CGFloat
    }

    private static let glyphFont = NSFont.systemFont(ofSize: 24)
    private static let groupTitleFont = ToolTypography.AppKitMirror.bodyMedium()
    private static let subsectionTitleFont = ToolTypography.AppKitMirror.caption()

    var onPointerLocationChange: ((NSPoint?) -> Void)?
    var onCopy: (@MainActor (String) -> Void)?

    private(set) var hoveredIndexPath: IndexPath?
    private var pressedIndexPath: IndexPath?
    private var focusedIndexPath: IndexPath?
    private var snapshot: IndexEmojiCollectionSnapshot?
    private var sectionLayouts: [SectionLayout] = []
    private var columns = 1
    private var layoutWidth: CGFloat = 0
    private var totalContentHeight: CGFloat = 0
    private(set) var isLive = true
    private var isParked = false
    private var reduceMotion = false
    private var pointerTrackingArea: NSTrackingArea?
    private var toolTipTag: NSView.ToolTipTag?
    private var cachedAccessibilityElements: [IndexEmojiCanvasCellAccessibilityElement]?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool {
        isLive && !isParked && !isHiddenOrHasHiddenAncestor && totalItemCount > 0
    }

    var sectionCount: Int {
        isParked ? 0 : (snapshot?.sections.count ?? 0)
    }

    func itemCount(inSection section: Int) -> Int {
        guard !isParked else { return 0 }
        return snapshot?.sections[safe: section]?.items.count ?? 0
    }

    private var totalItemCount: Int {
        guard !isParked, let snapshot else { return 0 }
        return snapshot.sections.reduce(0) { $0 + $1.items.count }
    }

    func configure(snapshot: IndexEmojiCollectionSnapshot, isLive: Bool, reduceMotion: Bool) {
        let snapshotChanged = self.snapshot != snapshot || self.isParked
        self.snapshot = snapshot
        self.isLive = isLive
        self.isParked = false
        self.reduceMotion = reduceMotion
        if !isLive {
            hoveredIndexPath = nil
            pressedIndexPath = nil
            focusedIndexPath = nil
            removeToolTipTag()
        }
        if snapshotChanged {
            hoveredIndexPath = nil
            pressedIndexPath = nil
            focusedIndexPath = nil
            cachedAccessibilityElements = nil
            if layoutWidth > 0 {
                _ = recomputeLayout(forWidth: layoutWidth)
            }
        }
        if isLive {
            refreshToolTipRect()
        }
        needsDisplay = true
    }

    func park() {
        isLive = false
        isParked = true
        hoveredIndexPath = nil
        pressedIndexPath = nil
        focusedIndexPath = nil
        sectionLayouts.removeAll(keepingCapacity: false)
        cachedAccessibilityElements = nil
        layoutWidth = 0
        totalContentHeight = 0
        removeToolTipTag()
        setFrameSize(.zero)
        needsDisplay = false
    }

    @discardableResult
    func recomputeLayout(forWidth width: CGFloat) -> CGFloat {
        layoutWidth = width
        cachedAccessibilityElements = nil
        guard !isParked, let snapshot, width > 0 else {
            sectionLayouts.removeAll(keepingCapacity: true)
            totalContentHeight = 0
            return 0
        }

        let cols = max(1, Int(floor((width + IndexEmojiCollectionMetrics.spacing) / IndexEmojiCollectionMetrics.strideX)))
        columns = cols
        let isSectioned = snapshot.isSectioned

        var layouts: [SectionLayout] = []
        layouts.reserveCapacity(snapshot.sections.count)
        var y: CGFloat = 0

        for (sIdx, section) in snapshot.sections.enumerated() {
            let minY = y
            var groupY: CGFloat?
            var subY: CGFloat?
            if isSectioned {
                let topSpacing = IndexEmojiCollectionMetrics.headerTopSpacing(
                    for: section,
                    isFirstSection: sIdx == 0
                )
                var headerCursor = y + topSpacing
                if section.groupTitle != nil {
                    groupY = headerCursor
                    headerCursor += IndexEmojiCollectionMetrics.groupTitleHeight
                        + IndexEmojiCollectionMetrics.groupToSubsectionSpacing
                }
                if section.subsectionTitle != nil {
                    subY = headerCursor
                    headerCursor += IndexEmojiCollectionMetrics.subsectionTitleHeight
                        + IndexEmojiCollectionMetrics.subsectionToGridSpacing
                }
                y = headerCursor
            }
            let gridOriginY = y
            let count = section.items.count
            let rows = count == 0 ? 0 : (count + cols - 1) / cols
            let gridHeight = rows == 0 ? 0 : CGFloat(rows) * IndexEmojiCollectionMetrics.itemHeight
                + CGFloat(max(0, rows - 1)) * IndexEmojiCollectionMetrics.spacing
            y = gridOriginY + gridHeight
            layouts.append(SectionLayout(
                sectionIndex: sIdx,
                minY: minY,
                groupTitleY: groupY,
                subsectionTitleY: subY,
                gridOriginY: gridOriginY,
                itemCount: count,
                rowCount: rows,
                maxY: y
            ))
        }

        sectionLayouts = layouts
        totalContentHeight = y
        return y
    }

    func frameForItem(at indexPath: IndexPath) -> NSRect? {
        guard !isParked,
              indexPath.section >= 0, indexPath.section < sectionLayouts.count else { return nil }
        let layout = sectionLayouts[indexPath.section]
        guard indexPath.item >= 0, indexPath.item < layout.itemCount else { return nil }
        let row = indexPath.item / columns
        let col = indexPath.item % columns
        return NSRect(
            x: CGFloat(col) * IndexEmojiCollectionMetrics.strideX,
            y: layout.gridOriginY + CGFloat(row) * IndexEmojiCollectionMetrics.strideY,
            width: IndexEmojiCollectionMetrics.itemWidth,
            height: IndexEmojiCollectionMetrics.itemHeight
        )
    }

    func indexPath(at point: NSPoint) -> IndexPath? {
        guard !isParked, point.x >= 0, point.y >= 0 else { return nil }
        for layout in sectionLayouts {
            if point.y < layout.gridOriginY { return nil }
            if point.y >= layout.maxY { continue }
            let localY = point.y - layout.gridOriginY
            let row = Int(localY / IndexEmojiCollectionMetrics.strideY)
            guard row >= 0, row < layout.rowCount else { return nil }
            let inCellY = localY - CGFloat(row) * IndexEmojiCollectionMetrics.strideY
            guard inCellY < IndexEmojiCollectionMetrics.itemHeight else { return nil }

            let col = Int(point.x / IndexEmojiCollectionMetrics.strideX)
            guard col >= 0, col < columns else { return nil }
            let inCellX = point.x - CGFloat(col) * IndexEmojiCollectionMetrics.strideX
            guard inCellX < IndexEmojiCollectionMetrics.itemWidth else { return nil }

            let itemIndex = row * columns + col
            guard itemIndex < layout.itemCount else { return nil }
            return IndexPath(item: itemIndex, section: layout.sectionIndex)
        }
        return nil
    }

    func visibleIndexPaths() -> [IndexPath] {
        guard !isParked else { return [] }
        let rect = visibleRect
        guard !rect.isEmpty else { return [] }
        var paths: [IndexPath] = []
        for layout in sectionLayouts {
            if layout.maxY < rect.minY { continue }
            if layout.gridOriginY > rect.maxY { break }
            guard layout.rowCount > 0 else { continue }
            let firstRow = max(0, Int(floor((rect.minY - layout.gridOriginY) / IndexEmojiCollectionMetrics.strideY)))
            let lastRow = min(layout.rowCount - 1, Int(floor((rect.maxY - layout.gridOriginY) / IndexEmojiCollectionMetrics.strideY)))
            guard firstRow <= lastRow else { continue }
            for row in firstRow...lastRow {
                let startItem = row * columns
                let endItem = min(layout.itemCount, startItem + columns)
                for item in startItem..<endItem {
                    paths.append(IndexPath(item: item, section: layout.sectionIndex))
                }
            }
        }
        return paths
    }

    func glyph(at indexPath: IndexPath) -> String? {
        guard !isParked else { return nil }
        return snapshot?.sections[safe: indexPath.section]?.items[safe: indexPath.item]?.glyph
    }

    func helpText(at indexPath: IndexPath) -> String? {
        guard isLive, !isParked else { return nil }
        return snapshot?.sections[safe: indexPath.section]?.items[safe: indexPath.item]?.helpText
    }

    @discardableResult
    func performCopy(at indexPath: IndexPath, expectedGlyph: String? = nil) -> Bool {
        guard isLive, !isParked, window != nil, !isHiddenOrHasHiddenAncestor,
              let item = snapshot?.sections[safe: indexPath.section]?.items[safe: indexPath.item] else {
            return false
        }
        if let expectedGlyph, item.glyph != expectedGlyph {
            return false
        }
        onCopy?(item.glyph)
        return true
    }

    func setHoveredIndexPath(_ next: IndexPath?) {
        guard hoveredIndexPath != next else { return }
        let old = hoveredIndexPath
        hoveredIndexPath = next
        if let old, let r = frameForItem(at: old) { setNeedsDisplay(r.insetBy(dx: -2, dy: -2)) }
        if let next, let r = frameForItem(at: next) { setNeedsDisplay(r.insetBy(dx: -2, dy: -2)) }
    }

    private func setPressedIndexPath(_ next: IndexPath?) {
        guard pressedIndexPath != next else { return }
        let old = pressedIndexPath
        pressedIndexPath = next
        if let old, let r = frameForItem(at: old) { setNeedsDisplay(r.insetBy(dx: -2, dy: -2)) }
        if let next, let r = frameForItem(at: next) { setNeedsDisplay(r.insetBy(dx: -2, dy: -2)) }
    }

    private func setFocusedIndexPath(_ next: IndexPath?) {
        guard focusedIndexPath != next else { return }
        let old = focusedIndexPath
        focusedIndexPath = next
        if let old, let r = frameForItem(at: old) { setNeedsDisplay(r.insetBy(dx: -2, dy: -2)) }
        if let next, let r = frameForItem(at: next) {
            scrollToVisible(r.insetBy(dx: -4, dy: -4))
            setNeedsDisplay(r.insetBy(dx: -2, dy: -2))
        }
    }

    // MARK: - Single-Pass Virtualized Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard !isParked, let snapshot, !sectionLayouts.isEmpty else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let groupAttrs: [NSAttributedString.Key: Any] = [
            .font: Self.groupTitleFont,
            .foregroundColor: ToolPalette.textPrimary
        ]
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: Self.subsectionTitleFont,
            .foregroundColor: ToolPalette.textSecondary
        ]
        let glyphAttrs: [NSAttributedString.Key: Any] = [
            .font: Self.glyphFont,
            .foregroundColor: ToolPalette.textPrimary
        ]

        let cornerRadius = ToolMetrics.CornerRadius.field
        let hovered = hoveredIndexPath
        let pressed = pressedIndexPath
        let focused = (window?.firstResponder === self) ? focusedIndexPath : nil

        for layout in sectionLayouts {
            if layout.maxY < dirtyRect.minY { continue }
            if layout.minY > dirtyRect.maxY { break }
            guard let section = snapshot.sections[safe: layout.sectionIndex] else { continue }

            if let gy = layout.groupTitleY, let title = section.groupTitle,
               gy + IndexEmojiCollectionMetrics.groupTitleHeight >= dirtyRect.minY,
               gy <= dirtyRect.maxY {
                (title as NSString).draw(at: NSPoint(x: 0, y: gy), withAttributes: groupAttrs)
            }
            if let sy = layout.subsectionTitleY, let title = section.subsectionTitle,
               sy + IndexEmojiCollectionMetrics.subsectionTitleHeight >= dirtyRect.minY,
               sy <= dirtyRect.maxY {
                (title as NSString).draw(at: NSPoint(x: 0, y: sy), withAttributes: subAttrs)
            }

            guard layout.rowCount > 0, layout.maxY >= dirtyRect.minY, layout.gridOriginY <= dirtyRect.maxY else {
                continue
            }
            let firstRow = max(0, Int(floor((dirtyRect.minY - layout.gridOriginY) / IndexEmojiCollectionMetrics.strideY)))
            let lastRow = min(layout.rowCount - 1, Int(floor((dirtyRect.maxY - layout.gridOriginY) / IndexEmojiCollectionMetrics.strideY)))
            guard firstRow <= lastRow else { continue }

            for row in firstRow...lastRow {
                let rowY = layout.gridOriginY + CGFloat(row) * IndexEmojiCollectionMetrics.strideY
                let startItem = row * columns
                let endItem = min(layout.itemCount, startItem + columns)
                for itemIndex in startItem..<endItem {
                    let col = itemIndex - startItem
                    let cellRect = NSRect(
                        x: CGFloat(col) * IndexEmojiCollectionMetrics.strideX,
                        y: rowY,
                        width: IndexEmojiCollectionMetrics.itemWidth,
                        height: IndexEmojiCollectionMetrics.itemHeight
                    )
                    if !cellRect.intersects(dirtyRect) { continue }
                    let path = IndexPath(item: itemIndex, section: layout.sectionIndex)
                    let isPressedCell = pressed == path
                    let isHoveredCell = hovered == path
                    let isFocusedCell = focused == path

                    if isPressedCell || isHoveredCell {
                        let fill = isPressedCell ? ToolPalette.activeFill : ToolPalette.hoverFill
                        ctx.saveGState()
                        let rounded = CGPath(roundedRect: cellRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
                        ctx.addPath(rounded)
                        ctx.setFillColor(fill.cgColor)
                        ctx.fillPath()
                        ctx.restoreGState()
                    }
                    if isFocusedCell {
                        ctx.saveGState()
                        let ringRect = cellRect.insetBy(dx: 1, dy: 1)
                        let rounded = CGPath(roundedRect: ringRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
                        ctx.addPath(rounded)
                        ctx.setStrokeColor(ToolPalette.focusRing.cgColor)
                        ctx.setLineWidth(1.5)
                        ctx.strokePath()
                        ctx.restoreGState()
                    }

                    let glyph = section.items[itemIndex].glyph
                    let ns = glyph as NSString
                    let size = ns.size(withAttributes: glyphAttrs)
                    let drawPoint = NSPoint(
                        x: cellRect.midX - size.width / 2,
                        y: cellRect.midY - size.height / 2
                    )
                    if isPressedCell && !reduceMotion {
                        ctx.saveGState()
                        let scale = ToolMotion.Scale.pressed
                        ctx.translateBy(x: cellRect.midX, y: cellRect.midY)
                        ctx.scaleBy(x: scale, y: scale)
                        ctx.translateBy(x: -cellRect.midX, y: -cellRect.midY)
                        ns.draw(at: drawPoint, withAttributes: glyphAttrs)
                        ctx.restoreGState()
                    } else {
                        ns.draw(at: drawPoint, withAttributes: glyphAttrs)
                    }
                }
            }
        }
    }

    // MARK: - Pointer, ToolTips & Keyboard

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onPointerLocationChange?(currentPointerLocation)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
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

    func refreshToolTipRect() {
        removeToolTipTag()
        guard isLive, !isParked, !bounds.isEmpty else { return }
        toolTipTag = addToolTip(bounds, owner: self, userData: nil)
    }

    private func removeToolTipTag() {
        if let tag = toolTipTag {
            removeToolTip(tag)
            toolTipTag = nil
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard isLive, !isParked, let path = indexPath(at: point) else { return "" }
        return helpText(at: path) ?? ""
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

    override func mouseDown(with event: NSEvent) {
        guard isLive, !isParked else { return }
        let point = convert(event.locationInWindow, from: nil)
        setPressedIndexPath(indexPath(at: point))
    }

    override func mouseDragged(with event: NSEvent) {
        guard isLive, !isParked, pressedIndexPath != nil else { return }
        let point = convert(event.locationInWindow, from: nil)
        let current = indexPath(at: point)
        if current != pressedIndexPath {
            setHoveredIndexPath(current)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let started = pressedIndexPath else { return }
        setPressedIndexPath(nil)
        guard isLive, !isParked else { return }
        let point = convert(event.locationInWindow, from: nil)
        if indexPath(at: point) == started {
            _ = performCopy(at: started)
        }
    }

    override func becomeFirstResponder() -> Bool {
        guard acceptsFirstResponder else { return false }
        if focusedIndexPath == nil {
            focusedIndexPath = visibleIndexPaths().first ?? firstAvailableIndexPath()
        }
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        if let focused = focusedIndexPath, let r = frameForItem(at: focused) {
            setNeedsDisplay(r.insetBy(dx: -2, dy: -2))
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard isLive, !isParked else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 36, 49, 76: // Return, Space, Enter
            if let focused = focusedIndexPath {
                _ = performCopy(at: focused)
                return
            }
        case 123: // Left
            moveFocus(delta: -1)
            return
        case 124: // Right
            moveFocus(delta: 1)
            return
        case 125: // Down
            moveFocus(delta: columns)
            return
        case 126: // Up
            moveFocus(delta: -columns)
            return
        default:
            break
        }
        super.keyDown(with: event)
    }

    private func firstAvailableIndexPath() -> IndexPath? {
        for layout in sectionLayouts where layout.itemCount > 0 {
            return IndexPath(item: 0, section: layout.sectionIndex)
        }
        return nil
    }

    private func moveFocus(delta: Int) {
        guard let current = focusedIndexPath ?? firstAvailableIndexPath() else { return }
        guard let section = sectionLayouts[safe: current.section] else { return }
        let candidate = current.item + delta
        if candidate >= 0 && candidate < section.itemCount {
            setFocusedIndexPath(IndexPath(item: candidate, section: current.section))
        } else if delta > 0 {
            for nextSection in (current.section + 1)..<sectionLayouts.count where sectionLayouts[nextSection].itemCount > 0 {
                setFocusedIndexPath(IndexPath(item: 0, section: nextSection))
                return
            }
        } else if delta < 0 {
            for prevSection in stride(from: current.section - 1, through: 0, by: -1) where sectionLayouts[prevSection].itemCount > 0 {
                setFocusedIndexPath(IndexPath(item: sectionLayouts[prevSection].itemCount - 1, section: prevSection))
                return
            }
        }
    }

    var currentPointerLocation: NSPoint? {
        guard let window, window.isKeyWindow else { return nil }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return visibleRect.contains(point) ? point : nil
    }

    private func publishPointerLocation(from event: NSEvent) {
        onPointerLocationChange?(convert(event.locationInWindow, from: nil))
    }

    // MARK: - Virtual Accessibility

    override func isAccessibilityElement() -> Bool { false }

    override func accessibilityChildren() -> [Any]? {
        guard isLive, !isParked, let snapshot else { return [] }
        if let cachedAccessibilityElements {
            return cachedAccessibilityElements
        }
        var elements: [IndexEmojiCanvasCellAccessibilityElement] = []
        elements.reserveCapacity(totalItemCount)
        for (sIdx, section) in snapshot.sections.enumerated() {
            for (iIdx, item) in section.items.enumerated() {
                elements.append(IndexEmojiCanvasCellAccessibilityElement(
                    parent: self,
                    indexPath: IndexPath(item: iIdx, section: sIdx),
                    glyph: item.glyph
                ))
            }
        }
        cachedAccessibilityElements = elements
        return elements
    }

    func accessibilityElement(for indexPath: IndexPath) -> NSAccessibilityElement? {
        guard let children = accessibilityChildren() as? [IndexEmojiCanvasCellAccessibilityElement] else {
            return nil
        }
        return children.first { $0.indexPath == indexPath }
    }
}

private final class WeakEmojiCanvasBox: @unchecked Sendable {
    weak var canvas: IndexEmojiCollectionDocumentView?
    init(_ canvas: IndexEmojiCollectionDocumentView) { self.canvas = canvas }
}

final class IndexEmojiCanvasCellAccessibilityElement: NSAccessibilityElement {
    private let parentBox: WeakEmojiCanvasBox
    let indexPath: IndexPath
    let glyph: String

    @MainActor
    init(parent: IndexEmojiCollectionDocumentView, indexPath: IndexPath, glyph: String) {
        self.parentBox = WeakEmojiCanvasBox(parent)
        self.indexPath = indexPath
        self.glyph = glyph
        super.init()
        setAccessibilityParent(parent)
        setAccessibilityRole(.button)
        setAccessibilityLabel(glyph)
        setAccessibilityHelp("按下以复制字符")
    }

    override func accessibilityFrame() -> NSRect {
        let box = parentBox
        let path = indexPath
        return MainActor.assumeIsolated {
            guard let parent = box.canvas,
                  let rect = parent.frameForItem(at: path) else {
                return .zero
            }
            let inWindow = parent.convert(rect, to: nil)
            return parent.window?.convertToScreen(inWindow) ?? inWindow
        }
    }

    override func accessibilityPerformPress() -> Bool {
        let box = parentBox
        let path = indexPath
        let expected = glyph
        return MainActor.assumeIsolated {
            guard let parent = box.canvas else { return false }
            return parent.performCopy(at: path, expectedGlyph: expected)
        }
    }
}
