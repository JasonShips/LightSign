// swift-tools-version: 5.10
import PackageDescription
let package = Package(
    name: "LightSign",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "SafeZip", linkerSettings: [.linkedLibrary("archive")]),
        .target(name: "SignCore", dependencies: ["SafeZip"]),
        .executableTarget(name: "LightSign", dependencies: ["SignCore"]),
        .testTarget(name: "SignCoreTests", dependencies: ["SignCore", "LightSign"])
    ]
)
