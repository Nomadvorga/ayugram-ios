import Foundation
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// `media.player.*` with a stand-in player: nothing sounds and no interpreter runs.
@MainActor
final class AyuPluginMediaPlayerTests: XCTestCase {
    private final class Engine: AyuPluginMediaPlayerEngine {
        var url: URL?
        var log: [String] = []
        var report: (@MainActor @Sendable (AyuPluginMediaPlayerEvent) -> Void)?
        func load(_ url: URL, looping: Bool, volume: Float, events: @escaping @MainActor @Sendable (AyuPluginMediaPlayerEvent) -> Void) {
            self.url = url; self.report = events; self.log.append("load looping=\(looping) volume=\(volume)")
        }
        func play() { self.log.append("play") }
        func pause() { self.log.append("pause") }
        func seek(milliseconds: Int64) { self.log.append("seek \(milliseconds)") }
        func configure(looping: Bool, volume: Float) { self.log.append("configure looping=\(looping) volume=\(volume)") }
        func stop() { self.log.append("stop"); self.report = nil }
    }

    private var engines: [Engine] = []
    private let clock = AyuTestBox<TimeInterval>(100)
    private let sent = AyuTestBox<[[AyuBridgeValue]]>([])
    private let released = AyuTestBox(0)
    private let stream = "https://radio.example/stream.mp3"

    private func bridge(probe: @escaping @Sendable (URL) throws -> Int64 = { _ in 61_000 }) -> AyuPluginMediaPlayerBridge {
        let clock = self.clock
        return AyuPluginMediaPlayerBridge(environment: .init(probe: probe, makeEngine: { [weak self] in
            let engine = Engine()
            self?.engines.append(engine)
            return engine
        }, now: { clock.value }))
    }

    private func context(_ owner: String = "alpha") -> AyuBridgeAdapterContext {
        let sent = self.sent, released = self.released
        return AyuBridgeAdapterContext(pluginID: owner, resolveCallback: { reference in
            guard let id = reference["$callback"].string else { throw AyuBridgeFailure("invalid_arguments", "Expected a declared callback reference") }
            return AyuBridgeNativeCallback(id: id, sink: { arguments in sent.update { $0.append(arguments) } }, release: { released.update { $0 += 1 } })
        }, resolve: { _ in throw AyuBridgeFailure("invalid_handle", "No objects") })
    }

    /// One call as the host worker makes it, committed, then whatever it queued on main.
    private func call(_ bridge: AyuPluginMediaPlayerBridge, _ operation: String, _ arguments: [String: AyuBridgeValue] = [:], player: Int64 = 1,
                      owner: String = "alpha") async throws -> AyuBridgeValue {
        var arguments = arguments
        arguments["player"] = .integer(player)
        let context = self.context(owner), sendable = arguments
        let value: AyuBridgeValue = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let prepared = try bridge.prepareCall(pluginID: owner, operation: "media.player." + operation, arguments: sendable, context: context)
                    guard case let .value(value) = prepared.result else { throw AyuBridgeFailure("invalid_state", "Expected a value") }
                    prepared.commit(value)
                    continuation.resume(returning: value)
                } catch { continuation.resume(throwing: error) }
            }
        }
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        return value
    }

    private func failure(_ body: () async throws -> AyuBridgeValue) async -> String? {
        do { _ = try await body(); return nil } catch let error as AyuBridgeFailure { return error.code } catch { return "\(error)" }
    }

    private func prepare(_ bridge: AyuPluginMediaPlayerBridge, _ source: String, wait: Bool = false, serial: Int64 = 1, player: Int64 = 1, owner: String = "alpha",
                         callback: String = "events", looping: Bool = false, left: Double = 1, right: Double = 1) async throws -> AyuBridgeValue {
        try await self.call(bridge, "prepare", ["source": .string(source), "wait": .bool(wait), "serial": .integer(serial),
            "events": .object(["$callback": .string(callback)]), "looping": .bool(looping), "left": .number(left), "right": .number(right)], player: player, owner: owner)
    }

    private func file(_ name: String = "sound.mp3") throws -> String {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AyuPluginMediaPlayerTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(name)
        try Data([0x49, 0x44, 0x33]).write(to: url)
        return url.path
    }

    func testAStreamLoadsAsynchronouslyAndReportsThroughItsCallback() async throws {
        let bridge = self.bridge()
        let prepared = try await self.prepare(bridge, self.stream, left: 0.25, right: 0.5)
        XCTAssertEqual(prepared, .object(["duration": .null]))
        let engine = try XCTUnwrap(self.engines.first)
        XCTAssertEqual(engine.url?.absoluteString, self.stream)
        XCTAssertEqual(engine.log, ["load looping=false volume=0.5"])
        // Asked to play before it is ready: the position stays 0 until the player advances.
        _ = try await self.call(bridge, "start")
        self.clock.value += 3
        ayuExpect(try await self.call(bridge, "position"), .integer(0))
        engine.report?(.ready(durationMilliseconds: -1))
        engine.report?(.ready(durationMilliseconds: 5))
        XCTAssertEqual(self.sent.value, [[.string("prepared"), .integer(1), .integer(-1)]])
        engine.report?(.time(milliseconds: 1_000, playing: true))
        self.clock.value += 2.5
        ayuExpect(try await self.call(bridge, "position"), .integer(3_500))
        // A stall stops the position; a pause keeps it.
        engine.report?(.time(milliseconds: 4_000, playing: false))
        self.clock.value += 10
        ayuExpect(try await self.call(bridge, "position"), .integer(4_000))
        engine.report?(.time(milliseconds: 4_000, playing: true))
        self.clock.value += 1
        _ = try await self.call(bridge, "pause")
        self.clock.value += 60
        ayuExpect(try await self.call(bridge, "position"), .integer(5_000))
        _ = try await self.call(bridge, "configure", ["looping": .bool(true), "left": .number(0), "right": .number(0)])
        _ = try await self.call(bridge, "seek", ["position": .integer(90_000)])
        ayuExpect(try await self.call(bridge, "position"), .integer(90_000))
        XCTAssertEqual(engine.log.dropFirst(), ["play", "pause", "configure looping=true volume=0.0", "seek 90000"])

        _ = try await self.call(bridge, "release")
        _ = try await self.call(bridge, "release")
        XCTAssertEqual(engine.log.last, "stop")
        XCTAssertEqual(self.released.value, 1)
        for operation in ["start", "pause", "position"] {
            let refused = await self.failure { try await self.call(bridge, operation) }
            XCTAssertEqual(refused, "INVALID_STATE", operation)
        }
    }

    func testAFileIsReadBeforeTheCallReturnsAndPlaysAgainFromItsEnd() async throws {
        let bridge = self.bridge()
        let path = try self.file()
        ayuExpect(try await self.prepare(bridge, path, wait: true, serial: 7, looping: true), .object(["duration": .integer(61_000)]))
        let engine = try XCTUnwrap(self.engines.first)
        XCTAssertEqual(engine.url, URL(fileURLWithPath: path))
        // Ready already: nothing is announced, and the position advances as soon as it plays.
        engine.report?(.ready(durationMilliseconds: 61_020))
        XCTAssertEqual(self.sent.value, [])
        _ = try await self.call(bridge, "start")
        self.clock.value += 2
        ayuExpect(try await self.call(bridge, "position"), .integer(2_000))
        self.clock.value += 100
        ayuExpect(try await self.call(bridge, "position"), .integer(61_000))
        _ = try await self.call(bridge, "seek", ["position": .integer(70_000)])
        XCTAssertEqual(engine.log.last, "seek 61000")
        engine.report?(.ended)
        engine.report?(.ended)
        XCTAssertEqual(self.sent.value, [[.string("completed"), .integer(7)]])
        ayuExpect(try await self.call(bridge, "position"), .integer(61_000))
        _ = try await self.call(bridge, "start")
        XCTAssertEqual(Array(engine.log.suffix(2)), ["seek 0", "play"])
        ayuExpect(try await self.call(bridge, "position"), .integer(0))

        // Preparing the same player again replaces the load; the old one's events are dropped.
        _ = try await self.prepare(bridge, self.stream, serial: 8)
        XCTAssertEqual(engine.log.last, "stop")
        XCTAssertEqual(self.engines.count, 2)
        engine.report?(.ended)
        XCTAssertEqual(self.sent.value.count, 1)
        XCTAssertEqual(self.released.value, 0)
    }

    func testAnErrorIsReportedOnceAndFreesThePlayer() async throws {
        let bridge = self.bridge()
        _ = try await self.prepare(bridge, self.stream, serial: 3)
        let engine = try XCTUnwrap(self.engines.first)
        let report = try XCTUnwrap(engine.report)
        report(.failed(what: 1, extra: -1004))
        report(.failed(what: 1, extra: -1004))
        XCTAssertEqual(self.sent.value, [[.string("error"), .integer(3), .integer(1), .integer(-1004)]])
        XCTAssertEqual(engine.log.last, "stop")
        let refused = await self.failure { try await self.call(bridge, "start") }
        XCTAssertEqual(refused, "INVALID_STATE")
    }

    func testSourcesArgumentsAndTheNumberOfPlayersAreBounded() async throws {
        let bridge = self.bridge(probe: { url in
            if url.lastPathComponent == "broken.mp3" { throw AyuBridgeFailure("io_error", "not audio") }
            return 1_000
        })
        let broken = try self.file("broken.mp3")
        var refusals: [String?] = []
        for (source, wait) in [(broken, true), (self.stream, true), (broken + ".missing", false), ("ftp://host/file.mp3", false), ("relative.mp3", false),
                               ("https:///nohost", false), ("", false), (String(repeating: "/", count: 9_000), false)] {
            refusals.append(await self.failure { try await self.prepare(bridge, source, wait: wait) })
        }
        XCTAssertEqual(refusals, Array(repeating: "INVALID_ARGUMENTS", count: 8))
        XCTAssertEqual(self.engines.count, 0)
        for arguments: [String: AyuBridgeValue] in [["position": .integer(-1)], ["position": .number(1.5)], [:]] {
            let refused = await self.failure { try await self.call(bridge, "seek", arguments) }
            XCTAssertEqual(refused, "INVALID_ARGUMENTS")
        }
        let volume = await self.failure { try await self.prepare(bridge, self.stream, left: 1.5) }
        let player = await self.failure { try await self.prepare(bridge, self.stream, player: 0) }
        let unknown = await self.failure { try await self.call(bridge, "rewind") }
        XCTAssertEqual([volume, player, unknown], ["INVALID_ARGUMENTS", "INVALID_ARGUMENTS", "UNSUPPORTED_API"])

        // Eight loaded players per plugin; another plugin has its own eight, and unloading frees them.
        for player in 1...8 { _ = try await self.prepare(bridge, self.stream, player: Int64(player)) }
        let ninth = await self.failure { try await self.prepare(bridge, self.stream, player: 9) }
        XCTAssertEqual(ninth, "RESOURCE_LIMIT")
        _ = try await self.prepare(bridge, self.stream, serial: 2, player: 8)
        _ = try await self.prepare(bridge, self.stream, owner: "beta")
        XCTAssertEqual(self.engines.count, 10)
        bridge.detach(pluginID: "alpha")
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        XCTAssertEqual(self.engines.filter { $0.log.last == "stop" }.count, 9)
        let gone = await self.failure { try await self.call(bridge, "start") }
        XCTAssertEqual(gone, "INVALID_STATE")
        ayuExpect(try await self.call(bridge, "position", owner: "beta"), .integer(0))
    }

    /// The system's own player on a real file: 0.3 s of silence.
    func testTheSystemPlayerReadsLoadsAndPlaysAFile() async throws {
        let frames = 2_400, rate: UInt32 = 8_000
        var wave = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { wave.append(contentsOf: $0) } }
        append(UInt32(36 + frames * 2)); wave.append(Data("WAVEfmt ".utf8))
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1)); append(rate); append(rate * 2); append(UInt16(2)); append(UInt16(16))
        wave.append(Data("data".utf8)); append(UInt32(frames * 2)); wave.append(Data(count: frames * 2))
        let path = try self.file("silence.wav")
        try wave.write(to: URL(fileURLWithPath: path))

        XCTAssertEqual(try AyuPluginMediaPlayerBridge.Environment.system.probe(URL(fileURLWithPath: path)), 300)
        XCTAssertThrowsError(try AyuPluginMediaPlayerBridge.Environment.system.probe(URL(fileURLWithPath: try self.file("not-audio.mp3"))))

        let events = AyuTestBox<[AyuPluginMediaPlayerEvent]>([])
        let engine = AyuPluginMediaPlayerBridge.Environment.system.makeEngine()
        engine.load(URL(fileURLWithPath: path), looping: false, volume: 0) { event in events.update { $0.append(event) } }
        func wait(_ seconds: TimeInterval, until condition: () -> Bool) async {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
        }
        await wait(5) { events.value.contains(.ready(durationMilliseconds: 300)) }
        XCTAssertTrue(events.value.contains(.ready(durationMilliseconds: 300)), "\(events.value)")
        engine.play()
        await wait(5) { events.value.contains(.ended) }
        try XCTSkipUnless(events.value.contains(.ended), "This machine has no audio output to play to")
        XCTAssertFalse(events.value.contains { if case .failed = $0 { return true } else { return false } })
        // After `stop` nothing more is reported.
        engine.stop()
        let count = events.value.count
        engine.play()
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(events.value.count, count)

        // A file that is not audio fails with Android's codes.
        let failing = AyuPluginMediaPlayerBridge.Environment.system.makeEngine()
        failing.load(URL(fileURLWithPath: try self.file("not-audio.mp3")), looping: false, volume: 0) { event in events.update { $0.append(event) } }
        await wait(5) { events.value.contains { if case .failed = $0 { return true } else { return false } } }
        let failure = events.value.last { if case .failed = $0 { return true } else { return false } }
        guard case let .failed(what, extra)? = failure else { return XCTFail("No failure was reported: \(events.value)") }
        XCTAssertEqual(what, 1)
        XCTAssertTrue([0, -1004, -1010].contains(extra), "\(extra)")
        failing.stop()
    }

    func testTheApplicationProviderDeclaresAndRoutesThePlayerOperations() async throws {
        let players = self.bridge()
        let provider = AyuPluginMenuHostProvider(application: AyuPluginApplicationBridge(), menus: AyuPluginMenuBridge(), telegram: AyuPluginTelegramBridge(),
                                                 speech: AyuPluginSpeechBridge(), players: players)
        XCTAssertTrue(Set(AyuPluginMediaPlayerBridge.operations).isSubset(of: Set(provider.capabilities)))
        let delivered = AyuTestBox<[(String, [AyuBridgeValue])]>([])
        let host = AyuPluginNativeHost(defaults: UserDefaults(suiteName: "AyuPluginMediaPlayerTests." + UUID().uuidString)!,
                                       provider: provider, trustedOwner: { "alpha" }, callback: { _, id, arguments in delivered.update { $0.append((id, arguments)) } })
        func dispatch(_ operation: String, _ arguments: [String: AyuBridgeValue]) async throws -> AyuBridgeValue {
            let request = AyuBridgeValue.object(["version": .integer(1), "id": .string("1"), "plugin_id": .string("alpha"),
                "operation": .string(operation), "arguments": .object(arguments)])
            let text = String(data: try JSONEncoder().encode(request), encoding: .utf8)!
            let response: String = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: host.dispatch(text, owner: "alpha")) }
            }
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
            return try JSONDecoder().decode(AyuBridgeValue.self, from: Data(response.utf8))
        }
        let authorized = try await dispatch("plugin.authorize", ["metadata": .object(["id": .string("alpha")]), "classes": .array([]),
            "requirements": .array([]), "imports": .array([])])
        XCTAssertEqual(authorized["result"], .bool(true))
        let activated = try await dispatch("plugin.activate", ["metadata": .object(["id": .string("alpha")]), "generation": .string("g1")])
        XCTAssertEqual(activated["error"], .null)
        let prepared = try await dispatch("media.player.prepare", ["player": .integer(1), "source": .string(self.stream), "wait": .bool(false), "serial": .integer(4),
            "events": .object(["$callback": .string("events")]), "looping": .bool(false), "left": .number(1), "right": .number(1)])
        XCTAssertEqual(prepared["result"], .object(["duration": .null]))
        let engine = try XCTUnwrap(self.engines.first)
        engine.report?(.ready(durationMilliseconds: 12_000))
        let started = try await dispatch("media.player.start", ["player": .integer(1)])
        XCTAssertEqual(started["error"], .null)
        XCTAssertEqual(engine.log.last, "play")
        let deadline = Date().addingTimeInterval(2)
        while delivered.value.isEmpty, Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(delivered.value.first?.0, "events")
        XCTAssertEqual(delivered.value.first?.1, [.string("prepared"), .integer(4), .integer(12_000)])
    }
}
