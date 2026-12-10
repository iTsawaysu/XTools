import AppKit
import Testing
@testable import XTools

struct DockerRunToComposePageSourceTests {
    @Test func warningDetailDoesNotExposeUnknownOptionValues() {
        let secret = "private-secret-value"
        let result = IndexDockerWorkspaceContent.binding(for: .init(
            input: "docker run --token=\(secret) alpine",
            direction: .runToCompose
        ))

        #expect(result.output.contains("image: alpine"))
        #expect(result.warning == "部分 Docker 选项无法转换。")
        #expect(result.diagnostic?.suggestion == "部分命令行参数未能转换，请检查原命令与生成的 Compose 配置。")
        #expect(result.diagnostic?.suggestion?.contains(secret) == false)
        #expect(result.diagnostic?.message.contains(secret) == false)
        #expect(result.diagnostic?.details.contains { $0.contains("--token") } == true)
        #expect(result.diagnostic?.details.allSatisfy { !$0.contains(secret) } == true)
    }

    @Test func dockerPageRoutesConversionWarningsAndTypedErrorsIntoWorkbenchDiagnostics() throws {
        let source = try String(
            contentsOfFile: "Sources/XTools/ToolPages/Development/DockerRunToComposePage.swift",
            encoding: .utf8
        )

        let workbench = try String(
            contentsOfFile: "Sources/XTools/ToolPages/Workbench/Text/IndexFormatWorkbench.swift",
            encoding: .utf8
        )
        #expect(source.contains("let workspace: DockerConversionToolWorkspaceModel"))
        #expect(source.contains("bench.bind(execution)"))
        #expect(source.contains("workbench.display(input: workspace.input, execution: execution"))
        #expect(source.contains("syntax: workspace.direction == .runToCompose ? .yaml : nil"))
        #expect(source.contains("DockerComposeToRunDiagnostics.diagnostic(for:"))
        #expect(workbench.contains("let binding = execution.binding"))
        #expect(workbench.contains("diagnostic: binding.error ?? binding.warning"))
        #expect(workbench.contains("diagnosticTone: binding.error == nil ? .warning : .error"))
        #expect(source.contains("DockerRunToDockerComposeError"))
        #expect(source.contains("DockerRunToDockerComposeDiagnostics.warningMessage(for: result.warnings)"))
        #expect(source.contains("DockerRunToDockerComposeDiagnostics.inputTooLongMessage"))
        #expect(source.contains("DockerRunToDockerComposeDiagnostics.emptyOutputMessage"))
        #expect(source.contains("DockerRunToDockerComposeDiagnostics.fallbackErrorMessage"))
        #expect(!source.contains("输入内容过长，已停止转换"))
        #expect(!source.contains("未生成 compose YAML"))
        #expect(!source.contains("无法转换这条 `docker run` 命令"))
        #expect(!source.contains("errorMessage = \"无效的 docker run 命令\""))
        #expect(!source.contains("catch {\n            output = \"\"\n            errorMessage = \"无效的 docker run 命令\"\n        }"))
    }

    @MainActor
    @Test func dockerNativePageDisplaysCurrentWarningAndErrorAndRejectsStaleCopy() async throws {
        let suite = "DockerWorkbench.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let workspace = ToolWorkspaceRepository(defaults: defaults).model(for: DockerConversionToolWorkspaceModel.key)
        let controller = DockerPageController(workspace: workspace)
        controller.reduceMotion = true
        let root = controller.view
        root.frame = NSRect(x: 0, y: 0, width: 800, height: 550)
        let window = NSWindow(contentRect: root.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = root
        controller.setEntryGeneration(1)
        defer { controller.setEntryGeneration(0); window.contentView = nil }
        root.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        let views = descendants(root)
        let buttons = views.compactMap { $0 as? ToolActionButton }
        let convert = try #require(buttons.first { $0.title == "转换" })
        let copy = try #require(buttons.first { $0.title == "复制" })
        let reverse = try #require(buttons.first { $0.title == "Compose → Run" })
        let input = try #require(controller.initialFocus as? NSTextView)
        let banner = try #require(views.compactMap { $0 as? IndexDiagnosticBanner }.first)
        let command = "docker run --token=fixture alpine"
        input.insertText(command, replacementRange: NSRange(location: 0, length: 0))
        try await waitUntil { convert.isEnabled && workspace.input == command }
        try #require(convert.accessibilityPerformPress())
        try await waitUntil { !banner.isHidden && copy.isEnabled && workspace.execution.isOutputFresh }
        #expect(workspace.output.contains("image: alpine"))
        #expect(banner.fill == ToolFeedbackTone.warning.nativeSoftFill)
        let summary = banner.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == workspace.warning }
        #expect(summary?.accessibilityLabel() == "警告：部分 Docker 选项无法转换。")
        let invalidCompose = "services:\n  web: ["
        input.insertText(invalidCompose, replacementRange: NSRange(location: 0, length: (command as NSString).length))
        try await waitUntil { banner.isHidden && !copy.isEnabled }
        #expect(!copy.accessibilityPerformPress())
        #expect(!workspace.execution.isOutputFresh)
        try #require(reverse.accessibilityPerformPress())
        try await waitUntil { !banner.isHidden && workspace.execution.isOutputFresh && workspace.error != nil }
        #expect(workspace.direction == .composeToRun)
        #expect(workspace.execution.diagnostic != nil)
        #expect(banner.fill == ToolFeedbackTone.error.nativeSoftFill)
        #expect(summary?.stringValue == workspace.error)
        #expect(!copy.isEnabled)
    }
}
