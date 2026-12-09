// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "XTools",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "XTools", targets: ["XTools"])
    ],
    dependencies: [
        .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.13.6"),
        .package(url: "https://github.com/jpsim/Yams.git", from: "5.1.3"),
        // Markdown 预览的解析内核：SwiftUI 渲染层是 XTools 自有的
        // MarkdownDocument/IndexMarkdownPreviewContent（ToolPages/Workbench/Text）。
        .package(url: "https://github.com/swiftlang/swift-cmark.git", from: "0.8.0")
    ],
    targets: [
        .target(name: "EmojiModel"),
        .target(
            name: "XToolsCore",
            dependencies: [
                "EmojiModel",
                .product(name: "SwiftSoup", package: "SwiftSoup"),
                .product(name: "Yams", package: "Yams")
            ],
            resources: [
                .process("Resources")
            ],
            linkerSettings: [
                .linkedLibrary("icucore")
            ],
            plugins: ["CompileEmoji"]
        ),
        .executableTarget(
            name: "XTools",
            dependencies: [
                "XToolsCore",
                .product(name: "cmark-gfm", package: "swift-cmark"),
                .product(name: "cmark-gfm-extensions", package: "swift-cmark")
            ],
            resources: [
                .process("Resources")
            ]
        ),
        .executableTarget(
            name: "EmojiCatalogCompiler",
            dependencies: ["EmojiModel"],
            path: "tools/EmojiCatalogCompiler",
            resources: [
                // Unicode 和 CLDR 原文仅随离线编译器提供，应用仍读取预编译目录。
                .copy("emoji-test.txt.xz"),
                .copy("zh-annotations.xml.xz")
            ]
        ),
        .plugin(
            name: "CompileEmoji",
            capability: .buildTool(),
            dependencies: ["EmojiCatalogCompiler"]
        ),
        .testTarget(
            name: "XToolsTests",
            dependencies: [
                "XToolsCore", "XTools", "EmojiCatalogCompiler",
                .product(name: "cmark-gfm", package: "swift-cmark"),
                .product(name: "cmark-gfm-extensions", package: "swift-cmark")
            ],
            path: "Tests/XToolsTests",
            resources: [
                .copy("Fixtures/test.md")
            ]
        )
    ]
)
