import AppKit
import Testing
@testable import XTools

@Suite(.serialized)
@MainActor
struct PageChromeRegressionTests {
    @Test func pageTitleIsAHeadingAndSubtitleWrapsToTwoLines() throws {
        let page = ToolPageView(
            "Title",
            subtitle: "A deliberately long page subtitle used to verify that a narrow window wraps by word and keeps two lines instead of truncating to one.",
            semantic: .queryListWorkspace
        )
        page.frame = NSRect(x: 0, y: 0, width: 360, height: 640)
        page.layoutSubtreeIfNeeded()

        let labels = descendants(of: page).compactMap { $0 as? NSTextField }
        let title = try #require(labels.first { $0.stringValue == "Title" })
        let subtitle = try #require(labels.first { $0.stringValue.hasPrefix("A deliberately") })

        #expect(title.accessibilityRole()?.rawValue == "AXHeading")
        #expect(subtitle.maximumNumberOfLines == 2)
        #expect(subtitle.lineBreakMode == .byWordWrapping)
        #expect(subtitle.frame.width <= 720)
        #expect(subtitle.frame.height > title.intrinsicContentSize.height)
    }

    @Test func measuredAndFlexibleSectionsShareRemainingHeightOnce() throws {
        let page = ToolPageView("标题", subtitle: "说明", semantic: .structuredOutputReading)
        let document = try #require(page.scrollView?.documentView)
        let fixed = NSView(), measured = NSView(), flexible = NSView()
        page.addSection(fixed, height: 40)
        page.addSection(measured, fillsRemainingHeight: true) { _ in 120 }
        page.addSection(flexible)

        for height: CGFloat in [640, 180, 800] {
            page.frame = NSRect(x: 0, y: 0, width: 740, height: height)
            page.layoutSubtreeIfNeeded()
            #expect(fixed.frame.height == 40)
            #expect(measured.frame.minY >= fixed.frame.maxY)
            #expect(flexible.frame.minY >= measured.frame.maxY)
            if height == 180 {
                #expect(measured.frame.height == 120)
                #expect(flexible.frame.height == 0)
                #expect(document.frame.height > height)
            } else {
                #expect(measured.frame.height == 120 + flexible.frame.height)
                #expect(flexible.frame.height > 0)
                #expect(abs(document.frame.height - height) < 0.01)
            }
        }
    }

    @Test func customButtonsExposeAnExteriorFocusRing() {
        let action = ToolActionButton("复制", symbol: "doc.on.doc", style: .secondary) {}
        let sidebar = SidebarLabelButton(.tool)
        let titlebar = TitlebarButton(symbol: "gearshape", size: 14)

        for button in [action, sidebar, titlebar] {
            button.frame = NSRect(x: 0, y: 0, width: 120, height: 32)
            #expect(button.focusRingType == .exterior)
            #expect(button.focusRingMaskBounds == button.bounds)
            #expect(button.focusRingMaskBounds.width > 0)
            #expect(button.focusRingMaskBounds.height > 0)
        }
    }

    @Test(arguments: ["暂无记录", "暂无收藏", "打开工具后会显示在这里。", "等待输入", "选择文件后生成", "源文件不会被修改"])
    func singleLineLabelReservesCellWidthAfterTextChanges(_ text: String) throws {
        let label = NSTextField.toolLabel("", font: ToolFonts.bodyMedium())
        label.stringValue = text
        let cell = try #require(label.cell)
        #expect(label.intrinsicContentSize.width >= cell.cellSize.width)
    }

    @Test func labelFittingSizeIncludesCellPadding() throws {
        let label = NSTextField.toolLabel("工作台", font: .systemFont(ofSize: 20, weight: .semibold))
        let cellWidth = try #require(label.cell?.cellSize.width)
        #expect(label.toolFittingSize.width >= cellWidth)
        #expect(label.toolFittingSize.height >= label.intrinsicContentSize.height)
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
