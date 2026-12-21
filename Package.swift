// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PasteArc",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "PasteArc", targets: ["PasteArcApp"]),
        .library(name: "CoreModels", targets: ["CoreModels"]),
        .library(name: "PrivacyShield", targets: ["PrivacyShield"]),
        .library(name: "StorageEngine", targets: ["StorageEngine"]),
        .library(name: "ClipboardEngine", targets: ["ClipboardEngine"]),
        .library(name: "ContentIntelligence", targets: ["ContentIntelligence"]),
        .library(name: "PasteDispatch", targets: ["PasteDispatch"]),
        .library(name: "AppCore", targets: ["AppCore"]),
        .library(name: "DesignSystem", targets: ["DesignSystem"]),
        .library(name: "PlatformServices", targets: ["PlatformServices"])
    ],
    dependencies: [
        .package(path: "Vendor/HighlightSwift"),
        .package(path: "Vendor/swift-markdown-ui")
    ],
    targets: [
        // MARK: - Domain Layer (Zero Dependencies)
        .target(
            name: "CoreModels",
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
        ),

        // MARK: - Engine & Intelligence Layers
        .target(
            name: "PrivacyShield",
            dependencies: ["CoreModels"],
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
        ),
        .target(
            name: "StorageEngine",
            dependencies: ["CoreModels"],
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(
            name: "ClipboardEngine",
            dependencies: ["CoreModels", "PrivacyShield", "StorageEngine"],
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
        ),
        .target(
            name: "ContentIntelligence",
            dependencies: ["CoreModels"],
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
        ),
        .target(
            name: "PasteDispatch",
            dependencies: ["CoreModels", "StorageEngine"],
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
        ),

        // MARK: - Unified Orchestration Core (Decoupled from AppKit Windows)
        .target(
            name: "AppCore",
            dependencies: [
                "CoreModels",
                "PrivacyShield",
                "StorageEngine",
                "ClipboardEngine",
                "ContentIntelligence",
                "PasteDispatch"
            ],
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
        ),

        // MARK: - UI Foundation Layer (Zero Domain Coupling)
        .target(
            name: "DesignSystem",
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
        ),

        // MARK: - macOS Platform Services & Resilience Layer
        .target(
            name: "PlatformServices",
            dependencies: [
                "CoreModels",
                "PrivacyShield",
                "StorageEngine",
                "ContentIntelligence",
                "AppCore",
                "DesignSystem"
            ],
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
        ),

        // MARK: - Vendored MIT Binary Frameworks
        .binaryTarget(
            name: "Sparkle",
            path: "Vendor/Sparkle.xcframework"
        ),

        // MARK: - Application Target
        .executableTarget(
            name: "PasteArcApp",
            dependencies: [
                "CoreModels",
                "PrivacyShield",
                "StorageEngine",
                "ClipboardEngine",
                "ContentIntelligence",
                "PasteDispatch",
                "AppCore",
                "DesignSystem",
                "PlatformServices",
                "Sparkle",
                .product(name: "HighlightSwift", package: "HighlightSwift"),
                .product(name: "MarkdownUI", package: "swift-markdown-ui")
            ],
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
        ),

        // MARK: - Standalone Reliability & Chaos Verifier (Runs under CommandLineTools & Xcode)
        .executableTarget(
            name: "PasteArcReliabilityVerifier",
            dependencies: [
                "CoreModels",
                "PrivacyShield",
                "StorageEngine",
                "ClipboardEngine",
                "ContentIntelligence",
                "PasteDispatch",
                "AppCore",
                "DesignSystem",
                "PlatformServices"
            ],
            path: "Sources/ReliabilityVerifier",
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
        ),

        // MARK: - Test Targets
        .testTarget(
            name: "CoreModelsTests",
            dependencies: ["CoreModels"]
        ),
        .testTarget(
            name: "PrivacyShieldTests",
            dependencies: ["CoreModels", "PrivacyShield"]
        ),
        .testTarget(
            name: "StorageEngineTests",
            dependencies: ["CoreModels", "StorageEngine"]
        ),
        .testTarget(
            name: "ClipboardEngineTests",
            dependencies: ["CoreModels", "PrivacyShield", "StorageEngine", "ClipboardEngine", "PasteDispatch"]
        ),
        .testTarget(
            name: "ContentIntelligenceTests",
            dependencies: ["CoreModels", "ContentIntelligence"]
        ),
        .testTarget(
            name: "AppCoreTests",
            dependencies: ["CoreModels", "StorageEngine", "AppCore"]
        )
    ]
)
