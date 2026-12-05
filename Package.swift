// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MonitorSound",
    platforms: [.macOS(.v13)],
    targets: [
        .target(
            name: "MonitorSoundCore",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreAudio"), .linkedFramework("AudioToolbox")]
        ),
        .executableTarget(
            name: "MonitorSound",
            dependencies: ["MonitorSoundCore"]
        ),
        .testTarget(
            name: "MonitorSoundCoreTests",
            dependencies: ["MonitorSoundCore"]
        ),
    ]
)
