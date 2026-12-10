import AppKit
import SwiftUI
import ScreenCaptureKit
import Combine
import Testing
@testable import XTools
@testable import XToolsCore

@Suite(.serialized)
@MainActor
struct WorkbenchAccessibilityTests {
    @Test func sidebarWindowExposesChineseButtonLabelsAndRejectsParkedPresses() async throws {
        let id = RomanNumeralToolWorkspaceModel.toolID
        let projection = ToolNavigationProjection(registry: .default, favoriteIDs: [id], selectedToolID: nil, query: "")
        var selected: [ToolID] = []
        var dashboardOpens = 0
        var settingsOpens = 0
        let sidebar = SidebarView(
            projection: projection, selectedToolID: nil, favoriteOrder: [id], searchText: .constant(""),
            searchFocusToken: 0, onSelectTool: { selected.append($0) }, onOpenDashboard: { dashboardOpens += 1 },
            onToggleFavorite: { _ in }, onMoveFavorite: { _, _ in }, isSectionExpanded: { $0 == .favorites },
            onToggleSection: { _ in }, onPreferences: { settingsOpens += 1 }, themePreference: .system,
            onSelectTheme: { _ in }
        )
        func content(enabled: Bool) -> some View {
            sidebar.disabled(!enabled)
                .environment(\.accessibilityEnabled, true)
                .environment(\._accessibilityReduceMotion, true)
        }
        let host = NSHostingView(rootView: content(enabled: true))
        host.frame = NSRect(x: 0, y: 0, width: SidebarView.idealWidth, height: 640)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await activateAccessibilityClient()
        try await waitUntil(host, stage: "侧栏按钮可由窗口辅助功能树访问", diagnostics: {
            "AX=\(accessibleText(in: window))"
        }) {
            ["工作台", "设置", "折叠收藏", "罗马数字"].allSatisfy { findAction($0, in: window)?.isEnabled == true }
        }
        let tool = try #require(findAction("罗马数字", in: window))
        let dashboard = try #require(findAction("工作台", in: window))
        let settings = try #require(findAction("设置", in: window))
        #expect(tool.identifier == "sidebar.tool." + id.rawValue)
        #expect(dashboard.identifier == "sidebar.dashboard")
        #expect(tool.press())
        #expect(dashboard.press())
        #expect(settings.press())
        #expect(selected == [id] && dashboardOpens == 1 && settingsOpens == 1)
        host.rootView = content(enabled: false)
        try await waitUntil(host, stage: "收起侧栏拒绝旧的辅助功能操作", diagnostics: {
            "AX=\(accessibleText(in: window))"
        }) { !tool.isEnabled && !dashboard.isEnabled && !settings.isEnabled }
        #expect(!tool.press() && !dashboard.press() && !settings.press())
        #expect(selected == [id] && dashboardOpens == 1 && settingsOpens == 1)
    }

    @Test func ephemeralFeedbackWindowKeepsIndependentDeadlinesAndCancelsOnUnmount() async throws {
        let expectedHold: Duration = .milliseconds(1_200)
        let earlyTolerance: Duration = .milliseconds(25)
        try #require(IndexEphemeralActionFeedbackState.holdDuration == .milliseconds(1_200))
        let model = EphemeralFeedbackLifecycleModel()
        let hosting = EphemeralFeedbackLifecycleView(model: model)
        hosting.frame = NSRect(x: 0, y: 0, width: 700, height: 180)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await activateAccessibilityClient()

        func wait(_ stage: String, until condition: () -> Bool) async throws {
            try await waitUntil(hosting, stage: stage, diagnostics: {
                "first=\(model.firstFeedback) triggers=\(model.firstTriggers) finishes=\(model.firstFinishes) "
                    + "second=\(model.secondFeedback) triggers=\(model.secondTriggers) finishes=\(model.secondFinishes) "
                    + "appearances=\(model.firstAppearances) AX=\(accessibleText(in: window))"
            }, condition)
        }
        func sleepUntil(_ deadline: ContinuousClock.Instant) async throws {
            let remaining = ContinuousClock.now.duration(to: deadline)
            if remaining > .zero { try await Task.sleep(for: remaining) }
        }

        try await wait("both feedback hosts are mounted and idle") {
            model.firstAppearances.count == 1
                && accessibleText(in: window).contains("lifecycle-first-idle")
                && accessibleText(in: window).contains("lifecycle-second-idle")
        }
        model.firstFeedback.trigger()
        let originalFirst = try #require(model.firstTriggers.first)
        try #require(originalFirst.generation == 1)
        try await wait("first active AX publication before retrigger") {
            accessibleText(in: window).contains("lifecycle-first-active-1")
        }
        try #require(ContinuousClock.now < originalFirst.time + .milliseconds(600),
                     Comment(rawValue: "AX publication missed the early timing window; the retrigger case was not exercised."))

        try await sleepUntil(originalFirst.time + .milliseconds(150))
        model.secondFeedback.trigger()
        let secondTrigger = try #require(model.secondTriggers.first)
        try #require(secondTrigger.time > originalFirst.time)
        try await wait("both independent bindings publish active AX text") {
            accessibleText(in: window).contains("lifecycle-first-active-1")
                && accessibleText(in: window).contains("lifecycle-second-active-1")
        }

        let retriggerNotBefore = max(originalFirst.time + .milliseconds(800),
                                     secondTrigger.time + .milliseconds(300))
        try await sleepUntil(retriggerNotBefore)
        try #require(ContinuousClock.now < originalFirst.time + expectedHold,
                     Comment(rawValue: "The original hold elapsed before retrigger; no stale-task rejection claim can be made."))
        try #require(model.firstFeedback.isPresented && model.firstFinishes.isEmpty)
        try #require(model.secondFeedback.isPresented && model.secondFinishes.isEmpty)
        model.firstFeedback.trigger()
        try #require(model.firstTriggers.count == 2)
        let retrigger = try #require(model.firstTriggers.last)
        try #require(retrigger.generation == 2)
        try #require(retrigger.time < originalFirst.time + expectedHold)
        try await wait("retriggered generation is rendered") {
            accessibleText(in: window).contains("lifecycle-first-active-2")
        }

        try await sleepUntil(originalFirst.time + expectedHold + .milliseconds(80))
        try #require(ContinuousClock.now < retrigger.time + expectedHold - earlyTolerance,
                     Comment(rawValue: "Main-actor scheduling missed the between-deadlines observation window."))
        #expect(model.firstFeedback.isPresented)
        #expect(model.firstFinishes.isEmpty)
        #expect(accessibleText(in: window).contains("lifecycle-first-active-2"))

        try await wait("second binding expires independently") {
            model.secondFinishes.count == 1 && !model.secondFeedback.isPresented
        }
        let secondFinish = try #require(model.secondFinishes.first)
        #expect(secondFinish.generation == secondTrigger.generation)
        #expect(secondTrigger.time.duration(to: secondFinish.time) >= expectedHold)
        #expect(secondFinish.firstWasPresented)
        #expect(secondFinish.time < retrigger.time + expectedHold - earlyTolerance)
        try await wait("only the latest first generation finishes") {
            model.firstFinishes.count == 1
                && !model.firstFeedback.isPresented
                && accessibleText(in: window).contains("lifecycle-first-idle")
                && accessibleText(in: window).contains("lifecycle-second-idle")
        }
        let firstFinish = try #require(model.firstFinishes.first)
        #expect(firstFinish.generation == retrigger.generation)
        #expect(retrigger.time.duration(to: firstFinish.time) >= expectedHold)
        #expect(model.firstTriggers.map { $0.generation } == [1, 2])
        #expect(model.firstFinishes.count == 1)
        #expect(model.secondTriggers.count == 1)
        #expect(model.secondFinishes.count == 1)

        model.firstFeedback.trigger()
        try #require(model.firstTriggers.count == 3)
        let cancelledTrigger = try #require(model.firstTriggers.last)
        try await wait("third generation is active before host removal") {
            accessibleText(in: window).contains("lifecycle-first-active-3")
        }
        try #require(ContinuousClock.now < cancelledTrigger.time + expectedHold)
        let finishesBeforeUnmount = model.firstFinishes.count
        model.mountsFirst = false
        try await wait("modifier host is structurally removed while external owner remains") {
            accessibleText(in: window).contains("lifecycle-first-unmounted")
                && !accessibleText(in: window).contains("lifecycle-first-active-3")
        }
        let observedUnmount = ContinuousClock.now
        try #require(observedUnmount < cancelledTrigger.time + expectedHold,
                     Comment(rawValue: "The host-removal observation missed the pre-expiry window."))
        try await sleepUntil(observedUnmount + expectedHold + .milliseconds(150))
        #expect(!model.mountsFirst)
        #expect(model.firstFeedback.isPresented)
        #expect(model.firstFeedback.generation == cancelledTrigger.generation)
        #expect(model.firstFinishes.count == finishesBeforeUnmount)
        #expect(model.secondFinishes.count == 1)

        let remountRequestedAt = ContinuousClock.now
        model.mountsFirst = true
        try await wait("same active binding remounts without another trigger") {
            model.firstAppearances.count == 2
                && accessibleText(in: window).contains("lifecycle-first-active-3")
        }
        let reappearedAt = try #require(model.firstAppearances.last)
        #expect(model.firstTriggers.count == 3)
        #expect(model.firstFinishes.count == finishesBeforeUnmount)
        #expect(model.firstFeedback.isPresented)
        try await wait("remounted host completes one fresh full hold") {
            model.firstFinishes.count == finishesBeforeUnmount + 1
                && !model.firstFeedback.isPresented
                && accessibleText(in: window).contains("lifecycle-first-idle")
        }
        let remountFinish = try #require(model.firstFinishes.last)
        #expect(remountFinish.generation == cancelledTrigger.generation)
        #expect(remountRequestedAt.duration(to: remountFinish.time) >= expectedHold)
        #expect(reappearedAt.duration(to: remountFinish.time) >= expectedHold - earlyTolerance)
        #expect(model.firstTriggers.map { $0.generation } == [1, 2, 3])
        #expect(model.firstFinishes.map { $0.generation } == [2, 3])
        #expect(model.firstFinishes.count == 2)
        #expect(model.secondFinishes.count == 1)
        #expect(model.firstAppearances.count == 2)
        print("feedback-lifecycle measured: first=\(retrigger.time.duration(to: firstFinish.time)) "
              + "second=\(secondTrigger.time.duration(to: secondFinish.time)) "
              + "remount=\(reappearedAt.duration(to: remountFinish.time)) "
              + "finishes=\(model.firstFinishes.count)/\(model.secondFinishes.count)")
    }

    @Test func saveFeedbackWindowHandlesResultsRetriggerAndRemount() async throws {
        let model = FeedbackControlProbeModel()
        let toasts = ToolToastCenter(announcer: FeedbackProbeAnnouncer())
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let controller = ToolPageController(nibName: nil, bundle: nil)
        controller.reduceMotion = true
        controller.toastCenter = toasts
        controller.pasteboard = pasteboard
        let hosting = FeedbackControlProbeView(owner: controller, model: model)
        controller.view = hosting
        controller.setEntryGeneration(1)
        defer { controller.setEntryGeneration(0) }
        hosting.frame = NSRect(x: 0, y: 0, width: 700, height: 240)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await activateAccessibilityClient()
        func wait(_ stage: String, until condition: () -> Bool) async throws {
            try await waitUntil(hosting, stage: stage, diagnostics: {
                "calls=\(model.calls) toasts=\(toasts.messages) AX=\(accessibleText(in: window))"
            }, condition)
        }
        try await wait("save and prepare controls") {
            findAction("保存输出", in: window) != nil && findAction("准备复制探针", in: window) != nil
        }
        try #require(findAction("准备复制探针", in: window)?.press() == true)
        try await wait("nil preparation completed without copy feedback") {
            model.prepareCalls == 1 && findAction("准备复制探针", in: window)?.isEnabled == true
        }
        #expect(findAction("已复制", in: window) == nil)
        #expect(toasts.messages.isEmpty)
        for result in [IndexTextConversionSaveResult.cancelled, .failed, .saved] {
            model.nextResult = result
            let count = model.calls.count + 1
            try #require(findAction("保存输出", in: window)?.press() == true)
            try await wait("save client received \(result)") { model.calls.count == count }
            #expect(model.calls.last?.text == "expiry-save-payload")
            #expect(model.calls.last?.fileName == "expiry.txt")
            #expect(model.calls.last?.result == result)
            switch result {
            case .cancelled:
                await Task.yield()
                #expect(findAction("已保存", in: window) == nil)
                #expect(toasts.messages.isEmpty)
            case .failed:
                try await wait("save failure reported without success") {
                    toasts.messages.contains { $0.text == "无法保存输出" && $0.tone == .error }
                }
                #expect(findAction("已保存", in: window) == nil)
            case .saved:
                try await wait("successful save feedback") { findAction("已保存", in: window) != nil }
                let firstPresentation = ContinuousClock.now
                try await Task.sleep(for: .milliseconds(800))
                try #require(findAction("已保存", in: window)?.press() == true)
                try await wait("repeat save executed") { model.calls.count == count + 1 }
                let sample = firstPresentation + .milliseconds(1_350)
                let remaining = ContinuousClock.now.duration(to: sample)
                if remaining > .zero { try await Task.sleep(for: remaining) }
                #expect(findAction("已保存", in: window) != nil)
                try await wait("retriggered save feedback expires") { findAction("保存输出", in: window) != nil }
            }
        }
        model.nextResult = .saved
        try #require(findAction("保存输出", in: window)?.press() == true)
        try await wait("saved before unmount") { findAction("已保存", in: window) != nil }
        hosting.showsSave = false
        try await wait("save control removed") { accessibleText(in: window).contains("save-unmounted") }
        try await Task.sleep(for: .milliseconds(1_350))
        hosting.showsSave = true
        try await wait("save control remount starts inactive") { findAction("保存输出", in: window) != nil }
        #expect(findAction("已保存", in: window) == nil)
        #expect(model.calls.count == 5)
    }

    @Test func generatedRowWindowCopiesThroughOuterActionAndDrawsExpiringFeedback() async throws {
        let board = NSPasteboard.general
        let initialCount = board.changeCount
        let originalItems = try #require(board.pasteboardItems, "Cannot safely enumerate system clipboard")
        let savedItems = try originalItems.map { item in
            let clone = NSPasteboardItem()
            for type in item.types {
                let data = try #require(item.data(forType: type), Comment(rawValue: "Unreadable clipboard type \(type.rawValue)"))
                try #require(clone.setData(data, forType: type))
            }
            return clone
        }
        try #require(board.changeCount == initialCount)
        var lastOwnedChange: Int?
        defer {
            if let lastOwnedChange, board.changeCount == lastOwnedChange {
                board.clearContents()
                if !savedItems.isEmpty { #expect(board.writeObjects(savedItems)) }
            }
        }
        let innerBoard = NSPasteboard.withUniqueName()
        defer { innerBoard.releaseGlobally() }
        let owner = ToolPageController(nibName: nil, bundle: nil)
        let toasts = ToolToastCenter(announcer: FeedbackProbeAnnouncer())
        owner.toastCenter = toasts
        owner.pasteboard = innerBoard
        owner.reduceMotion = true
        let hosting = GeneratedRowFeedbackProbeView(owner: owner)
        owner.view = hosting
        owner.setEntryGeneration(1)
        defer { owner.setEntryGeneration(0) }
        hosting.frame = NSRect(x: 0, y: 0, width: 900, height: 180)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = hosting
        let screen = try #require(NSScreen.main).visibleFrame
        var origin = NSPoint(x: screen.minX + 20, y: screen.minY + 20)
        if NSRect(origin: origin, size: window.frame.size).contains(NSEvent.mouseLocation) {
            origin = NSPoint(x: screen.maxX - window.frame.width - 20, y: screen.maxY - window.frame.height - 20)
        }
        window.setFrameOrigin(origin)
        try #require(!window.frame.contains(NSEvent.mouseLocation))
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await activateAccessibilityClient()
        func outerAction() -> AccessibilityTestElement? {
            accessibleElements(in: window).first {
                $0.role == NSAccessibility.Role.button.rawValue && ($0.label?.contains("expiry-row-payload") == true)
            }
        }
        var lastDifference = 0
        func wait(_ stage: String, until condition: () -> Bool) async throws {
            try await waitUntil(hosting, stage: stage, diagnostics: {
                "pixels=\(lastDifference) AX=\(accessibleElements(in: window).map { "\($0.role ?? ""):\($0.label ?? "")" })"
            }, condition)
        }
        try await wait("generated outer row") { outerAction() != nil }
        let rowFrame = try #require(outerAction()).frame
        try #require(rowFrame.height > 4)
        let shareable: SCShareableContent
        if #available(macOS 14.4, *) {
            shareable = try await SCShareableContent.currentProcess
        } else {
            try #require(CGPreflightScreenCaptureAccess(), "Window capture requires Screen Recording on macOS 14.0–14.3")
            shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }
        let capturedWindow = try #require(shareable.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
        let filter = SCContentFilter(desktopIndependentWindow: capturedWindow)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width * window.backingScaleFactor)
        configuration.height = Int(window.frame.height * window.backingScaleFactor)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let baseline = try await feedbackIconPixels(hosting, rowFrame: rowFrame, filter: filter, configuration: configuration, name: "row-before")
        func waitPixels(_ name: String, visible: Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(10)
            repeat {
                let pixels = try await feedbackIconPixels(hosting, rowFrame: rowFrame, filter: filter, configuration: configuration, name: name)
                try #require(pixels.count == baseline.count)
                lastDifference = zip(pixels, baseline).filter { $0 != $1 }.count
                if visible ? lastDifference > 100 : lastDifference < 10 { return }
                try await Task.sleep(for: .milliseconds(10))
            } while ContinuousClock.now < deadline
            throw AccessibilityTestError.timeout(stage: name, diagnostics: "channel difference=\(lastDifference)")
        }
        try #require(board.changeCount == initialCount)
        try #require(outerAction()?.press() == true)
        try await wait("outer row copies to general clipboard") { board.string(forType: .string) == "expiry-row-payload" }
        lastOwnedChange = board.changeCount
        #expect(innerBoard.string(forType: .string) == nil)
        #expect(toasts.messages.contains { $0.text == ToolFeedbackCopy.copied })
        window.makeFirstResponder(nil)
        try await waitPixels("row-active", visible: true)
        try #require(board.changeCount == lastOwnedChange)
        let previousChange = board.changeCount
        try #require(outerAction()?.press() == true)
        try await wait("outer row repeat copy executes") { board.changeCount != previousChange }
        try #require(board.string(forType: .string) == "expiry-row-payload")
        lastOwnedChange = board.changeCount
        #expect(innerBoard.string(forType: .string) == nil)
        window.makeFirstResponder(nil)
        try await waitPixels("row-expired", visible: false)
        hosting.showsRows = false
        try await wait("generated row removed") { accessibleText(in: window).contains("row-unmounted") }
        hosting.showsRows = true
        try await wait("generated row remounted") { outerAction() != nil }
        let remounted = try await feedbackIconPixels(hosting, rowFrame: rowFrame, filter: filter, configuration: configuration, name: "row-remounted")
        #expect(zip(remounted, baseline).filter { $0 != $1 }.count < 10)
    }

    private func feedbackIconPixels(
        _ hosting: NSView, rowFrame: NSRect, filter: SCContentFilter, configuration: SCStreamConfiguration, name: String
    ) async throws -> [UInt8] {
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        hosting.window?.displayIfNeeded()
        CATransaction.flush()
        let rendered = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        let bitmap = NSBitmapImageRep(cgImage: rendered)
        try #require(!bitmap.isPlanar && bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)
        let data = try #require(bitmap.bitmapData)
        let full = UnsafeBufferPointer(start: data, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        try #require(Set(full).count > 4, "Hosting bitmap must contain drawn content")
        if let directory = ProcessInfo.processInfo.environment["XTOOLS_TEST_ARTIFACT_DIR"] {
            let url = URL(fileURLWithPath: directory, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: url.appendingPathComponent(name + ".png"), options: .atomic)
        }
        let stride = bitmap.bitsPerPixel / 8
        let start = Int(CGFloat(bitmap.pixelsWide) * (hosting.bounds.width - 90) / hosting.bounds.width)
        let end = Int(CGFloat(bitmap.pixelsWide) * (hosting.bounds.width - 16) / hosting.bounds.width)
        let window = try #require(hosting.window)
        let scaleY = CGFloat(bitmap.pixelsHigh) / window.frame.height
        // Compare the icon inside its real row, excluding window chrome and divider antialiasing.
        let interior = rowFrame.insetBy(dx: 0, dy: 2)
        let firstRow = max(0, Int(ceil((window.frame.maxY - interior.maxY) * scaleY)))
        let lastRow = min(bitmap.pixelsHigh, Int(floor((window.frame.maxY - interior.minY) * scaleY)))
        try #require(start < end && firstRow < lastRow)
        var pixels: [UInt8] = []
        for y in firstRow..<lastRow {
            pixels.append(contentsOf: UnsafeBufferPointer(
                start: data + y * bitmap.bytesPerRow + start * stride, count: (end - start) * stride
            ))
        }
        return pixels
    }

    @Test func mediaRangeConverterQualitySliderClampsAndPersists() async throws {
        let suite = "MediaRangeConverter.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "tools.imageConverter.quality.v1"
        var expectedDomain: [String: Any] = [
            key: 0.82,
            "tools.imageConverter.targetFormat.v1": "jpeg",
            "tools.imageConverter.transparencyFillMode.v1": "white",
            "tools.imageWatermark.opacity.v1": 0.37,
            "tools.imageCompressor.maxPixelLength.v1": 777,
            "media-range-window.sentinel": "keep-converter"
        ]
        defaults.setPersistentDomain(expectedDomain, forName: suite)
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let model = repository.model(for: ImageConverterToolWorkspaceModel.key)
        #expect(model.targetFormat == .jpeg && model.transparencyFillMode == .white)
        #expect(model.quality == 0.82)
        let imageData = try mediaRangePNGData()
        let client = ImageWorkflowClient(reader: .constant(data: imageData))

        try await numericRangeHost(IndexImageConverterSegment().environmentObject(repository)) { hosting, window in
            model.session.receiveImageURLs(
                [URL(fileURLWithPath: "/tmp/media-range-converter.png")],
                allowedContentTypes: [.png], client: client
            )
            try await waitUntil(hosting, stage: "Converter accepts controlled PNG and exposes quality", diagnostics: {
                "items=\(model.session.items.count) importing=\(model.session.isImporting) error=\(model.session.error ?? "nil") AX=\(accessibleText(in: window))"
            }) {
                !model.session.isImporting && model.session.items.count == 1
                    && accessibleElements(in: window).contains { $0.label == "转换质量" }
            }
            let item = try #require(model.session.items.first)
            #expect(item.metadata.pixelWidth == 2 && item.metadata.pixelHeight == 2)
            #expect(model.session.error == nil)
            try await mediaRangeSliderBounds(
                hosting: hosting, window: window, label: "转换质量", value: { model.quality }
            ) {
                expectedDomain[key] = model.quality
                #expect(defaults.object(forKey: key) as? Double == model.quality)
                #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: expectedDomain))
            }
        }
    }

    @Test func mediaRangeWatermarkOpacitySliderClampsAndPersists() async throws {
        let suite = "MediaRangeWatermark.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "tools.imageWatermark.opacity.v1"
        var expectedDomain: [String: Any] = [
            key: 0.5,
            "tools.imageConverter.quality.v1": 0.63,
            "tools.imageCompressor.maxPixelLength.v1": 777,
            "media-range-window.sentinel": "keep-watermark"
        ]
        defaults.setPersistentDomain(expectedDomain, forName: suite)
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let model = repository.model(for: ImageWatermarkToolWorkspaceModel.key)
        #expect(model.opacity == 0.5)
        let imageData = try mediaRangePNGData()
        let client = ImageWorkflowClient(reader: .constant(data: imageData))

        try await numericRangeHost(IndexImageWatermarkSegment().environmentObject(repository)) { hosting, window in
            model.session.receiveImageURL(
                URL(fileURLWithPath: "/tmp/media-range-watermark.png"),
                allowedContentTypes: [.png], client: client, operation: .watermark, render: mediaRangeRenderer
            )
            try await waitUntil(hosting, stage: "Watermark accepts controlled PNG and exposes opacity", diagnostics: {
                "source=\(model.session.source != nil) processing=\(model.session.isProcessing) error=\(model.session.error ?? "nil") AX=\(accessibleText(in: window))"
            }) {
                model.session.sourceImage != nil && !model.session.isProcessing
                    && accessibleElements(in: window).contains { $0.label == "水印透明度" }
            }
            let metadata = try #require(model.session.sourceMetadata)
            #expect(metadata.pixelWidth == 2 && metadata.pixelHeight == 2)
            #expect(model.session.error == nil)
            try await mediaRangeSliderBounds(
                hosting: hosting, window: window, label: "水印透明度", value: { model.opacity }
            ) {
                expectedDomain[key] = model.opacity
                #expect(defaults.object(forKey: key) as? Double == model.opacity)
                #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: expectedDomain))
            }
        }
    }

    @Test func mediaRangeCompressorPixelInputClampsAndPersists() async throws {
        let suite = "MediaRangeCompressor.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "tools.imageCompressor.maxPixelLength.v1"
        var expectedDomain: [String: Any] = [
            key: 1920,
            "tools.imageCompressor.limitsDimensions.v1": true,
            "tools.imageConverter.quality.v1": 0.63,
            "tools.imageWatermark.opacity.v1": 0.37,
            "media-range-window.sentinel": "keep-compressor"
        ]
        defaults.setPersistentDomain(expectedDomain, forName: suite)
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let model = repository.model(for: ImageCompressorToolWorkspaceModel.key)
        #expect(model.limitsDimensions && model.maxPixelLength == 1920)
        let imageData = try mediaRangePNGData()
        let client = ImageWorkflowClient(reader: .constant(data: imageData))

        try await numericRangeHost(IndexImageCompressorSegment().environmentObject(repository)) { hosting, window in
            model.session.receiveImageURL(
                URL(fileURLWithPath: "/tmp/media-range-compressor.png"),
                allowedContentTypes: [.png], client: client, operation: .compression, render: mediaRangeRenderer
            )
            try await waitUntil(hosting, stage: "Compressor accepts controlled PNG and exposes pixel field", diagnostics: {
                "source=\(model.session.source != nil) processing=\(model.session.isProcessing) fields=\(numericRangeFields(in: hosting, window: window).map(\.stringValue)) AX=\(accessibleText(in: window))"
            }) {
                model.session.sourceImage != nil && !model.session.isProcessing
                    && numericRangeFields(in: hosting, window: window).count == 1
            }
            let metadata = try #require(model.session.sourceMetadata)
            #expect(metadata.pixelWidth == 2 && metadata.pixelHeight == 2)
            #expect(model.session.error == nil)
            let field = try #require(numericRangeFields(in: hosting, window: window).first)
            #expect(field.stringValue == "1920")
            for (text, expected) in [("0", 128), ("99999", 12000)] {
                try await numericRangeReplaceNumber(text, in: field, hosting: hosting, window: window)
                try await waitUntil(hosting, stage: "Compressor commits pixel boundary \(expected)", diagnostics: {
                    "field=\(field.stringValue) pixels=\(model.maxPixelLength) AX=\(accessibleText(in: window))"
                }) {
                    model.maxPixelLength == expected && field.stringValue == String(expected)
                }
                expectedDomain[key] = expected
                #expect(model.limitsDimensions)
                #expect(defaults.object(forKey: key) as? Int == expected)
                #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: expectedDomain))
            }
        }
    }

    @Test func sensitiveRangeObfuscatorNumberInputsClampIndependently() async throws {
        let suite = "SensitiveRangeObfuscator.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let firstKey = "tools.stringObfuscator.keepFirst.v1"
        let lastKey = "tools.stringObfuscator.keepLast.v1"
        let sentinelKey = "sensitive-range-window.sentinel"
        defaults.setPersistentDomain([firstKey: 2, lastKey: 7, sentinelKey: "keep-obfuscator"], forName: suite)
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let model = repository.model(for: StringObfuscatorToolWorkspaceModel.key)
        try await numericRangeHost(StringObfuscatorPageController(workspace: model)) { hosting, window in
            try await waitUntil(hosting, stage: "Obfuscator numeric fields", diagnostics: {
                "first=\(model.keepFirst) last=\(model.keepLast) AX=\(accessibleText(in: window))"
            }) {
                numericRangeFields(in: hosting, window: window).filter { $0.placeholderString == "0" }.count == 2
            }
            let fields = numericRangeFields(in: hosting, window: window)
                .filter { $0.placeholderString == "0" }
                .sorted { $0.convert($0.bounds, to: hosting).minX < $1.convert($1.bounds, to: hosting).minX }
            try #require(fields.count == 2)
            #expect(fields[0].stringValue == "2")
            #expect(fields[1].stringValue == "7")
            #expect(model.keepFirst == 2 && model.keepLast == 7)

            for (index, key) in [(0, firstKey), (1, lastKey)] {
                let other = index == 0 ? model.keepLast : model.keepFirst
                for (text, expected) in [("0", 0), ("999", 20)] {
                    try await numericRangeReplaceNumber(text, in: fields[index], hosting: hosting, window: window)
                    try await waitUntil(hosting, stage: "Obfuscator \(key) commits \(expected)", diagnostics: {
                        "fields=\(fields.map(\.stringValue)) first=\(model.keepFirst) last=\(model.keepLast)"
                    }) {
                        (index == 0 ? model.keepFirst : model.keepLast) == expected
                            && fields[index].stringValue == String(expected)
                    }
                    #expect((index == 0 ? model.keepLast : model.keepFirst) == other)
                    #expect(defaults.object(forKey: key) as? Int == expected)
                    let expectedDomain: [String: Any] = [
                        firstKey: model.keepFirst, lastKey: model.keepLast, sentinelKey: "keep-obfuscator"
                    ]
                    #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: expectedDomain))
                }
            }
        }
    }

    @Test func sensitiveRangeTokenLengthAndQuantityControlsClamp() async throws {
        let suite = "SensitiveRangeToken.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let lengthKey = "tools.tokenGenerator.length.v1"
        let quantityKey = "tools.tokenGenerator.quantity.v1"
        let sentinelKey = "sensitive-range-window.sentinel"
        defaults.setPersistentDomain([lengthKey: 32, quantityKey: 1, sentinelKey: "keep-token"], forName: suite)
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let model = repository.model(for: TokenGeneratorToolWorkspaceModel.key)
        let controller = generatorController { IndexTokenGeneratorSegment(model: model, owner: $0) }
        try await numericRangeHost(controller) { hosting, window in
            try await waitUntil(hosting, stage: "Token length field", diagnostics: {
                "length=\(model.length) quantity=\(model.quantity) error=\(model.error ?? "nil")"
            }) {
                numericRangeFields(in: hosting, window: window).filter { $0.placeholderString == "1" }.count == 1
                    && model.tokens.count == 1
            }
            let field = try #require(numericRangeFields(in: hosting, window: window).first { $0.placeholderString == "1" })
            #expect(field.stringValue == "32")
            for (text, expected) in [("0", 1), ("999", 512)] {
                try await numericRangeReplaceNumber(text, in: field, hosting: hosting, window: window)
                try await waitUntil(hosting, stage: "Token length \(expected)", diagnostics: {
                    "field=\(field.stringValue) length=\(model.length) lengths=\(model.tokens.map(\.count)) error=\(model.error ?? "nil")"
                }) {
                    model.length == expected && field.stringValue == String(expected)
                        && model.tokens.count == model.quantity
                        && model.tokens.allSatisfy { $0.count == expected } && model.error == nil
                }
                #expect(defaults.object(forKey: lengthKey) as? Int == expected)
            }
            try await sensitiveRangeQuantityBounds(
                hosting: hosting, window: window, defaults: defaults, key: quantityKey, maximum: 20,
                quantity: { model.quantity }, generatedCount: { model.tokens.count }, error: { model.error }
            )
            #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: [
                lengthKey: 512, quantityKey: 20, sentinelKey: "keep-token"
            ]))
        }
    }

    @Test func sensitiveRangePasswordLengthAndQuantityControlsClamp() async throws {
        let suite = "SensitiveRangePassword.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let lengthKey = "tools.passwordGenerator.length.v1"
        let quantityKey = "tools.passwordGenerator.quantity.v1"
        let sentinelKey = "sensitive-range-window.sentinel"
        defaults.setPersistentDomain([lengthKey: 16, quantityKey: 5, sentinelKey: "keep-password"], forName: suite)
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let model = repository.model(for: PasswordGeneratorToolWorkspaceModel.key)
        let controller = generatorController { IndexPasswordGeneratorSegment(model: model, owner: $0) }
        try await numericRangeHost(controller) { hosting, window in
            try await waitUntil(hosting, stage: "Password length field", diagnostics: {
                "length=\(model.length) quantity=\(model.quantity) error=\(model.error ?? "nil")"
            }) {
                numericRangeFields(in: hosting, window: window).filter { $0.placeholderString == "8" }.count == 1
                    && model.passwords.count == 5
            }
            let field = try #require(numericRangeFields(in: hosting, window: window).first { $0.placeholderString == "8" })
            #expect(field.stringValue == "16")
            for (text, expected) in [("0", 8), ("999", 128)] {
                try await numericRangeReplaceNumber(text, in: field, hosting: hosting, window: window)
                try await waitUntil(hosting, stage: "Password length \(expected)", diagnostics: {
                    "field=\(field.stringValue) length=\(model.length) lengths=\(model.passwords.map { $0.value.count }) error=\(model.error ?? "nil")"
                }) {
                    model.length == expected && field.stringValue == String(expected)
                        && model.passwords.count == model.quantity
                        && model.passwords.allSatisfy { $0.value.count == expected } && model.error == nil
                }
                #expect(defaults.object(forKey: lengthKey) as? Int == expected)
            }
            try await sensitiveRangeQuantityBounds(
                hosting: hosting, window: window, defaults: defaults, key: quantityKey, maximum: 20,
                quantity: { model.quantity }, generatedCount: { model.passwords.count }, error: { model.error }
            )
            #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: [
                lengthKey: 128, quantityKey: 20, sentinelKey: "keep-password"
            ]))
        }
    }

    @Test func sensitiveRangeUUIDQuantityControlClamps() async throws {
        let suite = "SensitiveRangeUUID.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let quantityKey = "tools.uuidGenerator.quantity.v1"
        let sentinelKey = "sensitive-range-window.sentinel"
        defaults.setPersistentDomain([quantityKey: 8, sentinelKey: "keep-uuid"], forName: suite)
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let model = repository.model(for: UUIDGeneratorToolWorkspaceModel.key)
        let controller = generatorController { IndexUUIDGeneratorSegment(model: model, owner: $0) }
        try await numericRangeHost(controller) { hosting, window in
            try await sensitiveRangeQuantityBounds(
                hosting: hosting, window: window, defaults: defaults, key: quantityKey, maximum: 32,
                quantity: { model.quantity }, generatedCount: { model.values.count }, error: { model.error }
            )
            #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: [
                quantityKey: 32, sentinelKey: "keep-uuid"
            ]))
        }
    }

    @Test func integerBaseWindowRestoresAndPressesEveryInputBase() async throws {
        let suite = "IntegerInputBaseWindow.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rawKey = "tools.integerBase.inputBase.v1"
        let sentinelKey = "integer-input-window.sentinel"
        defaults.set("16", forKey: rawKey)
        defaults.set("keep-window-sentinel", forKey: sentinelKey)
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let workspace = repository.model(for: IntegerBaseToolWorkspaceModel.key)
        #expect(workspace.base == "16")
        workspace.input = "10"

        let controller = IntegerBasePageController(workspace: workspace)
        controller.reduceMotion = true
        let hosting = controller.view
        hosting.frame = NSRect(x: 0, y: 0, width: 1200, height: 1000)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        controller.setEntryGeneration(1)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentViewController = nil }
        try await activateAccessibilityClient()

        let examples: [(label: String, raw: String, output: IntegerBaseConverter.Conversions)] = [
            ("二进制", "2", .init(binary: "10", octal: "2", decimal: "2", hex: "2")),
            ("八进制", "8", .init(binary: "1000", octal: "10", decimal: "8", hex: "8")),
            ("十进制", "10", .init(binary: "1010", octal: "12", decimal: "10", hex: "A")),
            ("十六进制", "16", .init(binary: "10000", octal: "20", decimal: "16", hex: "10"))
        ]
        func wait(_ stage: String, until condition: () -> Bool) async throws {
            try await waitUntil(hosting, stage: stage, diagnostics: {
                "base=\(workspace.base) output=\(String(describing: workspace.conversions)) error=\(workspace.error ?? "nil") AX=\(accessibleText(in: window))"
            }, condition)
        }
        func renders(_ output: IntegerBaseConverter.Conversions) -> Bool {
            let texts = accessibleText(in: window)
            return ["二进制 (2)", "八进制 (8)", "十进制 (10)", "十六进制 (16)",
                    output.binary, output.octal, output.decimal, output.hex].allSatisfy { texts.contains($0) }
        }
        try await wait("restored hexadecimal page and all four controls") {
            examples.allSatisfy { findAction($0.label, in: window) != nil }
                && renders(examples[3].output)
        }
        let buttons = try examples.map { try #require(findAction($0.label, in: window)) }
        for button in buttons {
            #expect(button.isEnabled)
            #expect(!button.frame.isEmpty)
        }
        for pair in zip(buttons, buttons.dropFirst()) {
            #expect(pair.0.frame.midX < pair.1.frame.midX)
        }
        #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: [
            rawKey: "16", sentinelKey: "keep-window-sentinel"
        ]))

        for example in examples {
            let button = try #require(findAction(example.label, in: window))
            try #require(button.press())
            try await wait("actual \(example.label) selection and conversion") {
                workspace.base == example.raw
                    && workspace.conversions == example.output
                    && workspace.error == nil
                    && renders(example.output)
            }
            #expect(defaults.object(forKey: rawKey) as? String == example.raw)
            let expected: [String: Any] = [rawKey: example.raw, sentinelKey: "keep-window-sentinel"]
            #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: expected))
        }
        let freshDefaults = try #require(UserDefaults(suiteName: suite))
        let restored = ToolWorkspaceRepository(defaults: freshDefaults).model(for: IntegerBaseToolWorkspaceModel.key)
        #expect(restored !== workspace)
        #expect(restored.base == "16")
        #expect(restored.input.isEmpty)
        #expect(restored.conversions == nil)
        #expect(((freshDefaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: [
            rawKey: "16", sentinelKey: "keep-window-sentinel"
        ]))
    }

    @Test func dateWindowRestoresAndSwitchesBothModes() async throws {
        let suite = "DateModeWindow.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rawKey = "tools.dateCalc.mode.v1"
        defaults.set("offset", forKey: rawKey)
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let workspace = repository.model(for: DateCalcToolWorkspaceModel.key)
        let calendar = Calendar(identifier: .gregorian)
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 1)))
        let end = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 10)))
        workspace.session = DateCalcWorkspace(referenceDate: start)
        workspace.session.setDiffRange(start: start, end: end)
        #expect(workspace.mode == .offset)
        #expect(workspace.session.resultDateText == "2026-01-31")
        #expect(workspace.session.totalDaysText == "9 天")

        let controller = DateCalcPageController(workspace: workspace)
        controller.reduceMotion = true
        let hosting = controller.view
        hosting.frame = NSRect(x: 0, y: 0, width: 1400, height: 1100)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        controller.setEntryGeneration(1)
        window.makeKeyAndOrderFront(nil)
        defer {
            controller.setEntryGeneration(0)
            window.orderOut(nil)
            window.contentViewController = nil
        }
        try await activateAccessibilityClient()
        func wait(_ stage: String, until condition: () -> Bool) async throws {
            try await waitUntil(hosting, stage: stage, diagnostics: {
                "mode=\(workspace.mode.rawValue) AX=\(accessibleText(in: window))"
            }, condition)
        }
        try await wait("restored date offset panel") {
            accessibleText(in: window).contains("2026-01-31")
                && findAction("日期间隔", in: window) != nil
        }
        try #require(findAction("日期间隔", in: window)?.press() == true)
        try await wait("interval mode and result") {
            workspace.mode == .interval
                && defaults.string(forKey: rawKey) == "interval"
                && accessibleText(in: window).contains("9 天")
        }
        try #require(findAction("日期加减", in: window)?.press() == true)
        try await wait("offset mode and result") {
            workspace.mode == .offset
                && defaults.string(forKey: rawKey) == "offset"
                && accessibleText(in: window).contains("2026-01-31")
        }
        let restored = ToolWorkspaceRepository(defaults: defaults).model(for: DateCalcToolWorkspaceModel.key)
        #expect(restored !== workspace)
        #expect(restored.mode == .offset)
        #expect((defaults.persistentDomain(forName: suite) ?? [:] as [String: Any]).keys.sorted() == [rawKey])
    }

    @Test func dockerWindowConvertsAndSwitchesPersistedDirection() async throws {
        let suite = "DockerDirectionWindow.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rawKey = "tools.dockerConversion.direction.v1"
        defaults.set("run-to-compose", forKey: rawKey)
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let workspace = repository.model(for: DockerConversionToolWorkspaceModel.key)
        #expect(workspace.direction == .runToCompose)
        let controller = DockerPageController(workspace: workspace)
        controller.reduceMotion = true
        controller.setEntryGeneration(1)
        defer { controller.setEntryGeneration(0) }
        let hosting = controller.view
        hosting.frame = NSRect(x: 0, y: 0, width: 1400, height: 1100)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        func wait(_ stage: String, until condition: () -> Bool) async throws {
            try await waitUntil(hosting, stage: stage, diagnostics: {
                "direction=\(workspace.direction.rawValue) output=\(workspace.output) error=\(workspace.error ?? "") AX=\(accessibleText(in: window))"
            }, condition)
        }
        try await wait("Docker native editor") { findEditor(hosting)?.enclosingScrollView != nil }
        try await activateAccessibilityClient()
        let editor = try #require(findEditor(hosting))
        try #require(window.makeFirstResponder(editor))
        let command = "docker run -d --name web nginx:latest"
        editor.insertText(command, replacementRange: NSRange(location: 0, length: 0))
        try await wait("run command and conversion action") {
            workspace.input == command && findAction("转换（⌘↩）", in: window)?.isEnabled == true
        }
        try #require(findAction("转换（⌘↩）", in: window)?.press() == true)
        try await wait("run produces Compose service") {
            workspace.execution.isOutputFresh && !workspace.execution.isRunning
                && workspace.output.contains("services:")
                && workspace.output.contains("image: \"nginx:latest\"")
                && workspace.output.contains("container_name: web")
        }
        #expect(workspace.error == nil)
        #expect(workspace.warning == nil)
        let yaml = workspace.output
        editor.insertText(yaml, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        try await wait("source edit keeps stale output") {
            workspace.input == yaml && workspace.output == yaml && !workspace.execution.isOutputFresh
        }
        try #require(findAction("Compose → Run", in: window)?.press() == true)
        try await wait("direction binding automatically converts existing output") {
            workspace.direction == .composeToRun
                && defaults.string(forKey: rawKey) == "compose-to-run"
                && workspace.execution.isOutputFresh && !workspace.execution.isRunning
                && workspace.output == "# 服务命令\ndocker run -d --name web nginx:latest"
        }
        #expect(workspace.error == nil)
        #expect(workspace.warning == nil)
        let restored = ToolWorkspaceRepository(defaults: defaults).model(for: DockerConversionToolWorkspaceModel.key)
        #expect(restored !== workspace)
        #expect(restored.direction == .composeToRun)
        #expect(restored.input.isEmpty)
        #expect(restored.output.isEmpty)
        #expect((defaults.persistentDomain(forName: suite) ?? [:] as [String: Any]).keys.sorted() == [rawKey])
    }

    @Test func hashWindowSwitchesEveryEncodingAndCopiesAllDigests() async throws {
        let suite = "HashEncodingWindow.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rawKey = "tools.hashText.digestEncoding.v1"
        defaults.set("base64url", forKey: rawKey)
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let workspace = repository.model(for: HashTextToolWorkspaceModel.key)
        #expect(workspace.encoding == .base64url)
        #expect(workspace.input.isEmpty)
        #expect(workspace.digests.isEmpty)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()

        let page = HashTextPageController(workspace: workspace)
        page.reduceMotion = true
        page.pasteboard = pasteboard
        let hosting = page.view
        hosting.frame = NSRect(x: 0, y: 0, width: 1400, height: 1100)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = page
        page.setEntryGeneration(1)
        window.makeKeyAndOrderFront(nil)
        defer { page.setEntryGeneration(0); window.orderOut(nil); window.contentViewController = nil }

        func wait(_ stage: String, until condition: () -> Bool) async throws {
            try await waitUntil(hosting, stage: stage, diagnostics: {
                "mode=\(workspace.encoding.rawValue) input=\(workspace.input) digests=\(workspace.digests.count) AX=\(accessibleElements(in: window).compactMap(\.label).map { String($0.prefix(100)) }.prefix(30))"
            }, condition)
        }
        try await wait("Hash native editor") { findEditor(hosting)?.enclosingScrollView != nil }
        try await activateAccessibilityClient()
        let editor = try #require(findEditor(hosting))
        try #require(window.makeFirstResponder(editor))
        editor.insertText("abc", replacementRange: NSRange(location: 0, length: 0))
        try await wait("native input produces eight digests") {
            workspace.input == "abc" && workspace.digests.count == 8 && !workspace.isComputing
        }
        let originalDigests = workspace.digests

        // Fixed abc fixtures from Python hashlib/base64, independent of DigestEncoding.
        let examples: [(mode: DigestEncoding.Mode, label: String, raw: String, sha256: String, all: String)] = [
            (.hex, "Hex", "hex", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", """
            SHA-256: ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
            SHA-512: ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f
            SHA-384: cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7
            SHA-224: 23097d223405d8228642a477bda255b32aadbce4bda0b3f7e36c9da7
            SHA3-512: b751850b1a57168a5693cd924b6b096e08f621827444f70d884f5d0240d2712e10e116e9192af3c91a7ec57647e3934057340b4cf408d5a56592f8274eec53f0
            RIPEMD-160: 8eb208f7e05d987a9b044a8e98c6b087f15a0bfc
            SHA-1: a9993e364706816aba3e25717850c26c9cd0d89d
            MD5: 900150983cd24fb0d6963f7d28e17f72
            """),
            (.binary, "Binary", "binary", "10111010 01111000 00010110 10111111 10001111 00000001 11001111 11101010 01000001 01000001 01000000 11011110 01011101 10101110 00100010 00100011 10110000 00000011 01100001 10100011 10010110 00010111 01111010 10011100 10110100 00010000 11111111 01100001 11110010 00000000 00010101 10101101", """
            SHA-256: 10111010 01111000 00010110 10111111 10001111 00000001 11001111 11101010 01000001 01000001 01000000 11011110 01011101 10101110 00100010 00100011 10110000 00000011 01100001 10100011 10010110 00010111 01111010 10011100 10110100 00010000 11111111 01100001 11110010 00000000 00010101 10101101
            SHA-512: 11011101 10101111 00110101 10100001 10010011 01100001 01111010 10111010 11001100 01000001 01110011 01001001 10101110 00100000 01000001 00110001 00010010 11100110 11111010 01001110 10001001 10101001 01111110 10100010 00001010 10011110 11101110 11100110 01001011 01010101 11010011 10011010 00100001 10010010 10011001 00101010 00100111 01001111 11000001 10101000 00110110 10111010 00111100 00100011 10100011 11111110 11101011 10111101 01000101 01001101 01000100 00100011 01100100 00111100 11101000 00001110 00101010 10011010 11001001 01001111 10100101 01001100 10100100 10011111
            SHA-384: 11001011 00000000 01110101 00111111 01000101 10100011 01011110 10001011 10110101 10100000 00111101 01101001 10011010 11000110 01010000 00000111 00100111 00101100 00110010 10101011 00001110 11011110 11010001 01100011 00011010 10001011 01100000 01011010 01000011 11111111 01011011 11101101 10000000 10000110 00000111 00101011 10100001 11100111 11001100 00100011 01011000 10111010 11101100 10100001 00110100 11001000 00100101 10100111
            SHA-224: 00100011 00001001 01111101 00100010 00110100 00000101 11011000 00100010 10000110 01000010 10100100 01110111 10111101 10100010 01010101 10110011 00101010 10101101 10111100 11100100 10111101 10100000 10110011 11110111 11100011 01101100 10011101 10100111
            SHA3-512: 10110111 01010001 10000101 00001011 00011010 01010111 00010110 10001010 01010110 10010011 11001101 10010010 01001011 01101011 00001001 01101110 00001000 11110110 00100001 10000010 01110100 01000100 11110111 00001101 10001000 01001111 01011101 00000010 01000000 11010010 01110001 00101110 00010000 11100001 00010110 11101001 00011001 00101010 11110011 11001001 00011010 01111110 11000101 01110110 01000111 11100011 10010011 01000000 01010111 00110100 00001011 01001100 11110100 00001000 11010101 10100101 01100101 10010010 11111000 00100111 01001110 11101100 01010011 11110000
            RIPEMD-160: 10001110 10110010 00001000 11110111 11100000 01011101 10011000 01111010 10011011 00000100 01001010 10001110 10011000 11000110 10110000 10000111 11110001 01011010 00001011 11111100
            SHA-1: 10101001 10011001 00111110 00110110 01000111 00000110 10000001 01101010 10111010 00111110 00100101 01110001 01111000 01010000 11000010 01101100 10011100 11010000 11011000 10011101
            MD5: 10010000 00000001 01010000 10011000 00111100 11010010 01001111 10110000 11010110 10010110 00111111 01111101 00101000 11100001 01111111 01110010
            """),
            (.base64, "Base64", "base64", "ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=", """
            SHA-256: ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=
            SHA-512: 3a81oZNherrMQXNJriBBMRLm+k6JqX6iCp7u5ktV05ohkpkqJ0/BqDa6PCOj/uu9RU1EI2Q86A4qmslPpUyknw==
            SHA-384: ywB1P0WjXou1oD1pmsZQBycsMqsO3tFjGotgWkP/W+2AhgcroefMI1i67KE0yCWn
            SHA-224: Iwl9IjQF2CKGQqR3vaJVsyqtvOS9oLP342ydpw==
            SHA3-512: t1GFCxpXFopWk82SS2sJbgj2IYJ0RPcNiE9dAkDScS4Q4RbpGSrzyRp+xXZH45NAVzQLTPQI1aVlkvgnTuxT8A==
            RIPEMD-160: jrII9+BdmHqbBEqOmMawh/FaC/w=
            SHA-1: qZk+NkcGgWq6PiVxeFDCbJzQ2J0=
            MD5: kAFQmDzST7DWlj99KOF/cg==
            """),
            (.base64url, "Base64url", "base64url", "ungWv48Bz-pBQUDeXa4iI7ADYaOWF3qctBD_YfIAFa0", """
            SHA-256: ungWv48Bz-pBQUDeXa4iI7ADYaOWF3qctBD_YfIAFa0
            SHA-512: 3a81oZNherrMQXNJriBBMRLm-k6JqX6iCp7u5ktV05ohkpkqJ0_BqDa6PCOj_uu9RU1EI2Q86A4qmslPpUyknw
            SHA-384: ywB1P0WjXou1oD1pmsZQBycsMqsO3tFjGotgWkP_W-2AhgcroefMI1i67KE0yCWn
            SHA-224: Iwl9IjQF2CKGQqR3vaJVsyqtvOS9oLP342ydpw
            SHA3-512: t1GFCxpXFopWk82SS2sJbgj2IYJ0RPcNiE9dAkDScS4Q4RbpGSrzyRp-xXZH45NAVzQLTPQI1aVlkvgnTuxT8A
            RIPEMD-160: jrII9-BdmHqbBEqOmMawh_FaC_w
            SHA-1: qZk-NkcGgWq6PiVxeFDCbJzQ2J0
            MD5: kAFQmDzST7DWlj99KOF_cg
            """)
        ]
        for example in examples {
            try await wait("\(example.label) encoding control") {
                findAction(example.label, in: window)?.isEnabled == true
            }
            let control = try #require(findAction(example.label, in: window))
            try #require(control.press())
            try await wait("\(example.label) output and existing preference") {
                workspace.encoding == example.mode
                    && defaults.string(forKey: rawKey) == example.raw
                    && accessibleText(in: window).contains { $0.contains(example.sha256) }
            }
            #expect(workspace.digests == originalDigests)
            try await wait("all-digest copy is ready") {
                findAction("全部复制", in: window)?.isEnabled == true
            }
            let copy = try #require(findAction("全部复制", in: window))
            pasteboard.clearContents()
            try #require(copy.press())
            try await wait("\(example.label) copies all eight independent digests") {
                pasteboard.string(forType: .string) == example.all
            }
            #expect(pasteboard.string(forType: .string)?.split(separator: "\n").count == 8)
        }

        let relaunchedRepository = ToolWorkspaceRepository(defaults: defaults)
        let relaunched = relaunchedRepository.model(for: HashTextToolWorkspaceModel.key)
        #expect(relaunched !== workspace)
        #expect(relaunched.encoding == .base64url)
        #expect(relaunched.input.isEmpty)
        #expect(relaunched.digests.isEmpty)
        #expect(!relaunched.isComputing)
        let persisted = try #require(defaults.persistentDomain(forName: suite))
        #expect(Set(persisted.keys) == Set([rawKey]))
    }

    @Test(arguments: [false, true])
    func regexWindowHighlightsLocatesAndClearsResults(_ reduceMotion: Bool) async throws {
        let suite = "RegexWindow.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let workspace = repository.model(for: RegexToolWorkspaceModel.key)
        let viewModel = RootViewModel()
        viewModel.autoResumeLastTool = true
        viewModel.selectedToolID = "regex-tester"
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        let hosting = NSHostingView(rootView: RootView(
            viewModel: viewModel, defaults: defaults, workspaceRepository: repository
        )
        .environment(\.accessibilityEnabled, true)
        .environment(\._accessibilityReduceMotion, reduceMotion)
        .environment(\.toolPasteboard, pasteboard))
        hosting.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        func match(_ ordinal: Int) -> AccessibilityTestElement? {
            guard let row = accessibleElements(in: window).first(where: {
                $0.label?.hasPrefix("匹配 \(ordinal)，范围") == true
            }) else { return nil }
            if row.role == NSAccessibility.Role.button.rawValue { return row }
            return row.children.first { $0.role == NSAccessibility.Role.button.rawValue }
        }
        func wait(_ stage: String, until condition: () -> Bool) async throws {
            try await waitUntil(hosting, stage: stage, diagnostics: {
                "editorUTF16=\(findEditor(hosting)?.string.utf16.count ?? -1) AX=\(accessibleElements(in: window).compactMap(\.label).map { String($0.prefix(100)) }.prefix(40))"
            }, condition)
        }

        try await wait("Regex native editor") { findEditor(hosting) != nil }
        try await activateAccessibilityClient()
        let editor = try #require(findEditor(hosting))
        let scrollView = try #require(editor.enclosingScrollView)
        let source = "first\n" + String(repeating: "unmatched text\n", count: 200) + "👩‍💻 e\u{301} tail\n"
        let accent = (source as NSString).range(of: "\u{301}", options: .literal)
        try #require(accent.location != NSNotFound)
        workspace.text = source
        workspace.pattern = #"first|\u0301"#
        try await wait("rendered matches and exact UTF-16 highlights") {
            editor.string.utf16.elementsEqual(source.utf16)
                && match(1) != nil && match(2) != nil
                && editor.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: 0, effectiveRange: nil) != nil
                && editor.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: accent.location, effectiveRange: nil) != nil
        }
        let manager = try #require(editor.layoutManager)
        #expect(manager.temporaryAttribute(.backgroundColor, atCharacterIndex: accent.location - 1, effectiveRange: nil) == nil)
        #expect(manager.temporaryAttribute(.underlineStyle, atCharacterIndex: accent.location, effectiveRange: nil) == nil)

        editor.scrollRangeToVisible(NSRange(location: 0, length: 1))
        let startY = scrollView.contentView.bounds.minY
        let second = try #require(match(2))
        try #require(second.press())
        try await wait("row press scrolls and underlines its exact range") {
            scrollView.contentView.bounds.minY > startY + scrollView.contentView.bounds.height
                && manager.temporaryAttribute(.underlineStyle, atCharacterIndex: accent.location, effectiveRange: nil) != nil
        }
        #expect(manager.temporaryAttribute(.underlineStyle, atCharacterIndex: accent.location - 1, effectiveRange: nil) == nil)
        let selected = try #require(match(2))
        try #require(selected.press())
        try await wait("second press removes active underline but keeps matches") {
            manager.temporaryAttribute(.underlineStyle, atCharacterIndex: accent.location, effectiveRange: nil) == nil
                && manager.temporaryAttribute(.backgroundColor, atCharacterIndex: accent.location, effectiveRange: nil) != nil
        }

        let clear = try #require(findAction("清空工作区", in: window))
        try #require(clear.press())
        try await wait("clear removes matches and editor text") {
            editor.string.isEmpty && match(1) == nil && match(2) == nil
                && accessibleText(in: window).contains("输入正则表达式后显示匹配。")
        }
        workspace.text = "unmatched text"
        workspace.pattern = "absent"
        try await wait("new unmatched text has no retained highlight or rows") {
            editor.string == "unmatched text" && match(1) == nil
                && accessibleText(in: window).contains("未找到匹配。")
        }
        #expect(manager.temporaryAttribute(.backgroundColor, atCharacterIndex: 0, effectiveRange: nil) == nil)
    }

    @Test func rootDashboardAndPaletteShareOneLaunchHistory() async throws {
        let suite = "SharedLaunchHistoryWindow.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewModel = RootViewModel()
        let toolID = HashTextToolWorkspaceModel.toolID
        viewModel.autoResumeLastTool = true
        viewModel.selectedToolID = toolID
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        let hosting = NSHostingView(rootView: RootView(viewModel: viewModel, defaults: defaults)
            .environment(\.accessibilityEnabled, true)
            .environment(\._accessibilityReduceMotion, true)
            .environment(\.toolPasteboard, pasteboard))
        hosting.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await activateAccessibilityClient()

        let diagnostics: () -> String = {
            "selected=\(viewModel.selectedToolID?.rawValue ?? "nil") palette=\(viewModel.showsCommandPalette) "
                + accessibleText(in: window).joined(separator: " | ")
        }
        func persistedEvents() throws -> [[String: Any]] {
            NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
            let data = try #require(defaults.data(forKey: "tools.launchHistory.v1"))
            let payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(payload["version"] as? Int == 1)
            return try #require(payload["events"] as? [[String: Any]])
        }
        func dashboardCard() -> AccessibilityTestElement? {
            guard let element = accessibleElements(in: window).first(where: {
                $0.identifier == "dashboard.recent.\(toolID.rawValue)"
            }) else { return nil }
            return element.role == NSAccessibility.Role.button.rawValue ? element
                : element.children.first { $0.role == NSAccessibility.Role.button.rawValue }
        }
        func paletteField(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField,
               field.accessibilityIdentifier() == "command-palette.search" { return field }
            return view.subviews.lazy.compactMap { paletteField(in: $0) }.first
        }

        try await waitUntil(hosting, stage: "startup resumes Hash once", diagnostics: diagnostics) {
            viewModel.hasHandledInitialToolSelection && findEditor(hosting) != nil
        }
        #expect(try persistedEvents().count == 1)

        viewModel.selectedToolID = nil
        try await waitUntil(hosting, stage: "Dashboard reads shared recent card", diagnostics: diagnostics) {
            dashboardCard() != nil
        }
        let card = try #require(dashboardCard())
        try #require(card.isEnabled && !card.frame.isEmpty)
        try #require(card.press())
        try await waitUntil(hosting, stage: "Dashboard recent card reopens Hash", diagnostics: diagnostics) {
            viewModel.selectedToolID == toolID
        }
        #expect(try persistedEvents().count == 2)

        viewModel.selectedToolID = nil
        try await waitUntil(hosting, stage: "Dashboard search entry", diagnostics: diagnostics) {
            findAction("搜索工具、命令或操作", in: window) != nil
        }
        let search = try #require(findAction("搜索工具、命令或操作", in: window))
        try #require(search.press())
        try await waitUntil(hosting, stage: "palette recent history and actual search focus", diagnostics: diagnostics) {
            guard viewModel.showsCommandPalette, let field = paletteField(in: hosting),
                  let editor = field.currentEditor() else { return false }
            return window.firstResponder === editor
                && !viewModel.commandPalettePresentation.isWaitingForOpeningKeys
        }
        let enter = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        ))
        NSApp.sendEvent(enter)
        try await waitUntil(hosting, stage: "blank palette activates shared most recent tool", diagnostics: diagnostics) {
            !viewModel.showsCommandPalette && viewModel.selectedToolID == toolID
        }
        let events = try persistedEvents()
        #expect(events.count == 3)
        #expect(Set(events.compactMap { $0["id"] as? String }).count == 3)
        #expect(events.allSatisfy { $0["toolID"] as? String == toolID.rawValue })
        #expect(defaults.object(forKey: "tools.dashboard.preferences.v1") == nil)
        #expect(defaults.object(forKey: "tools.palette.recents.v1") == nil)
        let reloaded = ToolLaunchHistoryStore(defaults: defaults)
        #expect(reloaded.recentTools.map(\.toolID) == [toolID])
        #expect(reloaded.recentToolIDs(limit: 5, now: Date()) == [toolID])
        #expect(reloaded.frecencyScore(for: toolID, now: Date()) > 2.99)
    }

    @Test func clipboardSuggestionOpensRegisteredXMLWorkspaceSegment() async throws {
        try await assertRegisteredXMLClipboardRoute(returningToDashboard: false)
    }

    @Test func dashboardClipboardSuggestionOpensRegisteredXMLWorkspaceSegment() async throws {
        try await assertRegisteredXMLClipboardRoute(returningToDashboard: true)
    }

    private func assertRegisteredXMLClipboardRoute(returningToDashboard: Bool) async throws {
        let suite = "ClipboardXMLDeepLink.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let workspace = repository.model(for: FormatterHubWorkspaceModel.key)
        let viewModel = RootViewModel()
        viewModel.autoResumeLastTool = true
        viewModel.selectedToolID = "http-status-codes"
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        try #require(pasteboard.setString("<note><to>a</to></note>", forType: .string))
        #expect(workspace.segment == .json)

        let hosting = NSHostingView(rootView: RootView(
            viewModel: viewModel, defaults: defaults, workspaceRepository: repository
        )
        .environment(\.accessibilityEnabled, true)
        .environment(\._accessibilityReduceMotion, true)
        .environment(\.toolPasteboard, pasteboard))
        hosting.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        // 先完成宿主与 AX 客户端就绪，Dashboard 画面出现不代表滚动 AX 子树已发布。
        try await activateAccessibilityClient()

        let label = "打开 格式化"
        let diagnostics: () -> String = {
            "selected=\(String(describing: viewModel.selectedToolID)) segment=\(workspace.segment) "
                + accessibleText(in: window).joined(separator: " | ")
        }
        try await waitUntil(hosting, stage: "detail XML suggestion", diagnostics: diagnostics) {
            findAction(label, in: window) != nil
        }
        #expect(viewModel.selectedToolID == "http-status-codes")
        if returningToDashboard {
            viewModel.selectedToolID = nil
            try await waitUntil(hosting, stage: "Dashboard XML suggestion", diagnostics: diagnostics) {
                findAction("搜索工具、命令或操作", in: window) != nil
                    && findAction(label, in: window) != nil
            }
            #expect(viewModel.selectedToolID == nil)
            #expect(workspace.segment == .json)
        }
        let open = try #require(findAction(label, in: window))
        try #require(open.isEnabled)
        try #require(!open.frame.isEmpty)
        try #require(open.press())
        try await waitUntil(hosting, stage: "registered XML workspace segment", diagnostics: diagnostics) {
            viewModel.selectedToolID == "formatter"
                && workspace.segment == .xml
                && findAction(label, in: window) == nil
        }
        #expect(defaults.object(forKey: "tools.formatter.segment.v1") as? String == "xml")
    }

    @Test func detailClipboardBannerUpdatesInTheHostedWindow() async throws {
        let monitor = SmartPasteMonitor()
        let repository = ToolWorkspaceRepository()
        let registry = ToolRegistry.default
        let pasteboard = NSPasteboard(name: .init("DetailClipboardTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        var opened: SmartPasteMonitor.Suggestion?
        let hosting = NSHostingView(rootView: ToolDetailHostView(
            registry: registry, selectedToolID: "http-status-codes", launchHistory: nil,
            workspaceRepository: repository, favorites: FavoritesStore(), routing: DetailClipboardTestRouting(),
            smartPaste: monitor, onOpenClipboardSuggestion: { opened = $0 }
        )
        .environmentObject(repository)
        .environment(\.accessibilityEnabled, true))
        hosting.frame = NSRect(x: 0, y: 0, width: 1100, height: 700)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        pasteboard.clearContents()
        pasteboard.setString(#"{"name":"x"}"#, forType: .string)
        monitor.refresh(registry: registry, pasteboard: pasteboard)
        let suggestion = try #require(monitor.suggestion)
        let openLabel = "打开 \(suggestion.toolTitle)"
        let diagnostics: () -> String = { self.accessibleText(in: window).joined(separator: " | ") }
        try await waitUntil(hosting, stage: "clipboard suggestion visible", diagnostics: diagnostics) {
            findAction(openLabel, in: window) != nil
        }
        let open = try #require(findAction(openLabel, in: window))
        #expect(open.press())
        try await waitUntil(hosting, stage: "clipboard suggestion dispatched", diagnostics: diagnostics) {
            opened == suggestion
        }
        #expect(findAction("忽略这个建议", in: window)?.press() == true)
        try await waitUntil(hosting, stage: "clipboard suggestion dismissed", diagnostics: diagnostics) {
            findAction(openLabel, in: window) == nil
        }
        #expect(monitor.suggestion == nil)
    }

    @Test(arguments: [false, true], [false, true])
    func actionHelpStaysWithItsButtonAndTracksCopyFeedback(dark: Bool, converting: Bool) async throws {
        let model = AccessibilityWorkbenchModel()
        let payload = "SELECT 1;"
        let buttonLabel = converting ? "转换（⌘↩）" : "格式化（⌘↩）"
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let controller = ToolPageController(nibName: nil, bundle: nil)
        controller.pasteboard = pasteboard
        let hosting = ToolSurface()
        controller.view = hosting
        controller.setEntryGeneration(1)
        defer { controller.setEntryGeneration(0) }
        let workbench = IndexFormatWorkbench(owner: controller, action: converting ? .convert : .format,
                                             onEdit: { _ in }, onFormat: { model.formatCount += 1 },
                                             onClear: {}, showsOutputSave: true)
        workbench.frame = NSRect(x: 0, y: 0, width: 1100, height: 510)
        workbench.setLive(true)
        workbench.display(input: payload, output: payload)
        hosting.addSubview(workbench)
        let generate = ToolActionButton("生成", style: .primary, keycap: "⌘↩") { model.formatCount += 1 }
        generate.setActionLabel("生成 UUID（⌘↩）")
        let stepper = IndexStepperInput(value: 1, range: 0...2) { _ in }
        weak var iconButton: ToolActionButton?
        let icon = ToolActionButton("复制", symbol: IndexActionSymbol.copy, style: .icon) { [weak controller] in
            if let iconButton { controller?.copyText(payload, from: iconButton) }
        }
        iconButton = icon
        for (index, control) in ([generate, stepper, icon] as [NSView]).enumerated() {
            control.frame = NSRect(origin: NSPoint(x: 120 * index + 12, y: 530), size: control.intrinsicContentSize)
            hosting.addSubview(control)
        }
        hosting.frame = NSRect(x: 0, y: 0, width: 1100, height: 600)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        func wait(_ stage: String, until condition: () -> Bool) async throws {
            try await waitUntil(hosting, stage: stage, diagnostics: {
                accessibleElements(in: window).map { "\($0.label ?? ""): \($0.help ?? "nil")" }.joined(separator: " | ")
            }, condition)
        }
        try await wait("toolbar help publication") {
            findAction(buttonLabel, in: window)?.help == buttonLabel
                && accessibleElements(in: window).contains {
                    $0.role == NSAccessibility.Role.button.rawValue && $0.label == "复制" && $0.help == "复制全部 (⇧⌘C)"
                }
        }
        let clear = try #require(findAction("清空", in: window))
        #expect(clear.help != "复制全部 (⇧⌘C)")
        #expect(findAction("保存输出", in: window)?.help == "保存输出")
        #expect(findAction("生成 UUID（⌘↩）", in: window)?.help == "生成 UUID（⌘↩）")
        #expect(findAction("减少", in: window)?.help == "减少")
        #expect(findAction("增加", in: window)?.help == "增加")

        let copy = try #require(accessibleElements(in: window).first {
            $0.role == NSAccessibility.Role.button.rawValue && $0.label == "复制" && $0.help == "复制全部 (⇧⌘C)"
        })
        #expect(accessibleElements(in: window).contains {
            $0.role == NSAccessibility.Role.button.rawValue && $0.label == "复制" && $0.help == "复制"
        })
        #expect(copy.isEnabled)
        #expect(copy.press())
        try await wait("successful copy feedback") {
            pasteboard.string(forType: .string) == payload
                && findAction("已复制", in: window)?.help == "已复制"
        }
        #expect(model.formatCount == 0)
        #expect(findAction(buttonLabel, in: window)?.help == buttonLabel)
        #expect(findAction("保存输出", in: window)?.help == "保存输出")
        try await wait("copy help restored after feedback") {
            accessibleElements(in: window).contains {
                $0.role == NSAccessibility.Role.button.rawValue && $0.label == "复制" && $0.help == "复制全部 (⇧⌘C)"
            }
        }
        let format = try #require(findAction(buttonLabel, in: window))
        #expect(format.press())
        try await wait("format dispatch") { model.formatCount == 1 }
        #expect(accessibleElements(in: window).contains {
            $0.role == NSAccessibility.Role.button.rawValue && $0.label == "复制" && $0.help == "复制全部 (⇧⌘C)"
        })

        let runningText = converting ? "正在转换…" : "正在格式化…"
        workbench.display(input: payload, output: payload, isRunning: true)
        try await wait("running status") {
            accessibleText(in: window).contains { $0.contains(runningText) }
        }

        let staleText = converting ? "输入已更改，请重新转换。" : "输入已更改，请重新格式化。"
        workbench.display(input: payload, output: payload, isOutputFresh: false)
        try await wait("stale result status") {
            accessibleText(in: window).contains { $0.contains(staleText) }
        }
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func primaryKeycapPaletteHasReadableContrast(_ appearanceName: NSAppearance.Name) throws {
        let appearance = try #require(NSAppearance(named: appearanceName))
        var foreground: NSColor?
        var surface: NSColor?
        var accent: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            foreground = ToolPalette.onAccentForeground.usingColorSpace(.sRGB)
            surface = ToolPalette.onAccentSurface.usingColorSpace(.sRGB)
            accent = ToolPalette.accent.usingColorSpace(.sRGB)
        }
        let ink = try #require(foreground)
        let top = try #require(surface)
        let base = try #require(accent)
        func luminance(_ channels: [CGFloat]) -> Double {
            let linear = channels.map { value in
                let value = Double(value)
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
        }
        let inkLuminance = luminance([ink.redComponent, ink.greenComponent, ink.blueComponent])
        let blendedTop = zip(
            [top.redComponent, top.greenComponent, top.blueComponent],
            [base.redComponent, base.greenComponent, base.blueComponent]
        ).map { $0 * top.alphaComponent + $1 * (1 - top.alphaComponent) }
        // Check both the top and its white sheen extreme, independently of the
        // renderer. Real-window visual acceptance remains separate.
        let sheen: CGFloat = appearanceName == .aqua ? 0.5 : 0.08
        for background in [blendedTop, blendedTop.map { $0 * (1 - sheen) + sheen }] {
            let backgroundLuminance = luminance(background)
            let contrast = (max(inkLuminance, backgroundLuminance) + 0.05)
                / (min(inkLuminance, backgroundLuminance) + 0.05)
            #expect(contrast >= 4.5)
        }
    }

    /// 在原生窗口中覆盖外观、对比度、透明度、动态效果偏好与诊断操作。
    @Test(arguments: Array(0..<16))
    func diagnosticActionsRemainAccessibleAcrossAppearancePreferences(_ flags: Int) async throws {
        let preferences = AccessibilityPreferences(flags: flags)
        let model = AccessibilityWorkbenchModel()
        let controller = ToolPageController(nibName: nil, bundle: nil)
        controller.reduceMotion = preferences.reduceMotion
        let pasteboard = NSPasteboard.withUniqueName()
        controller.pasteboard = pasteboard
        defer { pasteboard.releaseGlobally() }
        let hosting = IndexFormatWorkbench(
            owner: controller, onEdit: { model.input = $0 },
            onFormat: { model.formatCount += 1; model.showsDiagnostic = true }, onClear: {}
        )
        hosting.reduceTransparency = preferences.reduceTransparency
        let banner = try #require(hosting.subviews.compactMap { $0 as? IndexDiagnosticBanner }.first)
        banner.increasedContrast = preferences.increasedContrast
        controller.view = hosting
        controller.setEntryGeneration(1)
        defer { controller.setEntryGeneration(0) }
        hosting.setLive(true)
        model.refresh = { [weak model, weak hosting] in
            guard let model else { return }
            let diagnostic = model.showsDiagnostic ? model.diagnostic : nil
            hosting?.display(input: model.input, output: "", diagnostic: diagnostic?.message,
                             diagnosticDetail: diagnostic, diagnosticMarker: diagnostic.flatMap {
                                 IndexTextAreaDiagnosticMarker(diagnostic: $0, sourceText: model.input)
                             })
        }
        model.refresh?()
        hosting.frame = NSRect(x: 0, y: 0, width: 1000, height: 500)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: preferences.dark ? .darkAqua : .aqua)
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        func wait(_ stage: String, until condition: () -> Bool) async throws {
            try await waitUntil(hosting, stage: stage, diagnostics: {
                let elements = accessibleElements(in: window)
                let tree = elements.prefix(60).map {
                    let rawTypes = $0.children.map { String(describing: type(of: $0.object)) }.joined(separator: ",")
                    return "\(type(of: $0.object)) \($0.role ?? "nil"):\($0.label ?? ""):\(($0.value ?? "").prefix(100)) children=[\(rawTypes)]"
                }.joined(separator: " | ")
                return "flags=\(flags) expected=\(preferences) observed=\(AccessibilityPreferences(workbench: hosting)) editor=\(findEditor(hosting) != nil) formatCount=\(model.formatCount) AX=\(tree)"
            }, condition)
        }
        try await wait("environment and native editor") {
            AccessibilityPreferences(workbench: hosting) == preferences && findEditor(hosting) != nil
                && findAction("格式化（⌘↩）", in: window)?.isEnabled == true
        }
        let editor = try #require(findEditor(hosting))
        let scrollView = try #require(editor.enclosingScrollView)
        let originalFrame = scrollView.convert(scrollView.bounds, to: hosting)
        let originalText = editor.string
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(window.makeFirstResponder(editor))

        // 通过真实窗口分发键盘事件。
        let commandReturn = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        ))
        #expect(window.performKeyEquivalent(with: commandReturn))
        try await wait("Command-Return dispatch") { model.formatCount == 1 }
        try await wait("diagnostic accessibility publication") {
            findAction("查看诊断详情", in: window) != nil && accessibleElements(in: window).contains {
                $0.role == NSAccessibility.Role.group.rawValue && $0.label == "错误：缺少右括号"
            }
        }
        #expect(!banner.isHidden)
        #expect(banner.strokeWidth == (preferences.increasedContrast ? 1.5 : 0.5))
        #expect(abs(banner.stroke.alphaComponent - (preferences.increasedContrast ? 0.9 : 0.3)) < 0.001)
        #expect(findEditor(hosting) === editor)
        let expectedDiagnosticFrame = NSRect(
            x: originalFrame.minX,
            y: originalFrame.minY + (hosting.isFlipped ? 36 : 0),
            width: originalFrame.width,
            height: originalFrame.height - 36
        )
        // Capture the settled frame, not a subpixel intermediate animation
        // value that would falsely implicate the subsequent details popover.
        try await wait("visible diagnostic geometry") {
            scrollView.convert(scrollView.bounds, to: hosting) == expectedDiagnosticFrame
        }
        let diagnosticFrame = scrollView.convert(scrollView.bounds, to: hosting)
        #expect(diagnosticFrame.minX == originalFrame.minX && diagnosticFrame.width == originalFrame.width)
        #expect(editor.selectedRange() == NSRange(location: 0, length: 0))
        let summaryTexts = accessibleText(in: window)
        #expect(summaryTexts.contains { $0.contains("错误：缺少右括号") })
        #expect(!summaryTexts.contains { $0.contains("PRIVATE_DIAGNOSTIC_EXCERPT") })

        let locate = try #require(findAction("定位问题，第 1 行，第 8 列", in: window))
        #expect(locate.isEnabled)
        #expect(!locate.frame.isEmpty)
        #expect(locate.press())
        try await wait("locate selection") { editor.selectedRange() == NSRange(location: 7, length: 1) }
        #expect(window.firstResponder === editor)
        #expect(editor.string.utf8.elementsEqual(originalText.utf8))

        let details = try #require(findAction("查看诊断详情", in: window))
        #expect(details.isEnabled)
        #expect(!details.frame.isEmpty)
        #expect(details.press())
        try await wait("detail popover accessibility publication") {
            accessibleText(in: window).contains { $0.contains("补全右括号后重试。") }
                && findAction("复制诊断", in: window)?.isEnabled == true
        }
        let copy = try #require(findAction("复制诊断", in: window))
        #expect(copy.press())
        try await wait("detail copy excludes excerpt") {
            pasteboard.string(forType: .string) == IndexDiagnosticPresentation(
                diagnostic: model.diagnostic, message: model.diagnostic.message
            ).copyPayload
        }
        #expect(!accessibleText(in: window).contains { $0.contains("PRIVATE_DIAGNOSTIC_EXCERPT") })
        #expect(findEditor(hosting) === editor)
        #expect(scrollView.convert(scrollView.bounds, to: hosting) == diagnosticFrame)

        model.showsDiagnostic = false
        try await wait("diagnostic cleared and space reclaimed") {
            findAction("查看诊断详情", in: window) == nil
                && !accessibleText(in: window).contains { $0.contains("补全右括号后重试。") }
                && scrollView.convert(scrollView.bounds, to: hosting) == originalFrame
        }
        #expect(findEditor(hosting) === editor)
        #expect(scrollView.convert(scrollView.bounds, to: hosting) == originalFrame)
        #expect(editor.string.utf8.elementsEqual(originalText.utf8))
    }

    private func mediaRangePNGData() throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        for y in 0..<2 {
            for x in 0..<2 {
                bitmap.setColor(NSColor(calibratedRed: 0.8, green: 0.2, blue: 0.4, alpha: 0.5), atX: x, y: y)
            }
        }
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    private var mediaRangeRenderer: ImageBackgroundOutputRenderer {
        { input in
            ProcessedImage(
                data: input.data, format: .png,
                pixelWidth: input.metadata.pixelWidth, pixelHeight: input.metadata.pixelHeight,
                originalByteCount: input.data.count, quality: nil, wasResized: false
            )
        }
    }

    private func mediaRangeSliderBounds(
        hosting: NSView, window: NSWindow, label: String,
        value: @MainActor () -> Double, verifyDomain: @MainActor () -> Void
    ) async throws {
        func slider() throws -> AccessibilityTestElement {
            try #require(accessibleElements(in: window).first { $0.label == label })
        }
        func waitForDisplay(_ stage: String, _ condition: () -> Bool) async throws {
            try await waitUntil(hosting, stage: "\(label) \(stage)", diagnostics: {
                "value=\(value()) AX=\(accessibleText(in: window))"
            }) {
                condition() && accessibleElements(in: window).contains {
                    $0.label == label && $0.valueDescription == "\(Int(value() * 100))%"
                }
            }
            verifyDomain()
        }
        try await waitForDisplay("initial value") { value() > 0.1 && value() < 1.0 }
        let initial = value()
        try #require(try slider().decrement() == true)
        try await waitForDisplay("middle decrement") { value() < initial }
        #expect(abs((initial - value()) - 0.09) < 0.000_001)
        let decremented = value()
        try #require(try slider().increment() == true)
        try await waitForDisplay("middle increment") { value() > decremented }
        #expect(abs((value() - decremented) - 0.09) < 0.000_001)
        #expect(abs(value() - initial) < 0.000_001)

        for _ in 0..<12 {
            if value() == 0.1 { break }
            let before = value()
            try #require(try slider().decrement() == true)
            try await waitForDisplay("toward lower endpoint") { value() < before }
        }
        #expect(value() == 0.1)
        #expect(try slider().valueDescription == "10%")
        try #require(try slider().decrement() != nil)
        try await waitForDisplay("lower endpoint remains clamped") { value() == 0.1 }

        for _ in 0..<12 {
            if value() == 1.0 { break }
            let before = value()
            try #require(try slider().increment() == true)
            try await waitForDisplay("toward upper endpoint") { value() > before }
        }
        #expect(value() == 1.0)
        #expect(try slider().valueDescription == "100%")
        try #require(try slider().increment() != nil)
        try await waitForDisplay("upper endpoint remains clamped") { value() == 1.0 }
    }

    private func generatorController(_ make: (ToolPageController) -> GeneratorSegment) -> ToolPageController {
        let controller = ToolPageController(nibName: nil, bundle: nil)
        controller.reduceMotion = true
        let page = ToolPageView("生成器", subtitle: "", semantic: .queryListWorkspace)
        controller.view = page
        let segment = make(controller)
        page.addSection(segment)
        segment.setLive(true)
        return controller
    }

    private func numericRangeHost(
        _ controller: ToolPageController,
        exercise: @MainActor (NSView, NSWindow) async throws -> Void
    ) async throws {
        controller.reduceMotion = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 1000),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.view.frame = NSRect(x: 0, y: 0, width: 1400, height: 1000)
        window.contentViewController = controller
        controller.setEntryGeneration(1)
        window.makeKeyAndOrderFront(nil)
        defer {
            controller.setEntryGeneration(0)
            window.orderOut(nil)
            window.contentViewController = nil
        }
        try await exercise(controller.view, window)
    }

    private func numericRangeHost<Content: View>(
        _ content: Content,
        exercise: @MainActor (NSView, NSWindow) async throws -> Void
    ) async throws {
        let hosting = NSHostingView(rootView: content
            .environment(\.toolPageEntryGeneration, 1)
            .environment(\.accessibilityEnabled, true)
            .environment(\._accessibilityReduceMotion, true)
            .environment(\.pageAvailableHeight, 1000))
        hosting.sizingOptions = []
        hosting.frame = NSRect(x: 0, y: 0, width: 1400, height: 1000)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await activateAccessibilityClient()
        try await exercise(hosting, window)
    }

    private func numericRangeFields(in view: NSView, window: NSWindow) -> [IndexCaretTextField] {
        var fields: [IndexCaretTextField] = []
        if let field = view as? IndexCaretTextField, field.window === window, field.isEditable,
           !field.isHiddenOrHasHiddenAncestor, !field.visibleRect.isEmpty {
            fields.append(field)
        }
        for child in view.subviews {
            fields.append(contentsOf: numericRangeFields(in: child, window: window))
        }
        return fields
    }

    private func numericRangeReplaceNumber(
        _ text: String, in field: IndexCaretTextField, hosting: NSView, window: NSWindow
    ) async throws {
        try #require(window.makeFirstResponder(field))
        field.selectText(nil)
        try await waitUntil(hosting, stage: "numeric field editor owns focus", diagnostics: {
            "field=\(field.stringValue) currentEditor=\(String(describing: field.currentEditor())) first=\(String(describing: window.firstResponder))"
        }) {
            guard let editor = field.currentEditor() else { return false }
            return window.firstResponder === editor
        }
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        field.validateEditing()
        let delegate = try #require(field.delegate)
        delegate.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        try #require(delegate.control?(
            field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))
        ) == true)
    }

    private func sensitiveRangeQuantityBounds(
        hosting: NSView, window: NSWindow, defaults: UserDefaults, key: String, maximum: Int,
        quantity: @MainActor () -> Int,
        generatedCount: @MainActor () -> Int,
        error: @MainActor () -> String?
    ) async throws {
        func wait(_ stage: String, until condition: () -> Bool) async throws {
            try await waitUntil(hosting, stage: stage, diagnostics: {
                "quantity=\(quantity()) generated=\(generatedCount()) error=\(error() ?? "nil") AX=\(accessibleText(in: window))"
            }, condition)
        }
        try await wait("quantity controls and initial generation") {
            findAction("减少", in: window) != nil && findAction("增加", in: window) != nil
                && generatedCount() == quantity() && error() == nil
        }
        func press(_ label: String, expecting target: Int) async throws {
            let button = try #require(findAction(label, in: window))
            try #require(button.isEnabled)
            try #require(button.press())
            try await wait("quantity \(target)") {
                quantity() == target && generatedCount() == target && error() == nil
            }
            #expect(defaults.object(forKey: key) as? Int == target)
        }
        while quantity() > 1 {
            try await press("减少", expecting: quantity() - 1)
        }
        try await wait("lower quantity endpoint disables decrement") {
            findAction("减少", in: window)?.isEnabled == false
                && findAction("增加", in: window)?.isEnabled == true
        }
        #expect(quantity() == 1)
        #expect(defaults.object(forKey: key) as? Int == 1)
        try await press("增加", expecting: 2)
        while quantity() < maximum {
            try await press("增加", expecting: quantity() + 1)
        }
        try await wait("upper quantity endpoint disables increment") {
            findAction("增加", in: window)?.isEnabled == false
                && findAction("减少", in: window)?.isEnabled == true
        }
        #expect(quantity() == maximum)
        #expect(defaults.object(forKey: key) as? Int == maximum)
        try await press("减少", expecting: maximum - 1)
        try await press("增加", expecting: maximum)
    }

    private static let accessibilityApplicationReady: Void = {
        NSApplication.shared.finishLaunching()
    }()

    private func activateAccessibilityClient() async throws {
        _ = Self.accessibilityApplicationReady
        // Query the running test window through the system accessibility service.
        let script = #"""
        ObjC.import('ApplicationServices');
        function run(argv) {
            const pid = Number(argv[0]);
            const app = $.AXUIElementCreateApplication(pid);
            $.AXUIElementSetMessagingTimeout(app, 2);
            const value = Ref();
            const code = Number($.AXUIElementCopyAttributeValue(app, $('AXWindows'), value));
            if (code !== 0) throw new Error('AXWindows query failed ' + code);
            return JSON.stringify({pid: pid, code: code});
        }
        """#
        let process = Process()
        let output = Pipe()
        let errors = Pipe()
        let pid = ProcessInfo.processInfo.processIdentifier
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", script, String(pid)]
        process.standardOutput = output
        process.standardError = errors
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { child in
                continuation.resume(returning: child.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        let diagnostic = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        try #require(status == 0, Comment(rawValue: diagnostic))
        let result = try JSONSerialization.jsonObject(with: output.fileHandleForReading.readDataToEndOfFile()) as? [String: Int]
        #expect(result?["pid"] == Int(pid))
        #expect(result?["code"] == 0)
    }

    private func findEditor(_ root: NSView) -> NSTextView? {
        if let editor = root as? NSTextView, editor.isEditable, !editor.isFieldEditor { return editor }
        return root.subviews.lazy.compactMap { findEditor($0) }.first
    }

    private func accessibleElements(in window: NSWindow) -> [AccessibilityTestElement] {
        var pending = [AccessibilityTestElement(object: window)]
        pending.append(contentsOf: (window.childWindows ?? []).map(AccessibilityTestElement.init))
        var result: [AccessibilityTestElement] = []
        var visited = Set<ObjectIdentifier>()
        while let element = pending.popLast(), result.count < 2000 {
            guard visited.insert(ObjectIdentifier(element.object)).inserted else { continue }
            result.append(element)
            pending.append(contentsOf: element.children)
        }
        return result
    }

    private func accessibleText(in window: NSWindow) -> [String] {
        accessibleElements(in: window).flatMap { element in
            [element.label, element.value].compactMap { $0 }
        }
    }

    private func findAction(_ label: String, in window: NSWindow) -> AccessibilityTestElement? {
        accessibleElements(in: window).first {
            $0.role == NSAccessibility.Role.button.rawValue && $0.label == label
        }
    }

    private func waitUntil(
        _ hosting: NSView, stage: String, diagnostics: () -> String, _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
            hosting.window?.displayIfNeeded()
            CATransaction.flush()
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        } while ContinuousClock.now < deadline
        throw AccessibilityTestError.timeout(stage: stage, diagnostics: diagnostics())
    }
}

/// Virtual accessibility elements can implement public accessibility
/// selectors without declaring NSAccessibilityProtocol. Objective-C optional
/// dispatch preserves those nodes and the declared return types without an
/// unchecked protocol cast. The informal attribute API remains a fallback for
/// legacy AppKit elements; no private AX attributes are used.
@MainActor
private struct AccessibilityTestElement {
    let object: NSObject
    private var dynamic: AnyObject { object }

    var role: String? { dynamic.accessibilityRole?()?.rawValue ?? attribute("AXRole") as? String }
    var label: String? {
        dynamic.accessibilityLabel?() ?? attribute("AXDescription") as? String ?? attribute("AXTitle") as? String
    }
    var help: String? {
        let selector = NSSelectorFromString("accessibilityHelp")
        let help = object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
        return help as? String ?? attribute("AXHelp") as? String
    }
    var value: String? {
        // AppKit declares this selector with String, NSNumber and Any return
        // types on different protocols. The object-valued getter is unambiguous
        // at Objective-C runtime; only textual values enter this test's summary.
        let selector = NSSelectorFromString("accessibilityValue")
        let value = object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
        return value as? String ?? attribute("AXValue") as? String
    }
    var isEnabled: Bool { dynamic.isAccessibilityEnabled?() ?? (attribute("AXEnabled") as? NSNumber)?.boolValue ?? false }
    var frame: NSRect {
        if let frame = dynamic.accessibilityFrame?() { return frame }
        guard let position = attribute("AXPosition") as? NSValue,
              let size = attribute("AXSize") as? NSValue else { return .zero }
        return NSRect(origin: position.pointValue, size: size.sizeValue)
    }
    var children: [AccessibilityTestElement] {
        let children = dynamic.accessibilityChildren?() ?? attribute("AXChildren") as? [Any] ?? []
        return children.compactMap { ($0 as? NSObject).map(AccessibilityTestElement.init) }
    }

    var identifier: String? { dynamic.accessibilityIdentifier?() }

    var valueDescription: String? { dynamic.accessibilityValueDescription?() }

    func increment() -> Bool? { dynamic.accessibilityPerformIncrement?() }
    func decrement() -> Bool? { dynamic.accessibilityPerformDecrement?() }

    func press() -> Bool {
        if let result = dynamic.accessibilityPerformPress?() { return result }
        let names = NSSelectorFromString("accessibilityActionNames")
        let action = NSSelectorFromString("accessibilityPerformAction:")
        guard object.responds(to: names), object.responds(to: action),
              let actions = object.perform(names)?.takeUnretainedValue() as? [String],
              actions.contains("AXPress") else { return false }
        object.perform(action, with: "AXPress")
        return true // The caller also verifies the resulting selection/popover.
    }

    private func attribute(_ name: String) -> Any? {
        let selector = NSSelectorFromString("accessibilityAttributeValue:")
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector, with: name)?.takeUnretainedValue()
    }
}

private enum AccessibilityTestError: Error { case timeout(stage: String, diagnostics: String) }

@MainActor
private final class DetailClipboardTestRouting: DetailActionRouting {
    func selectTool(_ toolID: ToolID) {}
    func selectCategory(_ categoryID: ToolCategoryID) {}
    func openCommandPalette() {}
}

private struct AccessibilityPreferences: Equatable {
    let dark: Bool
    let increasedContrast: Bool
    let reduceMotion: Bool
    let reduceTransparency: Bool

    init(flags: Int) {
        dark = flags & 1 != 0
        increasedContrast = flags & 2 != 0
        reduceMotion = flags & 4 != 0
        reduceTransparency = flags & 8 != 0
    }

    @MainActor
    init(workbench: IndexFormatWorkbench) {
        let name = workbench.effectiveAppearance.name
        dark = name == .darkAqua || name == .accessibilityHighContrastDarkAqua
        increasedContrast = workbench.subviews.contains { ($0 as? IndexDiagnosticBanner)?.strokeWidth == 1.5 }
        reduceMotion = workbench.reduceMotion
        reduceTransparency = workbench.reduceTransparency
    }
}

@MainActor
private final class AccessibilityWorkbenchModel {
    var input = "SELECT (1" { didSet { refresh?() } }
    var showsDiagnostic = false { didSet { refresh?() } }
    var refresh: (() -> Void)?
    var formatCount = 0
    let diagnostic = FormatDiagnostic(
        formatName: "SQL", message: "缺少右括号", line: 1, column: 8,
        excerpt: "PRIVATE_DIAGNOSTIC_EXCERPT", suggestion: "补全右括号后重试。",
        sourceUTF16Range: NSRange(location: 7, length: 1)
    )
}

@MainActor
private struct FeedbackProbeAnnouncer: ToolAccessibilityAnnouncing {
    func announceStatus(_ text: String) {}
}

@MainActor
private final class FeedbackControlProbeModel: IndexTextConversionTextSaving {
    var nextResult = IndexTextConversionSaveResult.cancelled
    var calls: [(text: String, fileName: String, result: IndexTextConversionSaveResult)] = []
    var prepareCalls = 0

    func saveText(_ text: String, fileName: String, outputPanel: FileOutputPanelClient) async -> IndexTextConversionSaveResult {
        let result = nextResult
        calls.append((text, fileName, result))
        return result
    }
}

private final class FeedbackControlProbeView: ToolSurface {
    private weak var owner: ToolPageController?
    private let model: FeedbackControlProbeModel
    private var save: NSView?
    var showsSave = true { didSet { mount() } }
    private lazy var prepare: ToolActionButton = ToolActionButton("准备复制探针", style: .secondary) { [weak self] in
        guard let self else { return }
        self.owner?.copyPreparedText(from: self.prepare) { [model = self.model] in
            model.prepareCalls += 1
            return nil
        }
    }

    init(owner: ToolPageController, model: FeedbackControlProbeModel) {
        self.owner = owner
        self.model = model
        super.init(frame: .zero)
        prepare.frame = NSRect(origin: NSPoint(x: 20, y: 80), size: prepare.intrinsicContentSize)
        addSubview(prepare)
        mount()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func mount() {
        save?.removeFromSuperview()
        guard let owner else { return }
        let child: NSView
        if showsSave {
            let button = ToolSaveButton(owner: owner, fileName: "expiry.txt", saveClient: model)
            button.display("expiry-save-payload")
            child = button
        } else {
            child = NSTextField(labelWithString: "save-unmounted")
        }
        child.frame = NSRect(origin: NSPoint(x: 20, y: 20), size: child.intrinsicContentSize)
        addSubview(child)
        save = child
    }
}

private final class GeneratedRowFeedbackProbeView: ToolSurface {
    private weak var owner: ToolPageController?
    var showsRows = true { didSet { mount() } }

    init(owner: ToolPageController) {
        self.owner = owner
        super.init(frame: .zero)
        fill = .white
        mount()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func mount() {
        subviews.first?.removeFromSuperview()
        if showsRows, let owner {
            let rows = IndexGeneratedValueRowList(owner: owner, copyHelp: "复制行内探针", wrapsValues: false)
            rows.display(["expiry-row-payload"], animate: false)
            addSubview(rows)
        } else {
            addSubview(NSTextField(labelWithString: "row-unmounted"))
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        subviews.first?.frame = bounds.insetBy(dx: 12, dy: 12)
    }
}

@MainActor
private final class EphemeralFeedbackLifecycleModel: ObservableObject {
    @Published var mountsFirst = true
    @Published var firstFeedback = IndexEphemeralActionFeedbackState() {
        didSet {
            if firstFeedback.isPresented && firstFeedback.generation != oldValue.generation {
                firstTriggers.append((generation: firstFeedback.generation, time: ContinuousClock.now))
            }
            if oldValue.isPresented && !firstFeedback.isPresented {
                firstFinishes.append((generation: firstFeedback.generation, time: ContinuousClock.now))
            }
        }
    }
    @Published var secondFeedback = IndexEphemeralActionFeedbackState() {
        didSet {
            if secondFeedback.isPresented && secondFeedback.generation != oldValue.generation {
                secondTriggers.append((generation: secondFeedback.generation, time: ContinuousClock.now))
            }
            if oldValue.isPresented && !secondFeedback.isPresented {
                secondFinishes.append((generation: secondFeedback.generation, time: ContinuousClock.now,
                                       firstWasPresented: firstFeedback.isPresented))
            }
        }
    }

    private(set) var firstTriggers: [(generation: Int, time: ContinuousClock.Instant)] = []
    private(set) var secondTriggers: [(generation: Int, time: ContinuousClock.Instant)] = []
    private(set) var firstFinishes: [(generation: Int, time: ContinuousClock.Instant)] = []
    private(set) var secondFinishes: [(generation: Int, time: ContinuousClock.Instant, firstWasPresented: Bool)] = []
    private(set) var firstAppearances: [ContinuousClock.Instant] = []

    func recordFirstAppearance() {
        firstAppearances.append(ContinuousClock.now)
    }
}

@MainActor
private final class EphemeralFeedbackLifecycleView: NSView {
    private let model: EphemeralFeedbackLifecycleModel
    private let first = NSTextField(labelWithString: "")
    private let second = NSTextField(labelWithString: "")
    private let removed = NSTextField(labelWithString: "lifecycle-first-unmounted")
    private let firstExpiry = IndexEphemeralActionFeedbackExpiry()
    private let secondExpiry = IndexEphemeralActionFeedbackExpiry()
    private var subscriptions = Set<AnyCancellable>()

    init(model: EphemeralFeedbackLifecycleModel) {
        self.model = model
        super.init(frame: .zero)
        first.frame = NSRect(x: 20, y: 80, width: 450, height: 24)
        removed.frame = first.frame
        second.frame = NSRect(x: 20, y: 20, width: 450, height: 24)
        addSubview(second)
        model.$mountsFirst.removeDuplicates().sink { [weak self] mounted in
            guard let self else { return }
            if mounted {
                self.removed.removeFromSuperview()
                self.addSubview(self.first)
                self.model.recordFirstAppearance()
                self.render(self.model.firstFeedback, first: true)
            } else {
                self.firstExpiry.cancel()
                self.first.removeFromSuperview()
                self.addSubview(self.removed)
            }
        }.store(in: &subscriptions)
        model.$firstFeedback.sink { [weak self] in self?.render($0, first: true) }.store(in: &subscriptions)
        model.$secondFeedback.sink { [weak self] in self?.render($0, first: false) }.store(in: &subscriptions)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func render(_ feedback: IndexEphemeralActionFeedbackState, first isFirst: Bool) {
        let label = isFirst ? first : second
        guard label.superview != nil else { return }
        let prefix = isFirst ? "lifecycle-first-" : "lifecycle-second-"
        label.stringValue = prefix + (feedback.isPresented ? "active-\(feedback.generation)" : "idle")
        guard feedback.isPresented else { return }
        let expiry = isFirst ? firstExpiry : secondExpiry
        expiry.start(generation: feedback.generation) { [weak model] generation in
            if isFirst { model?.firstFeedback.finish(generation: generation) }
            else { model?.secondFeedback.finish(generation: generation) }
        }
    }
}
