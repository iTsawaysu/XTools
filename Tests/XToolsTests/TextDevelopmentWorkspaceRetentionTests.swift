import Foundation
import Testing
@testable import XTools
@testable import XToolsCore

struct TextDevelopmentWorkspaceRetentionTests {
    @MainActor
    @Test func genericConverterAndWorkbenchSurviveNavigationButResetOnRelaunch() {
        let defaults = Self.defaults()
        let key = ToolWorkspaceKey<IndexConverterToolWorkspaceModel>(toolID: "base64-string") { _ in
            IndexConverterToolWorkspaceModel(
                initialMode: "dec",
                errorMessage: { _ in "session-error" },
                convert: { _, _ in throw IndexConverterFailure.invalidInput }
            )
        }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let workspace = repository.model(for: key)
        workspace.mode = "enc"
        workspace.input = "session-only"
        #expect(workspace.error == "session-error")
        #expect(repository.model(for: key) === workspace)

        let relaunched = ToolWorkspaceRepository(defaults: defaults).model(for: key)
        #expect(relaunched.mode == "dec")
        #expect(relaunched.input.isEmpty)
        #expect(relaunched.error == nil)
    }

    @MainActor
    @Test func formatterRecipesPersistWithoutFormatterContent() {
        let defaults = Self.defaults()
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let json = repository.model(for: JSONFormatterToolWorkspaceModel.key)
        json.input = "private-json"
        json.execution.invalidate(
            resetTo: FormatBinding(output: "formatted", error: "error")
        )
        json.formatMode = .four

        let sql = repository.model(for: SQLPrettifyToolWorkspaceModel.key)
        sql.input = "private-sql"
        sql.execution.invalidate(
            resetTo: FormatBinding(output: "formatted")
        )
        sql.keywordCase = .lower

        let relaunched = ToolWorkspaceRepository(defaults: defaults)
        let relaunchedJSON = relaunched.model(for: JSONFormatterToolWorkspaceModel.key)
        let relaunchedSQL = relaunched.model(for: SQLPrettifyToolWorkspaceModel.key)
        #expect(relaunchedJSON.input.isEmpty)
        #expect(relaunchedJSON.output.isEmpty)
        #expect(relaunchedJSON.error == nil)
        #expect(relaunchedJSON.formatMode == .four)
        #expect(relaunchedSQL.input.isEmpty)
        #expect(relaunchedSQL.output.isEmpty)
        #expect(relaunchedSQL.keywordCase == .lower)
    }

    @MainActor
    @Test func formatterWorkspacesUseTheirProductDefaultsWithoutOverwritingSavedIndent() {
        let productDefaults = Self.defaults()
        let repository = ToolWorkspaceRepository(defaults: productDefaults)
        #expect(repository.model(for: JSONFormatterToolWorkspaceModel.key).formatMode == .four)
        #expect(repository.model(for: XMLFormatterToolWorkspaceModel.key).formatMode == .two)
        #expect(repository.model(for: SQLPrettifyToolWorkspaceModel.key).formatMode == .two)
        #expect(productDefaults.object(forKey: "tools.jsonFormatter.indent.v1") == nil)
        #expect(productDefaults.object(forKey: "tools.xmlFormatter.indent.v1") == nil)
        #expect(productDefaults.object(forKey: "tools.sqlFormatter.indent.v2") == nil)

        let savedDefaults = Self.defaults()
        savedDefaults.set("2", forKey: TextDevelopmentToolPreferenceKeys.jsonIndent.rawKey)
        let savedWorkspace = ToolWorkspaceRepository(defaults: savedDefaults)
            .model(for: JSONFormatterToolWorkspaceModel.key)
        #expect(savedWorkspace.formatMode == .two)
    }

    @MainActor
    @Test func formatterIndentModesRoundTripExistingStoredValues() {
        let keys = [
            "tools.jsonFormatter.indent.v1",
            "tools.xmlFormatter.indent.v1",
            "tools.sqlFormatter.indent.v2"
        ]
        let transitions: [(stored: String, current: FormatterIndentMode, updated: String, next: FormatterIndentMode)] = [
            ("2", .two, "4", .four),
            ("4", .four, "compact", .compact),
            ("compact", .compact, "2", .two)
        ]
        for transition in transitions {
            let defaults = Self.defaults()
            for key in keys {
                defaults.set(transition.stored, forKey: key)
            }
            let repository = ToolWorkspaceRepository(defaults: defaults)
            let json = repository.model(for: JSONFormatterToolWorkspaceModel.key)
            let xml = repository.model(for: XMLFormatterToolWorkspaceModel.key)
            let sql = repository.model(for: SQLPrettifyToolWorkspaceModel.key)
            #expect(json.formatMode == transition.current)
            #expect(xml.formatMode == transition.current)
            #expect(sql.formatMode == transition.current)

            json.formatMode = transition.next
            xml.formatMode = transition.next
            sql.formatMode = transition.next
            for key in keys {
                #expect(defaults.object(forKey: key) as? String == transition.updated)
            }

            let reloaded = ToolWorkspaceRepository(defaults: defaults)
            #expect(reloaded.model(for: JSONFormatterToolWorkspaceModel.key).formatMode == transition.next)
            #expect(reloaded.model(for: XMLFormatterToolWorkspaceModel.key).formatMode == transition.next)
            #expect(reloaded.model(for: SQLPrettifyToolWorkspaceModel.key).formatMode == transition.next)
        }
    }

    @MainActor
    @Test func invalidPreferencesUseProductDefaultsAndIgnoreLegacyWorkbenchLayout() {
        let defaults = Self.defaults()
        defaults.set("3", forKey: TextDevelopmentToolPreferenceKeys.jsonIndent.rawKey)
        defaults.set("3", forKey: "tools.xmlFormatter.indent.v1")
        defaults.set("3", forKey: "tools.sqlFormatter.indent.v2")
        defaults.set("future", forKey: TextDevelopmentToolPreferenceKeys.sqlKeywordCase.rawKey)
        defaults.set("32", forKey: TextDevelopmentToolPreferenceKeys.integerBase.rawKey)
        defaults.set(99, forKey: TextDevelopmentToolPreferenceKeys.emojiToneIndex.rawKey)
        defaults.set(0.95, forKey: "tools.workspace.json-formatter.splitRatio.v1")

        let repository = ToolWorkspaceRepository(defaults: defaults)
        #expect(repository.model(for: JSONFormatterToolWorkspaceModel.key).formatMode == .four)
        #expect(repository.model(for: XMLFormatterToolWorkspaceModel.key).formatMode == .two)
        #expect(repository.model(for: SQLPrettifyToolWorkspaceModel.key).formatMode == .two)
        #expect(repository.model(for: SQLPrettifyToolWorkspaceModel.key).keywordCase == .upper)
        #expect(repository.model(for: IntegerBaseToolWorkspaceModel.key).base == "10")
        #expect(repository.model(for: EmojiToolWorkspaceModel.key).toneIndex == 0)
    }

    @MainActor
    @Test func shortDiffRegexAndUtilityModelsRespectRepositoryBoundary() {
        let defaults = Self.defaults()
        let repository = ToolWorkspaceRepository(defaults: defaults)

        let integer = repository.model(for: IntegerBaseToolWorkspaceModel.key)
        integer.base = "16"
        integer.input = "GG"
        #expect(integer.error == "十六进制数只能包含 0–9、A–F，可在开头使用正负号。")

        let roman = repository.model(for: RomanNumeralToolWorkspaceModel.key)
        roman.mode = "toNum"
        roman.input = "MMXXIV"

        let dateTime = repository.model(for: DateTimeToolWorkspaceModel.key)
        dateTime.timestamp = "123"
        dateTime.humanError = "session-error"

        let regex = repository.model(for: RegexToolWorkspaceModel.key)
        regex.pattern = "a+"
        regex.text = "aaa"

        let math = repository.model(for: MathToolWorkspaceModel.key)
        math.expression = "1+1"
        math.evaluation = .valid("2")

        let color = repository.model(for: ColorToolWorkspaceModel.key)
        color.send(.draftChanged("#FF0000"))

        let emoji = repository.model(for: EmojiToolWorkspaceModel.key)
        emoji.query = "private-query"
        emoji.category = "session-category"
        emoji.toneIndex = 3

        #expect(repository.model(for: IntegerBaseToolWorkspaceModel.key) === integer)
        #expect(repository.model(for: RomanNumeralToolWorkspaceModel.key) === roman)
        #expect(repository.model(for: DateTimeToolWorkspaceModel.key) === dateTime)
        #expect(repository.model(for: RegexToolWorkspaceModel.key) === regex)
        #expect(repository.model(for: MathToolWorkspaceModel.key) === math)
        #expect(repository.model(for: ColorToolWorkspaceModel.key) === color)
        #expect(repository.model(for: EmojiToolWorkspaceModel.key) === emoji)

        let relaunched = ToolWorkspaceRepository(defaults: defaults)
        let relaunchedInteger = relaunched.model(for: IntegerBaseToolWorkspaceModel.key)
        #expect(relaunchedInteger.base == "16")
        #expect(relaunchedInteger.input.isEmpty)
        #expect(relaunchedInteger.error == nil)
        #expect(relaunched.model(for: RomanNumeralToolWorkspaceModel.key).mode == "toRoman")
        #expect(relaunched.model(for: RomanNumeralToolWorkspaceModel.key).input.isEmpty)
        #expect(relaunched.model(for: RegexToolWorkspaceModel.key).pattern.isEmpty)
        #expect(relaunched.model(for: MathToolWorkspaceModel.key).expression.isEmpty)
        #expect(relaunched.model(for: ColorToolWorkspaceModel.key).state.draft == "#7C8CFF")
        let relaunchedEmoji = relaunched.model(for: EmojiToolWorkspaceModel.key)
        #expect(relaunchedEmoji.query.isEmpty)
        #expect(relaunchedEmoji.category == "笑脸与情感")
        #expect(EmojiCatalog.groups.first?.name == "笑脸与情感")
        #expect(relaunchedEmoji.toneIndex == 3)
    }

    @MainActor
    @Test func sharedDraftTransformDiffAndUtilityFamiliesRespectRepositoryBoundary() {
        let defaults = Self.defaults()
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let draftKey = ToolWorkspaceKey<RetentionDraftProbeModel>(
            toolID: "case-converter",
            slot: "retention-test"
        ) { _ in
            RetentionDraftProbeModel()
        }
        let transformKey = ToolWorkspaceKey<RetentionTransformProbeModel>(
            toolID: "formatter",
            slot: "retention-test"
        ) { _ in
            RetentionTransformProbeModel()
        }
        let diffKey = ToolWorkspaceKey<DiffToolWorkspaceModel>(
            toolID: "diff",
            slot: "retention-test"
        ) { _ in
            DiffToolWorkspaceModel()
        }

        let draft = repository.model(for: draftKey)
        draft.text = "session-draft"
        let transform = repository.model(for: transformKey)
        transform.input = "<private/>"
        transform.execution.invalidate(
            resetTo: FormatBinding(
                output: "formatted",
                error: "session-error",
                warning: "session-warning"
            )
        )
        let diff = repository.model(for: diffKey)
        diff.left = "private-left"
        diff.right = "private-right"
        diff.execution.invalidate(resetTo: DiffExecutionBinding(error: "session-error"))
        let crontab = repository.model(for: CrontabToolWorkspaceModel.key)
        crontab.expression = "0 9 * * 1-5"
        crontab.nextRuns = [Date(timeIntervalSinceReferenceDate: 800_000_000)]
        crontab.error = "session-error"
        let port = repository.model(for: RandomPortToolWorkspaceModel.key)
        port.generate()
        let generatedPort = port.output
        let chmod = repository.model(for: ChmodToolWorkspaceModel.key)
        chmod.u1 = true
        chmod.o4 = false

        #expect(repository.model(for: draftKey) === draft)
        #expect(repository.model(for: transformKey) === transform)
        #expect(repository.model(for: diffKey) === diff)
        #expect(repository.model(for: CrontabToolWorkspaceModel.key) === crontab)
        #expect(repository.model(for: RandomPortToolWorkspaceModel.key) === port)
        #expect(repository.model(for: ChmodToolWorkspaceModel.key) === chmod)
        #expect(generatedPort != nil)

        let relaunched = ToolWorkspaceRepository(defaults: defaults)
        #expect(relaunched.model(for: draftKey).text.isEmpty)
        let relaunchedTransform = relaunched.model(for: transformKey)
        #expect(relaunchedTransform.input.isEmpty)
        #expect(relaunchedTransform.output.isEmpty)
        #expect(relaunchedTransform.error == nil)
        #expect(relaunchedTransform.warning == nil)
        let relaunchedDiff = relaunched.model(for: diffKey)
        #expect(relaunchedDiff.left.isEmpty)
        #expect(relaunchedDiff.right.isEmpty)
        #expect(relaunchedDiff.error == nil)
        let relaunchedCrontab = relaunched.model(for: CrontabToolWorkspaceModel.key)
        #expect(relaunchedCrontab.expression == "*/5 * * * *")
        #expect(relaunchedCrontab.nextRuns.isEmpty)
        #expect(relaunchedCrontab.error == nil)
        let relaunchedPort = relaunched.model(for: RandomPortToolWorkspaceModel.key)
        #expect(relaunchedPort.output == nil)
        #expect(!relaunchedPort.hasAttemptedGeneration)
        let relaunchedChmod = relaunched.model(for: ChmodToolWorkspaceModel.key)
        #expect(!relaunchedChmod.u1)
        #expect(relaunchedChmod.o4)
    }

    @MainActor
    @Test func htmlOperationCompletesWhileOnlyRepositoryOwnsSession() async throws {
        let key = ToolWorkspaceKey<HTMLToMarkdownSession>(toolID: "html-to-markdown", slot: "continuity-test") { _ in
            HTMLToMarkdownSession(
                manualOperation: { html in
                    Thread.sleep(forTimeInterval: 0.15)
                    return HTMLToMarkdownConversionResult(markdown: "retained:\(html)", warnings: [])
                },
                manualDebounce: .zero
            )
        }
        let repository = ToolWorkspaceRepository(defaults: Self.defaults())
        do {
            let session = repository.model(for: key)
            session.userEditedHTML("<p>work</p>")
        }

        let restored = repository.model(for: key)
        try await waitUntil { restored.markdown == "retained:<p>work</p>" }
        #expect(restored.error == nil)
    }

    @MainActor
    @Test func formatterHubPreservesEveryRawSegmentAndDoesNotWriteOnRead() throws {
        let (defaults, suiteName) = Self.defaultsWithSuiteName()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let rawKey = "tools.formatter.segment.v1"
        let pristine = ToolWorkspaceRepository(defaults: defaults).model(for: FormatterHubWorkspaceModel.key)
        #expect(pristine.segment == .json)
        #expect((defaults.persistentDomain(forName: suiteName) ?? [:]).isEmpty)

        defaults.set("future-segment", forKey: rawKey)
        let future = ToolWorkspaceRepository(defaults: defaults).model(for: FormatterHubWorkspaceModel.key)
        #expect(future.segment == .json)
        let persistedFuture = defaults.persistentDomain(forName: suiteName) ?? [:]
        #expect((persistedFuture as NSDictionary).isEqual(to: [rawKey: "future-segment"]))

        let examples: [(raw: String, segment: FormatterHubWorkspaceModel.Segment)] = [
            ("json", .json),
            ("xml", .xml),
            ("yaml", .yaml),
            ("sql", .sql)
        ]
        #expect(FormatterHubWorkspaceModel.Segment.allCases == examples.map(\.segment))
        for example in examples {
            defaults.set(example.raw, forKey: rawKey)
            let loaded = ToolWorkspaceRepository(defaults: defaults).model(for: FormatterHubWorkspaceModel.key)
            #expect(loaded.segment == example.segment)
            let persistedOnRead = defaults.persistentDomain(forName: suiteName) ?? [:]
            #expect((persistedOnRead as NSDictionary).isEqual(to: [rawKey: example.raw]))

            let other = try #require(examples.first { $0.segment != example.segment })
            loaded.segment = other.segment
            #expect(defaults.string(forKey: rawKey) == other.raw)
            loaded.segment = example.segment
            #expect(defaults.string(forKey: rawKey) == example.raw)

            let reloaded = ToolWorkspaceRepository(defaults: defaults).model(for: FormatterHubWorkspaceModel.key)
            #expect(reloaded !== loaded)
            #expect(reloaded.segment == example.segment)
            let persistedOnReload = defaults.persistentDomain(forName: suiteName) ?? [:]
            #expect((persistedOnReload as NSDictionary).isEqual(to: [rawKey: example.raw]))
        }
    }

    @MainActor
    @Test func diffHubPreservesEveryRawSegmentAndDoesNotWriteOnRead() throws {
        let (defaults, suiteName) = Self.defaultsWithSuiteName()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let rawKey = "tools.diff.segment.v1"
        let pristine = ToolWorkspaceRepository(defaults: defaults).model(for: DiffHubWorkspaceModel.key)
        #expect(pristine.segment == .json)
        #expect((defaults.persistentDomain(forName: suiteName) ?? [:]).isEmpty)

        defaults.set("future-segment", forKey: rawKey)
        let future = ToolWorkspaceRepository(defaults: defaults).model(for: DiffHubWorkspaceModel.key)
        #expect(future.segment == .json)
        let persistedFuture = defaults.persistentDomain(forName: suiteName) ?? [:]
        #expect((persistedFuture as NSDictionary).isEqual(to: [rawKey: "future-segment"]))

        let examples: [(raw: String, segment: DiffHubWorkspaceModel.Segment)] = [
            ("json", .json),
            ("text", .text)
        ]
        #expect(DiffHubWorkspaceModel.Segment.allCases == examples.map(\.segment))
        for example in examples {
            defaults.set(example.raw, forKey: rawKey)
            let loaded = ToolWorkspaceRepository(defaults: defaults).model(for: DiffHubWorkspaceModel.key)
            #expect(loaded.segment == example.segment)
            let persistedOnRead = defaults.persistentDomain(forName: suiteName) ?? [:]
            #expect((persistedOnRead as NSDictionary).isEqual(to: [rawKey: example.raw]))

            let other = try #require(examples.first { $0.segment != example.segment })
            loaded.segment = other.segment
            #expect(defaults.string(forKey: rawKey) == other.raw)
            loaded.segment = example.segment
            #expect(defaults.string(forKey: rawKey) == example.raw)

            let reloaded = ToolWorkspaceRepository(defaults: defaults).model(for: DiffHubWorkspaceModel.key)
            #expect(reloaded !== loaded)
            #expect(reloaded.segment == example.segment)
            let persistedOnReload = defaults.persistentDomain(forName: suiteName) ?? [:]
            #expect((persistedOnReload as NSDictionary).isEqual(to: [rawKey: example.raw]))
        }
    }

    @MainActor
    @Test func generatorHubPreservesEveryRawSegmentAndDoesNotWriteOnRead() throws {
        let (defaults, suiteName) = Self.defaultsWithSuiteName()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let rawKey = "tools.generator.segment.v1"
        let pristine = ToolWorkspaceRepository(defaults: defaults).model(for: GeneratorHubWorkspaceModel.key)
        #expect(pristine.segment == .token)
        #expect((defaults.persistentDomain(forName: suiteName) ?? [:]).isEmpty)

        defaults.set("future-segment", forKey: rawKey)
        let future = ToolWorkspaceRepository(defaults: defaults).model(for: GeneratorHubWorkspaceModel.key)
        #expect(future.segment == .token)
        let persistedFuture = defaults.persistentDomain(forName: suiteName) ?? [:]
        #expect((persistedFuture as NSDictionary).isEqual(to: [rawKey: "future-segment"]))

        let examples: [(raw: String, segment: GeneratorHubWorkspaceModel.Segment)] = [
            ("token", .token),
            ("uuid", .uuid),
            ("password", .password)
        ]
        #expect(GeneratorHubWorkspaceModel.Segment.allCases == examples.map(\.segment))
        for example in examples {
            defaults.set(example.raw, forKey: rawKey)
            let loaded = ToolWorkspaceRepository(defaults: defaults).model(for: GeneratorHubWorkspaceModel.key)
            #expect(loaded.segment == example.segment)
            let persistedOnRead = defaults.persistentDomain(forName: suiteName) ?? [:]
            #expect((persistedOnRead as NSDictionary).isEqual(to: [rawKey: example.raw]))

            let other = try #require(examples.first { $0.segment != example.segment })
            loaded.segment = other.segment
            #expect(defaults.string(forKey: rawKey) == other.raw)
            loaded.segment = example.segment
            #expect(defaults.string(forKey: rawKey) == example.raw)

            let reloaded = ToolWorkspaceRepository(defaults: defaults).model(for: GeneratorHubWorkspaceModel.key)
            #expect(reloaded !== loaded)
            #expect(reloaded.segment == example.segment)
            let persistedOnReload = defaults.persistentDomain(forName: suiteName) ?? [:]
            #expect((persistedOnReload as NSDictionary).isEqual(to: [rawKey: example.raw]))
        }
    }

    @MainActor
    @Test func encodingHubPreservesEveryRawSegmentAndDoesNotWriteOnRead() throws {
        let (defaults, suiteName) = Self.defaultsWithSuiteName()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let rawKey = "tools.encoding.segment.v1"
        let pristine = ToolWorkspaceRepository(defaults: defaults).model(for: EncodingHubWorkspaceModel.key)
        #expect(pristine.segment == .base64)
        #expect((defaults.persistentDomain(forName: suiteName) ?? [:]).isEmpty)

        defaults.set("future-segment", forKey: rawKey)
        let future = ToolWorkspaceRepository(defaults: defaults).model(for: EncodingHubWorkspaceModel.key)
        #expect(future.segment == .base64)
        let persistedFuture = defaults.persistentDomain(forName: suiteName) ?? [:]
        #expect((persistedFuture as NSDictionary).isEqual(to: [rawKey: "future-segment"]))

        let examples: [(raw: String, segment: EncodingHubWorkspaceModel.Segment)] = [
            ("base64", .base64),
            ("url", .url),
            ("ascii", .ascii),
            ("unicode", .unicode)
        ]
        #expect(EncodingHubWorkspaceModel.Segment.allCases == examples.map(\.segment))
        for example in examples {
            defaults.set(example.raw, forKey: rawKey)
            let loaded = ToolWorkspaceRepository(defaults: defaults).model(for: EncodingHubWorkspaceModel.key)
            #expect(loaded.segment == example.segment)
            let persistedOnRead = defaults.persistentDomain(forName: suiteName) ?? [:]
            #expect((persistedOnRead as NSDictionary).isEqual(to: [rawKey: example.raw]))

            let other = try #require(examples.first { $0.segment != example.segment })
            loaded.segment = other.segment
            #expect(defaults.string(forKey: rawKey) == other.raw)
            loaded.segment = example.segment
            #expect(defaults.string(forKey: rawKey) == example.raw)

            let reloaded = ToolWorkspaceRepository(defaults: defaults).model(for: EncodingHubWorkspaceModel.key)
            #expect(reloaded !== loaded)
            #expect(reloaded.segment == example.segment)
            let persistedOnReload = defaults.persistentDomain(forName: suiteName) ?? [:]
            #expect((persistedOnReload as NSDictionary).isEqual(to: [rawKey: example.raw]))
        }
    }

    @MainActor
    @Test func dateCalcPreservesEveryRawModeAndDoesNotWriteOnRead() throws {
        let (defaults, suiteName) = Self.defaultsWithSuiteName()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let rawKey = "tools.dateCalc.mode.v1"
        let pristine = ToolWorkspaceRepository(defaults: defaults).model(for: DateCalcToolWorkspaceModel.key)
        #expect(pristine.mode == .interval)
        #expect((defaults.persistentDomain(forName: suiteName) ?? [:]).isEmpty)

        defaults.set("future-mode", forKey: rawKey)
        let future = ToolWorkspaceRepository(defaults: defaults).model(for: DateCalcToolWorkspaceModel.key)
        #expect(future.mode == .interval)
        let persistedFuture = defaults.persistentDomain(forName: suiteName) ?? [:]
        #expect((persistedFuture as NSDictionary).isEqual(to: [rawKey: "future-mode"]))

        let examples: [(raw: String, mode: DateCalcToolWorkspaceModel.Mode)] = [
            ("interval", .interval),
            ("offset", .offset)
        ]
        #expect(DateCalcToolWorkspaceModel.Mode.allCases == examples.map(\.mode))
        for example in examples {
            defaults.set(example.raw, forKey: rawKey)
            let loaded = ToolWorkspaceRepository(defaults: defaults).model(for: DateCalcToolWorkspaceModel.key)
            #expect(loaded.mode == example.mode)
            let persistedOnRead = defaults.persistentDomain(forName: suiteName) ?? [:]
            #expect((persistedOnRead as NSDictionary).isEqual(to: [rawKey: example.raw]))

            let other = try #require(examples.first { $0.mode != example.mode })
            loaded.mode = other.mode
            #expect(defaults.string(forKey: rawKey) == other.raw)
            loaded.mode = example.mode
            #expect(defaults.string(forKey: rawKey) == example.raw)

            let reloaded = ToolWorkspaceRepository(defaults: defaults).model(for: DateCalcToolWorkspaceModel.key)
            #expect(reloaded !== loaded)
            #expect(reloaded.mode == example.mode)
            let persistedOnReload = defaults.persistentDomain(forName: suiteName) ?? [:]
            #expect((persistedOnReload as NSDictionary).isEqual(to: [rawKey: example.raw]))
        }
    }

    @MainActor
    @Test func dockerPreservesEveryRawDirectionAndDoesNotWriteOnRead() throws {
        let (defaults, suiteName) = Self.defaultsWithSuiteName()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let rawKey = "tools.dockerConversion.direction.v1"
        let pristine = ToolWorkspaceRepository(defaults: defaults).model(for: DockerConversionToolWorkspaceModel.key)
        #expect(pristine.direction == .runToCompose)
        #expect((defaults.persistentDomain(forName: suiteName) ?? [:]).isEmpty)

        defaults.set("future-direction", forKey: rawKey)
        let future = ToolWorkspaceRepository(defaults: defaults).model(for: DockerConversionToolWorkspaceModel.key)
        #expect(future.direction == .runToCompose)
        let persistedFuture = defaults.persistentDomain(forName: suiteName) ?? [:]
        #expect((persistedFuture as NSDictionary).isEqual(to: [rawKey: "future-direction"]))

        let examples: [(raw: String, direction: DockerConversionToolWorkspaceModel.Direction)] = [
            ("run-to-compose", .runToCompose),
            ("compose-to-run", .composeToRun)
        ]
        #expect(DockerConversionToolWorkspaceModel.Direction.allCases == examples.map(\.direction))
        for example in examples {
            defaults.set(example.raw, forKey: rawKey)
            let loaded = ToolWorkspaceRepository(defaults: defaults).model(for: DockerConversionToolWorkspaceModel.key)
            #expect(loaded.direction == example.direction)
            let persistedOnRead = defaults.persistentDomain(forName: suiteName) ?? [:]
            #expect((persistedOnRead as NSDictionary).isEqual(to: [rawKey: example.raw]))

            let other = try #require(examples.first { $0.direction != example.direction })
            loaded.direction = other.direction
            #expect(defaults.string(forKey: rawKey) == other.raw)
            loaded.direction = example.direction
            #expect(defaults.string(forKey: rawKey) == example.raw)

            let reloaded = ToolWorkspaceRepository(defaults: defaults).model(for: DockerConversionToolWorkspaceModel.key)
            #expect(reloaded !== loaded)
            #expect(reloaded.direction == example.direction)
            let persistedOnReload = defaults.persistentDomain(forName: suiteName) ?? [:]
            #expect((persistedOnReload as NSDictionary).isEqual(to: [rawKey: example.raw]))
        }
    }

    @MainActor
    @Test func preferenceKeySurfaceExcludesContentAndWorkbenchLayout() {
        let (defaults, suiteName) = Self.defaultsWithSuiteName()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let formatter = repository.model(for: FormatterHubWorkspaceModel.key)
        let diffHub = repository.model(for: DiffHubWorkspaceModel.key)
        let generator = repository.model(for: GeneratorHubWorkspaceModel.key)
        let encoding = repository.model(for: EncodingHubWorkspaceModel.key)
        let dateCalc = repository.model(for: DateCalcToolWorkspaceModel.key)
        let integer = repository.model(for: IntegerBaseToolWorkspaceModel.key)
        let json = repository.model(for: JSONFormatterToolWorkspaceModel.key)
        let sql = repository.model(for: SQLPrettifyToolWorkspaceModel.key)
        let yaml = repository.model(for: YAMLPrettifyToolWorkspaceModel.key)
        let xml = repository.model(for: XMLFormatterToolWorkspaceModel.key)
        let html = repository.model(for: HTMLToMarkdownToolWorkspaceModel.key)
        let docker = repository.model(for: DockerConversionToolWorkspaceModel.key)
        let emoji = repository.model(for: EmojiToolWorkspaceModel.key)
        #expect((defaults.persistentDomain(forName: suiteName) ?? [:]).isEmpty)

        formatter.segment = .sql
        diffHub.segment = .text
        generator.segment = .password
        encoding.segment = .unicode
        dateCalc.mode = .offset
        integer.base = "16"
        json.formatMode = .two
        json.escape = true
        json.unescape = true
        json.sortKeys = true
        sql.keywordCase = .lower
        sql.formatMode = .four
        yaml.sortKeys = true
        xml.formatMode = .four
        html.showsRenderedPreview = false
        docker.direction = .composeToRun
        emoji.toneIndex = 3

        let privateInput = "draft-never-persist"
        let privateOutput = "output-never-persist"
        let privateError = "error-never-persist"
        let privateURL = "https://url-never-persist.invalid/private"
        let privatePattern = "pattern-never-persist"
        let privateQuery = "query-never-persist"
        json.input = privateInput
        json.execution.invalidate(resetTo: FormatBinding(output: privateOutput))
        sql.input = privateInput
        sql.execution.invalidate(resetTo: FormatBinding(error: privateError))
        yaml.input = privateInput
        xml.input = privateInput
        docker.input = privateInput
        integer.input = privateInput
        html.session.urlText = privateURL
        emoji.query = privateQuery
        let regex = repository.model(for: RegexToolWorkspaceModel.key)
        regex.pattern = privatePattern
        regex.text = privateInput
        regex.flags = "im"
        let diff = repository.model(for: IndexTextDiffSegment.key)
        diff.left = privateInput
        diff.right = privateOutput
        diff.execution.invalidate()
        #expect([json.input, sql.input, yaml.input, xml.input, docker.input, integer.input, regex.text, diff.left]
            .allSatisfy { $0 == privateInput })
        #expect(json.output == privateOutput)
        #expect(sql.error == privateError)
        #expect(html.session.urlText == privateURL)
        #expect(regex.pattern == privatePattern)
        #expect(emoji.query == privateQuery)
        #expect(diff.right == privateOutput)

        let expectedValues: [String: Any] = [
            "tools.formatter.segment.v1": "sql",
            "tools.diff.segment.v1": "text",
            "tools.generator.segment.v1": "password",
            "tools.encoding.segment.v1": "unicode",
            "tools.dateCalc.mode.v1": "offset",
            "tools.integerBase.inputBase.v1": "16",
            "tools.jsonFormatter.indent.v1": "2",
            "tools.jsonFormatter.unescape.v1": true,
            "tools.jsonFormatter.escape.v1": false,
            "tools.jsonFormatter.sortKeys.v1": true,
            "tools.htmlToMarkdown.renderedPreview.v1": false,
            "tools.dockerConversion.direction.v1": "compose-to-run",
            "tools.sqlFormatter.keywordCase.v1": "lower",
            "tools.sqlFormatter.indent.v2": "4",
            "tools.yamlFormatter.sortKeys.v1": true,
            "tools.xmlFormatter.indent.v1": "4",
            "tools.emoji.toneIndex.v1": 3
        ]
        let persisted = defaults.persistentDomain(forName: suiteName) ?? [:]
        #expect(Set(persisted.keys) == Set(expectedValues.keys))
        #expect((persisted as NSDictionary).isEqual(to: expectedValues))
        for value in persisted.values {
            let description = String(describing: value)
            for forbidden in [privateInput, privateOutput, privateError, privateURL, privatePattern, privateQuery] {
                #expect(!description.contains(forbidden))
            }
        }

        let relaunched = ToolWorkspaceRepository(defaults: defaults)
        #expect(relaunched.model(for: FormatterHubWorkspaceModel.key).segment == .sql)
        #expect(relaunched.model(for: DiffHubWorkspaceModel.key).segment == .text)
        #expect(relaunched.model(for: GeneratorHubWorkspaceModel.key).segment == .password)
        #expect(relaunched.model(for: EncodingHubWorkspaceModel.key).segment == .unicode)
        #expect(relaunched.model(for: DateCalcToolWorkspaceModel.key).mode == .offset)
        let relaunchedInteger = relaunched.model(for: IntegerBaseToolWorkspaceModel.key)
        #expect(relaunchedInteger.base == "16")
        #expect(relaunchedInteger.input.isEmpty)
        #expect(relaunchedInteger.conversions == nil)
        #expect(relaunchedInteger.error == nil)
        let relaunchedJSON = relaunched.model(for: JSONFormatterToolWorkspaceModel.key)
        #expect(relaunchedJSON.formatMode == .two)
        #expect(!relaunchedJSON.escape)
        #expect(relaunchedJSON.unescape)
        #expect(relaunchedJSON.sortKeys)
        #expect(relaunchedJSON.input.isEmpty)
        #expect(relaunchedJSON.output.isEmpty)
        #expect(relaunchedJSON.error == nil)
        let relaunchedSQL = relaunched.model(for: SQLPrettifyToolWorkspaceModel.key)
        #expect(relaunchedSQL.keywordCase == .lower)
        #expect(relaunchedSQL.formatMode == .four)
        #expect(relaunchedSQL.input.isEmpty)
        #expect(relaunchedSQL.output.isEmpty)
        #expect(relaunchedSQL.error == nil)
        let relaunchedYAML = relaunched.model(for: YAMLPrettifyToolWorkspaceModel.key)
        #expect(relaunchedYAML.sortKeys)
        #expect(relaunchedYAML.input.isEmpty)
        let relaunchedXML = relaunched.model(for: XMLFormatterToolWorkspaceModel.key)
        #expect(relaunchedXML.formatMode == .four)
        #expect(relaunchedXML.input.isEmpty)
        let relaunchedHTML = relaunched.model(for: HTMLToMarkdownToolWorkspaceModel.key)
        #expect(!relaunchedHTML.showsRenderedPreview)
        #expect(relaunchedHTML.session.urlText.isEmpty)
        #expect(relaunchedHTML.session.inputHTML.isEmpty)
        #expect(relaunchedHTML.session.markdown.isEmpty)
        let relaunchedDocker = relaunched.model(for: DockerConversionToolWorkspaceModel.key)
        #expect(relaunchedDocker.direction == .composeToRun)
        #expect(relaunchedDocker.input.isEmpty)
        let relaunchedEmoji = relaunched.model(for: EmojiToolWorkspaceModel.key)
        #expect(relaunchedEmoji.toneIndex == 3)
        #expect(relaunchedEmoji.query.isEmpty)
        let relaunchedRegex = relaunched.model(for: RegexToolWorkspaceModel.key)
        #expect(relaunchedRegex.pattern.isEmpty)
        #expect(relaunchedRegex.text.isEmpty)
        #expect(relaunchedRegex.flags == "g")
        let relaunchedDiff = relaunched.model(for: IndexTextDiffSegment.key)
        #expect(relaunchedDiff.left.isEmpty)
        #expect(relaunchedDiff.right.isEmpty)
        #expect(relaunchedDiff.diffRows.isEmpty)
        let reloadedValues = defaults.persistentDomain(forName: suiteName) ?? [:]
        #expect((reloadedValues as NSDictionary).isEqual(to: expectedValues))
    }

    @MainActor
    @Test func integerBaseCanonicalPreferencesRoundTripWithoutPersistingContent() throws {
        let (defaults, suiteName) = Self.defaultsWithSuiteName()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let rawKey = "tools.integerBase.inputBase.v1"
        let sentinelKey = "integer-input-audit.sentinel"
        defaults.set("keep-canonical-sentinel", forKey: sentinelKey)
        let pristine = ToolWorkspaceRepository(defaults: defaults).model(for: IntegerBaseToolWorkspaceModel.key)
        #expect(pristine.base == "10")
        #expect(((defaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: [
            sentinelKey: "keep-canonical-sentinel"
        ]))

        for raw in ["2", "8", "10", "16"] {
            defaults.set(raw, forKey: rawKey)
            let expected: [String: Any] = [rawKey: raw, sentinelKey: "keep-canonical-sentinel"]
            let freshDefaults = try #require(UserDefaults(suiteName: suiteName))
            let loaded = ToolWorkspaceRepository(defaults: freshDefaults).model(for: IntegerBaseToolWorkspaceModel.key)
            #expect(loaded.base == raw)
            #expect(((freshDefaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: expected))

            loaded.input = "10"
            #expect(loaded.conversions != nil)
            #expect(loaded.error == nil)
            let alternate = raw == "2" ? "16" : "2"
            loaded.base = alternate
            #expect(freshDefaults.object(forKey: rawKey) as? String == alternate)
            #expect(((freshDefaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: [
                rawKey: alternate, sentinelKey: "keep-canonical-sentinel"
            ]))
            loaded.base = raw
            #expect(loaded.base == raw)
            #expect(loaded.conversions != nil)
            #expect(loaded.error == nil)
            #expect(freshDefaults.object(forKey: rawKey) as? String == raw)
            #expect(((freshDefaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: expected))

            let reloadedDefaults = try #require(UserDefaults(suiteName: suiteName))
            let reloaded = ToolWorkspaceRepository(defaults: reloadedDefaults).model(for: IntegerBaseToolWorkspaceModel.key)
            #expect(reloaded !== loaded)
            #expect(reloaded.base == raw)
            #expect(reloaded.input.isEmpty)
            #expect(reloaded.conversions == nil)
            #expect(reloaded.error == nil)
            #expect(((reloadedDefaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: expected))
        }
    }

    @MainActor
    @Test func integerBaseUnknownPreferencesDefaultWithoutWritingOnRead() throws {
        let rawKey = "tools.integerBase.inputBase.v1"
        let storedValues: [String?] = [nil, "", "32", "future-base", "02"]
        for raw in storedValues {
            let (defaults, suiteName) = Self.defaultsWithSuiteName()
            defer { defaults.removePersistentDomain(forName: suiteName) }
            var expected: [String: Any] = [:]
            if let raw {
                expected[rawKey] = raw
                expected["integer-input-audit.sentinel"] = "keep-read-sentinel"
            }
            defaults.setPersistentDomain(expected, forName: suiteName)
            let loaded = ToolWorkspaceRepository(defaults: defaults).model(for: IntegerBaseToolWorkspaceModel.key)
            #expect(loaded.base == "10")
            #expect(loaded.input.isEmpty)
            #expect(loaded.conversions == nil)
            #expect(loaded.error == nil)
            #expect(((defaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: expected))

            let freshDefaults = try #require(UserDefaults(suiteName: suiteName))
            let reloaded = ToolWorkspaceRepository(defaults: freshDefaults).model(for: IntegerBaseToolWorkspaceModel.key)
            #expect(reloaded !== loaded)
            #expect(reloaded.base == "10")
            #expect(((freshDefaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: expected))
        }
    }

    @MainActor
    @Test func integerBaseLiveNoncanonicalValuesNormalizeOnlyPersistence() throws {
        let (defaults, suiteName) = Self.defaultsWithSuiteName()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let rawKey = "tools.integerBase.inputBase.v1"
        let sentinelKey = "integer-input-audit.sentinel"
        defaults.set("keep-live-sentinel", forKey: sentinelKey)
        let model = ToolWorkspaceRepository(defaults: defaults).model(for: IntegerBaseToolWorkspaceModel.key)
        let unsupported = "只支持二进制、八进制、十进制和十六进制。"
        let examples: [(raw: String, output: IntegerBaseConverter.Conversions?, error: String?)] = [
            ("02", .init(binary: "10", octal: "2", decimal: "2", hex: "2"), nil),
            ("3", nil, unsupported),
            ("nonnumeric", nil, unsupported)
        ]
        let expectedDomain: [String: Any] = [rawKey: "10", sentinelKey: "keep-live-sentinel"]

        for example in examples {
            model.input = "10"
            model.base = example.raw
            #expect(model.base == example.raw)
            #expect(model.conversions == example.output)
            #expect(model.error == example.error)
            #expect(!model.isProcessing)
            #expect(defaults.object(forKey: rawKey) as? String == "10")
            #expect(((defaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: expectedDomain))

            let freshDefaults = try #require(UserDefaults(suiteName: suiteName))
            let reloaded = ToolWorkspaceRepository(defaults: freshDefaults).model(for: IntegerBaseToolWorkspaceModel.key)
            #expect(reloaded !== model)
            #expect(reloaded.base == "10")
            #expect(reloaded.input.isEmpty)
            #expect(reloaded.conversions == nil)
            #expect(reloaded.error == nil)
            #expect(((freshDefaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: expectedDomain))
            #expect(model.base == example.raw)

            model.input = " \n\t "
            #expect(model.base == example.raw)
            #expect(model.conversions == nil)
            #expect(model.error == nil)
            #expect(!model.isProcessing)
            #expect(((defaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: expectedDomain))
        }
    }

    @MainActor
    @Test func emojiTonePreferencesPreserveLiteralBoundsAndSessionContent() throws {
        let (defaults, suiteName) = Self.defaultsWithSuiteName()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let rawKey = "tools.emoji.toneIndex.v1"
        let sentinelKey = "emoji-tone-audit.sentinel"
        let sentinel = "keep-unrelated-emoji-value"
        let privateQuery = "emoji-query-never-persist"
        let storedCases: [(raw: Int?, expected: Int)] = [
            (nil, 0), (0, 0), (5, 5), (-1, 0), (6, 0)
        ]

        for example in storedCases {
            var expectedDomain: [String: Any] = [sentinelKey: sentinel]
            if let raw = example.raw { expectedDomain[rawKey] = raw }
            defaults.setPersistentDomain(expectedDomain, forName: suiteName)
            let model = ToolWorkspaceRepository(defaults: defaults).model(for: EmojiToolWorkspaceModel.key)
            #expect(model.toneIndex == example.expected)
            #expect(model.query.isEmpty)
            #expect(((defaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: expectedDomain))

            model.query = privateQuery
            #expect(model.query == privateQuery)
            #expect(((defaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: expectedDomain))
            let freshDefaults = try #require(UserDefaults(suiteName: suiteName))
            let reloaded = ToolWorkspaceRepository(defaults: freshDefaults).model(for: EmojiToolWorkspaceModel.key)
            #expect(reloaded !== model)
            #expect(reloaded.toneIndex == example.expected)
            #expect(reloaded.query.isEmpty)
            #expect(((freshDefaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: expectedDomain))

            model.toneIndex = example.expected
            expectedDomain[rawKey] = example.expected
            #expect(model.toneIndex == example.expected)
            #expect(defaults.object(forKey: rawKey) as? Int == example.expected)
            #expect(((defaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: expectedDomain))
        }

        defaults.setPersistentDomain([sentinelKey: sentinel], forName: suiteName)
        let model = ToolWorkspaceRepository(defaults: defaults).model(for: EmojiToolWorkspaceModel.key)
        model.query = privateQuery
        #expect(model.query == privateQuery)
        let assignments = [(value: 0, stored: 0), (value: 5, stored: 5), (value: -1, stored: 0), (value: 6, stored: 0)]
        for assignment in assignments {
            model.toneIndex = assignment.value
            let expectedDomain: [String: Any] = [rawKey: assignment.stored, sentinelKey: sentinel]
            #expect(model.toneIndex == assignment.value)
            #expect(model.query == privateQuery)
            #expect(defaults.object(forKey: rawKey) as? Int == assignment.stored)
            #expect(((defaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: expectedDomain))

            let freshDefaults = try #require(UserDefaults(suiteName: suiteName))
            let reloaded = ToolWorkspaceRepository(defaults: freshDefaults).model(for: EmojiToolWorkspaceModel.key)
            #expect(reloaded !== model)
            #expect(reloaded.toneIndex == assignment.stored)
            #expect(reloaded.query.isEmpty)
            #expect(((freshDefaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary).isEqual(to: expectedDomain))
            #expect(model.toneIndex == assignment.value)
            #expect(model.query == privateQuery)
        }
    }

    private static func defaults() -> UserDefaults {
        defaultsWithSuiteName().0
    }

    private static func defaultsWithSuiteName() -> (UserDefaults, String) {
        let suiteName = "TextDevelopmentWorkspaceRetentionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }
}

/// 测试专用占位模型：仅用于验证 ToolWorkspaceKey 的保留机制
/// （会话内保留实例、重启后重建默认状态），生产代码不引用。
@MainActor
private final class RetentionDraftProbeModel: ObservableObject {
    @Published var text: String

    init(text: String = "") {
        self.text = text
    }
}

/// 测试专用转换工作区探针：复用共享执行会话以覆盖
/// `execution.invalidate(resetTo:)` 的重置路径。
@MainActor
private final class RetentionTransformProbeModel: ObservableObject {
    @Published var input = ""
    let execution = IndexFormatExecutionSession()

    var output: String { execution.binding.output }
    var error: String? { execution.binding.error }
    var warning: String? { execution.binding.warning }
}
