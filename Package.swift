// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Mixfox",
    platforms: [.macOS("14.2")],
    targets: [
        .executableTarget(name: "Mixfox", path: "Sources/Mixfox")
    ]
)
