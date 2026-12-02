// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AppVolume",
    platforms: [.macOS("14.4")],
    targets: [
        .executableTarget(
            name: "AppVolume",
            path: "Sources/AppVolume",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
            ]
        )
    ]
)
