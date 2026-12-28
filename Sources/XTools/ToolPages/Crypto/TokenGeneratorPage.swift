import XToolsCore
import AppKit

@MainActor
final class TokenGeneratorToolWorkspaceModel: ObservableModel {
    let objectWillChange = ChangeSignal()
    static let key = ToolWorkspaceKey<TokenGeneratorToolWorkspaceModel>(toolID: GeneratorHubWorkspaceModel.toolID, slot: "token") { preferences in
        TokenGeneratorToolWorkspaceModel(preferences: preferences)
    }

    @ObservedState var mode: TokenGenerationMode {
        didSet { preferences.set(mode, for: SensitiveToolPreferenceKeys.tokenMode) }
    }
    @ObservedState var length: Int {
        didSet { preferences.set(length, for: SensitiveToolPreferenceKeys.tokenLength) }
    }
    @ObservedState var lower: Bool {
        didSet { preferences.set(lower, for: SensitiveToolPreferenceKeys.tokenLowercaseEnabled) }
    }
    @ObservedState var upper: Bool {
        didSet { preferences.set(upper, for: SensitiveToolPreferenceKeys.tokenUppercaseEnabled) }
    }
    @ObservedState var numbers: Bool {
        didSet { preferences.set(numbers, for: SensitiveToolPreferenceKeys.tokenNumbersEnabled) }
    }
    @ObservedState var symbols: Bool {
        didSet { preferences.set(symbols, for: SensitiveToolPreferenceKeys.tokenSymbolsEnabled) }
    }
    @ObservedState var quantity: Int {
        didSet { preferences.set(quantity, for: SensitiveToolPreferenceKeys.tokenQuantity) }
    }
    @ObservedState private(set) var tokens: [String] = []
    @ObservedState private(set) var hasAttemptedGeneration = false
    @ObservedState private(set) var error: String?

    var options: TokenGenerator.Options {
        switch mode {
        case .base64URL:
            return .base64URL(byteCount: length, quantity: quantity)
        case .hex:
            return .hex(byteCount: length, quantity: quantity)
        case .characterSet:
            return .characterSet(
                length: length,
                quantity: quantity,
                lower: lower,
                upper: upper,
                numbers: numbers,
                symbols: symbols
            )
        }
    }

    private let preferences: ToolPreferenceStore

    init(preferences: ToolPreferenceStore) {
        self.preferences = preferences
        mode = preferences.value(for: SensitiveToolPreferenceKeys.tokenMode)
        length = preferences.value(for: SensitiveToolPreferenceKeys.tokenLength)
        quantity = preferences.value(for: SensitiveToolPreferenceKeys.tokenQuantity)
        lower = preferences.value(for: SensitiveToolPreferenceKeys.tokenLowercaseEnabled)
        upper = preferences.value(for: SensitiveToolPreferenceKeys.tokenUppercaseEnabled)
        numbers = preferences.value(for: SensitiveToolPreferenceKeys.tokenNumbersEnabled)
        symbols = preferences.value(for: SensitiveToolPreferenceKeys.tokenSymbolsEnabled)

        if !lower && !upper && !numbers && !symbols {
            lower = true
            upper = true
            numbers = true
            symbols = false
            persistCharacterRecipe()
        }
    }

    func generate() {
        hasAttemptedGeneration = true
        let outcome = TokenGenerator.generate(options)
        switch outcome {
        case .produced(let values):
            error = nil
            tokens = values
        case .failed(let failure):
            tokens = []
            error = failure.errorDescription
        }
    }

    private func persistCharacterRecipe() {
        preferences.set(lower, for: SensitiveToolPreferenceKeys.tokenLowercaseEnabled)
        preferences.set(upper, for: SensitiveToolPreferenceKeys.tokenUppercaseEnabled)
        preferences.set(numbers, for: SensitiveToolPreferenceKeys.tokenNumbersEnabled)
        preferences.set(symbols, for: SensitiveToolPreferenceKeys.tokenSymbolsEnabled)
    }
}

final class IndexTokenGeneratorSegment: GeneratorSegment {
    init(model: TokenGeneratorToolWorkspaceModel, owner: ToolPageController) {
        super.init(owner: owner, segment: .token, needsInitialGeneration: !model.hasAttemptedGeneration,
                   generate: model.generate, values: { model.tokens }, error: { model.error })
        addChoices("格式", items: [
            (TokenGenerationMode.characterSet.rawValue, "字符集"),
            (TokenGenerationMode.base64URL.rawValue, "Base64url"),
            (TokenGenerationMode.hex.rawValue, "Hex")
        ], selected: model.mode.rawValue) { [weak self] raw in
            guard let mode = TokenGenerationMode(rawValue: raw), model.mode != mode else { return }
            model.mode = mode
            self?.showCharacterOptions(mode == .characterSet)
            self?.select(raw)
        }
        addLength(model.length, range: SensitiveToolPreferenceKeys.tokenLengthRange) { model.length = $0 }
        addQuantity(model.quantity, range: SensitiveToolPreferenceKeys.tokenQuantityRange) { model.quantity = $0 }
        addOption("a-z", value: model.lower) { model.lower = $0 }
        addOption("A-Z", value: model.upper) { model.upper = $0 }
        addOption("0-9", value: model.numbers) { model.numbers = $0 }
        addOption("符号", value: model.symbols) { model.symbols = $0 }
        showCharacterOptions(model.mode == .characterSet)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
