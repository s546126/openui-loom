// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "openui-loom",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "OpenUILoomCore",
            targets: ["OpenUILoomCore"]
        ),
        .library(
            name: "OpenUILoom",
            targets: ["OpenUILoom"]
        ),
        .executable(
            name: "openui-loom-cli",
            targets: ["OpenUILoomCLI"]
        ),
        .executable(
            name: "OpenUILoomDemo",
            targets: ["OpenUILoomDemo"]
        ),
    ],
    dependencies: [
        // Verified upstream OpenUI Lang 1.0 Swift package (main @ d86e74b85c07b0fcf07363502954471493cf2c71)
        .package(
            url: "https://github.com/thesysdev/openui.git",
            revision: "d86e74b85c07b0fcf07363502954471493cf2c71"
        ),
        // Verified upstream Telegram Loom native macOS UI engine (main @ 992a6b318ec7c17c8c1a68c4b52f4710b2047d42)
        .package(
            url: "https://github.com/TelegramMessenger/Loom.git",
            revision: "992a6b318ec7c17c8c1a68c4b52f4710b2047d42"
        ),
    ],
    targets: [
        // Pure Swift, zero AppKit dependency: OpenUI Lang 1.0 -> Loom .loom compiler & streaming session
        .target(
            name: "OpenUILoomCore",
            dependencies: [
                .product(name: "OpenUILang", package: "openui"),
                .product(name: "LoomCore", package: "Loom"),
                .product(name: "LoomCompiler", package: "Loom"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
        // macOS LoomUI rendering host wrapping LoomView (Core Animation + Metal + untrusted sandbox)
        .target(
            name: "OpenUILoom",
            dependencies: [
                "OpenUILoomCore",
                .product(name: "OpenUILang", package: "openui"),
                .product(name: "LoomCore", package: "Loom"),
                .product(name: "LoomCompiler", package: "Loom"),
                .product(name: "LoomUI", package: "Loom"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
        // CLI compiler, streaming benchmark, and loomc check/test/shot exporter
        .executableTarget(
            name: "OpenUILoomCLI",
            dependencies: [
                "OpenUILoomCore",
                .product(name: "LoomCore", package: "Loom"),
                .product(name: "LoomCompiler", package: "Loom"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
        // macOS native demo app with offline 3-scenario streaming playback & live OpenAI-compatible mode
        .executableTarget(
            name: "OpenUILoomDemo",
            dependencies: [
                "OpenUILoomCore",
                "OpenUILoom",
                .product(name: "LoomCore", package: "Loom"),
                .product(name: "LoomUI", package: "Loom"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
        // Comprehensive unit test suite
        .testTarget(
            name: "OpenUILoomTests",
            dependencies: [
                "OpenUILoomCore",
                .product(name: "OpenUILang", package: "openui"),
                .product(name: "LoomCore", package: "Loom"),
                .product(name: "LoomCompiler", package: "Loom"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
        // macOS-only UI & integration test suite (focus, charts, SSE streaming)
        .testTarget(
            name: "OpenUILoomUITests",
            dependencies: [
                "OpenUILoomCore",
                "OpenUILoom",
                .product(name: "OpenUILang", package: "openui"),
                .product(name: "LoomCore", package: "Loom"),
                .product(name: "LoomCompiler", package: "Loom"),
                .product(name: "LoomUI", package: "Loom"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
    ]
)

#if !os(macOS)
let portableProducts: Set<String> = ["OpenUILoomCore", "openui-loom-cli"]
let portableTargets: Set<String> = ["OpenUILoomCore", "OpenUILoomCLI", "OpenUILoomTests"]
package.products = package.products.filter { portableProducts.contains($0.name) }
package.targets = package.targets.filter { portableTargets.contains($0.name) }
#endif
