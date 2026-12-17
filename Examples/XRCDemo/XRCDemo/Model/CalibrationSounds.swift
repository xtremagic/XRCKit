#if DEBUG
import AVFoundation

/// The iPhone's beeps during a calibration: generated tones, played even with the ringer off (playback
/// category, mixed with other audio). Nothing is sent to the remote.
@MainActor
final class CalibrationSounds {
    enum Sound: CaseIterable {
        /// Countdown seconds.
        case tick
        /// Start the gesture.
        case go
        /// Stop: hold still.
        case stop
        /// A series is complete.
        case seriesDone
        /// The remote reached the target zone (guided mode).
        case target
    }

    private var players: [Sound: AVAudioPlayer] = [:]
    private var isActive = false

    func activate() {
        guard !isActive else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, options: [.mixWithOthers])
        try? session.setActive(true)
        for sound in Sound.allCases where players[sound] == nil {
            players[sound] = try? AVAudioPlayer(data: Self.wave(Self.tones(sound)))
            players[sound]?.prepareToPlay()
        }
        isActive = true
    }

    func deactivate() {
        guard isActive else { return }
        isActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    func play(_ sound: Sound) {
        guard let player = players[sound] else { return }
        player.currentTime = 0
        player.play()
    }

    /// (frequency in Hz, seconds); a frequency of 0 is silence.
    static func tones(_ sound: Sound) -> [(Double, Double)] {
        switch sound {
        case .tick: [(880, 0.08)]
        case .go: [(1320, 0.35)]
        case .stop: [(660, 0.12), (0, 0.06), (660, 0.12)]
        case .seriesDone: [(880, 0.12), (1108, 0.12), (1320, 0.22)]
        case .target: [(1568, 0.07), (0, 0.03), (2093, 0.07), (0, 0.03), (2637, 0.14)]
        }
    }

    /// A 16-bit mono WAV file of the tones, with short fades so they don't click.
    static func wave(_ tones: [(Double, Double)], sampleRate: Double = 44_100) -> Data {
        var samples: [Int16] = []
        for (frequency, duration) in tones {
            let count = Int(duration * sampleRate)
            let fade = min(count / 2, Int(0.005 * sampleRate))
            for index in 0..<count {
                guard frequency > 0 else {
                    samples.append(0)
                    continue
                }
                let envelope = Double(min(index, count - 1 - index, fade)) / Double(max(fade, 1))
                let value = sin(2 * .pi * frequency * Double(index) / sampleRate) * min(1, envelope) * 0.6
                samples.append(Int16(value * Double(Int16.max)))
            }
        }
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = samples.count * 2
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + bytes))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(sampleRate)); append(UInt32(sampleRate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(UInt32(bytes))
        for sample in samples { append(sample) }
        return data
    }
}
#endif
