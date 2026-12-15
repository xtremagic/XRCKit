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
    ],
    targets: [
        .target(name: "XRCKit"),
        .testTarget(name: "XRCKitTests", dependencies: ["XRCKit"]),
    ]
)
