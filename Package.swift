// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tether",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "RemoteCore", targets: ["RemoteCore"]),
        .library(name: "RemoteTransport", targets: ["RemoteTransport"]),
        .library(name: "RemoteClient", targets: ["RemoteClient"]),
        .library(name: "HelperCore", targets: ["HelperCore"]),
        .executable(name: "TetherHelper", targets: ["TetherHelper"]),
        .executable(name: "remote-hook", targets: ["RemoteHook"]),
        .executable(name: "tether-tools", targets: ["TetherTools"]),
        .executable(name: "tether-brain", targets: ["TetherBrain"]),
        .executable(name: "tether-chrome", targets: ["TetherChrome"]),
        .executable(name: "FakeHelper", targets: ["FakeHelper"]),
    ],
    targets: [
        .target(name: "RemoteCore"),
        .target(name: "RemoteTransport", dependencies: ["RemoteCore"]),
        .target(name: "MacTools", dependencies: ["RemoteCore"]),
        .target(name: "ToolKit", dependencies: ["MacTools", "RemoteCore"]),
        .executableTarget(name: "TetherTools", dependencies: ["ToolKit"]),
        .executableTarget(name: "TetherBrain", dependencies: ["ToolKit", "RemoteCore"]),
        .executableTarget(name: "TetherChrome", dependencies: ["RemoteCore"]),
        .target(name: "HelperCore", dependencies: ["RemoteCore", "RemoteTransport", "MacTools"]),
        .target(name: "RemoteClient", dependencies: ["RemoteCore", "RemoteTransport"]),
        .executableTarget(name: "TetherHelper", dependencies: ["HelperCore", "RemoteClient", "MacTools"],
                          exclude: ["Info.plist", "Tether.entitlements", "AppIcon.icns"]),
        .executableTarget(name: "RemoteHook", dependencies: ["RemoteCore"], path: "Sources/RemoteHook"),
        .executableTarget(name: "FakeHelper", dependencies: ["HelperCore"]),
        .testTarget(name: "RemoteCoreTests", dependencies: ["RemoteCore"]),
        .testTarget(name: "MacToolsTests", dependencies: ["MacTools"]),
        .testTarget(name: "RemoteTransportTests", dependencies: ["RemoteTransport"]),
        .testTarget(name: "HelperCoreTests", dependencies: ["HelperCore"], resources: [.copy("Fixtures")]),
        .testTarget(name: "RemoteClientTests", dependencies: ["RemoteClient"]),
        .testTarget(name: "IntegrationTests", dependencies: ["HelperCore", "RemoteClient"]),
    ]
)
