@testable import XTools
import XToolsCore
import Foundation
import Testing

struct SensitiveValueSessionRetentionTests {
    @MainActor
    @Test func jwtAndBasicAuthSessionsSurvivePageRecreationWithinOneRepository() {
        let defaults = Self.defaults()
        let repository = ToolWorkspaceRepository(defaults: defaults)

        let jwt = repository.model(for: JWTToolWorkspaceModel.key)
        jwt.session.mode = .generate
        jwt.session.generateSecret = "0123456789abcdef0123456789abcdef"
        jwt.session.generatePayload = #"{"sub":"retained"}"#
        jwt.session.refreshGeneration()

        let basicAuth = repository.model(for: BasicAuthToolWorkspaceModel.key)
        basicAuth.session.username = "retained-user"
        basicAuth.session.password = "retained-password"
        basicAuth.session.parseInput = "Authorization: Basic dXNlcjpwYXNz"
        basicAuth.session.parse()

        let restoredJWT = repository.model(for: JWTToolWorkspaceModel.key)
        let restoredBasicAuth = repository.model(for: BasicAuthToolWorkspaceModel.key)

        #expect(restoredJWT === jwt)
        #expect(restoredJWT.session.generateSecret == "0123456789abcdef0123456789abcdef")
        #expect(restoredJWT.session.generatePayload == #"{"sub":"retained"}"#)
        #expect(!restoredJWT.session.generatedToken.isEmpty)
        #expect(restoredBasicAuth === basicAuth)
        #expect(restoredBasicAuth.session.username == "retained-user")
        #expect(restoredBasicAuth.session.password == "retained-password")
        #expect(restoredBasicAuth.session.parsedCredentials?.username == "user")
    }

    @MainActor
    @Test func newRepositoryStartsSensitiveSessionsFromProductDefaults() {
        let defaults = Self.defaults()
        let firstRepository = ToolWorkspaceRepository(defaults: defaults)
        let jwt = firstRepository.model(for: JWTToolWorkspaceModel.key)
        jwt.session.generateSecret = "must-not-persist"
        jwt.session.parseInput = "must-not-persist"
        jwt.session.parseSecret = "must-not-persist"

        let basicAuth = firstRepository.model(for: BasicAuthToolWorkspaceModel.key)
        basicAuth.session.username = "must-not-persist"
        basicAuth.session.password = "must-not-persist"
        basicAuth.session.parseInput = "must-not-persist"

        let relaunchedRepository = ToolWorkspaceRepository(defaults: defaults)
        let relaunchedJWT = relaunchedRepository.model(for: JWTToolWorkspaceModel.key)
        let relaunchedBasicAuth = relaunchedRepository.model(for: BasicAuthToolWorkspaceModel.key)

        #expect(relaunchedJWT !== jwt)
        #expect(relaunchedJWT.session.mode == .parse)
        #expect(relaunchedJWT.session.generateAlgorithm == .hs256)
        #expect(relaunchedJWT.session.generateSecret.isEmpty)
        #expect(relaunchedJWT.session.parseInput.isEmpty)
        #expect(relaunchedJWT.session.parseSecret.isEmpty)
        #expect(relaunchedJWT.session.generatedToken.isEmpty)
        #expect(relaunchedJWT.session.verificationResult == nil)

        #expect(relaunchedBasicAuth !== basicAuth)
        #expect(relaunchedBasicAuth.session.mode == .generate)
        #expect(relaunchedBasicAuth.session.username.isEmpty)
        #expect(relaunchedBasicAuth.session.password.isEmpty)
        #expect(relaunchedBasicAuth.session.parseInput.isEmpty)
        #expect(relaunchedBasicAuth.session.parsedCredentials == nil)
    }

    @MainActor
    @Test func explicitClearRemovesAllRetainedSensitiveDrafts() {
        let repository = ToolWorkspaceRepository(defaults: Self.defaults())
        let jwt = repository.model(for: JWTToolWorkspaceModel.key)
        jwt.session.generateSecret = "jwt-secret"
        jwt.session.parseInput = "jwt-input"
        jwt.session.parseSecret = "parse-secret"
        jwt.session.clearAll()

        #expect(jwt.session.generateSecret.isEmpty)
        #expect(jwt.session.parseInput.isEmpty)
        #expect(jwt.session.parseSecret.isEmpty)
        #expect(jwt.session.generatedToken.isEmpty)
        #expect(jwt.session.verificationResult == nil)

        let basicAuth = repository.model(for: BasicAuthToolWorkspaceModel.key)
        basicAuth.session.username = "user"
        basicAuth.session.password = "password"
        basicAuth.session.parseInput = "Basic dXNlcjpwYXNz"
        basicAuth.session.parse()
        basicAuth.session.clearAll()

        #expect(basicAuth.session.username.isEmpty)
        #expect(basicAuth.session.password.isEmpty)
        #expect(basicAuth.session.parseInput.isEmpty)
        #expect(basicAuth.session.parsedCredentials == nil)
        #expect(basicAuth.session.parseError == nil)
    }

    @MainActor
    @Test func sensitiveDraftValuesNeverEnterUserDefaults() {
        let suiteName = "SensitiveDraftNoDiskTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let repository = ToolWorkspaceRepository(defaults: defaults)

        var forbiddenValues = [
            "jwt-secret-never-persist",
            "jwt-input-never-persist",
            "basic-password-never-persist",
            "plaintext-never-persist",
            "encryption-key-never-persist",
            "obfuscator-input-never-persist"
        ]

        let jwt = repository.model(for: JWTToolWorkspaceModel.key)
        jwt.session.generateSecret = forbiddenValues[0]
        jwt.session.parseInput = forbiddenValues[1]

        let basicAuth = repository.model(for: BasicAuthToolWorkspaceModel.key)
        basicAuth.session.password = forbiddenValues[2]

        let encryption = repository.model(for: TextEncryptionToolWorkspaceModel.key)
        encryption.input = forbiddenValues[3]
        encryption.password = forbiddenValues[4]

        let obfuscator = repository.model(for: StringObfuscatorToolWorkspaceModel.key)
        obfuscator.input = forbiddenValues[5]
        forbiddenValues.append(obfuscator.output)

        let domain = defaults.persistentDomain(forName: suiteName) ?? [:]
        #expect(domain.isEmpty)
        for value in domain.values {
            let description = String(describing: value)
            for forbidden in forbiddenValues {
                #expect(!description.contains(forbidden))
            }
        }
    }

    private static func defaults() -> UserDefaults {
        let suiteName = "SensitiveValueSessionRetentionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}

struct CryptoTransformWorkspaceRetentionTests {
    @MainActor
    @Test func hashWorkContinuesInRetainedModelAndOnlyEncodingRelaunches() async throws {
        let defaults = Self.defaults()
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let hash = repository.model(for: HashTextToolWorkspaceModel.key)

        hash.encoding = .base64url
        hash.input = "retained hash input"

        let restoredBeforeCompletion = repository.model(for: HashTextToolWorkspaceModel.key)
        #expect(restoredBeforeCompletion === hash)
        #expect(restoredBeforeCompletion.input == "retained hash input")

        for _ in 0..<100 where restoredBeforeCompletion.digests.count != 8 {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(restoredBeforeCompletion.digests.count == 8)

        let relaunched = ToolWorkspaceRepository(defaults: defaults)
            .model(for: HashTextToolWorkspaceModel.key)
        #expect(relaunched !== hash)
        #expect(relaunched.encoding == .base64url)
        #expect(relaunched.input.isEmpty)
        #expect(relaunched.digests.isEmpty)
    }

    @MainActor
    @Test func textEncryptionRetainsWorkInMemoryButReturnsToSafeRelaunchDefaults() async throws {
        let defaults = Self.defaults()
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let encryption = repository.model(for: TextEncryptionToolWorkspaceModel.key)

        encryption.password = "session-only-key"
        encryption.input = "session-only-plaintext"
        encryption.run()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while encryption.output.isEmpty && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!encryption.output.isEmpty)

        let restored = repository.model(for: TextEncryptionToolWorkspaceModel.key)
        #expect(restored === encryption)
        #expect(restored.password == "session-only-key")
        #expect(restored.input == "session-only-plaintext")
        #expect(!restored.output.isEmpty)

        let relaunched = ToolWorkspaceRepository(defaults: defaults)
            .model(for: TextEncryptionToolWorkspaceModel.key)
        #expect(relaunched !== encryption)
        #expect(relaunched.mode == "enc")
        #expect(relaunched.algorithm == TextEncryptionService.Algorithm.aesGCM.rawValue)
        #expect(relaunched.password.isEmpty)
        #expect(relaunched.input.isEmpty)
        #expect(relaunched.output.isEmpty)
        #expect(relaunched.error == nil)
    }

    @MainActor
    @Test func textEncryptionClearRemovesRetainedSecretInputOutputAndDiagnostics() {
        let encryption = ToolWorkspaceRepository(defaults: Self.defaults())
            .model(for: TextEncryptionToolWorkspaceModel.key)
        encryption.password = "secret"
        encryption.input = "plaintext"
        encryption.error = "diagnostic"
        encryption.output = "ciphertext"

        encryption.clearSensitiveState()

        #expect(encryption.password.isEmpty)
        #expect(encryption.input.isEmpty)
        #expect(encryption.output.isEmpty)
        #expect(encryption.error == nil)
    }

    @MainActor
    @Test func stringObfuscatorKeepsWorkPerSessionAndOnlyValidatedRecipeAcrossRelaunch() {
        let defaults = Self.defaults()
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let obfuscator = repository.model(for: StringObfuscatorToolWorkspaceModel.key)

        obfuscator.keepFirst = 2
        obfuscator.keepLast = 1
        obfuscator.keepSpaces = false
        obfuscator.setReplacementCharacter("#")
        obfuscator.input = "sensitive draft"
        #expect(!obfuscator.output.isEmpty)

        let restored = repository.model(for: StringObfuscatorToolWorkspaceModel.key)
        #expect(restored === obfuscator)
        #expect(restored.input == "sensitive draft")
        #expect(!restored.output.isEmpty)

        let relaunched = ToolWorkspaceRepository(defaults: defaults)
            .model(for: StringObfuscatorToolWorkspaceModel.key)
        #expect(relaunched.keepFirst == 2)
        #expect(relaunched.keepLast == 1)
        #expect(relaunched.keepSpaces == false)
        #expect(relaunched.replacementChar == "#")
        #expect(relaunched.input.isEmpty)
        #expect(relaunched.output.isEmpty)
    }

    @MainActor
    @Test func hashEncodingReadsAndWritesEveryExistingRawPreference() {
        let defaults = Self.defaults()
        let key = "tools.hashText.digestEncoding.v1"
        let pristine = HashTextToolWorkspaceModel(preferences: ToolPreferenceStore(defaults: defaults))
        #expect(pristine.encoding == .hex)
        #expect(defaults.object(forKey: key) == nil)
        let examples: [(raw: String, mode: DigestEncoding.Mode)] = [
            ("hex", .hex), ("binary", .binary), ("base64", .base64), ("base64url", .base64url)
        ]
        for example in examples {
            defaults.set(example.raw, forKey: key)
            let workspace = HashTextToolWorkspaceModel(preferences: ToolPreferenceStore(defaults: defaults))
            #expect(workspace.encoding == example.mode)
            workspace.encoding = .hex
            workspace.encoding = example.mode
            #expect(defaults.string(forKey: key) == example.raw)
            let relaunched = HashTextToolWorkspaceModel(preferences: ToolPreferenceStore(defaults: defaults))
            #expect(relaunched.encoding == example.mode)
        }
    }

    @MainActor
    @Test func invalidHashAndObfuscatorPreferencesFallBackToCurrentDefaults() {
        let defaults = Self.defaults()
        defaults.set("future-encoding", forKey: SensitiveToolPreferenceKeys.hashDigestEncoding.rawKey)
        defaults.set(-1, forKey: SensitiveToolPreferenceKeys.obfuscatorKeepFirst.rawKey)
        defaults.set(99, forKey: SensitiveToolPreferenceKeys.obfuscatorKeepLast.rawKey)
        defaults.set("##", forKey: SensitiveToolPreferenceKeys.obfuscatorReplacementCharacter.rawKey)

        let repository = ToolWorkspaceRepository(defaults: defaults)
        let hash = repository.model(for: HashTextToolWorkspaceModel.key)
        let obfuscator = repository.model(for: StringObfuscatorToolWorkspaceModel.key)

        #expect(hash.encoding == .hex)
        #expect(defaults.string(forKey: "tools.hashText.digestEncoding.v1") == "future-encoding")
        #expect(obfuscator.keepFirst == 4)
        #expect(obfuscator.keepLast == 4)
        #expect(obfuscator.replacementChar == "*")
    }

    @MainActor
    @Test func sensitiveRecipesPersistExactApprovedValuesWithoutSensitiveContent() async throws {
        let suiteName = "SensitiveRecipePersistenceAudit.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let hash = repository.model(for: HashTextToolWorkspaceModel.key)
        let obfuscator = repository.model(for: StringObfuscatorToolWorkspaceModel.key)
        let token = repository.model(for: TokenGeneratorToolWorkspaceModel.key)
        let uuid = repository.model(for: UUIDGeneratorToolWorkspaceModel.key)
        let password = repository.model(for: PasswordGeneratorToolWorkspaceModel.key)
        let jwt = repository.model(for: JWTToolWorkspaceModel.key)
        let basicAuth = repository.model(for: BasicAuthToolWorkspaceModel.key)
        let encryption = repository.model(for: TextEncryptionToolWorkspaceModel.key)
        #expect((defaults.persistentDomain(forName: suiteName) ?? [:]).isEmpty)

        hash.encoding = .base64url
        obfuscator.keepFirst = 2
        obfuscator.keepLast = 1
        obfuscator.keepSpaces = false
        obfuscator.setReplacementCharacter("#")
        token.mode = .hex
        token.length = 24
        token.quantity = 2
        token.lower = false
        token.upper = false
        token.numbers = false
        token.symbols = true
        uuid.version = .v7
        uuid.quantity = 3
        password.length = 20
        password.quantity = 2
        password.lower = false
        password.upper = false
        password.numbers = false
        password.symbols = true
        password.excludeAmbiguous = false

        hash.input = "hash-input-never-persist"
        obfuscator.input = "obfuscator-input-never-persist"
        jwt.session.generateSecret = "0123456789abcdef0123456789abcdef"
        jwt.session.generatePayload = #"{"sub":"jwt-payload-never-persist"}"#
        jwt.session.refreshGeneration()
        jwt.session.parseInput = jwt.session.generatedToken
        jwt.session.parseSecret = jwt.session.generateSecret
        jwt.session.parse()
        basicAuth.session.username = "basic-user-never-persist"
        basicAuth.session.password = "basic-password-never-persist"
        basicAuth.session.parseInput = basicAuth.session.output
        basicAuth.session.parse()
        encryption.input = "plaintext-never-persist"
        encryption.password = "encryption-key-never-persist"
        encryption.run()
        token.generate()
        password.generate()
        uuid.generate()

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while (hash.isComputing || encryption.output.isEmpty) && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!hash.isComputing)
        try #require(!hash.digests.isEmpty)
        try #require(!obfuscator.output.isEmpty)
        try #require(!jwt.session.generatedToken.isEmpty)
        try #require(!jwt.session.parsedPayload.isEmpty)
        try #require(jwt.session.verificationResult?.signatureStatus == .verified)
        try #require(!basicAuth.session.output.isEmpty)
        try #require(basicAuth.session.parsedCredentials != nil)
        try #require(!encryption.output.isEmpty)
        try #require(token.tokens.count == 2)
        try #require(password.passwords.count == 2)
        try #require(uuid.values.count == 3)

        let expectedValues: [String: Any] = [
            "tools.hashText.digestEncoding.v1": "base64url",
            "tools.stringObfuscator.keepFirst.v1": 2,
            "tools.stringObfuscator.keepLast.v1": 1,
            "tools.stringObfuscator.keepSpaces.v1": false,
            "tools.stringObfuscator.replacementCharacter.v1": "#",
            "tools.tokenGenerator.mode.v1": "hex",
            "tools.tokenGenerator.length.v1": 24,
            "tools.tokenGenerator.quantity.v1": 2,
            "tools.tokenGenerator.lowercaseEnabled.v1": false,
            "tools.tokenGenerator.uppercaseEnabled.v1": false,
            "tools.tokenGenerator.numbersEnabled.v1": false,
            "tools.tokenGenerator.symbolsEnabled.v1": true,
            "tools.uuidGenerator.quantity.v1": 3,
            "tools.uuidGenerator.version.v1": "v7",
            "tools.passwordGenerator.length.v1": 20,
            "tools.passwordGenerator.quantity.v1": 2,
            "tools.passwordGenerator.lowercaseEnabled.v1": false,
            "tools.passwordGenerator.uppercaseEnabled.v1": false,
            "tools.passwordGenerator.numbersEnabled.v1": false,
            "tools.passwordGenerator.symbolsEnabled.v1": true,
            "tools.passwordGenerator.excludeAmbiguous.v1": false
        ]
        let persisted = defaults.persistentDomain(forName: suiteName) ?? [:]
        #expect(Set(persisted.keys) == Set(expectedValues.keys))
        #expect((persisted as NSDictionary).isEqual(to: expectedValues))
        for rawKey in persisted.keys {
            let normalized = rawKey.lowercased()
            #expect(!normalized.contains(".secret"))
            #expect(!normalized.contains(".input"))
            #expect(!normalized.contains(".content"))
            #expect(!normalized.contains(".result"))
            #expect(!normalized.contains(".output"))
            #expect(!normalized.contains(".tokens"))
            #expect(!normalized.contains(".passwords"))
            #expect(!normalized.contains(".verification"))
        }
        let forbiddenValues = [
            hash.input, obfuscator.input, obfuscator.output,
            jwt.session.generateSecret, jwt.session.generatePayload, jwt.session.generatedToken,
            jwt.session.parseInput, jwt.session.parseSecret,
            jwt.session.parsedHeader, jwt.session.parsedPayload,
            basicAuth.session.username, basicAuth.session.password,
            basicAuth.session.output, basicAuth.session.parseInput,
            encryption.input, encryption.password, encryption.output
        ] + hash.digests.map { DigestEncoding.format($0.bytes, mode: .base64url) }
            + token.tokens + password.passwords.map(\.value) + uuid.values
        #expect(forbiddenValues.allSatisfy { !$0.isEmpty })
        for value in persisted.values {
            let description = String(describing: value)
            for forbidden in forbiddenValues {
                #expect(!description.contains(forbidden))
            }
        }

        let relaunched = ToolWorkspaceRepository(defaults: defaults)
        let restoredHash = relaunched.model(for: HashTextToolWorkspaceModel.key)
        let restoredObfuscator = relaunched.model(for: StringObfuscatorToolWorkspaceModel.key)
        let restoredToken = relaunched.model(for: TokenGeneratorToolWorkspaceModel.key)
        let restoredUUID = relaunched.model(for: UUIDGeneratorToolWorkspaceModel.key)
        let restoredPassword = relaunched.model(for: PasswordGeneratorToolWorkspaceModel.key)
        #expect(restoredHash !== hash)
        #expect(restoredHash.encoding == .base64url)
        #expect(restoredHash.input.isEmpty)
        #expect(restoredHash.digests.isEmpty)
        #expect(!restoredHash.isComputing)
        #expect(restoredObfuscator !== obfuscator)
        #expect(restoredObfuscator.keepFirst == 2)
        #expect(restoredObfuscator.keepLast == 1)
        #expect(!restoredObfuscator.keepSpaces)
        #expect(restoredObfuscator.replacementChar == "#")
        #expect(restoredObfuscator.input.isEmpty)
        #expect(restoredObfuscator.output.isEmpty)
        #expect(restoredToken !== token)
        #expect(restoredToken.mode == .hex)
        #expect(restoredToken.length == 24)
        #expect(restoredToken.quantity == 2)
        #expect(!restoredToken.lower)
        #expect(!restoredToken.upper)
        #expect(!restoredToken.numbers)
        #expect(restoredToken.symbols)
        #expect(restoredToken.tokens.isEmpty)
        #expect(restoredToken.error == nil)
        #expect(!restoredToken.hasAttemptedGeneration)
        #expect(restoredUUID !== uuid)
        #expect(restoredUUID.version == .v7)
        #expect(restoredUUID.quantity == 3)
        #expect(restoredUUID.values.isEmpty)
        #expect(restoredUUID.error == nil)
        #expect(restoredUUID.lastGeneratedAt == nil)
        #expect(restoredPassword !== password)
        #expect(restoredPassword.length == 20)
        #expect(restoredPassword.quantity == 2)
        #expect(!restoredPassword.lower)
        #expect(!restoredPassword.upper)
        #expect(!restoredPassword.numbers)
        #expect(restoredPassword.symbols)
        #expect(!restoredPassword.excludeAmbiguous)
        #expect(restoredPassword.passwords.isEmpty)
        #expect(restoredPassword.error == nil)
        #expect(!restoredPassword.hasAttemptedGeneration)

        let restoredJWT = relaunched.model(for: JWTToolWorkspaceModel.key)
        let restoredBasicAuth = relaunched.model(for: BasicAuthToolWorkspaceModel.key)
        let restoredEncryption = relaunched.model(for: TextEncryptionToolWorkspaceModel.key)
        #expect(restoredJWT !== jwt)
        #expect(restoredJWT.session.mode == .parse)
        #expect(restoredJWT.session.generateSecret.isEmpty)
        #expect(restoredJWT.session.generatePayload == JWTWorkspaceSession.defaultGeneratePayload)
        #expect(restoredJWT.session.generatedToken.isEmpty)
        #expect(restoredJWT.session.parseInput.isEmpty)
        #expect(restoredJWT.session.parseSecret.isEmpty)
        #expect(restoredJWT.session.parsedHeader.isEmpty)
        #expect(restoredJWT.session.parsedPayload.isEmpty)
        #expect(restoredJWT.session.verificationResult == nil)
        #expect(restoredBasicAuth !== basicAuth)
        #expect(restoredBasicAuth.session.username.isEmpty)
        #expect(restoredBasicAuth.session.password.isEmpty)
        #expect(restoredBasicAuth.session.parseInput.isEmpty)
        #expect(restoredBasicAuth.session.output.isEmpty)
        #expect(restoredBasicAuth.session.parsedCredentials == nil)
        #expect(restoredEncryption !== encryption)
        #expect(restoredEncryption.input.isEmpty)
        #expect(restoredEncryption.password.isEmpty)
        #expect(restoredEncryption.output.isEmpty)
        #expect(restoredEncryption.error == nil)
        let persistedAfterReload = defaults.persistentDomain(forName: suiteName) ?? [:]
        #expect((persistedAfterReload as NSDictionary).isEqual(to: expectedValues))
    }

    @MainActor
    @Test func sensitiveRangeRecipesPreserveIndependentBoundsDefaultsAndDomains() throws {
        let rules: [(
            key: String, lower: Int, upper: Int, defaultValue: Int, writesUnchangedValue: Bool,
            read: @MainActor (ToolWorkspaceRepository) -> Int,
            write: @MainActor (ToolWorkspaceRepository, Int) -> Void
        )] = [
            ("tools.stringObfuscator.keepFirst.v1", 0, 20, 4, false,
             { $0.model(for: StringObfuscatorToolWorkspaceModel.key).keepFirst },
             { $0.model(for: StringObfuscatorToolWorkspaceModel.key).keepFirst = $1 }),
            ("tools.stringObfuscator.keepLast.v1", 0, 20, 4, false,
             { $0.model(for: StringObfuscatorToolWorkspaceModel.key).keepLast },
             { $0.model(for: StringObfuscatorToolWorkspaceModel.key).keepLast = $1 }),
            ("tools.tokenGenerator.length.v1", 1, 512, 32, true,
             { $0.model(for: TokenGeneratorToolWorkspaceModel.key).length },
             { $0.model(for: TokenGeneratorToolWorkspaceModel.key).length = $1 }),
            ("tools.tokenGenerator.quantity.v1", 1, 20, 1, true,
             { $0.model(for: TokenGeneratorToolWorkspaceModel.key).quantity },
             { $0.model(for: TokenGeneratorToolWorkspaceModel.key).quantity = $1 }),
            ("tools.passwordGenerator.length.v1", 8, 128, 16, true,
             { $0.model(for: PasswordGeneratorToolWorkspaceModel.key).length },
             { $0.model(for: PasswordGeneratorToolWorkspaceModel.key).length = $1 }),
            ("tools.passwordGenerator.quantity.v1", 1, 20, 5, true,
             { $0.model(for: PasswordGeneratorToolWorkspaceModel.key).quantity },
             { $0.model(for: PasswordGeneratorToolWorkspaceModel.key).quantity = $1 }),
            ("tools.uuidGenerator.quantity.v1", 1, 32, 8, true,
             { $0.model(for: UUIDGeneratorToolWorkspaceModel.key).quantity },
             { $0.model(for: UUIDGeneratorToolWorkspaceModel.key).quantity = $1 })
        ]

        for rule in rules {
            let suiteName = "SensitiveNumericRange.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let sentinelKey = "sensitive-range-audit.sentinel"
            let sentinel = "keep-unrelated-range-value"
            defaults.set(sentinel, forKey: sentinelKey)
            let pristine = ToolWorkspaceRepository(defaults: defaults)
            #expect(rule.read(pristine) == rule.defaultValue)
            #expect(((defaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: [
                sentinelKey: sentinel
            ]))

            var samples = [rule.lower, rule.upper, rule.lower - 1, rule.upper + 1]
            if !samples.contains(-1) { samples.append(-1) }
            for stored in samples {
                let expected: [String: Any] = [rule.key: stored, sentinelKey: sentinel]
                defaults.setPersistentDomain(expected, forName: suiteName)
                let repository = ToolWorkspaceRepository(defaults: defaults)
                let expectedRead = (rule.lower...rule.upper).contains(stored) ? stored : rule.defaultValue
                #expect(rule.read(repository) == expectedRead)
                #expect(defaults.object(forKey: rule.key) as? Int == stored)
                #expect(((defaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: expected))

                let freshDefaults = try #require(UserDefaults(suiteName: suiteName))
                let reloaded = ToolWorkspaceRepository(defaults: freshDefaults)
                #expect(rule.read(reloaded) == expectedRead)
                #expect(((freshDefaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: expected))

                rule.write(repository, expectedRead)
                let sameValueWire = rule.writesUnchangedValue ? expectedRead : stored
                #expect(rule.read(repository) == expectedRead, Comment(rawValue: rule.key))
                #expect(defaults.object(forKey: rule.key) as? Int == sameValueWire, Comment(rawValue: rule.key))
                #expect(((defaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: [
                    rule.key: sameValueWire, sentinelKey: sentinel
                ]), Comment(rawValue: rule.key))
            }

            let writable = ToolWorkspaceRepository(defaults: defaults)
            for value in samples {
                rule.write(writable, value)
                let expectedWire = (rule.lower...rule.upper).contains(value) ? value : rule.defaultValue
                let expected: [String: Any] = [rule.key: expectedWire, sentinelKey: sentinel]
                #expect(rule.read(writable) == value)
                #expect(defaults.object(forKey: rule.key) as? Int == expectedWire)
                #expect(((defaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: expected))

                let freshDefaults = try #require(UserDefaults(suiteName: suiteName))
                let reloaded = ToolWorkspaceRepository(defaults: freshDefaults)
                #expect(rule.read(reloaded) == expectedWire)
                #expect(((freshDefaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: expected))
                #expect(rule.read(writable) == value)
            }
        }
    }

    private static func defaults() -> UserDefaults {
        let suiteName = "CryptoTransformWorkspaceRetentionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}

struct GeneratorWorkspaceRetentionTests {
    @MainActor
    @Test func legacyTokenRecipeWithoutModeKeyRemainsCharacterSetMode() {
        let defaults = Self.defaults()
        defaults.set(12, forKey: SensitiveToolPreferenceKeys.tokenLength.rawKey)
        defaults.set(false, forKey: SensitiveToolPreferenceKeys.tokenLowercaseEnabled.rawKey)
        defaults.set(false, forKey: SensitiveToolPreferenceKeys.tokenUppercaseEnabled.rawKey)
        defaults.set(true, forKey: SensitiveToolPreferenceKeys.tokenNumbersEnabled.rawKey)
        defaults.set(false, forKey: SensitiveToolPreferenceKeys.tokenSymbolsEnabled.rawKey)

        let token = ToolWorkspaceRepository(defaults: defaults)
            .model(for: TokenGeneratorToolWorkspaceModel.key)

        #expect(token.mode == .characterSet)
        #expect(token.length == 12)
        #expect(!token.lower)
        #expect(!token.upper)
        #expect(token.numbers)
        #expect(!token.symbols)
        token.generate()
        #expect(token.tokens.count == 1)
        #expect(token.tokens[0].count == 12)
        #expect(token.tokens[0].allSatisfy { $0.isNumber })
    }

    @MainActor
    @Test func tokenPasswordAndUUIDResultsRemainStableWithinOneRepository() {
        let defaults = Self.defaults()
        let repository = ToolWorkspaceRepository(defaults: defaults)

        let token = repository.model(for: TokenGeneratorToolWorkspaceModel.key)
        token.length = 24
        token.quantity = 2
        token.symbols = true
        token.generate()
        let tokenSnapshot = token.tokens

        let password = repository.model(for: PasswordGeneratorToolWorkspaceModel.key)
        password.length = 20
        password.quantity = 2
        password.symbols = true
        password.generate()
        let passwordSnapshot = password.passwords.map(\.value)

        let uuid = repository.model(for: UUIDGeneratorToolWorkspaceModel.key)
        uuid.quantity = 3
        uuid.generate()
        let uuidSnapshot = uuid.values

        #expect(repository.model(for: TokenGeneratorToolWorkspaceModel.key) === token)
        #expect(repository.model(for: TokenGeneratorToolWorkspaceModel.key).tokens == tokenSnapshot)
        #expect(repository.model(for: PasswordGeneratorToolWorkspaceModel.key) === password)
        #expect(repository.model(for: PasswordGeneratorToolWorkspaceModel.key).passwords.map(\.value) == passwordSnapshot)
        #expect(repository.model(for: UUIDGeneratorToolWorkspaceModel.key) === uuid)
        #expect(repository.model(for: UUIDGeneratorToolWorkspaceModel.key).values == uuidSnapshot)
    }

    @MainActor
    @Test func generatorRecipesRelaunchButGeneratedSecretsAndIdentifiersDoNot() {
        let defaults = Self.defaults()
        let firstRepository = ToolWorkspaceRepository(defaults: defaults)

        let token = firstRepository.model(for: TokenGeneratorToolWorkspaceModel.key)
        token.mode = .hex
        token.length = 48
        token.quantity = 3
        token.lower = true
        token.upper = false
        token.numbers = true
        token.symbols = true
        token.generate()
        #expect(!token.tokens.isEmpty)

        let password = firstRepository.model(for: PasswordGeneratorToolWorkspaceModel.key)
        password.length = 28
        password.quantity = 4
        password.lower = true
        password.upper = true
        password.numbers = false
        password.symbols = true
        password.excludeAmbiguous = false
        password.generate()
        #expect(!password.passwords.isEmpty)

        let uuid = firstRepository.model(for: UUIDGeneratorToolWorkspaceModel.key)
        uuid.version = .v7
        uuid.quantity = 7
        uuid.generate()
        #expect(!uuid.values.isEmpty)

        let relaunched = ToolWorkspaceRepository(defaults: defaults)
        let relaunchedToken = relaunched.model(for: TokenGeneratorToolWorkspaceModel.key)
        let relaunchedPassword = relaunched.model(for: PasswordGeneratorToolWorkspaceModel.key)
        let relaunchedUUID = relaunched.model(for: UUIDGeneratorToolWorkspaceModel.key)

        #expect(relaunchedToken.length == 48)
        #expect(relaunchedToken.mode == .hex)
        #expect(relaunchedToken.quantity == 3)
        #expect(relaunchedToken.lower)
        #expect(!relaunchedToken.upper)
        #expect(relaunchedToken.numbers)
        #expect(relaunchedToken.symbols)
        #expect(relaunchedToken.tokens.isEmpty)
        #expect(relaunchedToken.error == nil)

        #expect(relaunchedPassword.length == 28)
        #expect(relaunchedPassword.quantity == 4)
        #expect(relaunchedPassword.lower)
        #expect(relaunchedPassword.upper)
        #expect(!relaunchedPassword.numbers)
        #expect(relaunchedPassword.symbols)
        #expect(!relaunchedPassword.excludeAmbiguous)
        #expect(relaunchedPassword.passwords.isEmpty)
        #expect(relaunchedPassword.error == nil)

        #expect(relaunchedUUID.quantity == 7)
        #expect(relaunchedUUID.version == .v7)
        #expect(relaunchedUUID.values.isEmpty)
    }

    @MainActor
    @Test func invalidGeneratorRecipesFallBackToSafeCurrentDefaults() {
        let defaults = Self.defaults()
        defaults.set(0, forKey: SensitiveToolPreferenceKeys.tokenLength.rawKey)
        defaults.set(99, forKey: SensitiveToolPreferenceKeys.tokenQuantity.rawKey)
        defaults.set("future-mode", forKey: SensitiveToolPreferenceKeys.tokenMode.rawKey)
        defaults.set(false, forKey: SensitiveToolPreferenceKeys.tokenLowercaseEnabled.rawKey)
        defaults.set(false, forKey: SensitiveToolPreferenceKeys.tokenUppercaseEnabled.rawKey)
        defaults.set(false, forKey: SensitiveToolPreferenceKeys.tokenNumbersEnabled.rawKey)
        defaults.set(false, forKey: SensitiveToolPreferenceKeys.tokenSymbolsEnabled.rawKey)
        defaults.set(1, forKey: SensitiveToolPreferenceKeys.passwordLength.rawKey)
        defaults.set(99, forKey: SensitiveToolPreferenceKeys.passwordQuantity.rawKey)
        defaults.set(false, forKey: SensitiveToolPreferenceKeys.passwordLowercaseEnabled.rawKey)
        defaults.set(false, forKey: SensitiveToolPreferenceKeys.passwordUppercaseEnabled.rawKey)
        defaults.set(false, forKey: SensitiveToolPreferenceKeys.passwordNumbersEnabled.rawKey)
        defaults.set(false, forKey: SensitiveToolPreferenceKeys.passwordSymbolsEnabled.rawKey)
        defaults.set(0, forKey: SensitiveToolPreferenceKeys.uuidQuantity.rawKey)
        defaults.set("future-version", forKey: SensitiveToolPreferenceKeys.uuidVersion.rawKey)

        let repository = ToolWorkspaceRepository(defaults: defaults)
        let token = repository.model(for: TokenGeneratorToolWorkspaceModel.key)
        let password = repository.model(for: PasswordGeneratorToolWorkspaceModel.key)
        let uuid = repository.model(for: UUIDGeneratorToolWorkspaceModel.key)

        #expect(token.length == 32)
        #expect(token.quantity == 1)
        #expect(token.mode == .characterSet)
        #expect(token.lower)
        #expect(token.upper)
        #expect(token.numbers)
        #expect(!token.symbols)

        #expect(password.length == 16)
        #expect(password.quantity == 5)
        #expect(password.lower)
        #expect(password.upper)
        #expect(password.numbers)
        #expect(!password.symbols)
        #expect(password.excludeAmbiguous)

        #expect(uuid.quantity == 8)
        #expect(uuid.version == .v4)
    }

    @MainActor
    @Test func failedGeneratorAttemptIsRetainedAndDoesNotBecomeAnOnAppearRetryTrigger() throws {
        let repository = ToolWorkspaceRepository(defaults: Self.defaults())
        let token = repository.model(for: TokenGeneratorToolWorkspaceModel.key)
        token.lower = false
        token.upper = false
        token.numbers = false
        token.symbols = false
        token.generate()
        #expect(token.hasAttemptedGeneration)
        #expect(token.tokens.isEmpty)
        #expect(token.error != nil)
        token.lower = true
        token.generate()
        #expect(!token.tokens.isEmpty)
        #expect(token.error == nil)

        let password = repository.model(for: PasswordGeneratorToolWorkspaceModel.key)
        password.lower = false
        password.upper = false
        password.numbers = false
        password.symbols = false
        password.generate()
        #expect(password.hasAttemptedGeneration)
        #expect(password.passwords.isEmpty)
        #expect(password.error != nil)
        password.lower = true
        password.generate()
        #expect(!password.passwords.isEmpty)
        #expect(password.error == nil)
    }

    @MainActor
    @Test func generatedValuesNeverEnterUserDefaults() {
        let (defaults, suiteName) = Self.defaultsWithSuiteName()
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let token = repository.model(for: TokenGeneratorToolWorkspaceModel.key)
        let password = repository.model(for: PasswordGeneratorToolWorkspaceModel.key)
        let uuid = repository.model(for: UUIDGeneratorToolWorkspaceModel.key)
        token.generate()
        password.generate()
        uuid.generate()

        let forbiddenValues = Set(token.tokens + password.passwords.map(\.value) + uuid.values)
        let storedValues = Array((defaults.persistentDomain(forName: suiteName) ?? [:]).values)
        for value in storedValues {
            if let string = value as? String {
                #expect(!forbiddenValues.contains(string))
            }
            if let strings = value as? [String] {
                #expect(forbiddenValues.isDisjoint(with: strings))
            }
        }
    }

    private static func defaults() -> UserDefaults {
        defaultsWithSuiteName().0
    }

    private static func defaultsWithSuiteName() -> (UserDefaults, String) {
        let suiteName = "GeneratorWorkspaceRetentionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }
}

struct WebUtilityWorkspaceRetentionTests {
    @MainActor
    @Test func httpAndUserAgentWorkSurviveNavigationButNotRelaunch() {
        let defaults = Self.defaults()
        let repository = ToolWorkspaceRepository(defaults: defaults)

        let http = repository.model(for: HTTPStatusToolWorkspaceModel.key)
        http.query = "not found"
        http.category = "4xx 客户端错误"

        let userAgent = repository.model(for: UserAgentToolWorkspaceModel.key)
        userAgent.input = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/120.0.0.0 Safari/537.36"
        userAgent.parse()
        #expect(!userAgent.browser.isEmpty)

        #expect(repository.model(for: HTTPStatusToolWorkspaceModel.key) === http)
        #expect(repository.model(for: HTTPStatusToolWorkspaceModel.key).query == "not found")
        #expect(repository.model(for: HTTPStatusToolWorkspaceModel.key).category == "4xx 客户端错误")
        #expect(repository.model(for: UserAgentToolWorkspaceModel.key) === userAgent)
        #expect(repository.model(for: UserAgentToolWorkspaceModel.key).input == userAgent.input)
        #expect(repository.model(for: UserAgentToolWorkspaceModel.key).browser == userAgent.browser)

        let relaunched = ToolWorkspaceRepository(defaults: defaults)
        let relaunchedHTTP = relaunched.model(for: HTTPStatusToolWorkspaceModel.key)
        let relaunchedUserAgent = relaunched.model(for: UserAgentToolWorkspaceModel.key)
        #expect(relaunchedHTTP.query.isEmpty)
        #expect(relaunchedHTTP.category == "全部")
        #expect(relaunchedUserAgent.input.isEmpty)
        #expect(relaunchedUserAgent.browser.isEmpty)
        #expect(relaunchedUserAgent.error == nil)
    }

    @MainActor
    @Test func keyboardEventSnapshotSurvivesNavigationWhileListeningStaysViewLocal() throws {
        let defaults = Self.defaults()
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let keycode = repository.model(for: KeycodeToolWorkspaceModel.key)
        keycode.snapshot = KeycodeMapper.snapshot(for: KeyboardEventInput(
            kind: .modifierFlagsChanged,
            keyCode: 0x36,
            characters: nil,
            charactersIgnoringModifiers: nil,
            modifiers: .init(command: true),
            isRepeat: false
        ))

        let restored = repository.model(for: KeycodeToolWorkspaceModel.key)
        #expect(restored === keycode)
        #expect(restored.snapshot?.keyCode == 0x36)
        #expect(restored.snapshot?.webCode == "MetaRight")

        let relaunched = ToolWorkspaceRepository(defaults: defaults)
            .model(for: KeycodeToolWorkspaceModel.key)
        #expect(relaunched.snapshot == nil)
    }

    private static func defaults() -> UserDefaults {
        let suiteName = "WebUtilityWorkspaceRetentionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}
