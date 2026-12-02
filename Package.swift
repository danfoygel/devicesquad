// swift-tools-version:5.9
// DeviceSquad: a menubar app over the iPhones and iPads paired with this Mac. Build it with ./build.sh (an .app bundle),
// not `swift run` (a menubar app needs its bundle). Test it with `swift test`
// (and Long Shot in the iOS Simulator with `DEVICESQUAD_SIMULATOR_TESTS=1 swift test --filter SimulatorTests`).
import PackageDescription

let package = Package(
    name: "DeviceSquad",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "DeviceSquad", path: "Sources/DeviceSquad"),
        .testTarget(name: "DeviceSquadTests", dependencies: ["DeviceSquad"], path: "Tests/DeviceSquadTests"),
        // Long Shot against real iOS rendering in the iOS Simulator: skipped unless DEVICESQUAD_SIMULATOR_TESTS=1.
        .testTarget(name: "SimulatorTests", dependencies: ["DeviceSquad"], path: "Tests/SimulatorTests"),
    ]
)
