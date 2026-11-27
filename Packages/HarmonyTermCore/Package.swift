// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "HarmonyTermCore",
    platforms: [
        .macOS("26.0"),
    ],
    products: [
        .library(
            name: "HarmonyTermCore",
            targets: ["HarmonyTermCore"]
        ),
    ],
    targets: [
        .target(
            name: "HarmonyTermCore"
        ),
    ],
    swiftLanguageModes: [.v6]
)
