import SwiftUI

/// The primary action style: Liquid Glass on iOS 26 and later, a prominent bordered button before.
struct PrimaryActionStyle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.buttonStyle(.glassProminent)
        } else {
            content.buttonStyle(.borderedProminent)
        }
    }
}

/// A secondary action style: Liquid Glass on iOS 26 and later, a bordered button before.
struct SecondaryActionStyle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

extension View {
    func primaryAction() -> some View { modifier(PrimaryActionStyle()) }
    func secondaryAction() -> some View { modifier(SecondaryActionStyle()) }
}

/// The Log button of every tab's navigation bar: the log opens in a sheet, so that the tab bar keeps five
/// tabs on iPhone. In virtual mode, every tab also shows the Virtual Remote button, which opens its panel:
/// the mode is always visible.
struct LogButton: ViewModifier {
    let model: DemoModel
    @State private var isShowingLog = false
    @Environment(DemoSession.self) private var session: DemoSession?

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Log", systemImage: "list.bullet.rectangle") { isShowingLog = true }
                }
                if model.mode == .virtual, let session {
                    ToolbarItem(placement: .topBarTrailing) {
                        VirtualRemoteButton { session.isShowingVirtualControls.toggle() }
                    }
                }
            }
            .sheet(isPresented: $isShowingLog) {
                LogScreen(model: model, isSheet: true)
            }
    }
}

extension View {
    func logButton(model: DemoModel) -> some View { modifier(LogButton(model: model)) }
}

/// A status capsule: symbol and text, readable without color.
struct StatusBadge: View {
    let title: String
    let symbol: String
    let tint: Color

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(tint.opacity(0.12), in: Capsule())
            .accessibilityElement(children: .combine)
    }
}

/// A label and its value. Inside a List, LabeledContent stacks them at large text sizes.
struct ValueRow: View {
    let title: String
    let value: String
    var valueStyle: HierarchicalShapeStyle = .secondary

    var body: some View {
        LabeledContent {
            Text(value).foregroundStyle(valueStyle)
        } label: {
            Text(title).foregroundStyle(.primary)
        }
    }
}
