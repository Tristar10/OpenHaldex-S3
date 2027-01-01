// swift-tools-version:5.9
import PackageDescription

// Tests for the app's Track logic without a phone or Xcode project:
//   cd ios/CoreTests && swift test
// Sources/TrackCore is a link to ../OpenHaldex/Track/Core.
let package = Package(
    name: "TrackCore",
    targets: [
        // The search for the ideal line is slow without optimization.
        .target(name: "TrackCore", swiftSettings: [.unsafeFlags(["-O"])]),
        .testTarget(name: "TrackCoreTests", dependencies: ["TrackCore"]),
    ]
)
