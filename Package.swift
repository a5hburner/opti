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
            path: "Sources/Opti",
            // Apple's on-device model only exists on macOS 26+; link it weakly so Opti still opens on macOS 14 and 15.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-weak_framework", "-Xlinker", "FoundationModels",
                                          "-Xlinker", "-weak_framework", "-Xlinker", "Translation"])]
        ),
        .executableTarget(
            name: "opti-mcp",
            dependencies: ["OptiCore"],
            path: "Sources/OptiMCP",
            linkerSettings: [.unsafeFlags(["-Xlinker", "-weak_framework", "-Xlinker", "FoundationModels",
                                          "-Xlinker", "-weak_framework", "-Xlinker", "Translation"])]
        ),
        .testTarget(
            name: "OptiTests",
            dependencies: ["OptiCore"],
            path: "Tests/OptiTests"
        ),
    ]
)
