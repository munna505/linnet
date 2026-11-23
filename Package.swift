// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Linnet",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "Linnet",
            path: "Sources/Linnet",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
