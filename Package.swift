// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ClaudeSidebar",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "ClaudeSidebar",
            path: "Sources/ClaudeSidebar"
        ),
    ]
)
