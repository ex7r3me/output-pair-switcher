// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "UMCOutputSwitcher",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "UMCOutputSwitcher", targets: ["UMCOutputSwitcher"])
    ],
    targets: [
        .executableTarget(
            name: "UMCOutputSwitcher",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("Carbon")
            ]
        )
    ]
)
