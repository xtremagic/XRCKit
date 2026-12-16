import Foundation

/// The protocol generations XRCKit speaks. Chosen once per connection from the attributes found.
enum ProtocolGeneration: Equatable {
    /// Firmware 2.1.x: Event characteristic, no Capabilities.
    case legacy21
    /// Protocol 2.2 (major 2, minor 2 or later): Capabilities, Input State and Input Events.
    case v22
    /// Nothing XRCKit can use.
    case unsupported
}

/// Access to the attributes of one connection.
@MainActor
struct LinkIO {
    let central: any XRCCentral
    let id: UUID
    let attributes: Set<UUID>

    func read(_ attribute: UUID) async throws(XRCError) -> Data {
        try await central.read(attribute, on: id)
    }

    func subscribe(_ attribute: UUID) async throws(XRCError) {
        try await central.setNotifications(true, for: attribute, on: id)
    }
}

/// The result of preparing a connection.
struct PreparedLink {
    var generation: ProtocolGeneration
    var device: XRCDeviceInfo
    var inputs: Inputs
    /// The remote already reports exclusive gestures (protocol 2.2, Capabilities bit 12): XRCKit doesn't
    /// hold taps.
    var tapsAreExclusive = false
}

/// Detection of the protocol generation and preparation of a connection: version, capabilities,
/// subscriptions and the initial state of the inputs. Never produces an event.
@MainActor
enum ProtocolSupport {
    /// Firmware versions of the 2.1 protocol that XRCKit was checked against (protocol read in the
    /// firmware source and simulated in the tests). Hardware validation is recorded separately.
    static let verifiedLegacyVersions: Set<String> = ["2.1.2"]
    /// Firmware versions of the 2.2 protocol XRCKit was checked against. None exists yet.
    static let verifiedVersions: Set<String> = []

    static func prepare(_ io: LinkIO) async throws(XRCError) -> PreparedLink {
        if io.attributes.contains(GATT.capabilities) { return try await prepareV22(io) }
        if io.attributes.contains(GATT.event) { return try await prepareLegacy21(io) }
        return unsupported(version: nil)
    }

    static func unsupported(version: String?) -> PreparedLink {
        PreparedLink(
            generation: .unsupported,
            device: XRCDeviceInfo(firmwareVersion: version, support: .unsupported, capabilities: .none,
                                  isUpdateRecommended: false),
            inputs: Inputs())
    }

    // MARK: Firmware 2.1.x

    private static func prepareLegacy21(_ io: LinkIO) async throws(XRCError) -> PreparedLink {
        var version: String?
        if io.attributes.contains(GATT.updateStatus) {
            version = LegacyUpdateStatus.version(from: try await io.read(GATT.updateStatus))
        }
        var features: Set<XRCFeature> = [.button, .magnet, .tap, .doubleTap]
        let present: [(UUID, XRCFeature)] = [
            (GATT.freeHaptic, .vibration), (GATT.screenText, .screenText), (GATT.screenImage, .screenImage),
            (GATT.accelerometer, .accelerometer), (GATT.gyroscope, .gyroscope),
        ]
        for (attribute, feature) in present where io.attributes.contains(attribute) { features.insert(feature) }
        if io.attributes.contains(GATT.hapticSequence), io.attributes.contains(GATT.playHaptic) {
            features.insert(.hapticEffects)
        }
        try await io.subscribe(GATT.event)
        var inputs = Inputs()
        inputs.setLegacyInitial(try await io.read(GATT.event))
        let reportsEnd = await subscribeToPlaybackEnd(io, features: features)
        let support: XRCFirmwareSupport = version.map(verifiedLegacyVersions.contains) == true ? .verified : .assumedCompatible
        return PreparedLink(
            generation: .legacy21,
            device: XRCDeviceInfo(firmwareVersion: version, support: support,
                                  capabilities: XRCCapabilities(features), isUpdateRecommended: true,
                                  reportsPlaybackEnd: reportsEnd),
            inputs: inputs)
    }

    /// Turns on the Play Haptic notifications, which report the end of every playback (free vibrations and
    /// sequences, firmware 2.1.x and protocol 2.2). Without them XRCKit estimates the end: a failure doesn't
    /// fail the connection.
    private static func subscribeToPlaybackEnd(_ io: LinkIO, features: Set<XRCFeature>) async -> Bool {
        guard io.attributes.contains(GATT.playHaptic),
              features.contains(.vibration) || features.contains(.hapticEffects) else { return false }
        do {
            try await io.subscribe(GATT.playHaptic)
            return true
        } catch {
            return false
        }
    }

    // MARK: Protocol 2.2

    private static func prepareV22(_ io: LinkIO) async throws(XRCError) -> PreparedLink {
        var version: String?
        if io.attributes.contains(GATT.firmwareRevision) {
            let text = String(decoding: try await io.read(GATT.firmwareRevision), as: UTF8.self)
                .trimmingCharacters(in: .controlCharacters.union(.whitespaces))
            version = text.isEmpty ? nil : text
        }
        guard let record = CapabilitiesRecord(try await io.read(GATT.capabilities)),
              record.major == 2, record.minor >= 2 else {
            return unsupported(version: version)
        }
        var features: Set<XRCFeature> = []
        let hasInputs = io.attributes.contains(GATT.inputEvents) && io.attributes.contains(GATT.inputState)
        let mapping: [(UInt32, XRCFeature, Bool)] = [
            (CapabilitiesRecord.button, .button, hasInputs),
            (CapabilitiesRecord.magnet, .magnet, hasInputs),
            (CapabilitiesRecord.tap, .tap, hasInputs),
            (CapabilitiesRecord.doubleTap, .doubleTap, hasInputs),
            (CapabilitiesRecord.vibration, .vibration, io.attributes.contains(GATT.freeHaptic)),
            (CapabilitiesRecord.vibrationPauses, .vibrationPauses,
             io.attributes.contains(GATT.freeHaptic) && record.has(CapabilitiesRecord.vibration)),
            (CapabilitiesRecord.hapticEffects, .hapticEffects,
             io.attributes.contains(GATT.hapticSequence) && io.attributes.contains(GATT.playHaptic)),
            (CapabilitiesRecord.screenText, .screenText, io.attributes.contains(GATT.screenText)),
            (CapabilitiesRecord.screenImage, .screenImage, io.attributes.contains(GATT.screenImage)),
            (CapabilitiesRecord.accelerometer, .accelerometer, io.attributes.contains(GATT.accelerometer)),
            (CapabilitiesRecord.gyroscope, .gyroscope, io.attributes.contains(GATT.gyroscope)),
        ]
        for (bit, feature, available) in mapping where available && record.has(bit) { features.insert(feature) }
        // Event timestamps (Clock) are announced only once XRCKit synchronizes clocks: until then
        // XRCEvent.occurredAt stays nil and the feature isn't listed.
        var inputs = Inputs()
        if hasInputs {
            features.insert(.eventSequence)
            try await io.subscribe(GATT.inputEvents)
            guard let state = InputStateRecord(try await io.read(GATT.inputState)) else {
                throw .communicationFailed("invalid input state")
            }
            inputs.setInitial(state, button: features.contains(.button), magnet: features.contains(.magnet))
        }
        let reportsEnd = await subscribeToPlaybackEnd(io, features: features)
        let support: XRCFirmwareSupport = version.map(verifiedVersions.contains) == true ? .verified : .assumedCompatible
        return PreparedLink(
            generation: .v22,
            device: XRCDeviceInfo(firmwareVersion: version, support: support,
                                  capabilities: XRCCapabilities(features), isUpdateRecommended: false,
                                  reportsPlaybackEnd: reportsEnd),
            inputs: inputs,
            tapsAreExclusive: record.has(CapabilitiesRecord.exclusiveTaps))
    }
}
