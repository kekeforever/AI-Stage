// swift-tools-version: 5.9
import Foundation
import PackageDescription

let cltTestingPlugin = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
let testSwiftSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: cltTestingPlugin)
    ? [.unsafeFlags(["-Xfrontend", "-load-resolved-plugin", "-Xfrontend", "\(cltTestingPlugin)##TestingMacros"])]
    : []

let package = Package(
    name: "AIStage",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "AIStageCore", targets: ["AIStageCore"]),
        .executable(name: "AIStageApp", targets: ["AIStageApp"])
    ],
    targets: [
        .target(
            name: "AIStageCore",
            resources: [.process("clients.json")]
        ),
        .executableTarget(
            name: "AIStageApp",
            dependencies: ["AIStageCore"]
        ),
        .testTarget(
            name: "AIStageCoreTests",
            dependencies: ["AIStageCore"],
            swiftSettings: testSwiftSettings
        )
    ]
)
