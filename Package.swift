// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "KandinskyUpscaler",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "KandinskyUpscaler",
            path: "Sources/KandinskyUpscaler"
        )
    ]
)
