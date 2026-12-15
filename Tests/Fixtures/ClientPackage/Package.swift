// swift-tools-version: 6.0
// A separate package that uses XRCKit as a client would: it checks the public API from outside, and the
// maintenance channel (`@_spi(XRCMaintenance)`) across package boundaries, as the official maintenance app
// uses it. Not part of the XRCKit product.
import PackageDescription

let package = Package(
    name: "ClientPackage",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "MaintenanceClient", targets: ["MaintenanceClient"]),
        .library(name: "PublicClient", targets: ["PublicClient"]),
    ],
    dependencies: [
        .package(name: "XRCKit", path: "../../.."),
    ],
    targets: [
        .target(name: "MaintenanceClient", dependencies: ["XRCKit"]),
        .target(name: "PublicClient", dependencies: ["XRCKit"]),
        .testTarget(name: "ClientPackageTests", dependencies: ["MaintenanceClient", "PublicClient", "XRCKit"]),
    ]
)
