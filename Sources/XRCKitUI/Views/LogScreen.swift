#if os(iOS)
import SwiftUI

struct LogScreen: View {
    let model: XRCDashboardModel
    var isSheet = false
    @Environment(\.dismiss) private var dismiss
    @State private var isConfirmingClear = false
    @State private var didCopy = false

    private var log: EventLog { model.log }

    var body: some View {
        NavigationStack {
            Group {
                if log.entries.isEmpty {
                    ContentUnavailableView("No Entries", systemImage: "list.bullet.rectangle",
                                           description: Text("Connections and events appear here, newest first."))
                } else {
                    List {
                        Section {
                            ForEach(log.entries.reversed()) { entry in
                                LogRow(entry: entry)
                            }
                        } footer: {
                            Text("Times are when this device received each entry, unless marked “physical”. The log keeps the last \(log.capacity) entries.")
                        }
                    }
                }
            }
            .navigationTitle("Log")
            .toolbar {
                if isSheet {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
                ToolbarItemGroup(placement: .secondaryAction) {
                    Button(didCopy ? "Copied" : "Copy", systemImage: didCopy ? "checkmark" : "doc.on.doc") {
                        UIPasteboard.general.string = log.text(header: model.reportHeader())
                        didCopy = true
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            didCopy = false
                        }
                    }
                    .disabled(log.entries.isEmpty)
                    ShareLink(item: log.text(header: model.reportHeader())) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .disabled(log.entries.isEmpty)
                    Button("Clear", systemImage: "trash", role: .destructive) { isConfirmingClear = true }
                        .disabled(log.entries.isEmpty)
                }
            }
            .confirmationDialog("Clear the log?", isPresented: $isConfirmingClear, titleVisibility: .visible) {
                Button("Clear Log", role: .destructive) { log.clear() }
            }
        }
    }
}

struct LogRow: View {
    let entry: LogEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: entry.category.symbol)
                .foregroundStyle(entry.category.tint)
                .frame(minWidth: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(.body.weight(entry.category == .event ? .semibold : .regular))
                ForEach(entry.details, id: \.self) { detail in
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Text(EventLog.time(entry.date))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .textSelection(.enabled)
    }
}

#Preview {
    LogScreen(model: XRCDashboardModel())
}
#endif
