// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Opti",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "OptiCore",
            path: "Sources/OptiCore"
        ),
        .executableTarget(
            name: "Opti",
            dependencies: ["OptiCore"],
            path: "Sources/Opti"
        ),
        .testTarget(
            name: "OptiTests",
            dependencies: ["OptiCore"],
            path: "Tests/OptiTests"
        ),
    ]
)
