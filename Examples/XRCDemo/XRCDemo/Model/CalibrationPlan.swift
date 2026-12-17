#if DEBUG
import Foundation

/// EXPERIMENTAL, Debug only. The rotation calibration campaign: 9 series, 53 measurements, each with its
/// instruction and its timing. The plan is data: a campaign file records the plan version it followed.
enum CalibrationPlan {
    static let version = 1

    enum Gesture: String, Codable, Sendable {
        case rotation, lateral, ordinary, still
    }

    enum Speed: String, Codable, Sendable, CaseIterable {
        case slow, natural, fast

        var title: String {
            switch self {
            case .slow: "Slowly"
            case .natural: "Naturally"
            case .fast: "Quickly"
            }
        }
    }

    /// One measurement of the plan.
    struct Step: Codable, Hashable, Sendable {
        /// 1-based series number.
        var series: Int
        /// 1-based position in the series.
        var index: Int
        var gesture: Gesture
        /// Requested direction, rotations only.
        var direction: RotationGestureDetector.Direction?
        /// Reference angle requested, degrees, rotations only. Turned by hand: approximate.
        var angle: Double?
        var speed: Speed?
        /// Lateral moves: "left" or "right".
        var side: String?
        var instruction: String
        var detail: String
        /// Seconds recorded still before the start signal, for the gesture, and still after the end signal.
        var holdBefore: Double
        var gestureWindow: Double
        var holdAfter: Double

        var title: String {
            switch gesture {
            case .rotation:
                "\(Int(angle ?? 0))° \(direction == .clockwise ? "clockwise" : "counterclockwise")"
            case .lateral: "Slide \(side ?? "")"
            case .ordinary: "Ordinary handling"
            case .still: "Stay still"
            }
        }

        /// Seconds the illustration takes for the movement: what the speed asks for.
        var illustrationDuration: Double {
            switch gesture {
            case .rotation:
                let base: Double = switch speed ?? .natural {
                case .slow: 2
                case .natural: 0.8
                case .fast: 0.35
                }
                return base * max(0.6, (angle ?? 90) / 90)
            case .lateral: return 0.8
            case .ordinary: return 1.5
            case .still: return 2
            }
        }
    }

    struct Series: Codable, Hashable, Sendable {
        var number: Int
        var title: String
        var summary: String
        var steps: [Step]
    }

    /// Speeds of the 5 measurements in each rotation series: one slow, two natural, two quick.
    static let rotationSpeeds: [Speed] = [.slow, .natural, .fast, .natural, .fast]

    static let ordinaryHandlings: [(String, String)] = [
        ("Pick it up and put it back", "Lift it from the table, hold it a moment, put it back down."),
        ("Pass it from hand to hand", "Pick it up, pass it to your other hand, put it back."),
        ("Look at its screen", "Tilt it toward you to read the screen, then put it back."),
        ("Press its button", "Press the button once, as during a routine, without moving it on purpose."),
        ("Pocket it", "Mime putting it in a pocket and taking it out again, then put it back."),
        ("Turn it over", "Turn it screen down, then screen up again, and put it back."),
        ("Talk with it in hand", "Hold it and gesture naturally, as while talking to an audience."),
        ("Hold it at chest height", "Pick it up, hold it at chest height for a moment, put it back."),
        ("Nudge it", "Push it a little on the table, without turning it."),
        ("Palm it", "Close your hand on it as if hiding it, then open your hand and put it back."),
    ]

    static let series: [Series] = {
        var all: [Series] = []
        let rotations: [(Double, RotationGestureDetector.Direction)] = [
            (30, .clockwise), (30, .counterclockwise), (90, .clockwise), (90, .counterclockwise),
            (180, .clockwise), (180, .counterclockwise),
        ]
        for (offset, (angle, direction)) in rotations.enumerated() {
            let number = offset + 1
            let way = direction == .clockwise ? "clockwise" : "counterclockwise"
            let steps = rotationSpeeds.enumerated().map { index, speed in
                let window: Double = switch speed {
                case .slow: angle >= 180 ? 5 : 4
                case .natural: 3
                case .fast: 2.5
                }
                return Step(series: number, index: index + 1, gesture: .rotation, direction: direction, angle: angle,
                            speed: speed, side: nil,
                            instruction: "Turn \(Int(angle))° \(way)",
                            detail: "\(speed.title), flat on the table, screen up, seen from above.",
                            holdBefore: 1.5, gestureWindow: window, holdAfter: 1.5)
            }
            all.append(Series(number: number, title: "\(Int(angle))° \(way)",
                              summary: "5 turns of about \(Int(angle))° \(way): slow, natural and quick.",
                              steps: steps))
        }
        all.append(Series(number: 7, title: "Lateral moves", summary: "10 slides without turning, alternating left and right.",
                          steps: (0..<10).map { index in
                              let side = index.isMultiple(of: 2) ? "left" : "right"
                              return Step(series: 7, index: index + 1, gesture: .lateral, direction: nil, angle: nil,
                                          speed: nil, side: side, instruction: "Slide it \(side)",
                                          detail: "About 20 cm to the \(side), flat on the table, without turning it.",
                                          holdBefore: 1.5, gestureWindow: 3, holdAfter: 1.5)
                          }))
        all.append(Series(number: 8, title: "Ordinary handling",
                          summary: "10 handlings like those of a routine, without turning it on purpose.",
                          steps: ordinaryHandlings.enumerated().map { index, item in
                              Step(series: 8, index: index + 1, gesture: .ordinary, direction: nil, angle: nil, speed: nil,
                                   side: nil, instruction: item.0, detail: item.1,
                                   holdBefore: 1.5, gestureWindow: 5, holdAfter: 1.5)
                          }))
        all.append(Series(number: 9, title: "Still", summary: "3 periods of 10 seconds without touching the remote.",
                          steps: (0..<3).map { index in
                              Step(series: 9, index: index + 1, gesture: .still, direction: nil, angle: nil, speed: nil,
                                   side: nil, instruction: "Don't touch it",
                                   detail: "Leave it on the table, screen up, hands away, for 10 seconds.",
                                   holdBefore: 1.5, gestureWindow: 10, holdAfter: 1.5)
                          }))
        return all
    }()

    static var steps: [Step] { series.flatMap(\.steps) }

    /// Minimum seconds before 0° is set, more for a series' first measurement (time to read the new
    /// instruction); 0° is set only once the remote is also still. Then the countdown, in seconds.
    static let settling: Double = 1.5
    static let settlingFirst: Double = 4
    static let countdown = 3
    /// Seconds showing the result after a measurement (not recorded); longer when the measured angle is
    /// revealed (independent validation).
    static let returning: Double = 2.5
    static let returningWithResult: Double = 4
}
#endif
