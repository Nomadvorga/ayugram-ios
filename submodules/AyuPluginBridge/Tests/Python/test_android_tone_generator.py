"""``android.media.ToneGenerator`` against a synthetic host: Android's object over ``media.tone.*``."""
import json
import unittest

import test_bridge as harness
import ayu_bridge as bridge
import _ayu_javalib as javalib
from _ayu_javalib import android_tone
from _ayu_javalib.java_lang import RuntimeException

OPERATIONS = list(android_tone.OPERATIONS)
Tones = android_tone.ToneGenerator


class ToneGeneratorTests(unittest.TestCase):
    load = harness.BridgeTests.load
    tearDown = harness.BridgeTests.tearDown

    def setUp(self):
        harness.BridgeTests.setUp(self)
        self.host.capabilities["operations"] += OPERATIONS
        self.calls, self.answer = [], True
        perform = self.host.perform

        def answering(request):
            operation, arguments = request["operation"], request["arguments"]
            if operation not in OPERATIONS:
                return perform(request)
            self.calls.append((operation.rpartition(".")[2], arguments))
            return self.answer if operation == "media.tone.start" else None
        self.host.perform = answering

    def taken(self):
        calls, self.calls[:] = list(self.calls), []
        return calls

    def test_a_generator_starts_stops_and_releases_its_tone(self):
        scope = self.load(imports="from android.media import ToneGenerator\n")
        with bridge.runtime.context(scope):
            self.assertIs(scope.module.ToneGenerator, javalib.local_class("android.media.ToneGenerator", bridge.runtime.capabilities["operations"]))
            tones = Tones(3, 60)
            self.assertEqual(self.taken(), [])                               # nothing reaches the host before a tone
            self.assertIs(tones.startTone(Tones.TONE_PROP_BEEP, 80), True)
            self.assertIs(tones.startTone(Tones.TONE_DTMF_5), True)
            self.assertIs(tones.startTone(Tones.TONE_PROP_ACK, -7), True)    # any negative duration is no limit
            self.assertEqual(self.taken(), [("start", {"generator": 1, "tone": 24, "volume": 60, "duration": 80}),
                                            ("start", {"generator": 1, "tone": 5, "volume": 60, "duration": -1}),
                                            ("start", {"generator": 1, "tone": 25, "volume": 60, "duration": -1})])
            other = Tones(5, 5000)
            other.startTone(Tones.TONE_PROP_PROMPT, 0)
            self.assertEqual(self.taken(), [("start", {"generator": 2, "tone": 27, "volume": 1000, "duration": 0})])
            self.assertIsNone(tones.stopTone())
            self.assertIsNone(tones.release())
            self.assertIsNone(tones.release())
            self.assertEqual(self.taken(), [("stop", {"generator": 1}), ("release", {"generator": 1})])
            for call in (lambda: tones.startTone(Tones.TONE_PROP_BEEP), tones.stopTone):
                with self.assertRaises(RuntimeException) as raised:
                    call()
                self.assertIn("release()", str(raised.exception))
            self.assertEqual(self.taken(), [])

    def test_android_s_types_and_checks(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            self.assertEqual([Tones.TONE_DTMF_0, Tones.TONE_DTMF_9, Tones.TONE_DTMF_S, Tones.TONE_DTMF_P, Tones.TONE_DTMF_A, Tones.TONE_DTMF_D],
                             [0, 9, 10, 11, 12, 15])
            self.assertEqual([Tones.TONE_PROP_BEEP, Tones.TONE_PROP_ACK, Tones.TONE_PROP_NACK, Tones.TONE_PROP_PROMPT, Tones.TONE_PROP_BEEP2],
                             [24, 25, 26, 27, 28])
            self.assertEqual((Tones.MAX_VOLUME, Tones.MIN_VOLUME, Tones.TONE_UNKNOWN), (100, 0, -1))
            tones = Tones(3, 100)
            # Past Android's last type, and below its first, nothing starts.
            self.assertEqual([tones.startTone(98), tones.startTone(-1), tones.startTone(1 << 20)], [False, False, False])
            # A type Android has and this bridge does not is refused, not skipped.
            for tone in (16, 23, 29, 97):
                with self.assertRaises(bridge.UnsupportedAPI):
                    tones.startTone(tone)
            self.assertEqual(self.taken(), [])
            for stream in (-1, 11, 99):
                with self.assertRaises(RuntimeException):
                    Tones(stream, 50)
            for arguments in ((3, 5.0), ("3", 5), (3, True)):
                with self.assertRaises(TypeError):
                    Tones(*arguments)
            for arguments in ((24.0,), (24, 1.5), (None,)):
                with self.assertRaises(TypeError):
                    tones.startTone(*arguments)
            self.answer = None
            with self.assertRaises(bridge.ProtocolError):
                tones.startTone(24)
            for name in ("TONE_SUP_DIAL", "TONE_SUP_BUSY", "TONE_CDMA_PIP", "getAudioSessionId"):
                self.assertFalse(hasattr(Tones, name), name)

    def test_each_plugin_generation_numbers_its_own_generators(self):
        first = self.load("first")
        with bridge.runtime.context(first):
            Tones(3, 100).startTone(24)
            Tones(3, 100).startTone(24)
        second = self.load("second")
        with bridge.runtime.context(second):
            Tones(3, 100).startTone(24)
        self.assertEqual([arguments["generator"] for _, arguments in self.taken()], [1, 2, 1])


class TonePreflightTests(unittest.TestCase):
    tearDown = harness.BridgeTests.tearDown
    BODY = ("    def on_plugin_load(self):\n"
            "        tones = ToneGenerator(3, 60)\n"
            "        tones.startTone(ToneGenerator.TONE_PROP_BEEP, 80)\n"
            "        tones.release()\n{}")

    def setUp(self):
        harness.BridgeTests.setUp(self)
        self.host.capabilities["operations"] += OPERATIONS

    def blockers(self, extra=""):
        text = harness.source("tones", imports="from android.media import ToneGenerator\n", body=self.BODY.format(extra))
        return sorted((entry["code"], entry["detail"]) for entry in json.loads(bridge.preflight_plugin_json(text))["blockers"])

    def test_the_generator_needs_the_tone_operations_and_other_tones_stay_blockers(self):
        self.assertEqual(self.blockers(), [])
        self.assertEqual(self.blockers("        tones.startTone(ToneGenerator.TONE_SUP_BUSY)\n"),
                         [("MEMBER", "android.media.ToneGenerator.TONE_SUP_BUSY")])
        self.assertEqual(self.blockers("        tones.getAudioSessionId()\n"), [("MEMBER", "android.media.ToneGenerator.getAudioSessionId")])
        self.host.capabilities["operations"].remove("media.tone.stop")
        bridge.runtime.capabilities = None
        self.assertEqual(self.blockers(), [("CLASS", "android.media.ToneGenerator")])
        self.assertEqual(javalib.missing_operations("android.media.ToneGenerator", []), tuple(OPERATIONS))


class ToneWiringTests(unittest.TestCase):
    def test_the_host_declares_routes_and_releases_the_tone_operations(self):
        from pathlib import Path
        root = Path(__file__).resolve().parents[2]
        names = ", ".join(f'"{name}"' for name in OPERATIONS)
        provider = (root / "Integration/AyuPluginToneGenerator.swift").read_text(encoding="utf-8")
        self.assertIn(f"public static let operations = [{names}]", provider)
        # The native host forwards only the operations it names; anything else is UNSUPPORTED_API.
        host = (root / "Sources/AyuPluginNativeHost.swift").read_text(encoding="utf-8")
        self.assertIn(f"             {names},\n", host)
        composite = (root / "Integration/AyuPluginMenuBridge.swift").read_text(encoding="utf-8")
        composite = composite[composite.index("public final class AyuPluginMenuHostProvider"):]
        self.assertIn("+ self.tones.capabilities ", composite)
        self.assertIn('if operation.hasPrefix("media.tone.") { return try self.tones.prepareCall(', composite)
        self.assertIn("self.tones.detach(pluginID: pluginID)", composite)
        contract = (root / "Python/protocol.md").read_text(encoding="utf-8")
        for name in OPERATIONS:
            self.assertIn("| `" + name + "` |", contract)
        # Every tone type the SDK names is one the host renders, and the other way round.
        import re
        table = provider[provider.index("public static let table"):provider.index("public static let sampleRate")]
        self.assertIn("for (index, pair) in pairs.enumerated()", table)
        self.assertEqual(len(re.findall(r"\(\d+, \d+\)", table)), 16)
        rendered = set(range(16)) | {int(value) for value in re.findall(r"table\[(\d+)\] =", table)}
        self.assertEqual(rendered, set(android_tone._TONES))


if __name__ == "__main__":
    unittest.main()
