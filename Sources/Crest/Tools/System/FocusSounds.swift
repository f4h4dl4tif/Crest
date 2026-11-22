import Foundation
import AVFoundation
import SwiftUI

/// Generated ambient noise for focusing. Nothing is bundled: every sample is synthesized
/// in an AVAudioSourceNode, so it loops forever without seams.
final class FocusSoundPlayer: ObservableObject {
    static let shared = FocusSoundPlayer()

    enum Sound: String, CaseIterable, Codable {
        case white, pink, brown, rain
        var title: String {
            switch self {
            case .white: "White"
            case .pink: "Pink"
            case .brown: "Brown"
            case .rain: "Rain"
            }
        }
        var symbol: String {
            switch self {
            case .white: "waveform"
            case .pink: "waveform.path"
            case .brown: "water.waves"
            case .rain: "cloud.rain.fill"
            }
        }
        fileprivate var code: Int32 {
            switch self { case .white: 0; case .pink: 1; case .brown: 2; case .rain: 3 }
        }
    }

    private struct Prefs: Codable { var sound: Sound = .rain; var volume: Double = 0.5 }

    @Published var sound: Sound { didSet { generator.kind = sound.code; save() } }
    @Published var volume: Double { didSet { engine?.mainMixerNode.outputVolume = Float(volume * volume); save() } }
    @Published private(set) var isPlaying = false
    /// True when the Pomodoro started playback (so it may also stop it).
    private(set) var startedByPomodoro = false

    private var engine: AVAudioEngine?
    private var source: AVAudioSourceNode?
    private let generator = NoiseGenerator()
    private var stopWork: DispatchWorkItem?
    private var configObserver: NSObjectProtocol?

    private init() {
        let p = Store.load(Prefs.self, from: "focus-sounds") ?? Prefs()
        sound = p.sound
        volume = p.volume
        generator.kind = p.sound.code
    }

    func toggle() { isPlaying ? stop() : play() }

    func play(byPomodoro: Bool = false) {
        stopWork?.cancel(); stopWork = nil
        startedByPomodoro = byPomodoro
        if engine == nil { buildEngine() }
        guard let engine else { return }
        generator.targetGain = 1
        if !engine.isRunning {
            do { try engine.start() } catch {
                NSLog("Crest: focus sound engine failed: \(error)")
                return
            }
        }
        isPlaying = true
    }

    func stop() {
        guard isPlaying else { return }
        isPlaying = false
        startedByPomodoro = false
        generator.targetGain = 0 // fade out, then stop the engine
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isPlaying else { return }
            self.engine?.stop()
        }
        stopWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    private func buildEngine() {
        let engine = AVAudioEngine()
        let outFormat = engine.outputNode.inputFormat(forBus: 0)
        let rate = outFormat.sampleRate > 0 ? outFormat.sampleRate : 44_100
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { return }
        generator.sampleRate = Float(rate)
        let gen = generator
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, abl -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(abl)
            let n = Int(frameCount)
            guard buffers.count > 0, let l = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let r = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
            for i in 0..<n {
                let (a, b) = gen.next()
                l[i] = a
                r?[i] = b
            }
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = Float(volume * volume)
        engine.prepare()
        self.engine = engine
        self.source = node

        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                                object: engine, queue: .main) { [weak self] _ in
            // The output device changed (headphones plugged in, etc.): rebuild on the new device.
            guard let self else { return }
            let wasPlaying = self.isPlaying
            let byPomo = self.startedByPomodoro
            self.teardown()
            if wasPlaying { self.play(byPomodoro: byPomo) }
        }
    }

    private func teardown() {
        if let o = configObserver { NotificationCenter.default.removeObserver(o); configObserver = nil }
        engine?.stop()
        if let source { engine?.detach(source) }
        engine = nil
        source = nil
        isPlaying = false
    }

    private func save() { Store.save(Prefs(sound: sound, volume: volume), to: "focus-sounds") }
}

/// Real-time noise synthesis. Runs on the audio thread; only plain value state.
private final class NoiseGenerator {
    var kind: Int32 = 3
    var targetGain: Float = 0
    var sampleRate: Float = 44_100
    private var gain: Float = 0
    private var left = Channel(seed: 0x9E37_79B9_7F4A_7C15)
    private var right = Channel(seed: 0xD1B5_4A32_D192_ED03)
    private var gust: Float = 0
    private var gustPhase: Float = 0

    func next() -> (Float, Float) {
        gain += (targetGain - gain) * 0.0004
        // Slow, shared swell so rain "breathes".
        gustPhase += 0.07 / sampleRate
        if gustPhase > 1 { gustPhase -= 1 }
        gust = 0.82 + 0.18 * sinf(gustPhase * 2 * .pi)
        let k = kind
        let rate = sampleRate
        let a = left.sample(kind: k, rate: rate, gust: gust)
        let b = right.sample(kind: k, rate: rate, gust: gust)
        return (a * gain, b * gain)
    }

    struct Channel {
        var rng: UInt64
        // Pink (Paul Kellet)
        var b0: Float = 0, b1: Float = 0, b2: Float = 0, b3: Float = 0, b4: Float = 0, b5: Float = 0, b6: Float = 0
        // Brown
        var brown: Float = 0
        // Rain
        var lp: Float = 0
        var hpPrev: Float = 0, hpOut: Float = 0
        var dropEnv: Float = 0
        var dropTone: Float = 0

        init(seed: UInt64) { rng = seed }

        mutating func white() -> Float {
            rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
            return Float(Int64(bitPattern: rng) >> 11) / Float(1 << 52)
        }

        mutating func pink(_ w: Float) -> Float {
            b0 = 0.99886 * b0 + w * 0.0555179
            b1 = 0.99332 * b1 + w * 0.0750759
            b2 = 0.96900 * b2 + w * 0.1538520
            b3 = 0.86650 * b3 + w * 0.3104856
            b4 = 0.55000 * b4 + w * 0.5329522
            b5 = -0.7616 * b5 - w * 0.0168980
            let out = b0 + b1 + b2 + b3 + b4 + b5 + b6 + w * 0.5362
            b6 = w * 0.115926
            return out * 0.11
        }

        mutating func sample(kind: Int32, rate: Float, gust: Float) -> Float {
            let w = white()
            switch kind {
            case 0:
                return w * 0.22
            case 1:
                return pink(w) * 1.1
            case 2:
                brown = (brown + 0.02 * w) / 1.02
                return brown * 3.2
            default:
                // Rain: a bed of filtered pink noise plus random high-passed droplets.
                let p = pink(w)
                lp += (p - lp) * 0.35
                // High-pass for the "hiss" of the shower.
                hpOut = 0.97 * (hpOut + p - hpPrev)
                hpPrev = p
                if white() > 1 - (42 / rate) * 2 { // ~42 drops a second
                    dropEnv = 0.25 + 0.55 * abs(white())
                }
                dropEnv *= 0.9965
                dropTone = 0.6 * dropTone + 0.4 * (w - dropTone)
                let drops = dropTone * dropEnv * 0.9
                return (lp * 0.65 + hpOut * 0.35) * gust + drops
            }
        }
    }
}
