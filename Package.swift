// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WeChatStickers",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "WeChatStickersCore", targets: ["WeChatStickersCore"]),
        .executable(name: "WeChatStickers", targets: ["WeChatStickersApp"])
    ],
    targets: [
        .target(
            name: "WeChatStickersCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ImageIO"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .executableTarget(
            name: "WeChatStickersApp",
            dependencies: ["WeChatStickersCore"]
        ),
        .testTarget(
            name: "WeChatStickersCoreTests",
            dependencies: ["WeChatStickersCore"]
        )
    ]
)
