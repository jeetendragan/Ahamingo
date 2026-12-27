import AppKit
import SwiftUI

/// How Ahamingo looks, moves and sounds, as one preset: typing feel, card background, motion and sounds.
/// Settings › Experience. Each persona brings one (Persona.experience); you can mix them by hand after.
struct Experience: Equatable, Identifiable {
    let id: String
    let name: String
    let symbol: String
    let blurb: String
    /// Typing feel without the text size (that one stays yours).
    let typing: TypingFeel
    let solidity: Double
    let sounds: Bool
    /// 0.8…1.25: lower is softer and warmer, higher is brighter.
    let soundPitch: Double
    let motion: Double

    static let standard = Experience(id: "standard", name: "Balanced", symbol: "circle.lefthalf.filled",
                                     blurb: "A soft glow as you type and gentle sounds. Ahamingo's own defaults.",
                                     typing: .standard, solidity: CardBackdrop.defaultSolidity, sounds: true, soundPitch: 1,
                                     motion: 1)
    static let calm = Experience(id: "calm", name: "Calm", symbol: "leaf",
                                 blurb: "Slower, softer and warmer: a glow that grows with your question and low, quiet tones.",
                                 typing: .calm, solidity: 0.85, sounds: true, soundPitch: 0.85,
                                 motion: 0.7)
    static let playful = Experience(id: "playful", name: "Playful", symbol: "balloon",
                                    blurb: "Bouncy cards, a musical tick on every key and bright pops.",
                                    typing: .playful, solidity: 0.7, sounds: true, soundPitch: 1.15,
                                    motion: 1.6)
    static let minimal = Experience(id: "minimal", name: "Minimal", symbol: "square",
                                    blurb: "Solid cards, no sounds and no animation.",
                                    typing: .smart, solidity: 1, sounds: false, soundPitch: 1,
                                    motion: 0)
    static let presets = [standard, calm, playful, minimal]

    static func preset(_ id: String) -> Experience? { presets.first { $0.id == id } }

    /// Writes the preset to the settings each piece already reads.
    func apply() {
        let d = UserDefaults.standard
        TypingFeel.current = typing.with(size: TypingFeel.current.size)
        d.set(solidity, forKey: "cardSolidity")
        d.set(sounds, forKey: "cardSounds")
        d.set(soundPitch, forKey: "soundPitch")
        d.set(motion, forKey: "motion")
        NotificationCenter.default.post(name: .experienceChanged, object: nil)
    }

    /// The preset the settings match now, or nil for a mix of your own.
    static var matching: Experience? {
        let d = UserDefaults.standard
        let feel = TypingFeel.current
        func dbl(_ k: String, _ def: Double) -> Double { d.object(forKey: k) as? Double ?? def }
        func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) as? Bool ?? def }
        return presets.first { e in
            e.typing.with(size: feel.size) == feel
                && abs(dbl("cardSolidity", CardBackdrop.defaultSolidity) - e.solidity) < 0.01
                && bool("cardSounds", true) == e.sounds
                && (!e.sounds || abs(Motion.soundPitch - e.soundPitch) < 0.01)
                && abs(Motion.level - e.motion) < 0.01
        }
    }
}

extension Notification.Name {
    static let experienceChanged = Notification.Name("experienceChanged")
}

/// How much things move (defaults `motion`: 0 still, 1 normal, up to 1.6 lively) and the sounds' pitch.
/// Reduce Motion in System Settings always wins.
enum Motion {
    static var level: Double { UserDefaults.standard.object(forKey: "motion") as? Double ?? 1 }
    static var soundPitch: Double { UserDefaults.standard.object(forKey: "soundPitch") as? Double ?? 1 }

    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// How a card comes in: its starting scale and the animation.
    static func appear(level: Double = Motion.level) -> (scale: CGFloat, offset: CGFloat, animation: Animation) {
        if reduced || level < 0.05 { return (1, 0, .easeOut(duration: 0.12)) }
        let l = min(1.6, level)
        // At 1 this is the card's original spring (0.96, response 0.32, damping 0.82).
        let scale = 1 - 0.04 * l
        let damping = max(0.55, 0.82 - max(0, l - 1) * 0.4)
        return (scale, l > 1 ? -8 * (l - 1) : 0, .spring(response: 0.32 + (1 - min(l, 1)) * 0.1, dampingFraction: damping))
    }
}
