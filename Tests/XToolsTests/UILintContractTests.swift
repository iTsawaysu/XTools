import Foundation
import Testing

@Suite struct UILintContractTests {
    @Test func repositoryPassesUILint() throws {
        let root = TestMarkdownCaseSupport.repositoryRoot()
        let result = try runLint(root: root)
        #expect(result.status == 0, "ui-lint failed:\n\(result.output)")
    }

    @Test func lintCollectsAllViolationsEvenWhenOutputExceedsPipeCapacity() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("xtools-ui-lint-\(UUID().uuidString)")
        let page = root
            .appendingPathComponent("Sources/XTools/ToolPages/FixturePage.swift")
        try FileManager.default.createDirectory(
            at: page.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let violationCount = 900
        let modifiers = String(repeating: "            .buttonStyle(.plain)\n", count: violationCount)
        let source = "struct FixturePage: View {\n    var body: some View {\n        Button(\"x\") {}\n"
            + modifiers + "    }\n}\n"
        try source.write(to: page, atomically: true, encoding: .utf8)

        let result = try runLint(root: root)
        #expect(result.status == 1)
        #expect(result.output.split(separator: "\n").filter { $0.contains("page-plain-button-style") }.count == violationCount)
    }

    @Test func pageRulesFollowFeatureDirectoryOwnership() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("xtools-ui-lint-\(UUID().uuidString)")
        let paths = [
            "Sources/XTools/ToolPages/Converter/Auxiliary.swift",
            "Sources/XTools/ToolPages/Workbench/Controls/SharedControl.swift",
            "Sources/XTools/ToolPages/Workbench/Converter/IndexConverterPage.swift",
            "Sources/XTools/Shared/ToolPages/UnrelatedPage.swift"
        ]
        for path in paths {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try "Button(\"x\") {}.buttonStyle(.plain)\n".write(to: file, atomically: true, encoding: .utf8)
        }

        let result = try runLint(root: root)
        let expectedPaths = [paths[0], paths[2]]
        let diagnostics = result.output.split(separator: "\n")
        #expect(result.status == 1)
        #expect(diagnostics.map { String($0.split(separator: ":", maxSplits: 1)[0]) } == expectedPaths)
        #expect(diagnostics.allSatisfy { $0.contains(":1: page-plain-button-style:") })
    }

    private func runLint(root: URL) throws -> (status: Int32, output: String) {
        let script = TestMarkdownCaseSupport.repositoryRoot()
            .appendingPathComponent("tools/ui-lint.py")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", script.path, "--root", root.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (
            process.terminationStatus,
            String(decoding: data, as: UTF8.self)
        )
    }
}
