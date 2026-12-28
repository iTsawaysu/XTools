import XToolsCore
import AppKit

@MainActor
final class UUIDGeneratorToolWorkspaceModel: ObservableModel {
    let objectWillChange = ChangeSignal()
    static let key = ToolWorkspaceKey<UUIDGeneratorToolWorkspaceModel>(toolID: GeneratorHubWorkspaceModel.toolID, slot: "uuid") { preferences in
        UUIDGeneratorToolWorkspaceModel(preferences: preferences)
    }

    @ObservedState var version: UUIDGenerationVersion {
        didSet { preferences.set(version, for: SensitiveToolPreferenceKeys.uuidVersion) }
    }
    @ObservedState var quantity: Int {
        didSet { preferences.set(quantity, for: SensitiveToolPreferenceKeys.uuidQuantity) }
    }
    @ObservedState private(set) var values: [String] = []
    @ObservedState private(set) var error: String?
    @ObservedState private(set) var lastGeneratedAt: Date?

    private let preferences: ToolPreferenceStore
    private var generator: UUIDGenerator

    init(preferences: ToolPreferenceStore) {
        self.preferences = preferences
        version = preferences.value(for: SensitiveToolPreferenceKeys.uuidVersion)
        quantity = preferences.value(for: SensitiveToolPreferenceKeys.uuidQuantity)
        generator = UUIDGenerator()
    }

    func generate() {
        do {
            values = try generator.generate(version, quantity: quantity)
            error = nil
        } catch let failure as UUIDGenerator.Failure {
            values = []
            error = failure.errorDescription
        } catch {
            values = []
            self.error = UUIDGenerator.Failure.randomSourceUnavailable.errorDescription
        }
        lastGeneratedAt = Date()
    }
}

final class IndexUUIDGeneratorSegment: GeneratorSegment {
    init(model: UUIDGeneratorToolWorkspaceModel, owner: ToolPageController) {
        super.init(owner: owner, segment: .uuid, needsInitialGeneration: model.values.isEmpty,
                   generate: model.generate, values: { model.values }, error: { IndexEmptyStateCopy.noResults })
        addQuantity(model.quantity, range: SensitiveToolPreferenceKeys.uuidQuantityRange) { model.quantity = $0 }
        addChoices("版本", items: [("v4", "v4"), ("v7", "v7")], selected: model.version.rawValue) { [weak self] raw in
            guard let version = UUIDGenerationVersion(rawValue: raw), version != model.version else { return }
            model.version = version
            self?.select(raw)
        }
        let time = NSTextField.toolLabel("", font: ToolFonts.caption(), color: ToolPalette.textTertiary)
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        model.$lastGeneratedAt.compactMap { $0 }.sink { date in
            time.stringValue = "上次生成 " + formatter.string(from: date)
        }.store(in: &observations)
        timestamp = time
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
