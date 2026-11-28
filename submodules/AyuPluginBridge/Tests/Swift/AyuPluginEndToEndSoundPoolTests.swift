import Foundation
import XCTest
@testable import AyuPluginBridge

/// `android.media.SoundPool` used by a synthetic plugin through the real interpreter, the real SDK
/// and the system's decoder and engine, on 0.3 s of silence the plugin writes itself.
@MainActor
final class AyuPluginEndToEndSoundPoolTests: XCTestCase {
    private static let plugin = AyuEndToEnd.recorder + #"""

    import os
    import struct
    import tempfile

    from base_plugin import BasePlugin
    from java import jclass

    SPBuilder = jclass("android.media.SoundPool$Builder")
    AABuilder = jclass("android.media.AudioAttributes$Builder")
    AAttr = jclass("android.media.AudioAttributes")


    class Plugin(BasePlugin, Recorder):
        def on_plugin_load(self):
            directory = tempfile.mkdtemp(prefix="ayu-e2e-pool-")
            frames, rate = 2400, 8000
            sound = os.path.join(directory, "note.wav")
            with open(sound, "wb") as stream:
                stream.write(b"RIFF" + struct.pack("<I", 36 + frames * 2) + b"WAVEfmt " + struct.pack("<IHHIIHH", 16, 1, 1, rate, rate * 2, 2, 16)
                             + b"data" + struct.pack("<I", frames * 2) + bytes(frames * 2))
            noise = os.path.join(directory, "noise.wav")
            with open(noise, "wb") as stream:
                stream.write(b"this is not audio")

            def playing():
                attributes = AABuilder().setUsage(AAttr.USAGE_MEDIA).setContentType(AAttr.CONTENT_TYPE_MUSIC).build()
                pool = SPBuilder().setMaxStreams(2).setAudioAttributes(attributes).build()
                ids = [pool.load(sound, 1), pool.load(noise, 1), pool.load(sound + ".missing", 1), pool.load(sound, 1)]
                # Two streams: the third sound is as important as the others and takes the oldest.
                streams = [pool.play(ids[0], 0.0, 0.0, 1, -1, 1.0), pool.play(ids[3], 0.0, 0.0, 1, -1, 0.9985),
                           pool.play(ids[0], 0.0, 0.0, 1, 0, 2.0), pool.play(ids[0], 0.0, 0.0, 0, 0, 1.0), pool.play(ids[1], 0.0, 0.0, 1, 0, 1.0)]
                pool.setVolume(streams[1], 0.0, 0.0)
                pool.setRate(streams[2], 0.5)
                pool.autoPause()
                pool.autoResume()
                pool.stop(streams[2])
                result = [ids, streams, pool.unload(ids[0]), pool.unload(ids[0]), pool.play(ids[0], 0.0, 0.0, 1, 0, 1.0)]
                pool.release()
                return result + [pool.load(sound, 1), pool.play(ids[3], 0.0, 0.0, 1, 0, 1.0)]
            self.record("playing", playing)
    """#

    func testAPluginLoadsAndPlaysShortSounds() async throws {
        let stack = try AyuEndToEnd.shared()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_sound_pool", Self.plugin))
        let stored = stack.stored(id, "playing")
        AyuPluginSoundPoolBridge.shared.settle()
        await stack.remove(id)
        // The file that is not audio keeps its id, the missing one has none.
        XCTAssertEqual(stored.array?.first, .array([.integer(1), .integer(2), .integer(0), .integer(3)]), "\(stored)")
        // Without an output every stream ends at once, so which ones are refused depends on timing.
        try XCTSkipIf(!AyuPluginSoundPoolTests.hasOutput(), "This machine has no audio output to play to")
        XCTAssertEqual(stored, .array([
            .array([.integer(1), .integer(2), .integer(0), .integer(3)]),
            .array([.integer(1), .integer(2), .integer(3), .integer(0), .integer(0)]),
            .bool(true), .bool(false), .integer(0), .integer(0), .integer(0)]))
    }
}
