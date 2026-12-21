// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Outliner",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Outliner",
            path: "Sources/Outliner"
        )
    ]
)
