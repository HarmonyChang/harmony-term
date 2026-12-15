// swift-tools-version: 6.2

import Foundation
import PackageDescription

let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let localTestsPath = packageDir
    .appendingPathComponent("Tests", isDirectory: true)
    .appendingPathComponent("HarmonyTermCoreTests", isDirectory: true)
    .path

var packageTargets: [Target] = [
    .target(
        name: "HarmonyTermCore"
    ),
]

if FileManager.default.fileExists(atPath: localTestsPath) {
    packageTargets.append(
        .testTarget(
            name: "HarmonyTermCoreTests",
            dependencies: ["HarmonyTermCore"]
        )
    )
}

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
    targets: packageTargets,
    swiftLanguageModes: [.v6]
)
