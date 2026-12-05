// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "DGGKit",
    platforms: [.macOS("26.0")],
    products: [.library(name: "DGGKit", targets: ["DGGKit"])],
    targets: [
        .target(name: "DGGKit", swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
