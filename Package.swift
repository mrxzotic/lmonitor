// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "lmonitor",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "lmonitor", targets: ["lmonitor"])
    ],
    targets: [
        .target(
            name: "LMonitorCore",
            path: "Sources/LMonitorCore"
        ),
        .executableTarget(
            name: "lmonitor",
            dependencies: ["LMonitorCore"],
            path: "Sources/lmonitor"
        ),
        .executableTarget(
            name: "LMonitorSelfTest",
            dependencies: ["LMonitorCore"],
            path: "Sources/LMonitorSelfTest"
        )
    ]
)
