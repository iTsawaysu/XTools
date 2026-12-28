import Foundation
import PackagePlugin

@main
struct CompileEmoji: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let inputs = context.package.directoryURL.appending(path: "tools/EmojiCatalogCompiler")
        let binaryCatalog = context.pluginWorkDirectoryURL.appending(path: "emoji-catalog-v2.bin")
        return [
            .buildCommand(
                displayName: "编译 Emoji 二进制目录",
                executable: try context.tool(named: "EmojiCatalogCompiler").url,
                arguments: ["--binary-only", binaryCatalog.path],
                inputFiles: ["emoji-test.txt.xz", "zh-annotations.xml.xz"].map { inputs.appending(path: $0) },
                outputFiles: [binaryCatalog]
            )
        ]
    }
}
