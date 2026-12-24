// swift-tools-version: 6.2
import PackageDescription

let sqliteData = Target.Dependency.product(name: "SQLiteData", package: "sqlite-data")

// FLINT (with Arb), GMP and MPFR, built as static libraries by scripts/build-flint.sh.
let flintPrefix = Context.packageDirectory + "/.build/flint/Darwin-arm64"
let cFlint = Target.target(
    name: "CFlint",
    cSettings: [.unsafeFlags(["-I", flintPrefix + "/include"])],
    linkerSettings: [
        .unsafeFlags(["-L", flintPrefix + "/lib"]),
        .linkedLibrary("flint"), .linkedLibrary("mpfr"), .linkedLibrary("gmp"),
    ]
)

// Features are plugins: each depends on SwiftCastPluginKit and optionally SQLiteData. The app
// lists them in `PluginRegistry`. A plugin can't see the app or another plugin.
let package = Package(
    name: "SwiftCast",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/pointfreeco/sqlite-data", from: "1.13.0"),
        .package(url: "https://github.com/pointfreeco/swift-snapshot-testing", from: "1.19.7"),
    ],
    targets: [
        .target(name: "SwiftCastPluginKit", dependencies: [sqliteData]),
        .target(name: "AppsPlugin", dependencies: ["SwiftCastPluginKit", sqliteData]),
        cFlint,
        .target(name: "CalculatorCore", dependencies: ["CFlint"]),
        .target(name: "CalculatorPlugin", dependencies: ["SwiftCastPluginKit", "CalculatorCore"]),
        // Evaluates queries from standard input, for scripts/calculator-check.py.
        .executableTarget(name: "calc-eval", dependencies: ["CalculatorCore"], path: "Sources/CalcEval"),
        .target(name: "ClipboardPlugin", dependencies: ["SwiftCastPluginKit", sqliteData]),
        .target(name: "SnippetPlugin", dependencies: ["SwiftCastPluginKit", sqliteData]),
        .target(name: "SystemSettingsPlugin", dependencies: ["SwiftCastPluginKit"]),
        .target(name: "MenuBarPlugin", dependencies: ["SwiftCastPluginKit", sqliteData]),
        .target(name: "EmojiPlugin", dependencies: ["SwiftCastPluginKit", sqliteData], resources: [.process("Resources")]),
        .target(name: "SwiftCastCore", dependencies: ["SwiftCastPluginKit", sqliteData]),
        .executableTarget(name: "SwiftCast", dependencies: [
            "SwiftCastCore", "SwiftCastPluginKit", "AppsPlugin", "CalculatorPlugin", "ClipboardPlugin",
            "SnippetPlugin", "SystemSettingsPlugin", "MenuBarPlugin", "EmojiPlugin",
        ]),
        .testTarget(
            name: "SwiftCastTests",
            dependencies: [
                "SwiftCast", "SwiftCastCore", "SwiftCastPluginKit", sqliteData,
                "CalculatorPlugin", "SnippetPlugin", "EmojiPlugin",
                .product(name: "SnapshotTesting", package: "swift-snapshot-testing"),
            ],
            exclude: ["__Snapshots__"]
        ),
        .testTarget(name: "SwiftCastCoreTests", dependencies: ["SwiftCastCore", "SwiftCastPluginKit", sqliteData]),
        .testTarget(name: "SwiftCastPluginKitTests", dependencies: ["SwiftCastPluginKit", sqliteData]),
        .testTarget(name: "AppsPluginTests", dependencies: ["AppsPlugin", "SwiftCastPluginKit", sqliteData]),
        .testTarget(name: "CalculatorCoreTests", dependencies: ["CalculatorCore"]),
        .testTarget(name: "CalculatorPluginTests", dependencies: ["CalculatorPlugin", "SwiftCastPluginKit"]),
        .testTarget(name: "ClipboardPluginTests", dependencies: ["ClipboardPlugin", "SwiftCastPluginKit"]),
        .testTarget(name: "SnippetPluginTests", dependencies: ["SnippetPlugin", "SwiftCastPluginKit", sqliteData]),
        .testTarget(name: "SystemSettingsPluginTests", dependencies: ["SystemSettingsPlugin", "SwiftCastPluginKit"]),
        .testTarget(name: "MenuBarPluginTests", dependencies: ["MenuBarPlugin", "SwiftCastPluginKit"]),
        .testTarget(name: "EmojiPluginTests", dependencies: ["EmojiPlugin", "SwiftCastPluginKit"]),
    ]
)
