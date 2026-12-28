import XToolsCore
import AppKit

@MainActor
final class PasswordGeneratorToolWorkspaceModel: ObservableModel {
    let objectWillChange = ChangeSignal()
    struct GeneratedPassword {
        let value: String
    }

    static let key = ToolWorkspaceKey<PasswordGeneratorToolWorkspaceModel>(toolID: GeneratorHubWorkspaceModel.toolID, slot: "password") { preferences in
        PasswordGeneratorToolWorkspaceModel(preferences: preferences)
    }

    @ObservedState var length: Int {
        didSet { preferences.set(length, for: SensitiveToolPreferenceKeys.passwordLength) }
    }
    @ObservedState var lower: Bool {
        didSet { preferences.set(lower, for: SensitiveToolPreferenceKeys.passwordLowercaseEnabled) }
    }
    @ObservedState var upper: Bool {
        didSet { preferences.set(upper, for: SensitiveToolPreferenceKeys.passwordUppercaseEnabled) }
    }
    @ObservedState var numbers: Bool {
        didSet { preferences.set(numbers, for: SensitiveToolPreferenceKeys.passwordNumbersEnabled) }
    }
    @ObservedState var symbols: Bool {
        didSet { preferences.set(symbols, for: SensitiveToolPreferenceKeys.passwordSymbolsEnabled) }
    }
    @ObservedState var excludeAmbiguous: Bool {
        didSet { preferences.set(excludeAmbiguous, for: SensitiveToolPreferenceKeys.passwordExcludeAmbiguous) }
    }
    @ObservedState var quantity: Int {
        didSet { preferences.set(quantity, for: SensitiveToolPreferenceKeys.passwordQuantity) }
    }
    @ObservedState private(set) var passwords: [GeneratedPassword] = []
    @ObservedState private(set) var hasAttemptedGeneration = false
    @ObservedState private(set) var error: String?

    private let preferences: ToolPreferenceStore

    init(preferences: ToolPreferenceStore) {
        self.preferences = preferences
        length = preferences.value(for: SensitiveToolPreferenceKeys.passwordLength)
        quantity = preferences.value(for: SensitiveToolPreferenceKeys.passwordQuantity)
        lower = preferences.value(for: SensitiveToolPreferenceKeys.passwordLowercaseEnabled)
        upper = preferences.value(for: SensitiveToolPreferenceKeys.passwordUppercaseEnabled)
        numbers = preferences.value(for: SensitiveToolPreferenceKeys.passwordNumbersEnabled)
        symbols = preferences.value(for: SensitiveToolPreferenceKeys.passwordSymbolsEnabled)
        excludeAmbiguous = preferences.value(for: SensitiveToolPreferenceKeys.passwordExcludeAmbiguous)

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
        let outcome = PasswordGenerator.generate(
            PasswordGenerator.Options(
                length: length,
                quantity: quantity,
                lower: lower,
                upper: upper,
                numbers: numbers,
                symbols: symbols,
                excludeAmbiguous: excludeAmbiguous
            )
        )
        switch outcome {
        case .produced(let values):
            error = nil
            passwords = values.map { item in
                GeneratedPassword(value: item)
            }
        case .failed(let failure):
            passwords = []
            error = failure.errorDescription
        }
    }

    private func persistCharacterRecipe() {
        preferences.set(lower, for: SensitiveToolPreferenceKeys.passwordLowercaseEnabled)
        preferences.set(upper, for: SensitiveToolPreferenceKeys.passwordUppercaseEnabled)
        preferences.set(numbers, for: SensitiveToolPreferenceKeys.passwordNumbersEnabled)
        preferences.set(symbols, for: SensitiveToolPreferenceKeys.passwordSymbolsEnabled)
    }
}

final class IndexPasswordGeneratorSegment: GeneratorSegment {
    init(model: PasswordGeneratorToolWorkspaceModel, owner: ToolPageController) {
        super.init(owner: owner, segment: .password, needsInitialGeneration: !model.hasAttemptedGeneration,
                   generate: model.generate, values: { model.passwords.map(\.value) }, error: { model.error })
        addLength(model.length, range: SensitiveToolPreferenceKeys.passwordLengthRange) { model.length = $0 }
        addQuantity(model.quantity, range: SensitiveToolPreferenceKeys.passwordQuantityRange) { model.quantity = $0 }
        addOption("a-z", value: model.lower) { model.lower = $0 }
        addOption("A-Z", value: model.upper) { model.upper = $0 }
        addOption("0-9", value: model.numbers) { model.numbers = $0 }
        addOption("符号", value: model.symbols) { model.symbols = $0 }
        addOption("排除易混淆", value: model.excludeAmbiguous) { model.excludeAmbiguous = $0 }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
