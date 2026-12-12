// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "HelixHost",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "HelixHost",
            path: "Sources/HelixHost",
            swiftSettings: [.unsafeFlags(["-Ounchecked"])],
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudioKit"),
                .linkedFramework("Accelerate"),
            ]
        )
    ]
)
