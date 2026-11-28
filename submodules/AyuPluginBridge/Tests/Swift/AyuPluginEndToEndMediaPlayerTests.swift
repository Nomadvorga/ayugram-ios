import Foundation
import XCTest
@testable import AyuPluginBridge

/// `android.media.MediaPlayer` used by a synthetic plugin through the real interpreter, the real
/// SDK and the system's player, on 0.3 s of silence the plugin writes itself.
@MainActor
final class AyuPluginEndToEndMediaPlayerTests: XCTestCase {
    private static let plugin = AyuEndToEnd.recorder + #"""

    import os
    import struct
    import tempfile

    from android.media import AudioAttributes, MediaPlayer
    from base_plugin import BasePlugin
    from java import dynamic_proxy


    class Prepared(dynamic_proxy(MediaPlayer.OnPreparedListener)):
        def __init__(self, plugin):
            super().__init__()
            self.plugin = plugin

        def onPrepared(self, mp):
            self.plugin.set_setting("prepared", [mp.getDuration(), mp.isPlaying()])
            mp.start()


    class Completed(dynamic_proxy(MediaPlayer.OnCompletionListener)):
        def __init__(self, plugin, key):
            super().__init__()
            self.plugin, self.key = plugin, key

        def onCompletion(self, mp):
            self.plugin.set_setting(self.key, [mp.isPlaying(), mp.getCurrentPosition()])
            mp.release()


    class Failed(dynamic_proxy(MediaPlayer.OnErrorListener)):
        def __init__(self, plugin):
            super().__init__()
            self.plugin = plugin

        def onError(self, mp, what, extra):
            self.plugin.set_setting("failed", [what, extra in (0, -1004, -1010)])
            mp.release()
            return True


    class Plugin(BasePlugin, Recorder):
        def on_plugin_load(self):
            directory = tempfile.mkdtemp(prefix="ayu-e2e-player-")
            frames, rate = 2400, 8000
            sound = os.path.join(directory, "silence.wav")
            with open(sound, "wb") as stream:
                stream.write(b"RIFF" + struct.pack("<I", 36 + frames * 2) + b"WAVEfmt " + struct.pack("<IHHIIHH", 16, 1, 1, rate, rate * 2, 2, 16)
                             + b"data" + struct.pack("<I", frames * 2) + bytes(frames * 2))
            noise = os.path.join(directory, "noise.mp3")
            with open(noise, "wb") as stream:
                stream.write(b"this is not audio")

            def blocking():
                player = MediaPlayer()
                player.setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).build())
                player.setVolume(0, 0)
                player.setDataSource(sound)
                player.prepare()
                player.setOnCompletionListener(Completed(self, "completed"))
                before = [player.getDuration(), player.isPlaying(), player.getCurrentPosition()]
                player.start()
                return before + [player.isPlaying()]
            self.record("blocking", blocking)

            def unplayable():
                player = MediaPlayer()
                player.setDataSource(noise)
                player.prepare()
            self.record("unplayable", unplayable)

            def asynchronous():
                player = MediaPlayer()
                player.setVolume(0, 0)
                player.setDataSource(sound)
                player.setOnPreparedListener(Prepared(self))
                player.setOnCompletionListener(Completed(self, "completed_async"))
                player.prepareAsync()
                return player.isPlaying()
            self.record("asynchronous", asynchronous)

            def failing():
                player = MediaPlayer()
                player.setDataSource(noise)
                player.setOnErrorListener(Failed(self))
                player.prepareAsync()
            self.record("failing", failing)
    """#

    func testAPluginPlaysAFileToItsEndAndHearsOfAnUnplayableOne() async throws {
        let stack = try AyuEndToEnd.shared()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_media_player", Self.plugin))
        XCTAssertEqual(stack.stored(id, "blocking"), .array([.integer(300), .bool(false), .integer(0), .bool(true)]))
        XCTAssertEqual(stack.stored(id, "unplayable"), .string("!IOException: java.io.IOException: Prepare failed.: status=0x1"))
        XCTAssertEqual(stack.stored(id, "asynchronous"), .bool(false))
        XCTAssertEqual(stack.stored(id, "failing"), .null)

        let prepared = await stack.waitForStored(id, "prepared")
        XCTAssertEqual(prepared, .array([.integer(300), .bool(false)]))
        let failed = await stack.waitForStored(id, "failed")
        XCTAssertEqual(failed, .array([.integer(1), .bool(true)]))
        let completed = await stack.waitForStored(id, "completed")
        let completedAsync = await stack.waitForStored(id, "completed_async")
        await stack.remove(id)
        try XCTSkipIf(completed == .null && completedAsync == .null, "This machine has no audio output to play to")
        XCTAssertEqual(completed, .array([.bool(false), .integer(300)]))
        XCTAssertEqual(completedAsync, .array([.bool(false), .integer(300)]))
    }
}
