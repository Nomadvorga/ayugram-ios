import AVFoundation
import Foundation
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// `media.tone.*`: Android's tone table as samples, and the calls with a stand-in output.
final class AyuPluginToneGeneratorTests: XCTestCase {
    private final class Output: AyuPluginToneOutput, @unchecked Sendable {
        let log = AyuTestBox<[String]>([])
        func play(voice: Int, samples: [Float], loops: Bool, gain: Float) {
            self.log.update { $0.append("play \(voice) \(samples.count)\(loops ? " loop" : "") \(String(format: "%.4f", gain))") }
        }
        func stop(voice: Int) { self.log.update { $0.append("stop \(voice)") } }
        func remove(voice: Int) { self.log.update { $0.append("remove \(voice)") } }
    }

    private let output = Output()
    private let made = AyuTestBox(0)

    private func bridge() -> AyuPluginToneBridge {
        let output = self.output, made = self.made
        return AyuPluginToneBridge(environment: .init(makeOutput: { _ in
            made.update { $0 += 1 }
            return output
        }))
    }

    private func call(_ bridge: AyuPluginToneBridge, _ operation: String, _ arguments: [String: AyuBridgeValue], owner: String = "alpha") async throws -> AyuBridgeValue {
        let value: AyuBridgeValue = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let prepared = try bridge.prepareCall(pluginID: owner, operation: "media.tone." + operation, arguments: arguments)
                    guard case let .value(value) = prepared.result else { throw AyuBridgeFailure("invalid_state", "Expected a value") }
                    prepared.commit(value)
                    continuation.resume(returning: value)
                } catch { continuation.resume(throwing: error) }
            }
        }
        bridge.settle()
        return value
    }

    private func failure(_ bridge: AyuPluginToneBridge, _ operation: String, _ arguments: [String: AyuBridgeValue]) async -> String? {
        do { _ = try await self.call(bridge, operation, arguments); return nil } catch let error as AyuBridgeFailure { return error.code } catch { return "\(error)" }
    }

    private func refused(_ bridge: AyuPluginToneBridge, _ operation: String, _ arguments: [String: AyuBridgeValue], _ code: String,
                         file: StaticString = #filePath, line: UInt = #line) async {
        let failure = await self.failure(bridge, operation, arguments)
        XCTAssertEqual(failure, code, file: file, line: line)
    }

    private func start(_ generator: Int64, _ tone: Int64, volume: Int64 = 100, duration: Int64 = -1) -> [String: AyuBridgeValue] {
        ["generator": .integer(generator), "tone": .integer(tone), "volume": .integer(volume), "duration": .integer(duration)]
    }

    /// The strength of one frequency in a stretch of samples (a single-bin Fourier sum), as an amplitude.
    private func level(_ samples: ArraySlice<Float>, _ frequency: Double) -> Double {
        var real = 0.0, imaginary = 0.0
        for (index, sample) in samples.enumerated() {
            let angle = 2 * Double.pi * frequency * Double(index) / AyuPluginTone.sampleRate
            real += Double(sample) * cos(angle); imaginary += Double(sample) * sin(angle)
        }
        return 2 * (real * real + imaginary * imaginary).squareRoot() / Double(samples.count)
    }

    func testTheTableHoldsAndroidsFrequenciesAndLengths() throws {
        XCTAssertEqual(AyuPluginTone.table.keys.sorted(), Array(0...15) + Array(24...28))
        // TONE_DTMF_5 is 1336 Hz with 770 Hz, until stopped: one second to loop.
        let five = try XCTUnwrap(AyuPluginTone.table[5]).render(limit: nil)
        XCTAssertTrue(five.loops)
        XCTAssertEqual(five.samples.count, 44_100)
        XCTAssertEqual(self.level(five.samples[...], 1336), 0.45, accuracy: 0.005)
        XCTAssertEqual(self.level(five.samples[...], 770), 0.45, accuracy: 0.005)
        XCTAssertEqual(self.level(five.samples[...], 1209), 0, accuracy: 0.005)
        // The second meets its own beginning: the loop has no step.
        XCTAssertEqual(five.samples[0], 0, accuracy: 1e-4)
        XCTAssertEqual(Double(five.samples[44_099]), -0.45 * (sin(2 * Double.pi * 1336 / 44_100) + sin(2 * Double.pi * 770 / 44_100)), accuracy: 1e-3)
        // With a duration it ends there and dies away over 20 ms.
        let cut = try XCTUnwrap(AyuPluginTone.table[5]).render(limit: 100)
        XCTAssertFalse(cut.loops)
        XCTAssertEqual(cut.samples.count, 4410 + 882)
        XCTAssertEqual(self.level(cut.samples[..<4410], 770), 0.45, accuracy: 0.01)
        XCTAssertLessThan(abs(cut.samples[4410 + 880]), 0.01)
        // A duration too long to render loops, and its owner stops it.
        XCTAssertTrue(try XCTUnwrap(AyuPluginTone.table[5]).render(limit: 45_000).loops)

        // TONE_PROP_BEEP: 400 Hz with 1200 Hz for 40 ms.
        let beep = try XCTUnwrap(AyuPluginTone.table[24]).render(limit: nil)
        XCTAssertEqual(beep, try XCTUnwrap(AyuPluginTone.table[24]).render(limit: 80), "a tone that ends by definition is not made longer")
        XCTAssertEqual(beep.samples.count, 1764 + 882)
        XCTAssertEqual(self.level(beep.samples[..<1764], 400), 0.45, accuracy: 0.02)
        XCTAssertEqual(self.level(beep.samples[..<1764], 1200), 0.45, accuracy: 0.02)
        // TONE_PROP_ACK: 1200 Hz, 100 ms on and 100 ms off, twice.
        let ack = try XCTUnwrap(AyuPluginTone.table[25]).render(limit: nil)
        XCTAssertEqual(ack.samples.count, 4 * 4410)
        XCTAssertEqual(self.level(ack.samples[..<4410], 1200), 0.9, accuracy: 0.02)
        XCTAssertEqual(ack.samples[(4410 + 882)..<8820].map { abs($0) }.max(), 0)
        XCTAssertEqual(self.level(ack.samples[8820..<13_230], 1200), 0.9, accuracy: 0.02)
        // Cut at 80 ms it is the first burst only.
        XCTAssertEqual(try XCTUnwrap(AyuPluginTone.table[25]).render(limit: 80).samples.count, 3528 + 882)
        XCTAssertEqual(try XCTUnwrap(AyuPluginTone.table[25]).render(limit: 150).samples.count, 6615)
        // TONE_PROP_NACK: three frequencies share the level; TONE_PROP_PROMPT: 200 ms; TONE_PROP_BEEP2: two beeps 200 ms apart.
        let nack = try XCTUnwrap(AyuPluginTone.table[26]).render(limit: nil)
        XCTAssertEqual(nack.samples.count, 17_640 + 882)
        for frequency in [300.0, 400, 500] { XCTAssertEqual(self.level(nack.samples[..<17_640], frequency), 0.3, accuracy: 0.01) }
        XCTAssertEqual(try XCTUnwrap(AyuPluginTone.table[27]).render(limit: nil).samples.count, 8820 + 882)
        let double = try XCTUnwrap(AyuPluginTone.table[28]).render(limit: nil)
        XCTAssertEqual(double.samples.count, 1764 + 8820 + 1764 + 882)
        XCTAssertEqual(self.level(double.samples[10_584..<12_348], 1200), 0.45, accuracy: 0.02)
        // No sample leaves the range, whatever is added up.
        for tone in AyuPluginTone.table.values { XCTAssertLessThanOrEqual(tone.render(limit: 500).samples.map { abs($0) }.max() ?? 0, 0.9001) }
        // A limit of nothing lets the tone die away once.
        XCTAssertEqual(double.samples.count > 0, true)
        XCTAssertEqual(try XCTUnwrap(AyuPluginTone.table[28]).render(limit: 0).samples.count, 882)
        XCTAssertLessThanOrEqual(try XCTUnwrap(AyuPluginTone.table[28]).render(limit: 0).samples.map { abs($0) }.max() ?? 1, 0.9001)

        // Android's volume: half a decibel per step below 100.
        XCTAssertEqual(AyuPluginTone.gain(volume: 100), 1)
        XCTAssertEqual(AyuPluginTone.gain(volume: 60), 0.1, accuracy: 1e-6)
        XCTAssertEqual(AyuPluginTone.gain(volume: 80), 0.3162, accuracy: 1e-4)
        XCTAssertEqual(AyuPluginTone.gain(volume: 0), 0)
        XCTAssertEqual(AyuPluginTone.gain(volume: 140), 1)
    }

    func testAGeneratorPlaysOneToneAtATimeOnItsOwnVoice() async throws {
        let bridge = self.bridge()
        XCTAssertEqual(bridge.capabilities, ["media.tone.start", "media.tone.stop", "media.tone.release"])
        ayuExpect(try await self.call(bridge, "start", self.start(1, 24, volume: 60, duration: 80)), .bool(true))
        XCTAssertEqual(self.made.value, 1)
        ayuExpect(try await self.call(bridge, "start", self.start(1, 27)), .bool(true))
        ayuExpect(try await self.call(bridge, "start", self.start(2, 1)), .bool(true))
        ayuExpect(try await self.call(bridge, "start", self.start(1, 1), owner: "beta"), .bool(true))
        XCTAssertEqual(self.output.log.value, ["play 1 2646 0.1000", "play 1 9702 1.0000", "play 2 44100 loop 1.0000", "play 3 44100 loop 1.0000"])
        ayuExpect(try await self.call(bridge, "stop", ["generator": .integer(2)]), .null)
        // Stopping a generator that never played, or another plugin's, does nothing.
        ayuExpect(try await self.call(bridge, "stop", ["generator": .integer(9)]), .null)
        ayuExpect(try await self.call(bridge, "release", ["generator": .integer(2)], owner: "beta"), .null)
        ayuExpect(try await self.call(bridge, "release", ["generator": .integer(1)]), .null)
        XCTAssertEqual(Array(self.output.log.value.dropFirst(4)), ["stop 2", "stop 1", "remove 1"])
        // A released generator that starts again is a new voice.
        _ = try await self.call(bridge, "start", self.start(1, 25))
        XCTAssertEqual(self.output.log.value.last, "play 4 17640 1.0000")
        // Unload: the plugin's tones stop, the other plugin's go on.
        bridge.detach(pluginID: "alpha")
        bridge.settle()
        XCTAssertEqual(Array(self.output.log.value.suffix(4)).sorted(), ["remove 2", "remove 4", "stop 2", "stop 4"])
        XCTAssertEqual(self.made.value, 1)
    }

    func testWhatIsNotAToneIsRefused() async throws {
        let bridge = self.bridge()
        // Supervisory and CDMA tones are not provided.
        for tone in [Int64(16), 23, 29, 97] { await self.refused(bridge, "start", self.start(1, tone), "UNSUPPORTED_API") }
        await self.refused(bridge, "start", self.start(0, 24), "INVALID_ARGUMENTS")
        await self.refused(bridge, "start", self.start(1, 24, volume: 1001), "INVALID_ARGUMENTS")
        await self.refused(bridge, "start", self.start(1, 24, duration: -2), "INVALID_ARGUMENTS")
        await self.refused(bridge, "start", ["generator": .integer(1), "tone": .integer(24)], "INVALID_ARGUMENTS")
        await self.refused(bridge, "stop", ["generator": .integer(1), "tone": .integer(24)], "INVALID_ARGUMENTS")
        await self.refused(bridge, "play", ["generator": .integer(1)], "UNSUPPORTED_API")
        XCTAssertEqual(self.output.log.value, [])
        for generator in 1...8 { _ = try await self.call(bridge, "start", self.start(Int64(generator), 24)) }
        await self.refused(bridge, "start", self.start(9, 24), "RESOURCE_LIMIT")
        // One it already has may start again, and a released one makes room.
        _ = try await self.call(bridge, "start", self.start(8, 25))
        _ = try await self.call(bridge, "release", ["generator": .integer(3)])
        _ = try await self.call(bridge, "start", self.start(9, 24))
    }

    /// The real engine on this machine's output: a short tone plays to its end, a looping one until stopped.
    func testTheSystemOutputPlaysAToneToItsEndAndALoopUntilStopped() async throws {
        let queue = DispatchQueue(label: "ayu.test.tone")
        let output = AyuPluginSystemToneOutput(queue: queue)
        let beep = try XCTUnwrap(AyuPluginTone.table[24]).render(limit: nil), dial = try XCTUnwrap(AyuPluginTone.table[1]).render(limit: nil)
        // Silent, so the test makes no noise.
        queue.sync { output.play(voice: 1, samples: beep.samples, loops: false, gain: 0); output.play(voice: 2, samples: dial.samples, loops: true, gain: 0) }
        // Without an output nothing plays (the engine of a temporary object must not be asked: it crashes).
        guard queue.sync(execute: { output.isPlaying(voice: 2) }) else { throw XCTSkip("This machine has no audio output") }
        XCTAssertEqual(queue.sync { [output.isPlaying(voice: 1), output.isPlaying(voice: 2)] }, [true, true])
        let ended = Date().addingTimeInterval(5)
        while queue.sync(execute: { output.isPlaying(voice: 1) }), Date() < ended { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(queue.sync { [output.isPlaying(voice: 1), output.isPlaying(voice: 2)] }, [false, true])
        // The same voice plays again, in place of what it played.
        queue.sync { output.play(voice: 2, samples: beep.samples, loops: false, gain: 0); output.play(voice: 1, samples: dial.samples, loops: true, gain: 0) }
        queue.sync { output.stop(voice: 1); output.remove(voice: 1); output.remove(voice: 2); output.stop(voice: 7) }
        XCTAssertEqual(queue.sync { [output.isPlaying(voice: 1), output.isPlaying(voice: 2)] }, [false, false])
    }
}
