import AppKit
import Foundation
import SwiftUI
@testable import XTools
import Testing

@Suite(.serialized)
struct CommandPalettePresentationTests {
    @Test @MainActor
    func resultButtonsFollowTheQueryAndRejectOldActionsAfterRemoval() async throws {
        let fixture = try Fixture(reduceMotion: true)
        defer { fixture.dispose() }
        fixture.viewModel.openCommandPalette()
        let field = try await Self.waitForReadyField(in: fixture)
        let delegate = try #require(field.delegate)
        let panel = try #require(field.superview as? CommandPaletteView)
        let scroll = try #require(panel.subviews.compactMap { $0 as? NSScrollView }.first)
        let document = try #require(scroll.documentView)
        let initialTool = fixture.viewModel.selectedToolID
        let expected = try #require(ToolRegistry.default.matchingTools(query: "jwt").first?.id)
        let before = try #require(document.subviews.compactMap { $0 as? CommandPaletteRow }
            .first { $0.item.toolID == expected })
        Self.replaceText("jwt", in: field, delegate: delegate)
        let rows = document.subviews.compactMap { $0 as? CommandPaletteRow }
        try #require(rows.count == 1)
        #expect(rows[0] === before)
        #expect(rows[0].accessibilityRole() == .button)
        #expect(rows[0].accessibilityLabel()?.contains("JWT") == true)
        #expect(rows[0].isAccessibilitySelected())
        #expect(scroll.frame.height == 420)
        Self.replaceText("xtools-no-match-0987654321", in: field, delegate: delegate)
        #expect(before.window == nil)
        #expect(before.sendAction(before.action, to: before.target))
        #expect(fixture.viewModel.selectedToolID == initialTool)
        #expect(fixture.viewModel.showsCommandPalette)
        let clear = try #require(document.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }
            .first { $0.accessibilityIdentifier() == "command-palette.empty.clear" })
        #expect(clear.sendAction(clear.action, to: clear.target))
        #expect(field.stringValue.isEmpty)
        let editor = try #require(field.currentEditor() as? NSTextView)
        let manager = try #require(editor.undoManager)
        #expect(editor.string.isEmpty)
        #expect(!manager.canUndo && !manager.canRedo)
        #expect(manager.isUndoRegistrationEnabled)
        #expect(scroll.frame.height == 420)
        let restored = try #require(document.subviews.compactMap { $0 as? CommandPaletteRow }
            .first { $0.item.toolID == expected })
        #expect(restored.sendAction(restored.action, to: restored.target))
        #expect(fixture.viewModel.selectedToolID == expected)
        #expect(!fixture.viewModel.showsCommandPalette)
    }

    @Test @MainActor
    func nativeOverlayTracksWindowSizeAndClosesOnlyFromTheBackdrop() async throws {
        let fixture = try Fixture(reduceMotion: true, inspectAccessibility: true)
        defer { fixture.dispose() }
        fixture.viewModel.openCommandPalette()
        let field = try await Self.waitForReadyField(in: fixture)
        let panel = try #require(field.superview as? CommandPaletteView)
        let overlay = try #require(panel.superview as? CommandPaletteOverlayView)
        #expect(panel.frame.width == 560)
        #expect(overlay.alphaValue == 1)
        #expect(fixture.window.exposesToAccessibility(field))
        fixture.window.setContentSize(NSSize(width: 1020, height: 680))
        try await Self.waitForCondition(label: "window-sized palette backdrop") {
            fixture.flush()
            return overlay.frame.size == fixture.hostingView.bounds.size &&
                panel.frame.midX == overlay.bounds.midX && panel.frame.midY == overlay.bounds.midY
        }
        func click(at point: NSPoint) throws {
            let event = try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: overlay.convert(point, to: nil), modifierFlags: [],
                timestamp: 0, windowNumber: fixture.window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1
            ))
            overlay.mouseDown(with: event)
        }
        try click(at: NSPoint(x: panel.frame.midX, y: panel.frame.midY))
        #expect(fixture.viewModel.showsCommandPalette)
        let corner = NSPoint(x: 16, y: 16)
        let hitPoint = overlay.convert(corner, to: overlay.superview)
        #expect(overlay.hitTest(hitPoint) === overlay)
        try click(at: corner)
        #expect(!fixture.viewModel.showsCommandPalette)
        #expect(overlay.hitTest(hitPoint) == nil)
        try await Self.waitForCondition(label: "hidden native overlay") {
            fixture.flush()
            return overlay.alphaValue == 0 && overlay.isAccessibilityHidden()
        }
        #expect(!fixture.window.exposesToAccessibility(field))
    }

    @Test @MainActor
    func realRootWindowAttachesLaysOutFocusesAndSuspendsRetainedPalette() async throws {
        let fixture = try Fixture()
        defer { fixture.dispose() }

        withToolAnimation(ToolMotion.Preset.modal, reduceMotion: false) {
            fixture.viewModel.openCommandPalette()
        }
        let field = try await Self.waitForReadyField(in: fixture)

        withToolAnimation(ToolMotion.Preset.modal, reduceMotion: false) {
            fixture.viewModel.closeCommandPalette()
        }
        try await Self.waitForCondition(label: "real palette field suspension") {
            fixture.flush()
            let ownsEditor = field.currentEditor().map {
                fixture.window.firstResponder === $0
            } ?? false
            return !field.isEnabled && !ownsEditor
        }
    }

    @Test @MainActor
    func realRootWindowKeepsLocalQueryOnRefocusAndResetsItForANewSession() async throws {
        let fixture = try Fixture()
        defer { fixture.dispose() }

        fixture.activateWindow()
        withToolAnimation(ToolMotion.Preset.modal, reduceMotion: false) {
            fixture.viewModel.openCommandPalette()
        }
        let field = try await Self.waitForReadyField(in: fixture)
        let editor = try #require(field.currentEditor() as? NSTextView)
        let delegate = try #require(field.delegate)
        Self.replaceText("jwt", in: field, delegate: delegate)
        var filteredRows: [CommandPaletteRevealView] = []
        try await Self.waitForCondition(label: "filtered palette rows") {
            fixture.flush()
            filteredRows = Self.commandPaletteRevealViews(in: fixture.hostingView)
            return filteredRows.count == 1
        }
        let filteredRowIdentifiers = Set(filteredRows.map(ObjectIdentifier.init))
        let selectionBeforeStaleCommand = fixture.viewModel.selectedToolID

        fixture.viewModel.openCommandPalette()
        fixture.flush()
        #expect(fixture.viewModel.commandPalettePresentationSession == 1)
        #expect(field.stringValue == "jwt")

        withToolAnimation(ToolMotion.Preset.modal, reduceMotion: false) {
            fixture.viewModel.closeCommandPalette()
        }
        // The persistent field retains its text across close, but the close
        // path suspends it: disabled, no field editor, rows retained.
        #expect(field.stringValue == "jwt")
        try await Self.waitForCondition(label: "closed palette field suspension") {
            fixture.flush()
            let ownsEditor = field.currentEditor().map {
                fixture.window.firstResponder === $0
            } ?? false
            return !field.isEnabled && !ownsEditor
        }
        #expect(
            Set(Self.commandPaletteRevealViews(in: fixture.hostingView).map(ObjectIdentifier.init))
                == filteredRowIdentifiers
        )
        #expect(Self.sendCommand(
            #selector(NSResponder.insertNewline(_:)),
            field: field,
            editor: editor,
            delegate: delegate
        ))
        #expect(fixture.viewModel.selectedToolID == selectionBeforeStaleCommand)

        Self.replaceText("base64", in: field, delegate: delegate)
        #expect(Self.sendCommand(
            #selector(NSResponder.cancelOperation(_:)),
            field: field,
            editor: editor,
            delegate: delegate
        ))
        #expect(!fixture.viewModel.showsCommandPalette)
        #expect(fixture.viewModel.selectedToolID == selectionBeforeStaleCommand)

        // Reopening reuses the SAME persistent field: it is re-enabled,
        // synchronously cleared for the new session, and refocused.
        fixture.activateWindow()
        withToolAnimation(ToolMotion.Preset.modal, reduceMotion: false) {
            fixture.viewModel.openCommandPalette()
        }
        let reopenedField = try await Self.waitForReadyField(in: fixture)
        #expect(reopenedField === field)
        #expect(reopenedField.isEnabled)
        #expect(reopenedField.stringValue.isEmpty)

        // The reused field is fully live in the new session: typing filters
        // and Return activates through the same shared activation path.
        let reopenedDelegate = try #require(reopenedField.delegate)
        let reopenedEditor = try #require(reopenedField.currentEditor() as? NSTextView)
        Self.replaceText("jwt", in: reopenedField, delegate: reopenedDelegate)
        let expectedToolID = try #require(ToolRegistry.default.matchingTools(query: "jwt").first?.id)
        #expect(Self.sendCommand(
            #selector(NSResponder.insertNewline(_:)),
            field: reopenedField,
            editor: reopenedEditor,
            delegate: reopenedDelegate
        ))
        #expect(!fixture.viewModel.showsCommandPalette)
        #expect(fixture.viewModel.selectedToolID == expectedToolID)
    }

    @Test @MainActor
    func reopeningRetainsTheSameNativeRowViewsAfterTheFirstPresentation() async throws {
        let fixture = try Fixture()
        defer { fixture.dispose() }

        withToolAnimation(ToolMotion.Preset.modal, reduceMotion: false) {
            fixture.viewModel.openCommandPalette()
        }
        let oldField = try await Self.waitForReadyField(in: fixture)
        let oldEditor = try #require(oldField.currentEditor() as? NSTextView)
        let oldDelegate = try #require(oldField.delegate)
        var oldRows: [CommandPaletteRevealView] = []
        // 行数 = 全部注册工具 + 若干内置面板动作（当前 4 个，见下方注释）。
        // 下限取运行时注册表工具数：既保证每个工具的原生行都真实挂载，
        // 又让注册表增删（如 35→34 的 Hub 合并）不必再手改此锚。
        let minimumRowCount = ToolRegistry.default.matchingTools(query: "").count
        try await Self.waitForCondition(label: "initial palette native rows") {
            fixture.flush()
            oldRows = Self.commandPaletteRevealViews(in: fixture.hostingView)
            return oldRows.count >= minimumRowCount && oldRows.allSatisfy { $0.window === fixture.window }
        }
        let oldRowIdentifiers = Set(oldRows.map(ObjectIdentifier.init))
        #expect(oldRowIdentifiers.count >= minimumRowCount)
        let scrollView = try #require(oldRows.first?.enclosingScrollView)
        let initialScrollOrigin = scrollView.contentView.bounds.origin
        for _ in 0..<25 {
            #expect(Self.sendCommand(
                #selector(NSResponder.moveDown(_:)),
                field: oldField,
                editor: oldEditor,
                delegate: oldDelegate
            ))
        }
        try await Self.waitForCondition(label: "palette keyboard scroll") {
            fixture.flush()
            return abs(scrollView.contentView.bounds.origin.y - initialScrollOrigin.y) > 100
        }

        withToolAnimation(ToolMotion.Preset.modal, reduceMotion: false) {
            fixture.viewModel.closeCommandPalette()
        }
        try await Self.waitForCondition(label: "closed palette native row retention") {
            fixture.flush()
            let retainedRows = Self.commandPaletteRevealViews(in: fixture.hostingView)
            return !oldField.isEnabled
                && Set(retainedRows.map(ObjectIdentifier.init)) == oldRowIdentifiers
        }

        fixture.activateWindow()
        withToolAnimation(ToolMotion.Preset.modal, reduceMotion: false) {
            fixture.viewModel.openCommandPalette()
        }
        _ = try await Self.waitForReadyField(in: fixture)
        var newRows: [CommandPaletteRevealView] = []
        try await Self.waitForCondition(label: "reopened palette native rows") {
            fixture.flush()
            newRows = Self.commandPaletteRevealViews(in: fixture.hostingView)
            return newRows.count >= minimumRowCount && newRows.allSatisfy { $0.window === fixture.window }
        }
        let newRowIdentifiers = Set(newRows.map(ObjectIdentifier.init))

        #expect(newRowIdentifiers == oldRowIdentifiers)
        try await Self.waitForCondition(
            label: "new session scroll reset",
            diagnostic: {
                let current = scrollView.contentView.bounds.origin
                let reopenedScrollView = newRows.first?.enclosingScrollView
                let reopened = reopenedScrollView?.contentView.bounds.origin
                let documentBounds = reopenedScrollView?.documentView?.bounds
                let isFlipped = reopenedScrollView?.documentView?.isFlipped
                return "initial=\(initialScrollOrigin) retained=\(current) reopened=\(String(describing: reopened)) document=\(String(describing: documentBounds)) flipped=\(String(describing: isFlipped))"
            }
        ) {
            fixture.flush()
            guard let documentView = scrollView.documentView else { return false }
            let topY = documentView.isFlipped
                ? documentView.bounds.minY
                : max(
                    documentView.bounds.minY,
                    documentView.bounds.maxY - scrollView.contentView.bounds.height
                )
            return abs(scrollView.contentView.bounds.origin.y - topY) < 1
        }
    }

    @Test @MainActor
    func activatingUUIDCommandGeneratesAndCopiesAFreshUUID() async throws {
        let fixture = try Fixture()
        defer { fixture.dispose() }

        var copiedValues = Set<String>()
        for _ in 0..<2 {
            fixture.viewModel.openCommandPalette()
            let field = try await Self.waitForReadyField(in: fixture)
            let delegate = try #require(field.delegate)
            Self.replaceText("生成并复制", in: field, delegate: delegate)
            try await Self.waitForCondition(label: "uuid command row") {
                fixture.flush()
                return Self.commandPaletteRevealViews(in: fixture.hostingView).count == 1
            }
            let editor = try #require(field.currentEditor() as? NSTextView)
            #expect(Self.sendCommand(
                #selector(NSResponder.insertNewline(_:)),
                field: field,
                editor: editor,
                delegate: delegate
            ))
            #expect(!fixture.viewModel.showsCommandPalette)
            let copied = try #require(fixture.pasteboard.string(forType: .string))
            #expect(UUID(uuidString: copied) != nil)
            #expect(copied == copied.lowercased())
            copiedValues.insert(copied)
        }
        #expect(copiedValues.count == 2)
    }

    @Test(arguments: [false, true]) @MainActor
    func shortcutOpeningDeliversImmediateTypingAndReturnToTheCurrentPalette(warm: Bool) async throws {
        let fixture = try Fixture(reduceMotion: true)
        defer { fixture.dispose() }
        if warm {
            fixture.viewModel.openCommandPalette()
            let previous = try await Self.waitForReadyField(in: fixture)
            fixture.viewModel.closeCommandPalette()
            #expect(!previous.isEnabled)
        }
        fixture.viewModel.focusSearch()
        try await Self.waitForCondition(label: "sidebar search is editing before the shortcut") {
            fixture.flush()
            guard let field = Self.searchField(in: fixture.hostingView, identifier: "sidebar.search"),
                  let editor = field.currentEditor() else { return false }
            return fixture.window.firstResponder === editor
        }
        #expect((Self.searchField(in: fixture.hostingView) != nil) == warm)

        func send(_ characters: String, keyCode: UInt16, flags: NSEvent.ModifierFlags = []) throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: fixture.window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
            ))
            NSApp.sendEvent(event)
        }

        try send("k", keyCode: 40, flags: .command)
        try #require(fixture.viewModel.showsCommandPalette)
        try send("j", keyCode: 38)
        try send("w", keyCode: 13)
        try send("t", keyCode: 17)
        try send("\r", keyCode: 36)

        try await Self.waitForCondition(label: "immediate Return selects the JWT tool", diagnostic: {
            let field = Self.searchField(in: fixture.hostingView)
            return "tool=\(fixture.viewModel.selectedToolID?.rawValue ?? "none") "
                + "palette=\(fixture.viewModel.showsCommandPalette) "
                + "query=\(field?.stringValue ?? "missing") sidebar=\(fixture.viewModel.searchText) "
                + "waiting=\(fixture.viewModel.commandPalettePresentation.isWaitingForOpeningKeys)"
        }) {
            fixture.flush()
            return !fixture.viewModel.showsCommandPalette
                && fixture.viewModel.selectedToolID == ToolID(rawValue: "jwt-parser")
        }
        #expect(fixture.viewModel.searchText.isEmpty)
    }

    @Test(arguments: [false, true]) @MainActor
    func sidebarClickSelectsToolInItsCurrentSection(isFavorite: Bool) async throws {
        let toolID: ToolID = "base64-file-converter"
        let expectedGroup = isFavorite ? "favorites" : "category.converter"
        let fixture = try Fixture(reduceMotion: true, initialFavorites: isFavorite ? [toolID] : [])
        defer { fixture.dispose() }

        func toolTracks() -> [SidebarNavigationTrackView] {
            guard let sidebar = Self.sidebarDocument(in: fixture.hostingView) else { return [] }
            return sidebar.subviews.compactMap { $0 as? SidebarNavigationTrackView }
                .filter { $0.trackID == "tool." + toolID.rawValue }
        }
        try await Self.waitForCondition(label: "sidebar tool is ready before selection") {
            fixture.flush()
            let tracks = toolTracks()
            return fixture.viewModel.selectedToolID == nil && tracks.count == 1
                && tracks.first?.interaction.isInteractionEnabled == true
        }

        let sidebar = try #require(Self.sidebarDocument(in: fixture.hostingView))
        let track = try #require(toolTracks().first)
        #expect(track.groupID == expectedGroup)
        let location = track.convert(NSPoint(x: track.bounds.midX, y: track.bounds.midY), to: nil)
        let event = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: location, modifierFlags: [], timestamp: 0,
            windowNumber: fixture.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        sidebar.mouseDown(with: event)
        try await Self.waitForCondition(label: "native sidebar click selects the tool in its section") {
            fixture.flush()
            return fixture.viewModel.selectedToolID == toolID && toolTracks().map(\.groupID) == [expectedGroup]
        }
        #expect((fixture.defaults.stringArray(forKey: "tools.favorites.v1") ?? []) == (isFavorite ? [toolID.rawValue] : []))
    }

    @Test @MainActor
    func hidingSidebarReleasesItsEditorAndFindReturnsFromPalette() async throws {
        let fixture = try Fixture(reduceMotion: true)
        defer { fixture.dispose() }
        fixture.viewModel.focusSearch()
        try await Self.waitForCondition(label: "sidebar search is editing") {
            fixture.flush()
            guard let field = Self.searchField(in: fixture.hostingView, identifier: "sidebar.search"),
                  let editor = field.currentEditor() else { return false }
            return fixture.window.firstResponder === editor
        }
        let field = try #require(Self.searchField(in: fixture.hostingView, identifier: "sidebar.search"))
        let editor = try #require(field.currentEditor())

        fixture.viewModel.toggleSidebar(reduceMotion: true)
        try await Self.waitForCondition(label: "hidden sidebar loses editing") {
            fixture.flush()
            return !field.isEnabled && fixture.window.firstResponder !== editor
        }

        fixture.viewModel.openCommandPalette()
        _ = try await Self.waitForReadyField(in: fixture)
        let router = AppShortcutRouter()
        router.install(viewModel: fixture.viewModel, window: fixture.window)
        defer { router.uninstall() }
        let otherWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        otherWindow.isReleasedWhenClosed = false
        defer { otherWindow.close() }
        func find(in window: NSWindow) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "f",
                charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3
            ))
        }
        #expect(try !router.handle(find(in: otherWindow)))
        #expect(fixture.viewModel.showsCommandPalette)
        try #require(router.handle(find(in: fixture.window)))
        try await Self.waitForCondition(
            label: "find focuses visible sidebar, closing palette",
            diagnostic: {
                "key=\(NSApp.keyWindow === fixture.window) title=\(fixture.window.title) "
                    + "sidebar=\(fixture.viewModel.sidebarVisibility) palette=\(fixture.viewModel.showsCommandPalette) "
                    + "firstResponder=\(String(describing: fixture.window.firstResponder))"
            }
        ) {
            fixture.flush()
            guard let editor = field.currentEditor() else { return false }
            return field.isEnabled && !fixture.viewModel.showsCommandPalette
                && fixture.window.firstResponder === editor
        }

        let document = try #require(Self.sidebarDocument(in: fixture.hostingView))
        #expect(fixture.window.makeFirstResponder(document))
        #expect(fixture.window.firstResponder === document)
        fixture.viewModel.toggleSidebar(reduceMotion: true)
        try await Self.waitForCondition(label: "hidden navigation document loses focus") {
            fixture.flush()
            return !document.acceptsFirstResponder && fixture.window.firstResponder !== document
        }
    }

    @Test @MainActor
    func openingPaletteInvalidatesAnAlreadyQueuedSidebarFocus() async throws {
        let fixture = try Fixture(reduceMotion: true)
        defer { fixture.dispose() }
        for useToggle in [false, true] {
            fixture.viewModel.focusSearch()
            fixture.flush()
            if useToggle {
                fixture.viewModel.toggleCommandPalette()
            } else {
                fixture.viewModel.openCommandPalette()
            }
            let field = try await Self.waitForReadyField(in: fixture)
            // Let the sidebar's scheduled focus retry and the representable update run.
            try await Task.sleep(for: .milliseconds(100))
            fixture.flush()
            let editor = try #require(
                field.currentEditor(),
                "firstResponder=\(String(describing: fixture.window.firstResponder)) useToggle=\(useToggle)"
            )
            #expect(fixture.viewModel.showsCommandPalette)
            #expect(fixture.window.firstResponder === editor)
            fixture.viewModel.closeCommandPalette()
            fixture.flush()
        }
    }

    @Test @MainActor
    func realRootWindowImmediateEditThenSubmitUsesCurrentQuerySnapshot() async throws {
        let fixture = try Fixture()
        defer { fixture.dispose() }

        withToolAnimation(ToolMotion.Preset.modal, reduceMotion: false) {
            fixture.viewModel.openCommandPalette()
        }
        let field = try await Self.waitForReadyField(in: fixture)
        let editor = try #require(field.currentEditor() as? NSTextView)
        let delegate = try #require(field.delegate)
        let expectedToolID = try #require(ToolRegistry.default.matchingTools(query: "jwt").first?.id)

        Self.replaceText("jwt", in: field, delegate: delegate)
        let handled = Self.sendCommand(
            #selector(NSResponder.insertNewline(_:)),
            field: field,
            editor: editor,
            delegate: delegate
        )

        #expect(handled)
        #expect(fixture.viewModel.selectedToolID == expectedToolID)
        #expect(!fixture.viewModel.showsCommandPalette)
    }

    @Test @MainActor
    func realPaletteFieldLeavesNavigationCommandsToActiveIMEComposition() async throws {
        let fixture = try Fixture()
        defer { fixture.dispose() }

        withToolAnimation(ToolMotion.Preset.modal, reduceMotion: false) {
            fixture.viewModel.openCommandPalette()
        }
        let field = try await Self.waitForReadyField(in: fixture)
        let editor = try #require(field.currentEditor() as? NSTextView)
        let delegate = try #require(field.delegate)
        Self.replaceText("jwt", in: field, delegate: delegate)
        let selectionBeforeComposition = fixture.viewModel.selectedToolID
        editor.setMarkedText(
            "拼",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        #expect(editor.hasMarkedText())

        for command in [
            #selector(NSResponder.moveUp(_:)),
            #selector(NSResponder.moveDown(_:)),
            #selector(NSResponder.insertNewline(_:)),
            #selector(NSResponder.cancelOperation(_:))
        ] {
            #expect(!Self.sendCommand(command, field: field, editor: editor, delegate: delegate))
        }
        #expect(fixture.viewModel.showsCommandPalette)
        #expect(fixture.viewModel.selectedToolID == selectionBeforeComposition)

        editor.unmarkText()
        #expect(!editor.hasMarkedText())
        Self.replaceText("jwt", in: field, delegate: delegate)
        #expect(Self.sendCommand(
            #selector(NSResponder.insertNewline(_:)),
            field: field,
            editor: editor,
            delegate: delegate
        ))
        #expect(
            fixture.viewModel.selectedToolID
                == ToolRegistry.default.matchingTools(query: "jwt").first?.id
        )
        #expect(!fixture.viewModel.showsCommandPalette)
    }

    @Test @MainActor
    func presentationAndLocalQueryDoNotInvalidateRootOrSidebarProjection() async throws {
        guard ProcessInfo.processInfo.environment["TOOLS_COMMAND_PALETTE_BENCHMARK"] == "1" else {
            return
        }
        let fixture = try Fixture()
        defer { fixture.dispose() }

        withToolAnimation(ToolMotion.Preset.modal, reduceMotion: false) {
            fixture.viewModel.openCommandPalette()
        }
        let field = try await Self.waitForReadyField(in: fixture)
        let delegate = try #require(field.delegate)
        let session = fixture.viewModel.commandPalettePresentationSession
        let before = try #require(CommandPaletteTrace.snapshot(session: session))
        #expect(before.counters[.rootBody, default: 0] == 0)
        #expect(before.counters[.sidebarProjection, default: 0] == 0)
        #expect(before.counters[.commandProjection, default: 0] == 1)
        #expect(before.counters[.rowSnapshot, default: 0] == 1)

        fixture.viewModel.openCommandPalette()
        try await Self.waitForCondition(label: "palette refocus update") {
            fixture.flush()
            guard let afterRefocus = CommandPaletteTrace.snapshot(session: session) else {
                return false
            }
            return afterRefocus.counters[.paletteBody, default: 0]
                > before.counters[.paletteBody, default: 0]
        }
        let afterRefocus = try #require(CommandPaletteTrace.snapshot(session: session))
        #expect(afterRefocus.counters[.rootBody, default: 0] == 0)
        #expect(afterRefocus.counters[.sidebarProjection, default: 0] == 0)
        #expect(afterRefocus.counters[.commandProjection, default: 0] == 1)
        #expect(afterRefocus.counters[.rowSnapshot, default: 0] == 1)

        Self.replaceText("jwt", in: field, delegate: delegate)
        try await Self.waitForCondition(label: "local query snapshot rebuild") {
            fixture.flush()
            guard let after = CommandPaletteTrace.snapshot(session: session) else { return false }
            return after.counters[.commandProjection, default: 0]
                > before.counters[.commandProjection, default: 0]
                && after.counters[.paletteBody, default: 0]
                    > before.counters[.paletteBody, default: 0]
                && after.counters[.revealDismantle, default: 0]
                    > before.counters[.revealDismantle, default: 0]
        }
        let after = try #require(CommandPaletteTrace.snapshot(session: session))

        #expect(after.counters[.rootBody, default: 0] == before.counters[.rootBody, default: 0])
        #expect(after.counters[.sidebarProjection, default: 0] == before.counters[.sidebarProjection, default: 0])
        #expect(after.counters[.rowSnapshot, default: 0] == before.counters[.rowSnapshot, default: 0] + 1)

        withToolAnimation(ToolMotion.Preset.modal, reduceMotion: false) {
            fixture.viewModel.closeCommandPalette()
        }
        try await Self.waitForCondition(label: "isolated palette close") {
            fixture.flush()
            let ownsEditor = field.currentEditor().map {
                fixture.window.firstResponder === $0
            } ?? false
            return !field.isEnabled && !ownsEditor
        }
        let afterClose = try #require(CommandPaletteTrace.snapshot(session: session))
        #expect(afterClose.counters[.rootBody, default: 0] == 0)
        #expect(afterClose.counters[.sidebarProjection, default: 0] == 0)
        let commandProjectionCount = afterClose.counters[.commandProjection, default: 0]
        let rowSnapshotCount = afterClose.counters[.rowSnapshot, default: 0]
        fixture.window.setContentSize(NSSize(width: 1_160, height: 760))
        fixture.flush()
        let afterHiddenResize = try #require(CommandPaletteTrace.snapshot(session: session))
        #expect(afterHiddenResize.counters[.commandProjection, default: 0] == commandProjectionCount)
        #expect(afterHiddenResize.counters[.rowSnapshot, default: 0] == rowSnapshotCount)
        CommandPaletteTrace.finish(session: session)
    }

    @Test @MainActor
    func realRootWindowPresentationBenchmark() async throws {
        guard ProcessInfo.processInfo.environment["TOOLS_COMMAND_PALETTE_BENCHMARK"] == "1" else {
            return
        }
        let fixture = try Fixture()
        defer { fixture.dispose() }

        let initial = try await Self.runPresentation(ordinal: 0, kind: "warmup", fixture: fixture)
        let repeatCount = Int(
            ProcessInfo.processInfo.environment["TOOLS_COMMAND_PALETTE_BENCHMARK_REPEATS"] ?? ""
        ) ?? 30
        var readySamples: [Double] = []
        var layoutSamples: [Double] = []
        var focusSamples: [Double] = []
        for ordinal in 1...max(1, repeatCount) {
            let sample = try await Self.runPresentation(
                ordinal: ordinal,
                kind: "warm",
                fixture: fixture
            )
            #expect(sample.rowIdentities == initial.rowIdentities)
            #expect(sample.fieldIdentity == initial.fieldIdentity)
            readySamples.append(sample.readyMilliseconds)
            layoutSamples.append(sample.layoutMilliseconds)
            focusSamples.append(sample.focusMilliseconds)
        }

        Self.emitSummary(metric: "field_layout_and_focus_ready", samples: readySamples)
        Self.emitSummary(metric: "field_layout", samples: layoutSamples)
        Self.emitSummary(metric: "focus", samples: focusSamples)
    }

    @MainActor
    private static func runPresentation(
        ordinal: Int,
        kind: String,
        fixture: Fixture
    ) async throws -> PresentationSample {
        fixture.activateWindow()
        let startedAt = ContinuousClock.now
        withToolAnimation(ToolMotion.Preset.modal, reduceMotion: false) {
            fixture.viewModel.openCommandPalette()
        }
        let session = fixture.viewModel.commandPalettePresentationSession
        var layoutMilliseconds: Double?
        var focusMilliseconds: Double?
        try await waitForCondition(
            label: "palette session \(session) layout and focus",
            diagnostic: { fieldDiagnostic(in: fixture.hostingView, window: fixture.window) }
        ) {
            fixture.flush()
            guard let field = searchField(in: fixture.hostingView) else { return false }
            if layoutMilliseconds == nil,
               fixture.hostingView.frame.width > 0,
               fixture.hostingView.frame.height > 0,
               field.window === fixture.window,
               field.frame.width > 0,
               field.frame.height > 0 {
                layoutMilliseconds = milliseconds(from: startedAt, to: .now)
            }
            if focusMilliseconds == nil,
               let editor = field.currentEditor(),
               fixture.window.firstResponder === editor {
                focusMilliseconds = milliseconds(from: startedAt, to: .now)
            }
            return layoutMilliseconds != nil && focusMilliseconds != nil
        }

        // Field readiness may precede the end of the modal interpolation.
        // Observe its terminal modifier sample separately without treating it
        // as a displayed frame or adding it to layout/focus latency.
        try await waitForCondition(label: "palette session \(session) interpolation terminal") {
            fixture.flush()
            let terminalSampleCount = CommandPaletteTrace.snapshot(session: session)?
                .counters[.visibilityTerminalSample, default: 0] ?? 0
            return terminalSampleCount > 0
        }
        let snapshot = try #require(CommandPaletteTrace.snapshot(session: session))
        #expect(snapshot.counters[.rootBody, default: 0] == 0)
        #expect(snapshot.counters[.sidebarProjection, default: 0] == 0)
        #expect(snapshot.counters[.commandProjection, default: 0] == 1)
        #expect(snapshot.counters[.rowSnapshot, default: 0] == (ordinal == 0 ? 1 : 0))
        #expect(snapshot.counters[.visibleAnimatedTransaction, default: 0] > 0)
        #expect(snapshot.counters[.visibleDisabledTransaction, default: 0] == 0)
        #expect(snapshot.counters[.visibilityTerminalSample, default: 0] > 0)
        if ordinal == 0 {
            // 首挂载行数 = 全部注册工具 + 内置面板动作；下限取运行时注册表
            // 工具数，注册表增删不必手改此锚（与 reopeningRetains… 一致）。
            #expect(
                snapshot.counters[.revealMake, default: 0]
                    >= ToolRegistry.default.matchingTools(query: "").count
            )
        } else {
            #expect(snapshot.counters[.revealMake, default: 0] == 0)
        }
        #expect(snapshot.counters[.hoverMake, default: 0] == 0)
        let field = try #require(searchField(in: fixture.hostingView))
        let rowViews = commandPaletteRevealViews(in: fixture.hostingView)
        var rowIdentities: [String: ObjectIdentifier] = [:]
        for row in rowViews {
            let inputs = try #require(row.lastConfiguredInputs)
            #expect(row.window === fixture.window)
            #expect(row.frame.width > 0 && row.frame.height > 0)
            #expect(inputs.session == session && inputs.interactionEnabled)
            #expect(rowIdentities[inputs.itemID] == nil)
            rowIdentities[inputs.itemID] = ObjectIdentifier(row)
        }
        let expectedToolRows = Set(ToolRegistry.default.matchingTools(query: "").map { "tool.\($0.id.rawValue)" })
        #expect(expectedToolRows.isSubset(of: Set(rowIdentities.keys)))
        let layout = try #require(layoutMilliseconds)
        let focus = try #require(focusMilliseconds)
        let ready = max(layout, focus)
        FileHandle.standardError.write(Data(String(
            format: "COMMAND_PALETTE_WINDOW_BENCHMARK_RESULT kind=%@ ordinal=%d session=%d workload=base64-file-converter trigger=root_view_model_modal_transaction key_dispatch=false row_bridge_makes=%d field_layout_ms=%.3f focus_ms=%.3f field_layout_and_focus_ready_ms=%.3f\n",
            kind, ordinal, session,
            snapshot.counters[.revealMake, default: 0],
            layout, focus, ready
        ).utf8))

        withToolAnimation(ToolMotion.Preset.modal, reduceMotion: false) {
            fixture.viewModel.closeCommandPalette()
        }
        try await waitForCondition(label: "palette session \(session) suspension") {
            fixture.flush()
            guard let field = searchField(in: fixture.hostingView),
                  let afterClose = CommandPaletteTrace.snapshot(session: session)
            else {
                return false
            }
            let ownsEditor = field.currentEditor().map {
                fixture.window.firstResponder === $0
            } ?? false
            return !field.isEnabled
                && !ownsEditor
                && afterClose.counters[.revealDismantle, default: 0] == 0
                && afterClose.counters[.hiddenTransaction, default: 0] > 0
        }
        CommandPaletteTrace.finish(session: session)
        return PresentationSample(
            layoutMilliseconds: layout,
            focusMilliseconds: focus,
            readyMilliseconds: ready,
            rowIdentities: rowIdentities,
            fieldIdentity: ObjectIdentifier(field)
        )
    }

    @MainActor
    private static func waitForCondition(
        label: String,
        // 负载高的机器上首帧原生行构建可能超过 2 秒；条件满足即早退，
        // 加大上限只为吸收环境抖动，不改变健康路径的耗时。
        timeout: TimeInterval = 10,
        diagnostic: () -> String = { "" },
        condition: () -> Bool
    ) async throws {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while !condition() {
            guard Date() < deadline else {
                Issue.record("Timed out waiting for \(label). \(diagnostic())")
                throw PresentationBenchmarkError.timeout(label)
            }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    @MainActor
    private static func waitForReadyField(
        in fixture: Fixture
    ) async throws -> NSTextField {
        var readyField: NSTextField?
        try await waitForCondition(
            label: "current palette field layout and focus",
            diagnostic: { fieldDiagnostic(in: fixture.hostingView, window: fixture.window) }
        ) {
            fixture.flush()
            readyField = commandPaletteFields(in: fixture.hostingView).first { field in
                guard field.window === fixture.window,
                      field.frame.width > 0,
                      field.frame.height > 0,
                      let editor = field.currentEditor()
                else {
                    return false
                }
                return fixture.window.firstResponder === editor
            }
            return readyField != nil
        }
        return try #require(readyField)
    }

    @MainActor
    private static func replaceText(
        _ text: String,
        in field: NSTextField,
        delegate: any NSTextFieldDelegate
    ) {
        field.stringValue = text
        delegate.controlTextDidChange?(Notification(
            name: NSControl.textDidChangeNotification,
            object: field
        ))
    }

    @MainActor
    private static func sendCommand(
        _ command: Selector,
        field: NSTextField,
        editor: NSTextView,
        delegate: any NSTextFieldDelegate
    ) -> Bool {
        delegate.control?(field, textView: editor, doCommandBy: command) ?? false
    }

    @MainActor
    private static func searchField(in root: NSView, identifier: String = "command-palette.search") -> NSTextField? {
        if let field = root as? NSTextField,
           field.accessibilityIdentifier() == identifier {
            return field
        }
        for subview in root.subviews {
            if let field = searchField(in: subview, identifier: identifier) { return field }
        }
        return nil
    }

    @MainActor
    private static func sidebarDocument(in root: NSView) -> SidebarNavigationDocumentView? {
        (root as? SidebarNavigationDocumentView) ?? root.subviews.lazy.compactMap { sidebarDocument(in: $0) }.first
    }

    @MainActor
    private static func commandPaletteFields(in root: NSView) -> [NSTextField] {
        var fields: [NSTextField] = []
        if let field = root as? NSTextField,
           field.accessibilityIdentifier() == "command-palette.search" {
            fields.append(field)
        }
        for subview in root.subviews {
            fields.append(contentsOf: commandPaletteFields(in: subview))
        }
        return fields
    }

    @MainActor
    private static func commandPaletteRevealViews(in root: NSView) -> [CommandPaletteRevealView] {
        var rows: [CommandPaletteRevealView] = []
        if let row = root as? CommandPaletteRevealView {
            rows.append(row)
        }
        for subview in root.subviews {
            rows.append(contentsOf: commandPaletteRevealViews(in: subview))
        }
        return rows
    }

    @MainActor
    private static func fieldDiagnostic(in root: NSView, window: NSWindow) -> String {
        guard let field = searchField(in: root) else {
            return "field=nil key=\(window.isKeyWindow) first=\(String(describing: window.firstResponder))"
        }
        return "fieldWindow=\(field.window === window) fieldFrame=\(field.frame) key=\(window.isKeyWindow) currentEditor=\(String(describing: field.currentEditor())) first=\(String(describing: window.firstResponder))"
    }

    private static func emitSummary(metric: String, samples: [Double]) {
        let sorted = samples.sorted()
        guard let maximum = sorted.last else { return }
        FileHandle.standardError.write(Data(String(
            format: "COMMAND_PALETTE_WINDOW_BENCHMARK_SUMMARY workload=base64-file-converter repeats=%d trigger=root_view_model_modal_transaction key_dispatch=false metric=%@ p50_ms=%.3f p95_ms=%.3f max_ms=%.3f\n",
            sorted.count, metric, percentile(0.5, sorted: sorted),
            percentile(0.95, sorted: sorted), maximum
        ).utf8))
    }

    private static func percentile(_ value: Double, sorted: [Double]) -> Double {
        let index = max(0, min(sorted.count - 1, Int(ceil(value * Double(sorted.count))) - 1))
        return sorted[index]
    }

    private static func milliseconds(
        from start: ContinuousClock.Instant,
        to end: ContinuousClock.Instant
    ) -> Double {
        let value = (end - start).components
        return Double(value.seconds) * 1_000
            + Double(value.attoseconds) / 1_000_000_000_000_000
    }
}

@MainActor
final class CommandPaletteWindowFixture {
    let suiteName: String
    let defaults: UserDefaults
    let viewModel: RootViewModel
    let pasteboard: NSPasteboard
    let hostingView: NSHostingView<AnyView>
    let window: NSWindow

    init(reduceMotion: Bool = false, initialFavorites: [ToolID] = [], inspectAccessibility: Bool = false) throws {
        suiteName = "CommandPalettePresentationTests.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suiteName))
        if !initialFavorites.isEmpty {
            defaults.set(initialFavorites.map(\.rawValue), forKey: "tools.favorites.v1")
        }
        viewModel = RootViewModel()
        viewModel.selectedToolID = ToolID(rawValue: "base64-file-converter")
        pasteboard = NSPasteboard.withUniqueName()
        let content = RootView(viewModel: viewModel, defaults: defaults)
            .environment(\._accessibilityReduceMotion, reduceMotion)
            .environment(\.toolPasteboard, pasteboard)
        // 无辅助功能客户端时，SwiftUI 宿主默认不发布其内部的 AppKit 子树。
        let root = inspectAccessibility ? AnyView(content.environment(\.accessibilityEnabled, true)) : AnyView(content)
        hostingView = NSHostingView(rootView: root)
        hostingView.frame = NSRect(x: 0, y: 0, width: 1_200, height: 800)
        window = NSWindow(
            contentRect: hostingView.frame,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeKey()
        flush()
    }

    func flush() {
        hostingView.layoutSubtreeIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
    }

    func activateWindow() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeKey()
    }

    func dispose() {
        window.resignKey()
        window.orderOut(nil)
        window.contentView = nil
        pasteboard.releaseGlobally()
        defaults.removePersistentDomain(forName: suiteName)
    }
}

private typealias Fixture = CommandPaletteWindowFixture

private struct PresentationSample {
    let layoutMilliseconds: Double
    let focusMilliseconds: Double
    let readyMilliseconds: Double
    let rowIdentities: [String: ObjectIdentifier]
    let fieldIdentity: ObjectIdentifier
}

private enum PresentationBenchmarkError: Error {
    case timeout(String)
}
