import SwiftUI
import XRCKit

/// Texts and card suits on the remote's screen, with what XRCKit can and can't tell about them.
struct ScreenTextScreen: View {
    @Bindable var model: DemoModel
    @State private var isEditing = false

    private var remote: XRCRemote { model.remote }

    var body: some View {
        NavigationStack {
            List {
                editorSection
                previewSection
                sendSection
                statusSection
            }
            .navigationTitle("Screen")
            .logButton(model: model)
            .scrollDismissesKeyboard(.interactively)
        }
    }

    // MARK: Editor

    private var editorSection: some View {
        Section {
            ScreenTextField(text: $model.screenDraft, isFocused: $isEditing, placeholder: "Text for the remote")
                .overlay(alignment: .topLeading) {
                    if model.screenDraft.isEmpty {
                        Text("Text for the remote")
                            .foregroundStyle(.tertiary)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }

            HStack(spacing: 8) {
                ForEach(XRCCardSuit.allCases, id: \.self) { suit in
                    Button(String(suit.symbol)) { model.insertSuit(suit) }
                        .font(.title3)
                        .foregroundStyle(suit == .hearts || suit == .diamonds ? Color.red : Color.primary)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .accessibilityLabel("Insert \(suit.description)")
                }
                Button("Line Break", systemImage: "return") { model.insertLineBreak() }
                    .labelStyle(.iconOnly)
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.bordered)

            LabeledContent("Size") {
                Text(byteCountText)
                    .monospacedDigit()
                    .foregroundStyle(model.draftScreenText == nil ? Color.red : Color.secondary)
            }

            Toggle("Convert to ASCII", isOn: $model.convertsScreenDraft)
            Toggle("Live Updates", isOn: $model.liveScreenUpdates)
        } header: {
            Text("Text")
        } footer: {
            if let problem = model.draftProblem {
                Text(problem).foregroundStyle(.red)
            } else if model.convertsScreenDraft {
                Text("Accents are removed and typographic punctuation becomes ASCII; the preview shows the converted text. Emoji and other scripts are still refused.")
            } else {
                Text("Letters, digits, punctuation, line breaks and the four suits. A suit takes 3 bytes. Texts are checked, never altered: turn on Convert to ASCII for accents.")
            }
        }
    }

    private var byteCountText: String {
        guard let text = model.draftScreenText else { return "Can't be sent" }
        return "\(text.byteCount) of \(XRCScreenText.maximumByteCount) bytes"
    }

    // MARK: Preview

    private var previewSection: some View {
        Section {
            ScreenPreview(text: model.draftScreenText?.description ?? model.screenDraft)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        } header: {
            Text(model.draftWasConverted ? "Preview (converted)" : "Preview")
        } footer: {
            Text("Approximate: the remote uses its own font and wraps lines between words. About two lines fit; the rest isn't drawn.")
        }
    }

    // MARK: Send

    private var sendSection: some View {
        Section {
            Button {
                isEditing = false
                Task { await model.showDraft() }
            } label: {
                Label("Show on Remote", systemImage: "arrow.up.forward.app")
                    .frame(maxWidth: .infinity)
            }
            .primaryAction()
            .disabled(!model.canShowText || model.draftScreenText == nil)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
            .listRowSeparator(.hidden)

            Button {
                Task { await model.clearScreen() }
            } label: {
                Label("Clear Screen", systemImage: "rectangle")
                    .frame(maxWidth: .infinity)
            }
            .secondaryAction()
            .disabled(!model.canShowText)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
            .listRowSeparator(.hidden)
        } header: {
            Text("Send")
        } footer: {
            if let reason = unavailableReason {
                Text(reason)
            } else if let error = model.commandError {
                Text(error).foregroundStyle(.red)
            } else {
                Text("With Live Updates, every change is sent. XRCKit writes texts at least 200 ms apart (a safety margin: the remote reports neither drawn nor dropped texts) and waits for the end of a vibration; a text replaced by a newer one before it was sent is logged as superseded.")
            }
        }
    }

    private var unavailableReason: String? {
        guard remote.connectionState == .connected else { return "Connect the remote in the Remote tab to use its screen." }
        guard remote.device?.capabilities.supports(.screenText) == true else { return "This remote has no screen." }
        return nil
    }

    // MARK: Status

    private var statusSection: some View {
        Section {
            ValueRow(title: "Requested", value: model.requestedScreenText?.logDescription ?? "Nothing yet")
            ValueRow(title: "Accepted by the remote", value: remote.lastScreenText?.logDescription ?? "Nothing on this connection")
            ValueRow(title: "Actual screen", value: "Not reported")
        } header: {
            Text("Status")
        } footer: {
            Text("The remote confirms it received a text, not what its screen shows: it draws nothing while it vibrates, and the text appears afterwards.")
        }
    }
}

/// An approximation of the remote's 128 × 64 monochrome screen.
private struct ScreenPreview: View {
    let text: String

    var body: some View {
        Text(text.isEmpty ? " " : text)
            .font(.system(size: 17, weight: .bold, design: .serif))
            .foregroundStyle(.white)
            .lineLimit(3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(width: 256, height: 128)
            .background(.black, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.gray.opacity(0.5)))
            .frame(maxWidth: .infinity)
            .accessibilityElement()
            .accessibilityLabel("Preview")
            .accessibilityValue(text.isEmpty ? "Blank" : text)
    }
}

#Preview {
    ScreenTextScreen(model: DemoModel())
}
