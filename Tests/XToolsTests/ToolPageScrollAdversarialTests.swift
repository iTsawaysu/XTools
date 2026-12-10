import AppKit
import Testing
@testable import XTools
import XToolsCore

@Suite(.serialized)
@MainActor
struct ToolPageScrollAdversarialTests {

    private func makeRepository() -> ToolWorkspaceRepository {
        let defaults = UserDefaults(suiteName: "ToolPageScrollAdversarialTests.\(UUID())")!
        return ToolWorkspaceRepository(defaults: defaults)
    }

    private func findScrollView(in view: NSView) -> NSScrollView? {
        if let sv = view as? NSScrollView { return sv }
        for sub in view.subviews {
            if let found = findScrollView(in: sub) { return found }
        }
        return nil
    }

    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
    func rapidReversalHidesParkedScrollersAndRestoresNativeScrolling() async throws {
        let stage = ToolPageStageController(repository: makeRepository())
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let hostingView = stage.view
        func show(_ id: String) {
            stage.show(.tool(ToolID(rawValue: id)), reduceMotion: false, make: { _ in
                let controller = ToolPageController(nibName: nil, bundle: nil)
                let page = ToolPageView("Stage \(id)", subtitle: "Native scroll lifecycle",
                                        semantic: .naturalHeightShortResultPanel)
                for row in 0..<30 {
                    page.addSection(NSTextField(labelWithString: "\(id): \(row)"), height: 60)
                }
                controller.view = page
                return controller
            }, configure: { controller, generation in
                (controller as? ToolPageController)?.setEntryGeneration(generation)
            })
        }
        func page(_ id: String) -> ToolPageController? {
            stage.controller(for: .tool(ToolID(rawValue: id))) as? ToolPageController
        }
        func scroll(_ id: String) -> NSScrollView? {
            (page(id)?.view as? ToolPageView)?.scrollView
        }
        window.contentView = hostingView
        window.orderFront(nil)
        defer { stage.dismantle(); window.close() }
        show("a")

        try await waitUntil(timeout: .seconds(3)) {
            hostingView.layoutSubtreeIfNeeded()
            return (page("a")?.entryGeneration ?? 0) > 0
                && scroll("a") != nil
        }
        var previousGeneration = try #require(page("a")).entryGeneration
        var identities: [String: ObjectIdentifier] = [:]
        let firstScrollView = try #require(scroll("a"))
        identities["a"] = ObjectIdentifier(firstScrollView)
        // 首次进入也必须真正恢复指示器；一直隐藏不能冒充修复成功。
        try await waitUntil(timeout: .seconds(IndexPageArrivalScrollerSuppressor.settleDelay + 2)) {
            hostingView.layoutSubtreeIfNeeded()
            return firstScrollView.hasVerticalScroller
        }

        // 每次等待真实代际切换，立即反转，不把修改普通对象等同于导航成功。
        for i in 1...10 {
            let activeKey = i.isMultiple(of: 2) ? "a" : "b"
            let parkedKey = activeKey == "a" ? "b" : "a"
            show(activeKey)
            let oldGeneration = previousGeneration
            try await waitUntil(timeout: .seconds(3)) {
                hostingView.layoutSubtreeIfNeeded()
                return (page(activeKey)?.entryGeneration ?? 0) > oldGeneration
                    && page(parkedKey)?.entryGeneration == 0
                    && scroll(activeKey) != nil
                    && scroll(parkedKey) != nil
            }
            let activePage = try #require(page(activeKey))
            previousGeneration = activePage.entryGeneration
            let activeScrollView = try #require(scroll(activeKey))
            let parkedScrollView = try #require(scroll(parkedKey))
            #expect(activeScrollView !== parkedScrollView)
            #expect(!activeScrollView.hasVerticalScroller, "The arriving page must hide its native indicator")
            #expect(!parkedScrollView.hasVerticalScroller, "The parked page must hide its native indicator")

            let identity = ObjectIdentifier(activeScrollView)
            if let retainedIdentity = identities[activeKey] {
                #expect(identity == retainedIdentity, "Revisiting must retain the page's native scroll view")
            } else {
                identities[activeKey] = identity
            }

            // 抑制指示器期间仍可移动内容，不改变原生滚动归属。
            activeScrollView.contentView.scroll(to: NSPoint(x: 0, y: 30))
            #expect(activeScrollView.contentView.bounds.origin.y == 30)
        }

        let activeScrollView = try #require(scroll("a"))
        let parkedScrollView = try #require(scroll("b"))
        try await waitUntil(timeout: .seconds(IndexPageArrivalScrollerSuppressor.settleDelay + 2)) {
            hostingView.layoutSubtreeIfNeeded()
            return activeScrollView.hasVerticalScroller
        }
        #expect(activeScrollView.autohidesScrollers)
        #expect(!parkedScrollView.hasVerticalScroller, "Cancelled arrivals must not restore a parked indicator")
        #expect(page("b")?.entryGeneration == 0)
        let documentView = try #require(activeScrollView.documentView)
        let maxScrollY = documentView.frame.height - activeScrollView.contentView.bounds.height
        #expect(maxScrollY > 1000)
        activeScrollView.contentView.scroll(to: NSPoint(x: 0, y: maxScrollY))
        #expect(activeScrollView.contentView.bounds.origin.y == maxScrollY)
        activeScrollView.contentView.scroll(to: .zero)
        #expect(activeScrollView.contentView.bounds.origin.y == 0)
    }

    @Test func shortResultPagesUseNaturalHeightAndRemainScrollable() async throws {
        let repository = makeRepository()
        let pages: [(String, () -> ToolPageController)] = [
            ("进制转换", { IntegerBasePageController(workspace: repository.model(for: IntegerBaseToolWorkspaceModel.key)) }),
            ("罗马数字", { RomanNumeralPageController(workspace: repository.model(for: RomanNumeralToolWorkspaceModel.key)) })
        ]

        for height in [250.0, 1000.0] {
            for (title, page) in pages {
                let window = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 800, height: height),
                    styleMask: [.titled, .resizable], backing: .buffered, defer: false
                )
                window.isReleasedWhenClosed = false
                let controller = page()
                let hostingView = controller.view
                hostingView.frame = window.contentLayoutRect
                window.contentViewController = controller
                window.setContentSize(NSSize(width: 800, height: height))
                controller.setEntryGeneration(1)
                window.orderFront(nil)
                defer { window.close() }

                try await waitUntil(timeout: .seconds(3)) {
                    hostingView.layoutSubtreeIfNeeded()
                    guard let scrollView = findScrollView(in: hostingView) else { return false }
                    return scrollView.hasVerticalScroller && (scrollView.documentView?.frame.height ?? 0) > 0
                }
                let scrollView = try #require(findScrollView(in: hostingView))
                let documentView = try #require(scrollView.documentView)
                let viewportHeight = scrollView.contentView.bounds.height
                #expect(scrollView.autohidesScrollers, "\(title) must restore the native automatic policy")

                if height == 250 {
                    // 小视口仍须滚动到完整结果；隐藏指示器不能阻断内容滚动。
                    let maxScrollY = documentView.frame.height - viewportHeight
                    #expect(maxScrollY > 50, "\(title) must overflow the small viewport")
                    scrollView.contentView.scroll(to: NSPoint(x: 0, y: maxScrollY))
                    #expect(scrollView.contentView.bounds.origin.y == maxScrollY)
                    scrollView.contentView.scroll(to: .zero)
                    #expect(scrollView.contentView.bounds.origin.y == 0)
                } else {
                    // 短结果页保留自然高度，不因视口最小高度触发临界溢出。
                    #expect(documentView.frame.height < viewportHeight - 100,
                            "\(title) must keep natural content height in a large viewport")
                }
            }
        }
    }
}
