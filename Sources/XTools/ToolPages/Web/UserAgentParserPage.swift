import XToolsCore
import SwiftUI

@MainActor
final class UserAgentToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "useragent-parser"

    static let key = ToolWorkspaceKey<UserAgentToolWorkspaceModel>(toolID: toolID) { _ in
        UserAgentToolWorkspaceModel()
    }

    @Published var input = ""
    @Published private(set) var result: UserAgentParser.Result?
    @Published private(set) var error: String?

    var browser: String { result?.browser ?? "" }
    var browserVersion: String { result?.browserVersion ?? "" }
    var os: String { result?.os ?? "" }
    var osVersion: String { result?.osVersion ?? "" }
    var device: String { result?.device ?? "" }

    var hasAnyContent: Bool {
        !input.isEmpty
            || result != nil
            || error != nil
    }

    func clear() {
        input = ""
        result = nil
        error = nil
    }

    func parse() {
        error = nil
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmed.isEmpty else {
            result = nil
            return
        }

        guard let parsed = UserAgentParser.parse(trimmed) else {
            result = nil
            error = userAgentErrorMessage(for: UserAgentParser.validationIssue(trimmed))
            return
        }

        result = parsed
    }

    private func userAgentErrorMessage(for issue: UserAgentParser.ValidationIssue?) -> String {
        issue?.errorDescription ?? "User-Agent 结构无效。"
    }
}

struct IndexUserAgentParserPage: View {
    var body: some View {
        ToolWorkspaceHost(key: UserAgentToolWorkspaceModel.key) { workspace, _ in
            IndexUserAgentWorkspaceContent(workspace: workspace)
        }
    }
}

private struct IndexUserAgentWorkspaceContent: View {
    private struct ResultProjection {
        let browser: String
        let browserVersion: String
        let os: String
        let osVersion: String
        let device: String

        var updateID: [String] {
            [browser, browserVersion, os, osVersion, device]
        }
    }

    @ObservedObject var workspace: UserAgentToolWorkspaceModel

    private var resultProjection: ResultProjection? {
        guard !workspace.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let result = workspace.result else {
            return nil
        }

        return ResultProjection(
            browser: result.browser,
            browserVersion: result.browserVersion,
            os: result.os,
            osVersion: result.osVersion,
            device: result.device
        )
    }

    private var resultPresenceUpdateID: [String] {
        resultProjection?.updateID ?? []
    }

    var body: some View {
        IndexPage("User-Agent 解析", subtitle: "本地尽力识别浏览器、操作系统与设备类型，仅供调试，不用于能力判断或安全决策。", layout: .scroll) {
            IndexPanel("输入") {
                IndexWorkspaceTextArea(
                    placeholder: "粘贴 User-Agent 字符串…",
                    text: $workspace.input,
                    minHeight: 80,
                    workspaceSemantic: .longTextNaturalInput
                )
                    .onChange(of: workspace.input) { _, _ in parse() }
                    .indexWorkspaceDiagnostic(workspace.error)
            } accessory: {
                ToolButton(
                    "清空",
                    systemImage: IndexActionSymbol.clear,
                    role: .secondary,
                    size: .compact28,
                    isEnabled: workspace.hasAnyContent,
                    help: "清空",
                    action: workspace.clear
                )
            }

            IndexPanel("解析结果") {
                VStack(alignment: .leading, spacing: 12) {
                    IndexWorkspaceResultSurface {
                        IndexResultPresence(
                            value: resultProjection,
                            updateID: resultPresenceUpdateID
                        ) { result in
                            VStack(alignment: .leading, spacing: 16) {
                                IndexKVRow(key: "浏览器", value: result.browser, copyable: true, valueLineBreakMode: .byCharWrapping, valueMotion: .immediate)
                                IndexKVRow(key: "浏览器版本", value: result.browserVersion, copyable: true, valueLineBreakMode: .byCharWrapping, valueMotion: .immediate)
                                IndexKVRow(key: "操作系统", value: result.os, copyable: true, valueLineBreakMode: .byCharWrapping, valueMotion: .immediate)
                                IndexKVRow(key: "系统版本", value: result.osVersion, copyable: true, valueLineBreakMode: .byCharWrapping, valueMotion: .immediate)
                                IndexKVRow(key: "设备类型", value: result.device, copyable: true, valueLineBreakMode: .byCharWrapping, valueMotion: .immediate)
                            }
                            .padding(ToolMetrics.Spacing.sm)
                        } empty: {
                            IndexEmptyState(
                                title: workspace.error == nil ? IndexEmptyStateCopy.noParsedResult : "无法解析此 User-Agent",
                                systemImage: workspace.error == nil ? "globe" : "exclamationmark.triangle",
                                message: workspace.error ?? IndexEmptyStateCopy.autoShow("User-Agent"),
                                density: .list
                            )
                            .frame(minHeight: 70)
                        }
                    }
                }
            }
        }
    }

    private func parse() {
        workspace.parse()
    }
}
