import AVFoundation
import Testing
@testable import ContextLens

@MainActor @Suite struct CardSoundsTests {
    @Test func theSoundsAreRealAudio() throws {
        let samples = CardSounds.samples([.init(f: 880, at: 0, len: 0.1, gain: 0.35), .init(f: 1318.5, at: 0.05, len: 0.16, gain: 0.3)])
        let p = try AVAudioPlayer(data: CardSounds.wav(samples), fileTypeHint: AVFileType.wav.rawValue)
        #expect(abs(p.duration - 0.23) < 0.002)
        #expect(p.format.sampleRate == 44_100 && p.format.channelCount == 1)
        let loudest = samples.map(abs).max() ?? 0
        #expect(loudest > 0.1 && loudest < 1)
    }
}
