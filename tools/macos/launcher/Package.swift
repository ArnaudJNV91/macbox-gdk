// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacBoxLauncher",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "MacBoxLauncherCore", targets: ["MacBoxLauncherCore"]),
        .executable(name: "MacBoxLauncher", targets: ["MacBoxLauncher"])
    ],
    targets: [
        .target(name: "MacBoxLauncherCore"),
        .executableTarget(name: "MacBoxLauncher", dependencies: ["MacBoxLauncherCore"]),
        .testTarget(name: "MacBoxLauncherCoreTests", dependencies: ["MacBoxLauncherCore"])
    ]
)
