#if os(iOS)
import Testing
import XRCKit
@testable import XRCKitUI

struct HapticEffectTitleTests {
    @Test func examplesReadAsTheDatasheetWithTheStrengthInParentheses() throws {
        #expect(try XRCHapticEffect(number: 21).title.text == "21 · Medium Click 1 (100%)")
        #expect(try XRCHapticEffect(number: 22).title.text == "22 · Medium Click 2 (80%)")
        #expect(XRCHapticEffect.strongClick.title.text == "1 · Strong Click (100%)")
        // Digits that belong to the name stay in it.
        #expect(try XRCHapticEffect(number: 15).title.text == "15 · 750 ms Alert (100%)")
        #expect(try XRCHapticEffect(number: 17).title.text == "17 · Strong Click 1 (100%)")
        // A ramp's strength is a range.
        #expect(try XRCHapticEffect(number: 70).title.text == "70 · Transition Ramp Down Long Smooth 1 (100 to 0%)")
        #expect(try XRCHapticEffect(number: 117).title.text == "117 · Transition Ramp Up Short Sharp 2 (0 to 50%)")
    }

    @Test func voiceOverReadsNumberNameAndPercentage() throws {
        #expect(try XRCHapticEffect(number: 21).title.spokenText == "Effect 21, Medium Click 1, 100 percent")
        #expect(try XRCHapticEffect(number: 70).title.spokenText
                == "Effect 70, Transition Ramp Down Long Smooth 1, 100 to 0 percent")
    }

    @Test func aNameWithoutStrengthIsKeptWhole() {
        let title = HapticEffectTitle(number: 5, datasheetName: "Custom Effect 2")
        #expect(title.strength == nil)
        #expect(title.text == "5 · Custom Effect 2")
        #expect(title.spokenText == "Effect 5, Custom Effect 2")
        // A percentage that isn't a trailing value stays in the name.
        #expect(HapticEffectTitle(number: 5, datasheetName: "Half% Click").text == "5 · Half% Click")
        #expect(HapticEffectTitle(number: 5, datasheetName: "Click x%").text == "5 · Click x%")
    }

    /// Every effect XRCKit offers (1–123 without 118, which can't be created): nothing of the datasheet name
    /// is lost, and parentheses appear only around a percentage the name ends with.
    @Test func everyEffectKeepsItsWholeName() {
        #expect(XRCHapticEffect.all.count == 122)
        for effect in XRCHapticEffect.all {
            let title = effect.title
            #expect(title.text.hasPrefix("\(effect.number) · "), "\(effect.number)")
            #expect(title.number == effect.number)
            #expect(!title.name.isEmpty, "\(effect.number)")
            if let strength = title.strength {
                #expect(effect.name.hasSuffix(strength), "\(effect.number)")
                #expect(title.nameWithStrength == "\(title.name) (\(strength))", "\(effect.number)")
                // Name, separator, strength: exactly the datasheet's text.
                let separator = strength.contains(" to ") ? ", " : " "
                #expect(title.name + separator + strength == effect.name, "\(effect.number)")
                #expect(title.spokenText.hasSuffix(" percent"), "\(effect.number)")
            } else {
                #expect(!effect.name.hasSuffix("%"), "\(effect.number)")
                #expect(title.nameWithStrength == effect.name, "\(effect.number)")
                #expect(!title.text.contains("("), "\(effect.number)")
            }
            #expect(!title.name.hasSuffix("%"), "\(effect.number)")
            #expect(!title.name.hasSuffix(","), "\(effect.number)")
        }
        // Every name of the datasheet's library ends with its strength.
        #expect(XRCHapticEffect.all.allSatisfy { $0.title.strength != nil })
    }
}
#endif
