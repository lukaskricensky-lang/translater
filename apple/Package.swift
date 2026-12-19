// swift-tools-version: 6.0

import Foundation
import PackageDescription

let cltTestingPluginPath = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testSwiftSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: cltTestingPluginPath)
    ? [.unsafeFlags(["-plugin-path", cltTestingPluginPath])]
    : []

let package = Package(
    name: "TranslaterApple",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
    ],
    products: [
        .library(
            name: "TranslaterCore",
            targets: ["TranslaterCore"]
        ),
        .executable(
            name: "translater-cli",
            targets: ["TranslaterCLI"]
        ),
        .executable(
            name: "TranslaterMac",
            targets: ["TranslaterMac"]
        ),
    ],
    targets: [
        .target(
            name: "TranslaterCore"
        ),
        .executableTarget(
            name: "TranslaterCLI",
            dependencies: ["TranslaterCore"]
        ),
        .executableTarget(
            name: "TranslaterMac",
            dependencies: ["TranslaterCore"]
        ),
        .testTarget(
            name: "TranslaterCoreTests",
            dependencies: ["TranslaterCore"],
            swiftSettings: testSwiftSettings
        ),
    ]
)
