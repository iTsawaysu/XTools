import XToolsCore
import SwiftUI

@MainActor
final class HTMLToMarkdownToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "html-to-markdown"

    static let key = ToolWorkspaceKey<HTMLToMarkdownToolWorkspaceModel>(toolID: toolID) { preferences in
        HTMLToMarkdownToolWorkspaceModel(preferences: preferences)
    }

    let session = HTMLToMarkdownSession()

    /// Renders the Markdown output through the Clay preview theme; the
    /// monospaced source view stays one toggle away. Persisted per tool.
    @Published var showsRenderedPreview: Bool {
        didSet {
            guard showsRenderedPreview != oldValue else { return }
            preferences.set(showsRenderedPreview, for: TextDevelopmentToolPreferenceKeys.htmlMarkdownRenderedPreview)
        }
    }

    private let preferences: ToolPreferenceStore

    init(preferences: ToolPreferenceStore = ToolPreferenceStore(defaults: .standard)) {
        self.preferences = preferences
        showsRenderedPreview = preferences.value(for: TextDevelopmentToolPreferenceKeys.htmlMarkdownRenderedPreview)
    }
}

struct IndexHTMLToMarkdownPage: View {
    var body: some View {
        ToolWorkspaceHost(key: HTMLToMarkdownToolWorkspaceModel.key) { workspace, _ in
            IndexHTMLToMarkdownWorkspaceContent(
                workspace: workspace,
                session: workspace.session
            )
        }
    }
}

/// Prototype v3 body: the URL fetch rides the workbench toolbar's leading
/// control slot, conversion keeps its session-owned auto-run while typing,
/// and Markdown output keeps the native large-text surface with in-pane
/// processing state; the toolbar ends 清空 · 复制 · 保存 (no format action).
private struct IndexHTMLToMarkdownWorkspaceContent: View {
    @ObservedObject var workspace: HTMLToMarkdownToolWorkspaceModel
    @ObservedObject var session: HTMLToMarkdownSession

    var body: some View {
        IndexPage(
            "HTML → Markdown",
            subtitle: "粘贴 HTML 或获取 URL，转换为 Markdown。",
            workspaceSemantic: .structuredEditorTransform
        ) {
            VStack(spacing: ToolMetrics.Spacing.sm) {
                urlBar
                IndexFormatWorkbench<AnyView, EmptyView, AnyView>(
                inputTitle: "输入",
                outputTitle: "输出",
                input: inputBinding,
                output: session.markdown,
                inputPlaceholder: "<h1>标题</h1>\n<p>段落</p>",
                diagnostic: session.error ?? session.warning,
                diagnosticTone: session.error == nil ? .warning : .error,
                diagnosticDetail: session.diagnostic,
                outputLineNumbers: true,
                clearDisabled: !session.canClear,
                onClear: session.clear,
                outputPresentation: workspace.showsRenderedPreview ? .markdownPreview : .nativeReadOnlyText,
                outputProcessingText: session.processingText,
                showsOutputSave: true,
                outputFileName: "markdown-output.md",
                leadingControl: {
                    AnyView(
                        IndexOptionSwitch(
                            title: "仅提取正文",
                            style: .button,
                            isOn: Binding(
                                get: { session.extractArticleOnly },
                                set: { session.setExtractArticleOnly($0) }
                            )
                        )
                        .disabled(session.isURLProcessing)
                    )
                },
                outputControl: {
                    AnyView(
                        IndexSegmentedControl(
                            items: [("source", "源码"), ("preview", "预览")],
                            selection: Binding(
                                get: { workspace.showsRenderedPreview ? "preview" : "source" },
                                set: { workspace.showsRenderedPreview = $0 == "preview" }
                            ),
                            density: .compact
                        )
                        .fixedSize(horizontal: true, vertical: false)
                    )
                }
            )
            .environment(
                \.markdownPreviewAuthorizationGeneration,
                session.previewAuthorizationGeneration
            )
            .frame(maxHeight: .infinity)
            }
        }
    }

    private var urlBar: some View {
        HStack(spacing: 6) {
            urlInput
            fetchButton
                .fixedSize(horizontal: true, vertical: false)
            if session.isURLProcessing {
                ToolButton(
                    "停止",
                    systemImage: IndexActionSymbol.stop,
                    role: .secondary,
                    size: .compact28,
                    help: "停止解析网页",
                    accessibilityLabel: "停止解析网页",
                    action: { session.cancelURLFetch() }
                )
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .toolFieldSurface(height: nil)
    }

    private var urlInput: some View {
        HStack(spacing: 7) {
            Image(systemName: "link")
                .font(.system(size: ToolMetrics.IconSize.small))
                .foregroundStyle(ToolTheme.textTertiary)
                .accessibilityHidden(true)
            IndexTextInput(
                placeholder: "URL...",
                text: $session.urlText,
                height: ToolMetrics.ControlHeight.compact28,
                trailingInset: session.urlText.isEmpty ? 11 : 28,
                embedsFlat: true,
                onSubmit: session.fetchURL,
                onEscape: clearURL
            )
            .overlay(alignment: .trailing) {
                if !session.urlText.isEmpty && !session.isURLProcessing {
                    Button {
                        clearURL()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(ToolTypography.caption)
                            .foregroundStyle(ToolTheme.textTertiary)
                    }
                    .buttonStyle(IndexBareButtonStyle())
                    .padding(.trailing, 8)
                    .arrowCursorOnHover()
                    .indexTooltip("清空 URL (Esc)")
                    .accessibilityLabel("清空 URL 地址")
                }
            }
        }
        .disabled(session.isURLProcessing)
    }

    private func clearURL() {
        guard !session.urlText.isEmpty, !session.isURLProcessing else { return }
        session.urlText = ""
    }

    private var fetchButton: some View {
        ToolButton(
            session.isURLProcessing ? "正在解析…" : "获取",
            systemImage: "arrow.down.doc",
            role: .secondary,
            size: .compact28,
            state: session.isURLProcessing ? .busy : .idle,
            isEnabled: !fetchDisabled,
            help: session.isURLProcessing ? "正在解析网页" : "获取网页",
            accessibilityLabel: session.isURLProcessing ? "正在解析网页" : "获取网页",
            action: { session.fetchURL() }
        )
    }

    private var inputBinding: Binding<String> {
        Binding(
            get: { session.inputHTML },
            set: { session.userEditedHTML($0) }
        )
    }

    private var fetchDisabled: Bool {
        session.isURLProcessing
            || session.urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
