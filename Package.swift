// swift-tools-version: 6.0
// net-monitor: a read-only monitor for an all-UniFi home network.
// Targeted toolchain: Swift 6.4.4 / Xcode 27.3; deployment target macOS 15 (decision D13).
import PackageDescription

let package = Package(
    name: "NetMonitor",
    platforms: [.macOS(.v15)],
    products: [
        // Pure core: decoding, topology, filters, status, events, schedules and map layout.
        // No SwiftUI, AppKit, networking, file access or wall-clock reads.
        .library(name: "NetMonCore", targets: ["NetMonCore"]),
        // OS services behind injectable protocols: HTTP, ping, clock, storage, credentials.
        .library(name: "NetMonServices", targets: ["NetMonServices"]),
        // The SwiftUI/AppKit shell. project.yml builds the signed app from the same sources.
        .executable(name: "NetMonApp", targets: ["NetMonApp"])
    ],
    dependencies: [
        .package(url: "https://github.com/jsglazer/devstyle", exact: "1.0.10")
    ],
    targets: [
        .target(name: "NetMonCore", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(
            name: "NetMonServices",
            dependencies: ["NetMonCore"],
            resources: [.copy("Replay/Sample")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "NetMonApp",
            dependencies: ["NetMonCore", "NetMonServices", .product(name: "DevStyleKit", package: "devstyle")],
            exclude: ["Assets.xcassets"], // the app icon: only the Xcode app uses it
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(name: "NetMonCoreTests", dependencies: ["NetMonCore"], swiftSettings: [.swiftLanguageMode(.v6)]),
        .testTarget(
            name: "NetMonServicesTests",
            dependencies: ["NetMonServices", "NetMonCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        )
    ]
)
