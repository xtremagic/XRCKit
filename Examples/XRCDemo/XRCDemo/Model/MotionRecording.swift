#if DEBUG
import Foundation
import XRCKit

/// EXPERIMENTAL. Raw accelerometer and gyroscope readings recorded for one labelled gesture, to tune the
/// rotation detector. Times are reception times on the iPhone, in seconds from the start of the recording:
/// the remote doesn't timestamp its readings.
struct MotionRecording: Identifiable, Codable, Hashable {
    enum Sensor: String, Codable, Hashable {
        case accelerometer, gyroscope
    }

    /// The gesture the user performed during the recording.
    enum Label: String, Codable, CaseIterable, Identifiable {
        case clockwise, counterclockwise, lateral, ordinary, still

        var id: Self { self }

        var title: String {
            switch self {
            case .clockwise: "Clockwise"
            case .counterclockwise: "Counterclockwise"
            case .lateral: "Lateral Move"
            case .ordinary: "Ordinary Handling"
            case .still: "Still"
            }
        }

        var symbol: String {
            switch self {
            case .clockwise: "arrow.clockwise"
            case .counterclockwise: "arrow.counterclockwise"
            case .lateral: "arrow.left.and.right"
            case .ordinary: "hand.raised"
            case .still: "pause.circle"
            }
        }

        /// The event the detector should report for this gesture, if any.
        var expected: RotationGestureDetector.Direction? {
            switch self {
            case .clockwise: .clockwise
            case .counterclockwise: .counterclockwise
            default: nil
            }
        }
    }

    struct Sample: Codable, Hashable {
        var sensor: Sensor
        /// Seconds since the start of the recording.
        var time: Double
        var x: Double
        var y: Double
        var z: Double

        var value: XRCMotionVector { XRCMotionVector(x: x, y: y, z: z) }
    }

    var id = UUID()
    var label: Label
    /// A free note: "quarter turn, fast", "remote in hand"…
    var note = ""
    var date: Date
    var samples: [Sample]

    var duration: Double { samples.map(\.time).max() ?? 0 }

    func count(_ sensor: Sensor) -> Int { samples.count { $0.sensor == sensor } }

    /// Readings per second actually received for a sensor.
    func rate(_ sensor: Sensor) -> Double? {
        let times = samples.filter { $0.sensor == sensor }.map(\.time)
        guard let first = times.first, let last = times.last, last > first else { return nil }
        return Double(times.count - 1) / (last - first)
    }

    /// The longest interval between two readings of a sensor, in seconds.
    func largestGap(_ sensor: Sensor) -> Double? {
        let times = samples.filter { $0.sensor == sensor }.map(\.time)
        return zip(times, times.dropFirst()).map { $1 - $0 }.max()
    }

    /// One line per reading: `recording,label,note,sensor,time_s,x,y,z`; units g and °/s.
    static func csv(_ recordings: [MotionRecording]) -> String {
        var lines = ["recording,label,note,date,sensor,time_s,x,y,z"]
        let dates = ISO8601DateFormatter()
        for recording in recordings {
            let note = "\"" + recording.note.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            for sample in recording.samples {
                lines.append([recording.id.uuidString, recording.label.rawValue, note, dates.string(from: recording.date),
                              sample.sensor.rawValue, String(format: "%.4f", sample.time),
                              String(format: "%.5f", sample.x), String(format: "%.5f", sample.y),
                              String(format: "%.5f", sample.z)].joined(separator: ","))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// The recordings kept between launches, in Application Support.
struct MotionRecordingStore {
    let url: URL

    init(url: URL = URL.applicationSupportDirectory.appending(path: "MotionRecordings.json")) {
        self.url = url
    }

    func load() -> [MotionRecording] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([MotionRecording].self, from: data)) ?? []
    }

    func save(_ recordings: [MotionRecording]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(recordings).write(to: url, options: .atomic)
    }
}
#endif
