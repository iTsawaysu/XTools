import AppKit
import Testing
@testable import XTools

@MainActor
@Suite(.serialized)
struct ToolToastHostTests {
    private final class Announcer: ToolAccessibilityAnnouncing {
        var announcements: [String] = []
        func announceStatus(_ text: String) { announcements.append(text) }
    }

    private func cards(in host: ToolToastHost) -> [ToolToastCard] {
        host.subviews.compactMap { $0 as? ToolToastCard }
    }

    private func waitForRemoval(of card: ToolToastCard) async throws {
        let end = ContinuousClock.now + .seconds(3)
        while card.superview != nil, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(card.superview == nil)
    }

    @Test func queueIsBoundedAndOnlyCardsCaptureClicks() async throws {
        let announcer = Announcer()
        let center = ToolToastCenter(announcer: announcer)
        let host = ToolToastHost(center: center)
        let frame = NSRect(x: 0, y: 0, width: 960, height: 640)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let background = NSView(frame: frame)
        window.contentView = background
        host.frame = background.bounds
        background.addSubview(host)
        defer { window.close() }
        center.show("first")
        let first = try #require(cards(in: host).first)
        center.show("first")
        #expect(announcer.announcements == ["成功：first"])
        #expect(center.messages.count == 1 && cards(in: host).first === first)
        center.show("second", tone: .info)
        center.show("third", tone: .warning)
        center.show("fourth", tone: .error)
        center.show("fifth")
        #expect(first.superview == nil)
        #expect(cards(in: host).map(\.message.text) == ["second", "third", "fourth", "fifth"])
        #expect(announcer.announcements == ["成功：first", "信息：second", "警告：third", "错误：fourth", "成功：fifth"])
        let last = try #require(cards(in: host).last)
        #expect(last.frame.minY == 18)
        #expect(last.frame.maxX == host.bounds.width - 18)
        #expect(host.hitTest(NSPoint(x: 20, y: 20)) == nil)
        #expect(host.hitTest(NSPoint(x: last.frame.midX, y: last.frame.midY)) != nil)
        let label = try #require(last.subviews.compactMap { $0 as? NSTextField }.first)
        #expect(label.accessibilityLabel() == "成功：fifth")
        let close = try #require(last.subviews.compactMap { $0 as? NSButton }.first)
        #expect(close.toolTip == "关闭提示")
        window.makeKeyAndOrderFront(nil)
        window.setContentSize(NSSize(width: 1050, height: 670))
        window.layoutIfNeeded()
        #expect(last.frame.maxX == 1032)
        #expect(close.sendAction(close.action, to: close.target))
        #expect(!center.messages.contains { $0.id == last.message.id })
        try await waitForRemoval(of: last)
        #expect(cards(in: host).count == 3)
        center.announce("inline")
        #expect(announcer.announcements.last == "错误：inline")
        #expect(cards(in: host).count == 3)
    }

    @Test func hoveringPausesOnlyTheCardUnderThePointer() async throws {
        let center = ToolToastCenter(announcer: Announcer())
        let host = ToolToastHost(center: center)
        host.frame = NSRect(x: 0, y: 0, width: 960, height: 640)
        center.show(String(repeating: "long text ", count: 30))
        center.show("short")
        let hovered = try #require(cards(in: host).first)
        let other = try #require(cards(in: host).last)
        let label = try #require(hovered.subviews.compactMap { $0 as? NSTextField }.first)
        #expect(label.cell?.wraps == true)
        #expect(label.cell?.truncatesLastVisibleLine == true)
        #expect(label.maximumNumberOfLines == 2)
        #expect(label.frame.height >= 2 * (label.font?.pointSize ?? 12))
        #expect(hovered.frame.height > other.frame.height)
        #expect(hovered.frame.height < 60)
        let event = try #require(NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
        ))
        hovered.mouseEntered(with: event)
        center.show(hovered.message.text)
        try await waitForRemoval(of: other)
        #expect(center.messages.map(\.id) == [hovered.message.id])
        hovered.mouseExited(with: event)
        try await waitForRemoval(of: hovered)
        #expect(center.messages.isEmpty)
    }
}
