// swift-tools-version:5.9
import PackageDescription

// Tests for the app's Track logic without a phone or Xcode project:
//   cd ios/CoreTests && swift test
// Sources/TrackCore is a link to ../OpenHaldex/Track/Core.
let package = Package(
    name: "TrackCore",
    targets: [
        .target(name: "TrackCore"),
        .testTarget(name: "TrackCoreTests", dependencies: ["TrackCore"]),
    ]
)
