import Foundation
@_spi(XRCExtensions) import XRCKit

/// A public feature built on the extension point. Its public API doesn't expose any SPI type: the
/// conformance to `XRCRemoteExtension` lives in an internal adapter.
@MainActor
public final class DemoAddOn {
    public private(set) var isAttached = false
    public private(set) var connections = 0
    private let adapter: Adapter

    private init() {
        adapter = Adapter()
        adapter.owner = self
    }

    /// Installs the add-on on `remote`, or returns the one already installed.
    public static func installed(on remote: XRCRemote) -> DemoAddOn {
        if let existing = remote.installedExtension(Adapter.self)?.owner { return existing }
        let addOn = DemoAddOn()
        remote.install(addOn.adapter)
        return addOn
    }

    /// Reads an attribute through the link; throws when not connected.
    public func readSomething() async throws(XRCError) -> Data {
        guard let link = adapter.link else { throw .notConnected }
        return try await link.read(XRCAttributeID(UUID(uuidString: "00000000-1111-2222-3333-444444444444")!))
    }

    @MainActor
    final class Adapter: XRCRemoteExtension {
        weak var owner: DemoAddOn?
        var link: (any XRCExtensionLink)?
        var handlesLegacyFirmware: Bool { true }

        func prepare(_ link: any XRCExtensionLink) {
            self.link = link
            owner?.isAttached = true
            owner?.connections += 1
        }

        func linkDidClose() {
            link = nil
            owner?.isAttached = false
        }
    }
}
