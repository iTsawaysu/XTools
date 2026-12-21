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
        .package(url: "https://github.com/swiftlang/swift-cmark.git", from: "0.8.0")
    ],
    targets: [
        .target(
            name: "CXToolsCore",
            path: "Sources/CXToolsCore"
        ),
        .target(name: "EmojiModel"),
        .target(
            name: "XToolsCore",
            dependencies: [
                "EmojiModel",
                "CXToolsCore"
            ],
            resources: [
                .process("Resources")
            ],
            linkerSettings: [
                .linkedLibrary("icucore"),
                .unsafeFlags(["-LCoreRust/lib", "-lxtools_core_rs"])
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
            ],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-dead_strip"])
            ]
        ),
        .executableTarget(
            name: "EmojiCatalogCompiler",
            dependencies: ["EmojiModel"],
            path: "tools/EmojiCatalogCompiler",
            resources: [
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
