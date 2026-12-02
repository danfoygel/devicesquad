// swift-tools-version:5.9
// DeviceSquad: a menubar app over the iPhones and iPads paired with this Mac. Build it with ./build.sh (an .app bundle),
// not `swift run` (a menubar app needs its bundle). Test it with `swift test`.
import PackageDescription

let package = Package(
    name: "DeviceSquad",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "DeviceSquad", path: "Sources/DeviceSquad"),
        // StatusBars: the top right of Simulator screenshots, for reading the battery from.
        .testTarget(name: "DeviceSquadTests", dependencies: ["DeviceSquad"], path: "Tests/DeviceSquadTests",
                    resources: [.copy("StatusBars")]),
    ]
)
