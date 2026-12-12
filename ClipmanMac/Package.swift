// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ClipmanMac",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "ClipmanCore", targets: ["ClipmanCore"]),
        .executable(name: "ClipVault", targets: ["ClipVault"])
    ],
    dependencies: [],
    targets: [
        .systemLibrary(name: "CZlib"),
        .systemLibrary(name: "CCommonCrypto"),
        .target(
            name: "ClipmanCore",
            dependencies: [
                "CZlib",
                "CCommonCrypto"
            ],
            linkerSettings: [
                .linkedFramework("Security"),
                .linkedLibrary("z")
            ]
        ),
        .executableTarget(
            name: "ClipVault",
            dependencies: [
                "ClipmanCore"
            ],
            path: "Sources/Clipman",
            exclude: [
                "Resources"
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("Security")
            ]
        ),
        .executableTarget(
            name: "ClipmanCodecSmoke",
            dependencies: [
                "ClipmanCore"
            ]
        ),
        .executableTarget(
            name: "ClipmanSyncSmoke",
            dependencies: [
                "ClipmanCore"
            ]
        ),
        .executableTarget(
            name: "ClipmanFileHistorySmoke",
            dependencies: [
                "ClipmanCore"
            ]
        ),
        .testTarget(
            name: "ClipmanCoreTests",
            dependencies: [
                "ClipmanCore"
            ]
        ),
        .testTarget(name: "ClipmanAppTests", dependencies: ["ClipVault"])
    ]
)
