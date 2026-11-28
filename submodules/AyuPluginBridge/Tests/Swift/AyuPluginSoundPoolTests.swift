import AVFoundation
import Foundation
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// `media.pool.*` with stand-in voices: nothing sounds and no interpreter runs.
final class AyuPluginSoundPoolTests: XCTestCase {
    private final class Engine: AyuPluginSoundPoolEngine, @unchecked Sendable {
        let log: AyuTestBox<[String]>
        let finished = AyuTestBox<[Int: @Sendable () -> Void]>([:])
        init(log: AyuTestBox<[String]>) { self.log = log }
        func play(voice: Int, sound: AyuPluginSoundPoolSound, volume: Float, pan: Float, loop: Int, rate: Float, finished: @escaping @Sendable () -> Void) {
            self.finished.update { $0[voice] = finished }
            self.log.update { $0.append("play \(voice) bytes=\(sound.bytes) volume=\(volume) pan=\(pan) loop=\(loop) rate=\(rate)") }
        }
        func setPaused(_ paused: Bool, voice: Int) { self.log.update { $0.append((paused ? "pause " : "resume ") + String(voice)) } }
        func configure(voice: Int, volume: Float, pan: Float, rate: Float) { self.log.update { $0.append("configure \(voice) volume=\(volume) pan=\(pan) rate=\(rate)") } }
        func stop(voice: Int) { self.log.update { $0.append("stop \(voice)") } }
        func shutdown() { self.log.update { $0.append("shutdown") } }
    }

    private let log = AyuTestBox<[String]>([])
    private let engines = AyuTestBox<[Engine]>([])
    private let bytes = AyuTestBox(1_000)

    private func bridge() -> AyuPluginSoundPoolBridge {
        let log = self.log, engines = self.engines, bytes = self.bytes
        return AyuPluginSoundPoolBridge(environment: .init(decode: { url in
            guard url.pathExtension == "wav" else { throw AyuBridgeFailure("invalid_arguments", "Not audio") }
            return AyuPluginSoundPoolSound(bytes: bytes.value)
        }, makeEngine: { _ in
            let engine = Engine(log: log)
            engines.update { $0.append(engine) }
            return engine
        }))
    }

    private func file(_ name: String = "note.wav", _ data: Data = Data([0])) throws -> String {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AyuPluginSoundPoolTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url.path
    }

    /// One call as the host worker makes it, committed, then whatever it queued for the voices.
    @discardableResult
    private func call(_ bridge: AyuPluginSoundPoolBridge, _ operation: String, _ arguments: [String: AyuBridgeValue] = [:], pool: Int64 = 1,
                      owner: String = "alpha") throws -> AyuBridgeValue {
        var arguments = arguments
        arguments["pool"] = .integer(pool)
        let sendable = arguments, outcome = AyuTestBox<Result<AyuBridgeValue, Error>?>(nil), done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let prepared = try bridge.prepareCall(pluginID: owner, operation: "media.pool." + operation, arguments: sendable)
                guard case let .value(value) = prepared.result else { throw AyuBridgeFailure("invalid_state", "Expected a value") }
                prepared.commit(value)
                outcome.value = .success(value)
            } catch { outcome.value = .failure(error) }
            done.signal()
        }
        done.wait()
        bridge.settle()
        return try outcome.value!.get()
    }

    private func load(_ bridge: AyuPluginSoundPoolBridge, _ sound: Int64, streams: Int64 = 2, path: String? = nil, pool: Int64 = 1, owner: String = "alpha") throws {
        let path = try path ?? self.file()
        XCTAssertEqual(try self.call(bridge, "load", ["sound": .integer(sound), "path": .string(path), "streams": .integer(streams)], pool: pool, owner: owner), .null)
    }

    private func play(_ bridge: AyuPluginSoundPoolBridge, _ sound: Int64, stream: Int64, priority: Int64 = 1, left: Double = 1, right: Double = 1,
                      loop: Int64 = 0, rate: Double = 1) throws -> Bool {
        try self.call(bridge, "play", ["sound": .integer(sound), "stream": .integer(stream), "left": .number(left), "right": .number(right),
                                       "priority": .integer(priority), "loop": .integer(loop), "rate": .number(rate)]).bool ?? false
    }

    private func code(_ body: @autoclosure () throws -> Any) -> String? {
        do { _ = try body(); return nil } catch { return (error as? AyuBridgeFailure)?.code.lowercased() }
    }

    private func taken() -> [String] {
        let lines = self.log.value
        self.log.value = []
        return lines
    }

    func testASoundPlaysOnAFreeVoiceAndFreesItAtItsEnd() throws {
        let bridge = self.bridge()
        // Nothing is open before the first sound is loaded: playing answers false, the rest does nothing.
        XCTAssertFalse(try self.play(bridge, 1, stream: 1))
        try self.call(bridge, "stream", ["stream": .null, "action": .string("pause")])
        try self.load(bridge, 1)
        try self.load(bridge, 2)
        XCTAssertFalse(try self.play(bridge, 3, stream: 1))
        XCTAssertEqual(self.engines.value.count, 0)

        XCTAssertTrue(try self.play(bridge, 1, stream: 1, left: 0.25, right: 0.5, loop: -1, rate: 2))
        XCTAssertTrue(try self.play(bridge, 2, stream: 2, left: 1, right: 0))
        XCTAssertEqual(self.taken(), ["play 0 bytes=1000 volume=0.5 pan=0.5 loop=-1 rate=2.0", "play 1 bytes=1000 volume=1.0 pan=-1.0 loop=0 rate=1.0"])
        XCTAssertEqual(self.engines.value.count, 1)

        // The second sound ends: its voice plays the next one, nothing is stolen.
        self.engines.value[0].finished.value[1]?()
        XCTAssertTrue(try self.play(bridge, 2, stream: 3, priority: 0, left: 0, right: 0))
        XCTAssertEqual(self.taken(), ["play 1 bytes=1000 volume=0.0 pan=0.0 loop=0 rate=1.0"])

        // An unloaded sound is not played again, but what plays goes on.
        XCTAssertEqual(try self.call(bridge, "unload", ["sound": .integer(2)]), .bool(true))
        XCTAssertEqual(try self.call(bridge, "unload", ["sound": .integer(2)]), .bool(false))
        XCTAssertFalse(try self.play(bridge, 2, stream: 4))
        XCTAssertEqual(self.taken(), [])
    }

    func testAFullPoolGivesUpItsOldestStreamOfTheLowestPriority() throws {
        let bridge = self.bridge()
        try self.load(bridge, 1)
        XCTAssertTrue(try self.play(bridge, 1, stream: 1, priority: 1))
        XCTAssertTrue(try self.play(bridge, 1, stream: 2, priority: 2))
        let first = self.engines.value[0].finished.value[0]
        // Less important than everything that plays: not played.
        XCTAssertFalse(try self.play(bridge, 1, stream: 3, priority: 0))
        XCTAssertTrue(try self.play(bridge, 1, stream: 3, priority: 1))
        XCTAssertTrue(try self.play(bridge, 1, stream: 4, priority: 2))
        // Stream 4 took the voice of 3, the only one of priority 1; then 2 and 4 are equals and 2 is the older.
        XCTAssertTrue(try self.play(bridge, 1, stream: 5, priority: 2))
        XCTAssertEqual(self.taken().map { String($0.prefix(6)) }, ["play 0", "play 1", "play 0", "play 0", "play 1"])

        // The end of a stream that was replaced does not free the voice of its successor.
        first?()
        XCTAssertFalse(try self.play(bridge, 1, stream: 6, priority: 1))
        // A priority can be changed while the stream plays.
        try self.call(bridge, "configure", ["stream": .integer(4), "left": .null, "right": .null, "rate": .null, "priority": .integer(0)])
        XCTAssertTrue(try self.play(bridge, 1, stream: 6, priority: 1))
        XCTAssertEqual(self.taken(), ["play 0 bytes=1000 volume=1.0 pan=0.0 loop=0 rate=1.0"])
    }

    func testStreamsArePausedResumedStoppedAndConfigured() throws {
        let bridge = self.bridge()
        try self.load(bridge, 1, streams: 3)
        for stream in 1...3 { XCTAssertTrue(try self.play(bridge, 1, stream: Int64(stream))) }
        _ = self.taken()
        func stream(_ action: String, _ stream: Int64?) throws {
            try self.call(bridge, "stream", ["stream": stream.map { .integer($0) } ?? .null, "action": .string(action)])
        }
        try stream("pause", 1)
        try stream("pause", 1)
        try stream("pause", nil)
        XCTAssertEqual(self.taken(), ["pause 0", "pause 1", "pause 2"])
        // Resuming all plays on only what pausing all paused.
        try stream("resume", nil)
        XCTAssertEqual(self.taken(), ["resume 1", "resume 2"])
        try stream("resume", 1)
        try stream("resume", 9)
        XCTAssertEqual(self.taken(), ["resume 0"])

        try self.call(bridge, "configure", ["stream": .integer(2), "left": .number(0.5), "right": .number(1), "rate": .null, "priority": .null])
        try self.call(bridge, "configure", ["stream": .integer(2), "left": .null, "right": .null, "rate": .number(0.5), "priority": .null])
        try self.call(bridge, "configure", ["stream": .integer(9), "left": .null, "right": .null, "rate": .number(0.5), "priority": .null])
        XCTAssertEqual(self.taken(), ["configure 1 volume=1.0 pan=0.5 rate=1.0", "configure 1 volume=1.0 pan=0.5 rate=0.5"])

        try stream("stop", 2)
        try stream("stop", 2)
        XCTAssertEqual(self.taken(), ["stop 1"])
        XCTAssertTrue(try self.play(bridge, 1, stream: 4, priority: 0))
        XCTAssertEqual(self.taken().map { String($0.prefix(6)) }, ["play 1"])
    }

    func testArgumentsAndLimitsAreChecked() throws {
        let bridge = self.bridge()
        let path = try self.file()
        func load(_ arguments: [String: AyuBridgeValue], pool: Int64 = 1) -> String? { self.code(try self.call(bridge, "load", arguments, pool: pool)) }
        XCTAssertEqual(load(["sound": .integer(1), "path": .string(path)]), "invalid_arguments")
        XCTAssertEqual(load(["sound": .integer(1), "path": .string(path), "streams": .integer(33)]), "invalid_arguments")
        XCTAssertEqual(load(["sound": .integer(0), "path": .string(path), "streams": .integer(1)]), "invalid_arguments")
        XCTAssertEqual(load(["sound": .integer(1), "path": .string("relative.wav"), "streams": .integer(1)]), "invalid_arguments")
        XCTAssertEqual(load(["sound": .integer(1), "path": .string(path + ".missing"), "streams": .integer(1)]), "invalid_arguments")
        XCTAssertEqual(load(["sound": .integer(1), "path": .string(try self.file("text.txt")), "streams": .integer(1)]), "invalid_arguments")
        XCTAssertEqual(self.code(try self.call(bridge, "load", ["sound": .integer(1), "path": .string(path), "streams": .integer(1)], pool: 0)), "invalid_arguments")
        // A refused load opens no pool.
        XCTAssertFalse(try self.play(bridge, 1, stream: 1))

        try self.load(bridge, 1, streams: 1, path: path)
        XCTAssertEqual(load(["sound": .integer(1), "path": .string(path), "streams": .integer(1)]), "invalid_arguments")
        XCTAssertEqual(load(["sound": .integer(2), "path": .string(path), "streams": .integer(2)]), "invalid_arguments")
        for (name, value) in [("left", AyuBridgeValue.number(1.5)), ("rate", .number(0.25)), ("rate", .number(.infinity)), ("loop", .integer(256)), ("loop", .integer(-2)),
                              ("stream", .integer(0)), ("priority", .string("1"))] {
            var arguments: [String: AyuBridgeValue] = ["sound": .integer(1), "stream": .integer(1), "left": .number(1), "right": .number(1), "priority": .integer(1),
                                                       "loop": .integer(0), "rate": .number(1)]
            arguments[name] = value
            XCTAssertEqual(self.code(try self.call(bridge, "play", arguments)), "invalid_arguments", name)
        }
        XCTAssertEqual(self.code(try self.call(bridge, "stream", ["stream": .null, "action": .string("stop")])), "invalid_arguments")
        XCTAssertEqual(self.code(try self.call(bridge, "stream", ["stream": .integer(1), "action": .string("rewind")])), "invalid_arguments")
        XCTAssertEqual(self.code(try self.call(bridge, "configure", ["stream": .integer(1), "left": .number(1), "right": .null, "rate": .null, "priority": .null])), "invalid_arguments")
        XCTAssertEqual(self.code(try self.call(bridge, "rewind")), "unsupported_api")
        XCTAssertEqual(self.taken(), [])

        // Four pools per plugin; another plugin has its own.
        for pool in 2...4 { try self.load(bridge, 1, path: path, pool: Int64(pool)) }
        XCTAssertEqual(load(["sound": .integer(1), "path": .string(path), "streams": .integer(2)], pool: 5), "resource_limit")
        try self.load(bridge, 1, path: path, pool: 5, owner: "beta")
        // The decoded samples of a plugin are bounded.
        self.bytes.value = AyuPluginSoundPoolBridge.maximumBytes - 4_000
        try self.load(bridge, 2, path: path, pool: 2)
        self.bytes.value = 1
        XCTAssertEqual(load(["sound": .integer(3), "path": .string(path), "streams": .integer(2)], pool: 2), "resource_limit")
        XCTAssertEqual(try self.call(bridge, "unload", ["sound": .integer(1)], pool: 3), .bool(true))
        try self.load(bridge, 3, path: path, pool: 2)
    }

    func testReleasingAPoolOrUnloadingThePluginSilencesIt() throws {
        let bridge = self.bridge()
        try self.load(bridge, 1)
        try self.load(bridge, 1, pool: 2)
        try self.load(bridge, 1, owner: "beta")
        XCTAssertTrue(try self.play(bridge, 1, stream: 1))
        _ = self.taken()
        XCTAssertEqual(try self.call(bridge, "release"), .null)
        XCTAssertEqual(try self.call(bridge, "release"), .null)
        XCTAssertEqual(self.taken(), ["shutdown"])
        XCTAssertFalse(try self.play(bridge, 1, stream: 2))

        // A pool opened again under the same id starts with new voices.
        try self.load(bridge, 1)
        XCTAssertTrue(try self.play(bridge, 1, stream: 1))
        XCTAssertEqual(self.engines.value.count, 2)
        XCTAssertEqual(try self.call(bridge, "play", ["sound": .integer(1), "stream": .integer(1), "left": .number(1), "right": .number(1), "priority": .integer(1),
                                                    "loop": .integer(0), "rate": .number(1)], owner: "beta"), .bool(true))
        _ = self.taken()
        bridge.detach(pluginID: "alpha")
        bridge.settle()
        XCTAssertEqual(self.taken(), ["shutdown"])
        XCTAssertFalse(try self.play(bridge, 1, stream: 2))
        XCTAssertEqual(try self.call(bridge, "play", ["sound": .integer(1), "stream": .integer(2), "left": .number(1), "right": .number(1), "priority": .integer(1),
                                                    "loop": .integer(0), "rate": .number(1)], owner: "beta"), .bool(true))
    }

    /// Whether sound can be played here. The engine must outlive the question: its nodes do not keep it.
    static func hasOutput() -> Bool {
        let engine = AVAudioEngine()
        return withExtendedLifetime(engine) { engine.outputNode.outputFormat(forBus: 0).channelCount > 0 }
    }

    private func wave(frames: Int, rate: UInt32 = 8_000, channels: UInt16 = 1) -> Data {
        var wave = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { wave.append(contentsOf: $0) } }
        let size = frames * 2 * Int(channels)
        append(UInt32(36 + size)); wave.append(Data("WAVEfmt ".utf8))
        append(UInt32(16)); append(UInt16(1)); append(channels); append(rate); append(rate * 2 * UInt32(channels)); append(2 * channels); append(UInt16(16))
        wave.append(Data("data".utf8)); append(UInt32(size)); wave.append(Data(count: size))
        return wave
    }

    /// The system's own decoder and engine on real files of silence.
    func testTheSystemEngineDecodesAndPlaysAFile() throws {
        let environment = AyuPluginSoundPoolBridge.Environment.system
        let short = try environment.decode(URL(fileURLWithPath: try self.file("short.wav", self.wave(frames: 2_400))))
        XCTAssertEqual(short.bytes, 2_400 * 4)
        // Android keeps 1 MiB of 16-bit samples: 262,144 stereo frames.
        let long = try environment.decode(URL(fileURLWithPath: try self.file("long.wav", self.wave(frames: 300_000, channels: 2))))
        XCTAssertEqual(long.bytes, 262_144 * 2 * 4)
        XCTAssertThrowsError(try environment.decode(URL(fileURLWithPath: try self.file("text.wav", Data("this is not audio".utf8)))))

        let queue = DispatchQueue(label: "AyuPluginSoundPoolTests")
        let ended = AyuTestBox<[String]>([])
        var engine: AyuPluginSoundPoolEngine?
        queue.sync {
            engine = environment.makeEngine(queue)
            engine?.play(voice: 0, sound: short, volume: 0, pan: 0, loop: 1, rate: 2) { ended.update { $0.append("first") } }
            // Replaced before it ends: only the sound that replaced it reports its end.
            engine?.play(voice: 1, sound: long, volume: 0, pan: 0, loop: -1, rate: 1) { ended.update { $0.append("replaced") } }
            engine?.play(voice: 1, sound: short, volume: 0, pan: -1, loop: 0, rate: 0.5) { ended.update { $0.append("second") } }
            engine?.configure(voice: 1, volume: 0, pan: 1, rate: 2)
            engine?.setPaused(true, voice: 1)
            engine?.setPaused(false, voice: 1)
        }
        let deadline = Date().addingTimeInterval(5)
        while ended.value.count < 2, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        queue.sync {
            engine?.stop(voice: 0)
            engine?.shutdown()
            // Nothing plays after the shutdown; the caller hears of it at once.
            engine?.play(voice: 0, sound: short, volume: 0, pan: 0, loop: 0, rate: 1) { ended.update { $0.append("closed") } }
        }
        queue.sync {}
        XCTAssertEqual(ended.value.last, "closed")
        try XCTSkipIf(!Self.hasOutput() || ended.value.count < 3, "This machine has no audio output to play to")
        XCTAssertEqual(ended.value.sorted(), ["closed", "first", "second"])
    }

    func testTheApplicationProviderDeclaresAndRoutesThePoolOperations() throws {
        let pools = self.bridge()
        let provider = AyuPluginMenuHostProvider(application: AyuPluginApplicationBridge(), menus: AyuPluginMenuBridge(), telegram: AyuPluginTelegramBridge(),
                                                 speech: AyuPluginSpeechBridge(), players: AyuPluginMediaPlayerBridge(), pools: pools)
        XCTAssertTrue(Set(AyuPluginSoundPoolBridge.operations).isSubset(of: Set(provider.capabilities)))
        let context = AyuBridgeAdapterContext(pluginID: "alpha", resolveCallback: { _ in throw AyuBridgeFailure("invalid_arguments", "No callbacks") },
                                              resolve: { _ in throw AyuBridgeFailure("invalid_handle", "No objects") })
        let path = try self.file()
        let outcome = AyuTestBox<[AyuBridgeValue]>([]), done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            for (operation, arguments) in [("media.pool.load", ["pool": AyuBridgeValue.integer(1), "sound": .integer(1), "path": .string(path), "streams": .integer(1)]),
                                           ("media.pool.play", ["pool": .integer(1), "sound": .integer(1), "stream": .integer(1), "left": .integer(1), "right": .integer(1),
                                                                "priority": .integer(1), "loop": .integer(0), "rate": .integer(1)])] {
                if let prepared = try? provider.prepareCall(pluginID: "alpha", operation: operation, arguments: arguments, context: context), case let .value(value) = prepared.result {
                    prepared.commit(value)
                    outcome.update { $0.append(value) }
                }
            }
            done.signal()
        }
        done.wait()
        pools.settle()
        XCTAssertEqual(outcome.value, [.null, .bool(true)])
        XCTAssertEqual(self.taken().count, 1)
        // Unloading the plugin reaches the pools.
        provider.detach(pluginID: "alpha")
        pools.settle()
        XCTAssertEqual(self.taken(), ["shutdown"])
    }
}
