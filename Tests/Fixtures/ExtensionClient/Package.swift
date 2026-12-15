// swift-tools-version: 6.0
// A separate package that uses XRCKit as a client would: it checks the public API from outside, and the
// extension point (`@_spi(XRCExtensions)`) across package boundaries. Not part of the XRCKit product.
import PackageDescription

let package = Package(
    name: "ExtensionClient",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "ExtensionClient", targets: ["ExtensionClient"]),
        .library(name: "PublicClient", targets: ["PublicClient"]),
    ],
    dependencies: [
        .package(name: "XRCKit", path: "../../.."),
    ],
    targets: [
        .target(name: "ExtensionClient", dependencies: ["XRCKit"]),
        .target(name: "PublicClient", dependencies: ["XRCKit"]),
        .testTarget(name: "ExtensionClientTests", dependencies: ["ExtensionClient", "PublicClient", "XRCKit"]),
    ]
)
