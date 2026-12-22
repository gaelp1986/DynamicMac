// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DynamicMac",
    platforms: [.macOS(.v14)],
    targets: [
        // The equalizer's sound processing. In C because it runs on the audio thread, where Swift may allocate or lock.
        .target(name: "EQCore", cSettings: [.unsafeFlags(["-O2"])], linkerSettings: [.linkedFramework("CoreAudio")]),
        .executableTarget(name: "DynamicMac", dependencies: ["EQCore"]),
    ]
)
