#if os(iOS)
import Foundation
import Observation

/// One line of the event log.
struct LogEntry: Identifiable, Hashable, Sendable {
    enum Category: Hashable, Sendable {
        case event, connection, bluetooth, device, command, haptics, motion, failure, app
    }

    let id: Int
    /// When the entry was recorded on this iPhone. For a remote event: when Bluetooth delivered it to
    /// XRCKit (reception time), never when it physically happened.
    let date: Date
    let category: Category
    let title: String
    /// Optional facts, only those really reported.
    let details: [String]
}

/// A bounded, chronological log: the oldest entries are dropped beyond `capacity`.
@MainActor
@Observable
final class EventLog {
    let capacity: Int
    private(set) var entries: [LogEntry] = []
    /// Entries dropped because the log was full, since the last clear.
    private(set) var droppedCount = 0
    private var nextID = 0

    init(capacity: Int = 500) {
        precondition(capacity > 0)
        self.capacity = capacity
    }

    func append(_ category: LogEntry.Category, _ title: String, details: [String] = [], date: Date = .now) {
        entries.append(LogEntry(id: nextID, date: date, category: category, title: title, details: details))
        nextID += 1
        let excess = entries.count - capacity
        if excess > 0 {
            entries.removeFirst(excess)
            droppedCount += excess
        }
    }

    func clear() {
        entries = []
        droppedCount = 0
    }

    /// Plain text for bug reports and test notes, oldest entry first.
    func text(header: [String]) -> String {
        var lines = header
        lines.append("Times are reception times on this device unless marked \"physical\".")
        if droppedCount > 0 { lines.append("\(droppedCount) older entries were dropped (limit \(capacity)).") }
        lines.append("")
        for entry in entries {
            var line = "\(Self.time(entry.date))  \(entry.title)"
            if !entry.details.isEmpty { line += "  ·  " + entry.details.joined(separator: "  ·  ") }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    /// 24-hour local time with milliseconds, the same on every device: 20:50:56.557.
    static func time(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
}
#endif
