#if os(iOS)
import XRCKit

/// How the dashboard names a library effect: its number, its datasheet name, then the nominal strength the
/// datasheet ends the name with, in parentheses: "21 · Medium Click 1 (100%)". Digits that belong to the name
/// stay in it ("750 ms Alert", "Medium Click 1"); a name without a trailing strength is shown as it is.
struct HapticEffectTitle: Hashable {
    let number: Int
    /// The datasheet name without its trailing strength.
    let name: String
    /// The trailing strength as the datasheet writes it, "100%" or "100 to 0%"; `nil` when there's none.
    let strength: String?

    init(_ effect: XRCHapticEffect) {
        self.init(number: effect.number, datasheetName: effect.name)
    }

    init(number: Int, datasheetName: String) {
        self.number = number
        (name, strength) = Self.split(datasheetName)
    }

    /// "Medium Click 1 (100%)".
    var nameWithStrength: String { strength.map { "\(name) (\($0))" } ?? name }

    /// "21 · Medium Click 1 (100%)".
    var text: String { "\(number) · \(nameWithStrength)" }

    /// For VoiceOver: "Effect 21, Medium Click 1, 100 percent".
    var spokenText: String {
        let parts = ["Effect \(number)", name] + (strength.map { ["\($0.dropLast()) percent"] } ?? [])
        return parts.joined(separator: ", ")
    }

    /// Splits "Medium Click 1 100%" into "Medium Click 1" and "100%", and a ramp's
    /// "Transition Ramp Down Long Smooth 1, 100 to 0%" into its name and "100 to 0%".
    static func split(_ datasheetName: String) -> (name: String, strength: String?) {
        for separator in [", ", " "] {
            guard let range = datasheetName.range(of: separator, options: .backwards) else { continue }
            let suffix = datasheetName[range.upperBound...]
            if isStrength(suffix) {
                return (String(datasheetName[..<range.lowerBound]), String(suffix))
            }
        }
        return (datasheetName, nil)
    }

    /// "100%" or "100 to 0%".
    private static func isStrength(_ text: Substring) -> Bool {
        guard text.hasSuffix("%") else { return false }
        let values = text.dropLast().components(separatedBy: " to ")
        return (1...2).contains(values.count)
            && values.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
    }
}

extension XRCHapticEffect {
    /// The dashboard's title for the effect: "21 · Medium Click 1 (100%)".
    var title: HapticEffectTitle { HapticEffectTitle(self) }
}
#endif
