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
    ],
    targets: [
        .target(name: "XRCKit"),
        // Virtual remotes for tests, previews and demos. Depends on XRCKit; XRCKit never depends on it.
        .target(name: "XRCKitTesting", dependencies: ["XRCKit"]),
        .testTarget(name: "XRCKitTests", dependencies: ["XRCKit", "XRCKitTesting"]),
        // XRCKitTesting through its public API only, as a developer uses it.
        .testTarget(name: "XRCKitTestingTests", dependencies: ["XRCKit", "XRCKitTesting"]),
    ]
)
