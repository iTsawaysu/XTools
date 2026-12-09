import Foundation

guard let outputPath = CommandLine.arguments.dropFirst().first else {
    FileHandle.standardError.write(
        Data("用法：swift run EmojiCatalogCompiler <输出 plist 路径>\n".utf8)
    )
    exit(EXIT_FAILURE)
}

// 更新原文时用 xz -6 --check=crc32 -c 压缩，Foundation 在编译目录时解压。
func source(_ name: String) throws -> String {
    guard let url = Bundle.module.url(forResource: name, withExtension: "xz") else {
        FileHandle.standardError.write(Data("缺少编译输入 \(name).xz。\n".utf8))
        exit(EXIT_FAILURE)
    }
    return try EmojiCatalogCompiler.readSource(at: url)
}

do {
    let data = try EmojiCatalogCompiler.compilePrecompiledCatalogData(
        sourceData: source("emoji-test.txt"),
        chineseAnnotationsXML: source("zh-annotations.xml")
    )
    let outputURL = URL(fileURLWithPath: outputPath)
    try FileManager.default.createDirectory(
        at: outputURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try data.write(to: outputURL, options: .atomic)
    print("已生成 \(data.count) 字节：\(outputURL.path)")
} catch {
    FileHandle.standardError.write(Data("生成 Emoji 目录失败：\(error)\n".utf8))
    exit(EXIT_FAILURE)
}
