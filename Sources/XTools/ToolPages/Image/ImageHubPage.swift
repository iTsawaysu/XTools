import AppKit

@MainActor
final class ImageHubWorkspaceModel: ObservableModel {
    let objectWillChange = ChangeSignal()
    nonisolated static let toolID: ToolID = "image-tools"

    static let key = ToolWorkspaceKey<ImageHubWorkspaceModel>(toolID: toolID) { preferences in
        ImageHubWorkspaceModel(preferences: preferences)
    }
    private static let segmentPreference = ToolPreferenceKey<Segment>.rawRepresentable(
        "tools.image.segment.v1",
        default: .convert
    )

    enum Segment: String, CaseIterable, Sendable, HubSegmentIdentifier {
        case convert
        case compress
        case grayscale
        case watermark
        case favicon

        var label: String {
            switch self {
            case .convert: return "格式转换"
            case .compress: return "压缩"
            case .grayscale: return "灰度"
            case .watermark: return "水印"
            case .favicon: return "Favicon"
            }
        }

        var subtitle: String {
            switch self {
            case .convert: return "把图片另存为不同格式；不用于压缩体积。"
            case .compress: return "自动优化图片体积，可按偏好和尺寸限制调整输出。"
            case .grayscale: return "将彩色图片转为灰度图。"
            case .watermark: return "为图片添加黑色或白色文字水印，并保持原格式与尺寸。"
            case .favicon: return "上传图片，生成可直接放入站点根目录的五文件 Favicon 部署包。"
            }
        }
    }

    @ObservedState var segment: Segment {
        didSet {
            guard segment != oldValue else { return }
            preferences.set(segment, for: Self.segmentPreference)
        }
    }

    private let preferences: ToolPreferenceStore

    init(preferences: ToolPreferenceStore) {
        self.preferences = preferences
        segment = preferences.value(for: Self.segmentPreference)
    }
}

final class ImageHubPageController: ToolHubPageController<ImageHubWorkspaceModel.Segment> {
    private let repository: ToolWorkspaceRepository

    init(repository: ToolWorkspaceRepository) {
        self.repository = repository
        let model = repository.model(for: ImageHubWorkspaceModel.key)
        super.init(title: "图片处理", toolID: ImageHubWorkspaceModel.toolID, semantic: .imagePreviewStage,
                   selection: model.$segment, select: { model.segment = $0 })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func makeContent(for segment: ImageHubWorkspaceModel.Segment) -> ToolHubContent {
        switch segment {
        case .convert: ImageConverterContent(owner: self, workspace: repository.model(for: ImageConverterToolWorkspaceModel.key))
        case .compress: ImageCompressorContent(owner: self, workspace: repository.model(for: ImageCompressorToolWorkspaceModel.key))
        case .grayscale: ImageGrayscaleContent(owner: self, session: repository.model(for: ImageProcessedOutputSession.grayscaleWorkspaceKey))
        case .watermark: ImageWatermarkContent(owner: self, workspace: repository.model(for: ImageWatermarkToolWorkspaceModel.key))
        case .favicon: FaviconContent(owner: self, session: repository.model(for: FaviconOutputSetSession.workspaceKey))
        }
    }
}
