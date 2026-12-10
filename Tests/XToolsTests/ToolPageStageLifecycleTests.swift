import AppKit
import SwiftUI
import Testing
@testable import XTools
import XToolsCore

@Suite(.serialized)
@MainActor
struct ToolPageStageLifecycleTests {
    private func waitForActive(_ key: String, recorder: StageTestRecorder) async throws {
        do {
            try await waitUntil(timeout: .seconds(3)) { recorder.activeKey == key }
        } catch {
            Issue.record("Stage expected active \(key); actual \(recorder.activeKey ?? "nil"); created \(recorder.creationCount); events \(recorder.events)")
            throw error
        }
    }

    @Test func parkedPageRetainsStateUntilLruEviction() async throws {
        let selection = StageTestSelection()
        let recorder = StageTestRecorder()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        selection.mount(in: window, recorder: recorder)
        window.orderFront(nil)
        defer { window.close() }

        try await waitForActive("a", recorder: recorder)
        try await Task.sleep(for: .milliseconds(450))
        let original = try #require(recorder.latestIdentity["a"])

        recorder.activeKey = nil
        selection.key = "b"
        try await waitForActive("b", recorder: recorder)
        try await Task.sleep(for: .milliseconds(450))
        recorder.activeKey = nil
        selection.key = "a"
        try await waitForActive("a", recorder: recorder)
        try await Task.sleep(for: .milliseconds(450))

        #expect(recorder.latestIdentity["a"] == original,
                "A → B → A must reuse the parked page's controller")
        #expect(recorder.creationCount["a"] == 1)
        #expect(recorder.creationCount["b"] == 1)

        // Exceed the three parked-page slots, then prove this oracle can
        // distinguish a genuine eviction from an ordinary retained revisit.
        for key in ["b", "c", "d", "e"] {
            recorder.activeKey = nil
            selection.key = key
            try await waitForActive(key, recorder: recorder)
            try await Task.sleep(for: .milliseconds(450))
        }
        recorder.activeKey = nil
        selection.key = "a"
        try await waitForActive("a", recorder: recorder)
        try await Task.sleep(for: .milliseconds(450))
        #expect(recorder.latestIdentity["a"] != original)
    }

    @Test func rapidReversalKeepsBothPageIdentitiesAndLatestSelection() async throws {
        let selection = StageTestSelection()
        let recorder = StageTestRecorder()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        selection.mount(in: window, recorder: recorder)
        window.orderFront(nil)
        defer { window.close() }
        try await waitForActive("a", recorder: recorder)
        let original = try #require(recorder.latestIdentity["a"])
        for key in ["b", "a", "b", "a", "b", "a"] {
            recorder.activeKey = nil
            selection.key = key
            try await waitForActive(key, recorder: recorder)
        }
        // This delay only lets stale navigation work surface; it is not a frame oracle.
        try await Task.sleep(for: .milliseconds(450))
        #expect(recorder.activeKey == "a")
        #expect(recorder.latestIdentity["a"] == original)
        #expect(recorder.creationCount["a"] == 1)
        #expect(recorder.creationCount["b"] == 1)
    }

    @Test func windowAccessibilityOnlyExposesTheCurrentStageDuringRapidSwitches() async throws {
        let stage = ToolPageStageController(repository: nil)
        let frame = NSRect(x: 0, y: 0, width: 740, height: 588)
        stage.view.frame = frame
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = stage
        window.makeKeyAndOrderFront(nil)
        defer { stage.dismantle(); window.close() }
        let first = KeycodePageController(workspace: KeycodeToolWorkspaceModel())
        let second = MathPageController(workspace: MathToolWorkspaceModel())
        func show(_ id: ToolID, _ page: ToolPageController) {
            stage.show(.tool(id), reduceMotion: false, make: { _ in page }) { controller, generation in
                (controller as? ToolPageController)?.setEntryGeneration(generation)
            }
            window.layoutIfNeeded()
        }
        func labels(_ node: NSObject) -> [String] {
            let object = node as AnyObject
            let children = object.accessibilityChildren?() ?? []
            let descendants = children.compactMap { $0 as? NSObject }.flatMap { labels($0) }
            return [object.accessibilityLabel?() ?? ""] + descendants
        }

        show(KeycodeToolWorkspaceModel.toolID, first)
        #expect(labels(window).contains("键盘事件捕获"))
        show(MathToolWorkspaceModel.toolID, second)
        #expect(!labels(window).contains("键盘事件捕获"))
        #expect(labels(window).contains("插入 sqrt("))
        show(KeycodeToolWorkspaceModel.toolID, first)
        #expect(!labels(window).contains("插入 sqrt("))
        try await Task.sleep(for: .milliseconds(400))
        #expect(labels(window).contains("键盘事件捕获"))
        #expect(!labels(window).contains("插入 sqrt("))
        #expect(first.view.window === window && second.view.window === window)
    }

    @Test func parkedKeyCaptureReleasesFocusAndRejectsLateRequests() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let container = NSView(frame: window.contentLayoutRect)
        let capture = KeyCaptureNSView(frame: NSRect(x: 0, y: 0, width: 160, height: 152))
        let other = StageTestResponder(frame: NSRect(x: 170, y: 0, width: 100, height: 30))
        var events = 0
        capture.onEvent = { _ in events += 1 }
        container.addSubview(capture)
        container.addSubview(other)
        window.contentView = container
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        capture.setActive(true)
        try #require(window.makeFirstResponder(capture))
        #expect(capture.isListening)
        capture.requestInitialFocus(token: 1)
        capture.setActive(false)
        #expect(!capture.isListening)
        #expect(window.firstResponder !== capture)
        #expect(!capture.acceptsFirstResponder)
        #expect(!capture.accessibilityPerformPress())
        try #require(window.makeFirstResponder(other))
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "a",
            charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0
        ))
        capture.keyDown(with: event)
        capture.flagsChanged(with: event)
        capture.requestInitialFocus(token: 2)
        // Pass both bounded retry deadlines from the departed request.
        try await Task.sleep(for: .milliseconds(350))
        #expect(window.firstResponder === other)
        #expect(events == 0)
        capture.setActive(true)
        #expect(capture.accessibilityPerformPress())
        #expect(capture.isListening)
        capture.keyDown(with: event)
        #expect(events == 1)
    }

    @Test func diffShortcutsUseRealArrowCharactersAndOnlyTheActiveHost() throws {
        let host = IndexEditableDiffScrollHostView()
        var directions: [Bool] = []
        host.onNavigateDifference = { directions.append($0) }
        func key(_ characters: String, modifiers: NSEvent.ModifierFlags = [.option, .command]) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: 0, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0
            ))
        }
        #expect(host.performKeyEquivalent(with: try key("\u{F701}")))
        #expect(host.performKeyEquivalent(with: try key("\u{F700}")))
        #expect(directions == [true, false])
        #expect(!host.performKeyEquivalent(with: try key("63233")))
        #expect(!host.performKeyEquivalent(with: try key("\u{F701}", modifiers: .command)))
        host.isPageActive = false
        #expect(!host.performKeyEquivalent(with: try key("\u{F701}")))
        #expect(!host.performKeyEquivalent(with: try key("\u{F700}")))
        #expect(directions == [true, false])
    }

    @Test(arguments: [false, true])
    func retainedToolShortcutsFollowTheActivePage(images: Bool) async throws {
        let selection = StageTestSelection()
        let recorder = StageTestRecorder()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        selection.mount(in: window, recorder: recorder, images: images)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        let keyCharacter = images ? "s" : "\r"
        let shortcut = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: keyCharacter,
            charactersIgnoringModifiers: keyCharacter, isARepeat: false, keyCode: images ? 1 : 36
        ))
        for key in ["a", "b", "a", "b"] {
            selection.key = key
            try await waitForActive(key, recorder: recorder)
            window.contentView?.layoutSubtreeIfNeeded()
            let previous = recorder.actionCount
            #expect(window.performKeyEquivalent(with: shortcut))
            #expect(recorder.actionCount[key, default: 0] == previous[key, default: 0] + 1)
            let hidden = key == "a" ? "b" : "a"
            #expect(recorder.actionCount[hidden, default: 0] == previous[hidden, default: 0])
        }
        selection.key = "no-shortcut"
        try await waitForActive("no-shortcut", recorder: recorder)
        window.contentView?.layoutSubtreeIfNeeded()
        let previous = recorder.actionCount
        _ = window.performKeyEquivalent(with: shortcut)
        #expect(recorder.actionCount == previous)
    }
}

@MainActor
private final class StageTestResponder: NSView {
    override var acceptsFirstResponder: Bool { true }
}

@MainActor
private final class StageTestSelection {
    private let stage = ToolPageStageController(repository: nil)
    private var onSelection: ((String) -> Void)?
    var key = "a" { didSet { onSelection?(key) } }

    func mount(in window: NSWindow, recorder: StageTestRecorder, images: Bool? = nil) {
        stage.view.frame = window.contentView?.bounds ?? .zero
        window.contentViewController = stage
        onSelection = { [stage] key in
            stage.show(.tool(ToolID(rawValue: key)), reduceMotion: false, make: { _ in
                StageTestPage(key: key, recorder: recorder, images: images)
            }) { page, generation in
                (page as? StageTestPage)?.setEntryGeneration(generation)
            }
        }
        onSelection?(key)
    }
}

@MainActor
private final class StageTestRecorder {
    var activeKey: String?
    var latestIdentity: [String: UUID] = [:]
    var creationCount: [String: Int] = [:]
    var actionCount: [String: Int] = [:]
    var events: [String] = []
}

private final class StageTestPage: ToolPageController {
    private let key: String
    private let recorder: StageTestRecorder
    private let identity = UUID()
    private let images: Bool?

    init(key: String, recorder: StageTestRecorder, images: Bool?) {
        self.key = key
        self.recorder = recorder
        self.images = images
        super.init(nibName: nil, bundle: nil)
        recorder.creationCount[key, default: 0] += 1
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        guard let images, key != "no-shortcut" else {
            view = NSTextField(labelWithString: key)
            return
        }
        let action = { [key, recorder] in recorder.actionCount[key, default: 0] += 1 }
        if images {
            view = NSHostingView(rootView: AnyView(EmptyView()))
        } else {
            let workbench = IndexFormatWorkbench(owner: self, onEdit: { _ in }, onFormat: action, onClear: {})
            workbench.display(input: "input", output: "")
            view = workbench
        }
    }

    override func setEntryGeneration(_ generation: Int) {
        super.setEntryGeneration(generation)
        if let host = view as? NSHostingView<AnyView> {
            let panel = ImageWorkflowSettingsPanel(
                primaryTitle: key, primaryHelp: "Save", isPrimaryDisabled: false,
                onPrimary: { [recorder, key] in recorder.actionCount[key, default: 0] += 1 },
                settings: { EmptyView() }
            )
            host.rootView = AnyView(panel.environment(\.toolPageEntryGeneration, generation))
        }
        (view as? IndexFormatWorkbench)?.setLive(generation > 0)
        recorder.events.append("\(key): generation \(generation)")
        guard generation > 0 else { return }
        recorder.latestIdentity[key] = identity
        recorder.activeKey = key
    }
}

extension ToolPageStage {
    init<Page: View>(target: ToolPageKey, workspaceRepository: ToolWorkspaceRepository? = nil,
                     memoryPressureEvents: AsyncStream<Void>? = nil,
                     @ViewBuilder page: @escaping (ToolPageKey) -> Page) {
        self.init(target: target, workspaceRepository: workspaceRepository, memoryPressureEvents: memoryPressureEvents,
                  makePage: { HostedToolPage.controller(AnyView(page($0))) })
    }
}
