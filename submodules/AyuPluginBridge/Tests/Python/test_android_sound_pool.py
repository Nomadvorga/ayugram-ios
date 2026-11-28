"""``android.media.SoundPool`` against a synthetic host: Android's ids and clamping over ``media.pool.*``."""
import os
import re
import tempfile
import unittest
from pathlib import Path

import test_bridge as harness
import ayu_bridge as bridge
import _ayu_javalib as javalib
from _ayu_javalib import android_media as media
from _ayu_javalib.java_lang import IllegalArgumentException

POOL = "android.media.SoundPool"
OPERATIONS = list(media.POOL_OPERATIONS)


class SoundPoolTests(unittest.TestCase):
    load = harness.BridgeTests.load
    tearDown = harness.BridgeTests.tearDown

    def setUp(self):
        harness.BridgeTests.setUp(self)
        self.host.capabilities["operations"] += OPERATIONS
        self.calls, self.failure, self.busy = [], None, False
        perform = self.host.perform

        def answering(request):
            operation, arguments = request["operation"], request["arguments"]
            if operation not in OPERATIONS:
                return perform(request)
            name = operation.rpartition(".")[2]
            self.calls.append((name, arguments))
            if name == "load" and self.failure:
                raise bridge.BridgeError(self.failure, "synthetic")
            return {"play": not self.busy, "unload": True}.get(name)
        self.host.perform = answering
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.file = os.path.join(self.directory.name, "note one.wav")
        with open(self.file, "wb") as stream:
            stream.write(b"RIFF")

    def taken(self):
        calls = list(self.calls)
        self.calls.clear()
        return calls

    def pool(self, streams=20):
        attributes = media.AudioAttributes.Builder().setUsage(media.AudioAttributes.USAGE_MEDIA) \
            .setContentType(media.AudioAttributes.CONTENT_TYPE_MUSIC).build()
        return media.SoundPool.Builder().setMaxStreams(streams).setAudioAttributes(attributes).build()

    def test_a_built_pool_loads_and_plays_with_android_ids(self):
        with bridge.runtime.context(self.load()):
            operations = bridge.runtime.capabilities["operations"]
            self.assertIs(javalib.local_class(POOL, operations), media.SoundPool)
            self.assertIs(javalib.local_class(POOL + "$Builder", operations), media.SoundPool.Builder)
            pool = self.pool()
            self.assertEqual(self.calls, [])                    # nothing reaches the host before a sound is loaded
            self.assertEqual(pool.play(1, 1.0, 1.0, 1, 0, 1.0), 0)
            self.assertEqual((pool.load(self.file, 1), pool.load(self.file, 1)), (1, 2))
            self.assertEqual(self.taken(), [
                ("load", {"pool": 1, "sound": 1, "path": self.file, "streams": 20}),
                ("load", {"pool": 1, "sound": 2, "path": self.file, "streams": 20})])
            # Android clamps the volumes and the rate, and any negative loop count is "for ever".
            self.assertEqual(pool.play(2, 0.4, 3, 1, -7, 9.0), 1)
            self.assertEqual(pool.play(1, -1, 1, 2, 3, 0.1), 2)
            self.assertEqual(self.taken(), [
                ("play", {"pool": 1, "sound": 2, "stream": 1, "left": 0.4, "right": 1.0, "priority": 1, "loop": -1, "rate": 2.0}),
                ("play", {"pool": 1, "sound": 1, "stream": 2, "left": 0.0, "right": 1.0, "priority": 2, "loop": 3, "rate": 0.5})])
            # A pool whose streams are all more important answers 0 and the id is not spent.
            self.busy = True
            self.assertEqual(pool.play(1, 1.0, 1.0, 0, 0, 1.0), 0)
            self.busy = False
            self.assertEqual(pool.play(1, 1.0, 1.0, 0, 0, 1.0), 3)
            self.assertEqual(pool.play(9, 1.0, 1.0, 0, 0, 1.0), 0)
            self.assertEqual([name for name, _ in self.taken()], ["play", "play"])
            with self.assertRaises(bridge.UnsupportedAPI):
                pool.play(1, 1.0, 1.0, 0, 256, 1.0)
            for arguments in ((1, "1", 1.0, 0, 0, 1.0), (1, 1.0, 1.0, 0.5, 0, 1.0), (1.0, 1.0, 1.0, 0, 0, 1.0), (1, 1.0, 1.0, 0, 0, float("nan"))):
                with self.assertRaises(TypeError):
                    pool.play(*arguments)
            self.assertEqual(self.calls, [])

            self.assertTrue(pool.unload(1))
            self.assertFalse(pool.unload(1))
            self.assertEqual(pool.play(1, 1.0, 1.0, 0, 0, 1.0), 0)
            self.assertEqual(self.taken(), [("unload", {"pool": 1, "sound": 1})])
            # A second pool has its own ids.
            other = media.SoundPool(0, 3, 0)
            self.assertEqual(other.load(self.file, 1), 1)
            self.assertEqual(self.taken(), [("load", {"pool": 2, "sound": 1, "path": self.file, "streams": 1})])
            self.assertEqual(media.SoundPool(99, 3, 0)._streams, 32)

    def test_streams_are_controlled_only_while_they_can_exist(self):
        with bridge.runtime.context(self.load()):
            pool = self.pool(2)
            pool.autoPause()
            pool.stop(1)
            pool.load(self.file, 1)
            pool.pause(1)                                       # no stream was started yet
            self.assertEqual([name for name, _ in self.taken()], ["load"])
            self.assertEqual(pool.play(1, 1.0, 1.0, 1, 0, 1.0), 1)
            self.taken()
            pool.pause(1)
            pool.resume(1)
            pool.stop(1)
            pool.stop(2)                                        # never issued
            pool.stop(0)
            pool.autoPause()
            pool.autoResume()
            pool.setVolume(1, 0.5, 2.0)
            pool.setRate(1, 4)
            pool.setPriority(1, 7)
            pool.setRate(5, 1.0)
            self.assertEqual(self.taken(), [
                ("stream", {"pool": 1, "stream": 1, "action": "pause"}),
                ("stream", {"pool": 1, "stream": 1, "action": "resume"}),
                ("stream", {"pool": 1, "stream": 1, "action": "stop"}),
                ("stream", {"pool": 1, "stream": None, "action": "pause"}),
                ("stream", {"pool": 1, "stream": None, "action": "resume"}),
                ("configure", {"pool": 1, "stream": 1, "left": 0.5, "right": 1.0, "rate": None, "priority": None}),
                ("configure", {"pool": 1, "stream": 1, "left": None, "right": None, "rate": 2.0, "priority": None}),
                ("configure", {"pool": 1, "stream": 1, "left": None, "right": None, "rate": None, "priority": 7})])
            with self.assertRaises(TypeError):
                pool.setVolume(1, "loud", 1.0)
            for name in ("setLoop", "setOnLoadCompleteListener"):
                self.assertFalse(hasattr(media.SoundPool, name), name)

    def test_files_android_cannot_load_answer_as_android_does(self):
        with bridge.runtime.context(self.load()):
            pool = self.pool()
            self.assertEqual(pool.load(self.file + ".missing", 1), 0)
            self.assertEqual(pool.load("relative.wav", 1), 0)
            self.assertEqual(self.calls, [])
            # A file the host cannot decode keeps its id and never plays.
            self.failure = "INVALID_ARGUMENTS"
            self.assertEqual(pool.load(self.file, 1), 1)
            self.failure = None
            self.assertEqual(pool.load(self.file, 1), 2)
            self.taken()
            self.assertEqual(pool.play(1, 1.0, 1.0, 1, 0, 1.0), 0)
            self.assertTrue(pool.unload(1))
            self.assertEqual(self.calls, [])
            # The host's quotas are not hidden.
            self.failure = "RESOURCE_LIMIT"
            with self.assertRaises(bridge.BridgeError) as caught:
                pool.load(self.file, 1)
            self.assertEqual(caught.exception.code, "RESOURCE_LIMIT")
            self.failure = None
            self.assertEqual(pool.load(self.file, 1), 3)
            for arguments in ((object(), 7, 1), (self.file,), (None, 0, 10, 1)):
                with self.assertRaises(bridge.UnsupportedAPI):
                    pool.load(*arguments)

    def test_a_released_pool_answers_nothing(self):
        with bridge.runtime.context(self.load()):
            empty = self.pool()
            empty.release()
            self.assertEqual(self.calls, [])                    # the host never opened it
            pool = self.pool()
            pool.load(self.file, 1)
            self.assertEqual(pool.play(1, 1.0, 1.0, 1, 0, 1.0), 1)
            self.taken()
            pool.release()
            pool.release()
            self.assertEqual(self.taken(), [("release", {"pool": 2})])
            self.assertEqual((pool.load(self.file, 1), pool.play(1, 1.0, 1.0, 1, 0, 1.0), pool.unload(1)), (0, 0, False))
            pool.stop(1)
            pool.autoPause()
            pool.setRate(1, 1.0)
            self.assertEqual(self.calls, [])

    def test_the_builder_checks_what_android_checks(self):
        with bridge.runtime.context(self.load()):
            builder = media.SoundPool.Builder()
            self.assertEqual(builder.build()._streams, 1)
            for count in (0, -3):
                with self.assertRaises(IllegalArgumentException):
                    builder.setMaxStreams(count)
            with self.assertRaises(IllegalArgumentException):
                builder.setAudioAttributes(None)
            with self.assertRaises(TypeError):
                builder.setAudioAttributes(object())
            self.assertEqual(builder.setMaxStreams(500).build()._streams, 32)

    def test_the_class_needs_every_pool_operation(self):
        with bridge.runtime.context(self.load()):
            partial = [name for name in bridge.runtime.capabilities["operations"] if name != "media.pool.stream"]
            self.assertIsNone(javalib.local_class(POOL, partial))


class PoolWiringTests(unittest.TestCase):
    """The Swift side serves exactly the operations the class needs, on every layer a call passes."""

    def test_the_host_declares_routes_and_releases_the_pool_operations(self):
        root = Path(__file__).resolve().parents[2]
        names = ", ".join(f'"{name}"' for name in OPERATIONS)
        provider = (root / "Integration/AyuPluginSoundPool.swift").read_text(encoding="utf-8")
        self.assertIn(f"public static let operations = [{names}]", provider)
        for constant, value in (("maximumStreams", media._MAX_POOL_STREAMS), ("maximumLoop", media._MAX_POOL_LOOP), ("maximumPathBytes", media._MAX_SOURCE_BYTES)):
            self.assertEqual(value, int(re.search(rf"static let {constant} = (\d+)", provider).group(1)))
        # The native host forwards only the operations it names; anything else is UNSUPPORTED_API.
        host = (root / "Sources/AyuPluginNativeHost.swift").read_text(encoding="utf-8")
        self.assertIn(f"             {names},\n", host)
        composite = (root / "Integration/AyuPluginMenuBridge.swift").read_text(encoding="utf-8")
        composite = composite[composite.index("public final class AyuPluginMenuHostProvider"):]
        self.assertIn("+ self.pools.capabilities }", composite)
        self.assertIn('if operation.hasPrefix("media.pool.") { return try self.pools.prepareCall(', composite)
        self.assertIn("self.pools.detach(pluginID: pluginID)", composite)
        contract = (root / "Python/protocol.md").read_text(encoding="utf-8")
        for name in OPERATIONS:
            self.assertIn("| `" + name + "` |", contract)


if __name__ == "__main__":
    unittest.main()
