import Foundation
import AVFoundation

// One snapshot per recording segment. The audio callback never reads preferences.
public final class AyuRecordingDSP {
    private var history: [Float] = []
    private var cursor = 0
    private var phase: Float = 0
    private var oscillator: Float = 0
    private var low: Float = 0

    private let live: Int
    private let gate: Float
    private let delta: Float
    private let delay: Int
    private let feedback: Float
    private let level: Int
    private let holdMilliseconds: Int
    private var envelope: Float = 0
    public var processesAudio: Bool { live != 0 || gate > 0 || !history.isEmpty }
    public var monitorsInput: Bool { level > 0 }

    public init(round: Bool, defaults: UserDefaults = .standard) {
        let prefix = "ayu.plugin.runtime."
        func value(_ key: String, _ fallback: Int, _ limit: Int) -> Int {
            return min(limit, max(0, defaults.object(forKey: prefix + key) as? Int ?? fallback))
        }
        let voice = !round && defaults.bool(forKey: prefix + "voice_changer") ? value("voice_changer.voice_type", 1, 2) : 0
        let enabled = defaults.bool(forKey: prefix + "voice_changer_rt") && (defaults.object(forKey: prefix + "voice_changer_rt." + (round ? "enable_round" : "enable_voice")) as? Bool ?? true)
        live = enabled ? value("voice_changer_rt.effect", 1, 3) : 0
        let custom = !round && defaults.bool(forKey: prefix + "voice_changer_rust")
        let ratio: Float = [1, 0.76, 0.54][voice]
        let shift = custom ? powf(2, Float(value("voice_changer_rust.custom_pitch", 5, 10) - 5) / 10) : 1
        delta = (1 - ratio * shift) / 1440
        feedback = custom ? Float(value("voice_changer_rust.custom_feedback", 3, 8)) / 10 : 0
        delay = feedback > 0 ? value("voice_changer_rust.custom_delay", 3, 10) * 1440 : 0
        gate = enabled ? Float(value("voice_changer_rt.gate", 0, 100)) * 20 : 0
        let monitor = defaults.bool(forKey: prefix + "lyu_mic_switch") && (defaults.object(forKey: prefix + "lyu_mic_switch." + (round ? "round" : "voice")) as? Bool ?? true)
        level = monitor ? max(1, value("lyu_mic_switch.level", 6, 30)) : 0
        holdMilliseconds = [1100, 700, 350][value("lyu_mic_switch.mode", 1, 2)]
        if delta != 0 || delay > 0 { history = [Float](repeating: 0, count: 16384) }
    }

    public func apply(_ samples: UnsafeMutableBufferPointer<Int16>, sampleRate: Float = 48000) {
        guard processesAudio, sampleRate >= 8000, sampleRate <= 192000 else { return }
        let increment = 2 * Float.pi * 85 / sampleRate
        let decay = expf(-1 / (sampleRate * 0.04))
        for index in samples.indices {
            var sample = Float(samples[index])
            if gate > 0 {
                envelope = max(abs(sample), envelope * decay)
                sample *= min(1, envelope / gate)
            }
            if delay > 0 { sample += history[(cursor - delay) & 16383] * feedback }
            if !history.isEmpty { history[cursor] = sample }
            if delta != 0 {
                // Two overlapping delay taps crossfade at the wrap of each pitch window.
                let other = phase < 0.5 ? phase + 0.5 : phase - 0.5
                let mix = 1 - abs(phase * 2 - 1)
                sample = tap(phase) * mix + tap(other) * (1 - mix)
                phase += delta
                phase -= floorf(phase)
            }
            cursor = (cursor + 1) & 16383
            switch live {
            case 1:
                sample *= sinf(oscillator)
                oscillator += increment
                if oscillator >= 2 * Float.pi { oscillator -= 2 * Float.pi }
            case 2:
                low += 0.2 * (sample - low)
                sample = tanhf(low / 5500) * 14500
            case 3:
                sample = (sample / 256).rounded() * 256
            default: break
            }
            samples[index] = Int16(clamping: Int(sample))
        }
    }
    private func tap(_ phase: Float) -> Float {
        let offset = phase * 1440
        let index = cursor - Int(offset)
        let a = history[index & 16383]
        return a + (history[(index - 1) & 16383] - a) * (offset - Float(Int(offset)))
    }

    private var speechPeak = 0
    private var quietFrames = 0
    private var micCooldown = 0
    private var previousMic: (AVAudioSessionPortDescription, AVAudioSessionDataSourceDescription?)?

    public func monitorMicrophone(_ samples: UnsafeMutableBufferPointer<Int16>, sampleRate: Int = 48000) {
        guard monitorsInput, !samples.isEmpty, (8000...192000).contains(sampleRate) else { return }
        if self.micCooldown > 0 { self.micCooldown -= samples.count; return }
        let peak = samples.reduce(0) { max($0, abs(Int($1))) }
        self.speechPeak = max(peak, self.speechPeak - self.speechPeak * samples.count / (sampleRate * 6))
        // A mono stream cannot compare microphones. Ignore digital silence and short pauses.
        self.quietFrames = self.speechPeak > 2500 && peak > 6 && peak < self.speechPeak * level / 100 ? self.quietFrames + samples.count : 0
        guard self.quietFrames >= sampleRate * holdMilliseconds / 1000 else { return }
        self.quietFrames = 0
        self.micCooldown = sampleRate * 5
        self.speechPeak = 0
        guard let input = AVAudioSession.sharedInstance().currentRoute.inputs.first, input.portType == .builtInMic,
              let options = input.dataSources, options.count > 1,
              let index = options.firstIndex(where: { $0.dataSourceID == input.selectedDataSource?.dataSourceID }) else { return }
        let original = input.preferredDataSource
        do {
            try input.setPreferredDataSource(options[(index + 1) % options.count])
            if self.previousMic == nil { self.previousMic = (input, original) }
        } catch { return }
    }

    public func restoreMicrophone() {
        if let (port, source) = self.previousMic {
            try? port.setPreferredDataSource(source)
            self.previousMic = nil
        }
    }

    deinit { self.restoreMicrophone() }
}
