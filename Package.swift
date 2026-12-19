// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Altimeter",
    platforms: [.macOS("15.0")],
    targets: [
        .executableTarget(name: "Altimeter"),
        .executableTarget(name: "AltimeterFM"),
    ]
)
