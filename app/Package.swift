// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ScreenTimeReport",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "Core"),
        .executableTarget(name: "ScreenTimeReport", dependencies: ["Core"]),
        .testTarget(name: "CoreTests", dependencies: ["Core"]),
    ]
)
