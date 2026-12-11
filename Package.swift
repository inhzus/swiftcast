// swift-tools-version: 6.2
import PackageDescription

// Features are plugins: each is a target that depends only on SwiftCastPluginKit, and the app
// lists them in `PluginRegistry`. A plugin can't see the app or another plugin.
let package = Package(
    name: "SwiftCast",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "SwiftCastPluginKit"),
        .target(name: "AppsPlugin", dependencies: ["SwiftCastPluginKit"]),
        .target(name: "CalculatorPlugin", dependencies: ["SwiftCastPluginKit"]),
        .target(name: "ClipboardPlugin", dependencies: ["SwiftCastPluginKit"]),
        .target(name: "SystemSettingsPlugin", dependencies: ["SwiftCastPluginKit"]),
        .target(name: "MenuBarPlugin", dependencies: ["SwiftCastPluginKit"]),
        .target(name: "EmojiPlugin", dependencies: ["SwiftCastPluginKit"], resources: [.process("Resources")]),
        .target(name: "SwiftCastCore", dependencies: ["SwiftCastPluginKit"]),
        .executableTarget(name: "SwiftCast", dependencies: [
            "SwiftCastCore", "SwiftCastPluginKit", "AppsPlugin", "CalculatorPlugin", "ClipboardPlugin",
            "SystemSettingsPlugin", "MenuBarPlugin", "EmojiPlugin",
        ]),
        .testTarget(name: "SwiftCastCoreTests", dependencies: ["SwiftCastCore", "SwiftCastPluginKit"]),
        .testTarget(name: "SwiftCastPluginKitTests", dependencies: ["SwiftCastPluginKit"]),
        .testTarget(name: "AppsPluginTests", dependencies: ["AppsPlugin", "SwiftCastPluginKit"]),
        .testTarget(name: "CalculatorPluginTests", dependencies: ["CalculatorPlugin", "SwiftCastPluginKit"]),
        .testTarget(name: "ClipboardPluginTests", dependencies: ["ClipboardPlugin", "SwiftCastPluginKit"]),
        .testTarget(name: "SystemSettingsPluginTests", dependencies: ["SystemSettingsPlugin", "SwiftCastPluginKit"]),
        .testTarget(name: "MenuBarPluginTests", dependencies: ["MenuBarPlugin", "SwiftCastPluginKit"]),
        .testTarget(name: "EmojiPluginTests", dependencies: ["EmojiPlugin", "SwiftCastPluginKit"]),
    ]
)
