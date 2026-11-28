import Foundation
import XCTest
@testable import AyuPluginBridge

/// `android.media.MediaExtractor`, `MediaFormat` and `MediaMetadataRetriever` used by a synthetic
/// plugin through the real interpreter, the real SDK and the system's reader, on 0.3 s of silence the
/// plugin writes itself and an H.264 movie the test encodes.
@MainActor
final class AyuPluginEndToEndMediaExtractorTests: XCTestCase {
    private static func plugin(movie: String) -> String {
        let body = #"""

        import os
        import struct
        import tempfile

        from android.media import MediaFormat, MediaMetadataRetriever
        from base_plugin import BasePlugin
        from client_utils import run_on_queue
        from java import jclass

        MOVIE = "@MOVIE@"

        KEYS = ("mime", "track-id", "width", "height", "rotation-degrees", "durationUs", "frame-rate", "sample-rate", "channel-count",
                "profile", "level", "max-input-size", "color-range")


        def read(fmt, key):
            # A plugin that does not know the type of a key tries the getters in turn.
            if not fmt.containsKey(key):
                return None
            for getter in (fmt.getString, fmt.getInteger, fmt.getLong, fmt.getFloat):
                try:
                    return getter(key)
                except Exception:
                    pass
            return "unreadable"


        def tracks(path):
            extractor = jclass("android.media.MediaExtractor")()
            try:
                extractor.setDataSource(path)
                rows = []
                for index in range(extractor.getTrackCount()):
                    fmt = extractor.getTrackFormat(index)
                    row = {key: read(fmt, key) for key in KEYS}
                    rows.append({key: value for key, value in row.items() if value is not None})
                return rows
            finally:
                extractor.release()


        def retrieve(path):
            retriever = MediaMetadataRetriever()
            try:
                retriever.setDataSource(path)
                names = ("MIMETYPE", "DURATION", "NUM_TRACKS", "HAS_VIDEO", "HAS_AUDIO", "VIDEO_WIDTH", "VIDEO_HEIGHT", "VIDEO_ROTATION",
                         "TITLE", "LOCATION", "DATE", "BITRATE")
                return {name: retriever.extractMetadata(getattr(MediaMetadataRetriever, "METADATA_KEY_" + name)) for name in names}
            finally:
                retriever.release()


        class Plugin(BasePlugin, Recorder):
            def on_plugin_load(self):
                directory = tempfile.mkdtemp(prefix="ayu-e2e-extractor-")
                frames, rate = 2400, 8000
                sound = os.path.join(directory, "silence.wav")
                with open(sound, "wb") as stream:
                    stream.write(b"RIFF" + struct.pack("<I", 36 + frames * 2) + b"WAVEfmt " + struct.pack("<IHHIIHH", 16, 1, 1, rate, rate * 2, 2, 16)
                                 + b"data" + struct.pack("<I", frames * 2) + bytes(frames * 2))
                notes = os.path.join(directory, "notes.txt")
                with open(notes, "wb") as stream:
                    stream.write(b"this is not media")
                self.record("sound", tracks, sound)
                self.record("notes", tracks, notes)
                self.record("missing", tracks, sound + ".missing")
                self.record("made", lambda: str(MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, 640, 360)))
                if MOVIE:
                    self.record("movie", tracks, MOVIE)
                    self.record("retrieved", retrieve, MOVIE)
                # Off the load, as a plugin reads a file it was just asked about.
                run_on_queue(lambda: self.record("queued", retrieve, MOVIE or sound))
        """#
        return AyuEndToEnd.recorder + body.replacingOccurrences(of: "@MOVIE@", with: movie)
    }

    func testAPluginReadsTheTracksOfASoundFileAndOfAMovie() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AyuPluginEndToEndMediaExtractorTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let movie = directory.appendingPathComponent("turned.mp4")
        let encoded = await AyuTestMedia.writeMovie(to: movie)

        let stack = try AyuEndToEnd.shared()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_media_extractor", Self.plugin(movie: encoded ? movie.path : "")))
        let queued = await stack.waitForStored(id, "queued")
        let stored = stack.stored(id)
        await stack.remove(id)
        XCTAssertEqual(stored["sound"], .array([.object(["mime": .string("audio/raw"), "durationUs": .integer(300_000), "sample-rate": .integer(8_000),
                                                         "channel-count": .integer(1)])]))
        XCTAssertEqual(stored["notes"], .string("!IOException: java.io.IOException: Failed to instantiate extractor."))
        XCTAssertEqual(stored["missing"], .string("!IOException: java.io.IOException: Failed to instantiate extractor."))
        XCTAssertEqual(stored["made"], .string("{mime=video/avc, width=640, height=360}"))

        try XCTSkipUnless(encoded, "This machine cannot encode an H.264 movie")
        XCTAssertEqual(queued, stored["retrieved"])
        let track = try XCTUnwrap(stored["movie"]?.array?.first?.object, "\(stored["movie"] ?? .null)")
        XCTAssertEqual(stored["movie"]?.array?.count, 1)
        XCTAssertEqual(track["mime"], .string("video/avc"))
        XCTAssertEqual(track["width"], .integer(320))
        XCTAssertEqual(track["height"], .integer(240))
        XCTAssertEqual(track["rotation-degrees"], .integer(90))
        XCTAssertEqual(track["durationUs"], .integer(500_000))
        XCTAssertEqual(track["frame-rate"], .integer(30))
        XCTAssertNotNil(track["track-id"]?.integer)
        // What the system does not state is absent, not invented.
        for key in ["profile", "level", "max-input-size", "color-range", "sample-rate", "channel-count"] { XCTAssertNil(track[key], key) }

        let retrieved = try XCTUnwrap(stored["retrieved"]?.object, "\(stored["retrieved"] ?? .null)")
        XCTAssertEqual(retrieved["MIMETYPE"], .string("video/mp4"))
        XCTAssertEqual(retrieved["DURATION"], .string("500"))
        XCTAssertEqual(retrieved["NUM_TRACKS"], .string("1"))
        XCTAssertEqual(retrieved["HAS_VIDEO"], .string("yes"))
        XCTAssertEqual(retrieved["HAS_AUDIO"], .null)
        XCTAssertEqual(retrieved["VIDEO_WIDTH"], .string("320"))
        XCTAssertEqual(retrieved["VIDEO_HEIGHT"], .string("240"))
        XCTAssertEqual(retrieved["VIDEO_ROTATION"], .string("90"))
        XCTAssertEqual(retrieved["TITLE"], .null)
        XCTAssertEqual(retrieved["LOCATION"], .null)
        // Written a moment ago: the movie header's creation time in Android's format, UTC.
        let date = try XCTUnwrap(retrieved["DATE"]?.string)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(identifier: "UTC"); formatter.dateFormat = "yyyyMMdd'T'HHmmss'.000Z'"
        let created = try XCTUnwrap(formatter.date(from: date), date)
        XCTAssertLessThan(abs(created.timeIntervalSinceNow), 600, date)
        // The size of the file over half a second.
        let size = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: movie.path)[.size] as? Int)
        XCTAssertEqual(retrieved["BITRATE"], .string(String(size * 16)))
    }
}
