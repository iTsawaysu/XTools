import Foundation
import XToolsCore

@MainActor
enum SensitiveToolPreferenceKeys {
    static let obfuscatorKeepFirstRange = 0...20
    static let obfuscatorKeepLastRange = 0...20
    static let tokenLengthRange = 1...512
    static let tokenQuantityRange = 1...20
    static let uuidQuantityRange = 1...32
    static let passwordLengthRange = 8...128
    static let passwordQuantityRange = 1...20

    static let hashDigestEncoding = ToolPreferenceKey<DigestEncoding.Mode>.rawRepresentable(
        "tools.hashText.digestEncoding.v1",
        default: .hex
    )

    static let obfuscatorKeepFirst = ToolPreferenceKey<Int>.integer(
        "tools.stringObfuscator.keepFirst.v1",
        default: 4,
        range: obfuscatorKeepFirstRange,
        outOfRangePolicy: .useDefault
    )
    static let obfuscatorKeepLast = ToolPreferenceKey<Int>.integer(
        "tools.stringObfuscator.keepLast.v1",
        default: 4,
        range: obfuscatorKeepLastRange,
        outOfRangePolicy: .useDefault
    )
    static let obfuscatorKeepSpaces = ToolPreferenceKey<Bool>.bool(
        "tools.stringObfuscator.keepSpaces.v1",
        default: true
    )
    static let obfuscatorReplacementCharacter = ToolPreferenceKey<String>.string(
        "tools.stringObfuscator.replacementCharacter.v1",
        default: "*"
    )

    static let tokenLength = ToolPreferenceKey<Int>.integer(
        "tools.tokenGenerator.length.v1",
        default: 32,
        range: tokenLengthRange,
        outOfRangePolicy: .useDefault
    )
    static let tokenMode = ToolPreferenceKey<TokenGenerationMode>.rawRepresentable(
        "tools.tokenGenerator.mode.v1",
        default: .characterSet
    )
    static let tokenQuantity = ToolPreferenceKey<Int>.integer(
        "tools.tokenGenerator.quantity.v1",
        default: 1,
        range: tokenQuantityRange,
        outOfRangePolicy: .useDefault
    )
    static let tokenLowercaseEnabled = ToolPreferenceKey<Bool>.bool(
        "tools.tokenGenerator.lowercaseEnabled.v1",
        default: true
    )
    static let tokenUppercaseEnabled = ToolPreferenceKey<Bool>.bool(
        "tools.tokenGenerator.uppercaseEnabled.v1",
        default: true
    )
    static let tokenNumbersEnabled = ToolPreferenceKey<Bool>.bool(
        "tools.tokenGenerator.numbersEnabled.v1",
        default: true
    )
    static let tokenSymbolsEnabled = ToolPreferenceKey<Bool>.bool(
        "tools.tokenGenerator.symbolsEnabled.v1",
        default: false
    )

    static let uuidQuantity = ToolPreferenceKey<Int>.integer(
        "tools.uuidGenerator.quantity.v1",
        default: 8,
        range: uuidQuantityRange,
        outOfRangePolicy: .useDefault
    )
    static let uuidVersion = ToolPreferenceKey<UUIDGenerationVersion>.rawRepresentable(
        "tools.uuidGenerator.version.v1",
        default: .v4
    )

    static let passwordLength = ToolPreferenceKey<Int>.integer(
        "tools.passwordGenerator.length.v1",
        default: 16,
        range: passwordLengthRange,
        outOfRangePolicy: .useDefault
    )
    static let passwordQuantity = ToolPreferenceKey<Int>.integer(
        "tools.passwordGenerator.quantity.v1",
        default: 5,
        range: passwordQuantityRange,
        outOfRangePolicy: .useDefault
    )
    static let passwordLowercaseEnabled = ToolPreferenceKey<Bool>.bool(
        "tools.passwordGenerator.lowercaseEnabled.v1",
        default: true
    )
    static let passwordUppercaseEnabled = ToolPreferenceKey<Bool>.bool(
        "tools.passwordGenerator.uppercaseEnabled.v1",
        default: true
    )
    static let passwordNumbersEnabled = ToolPreferenceKey<Bool>.bool(
        "tools.passwordGenerator.numbersEnabled.v1",
        default: true
    )
    static let passwordSymbolsEnabled = ToolPreferenceKey<Bool>.bool(
        "tools.passwordGenerator.symbolsEnabled.v1",
        default: false
    )
    static let passwordExcludeAmbiguous = ToolPreferenceKey<Bool>.bool(
        "tools.passwordGenerator.excludeAmbiguous.v1",
        default: true
    )

}
