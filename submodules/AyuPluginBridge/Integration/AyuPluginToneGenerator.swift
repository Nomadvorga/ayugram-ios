import AVFoundation
import Foundation

/// One tone of Android's generator (`ToneGenerator::sToneDescriptors`): segments played in order,
/// then `repeats` more times; a segment without frequencies is silence, one without a length sounds
/// until the tone is stopped.
public struct AyuPluginTone: Sendable, Equatable {
    public struct Segment: Sendable, Equatable {
        /// nil: until stopped.
        public let milliseconds: Int?
        public let frequencies: [Double]
    }

    public let segments: [Segment]
    public let repeats: Int

    /// `ToneGenerator.TONE_DTMF_*` (0 to 15) and `TONE_PROP_*` (24 to 28). The supervisory tones depend
    /// on the SIM's country on Android and the CDMA tones on its network; neither is here.
    public static let table: [Int64: AyuPluginTone] = {
        var table: [Int64: AyuPluginTone] = [:]
        let pairs: [(Double, Double)] = [(1336, 941), (1209, 697), (1336, 697), (1477, 697), (1209, 770), (1336, 770), (1477, 770), (1209, 852),
                                         (1336, 852), (1477, 852), (1209, 941), (1477, 941), (1633, 697), (1633, 770), (1633, 852), (1633, 941)]
        for (index, pair) in pairs.enumerated() {
            table[Int64(index)] = AyuPluginTone(segments: [Segment(milliseconds: nil, frequencies: [pair.0, pair.1])], repeats: 0)
        }
        let beep = Segment(milliseconds: 40, frequencies: [400, 1200])
        table[24] = AyuPluginTone(segments: [beep], repeats: 0)
        table[25] = AyuPluginTone(segments: [Segment(milliseconds: 100, frequencies: [1200]), Segment(milliseconds: 100, frequencies: [])], repeats: 1)
        table[26] = AyuPluginTone(segments: [Segment(milliseconds: 400, frequencies: [300, 400, 500])], repeats: 0)
        table[27] = AyuPluginTone(segments: [Segment(milliseconds: 200, frequencies: [400, 1200])], repeats: 0)
        table[28] = AyuPluginTone(segments: [beep, Segment(milliseconds: 200, frequencies: []), beep], repeats: 0)
        return table
    }()

    /// Samples per second of what `render` writes.
    public static let sampleRate: Double = 44_100
    /// Android's generator works in pieces of 20 ms and lets a tone die away over the piece after its end.
    static let fadeMilliseconds = 20
    /// `TONEGEN_GAIN`, shared by the waves of a segment.
    static let amplitude = 0.9

    /// What `render` answers: mono samples, and whether they sound over and over until stopped.
    public struct Rendering: Sendable, Equatable {
        public let samples: [Float]
        public let loops: Bool
    }

    /// The tone as samples, cut after `limit` milliseconds when one is given. A tone that would
    /// sound longer than `longest` milliseconds comes as one second to loop (every frequency is a
    /// whole number of hertz, so a second holds whole waves); its owner stops it at the limit.
    public func render(limit: Int?, longest: Int = 30_000) -> Rendering {
        let rate = Self.sampleRate
        func count(_ milliseconds: Int) -> Int { Int(Double(milliseconds) * rate / 1000) }
        func wave(_ frequencies: [Double], _ index: Int) -> Float {
            let level = Self.amplitude / Double(frequencies.count)
            return Float(frequencies.reduce(0) { $0 + level * sin(2 * Double.pi * $1 * Double(index) / rate) })
        }
        var played = 0, started = false
        var samples: [Float] = []
        let fade = count(Self.fadeMilliseconds)
        passes: for _ in 0...self.repeats {
            for segment in self.segments {
                let left = limit.map { $0 - played }
                // The limit is over; a limit of nothing still lets the first segment die away.
                if let left, left <= 0, started { break passes }
                started = true
                guard let defined = segment.milliseconds ?? left, defined <= longest else {
                    return Rendering(samples: (0..<Int(rate)).map { wave(segment.frequencies, $0) }, loops: true)
                }
                let length = min(defined, left ?? defined)
                let start = count(played), steady = count(length)
                played += length
                if samples.count < start + steady { samples.append(contentsOf: [Float](repeating: 0, count: start + steady - samples.count)) }
                guard !segment.frequencies.isEmpty else { continue }
                // The tail overlaps what follows, as the generator's last piece does.
                if samples.count < start + steady + fade { samples.append(contentsOf: [Float](repeating: 0, count: start + steady + fade - samples.count)) }
                for index in 0..<(steady + fade) {
                    let level = index < steady ? 1 : Float(steady + fade - index) / Float(fade)
                    samples[start + index] += level * wave(segment.frequencies, index)
                }
            }
        }
        return Rendering(samples: samples, loops: false)
    }

    /// The gain of Android's volume scale (`AudioSystem::linearToLog`): half a decibel per step below 100, 0 is silence.
    public static func gain(volume: Int64) -> Float {
        volume == 0 ? 0 : Float(min(1, pow(10, -Double(100 - volume) / 40)))
    }
}

/// What plays tones. Called on the tone queue only. Tests supply a fake.
public protocol AyuPluginToneOutput: AnyObject {
    /// Plays mono samples of `AyuPluginTone.sampleRate` on `voice` in place of what it played, over and over when `loops`.
    func play(voice: Int, samples: [Float], loops: Bool, gain: Float)
    func stop(voice: Int)
    /// The voice will not be used again.
    func remove(voice: Int)
}

/// `media.tone.*` (`Python/protocol.md`, "Tones"): the tones of `android.media.ToneGenerator`.
/// Calls arrive on the host worker, where a tone is validated and rendered, so a call answers
/// without waiting for the audio; the output is driven on a queue of its own after the call returned.
public final class AyuPluginToneBridge: @unchecked Sendable {
    public static let shared = AyuPluginToneBridge()
    public static let operations = ["media.tone.start", "media.tone.stop", "media.tone.release"]

    public struct Environment: Sendable {
        /// Tone queue: the output, made at the first tone.
        public let makeOutput: @Sendable (DispatchQueue) -> AyuPluginToneOutput

        public init(makeOutput: @escaping @Sendable (DispatchQueue) -> AyuPluginToneOutput) { self.makeOutput = makeOutput }

        public static let system = Environment(makeOutput: { AyuPluginSystemToneOutput(queue: $0) })
    }

    static let generatorsPerPlugin = 8
    static let volumeBound: Int64 = 1000

    private struct Key: Hashable { let owner: String; let generator: Int64 }
    private struct Voice { let index: Int; var serial: UInt64 = 0 }

    private let environment: Environment
    private let queue = DispatchQueue(label: "ayu.plugin.tone", qos: .userInitiated)
    private let lock = NSLock()
    private var voices: [Key: Voice] = [:]
    private var nextVoice = 0
    /// Tone queue only.
    private var output: AyuPluginToneOutput?

    public init(environment: Environment = .system) { self.environment = environment }

    public var capabilities: [String] { Self.operations }

    // MARK: Worker

    func prepareCall(pluginID owner: String, operation: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeProviderResult {
        guard !Thread.isMainThread else { throw AyuBridgeFailure("wrong_thread", "Bridge dispatch cannot run on main") }
        guard let generator = arguments["generator"]?.integer, (1...Int64(Int32.max)).contains(generator) else { throw Self.invalid("Invalid tone generator") }
        let key = Key(owner: owner, generator: generator)
        switch operation {
        case "media.tone.start":
            guard Set(arguments.keys) == ["generator", "tone", "volume", "duration"], let type = arguments["tone"]?.integer,
                  let volume = arguments["volume"]?.integer, (-Self.volumeBound...Self.volumeBound).contains(volume),
                  let duration = arguments["duration"]?.integer, (-1...Int64(Int32.max)).contains(duration) else {
                throw Self.invalid("Invalid media.tone.start arguments")
            }
            guard let tone = AyuPluginTone.table[type] else { throw AyuBridgeFailure.unsupported("tone type \(type)") }
            let limit = duration < 0 ? nil : Int(duration)
            let rendering = tone.render(limit: limit)
            let gain = AyuPluginTone.gain(volume: volume)
            self.lock.lock()
            let known = self.voices[key] != nil
            let held = self.voices.keys.filter { $0.owner == owner }.count
            self.lock.unlock()
            guard known || held < Self.generatorsPerPlugin else { throw AyuBridgeFailure("resource_limit", "Too many tone generators") }
            return AyuBridgeProviderResult(.value(.bool(true)), commit: { _ in
                let (index, serial) = self.begin(key)
                self.queue.async {
                    let output = self.output ?? self.environment.makeOutput(self.queue)
                    self.output = output
                    output.play(voice: index, samples: rendering.samples, loops: rendering.loops, gain: gain)
                }
                // A tone without an end of its own that was given one too long to render.
                if rendering.loops, let limit {
                    self.queue.asyncAfter(deadline: .now() + .milliseconds(limit)) {
                        guard self.serial(key) == serial else { return }
                        self.output?.stop(voice: index)
                    }
                }
            })
        case "media.tone.stop", "media.tone.release":
            guard arguments.count == 1 else { throw Self.invalid("Invalid " + operation + " arguments") }
            let release = operation == "media.tone.release"
            return AyuBridgeProviderResult(.value(.null), commit: { _ in self.end(key, release: release) })
        default:
            throw AyuBridgeFailure.unsupported(operation)
        }
    }

    /// Unload: the plugin's tones stop and its generators are gone.
    func detach(pluginID owner: String) {
        self.lock.lock()
        let keys = self.voices.keys.filter { $0.owner == owner }
        self.lock.unlock()
        keys.forEach { self.end($0, release: true) }
    }

    /// Tests: returns once everything started so far has reached the output.
    func settle() { self.queue.sync {} }

    private func begin(_ key: Key) -> (index: Int, serial: UInt64) {
        self.lock.lock(); defer { self.lock.unlock() }
        var voice = self.voices[key] ?? { self.nextVoice += 1; return Voice(index: self.nextVoice) }()
        voice.serial &+= 1
        self.voices[key] = voice
        return (voice.index, voice.serial)
    }

    private func end(_ key: Key, release: Bool) {
        self.lock.lock()
        guard var voice = self.voices[key] else { self.lock.unlock(); return }
        voice.serial &+= 1
        self.voices[key] = release ? nil : voice
        self.lock.unlock()
        self.queue.async {
            self.output?.stop(voice: voice.index)
            if release { self.output?.remove(voice: voice.index) }
        }
    }

    private func serial(_ key: Key) -> UInt64? {
        self.lock.lock(); defer { self.lock.unlock() }
        return self.voices[key]?.serial
    }

    private static func invalid(_ message: String) -> AyuBridgeFailure { AyuBridgeFailure("invalid_arguments", message) }
}

/// One `AVAudioEngine` for every tone: a player per voice, all of one format, mixed into the output
/// on the application's audio session (`AyuPluginAudioSession`). The output closes a while after the last tone.
final class AyuPluginSystemToneOutput: AyuPluginToneOutput, @unchecked Sendable {
    private final class Voice {
        let player = AVAudioPlayerNode()
        var generation: UInt64 = 0
        var playing = false
    }

    /// How long the output stays open after the last tone.
    static let idle: TimeInterval = 3

    private let queue: DispatchQueue
    private let engine = AVAudioEngine()
    private let format = AVAudioFormat(standardFormatWithSampleRate: AyuPluginTone.sampleRate, channels: 1)
    private var voices: [Int: Voice] = [:]
    private var observer: NSObjectProtocol?
    private var idleCheck: UInt64 = 0

    init(queue: DispatchQueue) {
        self.queue = queue
        // The output changed (headphones, a call): the engine stopped and every tone is over.
        self.observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: self.engine, queue: nil) { [weak self] _ in
            queue.async { self?.voices.values.forEach { $0.generation &+= 1; $0.playing = false; $0.player.stop() } }
        }
    }

    deinit {
        if let observer = self.observer { NotificationCenter.default.removeObserver(observer) }
    }

    func play(voice index: Int, samples: [Float], loops: Bool, gain: Float) {
        // Without an output the engine raises instead of failing.
        guard let format = self.format, !samples.isEmpty, self.engine.outputNode.outputFormat(forBus: 0).channelCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)), let channel = buffer.floatChannelData?[0] else {
            self.stop(voice: index)
            return
        }
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        let voice = self.voices[index] ?? {
            let voice = Voice()
            self.engine.attach(voice.player)
            self.engine.connect(voice.player, to: self.engine.mainMixerNode, format: format)
            self.voices[index] = voice
            return voice
        }()
        voice.generation &+= 1
        let generation = voice.generation
        voice.player.stop()
        voice.player.volume = gain
        if !self.engine.isRunning {
            AyuPluginAudioSession.prepareForPlayback()
            self.engine.prepare()
            do { try self.engine.start() } catch { voice.playing = false; return }
        }
        if loops {
            voice.player.scheduleBuffer(buffer, at: nil, options: .loops)
        } else {
            voice.player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self, weak voice] _ in
                self?.queue.async {
                    guard let self, let voice, voice.generation == generation else { return }
                    voice.playing = false
                    self.closeWhenIdle()
                }
            }
        }
        voice.playing = true
        voice.player.play()
    }

    func stop(voice index: Int) {
        guard let voice = self.voices[index] else { return }
        voice.generation &+= 1
        voice.playing = false
        voice.player.stop()
        self.closeWhenIdle()
    }

    func remove(voice index: Int) {
        guard let voice = self.voices.removeValue(forKey: index) else { return }
        voice.player.stop()
        self.engine.detach(voice.player)
        self.closeWhenIdle()
    }

    /// Whether a voice still sounds (tests).
    func isPlaying(voice index: Int) -> Bool { self.voices[index]?.playing ?? false }

    private func closeWhenIdle() {
        guard !self.voices.values.contains(where: { $0.playing }) else { return }
        self.idleCheck &+= 1
        let check = self.idleCheck
        self.queue.asyncAfter(deadline: .now() + Self.idle) { [weak self] in
            guard let self, self.idleCheck == check, !self.voices.values.contains(where: { $0.playing }) else { return }
            self.engine.pause()
        }
    }
}
