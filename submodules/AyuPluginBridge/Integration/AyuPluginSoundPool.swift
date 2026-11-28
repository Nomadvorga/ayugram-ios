import AVFoundation
import Foundation

/// A sound decoded into memory. Tests make one without samples.
public final class AyuPluginSoundPoolSound: @unchecked Sendable {
    /// The memory the samples take.
    public let bytes: Int
    let buffer: AVAudioPCMBuffer?

    public init(bytes: Int) { self.bytes = bytes; self.buffer = nil }

    init(buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
        self.bytes = Int(buffer.frameLength) * Int(buffer.format.channelCount) * MemoryLayout<Float>.size
    }
}

/// The voices of one pool, numbered from 0. Called on the pool queue only. Tests supply a fake.
public protocol AyuPluginSoundPoolEngine: AnyObject {
    /// Plays `sound` on `voice` in place of what it played: once and `loop` more times, forever when
    /// `loop` is negative. `finished` is called on any thread when the sound has played to its end;
    /// a call after `stop` or another `play` of the voice must be harmless.
    func play(voice: Int, sound: AyuPluginSoundPoolSound, volume: Float, pan: Float, loop: Int, rate: Float, finished: @escaping @Sendable () -> Void)
    func setPaused(_ paused: Bool, voice: Int)
    func configure(voice: Int, volume: Float, pan: Float, rate: Float)
    func stop(voice: Int)
    /// Stops every voice for good.
    func shutdown()
}

/// `media.pool.*` (`Python/protocol.md`, "Sound pool"): the short sounds of `android.media.SoundPool`.
/// Calls arrive on the host worker, where the sounds are decoded and the streams are allotted, so a
/// call answers without waiting for the audio; the voices are driven on a queue of their own after
/// the call returned.
public final class AyuPluginSoundPoolBridge: @unchecked Sendable {
    public static let shared = AyuPluginSoundPoolBridge()
    public static let operations = ["media.pool.load", "media.pool.play", "media.pool.stream", "media.pool.configure", "media.pool.unload", "media.pool.release"]

    public struct Environment: Sendable {
        /// Worker: the samples of a local file the system can decode.
        public let decode: @Sendable (URL) throws -> AyuPluginSoundPoolSound
        /// Pool queue: the voices of a new pool, which may use the queue for their own work.
        public let makeEngine: @Sendable (DispatchQueue) -> AyuPluginSoundPoolEngine

        public init(decode: @escaping @Sendable (URL) throws -> AyuPluginSoundPoolSound, makeEngine: @escaping @Sendable (DispatchQueue) -> AyuPluginSoundPoolEngine) {
            self.decode = decode; self.makeEngine = makeEngine
        }

        public static let system = Environment(decode: { try AyuPluginSystemSoundPoolEngine.decode($0) }, makeEngine: { AyuPluginSystemSoundPoolEngine(queue: $0) })
    }

    static let maximumPools = 4
    static let maximumSounds = 256
    static let maximumStreams = 32
    static let maximumLoop = 255
    static let maximumPathBytes = 8192
    /// Decoded samples one plugin may hold.
    static let maximumBytes = 64 << 20
    /// Android keeps at most 1 MiB of 16-bit samples of a sound and drops the rest.
    static let maximumSoundBytes = 1 << 20
    private static let identifiers: ClosedRange<Int64> = 1...Int64(Int32.max)

    private struct Key: Hashable {
        let owner: String
        let pool: Int64
    }

    private struct Voice {
        let stream: Int64
        /// Distinguishes this stream from the one that had the voice before.
        let token: UInt64
        var priority: Int64
        var left: Double
        var right: Double
        var rate: Double
        var paused = false
        /// Paused by `autoPause`, so `autoResume` plays it on.
        var held = false
    }

    private struct Pool {
        let token: UInt64
        var sounds: [Int64: AyuPluginSoundPoolSound] = [:]
        var voices: [Voice?]
    }

    private let environment: Environment
    private let queue = DispatchQueue(label: "ayu.plugin.soundpool", qos: .userInitiated)
    private let lock = NSLock()
    private var pools: [Key: Pool] = [:]
    private var nextToken: UInt64 = 0
    /// Pool queue only.
    private var engines: [Key: (token: UInt64, engine: AyuPluginSoundPoolEngine)] = [:]

    public init(environment: Environment = .system) { self.environment = environment }

    public var capabilities: [String] { Self.operations }

    // MARK: Worker

    func prepareCall(pluginID owner: String, operation: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeProviderResult {
        guard !Thread.isMainThread else { throw AyuBridgeFailure("wrong_thread", "Bridge dispatch cannot run on main") }
        guard let pool = arguments["pool"]?.integer, Self.identifiers.contains(pool) else { throw Self.invalid("Invalid pool") }
        let key = Key(owner: owner, pool: pool)
        let expected: Set<String>
        switch operation {
        case "media.pool.load": expected = ["pool", "sound", "path", "streams"]
        case "media.pool.play": expected = ["pool", "sound", "stream", "left", "right", "priority", "loop", "rate"]
        case "media.pool.stream": expected = ["pool", "stream", "action"]
        case "media.pool.configure": expected = ["pool", "stream", "left", "right", "rate", "priority"]
        case "media.pool.unload": expected = ["pool", "sound"]
        case "media.pool.release": expected = ["pool"]
        default: throw AyuBridgeFailure.unsupported(operation)
        }
        guard Set(arguments.keys) == expected else { throw Self.invalid("Invalid " + operation + " arguments") }

        switch operation {
        case "media.pool.load": return try self.load(key, arguments)
        case "media.pool.play": return try self.play(key, arguments)
        case "media.pool.stream": return try self.stream(key, arguments)
        case "media.pool.configure": return try self.configure(key, arguments)
        case "media.pool.unload":
            guard let sound = arguments["sound"]?.integer, Self.identifiers.contains(sound) else { throw Self.invalid("Invalid sound") }
            self.lock.lock()
            let removed = self.pools[key]?.sounds.removeValue(forKey: sound) != nil
            self.lock.unlock()
            return AyuBridgeProviderResult(.value(.bool(removed)))
        default:
            return AyuBridgeProviderResult(.value(.null), commit: { _ in self.free([key]) })
        }
    }

    /// Unload: the plugin's pools fall silent and are freed.
    func detach(pluginID owner: String) {
        self.lock.lock()
        let keys = self.pools.keys.filter { $0.owner == owner }
        self.lock.unlock()
        self.free(keys)
    }

    private func load(_ key: Key, _ arguments: [String: AyuBridgeValue]) throws -> AyuBridgeProviderResult {
        guard let sound = arguments["sound"]?.integer, Self.identifiers.contains(sound), let path = arguments["path"]?.string,
              let streams = arguments["streams"]?.integer, (1...Int64(Self.maximumStreams)).contains(streams) else { throw Self.invalid("Invalid media.pool.load arguments") }
        guard path.hasPrefix("/"), path.utf8.count <= Self.maximumPathBytes, !path.utf8.contains(0) else { throw Self.invalid("Invalid path") }
        var status = stat()
        guard stat(path, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { throw Self.invalid("The path is not a file") }

        self.lock.lock()
        let existing = self.pools[key]
        let count = self.pools.keys.filter { $0.owner == key.owner }.count
        self.lock.unlock()
        if let existing {
            guard existing.voices.count == Int(streams), existing.sounds[sound] == nil else { throw Self.invalid("The pool or the sound is already defined otherwise") }
            guard existing.sounds.count < Self.maximumSounds else { throw AyuBridgeFailure("resource_limit", "Too many sounds are loaded") }
        } else {
            guard count < Self.maximumPools else { throw AyuBridgeFailure("resource_limit", "Too many sound pools are open") }
        }
        let decoded: AyuPluginSoundPoolSound
        do { decoded = try self.environment.decode(URL(fileURLWithPath: path)) } catch { throw Self.invalid("The file is not audio the system can decode") }

        self.lock.lock()
        let held = self.pools.reduce(0) { total, entry in entry.key.owner == key.owner ? total + entry.value.sounds.values.reduce(0) { $0 + $1.bytes } : total }
        guard held + decoded.bytes <= Self.maximumBytes, self.pools[key]?.sounds[sound] == nil else {
            self.lock.unlock()
            throw AyuBridgeFailure("resource_limit", "The loaded sounds take too much memory")
        }
        let created = self.pools[key] == nil
        if created {
            self.nextToken &+= 1
            self.pools[key] = Pool(token: self.nextToken, voices: Array(repeating: nil, count: Int(streams)))
        }
        self.pools[key]?.sounds[sound] = decoded
        self.lock.unlock()
        return AyuBridgeProviderResult(.value(.null), rollback: {
            self.lock.lock()
            self.pools[key]?.sounds.removeValue(forKey: sound)
            let empty = created && self.pools[key]?.sounds.isEmpty == true
            self.lock.unlock()
            if empty { self.free([key]) }
        })
    }

    private func play(_ key: Key, _ arguments: [String: AyuBridgeValue]) throws -> AyuBridgeProviderResult {
        guard let sound = arguments["sound"]?.integer, Self.identifiers.contains(sound),
              let stream = arguments["stream"]?.integer, Self.identifiers.contains(stream),
              let priority = arguments["priority"]?.integer, (Int64(Int32.min)...Int64(Int32.max)).contains(priority),
              let loop = arguments["loop"]?.integer, (-1...Int64(Self.maximumLoop)).contains(loop),
              let left = Self.volume(arguments["left"]), let right = Self.volume(arguments["right"]), let rate = Self.rate(arguments["rate"]) else {
            throw Self.invalid("Invalid media.pool.play arguments")
        }
        self.lock.lock()
        guard var pool = self.pools[key], let decoded = pool.sounds[sound] else {
            self.lock.unlock()
            return AyuBridgeProviderResult(.value(.bool(false)))
        }
        // A free voice, or the one of the lowest priority, the oldest among equals; a sound less
        // important than everything that plays is not played.
        var index = pool.voices.firstIndex { $0 == nil }
        if index == nil {
            let victim = pool.voices.indices.min { first, second in
                let a = pool.voices[first]!, b = pool.voices[second]!
                return a.priority != b.priority ? a.priority < b.priority : a.token < b.token
            }
            if let victim, pool.voices[victim]!.priority <= priority { index = victim }
        }
        guard let index else {
            self.lock.unlock()
            return AyuBridgeProviderResult(.value(.bool(false)))
        }
        self.nextToken &+= 1
        let token = self.nextToken, previous = pool.voices[index], poolToken = pool.token
        pool.voices[index] = Voice(stream: stream, token: token, priority: priority, left: left, right: right, rate: rate)
        self.pools[key] = pool
        self.lock.unlock()
        let (volume, pan) = Self.mix(left, right)
        return AyuBridgeProviderResult(.value(.bool(true)), rollback: {
            self.lock.lock()
            if self.pools[key]?.voices[index]?.token == token { self.pools[key]?.voices[index] = previous }
            self.lock.unlock()
        }, commit: { _ in
            self.queue.async {
                guard self.voice(key, index)?.token == token, let engine = self.engine(key, poolToken) else { return }
                engine.play(voice: index, sound: decoded, volume: volume, pan: pan, loop: Int(loop), rate: Float(rate)) { self.finished(key, index, token) }
            }
        })
    }

    private func stream(_ key: Key, _ arguments: [String: AyuBridgeValue]) throws -> AyuBridgeProviderResult {
        guard let action = arguments["action"]?.string, ["pause", "resume", "stop"].contains(action), let target = arguments["stream"] else {
            throw Self.invalid("Invalid media.pool.stream arguments")
        }
        let stream: Int64?
        if case .null = target, action != "stop" { stream = nil }
        else if let value = target.integer, Self.identifiers.contains(value) { stream = value }
        else { throw Self.invalid("Invalid stream") }

        self.lock.lock()
        var drive: [(index: Int, token: UInt64)] = []
        if var pool = self.pools[key] {
            for index in pool.voices.indices {
                guard var voice = pool.voices[index], stream == nil || voice.stream == stream else { continue }
                switch action {
                case "stop":
                    pool.voices[index] = nil
                case "pause":
                    guard !voice.paused else { continue }
                    voice.paused = true; voice.held = stream == nil
                    pool.voices[index] = voice
                default:
                    guard voice.paused, stream != nil || voice.held else { continue }
                    voice.paused = false; voice.held = false
                    pool.voices[index] = voice
                }
                drive.append((index, voice.token))
            }
            self.pools[key] = pool
        }
        self.lock.unlock()
        let voices = drive
        return AyuBridgeProviderResult(.value(.null), commit: { _ in
            guard !voices.isEmpty else { return }
            self.queue.async {
                guard let engine = self.engines[key]?.engine else { return }
                for (index, token) in voices {
                    if action == "stop" {
                        // The voice may already play the next stream.
                        if self.voice(key, index) == nil { engine.stop(voice: index) }
                    } else if let voice = self.voice(key, index), voice.token == token {
                        engine.setPaused(voice.paused, voice: index)
                    }
                }
            }
        })
    }

    private func configure(_ key: Key, _ arguments: [String: AyuBridgeValue]) throws -> AyuBridgeProviderResult {
        func optional<T>(_ name: String, _ read: (AyuBridgeValue?) -> T?) throws -> T? {
            if case .null? = arguments[name] { return nil }
            guard let value = read(arguments[name]) else { throw Self.invalid("Invalid " + name) }
            return value
        }
        guard let stream = arguments["stream"]?.integer, Self.identifiers.contains(stream) else { throw Self.invalid("Invalid stream") }
        let left = try optional("left", Self.volume), right = try optional("right", Self.volume), rate = try optional("rate", Self.rate)
        let priority = try optional("priority") { value -> Int64? in
            guard let value = value?.integer, (Int64(Int32.min)...Int64(Int32.max)).contains(value) else { return nil }
            return value
        }
        guard (left == nil) == (right == nil) else { throw Self.invalid("The two volumes are set together") }

        self.lock.lock()
        var changed: (index: Int, voice: Voice)?
        if let index = self.pools[key]?.voices.firstIndex(where: { $0?.stream == stream }), var voice = self.pools[key]?.voices[index] {
            if let left, let right { voice.left = left; voice.right = right }
            if let rate { voice.rate = rate }
            if let priority { voice.priority = priority }
            self.pools[key]?.voices[index] = voice
            if left != nil || rate != nil { changed = (index, voice) }
        }
        self.lock.unlock()
        let target = changed
        return AyuBridgeProviderResult(.value(.null), commit: { _ in
            guard let target else { return }
            self.queue.async {
                guard self.voice(key, target.index)?.token == target.voice.token, let engine = self.engines[key]?.engine else { return }
                let (volume, pan) = Self.mix(target.voice.left, target.voice.right)
                engine.configure(voice: target.index, volume: volume, pan: pan, rate: Float(target.voice.rate))
            }
        })
    }

    private func free(_ keys: [Key]) {
        guard !keys.isEmpty else { return }
        self.lock.lock()
        for key in keys { self.pools.removeValue(forKey: key) }
        self.lock.unlock()
        self.queue.async {
            for key in keys where !self.exists(key) { self.engines.removeValue(forKey: key)?.engine.shutdown() }
        }
    }

    // MARK: Pool queue

    /// The voices of a pool that is still the one the caller saw.
    private func engine(_ key: Key, _ token: UInt64) -> AyuPluginSoundPoolEngine? {
        if let current = self.engines[key] {
            if current.token == token { return current.engine }
            current.engine.shutdown()
            self.engines.removeValue(forKey: key)
        }
        self.lock.lock()
        let live = self.pools[key]?.token == token
        self.lock.unlock()
        guard live else { return nil }
        let engine = self.environment.makeEngine(self.queue)
        self.engines[key] = (token, engine)
        return engine
    }

    private func voice(_ key: Key, _ index: Int) -> Voice? {
        self.lock.lock(); defer { self.lock.unlock() }
        guard let voices = self.pools[key]?.voices, voices.indices.contains(index) else { return nil }
        return voices[index]
    }

    private func exists(_ key: Key) -> Bool {
        self.lock.lock(); defer { self.lock.unlock() }
        return self.pools[key] != nil
    }

    /// A sound played to its end: its voice is free for the next stream.
    private func finished(_ key: Key, _ index: Int, _ token: UInt64) {
        self.lock.lock()
        if let voices = self.pools[key]?.voices, voices.indices.contains(index), voices[index]?.token == token { self.pools[key]?.voices[index] = nil }
        self.lock.unlock()
    }

    /// Waits until everything queued for the voices so far has been done.
    func settle() { self.queue.sync {} }

    // MARK: Arguments

    private static func volume(_ value: AyuBridgeValue?) -> Double? {
        guard let value = value?.number, value.isFinite, (0...1).contains(value) else { return nil }
        return value
    }

    private static func rate(_ value: AyuBridgeValue?) -> Double? {
        guard let value = value?.number, value.isFinite, (0.5...2).contains(value) else { return nil }
        return value
    }

    /// Two channel volumes as a volume and a balance from -1 (left) to 1 (right).
    static func mix(_ left: Double, _ right: Double) -> (volume: Float, pan: Float) {
        let loud = max(left, right)
        return (Float(loud), loud > 0 ? Float((right - left) / loud) : 0)
    }

    private static func invalid(_ message: String) -> AyuBridgeFailure { AyuBridgeFailure("invalid_arguments", message) }
}

/// The application's audio session for a plugin's sound. While the app itself plays or records
/// nothing (an ambient session), the session becomes a mixing playback one, so the sound ignores the
/// silent switch as Android's media stream ignores the ringer mode.
enum AyuPluginAudioSession {
    static func prepareForPlayback() {
        let session = AVAudioSession.sharedInstance()
        if session.category == .ambient || session.category == .soloAmbient {
            try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try? session.setActive(true)
        }
    }
}

/// One `AVAudioEngine` per pool: a player and a rate unit per voice, mixed into the output. The
/// rate unit resamples, so a rate changes the pitch with the speed, as on Android.
final class AyuPluginSystemSoundPoolEngine: AyuPluginSoundPoolEngine, @unchecked Sendable {
    private final class Voice {
        let player = AVAudioPlayerNode()
        let speed = AVAudioUnitVarispeed()
        let format: AVAudioFormat
        var generation: UInt64 = 0
        var playing = false
        var finished: (@Sendable () -> Void)?

        init(format: AVAudioFormat) { self.format = format }

        /// Ends what the voice plays; the completion of its buffers is then ignored.
        func end() -> (@Sendable () -> Void)? {
            self.generation &+= 1
            self.playing = false
            self.player.stop()
            defer { self.finished = nil }
            return self.finished
        }
    }

    /// How long the output stays open after the last sound.
    static let idle: TimeInterval = 3

    private let queue: DispatchQueue
    private let engine = AVAudioEngine()
    private var voices: [Int: Voice] = [:]
    private var observer: NSObjectProtocol?
    private var idleCheck: UInt64 = 0
    private var closed = false

    init(queue: DispatchQueue) {
        self.queue = queue
        // The output changed (headphones, a call): the engine stopped and every sound is over.
        self.observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: self.engine, queue: nil) { [weak self] _ in
            queue.async { self?.voices.values.forEach { $0.end()?() } }
        }
    }

    deinit {
        if let observer = self.observer { NotificationCenter.default.removeObserver(observer) }
    }

    static func decode(_ url: URL) throws -> AyuPluginSoundPoolSound {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        guard (1...2).contains(channels), format.sampleRate > 0, file.length > 0 else { throw AyuBridgeFailure("invalid_arguments", "The file has no mono or stereo audio") }
        let frames = min(file.length, Int64(AyuPluginSoundPoolBridge.maximumSoundBytes / (2 * channels)))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { throw AyuBridgeFailure("resource_limit", "No memory for the sound") }
        try file.read(into: buffer, frameCount: AVAudioFrameCount(frames))
        guard buffer.frameLength > 0 else { throw AyuBridgeFailure("invalid_arguments", "The file has no audio") }
        return AyuPluginSoundPoolSound(buffer: buffer)
    }

    func play(voice index: Int, sound: AyuPluginSoundPoolSound, volume: Float, pan: Float, loop: Int, rate: Float, finished: @escaping @Sendable () -> Void) {
        // Without an output the engine raises instead of failing.
        guard !self.closed, let buffer = sound.buffer, self.engine.outputNode.outputFormat(forBus: 0).channelCount > 0 else { finished(); return }
        var voice = self.voices[index]
        _ = voice?.end()
        // A rate unit that is connected refuses another format, so such a sound gets new nodes.
        if let stale = voice, stale.format != buffer.format {
            self.engine.detach(stale.player)
            self.engine.detach(stale.speed)
            voice = nil
        }
        let current = voice ?? {
            let voice = Voice(format: buffer.format)
            self.engine.attach(voice.player)
            self.engine.attach(voice.speed)
            self.engine.connect(voice.player, to: voice.speed, format: buffer.format)
            self.engine.connect(voice.speed, to: self.engine.mainMixerNode, format: buffer.format)
            self.voices[index] = voice
            return voice
        }()
        let generation = current.generation
        current.player.volume = volume
        current.player.pan = pan
        current.speed.rate = rate
        if !self.engine.isRunning {
            AyuPluginAudioSession.prepareForPlayback()
            self.engine.prepare()
            do { try self.engine.start() } catch { finished(); return }
        }
        if loop < 0 {
            current.player.scheduleBuffer(buffer, at: nil, options: .loops)
        } else {
            for pass in 0...loop {
                let last = pass == loop
                current.player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self, weak current] _ in
                    guard last else { return }
                    self?.queue.async {
                        guard let self, let current, current.generation == generation else { return }
                        current.playing = false
                        current.finished = nil
                        finished()
                        self.closeWhenIdle()
                    }
                }
            }
        }
        current.playing = true
        current.finished = finished
        current.player.play()
    }

    func setPaused(_ paused: Bool, voice index: Int) {
        guard let voice = self.voices[index], voice.playing else { return }
        if paused { voice.player.pause() } else if self.engine.isRunning { voice.player.play() }
    }

    func configure(voice index: Int, volume: Float, pan: Float, rate: Float) {
        guard let voice = self.voices[index] else { return }
        voice.player.volume = volume
        voice.player.pan = pan
        voice.speed.rate = rate
    }

    func stop(voice index: Int) {
        guard let voice = self.voices[index] else { return }
        _ = voice.end()
        self.closeWhenIdle()
    }

    func shutdown() {
        self.closed = true
        self.voices.values.forEach { _ = $0.end() }
        self.engine.stop()
    }

    /// Closes the output a while after the last sound, so a silent pool does not keep it open.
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
