import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
guard !arguments.isEmpty else {
    FileHandle.standardError.write(
        Data("用法：swift run EmojiCatalogCompiler [--binary-only] <输出路径> [输出 bin 路径]\n".utf8)
    )
    exit(EXIT_FAILURE)
}

func source(_ name: String) throws -> String {
    guard let url = Bundle.module.url(forResource: name, withExtension: "xz") else {
        FileHandle.standardError.write(Data("缺少编译输入 \(name).xz。\n".utf8))
        exit(EXIT_FAILURE)
    }
    return try EmojiCatalogCompiler.readSource(at: url)
}

do {
    let groups = EmojiCatalogCompiler.buildSourceCatalog(
        sourceData: try source("emoji-test.txt"),
        chineseAnnotationsXML: try source("zh-annotations.xml")
    )

    if arguments.first == "--binary-only", let binPath = arguments.dropFirst().first {
        let binaryData = EmojiCatalogCompiler.encodeBinaryCatalogData(groups: groups)
        let binaryURL = URL(fileURLWithPath: binPath)
        try FileManager.default.createDirectory(
            at: binaryURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try binaryData.write(to: binaryURL, options: .atomic)
        print("已生成 \(binaryData.count) 字节：\(binaryURL.path)")
    } else if let outputPath = arguments.first {
        let data = try EmojiCatalogCompiler.encodePlistCatalogData(groups: groups)
        let outputURL = URL(fileURLWithPath: outputPath)
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: outputURL, options: .atomic)
        print("已生成 \(data.count) 字节：\(outputURL.path)")

        if let binaryOutputPath = arguments.dropFirst().first {
            let binaryData = EmojiCatalogCompiler.encodeBinaryCatalogData(groups: groups)
            let binaryURL = URL(fileURLWithPath: binaryOutputPath)
            try FileManager.default.createDirectory(
                at: binaryURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try binaryData.write(to: binaryURL, options: .atomic)
            print("已生成 \(binaryData.count) 字节：\(binaryURL.path)")
        }
    }
} catch {
    FileHandle.standardError.write(Data("生成 Emoji 目录失败：\(error)\n".utf8))
    exit(EXIT_FAILURE)
}
