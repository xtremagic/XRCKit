#if os(iOS)
import SwiftUI
import UIKit

/// A multi-line field for text meant for the remote's screen.
///
/// SwiftUI's `TextField` has no modifier for smart punctuation, which turns `'` into `’` and `--` into `—`:
/// characters the remote can't draw. This field is a `UITextView` with smart quotes, smart dashes, smart
/// insertion, autocorrection and inline predictions turned off, so that the keyboard types plain ASCII.
/// Accented letters can still be typed with a long press: XRCKit refuses them unless the text is converted.
struct ScreenTextField: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    let placeholder: String
    var lines: ClosedRange<Int> = 2...4

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.isScrollEnabled = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.inlinePredictionType = .no
        view.autocapitalizationType = .allCharacters
        view.keyboardType = .asciiCapable
        view.accessibilityLabel = placeholder
        view.text = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text { view.text = text }
        if isFocused != view.isFirstResponder {
            // Not during the view update: UIKit may update SwiftUI state in return.
            let focus = isFocused
            Task { @MainActor in
                if focus { view.becomeFirstResponder() } else { view.resignFirstResponder() }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let lineHeight = (view.font ?? .preferredFont(forTextStyle: .body)).lineHeight
        let fitting = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let minimum = lineHeight * CGFloat(lines.lowerBound)
        let maximum = lineHeight * CGFloat(lines.upperBound)
        view.isScrollEnabled = fitting > maximum
        return CGSize(width: width, height: min(max(fitting, minimum), maximum).rounded(.up))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ScreenTextField

        init(_ parent: ScreenTextField) { self.parent = parent }

        func textViewDidChange(_ view: UITextView) {
            if parent.text != view.text { parent.text = view.text }
        }

        func textViewDidBeginEditing(_ view: UITextView) {
            if !parent.isFocused { parent.isFocused = true }
        }

        func textViewDidEndEditing(_ view: UITextView) {
            if parent.isFocused { parent.isFocused = false }
        }
    }
}
#endif
