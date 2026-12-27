import AVFoundation

/// Small, quiet sounds for the snip card, made here from sine tones so they match the motion exactly:
/// a soft chime when the card opens, a tick as the highlight moves, a tick per countdown number
/// (rising, 3 → 2 → 1) and a bright two-note pop when the choice runs.
/// Off with defaults `cardSounds` NO, or when "Play user interface sound effects" is off in System Settings.
@MainActor
final class CardSounds {
    static let shared = CardSounds()

    enum Cue { case open, move, count(Int), fire, key(Int), send }

    static var enabled: Bool {
        guard UserDefaults.standard.object(forKey: "cardSounds") as? Bool ?? true else { return false }
        // The system's own switch for interface sounds.
        let ui = UserDefaults(suiteName: "com.apple.systemsound")?.object(forKey: "com.apple.sound.uiaudio.enabled") as? Int
        return ui != 0
    }

    /// Whole sounds, ready to play. AVAudioPlayer rather than AVAudioEngine on purpose: a player node that has lost its
    /// connection to the engine throws when it starts ("player started when in a disconnected state"), and Swift can't
    /// catch that, so the app would quit. AVAudioPlayer just answers false, and that one sound is skipped.
    private var sounds: [String: Data] = [:]
    /// The latest few, kept while they play so quick ones can overlap.
    private var playing: [AVAudioPlayer] = []
    private static let rate = 44_100.0

    func play(_ cue: Cue) {
        guard Self.enabled else { return }
        let (key, notes): (String, [Note]) = switch cue {
        case .open: ("open", [Note(f: 880, at: 0, len: 0.11, gain: 0.35), Note(f: 1318.5, at: 0.055, len: 0.16, gain: 0.3)])
        case .move: ("move", [Note(f: 1760, at: 0, len: 0.025, gain: 0.22)])
        case .count(let n): ("count\(n)", [Note(f: [1, 1174.7, 1046.5, 987.8][min(max(n, 1), 3)], at: 0, len: 0.06, gain: 0.3)])
        case .key(let n):
            // A pentatonic scale, so a run of keys sounds like a little tune rather than clicks.
            { let scale = [523.3, 587.3, 659.3, 784, 880]; let f = scale[abs(n) % scale.count]
              return ("key\(f)", [Note(f: f, at: 0, len: 0.04, gain: 0.14)]) }()
        case .send: ("send", [Note(f: 659.3, at: 0, len: 0.08, gain: 0.13), Note(f: 987.8, at: 0.04, len: 0.1, gain: 0.13),
                              Note(f: 1318.5, at: 0.08, len: 0.18, gain: 0.11)])
        case .fire: ("fire", [Note(f: 1046.5, at: 0, len: 0.09, gain: 0.4), Note(f: 1568, at: 0.045, len: 0.2, gain: 0.38),
                              Note(f: 2093, at: 0.045, len: 0.14, gain: 0.12)])
        }
        // The experience's pitch: warmer and softer below 1, brighter above.
        let pitch = Motion.soundPitch
        let tuned = notes.map { Note(f: $0.f * pitch, at: $0.at, len: $0.len, gain: $0.gain * (pitch < 1 ? 0.8 : 1)) }
        let k = "\(key)@\(pitch)"
        let sound = sounds[k] ?? Self.wav(Self.samples(tuned))
        sounds[k] = sound
        guard let p = try? AVAudioPlayer(data: sound, fileTypeHint: AVFileType.wav.rawValue) else { return }
        p.volume = 0.32
        guard p.play() else { return }
        playing = playing.suffix(3) + [p]
    }

    struct Note { let f: Double; let at: Double; let len: Double; let gain: Double }

    /// Sine notes with a fast attack and an exponential fall, plus a touch of the octave for a glassy edge.
    static func samples(_ notes: [Note]) -> [Float] {
        let total = (notes.map { $0.at + $0.len }.max() ?? 0) + 0.02
        let frames = Int(total * rate)
        var out = [Float](repeating: 0, count: frames)
        for n in notes {
            let start = Int(n.at * rate), count = Int(n.len * rate)
            for i in 0..<count where start + i < frames {
                let t = Double(i) / rate
                let attack = min(1, t / 0.003)
                let env = attack * exp(-t / (n.len / 4.5))
                let s = sin(2 * .pi * n.f * t) + 0.18 * sin(4 * .pi * n.f * t)
                out[start + i] += Float(s * env * n.gain)
            }
        }
        return out
    }

    /// The samples as a 16-bit mono WAV file.
    static func wav(_ samples: [Float]) -> Data {
        var d = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        d.append(contentsOf: "RIFF".utf8); put(36 + bytes); d.append(contentsOf: "WAVE".utf8)
        d.append(contentsOf: "fmt ".utf8); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(rate)); put(UInt32(rate) * 2); put(UInt16(2)); put(UInt16(16))
        d.append(contentsOf: "data".utf8); put(bytes)
        for s in samples { put(Int16(max(-1, min(1, s)) * 32_767)) }
        return d
    }
}
