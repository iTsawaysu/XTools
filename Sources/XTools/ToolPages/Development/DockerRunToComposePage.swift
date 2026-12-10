import XToolsCore
import AppKit
import Combine

@MainActor
final class DockerConversionToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "docker-run-to-docker-compose-converter"

    static let key = ToolWorkspaceKey<DockerConversionToolWorkspaceModel>(toolID: toolID) { preferences in
        DockerConversionToolWorkspaceModel(preferences: preferences)
    }

    private static let directionPreference = ToolPreferenceKey<Direction>.rawRepresentable(
        "tools.dockerConversion.direction.v1",
        default: .runToCompose
    )

    enum Direction: String, CaseIterable, Sendable {
        case runToCompose = "run-to-compose"
        case composeToRun = "compose-to-run"

        var id: String { rawValue }
        var label: String {
            switch self {
            case .runToCompose:
                return "Run → Compose"
            case .composeToRun:
                return "Compose → Run"
            }
        }
    }

    @Published var input = "" {
        didSet {
            guard !ExactUTF8Identity.isExactlyEqual(input, oldValue) else { return }
            execution.sourceDidChange()
        }
    }
    @Published var direction: Direction {
        didSet {
            guard direction != oldValue else { return }
            execution.sourceDidChange()
            preferences.set(direction, for: Self.directionPreference)
        }
    }

    let execution = IndexFormatExecutionSession()
    private let preferences: ToolPreferenceStore

    var output: String { execution.binding.output }
    var error: String? { execution.binding.error }
    var warning: String? { execution.binding.warning }

    init(preferences: ToolPreferenceStore = ToolPreferenceStore(defaults: .standard)) {
        self.preferences = preferences
        direction = preferences.value(for: Self.directionPreference)
    }

    func clear() {
        execution.invalidate()
        input = ""
    }
}

final class DockerPageController: ToolPageController {
    private let content: IndexDockerWorkspaceContent
    private lazy var workbench = content.makeWorkbench(owner: self)

    init(workspace: DockerConversionToolWorkspaceModel) {
        content = IndexDockerWorkspaceContent(workspace: workspace)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var initialFocus: NSView? { workbench.initialFocus }

    override func loadView() {
        let page = ToolPageView("Docker Run ↔ Compose", subtitle: "docker run 命令与 Compose YAML 双向转换。",
                                semantic: .structuredEditorTransform)
        page.addSection(workbench)
        view = page
        workbench.setLive(entryGeneration > 0)
    }

    override func setEntryGeneration(_ generation: Int) {
        super.setEntryGeneration(generation)
        if isViewLoaded { workbench.setLive(generation > 0) }
    }
}

@MainActor
struct IndexDockerWorkspaceContent {
    nonisolated private static let maxInputCharacters = 200_000
    let workspace: DockerConversionToolWorkspaceModel
    private var execution: IndexFormatExecutionSession { workspace.execution }

    func makeWorkbench(owner: ToolPageController) -> IndexFormatWorkbench {
        typealias Direction = DockerConversionToolWorkspaceModel.Direction
        let options = NumberConversionOptions(items: Direction.allCases.map { ($0.id, $0.label) },
                                              compact: true, accessibilityLabel: "转换方向") { id in
            guard let direction = Direction(rawValue: id) else { return }
            workspace.direction = direction
            if !execution.binding.output.isEmpty { convert() }
        }
        let bench = IndexFormatWorkbench(
            owner: owner, inputPlaceholder: inputPlaceholder, action: .convert, leadingControls: [options],
            onEdit: { workspace.input = $0 }, onFormat: convert, onClear: workspace.clear
        )
        bench.bind(execution) { workbench in
            options.select(workspace.direction.id, reduceMotion: workbench.reduceMotion)
            workbench.editor.setPlaceholder(inputPlaceholder)
            workbench.display(input: workspace.input, execution: execution,
                              syntax: workspace.direction == .runToCompose ? .yaml : nil)
        }
        return bench
    }

    private var inputPlaceholder: String {
        switch workspace.direction {
        case .runToCompose:
            return "docker run -d -p 8080:80 -e ENV=prod --name web nginx:latest"
        case .composeToRun:
            return "services:\n  web:\n    image: nginx:latest\n    ports:\n      - 8080:80"
        }
    }

    private func convert() {
        guard !workspace.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            execution.invalidate()
            return
        }

        let snapshot = Snapshot(input: workspace.input, direction: workspace.direction)
        execution.schedule(snapshot: snapshot, delay: .zero) { snapshot in
            Self.binding(for: snapshot)
        }
    }

    struct Snapshot: Sendable {
        let input: String
        let direction: DockerConversionToolWorkspaceModel.Direction
    }

    nonisolated static func binding(for snapshot: Snapshot) -> FormatBinding {
        let trimmed = snapshot.input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return FormatBinding()
        }

        guard trimmed.count <= maxInputCharacters else {
            return FormatBinding(
                error: DockerRunToDockerComposeDiagnostics.inputTooLongMessage(
                    maxCharacters: maxInputCharacters
                )
            )
        }

        switch snapshot.direction {
        case .runToCompose:
            return runToComposeBinding(trimmed)
        case .composeToRun:
            return composeToRunBinding(trimmed)
        }
    }

    nonisolated private static func runToComposeBinding(_ input: String) -> FormatBinding {
        do {
            let result = try DockerRunToDockerComposeService.convert(input)
            let warningText = DockerRunToDockerComposeDiagnostics.warningMessage(for: result.warnings)
            let errorText = result.yaml.isEmpty
                ? DockerRunToDockerComposeDiagnostics.emptyOutputMessage
                : nil
            let diagnostic: FormatDiagnostic?
            if let errorText {
                diagnostic = FormatDiagnostic(
                    formatName: "Docker 转换",
                    message: errorText,
                    suggestion: "检查命令是否包含有效的容器参数和镜像名称。"
                )
            } else if let warningText {
                diagnostic = FormatDiagnostic(
                    formatName: "Docker 转换",
                    message: warningText,
                    suggestion: "部分命令行参数未能转换，请检查原命令与生成的 Compose 配置。",
                    details: DockerRunToDockerComposeDiagnostics.warningDetails(for: result.warnings)
                )
            } else {
                diagnostic = nil
            }
            return FormatBinding(
                output: result.yaml,
                error: errorText,
                warning: warningText,
                diagnostic: diagnostic
            )
        } catch let error as DockerRunToDockerComposeError {
            let msg = error.errorDescription ?? "无法转换 docker run 命令。"
            let suggestion: String
            if case .unresolvedShellExpression = error {
                suggestion = "使用明确的参数值；字面美元可用单引号或反斜杠保护，转换器不会执行 Shell。"
            } else {
                suggestion = "确认输入以 docker run 开头，且镜像名与参数格式正确。"
            }
            let diagnostic = FormatDiagnostic(
                formatName: "Docker 转换",
                message: msg,
                suggestion: suggestion
            )
            return FormatBinding(error: msg, diagnostic: diagnostic)
        } catch {
            let msg = DockerRunToDockerComposeDiagnostics.fallbackErrorMessage
            let diagnostic = FormatDiagnostic(
                formatName: "Docker 转换",
                message: msg,
                suggestion: "检查命令格式，必须以 docker run 开头并指定镜像。"
            )
            return FormatBinding(error: msg, diagnostic: diagnostic)
        }
    }

    nonisolated private static func composeToRunBinding(_ input: String) -> FormatBinding {
        do {
            let result = try DockerComposeToRunService.convert(input)
            let body = result.commands
                .map { "# 服务命令\n\($0)" }
                .joined(separator: "\n\n")
            let warningText = DockerComposeToRunDiagnostics.warningMessage(for: result.warnings)
            let diagnostic: FormatDiagnostic?
            if let warningText {
                diagnostic = FormatDiagnostic(
                    formatName: "Compose 转换",
                    message: warningText,
                    suggestion: "部分 Compose 声明在单一 docker run 中无法直接表达，请在命令生成后检查网络与存储卷配置。",
                    details: result.warningDetails
                )
            } else {
                diagnostic = nil
            }
            return FormatBinding(
                output: body,
                error: nil,
                warning: warningText,
                diagnostic: diagnostic
            )
        } catch let error as DockerComposeToRunError {
            // 细化诊断优先：invalidYAML 现在携带行列与针对性建议。
            let diagnostic = DockerComposeToRunDiagnostics.diagnostic(for: error)
            return FormatBinding(error: diagnostic.workspaceMessage, diagnostic: diagnostic)
        } catch let error as any FormatDiagnosticProviding {
            let diagnostic = error.diagnostic
            return FormatBinding(error: diagnostic.workspaceMessage, diagnostic: diagnostic)
        } catch {
            let msg = "docker-compose YAML 格式无效。"
            let diagnostic = FormatDiagnostic(
                formatName: "Compose 转换",
                message: msg,
                suggestion: "确认输入符合标准 Docker Compose YAML 语法规范。"
            )
            return FormatBinding(error: msg, diagnostic: diagnostic)
        }
    }
}
