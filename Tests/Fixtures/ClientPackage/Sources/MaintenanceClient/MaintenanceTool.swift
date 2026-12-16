import Foundation
@_spi(XRCMaintenance) import XRCKit

/// A maintenance feature built on the maintenance channel, as the official maintenance app does. Its public
/// API exposes no SPI type.
@MainActor
public final class MaintenanceTool {
    private let remote: XRCRemote

    public init(remote: XRCRemote) {
        self.remote = remote
    }

    /// Reads a characteristic through a short maintenance session; throws when not connected.
    public func readRaw(_ characteristic: UUID) async throws(XRCError) -> Data {
        let session = try await remote.beginMaintenanceSession()
        defer { session.end() }
        return try await session.read(characteristic)
    }

    /// Writes `data` in packets the connection carries in one exchange, through a short maintenance session.
    public func writeInPackets(_ data: Data, to characteristic: UUID) async throws(XRCError) {
        let session = try await remote.beginMaintenanceSession()
        defer { session.end() }
        let length = try session.maximumWriteLength()
        var offset = data.startIndex
        while offset < data.endIndex {
            let end = data.index(offset, offsetBy: length, limitedBy: data.endIndex) ?? data.endIndex
            try await session.write(data[offset..<end], to: characteristic)
            offset = end
        }
    }
}
