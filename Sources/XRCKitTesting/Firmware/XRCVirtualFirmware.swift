import Foundation
import XRCKit

/// The firmware a virtual remote runs: which attributes it offers and how it behaves.
///
/// ``v2_1_2`` reproduces the firmware that runs on XRC remotes today, as read in its source: the
/// behaviors apps meet on real hardware (taps reported before double taps, no physical timestamps, input
/// states unknown until they change, inputs held during a vibration). The 2.2 profile follows a protocol
/// draft that no remote runs yet: it is experimental, and passing tests against it proves nothing about
/// real hardware.
public struct XRCVirtualFirmware: Hashable, Sendable, CustomStringConvertible {
    enum Generation: Hashable, Sendable {
        /// Firmware 2.1.x; `version` is `nil` for the first 2.1 build (no update service, no screen image).
        case legacy(version: String?)
        /// Protocol 2.2 draft.
        case draft(version: String, major: UInt8, minor: UInt8, features: UInt32)
        /// A device with the remote's service and nothing else XRCKit knows.
        case unrecognized
    }

    let generation: Generation

    init(_ generation: Generation) {
        self.generation = generation
    }

    /// Firmware 2.1.2, the version on XRC remotes today, as read in its source.
    public static let v2_1_2 = XRCVirtualFirmware(.legacy(version: "2.1.2"))

    /// The first 2.1 build, released before 2.1.1: it reports no version and has no screen images.
    public static let v2_1_firstBuild = XRCVirtualFirmware(.legacy(version: nil))

    /// A later 2.1.x build that reports `version`, such as `"2.1.1-dev"`: it behaves like ``v2_1_2``. Use it
    /// to test how an app handles a version XRCKit wasn't checked against.
    public static func v2_1_x(version: String) -> XRCVirtualFirmware {
        XRCVirtualFirmware(.legacy(version: version))
    }

    /// **Experimental.** A remote implementing the protocol 2.2 draft, with the features given. No remote
    /// runs this firmware: use it to prepare for it, never as evidence that an app works on hardware.
    public static func experimental2_2(version: String = "2.2.0",
                                       features: Set<XRCFeature> = XRCVirtualFirmware.draftFeatures) -> XRCVirtualFirmware {
        var bits: UInt32 = 1 << 11   // the button-held marker in advertisements
        for feature in features { bits |= Self.bit(of: feature) }
        return XRCVirtualFirmware(.draft(version: version, major: 2, minor: 2, features: bits))
    }

    /// A device that advertises the remote's service but offers nothing XRCKit recognizes: XRCKit reports
    /// it as unsupported.
    public static let unrecognized = XRCVirtualFirmware(.unrecognized)

    /// The features the 2.2 draft profile declares by default: all but silent vibration pauses, which
    /// depend on the hardware.
    public static let draftFeatures: Set<XRCFeature> = Set(XRCFeature.allCases).subtracting([.vibrationPauses])

    /// The version the remote reports, if any.
    public var version: String? {
        switch generation {
        case .legacy(let version): version
        case .draft(let version, _, _, _): version
        case .unrecognized: nil
        }
    }

    /// Whether the profile follows a draft no remote runs yet.
    public var isExperimental: Bool {
        if case .draft = generation { true } else { false }
    }

    public var description: String {
        switch generation {
        case .legacy(let version?): "\(version) (firmware source)"
        case .legacy(nil): "2.1 (first build)"
        case .draft(let version, _, _, _): "\(version) (experimental draft)"
        case .unrecognized: "unrecognized"
        }
    }

    var isLegacy: Bool {
        if case .legacy = generation { true } else { false }
    }

    var features: UInt32? {
        if case .draft(_, _, _, let features) = generation { features } else { nil }
    }

    static func bit(of feature: XRCFeature) -> UInt32 {
        switch feature {
        case .button: 1 << 0
        case .magnet: 1 << 1
        case .tap: 1 << 2
        case .doubleTap: 1 << 3
        case .vibration: 1 << 4
        case .hapticEffects: 1 << 5
        case .screenText: 1 << 6
        case .screenImage: 1 << 7
        case .accelerometer: 1 << 8
        case .gyroscope: 1 << 9
        case .eventTimestamps: 1 << 10
        case .vibrationPauses: 1 << 13
        case .eventSequence: 0   // inherent to Input Events
        }
    }

    func has(_ feature: XRCFeature) -> Bool {
        switch generation {
        case .legacy(let version):
            switch feature {
            case .button, .magnet, .tap, .doubleTap, .vibration, .hapticEffects, .screenText, .accelerometer,
                 .gyroscope: return true
            case .screenImage: return version != nil
            default: return false
            }
        case .draft(_, _, _, let features):
            let bit = Self.bit(of: feature)
            return bit == 0 ? feature == .eventSequence : features & bit != 0
        case .unrecognized:
            return false
        }
    }

    // MARK: Test profiles (package)

    /// Protocol 2.2 draft with raw feature bits.
    package static func v22(version: String = "2.2.0", major: UInt8 = 2, minor: UInt8 = 2,
                            features: UInt32 = XRCVirtualFirmware.allFeatures) -> XRCVirtualFirmware {
        XRCVirtualFirmware(.draft(version: version, major: major, minor: minor, features: features))
    }

    package static func legacy(version: String? = "2.1.2") -> XRCVirtualFirmware {
        XRCVirtualFirmware(.legacy(version: version))
    }

    package static let legacy212 = XRCVirtualFirmware.v2_1_2
    package static let unknown = XRCVirtualFirmware.unrecognized
    package static let allFeatures: UInt32 = 0b1111_1111_1111
    package static let v22WithPauses = XRCVirtualFirmware.v22(features: allFeatures | 1 << 13)
}
