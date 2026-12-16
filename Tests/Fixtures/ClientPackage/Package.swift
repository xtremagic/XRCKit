// swift-tools-version: 6.0
// A separate package that uses XRCKit as a client would: it checks the public API from outside, the
// maintenance channel (`@_spi(XRCMaintenance)`) across package boundaries, as the official maintenance app
// uses it, and XRCKitTesting as a developer's tests use it. Not part of the XRCKit products.
import PackageDescription

let package = Package(
    name: "ClientPackage",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "MaintenanceClient", targets: ["MaintenanceClient"]),
        .library(name: "PublicClient", targets: ["PublicClient"]),
        .library(name: "TestingClient", targets: ["TestingClient"]),
    ],
    dependencies: [
        .package(name: "XRCKit", path: "../../.."),
    ],
    targets: [
        .target(name: "MaintenanceClient", dependencies: ["XRCKit"]),
        .target(name: "PublicClient", dependencies: ["XRCKit"]),
        // App code uses XRCKit only; the documentation snippets use XRCKitTesting.
        .target(name: "TestingClient", dependencies: ["XRCKit", .product(name: "XRCKitTesting", package: "XRCKit")]),
        .testTarget(name: "ClientPackageTests", dependencies: ["MaintenanceClient", "PublicClient", "XRCKit"]),
        .testTarget(name: "TestingClientTests",
                    dependencies: ["TestingClient", "XRCKit", .product(name: "XRCKitTesting", package: "XRCKit")]),
    ]
)
