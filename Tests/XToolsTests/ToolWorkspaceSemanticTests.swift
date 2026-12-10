@testable import XTools
import AppKit
import Testing

struct ToolWorkspaceSemanticTests {
    /// 语义目录 → 坍缩后的四布尔行为契约（生产实际读取的维度）。
    @Test func semanticCatalogMatchesGlossaryBehaviorContracts() {
        assertContract(
            .unmigratedPageDefault,
            inputExpandsWithContent: false,
            outputScrollsInternally: true,
            wrapsLongTokensToAvailableWidth: true,
            usesNaturalHeightSurface: false
        )
        assertContract(
            .structuredOutputReading,
            inputExpandsWithContent: true,
            outputScrollsInternally: false,
            wrapsLongTokensToAvailableWidth: true,
            usesNaturalHeightSurface: false
        )
        assertContract(
            .structuredEditorTransform,
            inputExpandsWithContent: false,
            outputScrollsInternally: true,
            wrapsLongTokensToAvailableWidth: true,
            usesNaturalHeightSurface: false
        )
        assertContract(
            .copyTransformWorkspace,
            inputExpandsWithContent: false,
            outputScrollsInternally: true,
            wrapsLongTokensToAvailableWidth: true,
            usesNaturalHeightSurface: false
        )
        assertContract(
            .securityTransformWorkspace,
            inputExpandsWithContent: false,
            outputScrollsInternally: true,
            wrapsLongTokensToAvailableWidth: true,
            usesNaturalHeightSurface: false
        )
        assertContract(
            .fixedInputWorkspace,
            inputExpandsWithContent: false,
            outputScrollsInternally: false,
            wrapsLongTokensToAvailableWidth: true,
            usesNaturalHeightSurface: false
        )
        assertContract(
            .longTextNaturalInput,
            inputExpandsWithContent: true,
            outputScrollsInternally: false,
            wrapsLongTokensToAvailableWidth: true,
            usesNaturalHeightSurface: true
        )
        assertContract(
            .boundedLongTextInput,
            inputExpandsWithContent: false,
            outputScrollsInternally: false,
            wrapsLongTokensToAvailableWidth: true,
            usesNaturalHeightSurface: true
        )
        assertContract(
            .longSingleLineWrapping,
            inputExpandsWithContent: false,
            outputScrollsInternally: true,
            wrapsLongTokensToAvailableWidth: true,
            usesNaturalHeightSurface: false
        )
        assertContract(
            .naturalHeightShortResultPanel,
            inputExpandsWithContent: false,
            outputScrollsInternally: false,
            wrapsLongTokensToAvailableWidth: true,
            usesNaturalHeightSurface: true
        )
        assertContract(
            .imagePreviewStage,
            inputExpandsWithContent: false,
            outputScrollsInternally: false,
            wrapsLongTokensToAvailableWidth: false,
            usesNaturalHeightSurface: false
        )
        assertContract(
            .liveImagePreviewStage,
            inputExpandsWithContent: false,
            outputScrollsInternally: false,
            wrapsLongTokensToAvailableWidth: false,
            usesNaturalHeightSurface: false
        )
        assertContract(
            .queryListWorkspace,
            inputExpandsWithContent: false,
            outputScrollsInternally: true,
            wrapsLongTokensToAvailableWidth: true,
            usesNaturalHeightSurface: false
        )
        assertContract(
            .base64FileWorkspace,
            inputExpandsWithContent: false,
            outputScrollsInternally: false,
            wrapsLongTokensToAvailableWidth: true,
            usesNaturalHeightSurface: false
        )
        assertContract(
            .editableDiffWorkspace,
            inputExpandsWithContent: true,
            outputScrollsInternally: false,
            wrapsLongTokensToAvailableWidth: true,
            usesNaturalHeightSurface: false
        )
        assertContract(
            .regexResultWorkspace,
            inputExpandsWithContent: false,
            outputScrollsInternally: true,
            wrapsLongTokensToAvailableWidth: true,
            usesNaturalHeightSurface: false
        )
    }

    @Test func defaultSemanticProtectsUnmigratedPages() {
        let behavior = IndexWorkspaceSemantic.unmigratedPageDefault.behavior

        #expect(!behavior.inputExpandsWithContent)
        #expect(behavior.outputScrollsInternally)
        #expect(behavior.wrapsLongTokensToAvailableWidth)
        #expect(!behavior.usesNaturalHeightSurface)
    }

    @Test func defaultSemanticDoesNotAutoMigrateUnmigratedPagesToReadingBehavior() {
        let defaultBehavior = IndexWorkspaceSemantic.unmigratedPageDefault.behavior
        let readingBehavior = IndexWorkspaceSemantic.structuredOutputReading.behavior

        #expect(!defaultBehavior.inputExpandsWithContent)
        #expect(defaultBehavior.outputScrollsInternally)
        #expect(defaultBehavior.inputExpandsWithContent != readingBehavior.inputExpandsWithContent)
        #expect(defaultBehavior.outputScrollsInternally != readingBehavior.outputScrollsInternally)
    }

    @Test func structuredOutputReadingResolvesToPageLevelReadingContract() {
        let behavior = IndexWorkspaceSemantic.structuredOutputReading.behavior

        #expect(behavior.inputExpandsWithContent)
        #expect(!behavior.outputScrollsInternally)
        #expect(behavior.wrapsLongTokensToAvailableWidth)
        #expect(!behavior.usesNaturalHeightSurface)
    }

    @Test func copyTransformWorkspaceKeepsFixedInternalScrollingButWrapsLongTokens() {
        let behavior = IndexWorkspaceSemantic.copyTransformWorkspace.behavior

        #expect(!behavior.inputExpandsWithContent)
        #expect(behavior.outputScrollsInternally)
        #expect(behavior.wrapsLongTokensToAvailableWidth)
        #expect(!behavior.usesNaturalHeightSurface)
    }

    @Test func naturalHeightShortResultPanelUsesPageOuterNaturalHeightContract() {
        let behavior = IndexWorkspaceSemantic.naturalHeightShortResultPanel.behavior

        #expect(!behavior.inputExpandsWithContent)
        #expect(!behavior.outputScrollsInternally)
        #expect(behavior.wrapsLongTokensToAvailableWidth)
        #expect(behavior.usesNaturalHeightSurface)
    }

    @Test @MainActor func shortResultEntrypointsDefaultToNaturalHeightAndLongTokenWrapping() {
        let controller = ToolPageController(nibName: nil, bundle: nil)
        let cards = IndexShortResultCardList(
            owner: controller, items: [
                IndexResultCardItem(
                    id: "sha256",
                    label: "SHA256",
                    value: "very-long-token-without-natural-breaks"
                )
            ]
        )
        let kv = NumberConversionValue(key: "文件", owner: controller)
        kv.display(String(repeating: "very-long-token-without-natural-breaks", count: 8))
        #expect(kv.value.lineBreakMode == .byCharWrapping)
        #expect(kv.height(forWidth: 350) > kv.height(forWidth: 900))
        #expect(kv.value.enclosingScrollView == nil)
        #expect(cards.workspaceSemantic == .naturalHeightShortResultPanel)
        #expect(cards.height(for: 150) > cards.height(for: 900))
        #expect(!cards.workspaceSemantic.behavior.outputScrollsInternally)
        #expect(cards.workspaceSemantic.behavior.wrapsLongTokensToAvailableWidth)
    }

    @Test @MainActor func contentTextSurfacesWrapLongTokensByDefault() {
        let textArea = ToolTextEditor(placeholder: "输入", semantic: .structuredEditorTransform) { _ in }
        let outputSurface = IndexCodeViewerSurface(text: "very-long-token-without-natural-breaks", placeholder: "输出")
        let controller = ToolPageController(nibName: nil, bundle: nil)
        let value = "very-long-token-without-natural-breaks"
        let kv = NumberConversionValue(key: "值", owner: controller)
        kv.display(value)
        let scrollable = IndexGeneratedValueRowList(owner: controller, copyHelp: "复制", wrapsValues: true)
        scrollable.display([value], animate: false)
        let cards = IndexShortResultCardList(owner: controller, items: [.init(id: "value", label: "值", value: value)])
        func result(_ root: NSView) -> ToolResultLabel? {
            (root as? ToolResultLabel) ?? root.subviews.lazy.compactMap { result($0) }.first
        }

        #expect(textArea.textView.textContainer?.lineBreakMode == .byCharWrapping)
        #expect(outputSurface.lineBreakMode == .byCharWrapping)
        #expect(kv.value.lineBreakMode == .byCharWrapping)
        #expect(result(scrollable)?.lineBreakMode == .byCharWrapping)
        #expect(result(cards)?.lineBreakMode == .byCharWrapping)
        #expect(IndexWorkspaceSemantic.fixedInputWorkspace.behavior.wrapsLongTokensToAvailableWidth)
        #expect(IndexWorkspaceSemantic.queryListWorkspace.behavior.wrapsLongTokensToAvailableWidth)
    }

    @Test func inputGrowthRemainsTaskSemanticSpecificRatherThanControlTypeDefault() {
        let fixedInputSemantics: [IndexWorkspaceSemantic] = [
            .unmigratedPageDefault,
            .structuredEditorTransform,
            .copyTransformWorkspace,
            .securityTransformWorkspace,
            .fixedInputWorkspace,
            .boundedLongTextInput,
            .naturalHeightShortResultPanel,
            .imagePreviewStage,
            .liveImagePreviewStage,
            .queryListWorkspace,
            .base64FileWorkspace
        ]

        for semantic in fixedInputSemantics {
            #expect(!semantic.behavior.inputExpandsWithContent)
        }

        #expect(IndexWorkspaceSemantic.structuredOutputReading.behavior.inputExpandsWithContent)
        #expect(!IndexWorkspaceSemantic.structuredEditorTransform.behavior.inputExpandsWithContent)
        #expect(IndexWorkspaceSemantic.longTextNaturalInput.behavior.inputExpandsWithContent)
        #expect(!IndexWorkspaceSemantic.boundedLongTextInput.behavior.inputExpandsWithContent)
        #expect(IndexWorkspaceSemantic.editableDiffWorkspace.behavior.inputExpandsWithContent)
    }

    @Test func exceptionSemanticsStayDistinctFromReadingDefaults() {
        #expect(IndexWorkspaceSemantic.copyTransformWorkspace.behavior.outputScrollsInternally)
        #expect(IndexWorkspaceSemantic.securityTransformWorkspace.behavior.outputScrollsInternally)
        #expect(IndexWorkspaceSemantic.structuredEditorTransform.behavior.outputScrollsInternally)
        #expect(!IndexWorkspaceSemantic.structuredOutputReading.behavior.outputScrollsInternally)
        #expect(IndexWorkspaceSemantic.imagePreviewStage.behavior == .imageStageControlDefaults)
        #expect(!IndexWorkspaceSemantic.imagePreviewStage.behavior.wrapsLongTokensToAvailableWidth)
        #expect(IndexWorkspaceSemantic.liveImagePreviewStage.behavior == .imageStageControlDefaults)
        #expect(!IndexWorkspaceSemantic.liveImagePreviewStage.behavior.wrapsLongTokensToAvailableWidth)
        #expect(IndexWorkspaceSemantic.editableDiffWorkspace.behavior == IndexWorkspaceSemantic.structuredOutputReading.behavior)
    }

    @Test func exceptionSemanticsKeepTheirDistinctScrollAndFillOwners() {
        #expect(IndexWorkspaceSemantic.copyTransformWorkspace.behavior == .fixedHeightInternalScroll)
        #expect(IndexWorkspaceSemantic.securityTransformWorkspace.behavior == .fixedHeightInternalScroll)
        #expect(IndexWorkspaceSemantic.structuredEditorTransform.behavior == .fixedHeightInternalScroll)
        #expect(IndexWorkspaceSemantic.fixedInputWorkspace.behavior.outputScrollsInternally == false)
        #expect(IndexWorkspaceSemantic.fixedInputWorkspace.behavior.usesNaturalHeightSurface == false)
        #expect(IndexWorkspaceSemantic.queryListWorkspace.behavior.outputScrollsInternally)
        #expect(IndexWorkspaceSemantic.base64FileWorkspace.behavior == .fixedHeightPageScrolling)
        #expect(IndexWorkspaceSemantic.boundedLongTextInput.behavior.usesNaturalHeightSurface)
        #expect(IndexWorkspaceSemantic.naturalHeightShortResultPanel.behavior.usesNaturalHeightSurface)
        #expect(IndexWorkspaceSemantic.longTextNaturalInput.behavior == .naturalHeightPageScrolling)
        #expect(IndexWorkspaceSemantic.regexResultWorkspace.behavior == .fixedHeightInternalScroll)
    }

    @Test @MainActor func textConversionWorkbenchDefaultsToCopyTransformSemantic() {
        let controller = ToolPageController(nibName: nil, bundle: nil)
        let workbench = ToolTextConversionView(
            owner: controller, inputTitle: "输入", outputTitle: "输出", placeholder: "输入",
            onEdit: { _ in }, onClear: {}
        )
        #expect(workbench.workspaceSemantic == .copyTransformWorkspace)
        #expect(workbench.editor.textView.enclosingScrollView?.hasVerticalScroller == true)
        #expect(workbench.outputView.enclosingScrollView?.hasVerticalScroller == true)

        // 默认导出名由仍提供保存操作的格式化工作台使用。
        let saving = IndexFormatWorkbench(
            owner: controller, onEdit: { _ in }, onClear: {}, showsOutputSave: true
        )
        #expect(saving.outputFileName == "output.txt")
    }

    @Test @MainActor func jwtMixedSurfacesComposeDistinctWorkspaceSemantics() {
        let tokenInput = ToolTextEditor(placeholder: "粘贴 JWT（eyJ...）", semantic: .longTextNaturalInput) { _ in }
        let header = ToolTextOutput(placeholder: "解析后显示 Header", semantic: .structuredOutputReading, json: true)
        let payload = ToolTextOutput(placeholder: "解析后显示 Payload", semantic: .structuredOutputReading, json: true)
        let verification = JWTResultDetails()
        let longText = String(repeating: "claim\n", count: 90)
        tokenInput.display(longText)
        #expect(tokenInput.growsWithContent)
        #expect(tokenInput.naturalHeight(width: 480, minimum: 84) > 84)
        #expect(tokenInput.textView.enclosingScrollView?.hasVerticalScroller == false)
        for output in [header, payload] {
            output.display(longText)
            #expect(output.textView.enclosingScrollView?.hasVerticalScroller == false)
            #expect(output.naturalHeight(width: 480, minimum: 84) > 84)
        }
        verification.displayCheck(nil)
        #expect(verification.height(for: 480) > 0)
        #expect(verification.subviews.allSatisfy { !($0 is NSScrollView) })
    }

    @Test @MainActor func sharedTextConversionWorkbenchUsesStructuredEditorTransformSemantic() {
        let controller = ToolPageController(nibName: nil, bundle: nil)
        let workbench = ToolTextConversionView(
            owner: controller, inputTitle: "输入 SQL", outputTitle: "格式化结果",
            placeholder: "select * from users", semantic: .structuredEditorTransform,
            onEdit: { _ in }, onClear: {}
        )
        workbench.display(input: "select * from users", output: "SELECT\n  *\nFROM users", clearDisabled: false)
        #expect(workbench.editor.textView.string == "select * from users")
        #expect(workbench.outputView.string == "SELECT\n  *\nFROM users")
        #expect(workbench.workspaceSemantic == .structuredEditorTransform)
        #expect(workbench.workspaceSemantic.behavior == IndexWorkspaceSemantic.structuredEditorTransform.behavior)
        #expect(!workbench.workspaceSemantic.behavior.inputExpandsWithContent)
        #expect(workbench.workspaceSemantic.behavior.outputScrollsInternally)
    }

    @Test func workspaceResolutionOwnsPageShellForRepresentativeSemantics() {
        assertResolvedPageShell(.unmigratedPageDefault, layout: .fill, chrome: .standard)
        assertResolvedPageShell(.structuredEditorTransform, layout: .fill, chrome: .compactWorkspace)
        assertResolvedPageShell(.copyTransformWorkspace, layout: .fill, chrome: .compactWorkspace)
        assertResolvedPageShell(.securityTransformWorkspace, layout: .fill, chrome: .compactWorkspace)
        assertResolvedPageShell(.longSingleLineWrapping, layout: .fill, chrome: .compactWorkspace)
        assertResolvedPageShell(.fixedInputWorkspace, layout: .fill, chrome: .standard)
        assertResolvedPageShell(.boundedLongTextInput, layout: .scroll, chrome: .standard)
        assertResolvedPageShell(.base64FileWorkspace, layout: .fill, chrome: .compactWorkspace)
        assertResolvedPageShell(.imagePreviewStage, layout: .scroll, chrome: .standard)
        assertResolvedPageShell(.liveImagePreviewStage, layout: .fill, chrome: .standard)
        assertResolvedPageShell(.queryListWorkspace, layout: .fill, chrome: .standard)
    }

    @Test func workspaceResolutionOwnsTextAreaGrowth() {
        let fixedSemantics: [IndexWorkspaceSemantic] = [
            .unmigratedPageDefault,
            .structuredEditorTransform,
            .copyTransformWorkspace,
            .securityTransformWorkspace,
            .fixedInputWorkspace,
            .boundedLongTextInput,
            .base64FileWorkspace,
            .liveImagePreviewStage,
            .queryListWorkspace
        ]

        for semantic in fixedSemantics {
            #expect(!semantic.resolvedWorkspace.textArea.expandsWithContent)
        }

        #expect(IndexWorkspaceSemantic.structuredOutputReading.resolvedWorkspace.textArea.expandsWithContent)
        #expect(IndexWorkspaceSemantic.longTextNaturalInput.resolvedWorkspace.textArea.expandsWithContent)
    }

    @Test func boundedLongTextInputSelectsTextKit2ViewportWithoutMigratingNaturalInputs() {
        let bounded = IndexWorkspaceSemantic.boundedLongTextInput.resolvedWorkspace.textArea
        let base64File = IndexWorkspaceSemantic.base64FileWorkspace.resolvedWorkspace.textArea
        let natural = IndexWorkspaceSemantic.longTextNaturalInput.resolvedWorkspace.textArea

        #expect(bounded.renderingMode == .textKit2Viewport)
        #expect(!bounded.expandsWithContent)
        #expect(base64File.renderingMode == .textKit2Viewport)
        #expect(!base64File.expandsWithContent)
        #expect(natural.renderingMode == .measuredContent)
        #expect(natural.expandsWithContent)
    }

    @Test @MainActor func lowLevelTextAreaDoesNotInferNaturalGrowthFromMissingBounds() {
        let defaultTextArea = ToolTextEditor(placeholder: "输入", semantic: .unmigratedPageDefault) { _ in }
        let fillingTextArea = ToolTextEditor(placeholder: "输入", semantic: .copyTransformWorkspace) { _ in }
        let explicitNaturalTextArea = ToolTextEditor(placeholder: "输入", semantic: .longTextNaturalInput) { _ in }

        #expect(!defaultTextArea.growsWithContent)
        #expect(!fillingTextArea.growsWithContent)
        #expect(explicitNaturalTextArea.growsWithContent)
    }

    @Test @MainActor func indexPageArrivalScrollerSuppressorEnforcesAutomaticPolicyAndParkedHiding() {
        let cases: [(Int, Int, IndexPageArrivalScrollerSuppressor.Visibility)] = [
            (0, 0, .hidden), (0, 1, .hidden),
            (1, 0, .hidden), (1, 1, .automatic),
            (2, 1, .hidden), (2, 0, .hidden), (2, 2, .automatic)
        ]
        for (entry, settled, expected) in cases {
            #expect(IndexPageArrivalScrollerSuppressor.indicatorVisibility(
                entryGeneration: entry, settledGeneration: settled
            ) == expected)
        }
        #expect(IndexPageArrivalScrollerSuppressor.settleDelay >= ToolMotion.Duration.arrival)
    }

    private func assertContract(
        _ semantic: IndexWorkspaceSemantic,
        inputExpandsWithContent: Bool,
        outputScrollsInternally: Bool,
        wrapsLongTokensToAvailableWidth: Bool,
        usesNaturalHeightSurface: Bool,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let behavior = semantic.behavior

        #expect(behavior.inputExpandsWithContent == inputExpandsWithContent, sourceLocation: sourceLocation)
        #expect(behavior.outputScrollsInternally == outputScrollsInternally, sourceLocation: sourceLocation)
        #expect(behavior.wrapsLongTokensToAvailableWidth == wrapsLongTokensToAvailableWidth, sourceLocation: sourceLocation)
        #expect(behavior.usesNaturalHeightSurface == usesNaturalHeightSurface, sourceLocation: sourceLocation)
    }

    private func assertResolvedPageShell(
        _ semantic: IndexWorkspaceSemantic,
        layout: IndexPageLayout,
        chrome: IndexPageChrome,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let shell = semantic.resolvedWorkspace.pageShell

        #expect(shell.layout == layout, sourceLocation: sourceLocation)
        #expect(shell.chrome == chrome, sourceLocation: sourceLocation)
    }
}
