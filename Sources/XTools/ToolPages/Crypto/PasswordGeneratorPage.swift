import XToolsCore
import SwiftUI

@MainActor
final class PasswordGeneratorToolWorkspaceModel: ObservableObject {
    struct GeneratedPassword {
        let value: String
    }

    static let key = ToolWorkspaceKey<PasswordGeneratorToolWorkspaceModel>(toolID: GeneratorHubWorkspaceModel.toolID, slot: "password") { preferences in
        PasswordGeneratorToolWorkspaceModel(preferences: preferences)
    }

    @Published var length: Int {
        didSet { preferences.set(length, for: SensitiveToolPreferenceKeys.passwordLength) }
    }
    @Published var lower: Bool {
        didSet { preferences.set(lower, for: SensitiveToolPreferenceKeys.passwordLowercaseEnabled) }
    }
    @Published var upper: Bool {
        didSet { preferences.set(upper, for: SensitiveToolPreferenceKeys.passwordUppercaseEnabled) }
    }
    @Published var numbers: Bool {
        didSet { preferences.set(numbers, for: SensitiveToolPreferenceKeys.passwordNumbersEnabled) }
    }
    @Published var symbols: Bool {
        didSet { preferences.set(symbols, for: SensitiveToolPreferenceKeys.passwordSymbolsEnabled) }
    }
    @Published var excludeAmbiguous: Bool {
        didSet { preferences.set(excludeAmbiguous, for: SensitiveToolPreferenceKeys.passwordExcludeAmbiguous) }
    }
    @Published var quantity: Int {
        didSet { preferences.set(quantity, for: SensitiveToolPreferenceKeys.passwordQuantity) }
    }
    @Published private(set) var passwords: [GeneratedPassword] = []
    @Published private(set) var hasAttemptedGeneration = false
    @Published private(set) var error: String?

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

struct IndexPasswordGeneratorSegment: View {
    var body: some View {
        ToolWorkspaceHost(key: PasswordGeneratorToolWorkspaceModel.key) { workspace, _ in
            IndexPasswordGeneratorWorkspaceContent(workspace: workspace)
        }
    }
}

/// Prototype v3 generator body (UUID-style): one wrapping parameter card with
/// the recipe facts and generation actions, above wrapped password rows.
private struct IndexPasswordGeneratorWorkspaceContent: View {
    @Environment(\.toolPageEntryGeneration) private var entryGeneration
    @ObservedObject var workspace: PasswordGeneratorToolWorkspaceModel
    @State private var motionGeneration = 0

    var body: some View {
        VStack(spacing: ToolMetrics.Spacing.md) {
            parameterCard

            IndexGeneratedValueRowList(
                rows: passwordResultRows,
                emptyText: workspace.error ?? resultEmptyText,
                motionGeneration: motionGeneration,
                wrapsValues: true
            )
            .indexSurface(.card, fill: ToolTheme.panelBackground)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            if !workspace.hasAttemptedGeneration { generate() }
        }
    }

    private var parameterCard: some View {
        HStack(alignment: .top, spacing: ToolMetrics.Spacing.base) {
            IndexFlowLayout(spacing: ToolMetrics.Spacing.sm, lineSpacing: ToolMetrics.Spacing.sm) {
                IndexOptionLabel("长度")
                IndexNumberInput(value: $workspace.length, range: SensitiveToolPreferenceKeys.passwordLengthRange)
                    .onChange(of: workspace.length) { _, _ in generate() }

                IndexOptionLabel("数量")
                IndexStepperInput(value: $workspace.quantity, range: SensitiveToolPreferenceKeys.passwordQuantityRange)
                    .onChange(of: workspace.quantity) { _, _ in generate() }

                HStack(spacing: ToolMetrics.Spacing.md) {
                    IndexOptionSwitch(title: "a-z", isOn: $workspace.lower)
                        .onChange(of: workspace.lower) { _, _ in generate() }
                    IndexOptionSwitch(title: "A-Z", isOn: $workspace.upper)
                        .onChange(of: workspace.upper) { _, _ in generate() }
                    IndexOptionSwitch(title: "0-9", isOn: $workspace.numbers)
                        .onChange(of: workspace.numbers) { _, _ in generate() }
                    IndexOptionSwitch(title: "符号", isOn: $workspace.symbols)
                        .onChange(of: workspace.symbols) { _, _ in generate() }
                    IndexOptionSwitch(title: "排除易混淆", isOn: $workspace.excludeAmbiguous)
                        .onChange(of: workspace.excludeAmbiguous) { _, _ in generate() }
                }
                .fixedSize()
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            generationActions
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .indexSurface(.card, fill: ToolTheme.panelBackground)
    }

    private var generationActions: some View {
        HStack(spacing: 6) {
            ToolCopyButton(
                text: allPasswordsText,
                title: "全部复制",
                showsIcon: false,
                framed: true,
                successToast: ToolFeedbackCopy.copiedAll(noun: "密码")
            )

            ToolButton(
                "生成",
                role: .primary,
                size: .cta32,
                help: "生成密码（⌘↩）",
                keycap: "⌘↩",
                accessibilityLabel: "生成密码（⌘↩）",
                action: generate
            )
            .keyboardShortcut(entryGeneration > 0 ? KeyboardShortcut(.return, modifiers: .command) : nil)
        }
    }

    private var allPasswordsText: String {
        workspace.passwords.map(\.value).joined(separator: "\n")
    }

    private var resultEmptyText: String {
        workspace.hasAttemptedGeneration ? IndexEmptyStateCopy.noResults : IndexEmptyStateCopy.autoGenerate("字符集")
    }

    private var passwordResultRows: [IndexGeneratedValueRow] {
        workspace.passwords.enumerated().map { offset, password in
            IndexGeneratedValueRow(
                id: "slot-\(offset)",
                value: password.value,
                copyHelp: "复制此密码"
            )
        }
    }

    private func generate() {
        workspace.generate()
        motionGeneration += 1
    }
}
