"""``android.media.MediaPlayer`` against a synthetic host: Android's state machine over ``media.player.*``."""
import json
import os
import re
import tempfile
import unittest
from pathlib import Path

import test_bridge as harness
import ayu_bridge as bridge
import _ayu_javalib as javalib
from _ayu_javalib import android_media as media
from _ayu_javalib import java_io
from _ayu_javalib.java_lang import IllegalArgumentException, IllegalStateException

PLAYER = "android.media.MediaPlayer"
OPERATIONS = list(media.PLAYER_OPERATIONS)
STREAM = "https://radio.example/stream.mp3"


class PlayerCase(unittest.TestCase):
    load = harness.BridgeTests.load
    tearDown = harness.BridgeTests.tearDown

    def setUp(self):
        harness.BridgeTests.setUp(self)
        self.host.capabilities["operations"] += OPERATIONS
        self.calls, self.duration, self.position, self.failure = [], 61_000, 0, None
        perform = self.host.perform

        def answering(request):
            operation, arguments = request["operation"], request["arguments"]
            if operation not in OPERATIONS:
                return perform(request)
            self.calls.append((operation.rpartition(".")[2], arguments))
            if operation == "media.player.prepare":
                self.events = arguments["events"]["$callback"]
                if self.failure:
                    raise bridge.BridgeError(self.failure, "synthetic")
                return {"duration": self.duration if arguments["wait"] else None}
            return self.position if operation == "media.player.position" else None
        self.host.perform = answering
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.file = os.path.join(self.directory.name, "sound one.mp3")
        with open(self.file, "wb") as stream:
            stream.write(b"ID3")

    def event(self, scope, *arguments):
        """Delivers one player event as the host does, through the callback of the last ``prepare``."""
        bridge.invoke_callback_json(json.dumps({"version": 1, "plugin_id": scope.plugin_id, "arguments": list(arguments),
                                                "callback_id": self.events}))

    def names(self):
        names = [name for name, _ in self.calls]
        self.calls.clear()
        return names

    def listeners(self, cls, seen, handled=True):
        class Prepared(cls.OnPreparedListener):
            def onPrepared(self, mp):
                seen.append(("prepared", mp.getDuration()))

        class Completed(cls.OnCompletionListener):
            def onCompletion(self, mp):
                seen.append(("completed", mp.isPlaying()))

        class Failed(cls.OnErrorListener):
            def onError(self, mp, what, extra):
                seen.append(("error", what, extra))
                return handled
        return Prepared(), Completed(), Failed()


class MediaPlayerTests(PlayerCase):
    def test_a_stream_is_prepared_asynchronously_and_reports_through_its_listeners(self):
        scope = self.load()
        seen = []
        with bridge.runtime.context(scope):
            cls = javalib.local_class(PLAYER, bridge.runtime.capabilities["operations"])
            self.assertIs(cls, media.MediaPlayer)
            player = cls()
            attributes = media.AudioAttributes.Builder().setContentType(media.AudioAttributes.CONTENT_TYPE_MUSIC) \
                .setUsage(media.AudioAttributes.USAGE_MEDIA).build()
            self.assertEqual((attributes.getUsage(), attributes.getContentType()), (1, 2))
            player.setAudioAttributes(attributes)
            player.setVolume(0.5, 2)
            player.setDataSource(STREAM)
            prepared, completed, failed = self.listeners(cls, seen)
            player.setOnPreparedListener(prepared)
            player.setOnCompletionListener(completed)
            player.setOnErrorListener(failed)
            # Nothing reaches the host before the player is prepared.
            self.assertEqual(self.calls, [])
            with self.assertRaises(bridge.UnsupportedAPI):
                player.prepare()                    # would block on the network
            player.prepareAsync()
            call = self.calls[0][1]
            self.assertEqual({key: value for key, value in call.items() if key != "events"}, {
                "player": 1, "source": STREAM, "wait": False, "serial": 1, "looping": False, "left": 0.5, "right": 1.0})
            for method in (player.start, player.pause, player.getDuration, player.prepareAsync, lambda: player.seekTo(5)):
                with self.assertRaises(IllegalStateException):
                    method()
            self.assertEqual((player.isPlaying(), player.getCurrentPosition()), (False, 0))
        self.event(scope, "prepared", 7, -1)                # a load this player no longer has
        self.assertEqual(seen, [])
        self.event(scope, "prepared", 1, -1)                # a live stream has no duration
        self.assertEqual(seen, [("prepared", -1)])
        with bridge.runtime.context(scope):
            player.start()
            player.start()
            self.position = 2500
            self.assertEqual((player.isPlaying(), player.getCurrentPosition()), (True, 2500))
            player.setLooping(True)
            player.pause()
            player.pause()
            self.assertEqual((player.isPlaying(), player.isLooping()), (False, True))
            player.seekTo(-5)
            player.start()
            self.assertEqual(self.names(), ["prepare", "start", "position", "configure", "pause", "seek", "start"])
        self.event(scope, "completed", 1)
        self.assertEqual(seen[1:], [("completed", False)])
        with bridge.runtime.context(scope):
            player.start()                                  # from the end: plays again
            self.assertTrue(player.isPlaying())
            player.stop()
            self.assertEqual(self.names(), ["start", "release"])
            player.stop()
            self.assertEqual(self.calls, [])
        self.event(scope, "completed", 1)                   # of the load that was stopped
        self.assertEqual(len(seen), 2)

    def test_a_file_is_prepared_at_once_and_an_unplayable_one_fails_as_on_android(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            player = media.MediaPlayer()
            with self.assertRaises(java_io.IOException):
                player.setDataSource(self.file + ".missing")
            for source in ("content://media/1", "relative.mp3", "rtsp://host/stream"):
                with self.assertRaises(bridge.UnsupportedAPI):
                    player.setDataSource(source)
            with self.assertRaises(IllegalArgumentException):
                player.setDataSource("")
            player.setDataSource("file://" + self.file.replace(" ", "%20"))
            with self.assertRaises(IllegalStateException):
                player.setDataSource(self.file)
            player.prepare()
            self.assertEqual((self.calls[0][1]["source"], self.calls[0][1]["wait"], player.getDuration()), (self.file, True, 61_000))
            player.start()
            player.reset()
            self.assertEqual((self.names(), player.isLooping()), (["prepare", "start", "release"], False))
            with self.assertRaises(IllegalStateException):
                player.prepare()
            player.setDataSource(self.file)
            self.failure = "INVALID_ARGUMENTS"
            with self.assertRaises(java_io.IOException):
                player.prepare()
            self.failure = "RESOURCE_LIMIT"
            with self.assertRaises(bridge.BridgeError):
                player.prepare()
            self.failure = None
            player.prepare()
            self.assertEqual(self.calls[-1][1]["serial"], 5)
            player.release()
            player.release()
            for method in (player.start, player.isPlaying, player.reset, player.getCurrentPosition, lambda: player.setLooping(True)):
                with self.assertRaises(IllegalStateException):
                    method()
            self.assertEqual(self.names()[-1], "release")
            # Each player has its own id on the host.
            other = media.MediaPlayer()
            other.setDataSource(self.file)
            other.prepare()
            self.assertEqual(self.calls[0][1]["player"], 2)

    def test_an_error_ends_playback_and_falls_back_to_the_completion_listener(self):
        scope = self.load()
        for handled, expected in ((True, [("error", 1, -1004)]), (False, [("error", 1, -1004), ("completed", False)])):
            seen = []
            with bridge.runtime.context(scope):
                player = media.MediaPlayer()
                player.setDataSource(STREAM)
                _, completed, failed = self.listeners(media.MediaPlayer, seen, handled)
                player.setOnCompletionListener(completed)
                player.setOnErrorListener(failed)
                player.prepareAsync()
            serial = self.calls[-1][1]["serial"]
            self.event(scope, "error", serial, 1, -1004)
            self.event(scope, "error", serial, 1, -1004)
            self.assertEqual(seen, expected)
            with bridge.runtime.context(scope):
                with self.assertRaises(IllegalStateException):
                    player.start()
                player.reset()
                # The host dropped the failed player itself.
                self.assertNotIn("release", self.names())
                player.release()

    def test_released_players_give_their_callback_back(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            before = len(scope.callbacks)
            for _ in range(3):
                player = media.MediaPlayer()
                player.setDataSource(STREAM)
                player.prepareAsync()
                self.assertEqual(len(scope.callbacks), before + 1)
                player.release()
            self.assertEqual(len(scope.callbacks), before)

    def test_create_prepares_a_file_and_answers_null_when_it_cannot(self):
        scope = self.load()

        class Uri:
            def __init__(self, text):
                self.text = text

            def toString(self):
                return self.text
        with bridge.runtime.context(scope):
            player = media.MediaPlayer.create(None, Uri("file://" + self.file.replace(" ", "%20")))
            self.assertEqual(player.getDuration(), 61_000)
            self.assertIsNone(media.MediaPlayer.create(None, Uri(self.file + ".missing")))
            with self.assertRaises(bridge.UnsupportedAPI):
                media.MediaPlayer.create(None, 0x7F0A0001)


class PlayerPreflightTests(PlayerCase):
    BODY = ("    def on_plugin_load(self):\n"
            "        player = MediaPlayer()\n"
            "        player.setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).build())\n"
            "        player.setDataSource('https://radio.example/stream')\n"
            "        player.setOnPreparedListener(Ready())\n"
            "        player.prepareAsync()\n{}"
            "class Ready(dynamic_proxy(MediaPlayer.OnPreparedListener)):\n"
            "    def onPrepared(self, mp):\n        mp.start()\n")
    IMPORTS = "from android.media import AudioAttributes, MediaPlayer\nfrom java import dynamic_proxy\n"

    def blockers(self, extra=""):
        text = harness.source("radio", imports=self.IMPORTS, body=self.BODY.format(extra))
        return sorted((item["code"], item["detail"]) for item in json.loads(bridge.preflight_plugin_json(text))["blockers"])

    def test_the_player_needs_its_operations_and_video_members_stay_blockers(self):
        self.assertEqual(self.blockers(), [])
        self.assertEqual(self.blockers("        player.setSurface(None)\n        player.getAudioSessionId()\n"), [
            ("MEMBER", "android.media.MediaPlayer.getAudioSessionId"), ("MEMBER", "android.media.MediaPlayer.setSurface")])
        self.host.capabilities["operations"].remove("media.player.seek")
        self.assertIn(("CLASS", "android.media.MediaPlayer"), self.blockers())
        self.assertEqual(javalib.missing_operations(PLAYER, []), tuple(OPERATIONS))


class PlayerWiringTests(unittest.TestCase):
    """The Swift side serves exactly the operations the class needs, on every layer a call passes."""

    def test_the_host_declares_routes_and_releases_the_player_operations(self):
        root = Path(__file__).resolve().parents[2]
        names = ", ".join(f'"{name}"' for name in OPERATIONS)
        provider = (root / "Integration/AyuPluginMediaPlayer.swift").read_text(encoding="utf-8")
        self.assertIn(f"public static let operations = [{names}]", provider)
        self.assertEqual(media._MAX_SOURCE_BYTES, int(re.search(r"static let maximumSourceBytes = (\d+)", provider).group(1)))
        # The native host forwards only the operations it names; anything else is UNSUPPORTED_API.
        host = (root / "Sources/AyuPluginNativeHost.swift").read_text(encoding="utf-8")
        self.assertIn(f"             {names},\n", host)
        composite = (root / "Integration/AyuPluginMenuBridge.swift").read_text(encoding="utf-8")
        composite = composite[composite.index("public final class AyuPluginMenuHostProvider"):]
        self.assertIn("+ self.players.capabilities ", composite)
        self.assertIn('if operation.hasPrefix("media.player.") { return try self.players.prepareCall(', composite)
        self.assertIn("self.players.detach(pluginID: pluginID)", composite)
        contract = (root / "Python/protocol.md").read_text(encoding="utf-8")
        for name in OPERATIONS:
            self.assertIn("| `" + name + "` |", contract)


if __name__ == "__main__":
    unittest.main()
