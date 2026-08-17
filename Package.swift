// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Vaka",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Vaka",
            path: "Sources/Vaka"
        )
    ]
)
