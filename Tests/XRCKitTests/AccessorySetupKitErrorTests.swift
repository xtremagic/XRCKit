#if os(iOS) && canImport(AccessorySetupKit)
import AccessorySetupKit
import Foundation
import Testing
@testable import XRCKit

@Suite("AccessorySetupKit errors")
struct AccessorySetupKitErrorTests {
    private static let restricted = NSError(domain: ASErrorDomain, code: ASError.Code.pickerRestricted.rawValue,
                                            userInfo: [NSDebugDescriptionErrorKey: "CBManagers active with global permissions"])

    @Test("Code 550 keeps its compatible mapping and is described with its system reason")
    func pickerRestricted() {
        #expect(AccessorySetupKitPicker.map(Self.restricted) == .selectionFailed)
        #expect(AccessorySetupKitPicker.describe(Self.restricted)
                == "\(ASErrorDomain) 550 (picker restricted): CBManagers active with global permissions")
    }

    @Test("Code 550 for another reason isn't described as a Bluetooth conflict")
    func pickerRestrictedInBackground() {
        let error = NSError(domain: ASErrorDomain, code: 550, userInfo: [NSDebugDescriptionErrorKey: "Application in background"])
        let text = AccessorySetupKitPicker.describe(error)
        #expect(text.contains("550 (picker restricted): Application in background"))
        #expect(!text.contains("CBManagers"))
    }

    @Test("The other codes keep their mapping; underlying errors are described too")
    func otherCodes() {
        func error(_ code: ASError.Code) -> NSError { NSError(domain: ASErrorDomain, code: code.rawValue) }
        #expect(AccessorySetupKitPicker.map(error(.userCancelled)) == .selectionCancelled)
        #expect(AccessorySetupKitPicker.map(error(.pickerAlreadyActive)) == .busy)
        #expect(AccessorySetupKitPicker.map(error(.userRestricted)) == .bluetoothUnavailable(.unauthorized))
        #expect(AccessorySetupKitPicker.map(error(.invalidRequest)) == .selectionFailed)
        #expect(AccessorySetupKitPicker.map(NSError(domain: NSCocoaErrorDomain, code: 1)) == .selectionFailed)
        let underlying = NSError(domain: "CBErrorDomain", code: 7, userInfo: [NSDebugDescriptionErrorKey: "inner"])
        let outer = NSError(domain: ASErrorDomain, code: 1,
                            userInfo: [NSDebugDescriptionErrorKey: "outer", NSUnderlyingErrorKey: underlying])
        #expect(AccessorySetupKitPicker.describe(outer) == "\(ASErrorDomain) 1: outer <- CBErrorDomain 7: inner")
    }
}
#endif
