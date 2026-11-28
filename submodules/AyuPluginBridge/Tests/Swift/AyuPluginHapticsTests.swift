import CoreHaptics
import Foundation
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// `haptics.*` with a stand-in player: nothing vibrates and no interpreter runs.
final class AyuPluginHapticsTests: XCTestCase {
    private final class Player: AyuPluginHapticPlayer, @unchecked Sendable {
        let log = AyuTestBox<[String]>([])
        func play(_ steps: [AyuPluginHapticStep], loop: Bool) {
            let text = steps.map { step -> String in
                switch step {
                case let .buzz(milliseconds, intensity): return "buzz \(milliseconds) \(String(format: "%.3f", intensity))"
                case let .pause(milliseconds): return "pause \(milliseconds)"
                case let .tap(intensity, sharpness): return "tap \(intensity) \(sharpness)"
                }
            }
            self.log.update { $0.append((loop ? "loop: " : "play: ") + text.joined(separator: ", ")) }
        }
        func stop() { self.log.update { $0.append("stop") } }
    }

    private let player = Player()
    private let made = AyuTestBox(0)
    private let supported = AyuTestBox(true)

    private func bridge() -> AyuPluginHapticsBridge {
        let player = self.player, made = self.made, supported = self.supported
        return AyuPluginHapticsBridge(environment: .init(supported: { supported.value }, makePlayer: {
            made.update { $0 += 1 }
            return player
        }))
    }

    /// One call as the host worker makes it, committed, then whatever it queued for the player.
    private func call(_ bridge: AyuPluginHapticsBridge, _ operation: String, _ arguments: [String: AyuBridgeValue] = [:], owner: String = "alpha") async throws -> AyuBridgeValue {
        let value: AyuBridgeValue = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let prepared = try bridge.prepareCall(pluginID: owner, operation: "haptics." + operation, arguments: arguments)
                    guard case let .value(value) = prepared.result else { throw AyuBridgeFailure("invalid_state", "Expected a value") }
                    prepared.commit(value)
                    continuation.resume(returning: value)
                } catch { continuation.resume(throwing: error) }
            }
        }
        bridge.settle()
        return value
    }

    private func failure(_ bridge: AyuPluginHapticsBridge, _ operation: String, _ arguments: [String: AyuBridgeValue]) async -> String? {
        do { _ = try await self.call(bridge, operation, arguments); return nil } catch let error as AyuBridgeFailure { return error.code } catch { return "\(error)" }
    }

    private func steps(_ timings: [Int64], _ amplitudes: [Int64], repeat from: Int64 = -1) -> [String: AyuBridgeValue] {
        ["timings": .array(timings.map { .integer($0) }), "amplitudes": .array(amplitudes.map { .integer($0) }), "repeat": .integer(from)]
    }

    func testAVibrationIsStepsOfAStrengthAndANewOneReplacesIt() async throws {
        let bridge = self.bridge()
        XCTAssertEqual(bridge.capabilities, ["haptics.capabilities", "haptics.vibrate", "haptics.effect", "haptics.cancel"])
        ayuExpect(try await self.call(bridge, "capabilities"), .object(["vibrator": .bool(true), "amplitude": .bool(true)]))
        XCTAssertEqual(self.made.value, 0)
        ayuExpect(try await self.call(bridge, "vibrate", self.steps([40], [255])), .null)
        // A pause is an amplitude of zero, a step of no length is skipped, and the strength is a share of 255.
        _ = try await self.call(bridge, "vibrate", self.steps([0, 50, 50, 0, 30], [0, 255, 0, 9, 51]))
        _ = try await self.call(bridge, "vibrate", self.steps([0, 1000, 1000], [0, 255, 0], repeat: 0))
        XCTAssertEqual(self.player.log.value, ["play: buzz 40 1.000", "play: buzz 50 1.000, pause 50, buzz 30 0.200", "loop: buzz 1000 1.000, pause 1000"])
        XCTAssertEqual(self.made.value, 1)
        for (effect, expected) in [(Int64(0), "play: tap 0.7 0.6"), (1, "play: tap 0.7 0.6, pause 100, tap 0.7 0.6"), (2, "play: tap 0.4 0.9"), (5, "play: tap 1.0 0.4")] {
            _ = try await self.call(bridge, "effect", ["effect": .integer(effect)])
            XCTAssertEqual(self.player.log.value.last, expected)
        }
    }

    func testOnlyThePluginThatStartedAVibrationStopsIt() async throws {
        let bridge = self.bridge()
        // Nothing was started: nothing to stop, and no player is made for it.
        _ = try await self.call(bridge, "cancel")
        XCTAssertEqual(self.made.value, 0)
        _ = try await self.call(bridge, "vibrate", self.steps([0, 500, 500], [0, 255, 0], repeat: 0))
        _ = try await self.call(bridge, "cancel", owner: "beta")
        XCTAssertEqual(self.player.log.value, ["loop: buzz 500 1.000, pause 500"])
        _ = try await self.call(bridge, "cancel")
        _ = try await self.call(bridge, "cancel")
        XCTAssertEqual(self.player.log.value, ["loop: buzz 500 1.000, pause 500", "stop"])

        // Another plugin's vibration replaced it: the first has nothing left to stop, at a cancel or at its unload.
        _ = try await self.call(bridge, "vibrate", self.steps([100], [255], repeat: 0))
        _ = try await self.call(bridge, "vibrate", self.steps([200], [128], repeat: 0), owner: "beta")
        _ = try await self.call(bridge, "cancel")
        bridge.detach(pluginID: "alpha")
        bridge.settle()
        XCTAssertEqual(self.player.log.value.suffix(2), ["loop: buzz 100 1.000", "loop: buzz 200 0.502"])
        bridge.detach(pluginID: "beta")
        bridge.settle()
        XCTAssertEqual(self.player.log.value.last, "stop")
    }

    func testArgumentsAreChecked() async throws {
        let bridge = self.bridge()
        let long = [Int64](repeating: 1, count: AyuPluginHapticsBridge.maximumSteps + 1)
        let bad: [[String: AyuBridgeValue]] = [
            [:], ["timings": .array([.integer(1)]), "amplitudes": .array([.integer(1)])], self.steps([], []), self.steps([10, 20], [255]),
            self.steps([0, 0], [255, 255]), self.steps([-1], [255]), self.steps([AyuPluginHapticsBridge.maximumStepMilliseconds + 1], [255]),
            self.steps([10], [256]), self.steps([10], [-1]), self.steps([10], [255], repeat: 1), self.steps([10], [255], repeat: -2), self.steps(long, long),
            ["timings": .array([.number(1.5)]), "amplitudes": .array([.integer(1)]), "repeat": .integer(-1)],
            ["timings": .array([.integer(1)]), "amplitudes": .array([.integer(1)]), "repeat": .integer(-1), "extra": .null]]
        for arguments in bad {
            let refused = await self.failure(bridge, "vibrate", arguments)
            XCTAssertEqual(refused, "INVALID_ARGUMENTS", "\(arguments)")
        }
        for arguments: [String: AyuBridgeValue] in [[:], ["effect": .integer(3)], ["effect": .integer(-1)], ["effect": .string("click")], ["effect": .integer(0), "extra": .null]] {
            let refused = await self.failure(bridge, "effect", arguments)
            XCTAssertEqual(refused, "INVALID_ARGUMENTS", "\(arguments)")
        }
        for operation in ["cancel", "capabilities"] {
            let refused = await self.failure(bridge, operation, ["extra": .null])
            XCTAssertEqual(refused, "INVALID_ARGUMENTS", operation)
        }
        let unknown = await self.failure(bridge, "compose", [:])
        XCTAssertEqual(unknown, "UNSUPPORTED_API")
        XCTAssertEqual(self.player.log.value, [])
        let most = [Int64](repeating: 1, count: AyuPluginHapticsBridge.maximumSteps)
        let taken = await self.failure(bridge, "vibrate", self.steps(most, most))
        XCTAssertNil(taken)
    }

    func testADeviceWithoutHapticsSaysSoAndPlaysNothing() async throws {
        self.supported.value = false
        let bridge = self.bridge()
        ayuExpect(try await self.call(bridge, "capabilities"), .object(["vibrator": .bool(false), "amplitude": .bool(false)]))
        ayuExpect(try await self.call(bridge, "vibrate", self.steps([40], [255])), .null)
        ayuExpect(try await self.call(bridge, "effect", ["effect": .integer(0)]), .null)
        ayuExpect(try await self.call(bridge, "cancel"), .null)
        XCTAssertEqual(self.made.value, 0)
        // What is not valid is refused all the same.
        let refused = await self.failure(bridge, "vibrate", self.steps([10], [256]))
        XCTAssertEqual(refused, "INVALID_ARGUMENTS")
    }

    /// The system's side: the events a pattern becomes, and this machine's honest answer.
    func testTheSystemPlayerBuildsTimedEventsAndTheHostTellsTheTruthAboutTheDevice() async throws {
        let (events, length) = AyuPluginSystemHapticPlayer.events([.pause(milliseconds: 100), .buzz(milliseconds: 250, intensity: 0.5), .pause(milliseconds: 50),
                                                                  .tap(intensity: 0.7, sharpness: 0.6), .buzz(milliseconds: 1_000, intensity: 1), .pause(milliseconds: 500)])
        XCTAssertEqual(events.map(\.type), [.hapticContinuous, .hapticTransient, .hapticContinuous])
        for (event, time) in zip(events, [0.1, 0.4, 0.4]) { XCTAssertEqual(event.relativeTime, time, accuracy: 1e-9) }
        XCTAssertEqual(events.map(\.duration)[0], 0.25, accuracy: 1e-9)
        XCTAssertEqual(events.map(\.duration)[2], 1, accuracy: 1e-9)
        XCTAssertEqual(events[0].eventParameters.first { $0.parameterID == .hapticIntensity }?.value, 0.5)
        // The pause after the last event belongs to a loop.
        XCTAssertEqual(length, 1.9, accuracy: 1e-9)
        XCTAssertTrue(AyuPluginSystemHapticPlayer.events([.pause(milliseconds: 10)]).0.isEmpty)

        let system = AyuPluginHapticsBridge.Environment.system
        let supported = CHHapticEngine.capabilitiesForHardware().supportsHaptics
        XCTAssertEqual(system.supported(), supported)
        let bridge = AyuPluginHapticsBridge()
        ayuExpect(try await self.call(bridge, "capabilities"), .object(["vibrator": .bool(supported), "amplitude": .bool(supported)]))
        // With or without haptics a vibration and its cancel answer without an error.
        ayuExpect(try await self.call(bridge, "vibrate", self.steps([30], [128])), .null)
        ayuExpect(try await self.call(bridge, "effect", ["effect": .integer(2)]), .null)
        ayuExpect(try await self.call(bridge, "cancel"), .null)
        try XCTSkipUnless(supported, "This machine has no haptics: nothing was played")
    }

    @MainActor func testTheApplicationProviderDeclaresRoutesAndReleasesTheHapticOperations() async throws {
        let haptics = self.bridge()
        let provider = AyuPluginMenuHostProvider(application: AyuPluginApplicationBridge(), menus: AyuPluginMenuBridge(), telegram: AyuPluginTelegramBridge(),
                                                 speech: AyuPluginSpeechBridge(), haptics: haptics)
        XCTAssertTrue(Set(AyuPluginHapticsBridge.operations).isSubset(of: Set(provider.capabilities)))
        let host = AyuPluginNativeHost(defaults: UserDefaults(suiteName: "AyuPluginHapticsTests." + UUID().uuidString)!,
                                       provider: provider, trustedOwner: { "alpha" }, callback: { _, _, _ in })
        func dispatch(_ operation: String, _ arguments: [String: AyuBridgeValue]) async throws -> AyuBridgeValue {
            let request = AyuBridgeValue.object(["version": .integer(1), "id": .string("1"), "plugin_id": .string("alpha"),
                "operation": .string(operation), "arguments": .object(arguments)])
            let text = String(data: try JSONEncoder().encode(request), encoding: .utf8)!
            let response: String = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: host.dispatch(text, owner: "alpha")) }
            }
            haptics.settle()
            return try JSONDecoder().decode(AyuBridgeValue.self, from: Data(response.utf8))
        }
        let authorized = try await dispatch("plugin.authorize", ["metadata": .object(["id": .string("alpha")]), "classes": .array([]),
            "requirements": .array([]), "imports": .array([])])
        XCTAssertEqual(authorized["result"], .bool(true))
        let activated = try await dispatch("plugin.activate", ["metadata": .object(["id": .string("alpha")]), "generation": .string("g1")])
        XCTAssertEqual(activated["error"], .null)
        let able = try await dispatch("haptics.capabilities", [:])
        XCTAssertEqual(able["result"], .object(["vibrator": .bool(true), "amplitude": .bool(true)]))
        let started = try await dispatch("haptics.vibrate", self.steps([0, 300, 300], [0, 200, 0], repeat: 0))
        XCTAssertEqual(started["error"], .null)
        XCTAssertEqual(self.player.log.value, ["loop: buzz 300 0.784, pause 300"])
        let refused = try await dispatch("haptics.effect", ["effect": .integer(9)])
        XCTAssertEqual(refused["error"]["code"], .string("INVALID_ARGUMENTS"))
        // Unloading the plugin stops what it started.
        provider.detach(pluginID: "alpha")
        haptics.settle()
        XCTAssertEqual(self.player.log.value.last, "stop")
    }
}
