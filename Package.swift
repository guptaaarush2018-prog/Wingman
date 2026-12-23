// swift-tools-version: 6.0
import PackageDescription

// WINGMAN_DEV=1 adds a local command-line driver used for live tests. Normal builds leave it out,
// so another program can't borrow this app's Accessibility permission.
let dev = Context.environment["WINGMAN_DEV"] == "1"

let package = Package(
    name: "Wingman",
    platforms: [.macOS("27.0")],
    targets: [
        .target(name: "WingmanCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "Wingman", dependencies: ["WingmanCore"],
                          swiftSettings: [.swiftLanguageMode(.v5)] + (dev ? [.define("DEV")] : [])),
        .testTarget(name: "WingmanCoreTests", dependencies: ["WingmanCore"],
                    swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
