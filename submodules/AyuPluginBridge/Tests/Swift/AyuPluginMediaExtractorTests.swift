import AVFoundation
import Foundation
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// Media files the tests write themselves.
enum AyuTestMedia {
    static let movieFrames = 15

    /// 0.3 s of silence: 16-bit mono at 8 kHz.
    static func wave() -> Data {
        let frames = 2_400, rate: UInt32 = 8_000
        var wave = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { wave.append(contentsOf: $0) } }
        append(UInt32(36 + frames * 2)); wave.append(Data("WAVEfmt ".utf8))
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1)); append(rate); append(rate * 2); append(UInt16(2)); append(UInt16(16))
        wave.append(Data("data".utf8)); append(UInt32(frames * 2)); wave.append(Data(count: frames * 2))
        return wave
    }

    /// Half a second of H.264, 320 x 240 at 30 frames a second, displayed a quarter turn clockwise.
    /// False when this machine cannot encode one.
    static func writeMovie(to url: URL) async -> Bool {
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return false }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240])
        input.expectsMediaDataInRealTime = false
        input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 240])
        guard writer.canAdd(input) else { return false }
        writer.add(input)
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<Self.movieFrames {
            var waited = 0
            while !input.isReadyForMoreMediaData, waited < 1_000 { try? await Task.sleep(nanoseconds: 2_000_000); waited += 1 }
            var created: CVPixelBuffer?
            CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary, &created)
            guard let buffer = created, input.isReadyForMoreMediaData else { writer.cancelWriting(); return false }
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), Int32(frame * 16 & 0xFF), CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)) else { writer.cancelWriting(); return false }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(Self.movieFrames), timescale: 30))
        await writer.finishWriting()
        return writer.status == .completed
    }
}

/// `media.describe` with a stand-in reader, and the system's reader on files written here.
final class AyuPluginMediaExtractorTests: XCTestCase {
    private static let video = AyuPluginMediaTrack(id: 1, codec: "avc1", duration: 2_002_000, language: "und", bitrate: 1_250_000, width: 1920, height: 1080,
                                                   rotation: 90, frameRate: 29.97)
    private static let audio = AyuPluginMediaTrack(id: 2, codec: "aac ", duration: 2_043_000, language: "eng", bitrate: 128_000, sampleRate: 44_100, channels: 2)

    private func directory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AyuPluginMediaExtractorTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func file(_ name: String = "clip.mp4", _ data: Data = Data([0, 0, 0, 24])) throws -> String {
        let url = try self.directory().appendingPathComponent(name)
        try data.write(to: url)
        return url.path
    }

    /// One call as the host worker makes it.
    private func describe(_ bridge: AyuPluginMediaExtractorBridge, _ arguments: [String: AyuBridgeValue], operation: String = "media.describe") async throws -> AyuBridgeValue {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let prepared = try bridge.prepareCall(pluginID: "alpha", operation: operation, arguments: arguments)
                    guard case let .value(value) = prepared.result else { throw AyuBridgeFailure("invalid_state", "Expected a value") }
                    prepared.commit(value)
                    continuation.resume(returning: value)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func failure(_ bridge: AyuPluginMediaExtractorBridge, _ arguments: [String: AyuBridgeValue], operation: String = "media.describe") async -> String? {
        do { _ = try await self.describe(bridge, arguments, operation: operation); return nil } catch let error as AyuBridgeFailure { return error.code } catch { return "\(error)" }
    }

    func testTracksAreAnsweredFieldByFieldAndAnUnstatedOneIsNull() async throws {
        let asked = AyuTestBox<[URL]>([])
        let bridge = AyuPluginMediaExtractorBridge(environment: .init(describe: { url in
            asked.update { $0.append(url) }
            return [Self.video, Self.audio, AyuPluginMediaTrack(id: 3, codec: nil, duration: 0)]
        }))
        XCTAssertEqual(bridge.capabilities, ["media.describe"])
        let path = try self.file()
        let described = try await self.describe(bridge, ["path": .string(path)])
        XCTAssertEqual(asked.value.map(\.path), [path])
        let tracks = try XCTUnwrap(described["tracks"].array)
        XCTAssertEqual(described.object?.count, 1)
        XCTAssertEqual(tracks.count, 3)
        XCTAssertEqual(tracks[0], .object(["id": .integer(1), "codec": .string("avc1"), "duration": .integer(2_002_000), "language": .string("und"),
            "bitrate": .integer(1_250_000), "width": .integer(1920), "height": .integer(1080), "rotation": .integer(90), "frame_rate": .number(29.97),
            "sample_rate": .null, "channels": .null]))
        XCTAssertEqual(tracks[1], .object(["id": .integer(2), "codec": .string("aac "), "duration": .integer(2_043_000), "language": .string("eng"),
            "bitrate": .integer(128_000), "width": .null, "height": .null, "rotation": .null, "frame_rate": .null,
            "sample_rate": .integer(44_100), "channels": .integer(2)]))
        XCTAssertEqual(tracks[2], .object(["id": .integer(3), "codec": .null, "duration": .integer(0), "language": .null, "bitrate": .null, "width": .null,
            "height": .null, "rotation": .null, "frame_rate": .null, "sample_rate": .null, "channels": .null]))
    }

    func testPathsArgumentsAndWhatTheReaderAnswersAreChecked() async throws {
        let answer = AyuTestBox<[AyuPluginMediaTrack]?>([Self.video])
        let asked = AyuTestBox(0)
        let bridge = AyuPluginMediaExtractorBridge(environment: .init(describe: { _ in
            asked.update { $0 += 1 }
            guard let tracks = answer.value else { throw AyuBridgeFailure("io_error", "unreadable") }
            return tracks
        }))
        let path = try self.file()
        // Only an existing regular file named by a bounded absolute path reaches the reader.
        let folder = try self.directory().path
        let long = "/" + String(repeating: "a", count: AyuPluginMediaExtractorBridge.maximumPathBytes)
        for bad in ["clip.mp4", "", path + ".missing", folder, long, path + "\u{0}", "file://" + path, "https://example.org/clip.mp4"] {
            let refused = await self.failure(bridge, ["path": .string(bad)])
            XCTAssertEqual(refused, "INVALID_ARGUMENTS", bad)
        }
        for arguments: [String: AyuBridgeValue] in [[:], ["path": .integer(1)], ["path": .string(path), "extra": .null], ["source": .string(path)]] {
            let refused = await self.failure(bridge, arguments)
            XCTAssertEqual(refused, "INVALID_ARGUMENTS")
        }
        XCTAssertEqual(asked.value, 0)
        let other = await self.failure(bridge, ["path": .string(path)], operation: "media.extract")
        XCTAssertEqual(other, "UNSUPPORTED_API")

        // A file the reader refuses, and one without tracks, are not media.
        answer.value = nil
        var refused = await self.failure(bridge, ["path": .string(path)])
        XCTAssertEqual(refused, "INVALID_ARGUMENTS")
        answer.value = []
        refused = await self.failure(bridge, ["path": .string(path)])
        XCTAssertEqual(refused, "INVALID_ARGUMENTS")
        answer.value = Array(repeating: Self.audio, count: AyuPluginMediaExtractorBridge.maximumTracks + 1)
        refused = await self.failure(bridge, ["path": .string(path)])
        XCTAssertEqual(refused, "RESOURCE_LIMIT")
        answer.value = Array(repeating: Self.audio, count: AyuPluginMediaExtractorBridge.maximumTracks)
        refused = await self.failure(bridge, ["path": .string(path)])
        XCTAssertNil(refused)

        // A track outside the contract is never passed on.
        var garbled: [AyuPluginMediaTrack] = []
        for change: (inout AyuPluginMediaTrack) -> Void in [{ $0.codec = "avc" }, { $0.codec = "av\u{e9}1" }, { $0.duration = -1 }, { $0.id = -1 }, { $0.rotation = 45 },
                                                            { $0.width = 0 }, { $0.bitrate = Int64(Int32.max) + 1 }, { $0.frameRate = .infinity }, { $0.frameRate = 0 },
                                                            { $0.language = "" }, { $0.language = "en g" }, { $0.channels = 0 }] {
            var track = Self.video
            change(&track)
            garbled.append(track)
        }
        for track in garbled {
            answer.value = [Self.video, track]
            let refused = await self.failure(bridge, ["path": .string(path)])
            XCTAssertEqual(refused, "IO_ERROR", "\(track)")
        }
    }

    func testTheQuarterTurnsAndriodRecognizesAreReadFromTheMatrix() {
        XCTAssertEqual(AyuPluginSystemMediaReader.rotation(.identity), 0)
        XCTAssertEqual(AyuPluginSystemMediaReader.rotation(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 240, ty: 0)), 90)
        XCTAssertEqual(AyuPluginSystemMediaReader.rotation(CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 320, ty: 240)), 180)
        XCTAssertEqual(AyuPluginSystemMediaReader.rotation(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 320)), 270)
        // A mirror or a scale is no quarter turn; Android counts it as upright.
        XCTAssertEqual(AyuPluginSystemMediaReader.rotation(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 0, ty: 0)), 0)
        XCTAssertEqual(AyuPluginSystemMediaReader.rotation(CGAffineTransform(a: 0, b: 2, c: -2, d: 0, tx: 0, ty: 0)), 0)
        XCTAssertEqual(AyuPluginSystemMediaReader.fourCharacters(0x61766331), "avc1")
        XCTAssertEqual(AyuPluginSystemMediaReader.fourCharacters(0x61616320), "aac ")
        XCTAssertNil(AyuPluginSystemMediaReader.fourCharacters(0xA978797A))
        XCTAssertNil(AyuPluginSystemMediaReader.fourCharacters(0))
    }

    /// The system's own reader on real files: 0.3 s of silence and a file that is not media.
    func testTheSystemReaderDescribesASoundFileAndRefusesOtherFiles() async throws {
        let sound = try self.file("silence.wav", AyuTestMedia.wave())
        let tracks = try AyuPluginMediaExtractorBridge.Environment.system.describe(URL(fileURLWithPath: sound))
        XCTAssertEqual(tracks.count, 1)
        let track = try XCTUnwrap(tracks.first)
        XCTAssertEqual(track.codec, "lpcm")
        XCTAssertEqual(track.duration, 300_000)
        XCTAssertEqual(track.sampleRate, 8_000)
        XCTAssertEqual(track.channels, 1)
        XCTAssertNil(track.width); XCTAssertNil(track.height); XCTAssertNil(track.rotation); XCTAssertNil(track.frameRate)

        XCTAssertThrowsError(try AyuPluginMediaExtractorBridge.Environment.system.describe(URL(fileURLWithPath: try self.file("notes.mp4", Data("not media at all".utf8)))))
        let bridge = AyuPluginMediaExtractorBridge()
        let refused = await self.failure(bridge, ["path": .string(try self.file("notes.txt", Data("plain text".utf8)))])
        XCTAssertEqual(refused, "INVALID_ARGUMENTS")
        let described = try await self.describe(bridge, ["path": .string(sound)])
        let answered = try XCTUnwrap(described["tracks"].array?.first)
        XCTAssertEqual(answered["codec"], .string("lpcm"))
        XCTAssertEqual(answered["duration"], .integer(300_000))
        XCTAssertEqual(answered["sample_rate"], .integer(8_000))
        XCTAssertEqual(answered["channels"], .integer(1))
        XCTAssertEqual(answered["width"], .null)
    }

    /// The application's media store names files without an extension, and a download may carry any name.
    func testAFileIsReadByWhatItHoldsNotByItsName() async throws {
        XCTAssertEqual(AyuPluginSystemMediaReader.kind(of: URL(fileURLWithPath: try self.file("a", AyuTestMedia.wave())))?.first, "wav")
        XCTAssertEqual(AyuPluginSystemMediaReader.kind(of: URL(fileURLWithPath: try self.file("b", Data([0, 0, 0, 24]) + Data("ftypisom".utf8) + Data(count: 16))))?.first, "mp4")
        XCTAssertEqual(AyuPluginSystemMediaReader.kind(of: URL(fileURLWithPath: try self.file("c", Data([0, 0, 0, 20]) + Data("ftypqt  ".utf8) + Data(count: 8))))?.first, "mov")
        XCTAssertEqual(AyuPluginSystemMediaReader.kind(of: URL(fileURLWithPath: try self.file("d", Data([0xFF, 0xFB, 0x90, 0]))))?.first, "mp3")
        XCTAssertEqual(AyuPluginSystemMediaReader.kind(of: URL(fileURLWithPath: try self.file("e", Data([0xFF, 0xF1, 0x50, 0x80]))))?.first, "aac")
        let tagged = Data("ID3".utf8) + Data([4, 0, 0, 0, 0, 0, 6]) + Data(count: 6)
        XCTAssertEqual(AyuPluginSystemMediaReader.kind(of: URL(fileURLWithPath: try self.file("f", tagged + Data([0xFF, 0xFB, 0x90, 0]))))?.first, "mp3")
        XCTAssertEqual(AyuPluginSystemMediaReader.kind(of: URL(fileURLWithPath: try self.file("g", tagged + Data("fLaC".utf8))))?.first, "flac")
        XCTAssertNil(AyuPluginSystemMediaReader.kind(of: URL(fileURLWithPath: try self.file("h", Data("plain text".utf8)))))
        XCTAssertNil(AyuPluginSystemMediaReader.kind(of: URL(fileURLWithPath: try self.file("i", Data()))))

        let system = AyuPluginMediaExtractorBridge.Environment.system
        for name in ["5f2a9c1e77", "silence.jpg", "silence.mp4"] {
            let tracks = try system.describe(URL(fileURLWithPath: try self.file(name, AyuTestMedia.wave())))
            XCTAssertEqual(tracks.map(\.codec), ["lpcm"], name)
            XCTAssertEqual(tracks.first?.duration, 300_000, name)
        }
        let movie = try self.directory().appendingPathComponent("turned.mp4")
        let written = await AyuTestMedia.writeMovie(to: movie)
        try XCTSkipUnless(written, "This machine cannot encode an H.264 movie")
        let stored = movie.deletingLastPathComponent().appendingPathComponent("7c0d41aa93")
        try FileManager.default.moveItem(at: movie, to: stored)
        let tracks = try system.describe(stored)
        XCTAssertEqual(tracks.map(\.codec), ["avc1"])
        XCTAssertEqual(tracks.first?.rotation, 90)
    }

    /// The system's own reader on a real H.264 movie the test encodes.
    func testTheSystemReaderDescribesAnEncodedMovie() async throws {
        let url = try self.directory().appendingPathComponent("turned.mp4")
        let written = await AyuTestMedia.writeMovie(to: url)
        try XCTSkipUnless(written, "This machine cannot encode an H.264 movie")
        let tracks = try AyuPluginMediaExtractorBridge.Environment.system.describe(url)
        XCTAssertEqual(tracks.count, 1)
        let track = try XCTUnwrap(tracks.first)
        XCTAssertEqual(track.codec, "avc1")
        XCTAssertEqual(track.width, 320)
        XCTAssertEqual(track.height, 240)
        XCTAssertEqual(track.rotation, 90)
        XCTAssertEqual(track.duration, 500_000)
        XCTAssertEqual(try XCTUnwrap(track.frameRate), 30, accuracy: 0.5)
        XCTAssertGreaterThan(try XCTUnwrap(track.bitrate), 0)
        XCTAssertGreaterThan(track.id, 0)
        XCTAssertNil(track.sampleRate); XCTAssertNil(track.channels)
        let described = try await self.describe(AyuPluginMediaExtractorBridge(), ["path": .string(url.path)])
        XCTAssertEqual(described["tracks"].array?.first?["rotation"], .integer(90))
    }

    @MainActor func testTheApplicationProviderDeclaresAndRoutesTheDescription() async throws {
        let extractors = AyuPluginMediaExtractorBridge(environment: .init(describe: { _ in [Self.audio] }))
        let provider = AyuPluginMenuHostProvider(application: AyuPluginApplicationBridge(), menus: AyuPluginMenuBridge(), telegram: AyuPluginTelegramBridge(),
                                                 speech: AyuPluginSpeechBridge(), extractors: extractors)
        XCTAssertTrue(provider.capabilities.contains("media.describe"))
        let host = AyuPluginNativeHost(defaults: UserDefaults(suiteName: "AyuPluginMediaExtractorTests." + UUID().uuidString)!,
                                       provider: provider, trustedOwner: { "alpha" }, callback: { _, _, _ in })
        func dispatch(_ operation: String, _ arguments: [String: AyuBridgeValue]) async throws -> AyuBridgeValue {
            let request = AyuBridgeValue.object(["version": .integer(1), "id": .string("1"), "plugin_id": .string("alpha"),
                "operation": .string(operation), "arguments": .object(arguments)])
            let text = String(data: try JSONEncoder().encode(request), encoding: .utf8)!
            let response: String = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: host.dispatch(text, owner: "alpha")) }
            }
            return try JSONDecoder().decode(AyuBridgeValue.self, from: Data(response.utf8))
        }
        let authorized = try await dispatch("plugin.authorize", ["metadata": .object(["id": .string("alpha")]), "classes": .array([]),
            "requirements": .array([]), "imports": .array([])])
        XCTAssertEqual(authorized["result"], .bool(true))
        let activated = try await dispatch("plugin.activate", ["metadata": .object(["id": .string("alpha")]), "generation": .string("g1")])
        XCTAssertEqual(activated["error"], .null)
        let described = try await dispatch("media.describe", ["path": .string(try self.file())])
        XCTAssertEqual(described["error"], .null)
        XCTAssertEqual(described["result"]["tracks"].array?.first?["codec"], .string("aac "))
        let refused = try await dispatch("media.describe", ["path": .string("relative.mp4")])
        XCTAssertEqual(refused["error"]["code"], .string("INVALID_ARGUMENTS"))
    }
}
