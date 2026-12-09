import AppKit
import Foundation
@testable import XTools
import Testing

struct SidebarNavigationListTests {
    @Test @MainActor func nativeRowsSeparateSelectionFavoritesAndContextActions() throws {
        let coordinator = SidebarNavigationListCoordinator(pointerLocationProvider: { _ in nil })
        let scroll = coordinator.makeScrollView()
        let window = NSWindow(contentRect: scroll.frame, styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { window.close() }
        let entries = Self.entries(groups: [
            Self.group(section: .favorites, items: [Self.favoriteAlpha, Self.favoriteBeta]),
            Self.group(section: .category(.web), items: [Self.gamma])
        ])
        var selected: [ToolID] = []
        var toggled: [ToolID] = []
        var moved: [Int] = []
        var sections: [ToolNavigationSection] = []
        let configuration = SidebarNavigationListConfiguration(
            entries: entries, selectedToolID: .alpha, selectedSection: .favorites, favoriteOrder: [.alpha, .beta],
            isSearchActive: false, reduceMotion: true, colorScheme: .light,
            onSelectTool: { selected.append($0) }, onToggleFavorite: { toggled.append($0) },
            onToggleSection: { sections.append($0) },
            onMoveFavorite: { id, offset in
                #expect(id == .alpha)
                moved.append(offset)
            }
        )
        coordinator.update(scrollView: scroll, configuration: configuration)
        window.layoutIfNeeded()
        let tracks = coordinator.documentView.subviews.compactMap { $0 as? SidebarNavigationTrackView }
        let header = try #require(tracks.first { $0.trackID == "header.favorites" }?.row)
        #expect(header.primary.accessibilityIdentifier() == "sidebar.group.favorites")
        #expect(header.primary.accessibilityLabel() == "折叠收藏")
        let chevron = try #require(header.primary.subviews.compactMap { $0 as? NSImageView }.first)
        let tip = chevron.convert(NSPoint(x: chevron.bounds.maxX, y: chevron.bounds.midY), to: header.primary)
        #expect(tip.y > header.primary.bounds.midY)
        #expect(header.primary.sendAction(header.primary.action, to: header.primary.target))
        #expect(sections == [.favorites])

        let row = try #require(tracks.first { $0.trackID == "tool.list-alpha" }?.row)
        let favorite = try #require(row.favorite)
        #expect(row.primary.frame.maxX == favorite.frame.minX)
        #expect(row.primary.frame.width > 0 && favorite.frame.width == 24)
        #expect(row.primary.accessibilityIdentifier() == "sidebar.tool.list-alpha")
        #expect(favorite.accessibilityLabel() == "取消收藏list-alpha")
        #expect(!favorite.isAccessibilityHidden())
        #expect(favorite.sendAction(favorite.action, to: favorite.target))
        #expect(toggled == [.alpha] && selected.isEmpty)
        #expect(row.primary.sendAction(row.primary.action, to: row.primary.target))
        #expect(selected == [.alpha] && toggled == [.alpha])
        let menu = try #require(row.primary.menu)
        row.menuNeedsUpdate(menu)
        let up = try #require(menu.item(withTitle: "上移收藏"))
        let down = try #require(menu.item(withTitle: "下移收藏"))
        #expect(!up.isEnabled && down.isEnabled)
        let move = try #require(down.action)
        #expect(NSApp.sendAction(move, to: down.target, from: down))
        #expect(moved == [1])

        let ordinary = try #require(tracks.first { $0.trackID == "tool.list-gamma" }?.row)
        let star = try #require(ordinary.favorite)
        #expect(star.isAccessibilityHidden() && star.toolTip == nil)
        coordinator.updatePointerLocation(Self.center(of: "tool.list-gamma", in: entries))
        #expect(!star.isAccessibilityHidden() && star.toolTip == "加入收藏")
        #expect(star.sendAction(star.action, to: star.target))
        #expect(toggled == [.alpha, .gamma] && selected == [.alpha])
        coordinator.updatePointerLocation(nil)
        #expect(star.isAccessibilityHidden() && star.toolTip == nil)

        coordinator.update(scrollView: scroll, configuration: Self.configuration(entries: entries, isSearchActive: true))
        #expect(!header.primary.isEnabled)
        #expect(header.primary.accessibilityLabel() == "搜索时保持展开收藏")
    }

    @Test @MainActor func sidebarReusesRowsWithCurrentCallbacksAndDisablesActionsWhileHidden() throws {
        let sidebar = SidebarContentView(frame: NSRect(x: 0, y: 0, width: SidebarView.idealWidth, height: 640))
        let entries = Self.entries(groups: [Self.group(section: .category(.web), items: [Self.gamma])])
        var calls: [Int] = []
        let initial = Self.configuration(entries: entries, onSelectTool: { _ in calls.append(1) })
        sidebar.update(initial, theme: .light, enabled: true)
        sidebar.layoutSubtreeIfNeeded()
        let tracks = sidebar.list.documentView.subviews.compactMap { $0 as? SidebarNavigationTrackView }
        let row = try #require(tracks.first { $0.trackID == "tool.list-gamma" }?.row)
        let updated = Self.configuration(entries: entries, onSelectTool: { _ in calls.append(2) })
        sidebar.update(updated, theme: .dark, enabled: true)
        #expect(row.primary.sendAction(row.primary.action, to: row.primary.target))
        #expect(calls == [2])
        let buttons = sidebar.subviews.compactMap { $0 as? NSButton }
        #expect(buttons.contains { $0.accessibilityLabel() == "主题，当前深色" })
        #expect(sidebar.search.field.accessibilityIdentifier() == "sidebar.search")
        #expect(sidebar.search.frame.height == SidebarMetrics.searchSurfaceHeight)
        #expect(sidebar.search.frame.width == SidebarView.idealWidth - SidebarMetrics.searchHorizontalPadding * 2)
        sidebar.update(updated, theme: .dark, enabled: false)
        #expect(!sidebar.search.field.isEnabled && !sidebar.list.documentView.isKeyboardNavigationEnabled)
        #expect(!row.primary.isEnabled && row.favorite?.isEnabled == false)
        #expect(sidebar.isAccessibilityHidden())
        #expect(sidebar.hitTest(.zero) == nil)
        let action = try #require(row.primary.action)
        #expect(NSApp.sendAction(action, to: row.primary.target, from: row.primary))
        #expect(calls == [2])
        sidebar.update(updated, theme: .dark, enabled: true)
        #expect(row.primary.isEnabled && row.favorite?.isEnabled == true)
    }

    #if DEBUG
    @Test @MainActor func coordinatorOwnsOneFlippedDocumentAndReusesToolTrackAcrossFavoriteMigration() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let beforeEntries = Self.entries(
            groups: [Self.group(section: .category(.development), items: [Self.alpha, Self.beta])]
        )
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: beforeEntries, favoriteOrder: [])
        )

        #expect(scrollView.documentView === coordinator.documentView)
        #expect(coordinator.documentView.isFlipped)
        let tracks = coordinator.documentView.subviews.compactMap { $0 as? SidebarNavigationTrackView }
        #expect(tracks.count == beforeEntries.count)
        for (track, entry) in zip(tracks, beforeEntries) {
            #expect(track.trackID == entry.id)
            #expect(track.frame.height == entry.presentedHeight)
            #expect((type(of: track.hostedContentView) == NSView.self) == (entry.content == .spacing))
        }
        let before = try #require(coordinator.cachedTrackObjectIdentifier(for: "tool.list-alpha"))

        let afterEntries = Self.entries(groups: [
            Self.group(section: .favorites, items: [Self.favoriteAlpha]),
            Self.group(section: .category(.development), items: [Self.beta]),
        ])
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: afterEntries, favoriteOrder: [.alpha])
        )

        let after = try #require(coordinator.cachedTrackObjectIdentifier(for: "tool.list-alpha"))
        #expect(after == before)
        #expect(coordinator.activeTrackIDs.filter { $0 == "tool.list-alpha" }.count == 1)
        #expect(
            coordinator.documentView.subviews.compactMap {
                ($0 as? SidebarNavigationTrackView)?.trackID
            } == afterEntries.map(\.id)
        )
    }

    @Test @MainActor func favoriteMigrationReconcilesHoverToCurrentToolGeometry() throws {
        let pointer = SidebarPointerLocationBox()
        let coordinator = SidebarNavigationListCoordinator(
            pointerLocationProvider: { _ in pointer.point }
        )
        let scrollView = coordinator.makeScrollView()
        let beforeEntries = Self.entries(
            groups: [Self.group(section: .category(.development), items: [Self.alpha, Self.beta])]
        )
        pointer.point = Self.center(of: "tool.list-alpha", in: beforeEntries)

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: beforeEntries, favoriteOrder: [])
        )

        let beforeTrack = try #require(
            coordinator.cachedTrackObjectIdentifier(for: "tool.list-alpha")
        )
        #expect(coordinator.debugTrackState(for: "tool.list-alpha")?.isHovered == true)
        #expect(coordinator.debugTrackState(for: "tool.list-beta")?.isHovered == false)

        let afterEntries = Self.entries(groups: [
            Self.group(section: .favorites, items: [Self.favoriteAlpha]),
            Self.group(section: .category(.development), items: [Self.beta]),
        ])
        pointer.point = Self.center(of: "tool.list-alpha", in: afterEntries)
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: afterEntries, favoriteOrder: [.alpha])
        )

        #expect(
            coordinator.cachedTrackObjectIdentifier(for: "tool.list-alpha") == beforeTrack
        )
        #expect(coordinator.debugTrackState(for: "tool.list-alpha")?.isHovered == true)
        #expect(coordinator.debugTrackState(for: "tool.list-beta")?.isHovered == false)

        pointer.point = Self.center(of: "tool.list-beta", in: afterEntries)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        #expect(coordinator.debugTrackState(for: "tool.list-alpha")?.isHovered == false)
        #expect(coordinator.debugTrackState(for: "tool.list-beta")?.isHovered == true)

        pointer.point = Self.center(of: "tool.list-alpha", in: afterEntries)
        scrollView.setFrameSize(CGSize(width: 260, height: 600))
        scrollView.layoutSubtreeIfNeeded()
        #expect(coordinator.debugTrackState(for: "tool.list-alpha")?.isHovered == true)
        #expect(coordinator.debugTrackState(for: "tool.list-beta")?.isHovered == false)

        coordinator.updatePointerLocation(nil)
        #expect(coordinator.debugTrackState(for: "tool.list-alpha")?.isHovered == false)
        #expect(coordinator.debugTrackState(for: "tool.list-beta")?.isHovered == false)
    }

    @Test @MainActor func favoriteMigrationReconcilesWhenFavoritesAlreadyContainAnotherTool() throws {
        let pointer = SidebarPointerLocationBox()
        let coordinator = SidebarNavigationListCoordinator(
            pointerLocationProvider: { _ in pointer.point }
        )
        let scrollView = coordinator.makeScrollView()
        let beforeEntries = Self.entries(groups: [
            Self.group(section: .favorites, items: [Self.favoriteBeta]),
            Self.group(section: .category(.development), items: [Self.alpha]),
        ])
        pointer.point = Self.center(of: "tool.list-alpha", in: beforeEntries)
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: beforeEntries, favoriteOrder: [.beta])
        )
        let beforeTrack = try #require(
            coordinator.cachedTrackObjectIdentifier(for: "tool.list-alpha")
        )
        #expect(coordinator.debugTrackState(for: "tool.list-alpha")?.isHovered == true)

        let afterEntries = Self.entries(groups: [
            Self.group(
                section: .favorites,
                items: [Self.favoriteBeta, Self.favoriteAlpha]
            ),
        ])
        pointer.point = Self.center(of: "tool.list-alpha", in: afterEntries)
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: afterEntries,
                favoriteOrder: [.beta, .alpha]
            )
        )

        #expect(
            coordinator.cachedTrackObjectIdentifier(for: "tool.list-alpha") == beforeTrack
        )
        #expect(coordinator.debugTrackState(for: "tool.list-alpha")?.isHovered == true)
        #expect(coordinator.debugTrackState(for: "tool.list-beta")?.isHovered == false)
    }

    #endif

    @Test @MainActor func favoriteReducedMotionLandsFinalFramesAndClearsFade() async throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let beforeEntries = Self.entries(groups: [
            Self.group(section: .favorites, items: [Self.favoriteBeta]),
            Self.group(section: .category(.development), items: [Self.alpha]),
        ])
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: beforeEntries,
                favoriteOrder: [.beta],
                reduceMotion: true
            )
        )

        let afterEntries = Self.entries(groups: [
            Self.group(section: .favorites, items: [Self.favoriteBeta, Self.favoriteAlpha])
        ])
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: afterEntries,
                favoriteOrder: [.beta, .alpha],
                reduceMotion: true
            )
        )

        let expected = Self.frame(of: "tool.list-alpha", in: afterEntries)
        let alphaTrack = try #require(
            coordinator.documentView.subviews.first {
                ($0 as? SidebarNavigationTrackView)?.trackID == "tool.list-alpha"
            } as? SidebarNavigationTrackView
        )
        #expect(alphaTrack.frame == expected)
        try await Task.sleep(for: .milliseconds(180))
        #expect(alphaTrack.alphaValue == 1)
    }

    #if DEBUG
    @Test @MainActor func favoriteAnimationCompletionReconcilesStationaryPointerAtFinalFrame() async throws {
        let pointer = SidebarPointerLocationBox()
        let coordinator = SidebarNavigationListCoordinator(
            pointerLocationProvider: { _ in pointer.point }
        )
        let scrollView = coordinator.makeScrollView()
        let beforeEntries = Self.entries(
            groups: [Self.group(section: .category(.development), items: [Self.alpha, Self.beta])]
        )
        pointer.point = Self.center(of: "tool.list-alpha", in: beforeEntries)
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: beforeEntries, favoriteOrder: [])
        )
        #expect(coordinator.debugTrackState(for: "tool.list-alpha")?.isHovered == true)

        let afterEntries = Self.entries(groups: [
            Self.group(section: .favorites, items: [Self.favoriteAlpha]),
            Self.group(section: .category(.development), items: [Self.beta]),
        ])
        let finalPoint = Self.center(of: "tool.list-alpha", in: afterEntries)
        pointer.point = nil
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: afterEntries,
                favoriteOrder: [.alpha],
                reduceMotion: false
            )
        )
        #expect(coordinator.debugTrackState(for: "tool.list-alpha")?.isHovered == false)

        pointer.point = finalPoint
        try await waitUntil {
            coordinator.debugTrackState(for: "tool.list-alpha")?.isHovered == true
        }
        #expect(coordinator.debugTrackState(for: "tool.list-beta")?.isHovered == false)
    }

    @Test @MainActor func selectionIndicatorSlidesToNewRowOnPureToolSwitch() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let entries = Self.entries(
            groups: [Self.group(section: .category(.development), items: [Self.alpha, Self.beta])]
        )

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: entries,
                selectedToolID: .alpha,
                selectedSection: .category(.development),
                reduceMotion: false
            )
        )
        var indicator = coordinator.debugSelectionIndicatorState
        #expect(indicator.isVisible)
        #expect(indicator.frame == Self.frame(of: "tool.list-alpha", in: entries))

        // Pure tool switch on an unchanged plan: contentOnly — the chrome
        // springs to the incoming row while track identity stays stable.
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: entries,
                selectedToolID: .beta,
                selectedSection: .category(.development),
                reduceMotion: false
            )
        )
        indicator = coordinator.debugSelectionIndicatorState
        #expect(indicator.isVisible)
        #expect(indicator.frame == Self.frame(of: "tool.list-beta", in: entries))

        // Reduce Motion lands the same frame without any slide choreography.
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: entries,
                selectedToolID: .alpha,
                selectedSection: .category(.development),
                reduceMotion: true
            )
        )
        indicator = coordinator.debugSelectionIndicatorState
        #expect(indicator.isVisible)
        #expect(indicator.frame == Self.frame(of: "tool.list-alpha", in: entries))
    }

    @Test @MainActor func selectionIndicatorHidesWhenActiveSectionCollapsesAndReturnsOnExpand() async throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let devGroup = Self.group(section: .category(.development), items: [Self.alpha, Self.beta])
        let webGroup = Self.group(section: .category(.web), items: [Self.gamma])
        let expanded = SidebarNavigationEntryProjection.entries(
            groups: [devGroup, webGroup],
            isSearchActive: false,
            isSectionExpanded: { _ in true }
        )

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: expanded,
                selectedToolID: .alpha,
                selectedSection: .category(.development),
                reduceMotion: false
            )
        )
        #expect(coordinator.debugSelectionIndicatorState.isVisible)

        // Collapsing the section that owns the selection runs the disclosure
        // accordion; the chrome must end hidden (its row's height is 0).
        let collapsed = SidebarNavigationEntryProjection.entries(
            groups: [devGroup, webGroup],
            isSearchActive: false,
            isSectionExpanded: { $0 != .category(.development) }
        )
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: collapsed,
                selectedToolID: .alpha,
                selectedSection: .category(.development),
                reduceMotion: false
            )
        )
        try await waitUntil { !coordinator.debugSelectionIndicatorState.isVisible }

        // Re-expanding returns the chrome to the selected row's final frame.
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: expanded,
                selectedToolID: .alpha,
                selectedSection: .category(.development),
                reduceMotion: false
            )
        )
        try await waitUntil { coordinator.debugSelectionIndicatorState.isVisible }
        #expect(
            coordinator.debugSelectionIndicatorState.frame
                == Self.frame(of: "tool.list-alpha", in: expanded)
        )
    }

    @Test @MainActor func selectionIndicatorHidesUnderSearchFilterAndWithoutSelection() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let devGroup = Self.group(section: .category(.development), items: [Self.alpha, Self.beta])
        let entries = Self.entries(groups: [devGroup])

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: entries,
                selectedToolID: .alpha,
                selectedSection: .category(.development),
                reduceMotion: false
            )
        )
        #expect(coordinator.debugSelectionIndicatorState.isVisible)

        // Search rebuild drops the selected row from the filtered entries:
        // immediate mode must hide the chrome at once.
        let searchEntries = SidebarNavigationEntryProjection.entries(
            groups: [Self.group(section: .category(.development), items: [Self.beta])],
            isSearchActive: true,
            isSectionExpanded: { _ in true }
        )
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: searchEntries,
                selectedToolID: .alpha,
                selectedSection: .category(.development),
                isSearchActive: true,
                reduceMotion: false
            )
        )
        #expect(!coordinator.debugSelectionIndicatorState.isVisible)

        // No selection (workspace focus): chrome stays hidden even though
        // rows are visible again.
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: entries,
                selectedToolID: nil,
                selectedSection: nil,
                isSearchActive: false,
                reduceMotion: false
            )
        )
        #expect(!coordinator.debugSelectionIndicatorState.isVisible)
    }

    @Test @MainActor func collapsedOrInactiveTracksCannotRetainHover() throws {
        let pointer = SidebarPointerLocationBox()
        let coordinator = SidebarNavigationListCoordinator(
            pointerLocationProvider: { _ in pointer.point }
        )
        let scrollView = coordinator.makeScrollView()
        let group = Self.group(section: .category(.development), items: [Self.alpha])
        let expanded = Self.entries(groups: [group])
        pointer.point = Self.center(of: "tool.list-alpha", in: expanded)
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: expanded, reduceMotion: true)
        )
        #expect(coordinator.debugTrackState(for: "tool.list-alpha")?.isHovered == true)

        let collapsed = SidebarNavigationEntryProjection.entries(
            groups: [group],
            isSearchActive: false,
            isSectionExpanded: { _ in false }
        )
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: collapsed, reduceMotion: true)
        )

        let state = try #require(coordinator.debugTrackState(for: "tool.list-alpha"))
        #expect(state.isHidden)
        #expect(!state.isInteractionEnabled)
        #expect(!state.isHovered)
    }

    @Test @MainActor func hoverSkipsTrailingSpacingAndCollapsedTracks() throws {
        let pointer = SidebarPointerLocationBox()
        let coordinator = SidebarNavigationListCoordinator(
            pointerLocationProvider: { _ in pointer.point }
        )
        let scrollView = coordinator.makeScrollView()
        let expandedGroup = Self.group(
            section: .category(.development),
            items: [Self.alpha]
        )
        let collapsedGroup = Self.group(
            section: .category(.utility),
            items: [Self.beta]
        )
        let entries = SidebarNavigationEntryProjection.entries(
            groups: [expandedGroup, collapsedGroup],
            isSearchActive: false,
            isSectionExpanded: { section in section == .category(.development) }
        )
        pointer.point = Self.center(of: "tool.list-alpha", in: entries)

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: entries, reduceMotion: true)
        )

        #expect(coordinator.debugTrackState(for: "tool.list-alpha")?.isHovered == true)
        #expect(coordinator.debugTrackState(for: "tool.list-beta")?.isHovered == false)
    }

    @Test @MainActor func collapsedToolTrackKeepsNaturalContentGeometry() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let collapsed = SidebarNavigationEntryProjection.entries(
            groups: [Self.group(section: .category(.development), items: [Self.alpha])],
            isSearchActive: false,
            isSectionExpanded: { _ in false }
        )

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: collapsed, reduceMotion: true)
        )

        let state = try #require(coordinator.debugTrackState(for: "tool.list-alpha"))
        #expect(state.frameHeight == 0)
        #expect(state.contentHeight == SidebarMetrics.expandedRowHeight)
        #expect(state.isHidden)
        #expect(!state.isInteractionEnabled)
        #expect(state.isAccessibilityHidden)
    }

    #endif

    @Test @MainActor func documentReplacesItsVisiblePointerTrackingArea() {
        let documentView = SidebarNavigationDocumentView()
        documentView.frame = CGRect(x: 0, y: 0, width: 220, height: 400)

        documentView.updateTrackingAreas()
        documentView.updateTrackingAreas()

        let pointerAreas = documentView.trackingAreas.filter { area in
            area.options.contains(.mouseEnteredAndExited)
                && area.options.contains(.mouseMoved)
                && area.options.contains(.activeInKeyWindow)
                && area.options.contains(.inVisibleRect)
        }
        #expect(pointerAreas.count == 1)
        #expect(pointerAreas.first?.owner === documentView)
    }

    @Test @MainActor func scrollViewAndDocumentViewConfigureFullLayerBackingAndPredominantScrolling() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = try #require(coordinator.makeScrollView() as? SidebarNavigationScrollView)

        #expect(scrollView.wantsLayer)
        #expect(scrollView.contentView.wantsLayer)
        #expect(coordinator.documentView.wantsLayer)
        #expect(coordinator.documentView.layerContentsRedrawPolicy == .onSetNeedsDisplay)
        #expect(scrollView.usesPredominantAxisScrolling)
        // No native scroller lane at all: the stock overlay knob fattens under
        // the pointer and its rendering cannot be taken over reliably.
        #expect(!scrollView.hasVerticalScroller)
        #expect(scrollView.verticalScroller == nil)
        // The self-drawn indicator rides topmost as pure chrome, sized to the
        // scroll view once layout runs.
        let indicator = scrollView.sidebarScrollIndicator
        #expect(indicator.superview === scrollView)
        scrollView.needsLayout = true
        scrollView.layoutSubtreeIfNeeded()
        #expect(indicator.frame == scrollView.bounds)
    }

    #if DEBUG
    @Test @MainActor func scrollIndicatorKnobTracksScrollProportionAndMinimumLength() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = try #require(coordinator.makeScrollView() as? SidebarNavigationScrollView)
        let indicator = scrollView.sidebarScrollIndicator
        scrollView.setFrameSize(NSSize(width: 220, height: 400))
        scrollView.needsLayout = true
        scrollView.layoutSubtreeIfNeeded()
        coordinator.documentView.frame = NSRect(x: 0, y: 0, width: 220, height: 1_200)
        indicator.refresh()

        // Viewport 400 of document 1200 at offset 300: proportion 0.375 of the
        // post-inset travel, trailing edge 2pt in from the sidebar border.
        scrollView.contentView.bounds.origin.y = 300
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let knob = indicator.debugKnobFrame
        #expect(knob.width == SidebarScrollIndicatorView.knobWidth)
        #expect(abs(knob.height - 400.0 * 400.0 / 1_200.0) < 0.01)
        #expect(knob.origin.x == 220 - SidebarScrollIndicatorView.knobTrailingInset - SidebarScrollIndicatorView.knobWidth)
        let travel = 400 - 2 * SidebarScrollIndicatorView.laneVerticalInset - knob.height
        #expect(abs(knob.origin.y - (SidebarScrollIndicatorView.laneVerticalInset + 0.375 * travel)) < 0.5)

        // Extremely long documents clamp to the minimum capsule length.
        coordinator.documentView.frame = NSRect(x: 0, y: 0, width: 220, height: 18_000)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        #expect(indicator.debugKnobFrame.height == SidebarScrollIndicatorView.minKnobLength)
    }

    @Test @MainActor func scrollIndicatorRevealsOnScrollAndFadesAfterIdle() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = try #require(coordinator.makeScrollView() as? SidebarNavigationScrollView)
        let indicator = scrollView.sidebarScrollIndicator
        coordinator.documentView.frame = NSRect(x: 0, y: 0, width: 220, height: 1_200)
        indicator.refresh()
        #expect(indicator.debugOpacity == 0)

        indicator.noteLiveScrollStarted()
        #expect(indicator.debugOpacity == 1)

        // The idle window keeps the knob visible; the scheduled hide lands it.
        indicator.noteLiveScrollEnded()
        #expect(indicator.debugOpacity == 1)
        indicator.performScheduledHide()
        #expect(indicator.debugOpacity == 0)

        // Lane hover reveals the same thin capsule, and the idle hide is a
        // no-op while the pointer stays in the strip.
        indicator.setLaneHovered(true)
        #expect(indicator.debugOpacity == 1)
        indicator.performScheduledHide()
        #expect(indicator.debugOpacity == 1)
        indicator.setLaneHovered(false)
    }

    @Test @MainActor func scrollIndicatorStaysHiddenWhenContentFits() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = try #require(coordinator.makeScrollView() as? SidebarNavigationScrollView)
        let indicator = scrollView.sidebarScrollIndicator
        coordinator.documentView.frame = NSRect(x: 0, y: 0, width: 220, height: 300)
        indicator.refresh()

        // Even an active scroll lifecycle cannot reveal a knob when there is
        // nothing to scroll (autohide's belt-and-braces).
        indicator.noteLiveScrollStarted()
        #expect(indicator.debugOpacity == 0)
        indicator.noteLiveScrollEnded()
    }

    @Test @MainActor func liveScrollingSuspendsHoverReconciliationUntilScrollEnds() throws {
        let pointer = SidebarPointerLocationBox()
        let coordinator = SidebarNavigationListCoordinator(
            pointerLocationProvider: { _ in pointer.point }
        )
        let scrollView = coordinator.makeScrollView()
        let entries = Self.entries(
            groups: [Self.group(section: .category(.development), items: [Self.alpha, Self.beta])]
        )
        pointer.point = Self.center(of: "tool.list-alpha", in: entries)
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: entries, favoriteOrder: [])
        )
        #expect(coordinator.debugTrackState(for: "tool.list-alpha")?.isHovered == true)
        #expect(coordinator.debugTrackState(for: "tool.list-beta")?.isHovered == false)

        NotificationCenter.default.post(
            name: NSScrollView.willStartLiveScrollNotification,
            object: scrollView
        )
        guard let customScrollView = scrollView as? SidebarNavigationScrollView else {
            Issue.record("scrollView must be SidebarNavigationScrollView")
            return
        }
        #expect(customScrollView.isLiveScrolling)

        pointer.point = Self.center(of: "tool.list-beta", in: entries)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        #expect(coordinator.debugTrackState(for: "tool.list-alpha")?.isHovered == true)
        #expect(coordinator.debugTrackState(for: "tool.list-beta")?.isHovered == false)

        NotificationCenter.default.post(
            name: NSScrollView.didEndLiveScrollNotification,
            object: scrollView
        )
        #expect(!customScrollView.isLiveScrolling)
        #expect(coordinator.debugTrackState(for: "tool.list-alpha")?.isHovered == false)
        #expect(coordinator.debugTrackState(for: "tool.list-beta")?.isHovered == true)
    }

    @Test @MainActor func unchangedPresentationShortCircuitsWhileSelectionStillRewrites() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let entries = Self.entries(
            groups: [Self.group(section: .category(.development), items: [Self.alpha, Self.beta])]
        )

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: entries,
                selectedToolID: .alpha,
                reduceMotion: true
            )
        )
        let before = try #require(coordinator.cachedTrackObjectIdentifier(for: "tool.list-alpha"))
        let beforeIDs = coordinator.activeTrackIDs
        let beforeAlpha = try #require(coordinator.debugTrackState(for: "tool.list-alpha"))

        // Identical presentation-driving inputs must skip full reconcile/host rewrite.
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: entries,
                selectedToolID: .alpha,
                reduceMotion: true
            )
        )
        #expect(coordinator.cachedTrackObjectIdentifier(for: "tool.list-alpha") == before)
        #expect(coordinator.activeTrackIDs == beforeIDs)
        let unchangedAlpha = try #require(coordinator.debugTrackState(for: "tool.list-alpha"))
        #expect(unchangedAlpha.frameHeight == beforeAlpha.frameHeight)
        #expect(unchangedAlpha.isInteractionEnabled == beforeAlpha.isInteractionEnabled)

        // Selection still has to rewrite hosted content without destroying track identity.
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: entries,
                selectedToolID: .beta,
                reduceMotion: true
            )
        )
        #expect(coordinator.cachedTrackObjectIdentifier(for: "tool.list-alpha") == before)
        #expect(coordinator.activeTrackIDs == beforeIDs)
        let afterSelection = try #require(coordinator.debugTrackState(for: "tool.list-alpha"))
        #expect(afterSelection.frameHeight == beforeAlpha.frameHeight)
        #expect(afterSelection.isInteractionEnabled)
    }

    #endif

    @Test @MainActor func collapsePreparationDisablesHostedControlsAndAccessibilityImmediately() {
        let button = NSButton(title: "Alpha", target: nil, action: nil)
        let track = SidebarNavigationTrackView(
            trackID: "tool.list-alpha",
            groupID: "category.development",
            kind: .tool(.alpha),
            naturalContentHeight: SidebarMetrics.expandedRowHeight,
            hostedContentView: button
        )
        track.frame = CGRect(x: 0, y: 0, width: 200, height: 0)
        track.layoutSubtreeIfNeeded()

        track.applyInteraction(.preparing(targetExpanded: false))

        #expect(!track.isHidden)
        #expect(!button.isEnabled)
        #expect(button.isAccessibilityHidden())
        #expect(track.hitTest(NSPoint(x: 2, y: 2)) == nil)
        #expect(button.frame.height == SidebarMetrics.expandedRowHeight)
    }

    @Test @MainActor func expansionPreparationKeepsHostedControlsEnabledWhileStandardHitTestingWaits() {
        let button = NSButton(title: "Alpha", target: nil, action: nil)
        let track = SidebarNavigationTrackView(
            trackID: "tool.list-alpha",
            groupID: "category.development",
            kind: .tool(.alpha),
            naturalContentHeight: SidebarMetrics.expandedRowHeight,
            hostedContentView: button
        )
        track.frame = CGRect(
            x: 0,
            y: 0,
            width: 200,
            height: SidebarMetrics.expandedRowHeight
        )
        track.layoutSubtreeIfNeeded()

        track.applyInteraction(.preparing(targetExpanded: true))

        #expect(!track.isHidden)
        #expect(button.isEnabled)
        #expect(button.isAccessibilityHidden())
        #expect(track.hitTest(NSPoint(x: 2, y: 2)) == nil)
        #if DEBUG
        #expect(track.debugState.acceptsPresentationSelection)
        #endif
    }

    @Test @MainActor func presentationSelectionLandsLatestExpansionAndSelectsExactlyOnce() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let group = Self.group(section: .category(.development), items: [Self.alpha])
        let collapsed = SidebarNavigationEntryProjection.entries(
            groups: [group],
            isSearchActive: false,
            isSectionExpanded: { _ in false }
        )
        let expanded = Self.entries(groups: [group])
        var selections: [ToolID] = []

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: collapsed, reduceMotion: true)
        )
        #expect(!coordinator.activatePresentationTool(.alpha))

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: expanded,
                reduceMotion: false,
                onSelectTool: { selections.append($0) }
            )
        )

        #if DEBUG
        let preparing = try #require(
            coordinator.debugTrackState(for: "tool.list-alpha")
        )
        #expect(!preparing.isInteractionEnabled)
        #expect(preparing.areHostedControlsEnabled)
        #expect(preparing.acceptsPresentationSelection)
        #endif

        #expect(coordinator.activatePresentationTool(.alpha))
        #expect(selections == [.alpha])

        #if DEBUG
        let landed = try #require(
            coordinator.debugTrackState(for: "tool.list-alpha")
        )
        #expect(landed.frameHeight == SidebarMetrics.expandedRowHeight)
        #expect(landed.isInteractionEnabled)
        #expect(landed.areHostedControlsEnabled)
        #expect(!landed.isAccessibilityHidden)
        #expect(!landed.acceptsPresentationSelection)
        #endif
        #expect(!coordinator.activatePresentationTool(.alpha))
        #expect(selections == [.alpha])
    }

    @Test @MainActor func keyboardSelectionLandsActiveExpansionBeforeMoving() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let group = Self.group(
            section: .category(.development),
            items: [Self.alpha, Self.beta]
        )
        let collapsed = SidebarNavigationEntryProjection.entries(
            groups: [group],
            isSearchActive: false,
            isSectionExpanded: { _ in false }
        )
        let expanded = Self.entries(groups: [group])
        var selections: [ToolID] = []

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: collapsed, reduceMotion: true)
        )
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: expanded,
                reduceMotion: false,
                onSelectTool: { selections.append($0) }
            )
        )

        let event = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: 125
        ))
        coordinator.documentView.keyDown(with: event)

        #expect(selections == [.alpha])
        #if DEBUG
        let landed = try #require(
            coordinator.debugTrackState(for: "tool.list-alpha")
        )
        #expect(landed.isInteractionEnabled)
        #expect(!landed.isAccessibilityHidden)
        #expect(!landed.acceptsPresentationSelection)
        #endif
    }

    #if DEBUG
    @Test @MainActor func tripleToggleFinishesAtLatestTargetAndReduceMotionLandsImmediately() async throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let expanded = Self.entries(
            groups: [Self.group(section: .category(.development), items: [Self.alpha])]
        )
        let collapsed = SidebarNavigationEntryProjection.entries(
            groups: [Self.group(section: .category(.development), items: [Self.alpha])],
            isSearchActive: false,
            isSectionExpanded: { _ in false }
        )

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: expanded, reduceMotion: true)
        )
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: collapsed, reduceMotion: false)
        )
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: expanded, reduceMotion: false)
        )
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: collapsed, reduceMotion: false)
        )

        try await waitUntil {
            coordinator.debugTrackState(for: "tool.list-alpha")?.isHidden == true
        }
        let finalCollapsed = try #require(
            coordinator.debugTrackState(for: "tool.list-alpha")
        )
        #expect(finalCollapsed.frameHeight == 0)
        #expect(finalCollapsed.isHidden)
        #expect(!finalCollapsed.isInteractionEnabled)

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: expanded, reduceMotion: false)
        )
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: expanded, reduceMotion: true)
        )

        let reducedMotionLanding = try #require(
            coordinator.debugTrackState(for: "tool.list-alpha")
        )
        #expect(reducedMotionLanding.frameHeight == SidebarMetrics.expandedRowHeight)
        #expect(!reducedMotionLanding.isHidden)
        #expect(reducedMotionLanding.isInteractionEnabled)
        #expect(!reducedMotionLanding.isAccessibilityHidden)
    }

    @Test @MainActor func searchForcesImmediateExpansionThenRestoresPersistedCollapse() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let group = Self.group(section: .category(.development), items: [Self.alpha])
        let collapsed = SidebarNavigationEntryProjection.entries(
            groups: [group],
            isSearchActive: false,
            isSectionExpanded: { _ in false }
        )
        let searching = SidebarNavigationEntryProjection.entries(
            groups: [group],
            isSearchActive: true,
            isSectionExpanded: { _ in false }
        )

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: collapsed, reduceMotion: false)
        )
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: searching,
                isSearchActive: true,
                reduceMotion: false
            )
        )
        let searchingState = try #require(
            coordinator.debugTrackState(for: "tool.list-alpha")
        )
        #expect(searchingState.frameHeight == SidebarMetrics.expandedRowHeight)
        #expect(searchingState.isInteractionEnabled)

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: collapsed, reduceMotion: false)
        )
        let restored = try #require(
            coordinator.debugTrackState(for: "tool.list-alpha")
        )
        #expect(restored.frameHeight == 0)
        #expect(restored.isHidden)
        #expect(!restored.isInteractionEnabled)
    }

    #endif

    @Test @MainActor func resizePreservesHostedContentGeometryAfterFinalLayoutFlush() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let container = NSView(frame: CGRect(x: 0, y: 0, width: SidebarView.idealWidth, height: 600))
        scrollView.frame = container.bounds
        scrollView.autoresizingMask = [.width, .height]
        container.addSubview(scrollView)
        container.layoutSubtreeIfNeeded()
        let entries = Self.entries(
            groups: [Self.group(section: .category(.development), items: [Self.alpha])]
        )

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(entries: entries)
        )
        let track = try #require(
            coordinator.documentView.subviews.first { ($0 as? SidebarNavigationTrackView)?.trackID == "tool.list-alpha" }
                as? SidebarNavigationTrackView
        )
        let initialViewportWidth = scrollView.contentSize.width
        #expect(track.frame.width == initialViewportWidth - SidebarNavigationLayout.horizontalPadding * 2)

        container.setFrameSize(CGSize(width: 260, height: 600))
        // NSViewRepresentable's parent assigns the native scroll view's frame
        // during layout; make that production placement explicit in this
        // isolated AppKit fixture before flushing its subtree.
        scrollView.frame = container.bounds
        container.layoutSubtreeIfNeeded()

        let viewportWidth = scrollView.contentSize.width
        #expect(viewportWidth == 260)
        #expect(track.frame.width == viewportWidth - SidebarNavigationLayout.horizontalPadding * 2)
        #expect(coordinator.documentView.frame.width == max(viewportWidth, SidebarView.idealWidth))
        #expect(track.hostedContentView.frame.width == track.frame.width)
        #expect(track.hostedContentView.frame.height == SidebarMetrics.expandedRowHeight)
    }

    @Test @MainActor func selectionRevealScrollsOffscreenToolIntoView() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let entries = Self.tallEntries()
        let selectedToolID = Self.tallToolID(Self.tallItemCount - 1)

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: entries,
                selectedToolID: Self.tallToolID(0),
                selectedSection: .category(.development),
                reduceMotion: true
            )
        )
        #expect(scrollView.contentView.bounds.origin.y == 0)

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: entries,
                selectedToolID: selectedToolID,
                selectedSection: .category(.development),
                reduceMotion: true
            )
        )

        let viewportHeight = scrollView.contentView.bounds.height
        let originY = scrollView.contentView.bounds.origin.y
        let selectedFrame = Self.frame(of: "tool.\(selectedToolID.rawValue)", in: entries)
        let expectedOrigin = Self.expectedBottomRevealOrigin(
            for: "tool.\(selectedToolID.rawValue)",
            in: entries,
            viewportHeight: viewportHeight
        )
        #expect(abs(originY - expectedOrigin) < 0.5)
        #expect(selectedFrame.minY >= originY)
        #expect(selectedFrame.maxY <= originY + viewportHeight)
        #if DEBUG
        #expect(coordinator.debugSelectionIndicatorState.frame == selectedFrame)
        #endif
        // 直接切换选中工具不改变分类展开状态。
        #expect(coordinator.activeTrackIDs == entries.map(\.id))
    }

    @Test @MainActor func selectionRevealLeavesFullyVisibleToolInPlace() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let entries = Self.tallEntries()
        let visibleToolID = Self.tallToolID(3)
        let visibleFrame = Self.frame(of: "tool.\(visibleToolID.rawValue)", in: entries)

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: entries,
                selectedToolID: Self.tallToolID(0),
                selectedSection: .category(.development),
                reduceMotion: true
            )
        )

        // 行整体可见，且距视口顶部只有 3pt——小于露出逻辑的 8pt 内边距。
        // 已可见时不得为了补内边距而滚动。
        let initialOriginY = visibleFrame.minY - 3
        scrollView.contentView.bounds.origin.y = initialOriginY
        scrollView.reflectScrolledClipView(scrollView.contentView)

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: entries,
                selectedToolID: visibleToolID,
                selectedSection: .category(.development),
                reduceMotion: true
            )
        )

        #expect(abs(scrollView.contentView.bounds.origin.y - initialOriginY) < 0.001)
    }

    @Test @MainActor func clearingSearchRevealsRestoredSelection() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let entries = Self.tallEntries()
        let selectedToolID = Self.tallToolID(Self.tallItemCount - 1)
        let filteredEntries = SidebarNavigationEntryProjection.entries(
            groups: [Self.group(section: .category(.development), items: [Self.alpha, Self.beta])],
            isSearchActive: true,
            isSectionExpanded: { _ in false }
        )

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: filteredEntries,
                selectedToolID: selectedToolID,
                selectedSection: .category(.development),
                isSearchActive: true,
                reduceMotion: true
            )
        )
        #expect(scrollView.contentView.bounds.origin.y == 0)
        #if DEBUG
        #expect(!coordinator.debugSelectionIndicatorState.isVisible)
        #endif

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: entries,
                selectedToolID: selectedToolID,
                selectedSection: .category(.development),
                isSearchActive: false,
                reduceMotion: true
            )
        )

        let viewportHeight = scrollView.contentView.bounds.height
        let originY = scrollView.contentView.bounds.origin.y
        let selectedFrame = Self.frame(of: "tool.\(selectedToolID.rawValue)", in: entries)
        let expectedOrigin = Self.expectedBottomRevealOrigin(
            for: "tool.\(selectedToolID.rawValue)",
            in: entries,
            viewportHeight: viewportHeight
        )
        #expect(abs(originY - expectedOrigin) < 0.5)
        #expect(selectedFrame.minY >= originY)
        #expect(selectedFrame.maxY <= originY + viewportHeight)
        #if DEBUG
        #expect(coordinator.debugSelectionIndicatorState.isVisible)
        #endif
        #expect(coordinator.activeTrackIDs == entries.map(\.id))
    }

    @Test @MainActor func firstPresentationRevealsSelectedToolOutsideViewport() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let entries = Self.tallEntries()
        let selectedToolID = Self.tallToolID(Self.tallItemCount - 1)

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: entries,
                selectedToolID: selectedToolID,
                selectedSection: .category(.development),
                reduceMotion: true
            )
        )

        let viewportHeight = scrollView.contentView.bounds.height
        let originY = scrollView.contentView.bounds.origin.y
        let selectedFrame = Self.frame(of: "tool.\(selectedToolID.rawValue)", in: entries)
        let expectedOrigin = Self.expectedBottomRevealOrigin(
            for: "tool.\(selectedToolID.rawValue)",
            in: entries,
            viewportHeight: viewportHeight
        )
        #expect(abs(originY - expectedOrigin) < 0.5)
        #expect(selectedFrame.minY >= originY)
        #expect(selectedFrame.maxY <= originY + viewportHeight)
    }

    @Test @MainActor func viewportBecomingReadyCompletesInitialSelectionReveal() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let entries = Self.tallEntries()
        let selectedToolID = Self.tallToolID(Self.tallItemCount - 1)

        // SwiftUI can install the representable before AppKit assigns its real
        // size. The first update then sees a zero-height viewport and cannot
        // reveal anything; the pending reveal must finish when layout arrives.
        scrollView.setFrameSize(CGSize(width: SidebarView.idealWidth, height: 0))
        scrollView.layoutSubtreeIfNeeded()

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: entries,
                selectedToolID: selectedToolID,
                selectedSection: .category(.development),
                reduceMotion: true
            )
        )
        #expect(scrollView.contentView.bounds.origin.y == 0)

        scrollView.setFrameSize(CGSize(width: SidebarView.idealWidth, height: 600))
        scrollView.layoutSubtreeIfNeeded()

        let viewportHeight = scrollView.contentView.bounds.height
        let originY = scrollView.contentView.bounds.origin.y
        let selectedFrame = Self.frame(of: "tool.\(selectedToolID.rawValue)", in: entries)
        let expectedOrigin = Self.expectedBottomRevealOrigin(
            for: "tool.\(selectedToolID.rawValue)",
            in: entries,
            viewportHeight: viewportHeight
        )
        #expect(abs(originY - expectedOrigin) < 0.5)
        #expect(selectedFrame.minY >= originY)
        #expect(selectedFrame.maxY <= originY + viewportHeight)
    }

    @Test @MainActor func initialNilSelectionDoesNotReclaimScrollOnLaterResize() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let entries = Self.tallEntries()
        let selectedToolID = Self.tallToolID(Self.tallItemCount - 1)

        // 首次呈现时没有选中项（默认 autoResumeLastTool=false 的启动路径），
        // 初始 reveal 阶段仍应在真实 viewport 到达后结束。
        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: entries,
                selectedToolID: nil,
                selectedSection: nil,
                reduceMotion: true
            )
        )

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: entries,
                selectedToolID: selectedToolID,
                selectedSection: .category(.development),
                reduceMotion: true
            )
        )

        scrollView.contentView.bounds.origin.y = 200
        scrollView.reflectScrolledClipView(scrollView.contentView)
        scrollView.setFrameSize(CGSize(width: 260, height: 620))
        scrollView.layoutSubtreeIfNeeded()

        #expect(abs(scrollView.contentView.bounds.origin.y - 200) < 0.001)
    }

    @Test @MainActor func nonSelectionUpdateKeepsUserScrollOffset() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let entries = Self.tallEntries()

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: entries,
                selectedToolID: Self.tallToolID(0),
                selectedSection: .category(.development),
                reduceMotion: true
            )
        )

        // 用户手动滚开，选中行在视口外；普通重布局/主题变化不得把视口拉回。
        scrollView.contentView.bounds.origin.y = 200
        scrollView.reflectScrolledClipView(scrollView.contentView)

        scrollView.setFrameSize(CGSize(width: 260, height: 600))
        scrollView.layoutSubtreeIfNeeded()
        #expect(abs(scrollView.contentView.bounds.origin.y - 200) < 0.001)

        coordinator.update(
            scrollView: scrollView,
            configuration: Self.configuration(
                entries: entries,
                selectedToolID: Self.tallToolID(0),
                selectedSection: .category(.development),
                reduceMotion: true,
                colorScheme: .light
            )
        )
        #expect(abs(scrollView.contentView.bounds.origin.y - 200) < 0.001)
    }

    @Test @MainActor func activeSectionChangeReconcilesHeaderAndToolSelectionState() throws {
        let coordinator = SidebarNavigationListCoordinator()
        let scrollView = coordinator.makeScrollView()
        let entries = Self.entries(groups: [
            Self.group(section: .favorites, items: [Self.favoriteAlpha]),
            Self.group(section: .category(.development), items: [Self.beta]),
        ])

        let configDev = Self.configuration(
            entries: entries,
            selectedToolID: .beta,
            selectedSection: .category(.development)
        )
        coordinator.update(scrollView: scrollView, configuration: configDev)

        let devHeaderTrack = try #require(
            coordinator.documentView.subviews.first { ($0 as? SidebarNavigationTrackView)?.trackID == "header.category.development" }
                as? SidebarNavigationTrackView
        )
        let favHeaderTrack = try #require(
            coordinator.documentView.subviews.first { ($0 as? SidebarNavigationTrackView)?.trackID == "header.favorites" }
                as? SidebarNavigationTrackView
        )
        #expect(devHeaderTrack.trackID == "header.category.development")
        #expect(favHeaderTrack.trackID == "header.favorites")

        let configFav = Self.configuration(
            entries: entries,
            selectedToolID: .alpha,
            selectedSection: .favorites
        )
        coordinator.update(scrollView: scrollView, configuration: configFav)

        #expect(coordinator.activeTrackIDs.contains("header.favorites"))
        #expect(coordinator.activeTrackIDs.contains("header.category.development"))
    }

    private static func configuration(
        entries: [SidebarNavigationEntry],
        favoriteOrder: [ToolID] = [],
        selectedToolID: ToolID? = nil,
        selectedSection: ToolNavigationSection? = nil,
        isSearchActive: Bool = false,
        reduceMotion: Bool = true,
        colorScheme: AppThemePreference = .dark,
        onSelectTool: @escaping (ToolID) -> Void = { _ in }
    ) -> SidebarNavigationListConfiguration {
        SidebarNavigationListConfiguration(
            entries: entries,
            selectedToolID: selectedToolID,
            selectedSection: selectedSection,
            favoriteOrder: favoriteOrder,
            isSearchActive: isSearchActive,
            reduceMotion: reduceMotion,
            colorScheme: colorScheme,
            onSelectTool: onSelectTool,
            onToggleFavorite: { _ in },
            onToggleSection: { _ in }
        )
    }

    @MainActor
    private static func center(
        of trackID: String,
        in entries: [SidebarNavigationEntry]
    ) -> CGPoint {
        let frame = frame(of: trackID, in: entries)
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    @MainActor
    private static func frame(
        of trackID: String,
        in entries: [SidebarNavigationEntry]
    ) -> CGRect {
        let plan = SidebarNavigationLayout.plan(
            entries: entries,
            width: SidebarView.idealWidth
        )
        return plan.targets.first(where: { $0.id == trackID })?.frame ?? .null
    }

    private static func entries(groups: [ToolNavigationGroup]) -> [SidebarNavigationEntry] {
        SidebarNavigationEntryProjection.entries(
            groups: groups,
            isSearchActive: false,
            isSectionExpanded: { _ in true }
        )
    }

    private static let tallItemCount = 24

    private static func tallToolID(_ index: Int) -> ToolID {
        ToolID(rawValue: "list-row-\(index)")
    }

    private static func tallEntries() -> [SidebarNavigationEntry] {
        let items = (0..<tallItemCount).map { index in
            item(tallToolID(index), isFavorite: false)
        }
        return entries(groups: [
            group(section: .category(.development), items: items),
        ])
    }

    /// 视口下方露出所需的最小滚动目标：行底 + 8pt 内边距，再夹到文档可滚动范围。
    @MainActor
    private static func expectedBottomRevealOrigin(
        for trackID: String,
        in entries: [SidebarNavigationEntry],
        viewportHeight: CGFloat
    ) -> CGFloat {
        let plan = SidebarNavigationLayout.plan(
            entries: entries,
            width: SidebarView.idealWidth
        )
        let frame = plan.targets.first(where: { $0.id == trackID })?.frame ?? .null
        let desiredOriginY = frame.maxY - viewportHeight + 8
        let maximumOriginY = max(0, plan.documentHeight - viewportHeight)
        return min(max(desiredOriginY, 0), maximumOriginY)
    }

    private static var alpha: ToolNavigationItem {
        item(.alpha, isFavorite: false)
    }

    private static var favoriteAlpha: ToolNavigationItem {
        item(.alpha, isFavorite: true)
    }

    private static var beta: ToolNavigationItem {
        item(.beta, isFavorite: false)
    }

    private static var gamma: ToolNavigationItem {
        item(.gamma, isFavorite: false, categoryID: .web)
    }

    private static var favoriteBeta: ToolNavigationItem {
        item(.beta, isFavorite: true)
    }

    private static func group(
        section: ToolNavigationSection,
        items: [ToolNavigationItem]
    ) -> ToolNavigationGroup {
        ToolNavigationGroup(
            title: section == .favorites ? "收藏" : "Development",
            systemImage: section == .favorites ? "star.fill" : "hammer",
            section: section,
            items: items
        )
    }

    private static func item(
        _ id: ToolID,
        isFavorite: Bool,
        categoryID: ToolCategoryID = .development
    ) -> ToolNavigationItem {
        ToolNavigationItem(
            id: id,
            title: id.rawValue,
            categoryID: categoryID,
            systemImage: "gear",
            isFavorite: isFavorite
        )
    }
}

@MainActor
private final class SidebarPointerLocationBox {
    var point: CGPoint?
}

private extension ToolID {
    static let alpha = ToolID(rawValue: "list-alpha")
    static let beta = ToolID(rawValue: "list-beta")
    static let gamma = ToolID(rawValue: "list-gamma")
}
