// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Octopod",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Octopod", targets: ["Octopod"]),
        .executable(name: "mc-relay", targets: ["mc-relay"]),
        .executable(name: "octopod-agentd", targets: ["octopod-agentd"]),
        .executable(name: "octopod-mcp", targets: ["octopod-mcp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.99.4"),
        .package(url: "https://github.com/pointfreeco/swift-snapshot-testing", exact: "1.19.7"),
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        .target(name: "MCProtocol"),
        .target(name: "MCSocket", dependencies: ["MCProtocol"]),
        .target(name: "MCCore", dependencies: ["MCProtocol"]),
        .target(name: "MCPBridge", dependencies: ["MCProtocol", "MCSocket"]),
        .target(name: "MCHost", dependencies: ["MCProtocol", "MCSocket", "MCCore", "MCPBridge"]),
        .target(name: "MCClient", dependencies: ["MCProtocol", "MCSocket"]),
        // G5: the app's own restricted SSH key, host-key pinning and authorized_keys lines.
        .target(name: "MCAccess", dependencies: ["MCProtocol", "MCHost"]),
        // G5: the forced command behind the app's key (`mc-relay`).
        .target(name: "MCRelayKit", dependencies: ["MCProtocol"]),
        .target(name: "MCUpdate", dependencies: [.product(name: "Sparkle", package: "Sparkle")]),
        .target(
            name: "MCUI",
            dependencies: [
                "MCProtocol",
                "MCClient",
                "MCHost",
                "MCSocket",
                "MCUpdate",
                "MCAccess",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ]
        ),
        .executableTarget(name: "Octopod", dependencies: ["MCUI", "MCHost"]),
        .executableTarget(name: "mc-relay", dependencies: ["MCRelayKit"]),
        // The per-session broker that outlives the app. All logic is in MCHost (`Broker/`).
        .executableTarget(name: "octopod-agentd", dependencies: ["MCHost"]),
        .executableTarget(name: "octopod-mcp", dependencies: ["MCPBridge"]),
        .testTarget(name: "MCAccessTests", dependencies: ["MCAccess", "MCHost"]),
        .testTarget(name: "MCRelayKitTests", dependencies: ["MCRelayKit"]),
        .testTarget(name: "MCProtocolTests", dependencies: ["MCProtocol"]),
        .testTarget(name: "MCSocketTests", dependencies: ["MCSocket"]),
        .testTarget(name: "MCCoreTests", dependencies: ["MCCore"]),
        // Fixtures are read from disk by path (#filePath), not bundled.
        .testTarget(name: "MCHostTests", dependencies: ["MCHost", "MCPBridge"], exclude: ["Fixtures"]),
        // SharedPoolTests holds Dispatch's whole shared pool: in a process of its own, so no
        // other test waits on it (docs/technical/testing.md, "Slow CI runner").
        .testTarget(name: "MCHostPoolTests", dependencies: ["MCHost"]),
        .testTarget(name: "MCClientTests", dependencies: ["MCClient"]),
        .testTarget(
            name: "MCUpdateTests",
            dependencies: ["MCUpdate", .product(name: "Sparkle", package: "Sparkle")]
        ),
        .testTarget(
            name: "MCUITests",
            dependencies: [
                "MCUI",
                "MCHost",
                "MCSocket",
                "MCUpdate",
                "MCAccess",
                .product(name: "SnapshotTesting", package: "swift-snapshot-testing"),
            ],
            exclude: ["__Snapshots__", "Feel/__Snapshots__", "Reliability/__Snapshots__"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
