// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AgentBar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "AgentBarCore", targets: ["AgentBarCore"]),
        .executable(name: "AgentBar", targets: ["AgentBarApp"])
    ],
    targets: [
        .target(
            name: "AgentBarCore",
            path: "Sources/AgentBarCore",
            resources: [.copy("Resources")]
        ),
        .executableTarget(
            name: "AgentBarApp",
            dependencies: ["AgentBarCore"],
            path: "Sources/AgentBarApp"
        ),
        .executableTarget(
            name: "agent-bar-tests",
            dependencies: ["AgentBarCore"],
            path: "Tests/AgentBarTests"
        )
    ]
)
