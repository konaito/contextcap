// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ContextCap",
    platforms: [.macOS(.v14)],
    dependencies: [
        // 試験だけが使う（property test の生成と縮小）。アプリ本体にはリンクしない
        .package(url: "https://github.com/x-sheep/swift-property-based.git", exact: "2.1.0"),
    ],
    targets: [
        .executableTarget(
            name: "ContextCap",
            path: "Sources/ContextCap"
        ),
        .testTarget(
            name: "ContextCapTests",
            dependencies: [
                "ContextCap",
                .product(name: "PropertyBased", package: "swift-property-based"),
            ],
            path: "Tests/ContextCapTests"
        ),
    ]
)
