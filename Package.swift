// swift-tools-version: 6.0
import PackageDescription

let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "SpeedRacer",
    platforms: [.macOS(.v14)],
    targets: [
        // Everything that is not UI: hardware detection, estimates, repositories, engine control.
        .target(name: "SpeedRacerCore", swiftSettings: swift5),
        // The SwiftUI app.
        .executableTarget(name: "SpeedRacer", dependencies: ["SpeedRacerCore"], swiftSettings: swift5),
        // Command-line probe of the same core, for checking estimates and repositories without the UI.
        .executableTarget(name: "srcheck", dependencies: ["SpeedRacerCore"], swiftSettings: swift5),
        .testTarget(name: "SpeedRacerCoreTests", dependencies: ["SpeedRacerCore"], swiftSettings: swift5),
        // Renders the app's windows to images, for looking at the UI without launching it.
        .testTarget(name: "SpeedRacerAppTests", dependencies: ["SpeedRacer", "SpeedRacerCore"], swiftSettings: swift5),
    ]
)
