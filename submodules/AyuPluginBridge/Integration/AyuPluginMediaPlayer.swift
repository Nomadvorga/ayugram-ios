import AVFoundation
import Foundation

/// What a loaded sound reports, on main.
public enum AyuPluginMediaPlayerEvent: Sendable, Equatable {
    /// The sound can play; its duration in milliseconds, -1 for a live stream.
    case ready(durationMilliseconds: Int64)
    /// The position the player is at, and whether it is advancing.
    case time(milliseconds: Int64, playing: Bool)
    /// A sound that is not looping reached its end.
    case ended
    /// Android's `what` and `extra`.
    case failed(what: Int64, extra: Int64)
}

/// One loaded sound. Tests supply a fake.
@MainActor public protocol AyuPluginMediaPlayerEngine: AnyObject {
    func load(_ url: URL, looping: Bool, volume: Float, events: @escaping @MainActor @Sendable (AyuPluginMediaPlayerEvent) -> Void)
    func play()
    func pause()
    func seek(milliseconds: Int64)
    func configure(looping: Bool, volume: Float)
    /// Stops for good; no event follows.
    func stop()
}

/// `media.player.*` (`Python/protocol.md`, "Media player"): the sounds of `android.media.MediaPlayer`.
/// Calls arrive on the host worker and only validate and record; the players are driven on main
/// after the call returned, so main never waits for Python and the worker never waits for main.
public final class AyuPluginMediaPlayerBridge: @unchecked Sendable {
    public static let shared = AyuPluginMediaPlayerBridge()
    public static let operations = ["media.player.prepare", "media.player.start", "media.player.pause", "media.player.seek", "media.player.configure", "media.player.position", "media.player.release"]

    public struct Environment: Sendable {
        /// Worker: the duration in milliseconds of a local file the system can play.
        public let probe: @Sendable (URL) throws -> Int64
        /// Main: a new player.
        public let makeEngine: @MainActor @Sendable () -> AyuPluginMediaPlayerEngine
        /// A clock that never goes back, in seconds.
        public let now: @Sendable () -> TimeInterval

        public init(probe: @escaping @Sendable (URL) throws -> Int64, makeEngine: @escaping @MainActor @Sendable () -> AyuPluginMediaPlayerEngine,
                    now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
            self.probe = probe; self.makeEngine = makeEngine; self.now = now
        }

        public static let system = Environment(probe: { url in
            let file = try AVAudioFile(forReading: url)
            let rate = file.fileFormat.sampleRate
            guard rate > 0 else { throw AyuBridgeFailure("invalid_arguments", "The file has no audio") }
            return Int64((Double(file.length) / rate * 1000).rounded())
        }, makeEngine: { AyuPluginSystemMediaPlayerEngine() })
    }

    static let maximumPlayers = 8
    static let maximumSourceBytes = 8192
    private static let identifiers: ClosedRange<Int64> = 1...Int64(Int32.max)

    private struct Key: Hashable {
        let owner: String
        let player: Int64
    }

    private struct Record {
        /// Distinguishes this load from one that replaced it under the same id.
        var token: UInt64 = 0
        let serial: Int64
        let events: AyuBridgeNativeCallback
        /// An asynchronous load reports `prepared`.
        let announces: Bool
        var duration: Int64
        var ready: Bool
        /// What the plugin asked for; `advancing` is what the player does (it may be stalled).
        var playing = false
        var advancing = true
        var ended = false
        var position: Int64 = 0
        var stamp: TimeInterval = 0
    }

    private let environment: Environment
    private let lock = NSLock()
    private var records: [Key: Record] = [:]
    private var nextToken: UInt64 = 0
    @MainActor private var engines: [Key: (token: UInt64, engine: AyuPluginMediaPlayerEngine)] = [:]

    public init(environment: Environment = .system) { self.environment = environment }

    public var capabilities: [String] { Self.operations }

    // MARK: Worker

    func prepareCall(pluginID owner: String, operation: String, arguments: [String: AyuBridgeValue], context: AyuBridgeAdapterContext) throws -> AyuBridgeProviderResult {
        guard !Thread.isMainThread else { throw AyuBridgeFailure("wrong_thread", "Bridge dispatch cannot run on main") }
        guard let player = arguments["player"]?.integer, Self.identifiers.contains(player) else { throw Self.invalid("Invalid player") }
        let key = Key(owner: owner, player: player)
        let expected: Set<String>
        switch operation {
        case "media.player.prepare": expected = ["player", "source", "wait", "serial", "events", "looping", "left", "right"]
        case "media.player.seek": expected = ["player", "position"]
        case "media.player.configure": expected = ["player", "looping", "left", "right"]
        case "media.player.start", "media.player.pause", "media.player.position", "media.player.release": expected = ["player"]
        default: throw AyuBridgeFailure.unsupported(operation)
        }
        guard Set(arguments.keys) == expected else { throw Self.invalid("Invalid " + operation + " arguments") }

        switch operation {
        case "media.player.prepare":
            guard let source = arguments["source"]?.string, let wait = arguments["wait"]?.bool,
                  let serial = arguments["serial"]?.integer, Self.identifiers.contains(serial), let reference = arguments["events"] else {
                throw Self.invalid("Invalid media.player.prepare arguments")
            }
            let (looping, volume) = try Self.settings(arguments)
            let url = try Self.url(source)
            guard !wait || url.isFileURL else { throw Self.invalid("Only a file is loaded before the call returns") }
            self.lock.lock()
            let loaded = self.records.keys.filter { $0.owner == owner && $0 != key }.count
            self.lock.unlock()
            guard loaded < Self.maximumPlayers else { throw AyuBridgeFailure("resource_limit", "Too many players are loaded") }
            var duration: Int64 = -1
            if wait {
                do { duration = try self.environment.probe(url) } catch { throw Self.invalid("The file is not audio the system can play") }
                guard duration >= 0 else { throw Self.invalid("The file is not audio the system can play") }
            }
            let events = try context.callback(reference)
            let record = Record(serial: serial, events: events, announces: !wait, duration: duration, ready: wait)
            return AyuBridgeProviderResult(.value(.object(["duration": wait ? .integer(duration) : .null])), commit: { _ in
                self.load(key, url: url, record: record, looping: looping, volume: volume)
            })
        case "media.player.release":
            return AyuBridgeProviderResult(.value(.null), commit: { _ in self.free(key) })
        case "media.player.position":
            self.lock.lock(); defer { self.lock.unlock() }
            guard let record = self.records[key] else { throw Self.unloaded }
            return AyuBridgeProviderResult(.value(.integer(self.position(record))))
        case "media.player.start", "media.player.pause":
            let playing = operation == "media.player.start"
            return try self.update(key) { record in
                let restart = playing && record.ended
                record.position = restart ? 0 : self.position(record)
                record.stamp = self.environment.now()
                record.playing = playing
                if playing { record.ended = false; record.advancing = true }
                return { engine in
                    if restart { engine.seek(milliseconds: 0) }
                    if playing { engine.play() } else { engine.pause() }
                }
            }
        case "media.player.seek":
            guard let position = arguments["position"]?.integer, position >= 0, position <= Int64(Int32.max) else { throw Self.invalid("Invalid position") }
            return try self.update(key) { record in
                let target = record.duration >= 0 ? min(position, record.duration) : position
                record.position = target
                record.stamp = self.environment.now()
                record.ended = false
                return { $0.seek(milliseconds: target) }
            }
        default:
            let (looping, volume) = try Self.settings(arguments)
            return try self.update(key) { _ in { $0.configure(looping: looping, volume: volume) } }
        }
    }

    /// Unload: the plugin's players stop and are freed.
    func detach(pluginID owner: String) {
        self.lock.lock()
        let keys = self.records.keys.filter { $0.owner == owner }
        for key in keys { self.records.removeValue(forKey: key) }
        self.lock.unlock()
        DispatchQueue.main.async { for key in keys { self.engines.removeValue(forKey: key)?.engine.stop() } }
    }

    /// Changes the record of a loaded player on the worker and drives its engine on main after the call.
    private func update(_ key: Key, _ change: (inout Record) -> (@MainActor @Sendable (AyuPluginMediaPlayerEngine) -> Void)) throws -> AyuBridgeProviderResult {
        self.lock.lock()
        guard var record = self.records[key] else { self.lock.unlock(); throw Self.unloaded }
        let previous = record
        let drive = change(&record)
        self.records[key] = record
        self.lock.unlock()
        let token = record.token
        return AyuBridgeProviderResult(.value(.null), rollback: {
            self.lock.lock()
            if self.records[key]?.token == token { self.records[key] = previous }
            self.lock.unlock()
        }, commit: { _ in
            DispatchQueue.main.async {
                guard let current = self.engines[key], current.token == token else { return }
                drive(current.engine)
            }
        })
    }

    /// The position a record stands for now: where the player last was, advanced while it plays.
    private func position(_ record: Record) -> Int64 {
        guard record.ready, record.playing, record.advancing else { return record.position }
        let advanced = record.position + Int64(max(0, self.environment.now() - record.stamp) * 1000)
        return record.duration >= 0 ? min(advanced, record.duration) : min(advanced, Int64(Int32.max))
    }

    private func load(_ key: Key, url: URL, record: Record, looping: Bool, volume: Float) {
        self.lock.lock()
        self.nextToken &+= 1
        let token = self.nextToken
        let replaced = self.records[key]
        var record = record
        record.token = token
        self.records[key] = record
        self.lock.unlock()
        if let replaced, replaced.events.id != record.events.id { replaced.events.release() }
        DispatchQueue.main.async {
            self.engines.removeValue(forKey: key)?.engine.stop()
            // Released, replaced or unloaded before main got here.
            guard self.isCurrent(key, token) else { return }
            let engine = self.environment.makeEngine()
            self.engines[key] = (token, engine)
            engine.load(url, looping: looping, volume: volume) { event in self.handle(event, key: key, token: token) }
        }
    }

    private func free(_ key: Key) {
        self.lock.lock()
        let removed = self.records.removeValue(forKey: key)
        self.lock.unlock()
        removed?.events.release()
        DispatchQueue.main.async {
            guard !self.isLoaded(key) else { return }
            self.engines.removeValue(forKey: key)?.engine.stop()
        }
    }

    private func isCurrent(_ key: Key, _ token: UInt64) -> Bool {
        self.lock.lock(); defer { self.lock.unlock() }
        return self.records[key]?.token == token
    }

    private func isLoaded(_ key: Key) -> Bool {
        self.lock.lock(); defer { self.lock.unlock() }
        return self.records[key] != nil
    }

    @MainActor private func handle(_ event: AyuPluginMediaPlayerEvent, key: Key, token: UInt64) {
        self.lock.lock()
        guard var record = self.records[key], record.token == token else { self.lock.unlock(); return }
        var message: [AyuBridgeValue]?
        var failed = false
        switch event {
        case let .ready(duration):
            let first = !record.ready
            record.ready = true
            record.stamp = self.environment.now()
            if first {
                record.duration = max(-1, min(duration, Int64(Int32.max)))
                if record.announces { message = [.string("prepared"), .integer(record.serial), .integer(record.duration)] }
            }
        case let .time(milliseconds, playing):
            record.position = max(0, min(milliseconds, Int64(Int32.max)))
            record.stamp = self.environment.now()
            record.advancing = playing
        case .ended:
            guard record.playing else { self.lock.unlock(); return }
            record.playing = false
            record.ended = true
            if record.duration >= 0 { record.position = record.duration }
            message = [.string("completed"), .integer(record.serial)]
        case let .failed(what, extra):
            failed = true
            message = [.string("error"), .integer(record.serial), .integer(what), .integer(extra)]
        }
        if failed { self.records.removeValue(forKey: key) } else { self.records[key] = record }
        self.lock.unlock()
        if failed { self.engines.removeValue(forKey: key)?.engine.stop() }
        if let message { record.events.send(message) }
    }

    // MARK: Arguments

    private static func settings(_ arguments: [String: AyuBridgeValue]) throws -> (looping: Bool, volume: Float) {
        guard let looping = arguments["looping"]?.bool, let left = arguments["left"]?.number, let right = arguments["right"]?.number,
              left.isFinite, right.isFinite, (0...1).contains(left), (0...1).contains(right) else { throw Self.invalid("Invalid player settings") }
        return (looping, Float(max(left, right)))
    }

    /// An existing regular file or an http(s) URL.
    static func url(_ source: String) throws -> URL {
        guard !source.isEmpty, source.utf8.count <= Self.maximumSourceBytes, !source.utf8.contains(0) else { throw Self.invalid("Invalid source") }
        if source.hasPrefix("/") {
            var status = stat()
            guard stat(source, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { throw Self.invalid("The source is not a file") }
            return URL(fileURLWithPath: source)
        }
        guard let url = URL(string: source), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { throw Self.invalid("The source is neither a file nor an http(s) URL") }
        return url
    }

    private static var unloaded: AyuBridgeFailure { AyuBridgeFailure("invalid_state", "The player is not loaded") }
    private static func invalid(_ message: String) -> AyuBridgeFailure { AyuBridgeFailure("invalid_arguments", message) }
}

/// `AVPlayer`, on the application's audio session (`AyuPluginAudioSession`).
@MainActor final class AyuPluginSystemMediaPlayerEngine: NSObject, AyuPluginMediaPlayerEngine {
    private var player: AVPlayer?
    private var item: AVPlayerItem?
    private var events: (@MainActor @Sendable (AyuPluginMediaPlayerEvent) -> Void)?
    private var observations: [NSKeyValueObservation] = []
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    private var looping = false
    private var wantsPlayback = false

    func load(_ url: URL, looping: Bool, volume: Float, events: @escaping @MainActor @Sendable (AyuPluginMediaPlayerEvent) -> Void) {
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.volume = volume
        player.automaticallyWaitsToMinimizeStalling = true
        self.player = player; self.item = item; self.events = events; self.looping = looping
        self.observations.append(item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status, duration = item.duration, error = item.error as NSError?
            DispatchQueue.main.async { self?.statusChanged(status, duration: duration, error: error) }
        })
        self.observations.append(player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.reportTime() }
        })
        self.timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 2), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportTime() }
        }
        self.endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reachedEnd() }
        }
        self.failureObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
            MainActor.assumeIsolated { self?.fail(error) }
        }
    }

    func play() {
        self.wantsPlayback = true
        AyuPluginAudioSession.prepareForPlayback()
        self.player?.play()
    }

    func pause() {
        self.wantsPlayback = false
        self.player?.pause()
        self.reportTime()
    }

    func seek(milliseconds: Int64) {
        self.player?.seek(to: CMTime(value: milliseconds, timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async { self?.reportTime() }
        }
    }

    func configure(looping: Bool, volume: Float) {
        self.looping = looping
        self.player?.volume = volume
    }

    func stop() {
        self.events = nil
        self.observations.forEach { $0.invalidate() }
        self.observations = []
        if let timeObserver = self.timeObserver { self.player?.removeTimeObserver(timeObserver) }
        self.timeObserver = nil
        for observer in [self.endObserver, self.failureObserver] { if let observer { NotificationCenter.default.removeObserver(observer) } }
        self.endObserver = nil; self.failureObserver = nil
        self.player?.pause()
        self.player?.replaceCurrentItem(with: nil)
        self.player = nil; self.item = nil
    }

    private func statusChanged(_ status: AVPlayerItem.Status, duration: CMTime, error: NSError?) {
        switch status {
        case .readyToPlay:
            let seconds = duration.seconds
            self.events?(.ready(durationMilliseconds: duration.isIndefinite || !seconds.isFinite ? -1 : Int64((seconds * 1000).rounded())))
        case .failed:
            self.fail(error)
        default:
            break
        }
    }

    private func reportTime() {
        guard let player = self.player, let seconds = Optional(player.currentTime().seconds), seconds.isFinite else { return }
        self.events?(.time(milliseconds: Int64((max(0, seconds) * 1000).rounded()), playing: player.timeControlStatus == .playing))
    }

    private func reachedEnd() {
        if self.looping {
            self.player?.seek(to: .zero) { [weak self] _ in
                DispatchQueue.main.async { if self?.wantsPlayback == true { self?.player?.play() } }
            }
        } else {
            self.wantsPlayback = false
            self.events?(.ended)
        }
    }

    private func fail(_ error: NSError?) {
        // MEDIA_ERROR_UNKNOWN with the extra Android gives for the same cause.
        var extra: Int64 = 0
        if let error {
            if error.domain == NSURLErrorDomain { extra = error.code == NSURLErrorTimedOut ? -110 : -1004 }
            else if error.domain == AVFoundationErrorDomain, [AVError.Code.fileFormatNotRecognized.rawValue, AVError.Code.decoderNotFound.rawValue,
                                                             AVError.Code.failedToParse.rawValue].contains(error.code) { extra = -1010 }
            else if error.domain == NSPOSIXErrorDomain || error.domain == NSCocoaErrorDomain { extra = -1004 }
        }
        let events = self.events
        events?(.failed(what: 1, extra: extra))
    }
}
