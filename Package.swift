// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "XRCKit",
    platforms: [
        .iOS(.v18),
        // macOS is declared so that the package builds and its tests run on a Mac.
        // It is not a supported platform yet.
        .macOS(.v15),
    ],
    products: [
        .library(name: "XRCKit", targets: ["XRCKit"]),
        .library(name: "XRCKitTesting", targets: ["XRCKitTesting"]),
        // An optional, ready-made SwiftUI interface for an XRC remote (iOS). XRCKit never depends on it.
        .library(name: "XRCKitUI", targets: ["XRCKitUI"]),
    ],
    targets: [
        .target(name: "XRCKit"),
        // Virtual remotes for tests, previews and demos. Depends on XRCKit; XRCKit never depends on it.
        .target(name: "XRCKitTesting", dependencies: ["XRCKit"]),
        // The SwiftUI dashboard of XRCDemo, for any app. iOS only: on other platforms the module is empty.
        .target(name: "XRCKitUI", dependencies: ["XRCKit"]),
        .testTarget(name: "XRCKitTests", dependencies: ["XRCKit", "XRCKitTesting"]),
        // XRCKitTesting through its public API only, as a developer uses it.
        .testTarget(name: "XRCKitTestingTests", dependencies: ["XRCKit", "XRCKitTesting"]),
        // Runs on iOS (Simulator): `xcodebuild test -scheme XRCKit-Package`. Empty on macOS.
        .testTarget(name: "XRCKitUITests", dependencies: ["XRCKitUI", "XRCKit", "XRCKitTesting"]),
    ]
)
