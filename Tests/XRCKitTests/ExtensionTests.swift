import Foundation
import Testing
@_spi(XRCExtensions) @testable import XRCKit

/// An attribute made up for these tests.
private let demoAttribute = UUID(uuidString: "00000000-1111-2222-3333-444444444444")!

@MainActor
private final class DemoExtension: XRCRemoteExtension {
    var handlesLegacyFirmware: Bool
    private(set) var link: (any XRCExtensionLink)?
    private(set) var prepared = 0
    private(set) var closed = 0
    private(set) var received: [Data] = []

    init(handlesLegacyFirmware: Bool) {
        self.handlesLegacyFirmware = handlesLegacyFirmware
    }

    func prepare(_ link: any XRCExtensionLink) {
        prepared += 1
        self.link = link
    }

    func linkDidClose() { closed += 1 }

    func subscribe() async throws(XRCError) {
        try await link?.notifications(from: XRCAttributeID(demoAttribute)) { [weak self] data in
            self?.received.append(data)
            self?.link?.reportButtonState(data.first == 1)
        }
    }
}

@MainActor
@Suite("Extension point")
struct ExtensionTests {
    @Test("An extension is prepared on connection and told when it closes")
    func lifecycle() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .legacy(extra: [demoAttribute]))
        let h = Harness(world: world)
        let item = DemoExtension(handlesLegacyFirmware: true)
        h.remote.install(item)
        #expect(h.remote.installedExtension(DemoExtension.self) === item)
        try await h.select(a)
        #expect(item.prepared == 1)
        #expect(!h.remote.isFirmwareUpdateRequired)
        a.leaveRange()
        await h.settle()
        #expect(item.closed == 1)
        a.returnToRange()
        await h.settle()
        #expect(item.prepared == 2)
    }

    @Test("Installing while connected prepares the extension at once and updates the firmware flag")
    func installWhileConnected() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .legacy(extra: [demoAttribute]))
        let h = Harness(world: world)
        try await h.select(a)
        #expect(h.remote.isFirmwareUpdateRequired)
        let item = DemoExtension(handlesLegacyFirmware: true)
        h.remote.install(item)
        #expect(item.prepared == 1)
        #expect(!h.remote.isFirmwareUpdateRequired)
    }

    @Test("The link reads, writes and receives notifications; button states become events")
    func linkOperations() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .legacy(extra: [demoAttribute]))
        a.extraValues[demoAttribute] = Data([0x2A])
        let h = Harness(world: world)
        let item = DemoExtension(handlesLegacyFirmware: true)
        h.remote.install(item)
        let recorder = EventRecorder(h.remote.events())
        try await h.select(a)
        let link = try #require(item.link)
        #expect(link.contains(XRCAttributeID(demoAttribute)))
        #expect(!link.contains(XRCAttributeID(XRCProtocol.vibration)))
        #expect(try await link.read(XRCAttributeID(demoAttribute)) == Data([0x2A]))
        try await link.write(Data([9]), to: XRCAttributeID(demoAttribute))
        #expect(h.central.writes.last?.data == Data([9]))
        await #expect(throws: XRCError.firmwareUpdateRequired) {
            try await link.write(Data([1]), to: XRCAttributeID(XRCProtocol.vibration))
        }
        try await item.subscribe()
        a.send(Data([1]), from: demoAttribute)
        a.send(Data([1]), from: demoAttribute)
        a.send(Data([0]), from: demoAttribute)
        await h.settle()
        #expect(item.received.count == 3)
        #expect(recorder.events == [.buttonPressed, .buttonReleased])
        // Public commands still need the public protocol.
        await #expect(throws: XRCError.firmwareUpdateRequired) { try await h.remote.vibrate() }
    }

    @Test("A closed link refuses every operation and its handlers stop")
    func closedLink() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .legacy(extra: [demoAttribute]))
        a.extraValues[demoAttribute] = Data([1])
        let h = Harness(world: world)
        let item = DemoExtension(handlesLegacyFirmware: true)
        h.remote.install(item)
        try await h.select(a)
        let old = try #require(item.link)
        try await item.subscribe()
        a.leaveRange()
        a.returnToRange()
        await h.settle()
        await #expect(throws: XRCError.notConnected) { try await old.read(XRCAttributeID(demoAttribute)) }
        #expect(!old.contains(XRCAttributeID(demoAttribute)))
        a.send(Data([1]), from: demoAttribute)
        await h.settle()
        #expect(item.received.isEmpty)
    }

    @Test("Button states reported by an extension are ignored on firmware with the public protocol")
    func reportIgnoredOnModernFirmware() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world)
        let item = DemoExtension(handlesLegacyFirmware: false)
        h.remote.install(item)
        let recorder = EventRecorder(h.remote.events())
        try await h.select(a)
        item.link?.reportButtonState(true)
        await h.settle()
        #expect(recorder.events.isEmpty)
    }

    @Test("Replacing an extension closes the previous one and stops its handlers")
    func replacement() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .legacy(extra: [demoAttribute]))
        let h = Harness(world: world)
        let first = DemoExtension(handlesLegacyFirmware: true)
        h.remote.install(first)
        try await h.select(a)
        try await first.subscribe()
        let second = DemoExtension(handlesLegacyFirmware: true)
        h.remote.install(second)
        #expect(first.closed == 1)
        #expect(second.prepared == 1)
        #expect(h.remote.installedExtension(DemoExtension.self) === second)
        a.send(Data([1]), from: demoAttribute)
        await h.settle()
        #expect(first.received.isEmpty)
        await #expect(throws: XRCError.notConnected) { try await first.link?.read(XRCAttributeID(demoAttribute)) }
    }

    @Test("An extension is never closed without having been prepared")
    func noCloseWithoutPrepare() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world)
        let item = DemoExtension(handlesLegacyFirmware: false)
        h.remote.install(item)
        // Disconnected while the connection is being prepared.
        a.afterButtonRead = { h.remote.disconnect() }
        try await h.select(a)
        #expect(h.central.connectRequests == [a.id])
        #expect(h.remote.connectionState == .idle)
        #expect(item.prepared == 0)
        #expect(item.closed == 0)
        h.remote.start()
        await h.settle()
        #expect(item.prepared == 1)
    }

    @Test("Without an extension handling it, old firmware still requires an update")
    func extensionNotHandlingLegacy() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .legacy())
        let h = Harness(world: world)
        h.remote.install(DemoExtension(handlesLegacyFirmware: false))
        try await h.select(a)
        #expect(h.remote.isFirmwareUpdateRequired)
    }

    @Test("The link doesn't keep the remote alive")
    func linkIsWeak() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .legacy(extra: [demoAttribute]))
        let item = DemoExtension(handlesLegacyFirmware: true)
        weak var weakRemote: XRCRemote?
        do {
            let h = Harness(world: world)
            weakRemote = h.remote
            h.remote.install(item)
            try await h.select(a)
        }
        await world.settle()
        #expect(weakRemote == nil)
        await #expect(throws: XRCError.notConnected) { try await item.link?.read(XRCAttributeID(demoAttribute)) }
    }
}
