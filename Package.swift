// swift-tools-version: 6.0
import PackageDescription

let settings: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
  name: "Reef",
  platforms: [.macOS(.v15)],
  targets: [
    .target(name: "ReefCore", swiftSettings: settings),
    .executableTarget(name: "Reef", dependencies: ["ReefCore"], swiftSettings: settings),
    // Plain executable instead of XCTest: that needs full Xcode, this doesn't.
    .executableTarget(name: "reefcheck", dependencies: ["ReefCore"], swiftSettings: settings),
  ]
)
