// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Tiroir",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/SDWebImage/libwebp-Xcode.git", exact: "1.6.0")
    ],
    targets: [
        .executableTarget(name: "Tiroir", dependencies: [
            .product(name: "libwebp", package: "libwebp-Xcode")
        ]),
        .testTarget(name: "TiroirTests", dependencies: ["Tiroir"])
    ]
)
