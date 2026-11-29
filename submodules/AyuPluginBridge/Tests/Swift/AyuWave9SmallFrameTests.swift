import AVFoundation
import Foundation
import ImageIO
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// `media.frame`: a movie's frame for `MediaMetadataRetriever.getFrameAtTime` and `getScaledFrameAtTime`.
final class AyuWave9SmallFrameTests: XCTestCase {
    private func directory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AyuWave9SmallFrameTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func call(_ bridge: AyuPluginMediaFrameBridge, _ arguments: [String: AyuBridgeValue]) async throws -> AyuBridgeValue {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let prepared = try bridge.prepareCall(pluginID: "alpha", operation: "media.frame", arguments: arguments)
                    guard case let .value(value) = prepared.result else { throw AyuBridgeFailure("invalid_state", "Expected a value") }
                    prepared.commit(value)
                    continuation.resume(returning: value)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func code(_ bridge: AyuPluginMediaFrameBridge, _ arguments: [String: AyuBridgeValue]) async -> String? {
        do { _ = try await self.call(bridge, arguments); return nil } catch let error as AyuBridgeFailure { return error.code } catch { return "\(error)" }
    }

    private func size(_ url: URL) -> [Int]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return [image.width, image.height]
    }

    func testArgumentsAreCheckedAndTheFrameGoesIntoTheEmptyFileTheSDKMade() async throws {
        let asked = AyuTestBox<[AyuPluginMediaFrameRequest]>([])
        let answer = AyuTestBox<Data?>(Data([1, 2, 3]))
        let bridge = AyuPluginMediaFrameBridge(reader: { _, request in asked.update { $0.append(request) }; return answer.value })
        XCTAssertEqual(bridge.capabilities, ["media.frame"])
        let directory = try self.directory()
        let movie = directory.appendingPathComponent("clip.mp4"), output = directory.appendingPathComponent("frame.png")
        try Data([0, 0, 0, 24]).write(to: movie)
        try Data().write(to: output)
        func arguments(_ change: (inout [String: AyuBridgeValue]) -> Void = { _ in }) -> [String: AyuBridgeValue] {
            var result: [String: AyuBridgeValue] = ["path": .string(movie.path), "time_us": .integer(1_500_000), "option": .integer(3), "output": .string(output.path)]
            change(&result)
            return result
        }
        let found = try await self.call(bridge, arguments())
        XCTAssertEqual(found, .object(["found": .bool(true)]))
        XCTAssertEqual(try Data(contentsOf: output), Data([1, 2, 3]))
        XCTAssertEqual(asked.value, [AyuPluginMediaFrameRequest(timeMicroseconds: 1_500_000, option: .closest)])
        // The file holds a frame now: it is not written over.
        let again = await self.code(bridge, arguments())
        XCTAssertEqual(again, "INVALID_ARGUMENTS")
        try Data().write(to: output)
        let invalid: [(inout [String: AyuBridgeValue]) -> Void] = [
            { $0["option"] = .integer(4) }, { $0["option"] = .integer(-1) }, { $0["time_us"] = .string("0") }, { $0["output"] = nil },
            { $0["output"] = .string(directory.appendingPathComponent("missing.png").path) }, { $0["path"] = .string("clip.mp4") },
            { $0["width"] = .integer(10) }, { $0["width"] = .integer(0); $0["height"] = .integer(5) }, { $0["quality"] = .integer(1) },
        ]
        for change in invalid {
            let refused = await self.code(bridge, arguments(change))
            XCTAssertEqual(refused, "INVALID_ARGUMENTS")
        }
        XCTAssertEqual(asked.value.count, 1, "A refused call never reaches the reader")
        _ = try await self.call(bridge, arguments { $0["time_us"] = .integer(-1); $0["option"] = .integer(2); $0["width"] = .integer(320); $0["height"] = .integer(240) })
        XCTAssertEqual(asked.value.last, AyuPluginMediaFrameRequest(timeMicroseconds: -1, option: .closestSync, width: 320, height: 240))
        try Data().write(to: output)
        answer.value = nil
        let none = try await self.call(bridge, arguments())
        XCTAssertEqual(none, .object(["found": .bool(false)]))
        XCTAssertEqual(try Data(contentsOf: output).count, 0)
    }

    func testOptionsBecomeTolerancesAndTheScaledFrameFillsItsBoxEitherWay() {
        func infinite(_ time: CMTime) -> Bool { time == .positiveInfinity }
        let previous = AyuPluginSystemMediaFrames.tolerances(.previousSync), next = AyuPluginSystemMediaFrames.tolerances(.nextSync)
        let sync = AyuPluginSystemMediaFrames.tolerances(.closestSync), exact = AyuPluginSystemMediaFrames.tolerances(.closest)
        XCTAssertTrue(infinite(previous.before) && previous.after == .zero)
        XCTAssertTrue(next.before == .zero && infinite(next.after))
        XCTAssertTrue(infinite(sync.before) && infinite(sync.after))
        XCTAssertTrue(exact.before == .zero && exact.after == .zero)
        // AOSP `getBitmapFromVideoFrame`: factor = min(dst_w / w, dst_h / h), both sides rounded; smaller or larger.
        func fitted(_ width: Int, _ height: Int, _ boxWidth: Int, _ boxHeight: Int) -> [Int] {
            let size = AyuPluginSystemMediaFrames.fittedSize(width: width, height: height, boxWidth: boxWidth, boxHeight: boxHeight)
            return [size.width, size.height]
        }
        XCTAssertEqual(fitted(240, 320, 120, 120), [90, 120])
        XCTAssertEqual(fitted(240, 320, 1000, 1000), [750, 1000])
        XCTAssertEqual(fitted(1920, 1080, 100, 100), [100, 56])
        XCTAssertEqual(fitted(320, 240, 320, 240), [320, 240])
    }

    func testTheSystemGivesTheTurnedFrameOfAnEncodedMovieAndNoneOfASound() async throws {
        let directory = try self.directory()
        let movie = directory.appendingPathComponent("turned.mp4")
        let written = await AyuTestMedia.writeMovie(to: movie)
        try XCTSkipUnless(written, "This machine cannot encode an H.264 movie")
        let bridge = AyuPluginMediaFrameBridge()
        func frame(_ source: URL, _ extra: [String: AyuBridgeValue] = [:], time: Int64 = 0, option: Int64 = 2) async throws -> [Int]? {
            let output = directory.appendingPathComponent(UUID().uuidString + ".png")
            try Data().write(to: output)
            let result = try await self.call(bridge, ["path": .string(source.path), "time_us": .integer(time), "option": .integer(option),
                                                      "output": .string(output.path)].merging(extra) { $1 })
            return result["found"] == .bool(true) ? self.size(output) : nil
        }
        // 320 x 240 shown a quarter turn: the frame is upright, as Android turns it.
        let whole = try await frame(movie)
        XCTAssertEqual(whole, [240, 320])
        let exact = try await frame(movie, time: 200_000, option: 3)
        XCTAssertEqual(exact, [240, 320])
        let representative = try await frame(movie, time: -1)
        XCTAssertEqual(representative, [240, 320])
        let smaller = try await frame(movie, ["width": .integer(120), "height": .integer(120)])
        XCTAssertEqual(smaller, [90, 120])
        let larger = try await frame(movie, ["width": .integer(1000), "height": .integer(1000)])
        XCTAssertEqual(larger, [750, 1000])
        // The application's store names files without an extension.
        let bare = directory.appendingPathComponent("5368709120")
        try FileManager.default.copyItem(at: movie, to: bare)
        let stored = try await frame(bare)
        XCTAssertEqual(stored, [240, 320])
        let sound = directory.appendingPathComponent("sound.wav")
        try AyuTestMedia.wave().write(to: sound)
        let silent = try await frame(sound)
        XCTAssertNil(silent)
        let text = directory.appendingPathComponent("note.mp4")
        try Data("not a movie".utf8).write(to: text)
        let output = directory.appendingPathComponent("refused.png")
        try Data().write(to: output)
        let refused = await self.code(bridge, ["path": .string(text.path), "time_us": .integer(0), "option": .integer(2), "output": .string(output.path)])
        XCTAssertEqual(refused, "INVALID_ARGUMENTS")
    }

    @MainActor func testTheApplicationProviderDeclaresTheFrameOperation() {
        let provider = AyuPluginMenuHostProvider(application: AyuPluginApplicationBridge(), menus: AyuPluginMenuBridge(), telegram: AyuPluginTelegramBridge(),
                                                 speech: AyuPluginSpeechBridge(), frames: AyuPluginMediaFrameBridge(reader: { _, _ in nil }))
        XCTAssertTrue(provider.capabilities.contains("media.frame"))
    }
}
