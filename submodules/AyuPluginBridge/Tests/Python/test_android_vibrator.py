"""``android.os.Vibrator`` and ``VibrationEffect`` against a synthetic host: Android's effects over ``haptics.*``."""
import json
import re
import unittest
from pathlib import Path

import test_bridge as harness
import ayu_bridge as bridge
import _ayu_javalib as javalib
import _ayu_operations as operations
from _ayu_javalib import android_compose, android_os
from _ayu_javalib.java_lang import ArrayIndexOutOfBoundsException, IllegalArgumentException, NullPointerException

OPERATIONS = list(android_os.HAPTIC_OPERATIONS)
Effect = android_os.VibrationEffect


class VibratorCase(unittest.TestCase):
    load = harness.BridgeTests.load
    tearDown = harness.BridgeTests.tearDown

    def setUp(self):
        harness.BridgeTests.setUp(self)
        self.host.capabilities["operations"] += OPERATIONS
        self.host.capabilities["classes"] += ["android.content.Context", "org.telegram.messenger.ApplicationLoader"]
        self.calls, self.able = [], {"vibrator": True, "amplitude": True}
        perform = self.host.perform

        def answering(request):
            operation, arguments = request["operation"], request["arguments"]
            if operation not in OPERATIONS:
                return perform(request)
            self.calls.append((operation.rpartition(".")[2], arguments))
            return self.able if operation == "haptics.capabilities" else None
        self.host.perform = answering

    def context(self):
        return bridge.runtime.decode({"$handle": "context", "$class": "android.content.Context"})

    def taken(self):
        calls, self.calls[:] = list(self.calls), []
        return calls


class VibratorTests(VibratorCase):
    def test_the_service_answers_one_vibrator_that_says_what_the_device_can_do(self):
        scope = self.load(imports="from android.content import Context\nfrom android.os import Vibrator\n")
        with bridge.runtime.context(scope):
            context = self.context()
            self.assertEqual(scope.module.Context.VIBRATOR_SERVICE, "vibrator")
            vibrator = context.getSystemService(scope.module.Context.VIBRATOR_SERVICE)
            self.assertIsInstance(vibrator, scope.module.Vibrator)
            self.assertIs(scope.module.Vibrator, javalib.local_class("android.os.Vibrator", bridge.runtime.capabilities["operations"]))
            self.assertIs(context.getSystemService("vibrator"), vibrator)
            self.assertEqual((vibrator.hasVibrator(), vibrator.hasAmplitudeControl()), (True, True))
            self.able = {"vibrator": False, "amplitude": False}             # a device without haptics
            self.assertEqual((vibrator.hasVibrator(), vibrator.hasAmplitudeControl()), (False, False))
            self.assertEqual([name for name, _ in self.taken()], ["capabilities"] * 4)
            self.able = {"vibrator": True}
            with self.assertRaises(bridge.ProtocolError):
                vibrator.hasVibrator()
            with self.assertRaises(bridge.UnsupportedAPI):
                scope.module.Vibrator()
            for name in ("vibrate", "cancel"):
                self.assertTrue(callable(getattr(vibrator, name)))
            for name in ("getDefaultVibrator", "areAllPrimitivesSupported", "getId"):
                self.assertFalse(hasattr(vibrator, name), name)
            bridge.runtime.capabilities["operations"].remove("haptics.cancel")
            with self.assertRaises(bridge.UnsupportedAPI):
                context.getSystemService("vibrator")

    def test_every_form_of_vibrate_becomes_steps_of_a_strength(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            vibrator = android_compose._system_service("vibrator")
            vibrator.vibrate(40)
            self.assertEqual(self.taken(), [("vibrate", {"timings": [40], "amplitudes": [255], "repeat": -1})])
            # The pattern of the old form starts with a pause; its strength is the default one.
            vibrator.vibrate([0, 50, 50, 50], -1)
            vibrator.vibrate((0, 1000, 1000), 0)
            self.assertEqual(self.taken(), [("vibrate", {"timings": [0, 50, 50, 50], "amplitudes": [0, 255, 0, 255], "repeat": -1}),
                                            ("vibrate", {"timings": [0, 1000, 1000], "amplitudes": [0, 255, 0], "repeat": 0})])
            vibrator.vibrate(Effect.createOneShot(15, 60))
            vibrator.vibrate(Effect.createOneShot(160, Effect.DEFAULT_AMPLITUDE))
            vibrator.vibrate(Effect.createWaveform([10, 20, 30], [0, 128, Effect.DEFAULT_AMPLITUDE], -1))
            vibrator.vibrate(Effect.createWaveform([0, 300, 200], 0))
            self.assertEqual(self.taken(), [("vibrate", {"timings": [15], "amplitudes": [60], "repeat": -1}),
                                            ("vibrate", {"timings": [160], "amplitudes": [255], "repeat": -1}),
                                            ("vibrate", {"timings": [10, 20, 30], "amplitudes": [0, 128, 255], "repeat": -1}),
                                            ("vibrate", {"timings": [0, 300, 200], "amplitudes": [0, 255, 0], "repeat": 0})])
            for effect in (Effect.EFFECT_CLICK, Effect.EFFECT_DOUBLE_CLICK, Effect.EFFECT_TICK, Effect.EFFECT_HEAVY_CLICK):
                vibrator.vibrate(Effect.createPredefined(effect))
            self.assertEqual(self.taken(), [("effect", {"effect": effect}) for effect in (0, 1, 2, 5)])
            vibrator.cancel()
            self.assertEqual(self.taken(), [("cancel", {})])
            # A step longer than the host plays is the same strength in pieces.
            vibrator.vibrate(70_000)
            self.assertEqual(self.taken(), [("vibrate", {"timings": [30_000, 30_000, 10_000], "amplitudes": [255] * 3, "repeat": -1})])

    def test_what_android_ignores_is_ignored_and_what_it_throws_is_thrown(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            vibrator = android_compose._system_service("vibrator")
            # The two old forms log an effect they cannot build and vibrate nothing.
            for arguments in ((0,), (-5,), ([0, 0], -1), ([], -1), ([10, -1], -1)):
                vibrator.vibrate(*arguments)
            self.assertEqual(self.taken(), [])
            for arguments in (([10, 20], 2), ([10, 20], -2), ([], 0)):
                with self.assertRaises(ArrayIndexOutOfBoundsException):
                    vibrator.vibrate(*arguments)
            with self.assertRaises(NullPointerException):
                vibrator.vibrate(None)
            for arguments in ((), (40.0,), ("40",), (True,), ([1.5], -1), ("12", -1), ([10], "0"), (1, 2, 3)):
                with self.assertRaises(TypeError, msg=arguments):
                    vibrator.vibrate(*arguments)
            for build in (lambda: Effect.createOneShot(0, 255), lambda: Effect.createOneShot(10, 0), lambda: Effect.createOneShot(10, 256),
                          lambda: Effect.createOneShot(10, -2), lambda: Effect.createWaveform([10], [1, 2], -1), lambda: Effect.createWaveform([0, 0], -1),
                          lambda: Effect.createWaveform([10, -1], -1), lambda: Effect.createWaveform([10], [256], -1), lambda: Effect.createWaveform([10], 1),
                          lambda: Effect.createPredefined(3), lambda: Effect.createPredefined(21)):
                with self.assertRaises(IllegalArgumentException):
                    build()
            with self.assertRaises(NullPointerException):
                Effect.createWaveform(None, -1)
            with self.assertRaises(bridge.UnsupportedAPI):
                Effect()
            # A repeat from the middle and more steps than the host takes are refused, not played differently.
            for effect in (Effect.createWaveform([10, 20, 30], 1), Effect.createWaveform([1, 1] * 65, -1)):
                with self.assertRaises(bridge.UnsupportedAPI):
                    vibrator.vibrate(effect)
            self.assertEqual(self.taken(), [])
            self.assertEqual((Effect.DEFAULT_AMPLITUDE, Effect.MAX_AMPLITUDE), (-1, 255))
            for name in ("startComposition", "createRepeatingEffect", "EFFECT_THUD"):
                self.assertFalse(hasattr(Effect, name), name)


class VibratorPreflightTests(VibratorCase):
    IMPORTS = "from android.content import Context\nfrom android.os import VibrationEffect, Vibrator\nfrom org.telegram.messenger import ApplicationLoader\n"
    BODY = ("    def on_plugin_load(self):\n"
            "        vibrator = ApplicationLoader.applicationContext.getSystemService(Context.VIBRATOR_SERVICE)\n"
            "        if vibrator and vibrator.hasVibrator():\n"
            "            vibrator.vibrate(VibrationEffect.createOneShot(40, VibrationEffect.DEFAULT_AMPLITUDE))\n"
            "            vibrator.vibrate(VibrationEffect.createPredefined(VibrationEffect.EFFECT_CLICK))\n"
            "            vibrator.cancel()\n{}")

    def blockers(self, extra=""):
        text = harness.source("buzz", imports=self.IMPORTS, body=self.BODY.format(extra))
        return sorted((entry["code"], entry["detail"]) for entry in json.loads(bridge.preflight_plugin_json(text))["blockers"])

    def test_the_vibrator_needs_the_haptic_operations_and_compositions_stay_blockers(self):
        self.assertEqual(self.blockers(), [])
        self.assertEqual(self.blockers("        ApplicationLoader.applicationContext.getSystemService('vibrator').vibrate(30)\n"), [])
        self.assertEqual(self.blockers("        VibrationEffect.startComposition()\n"), [("MEMBER", "android.os.VibrationEffect.startComposition")])
        # Any other service is still one nothing provides.
        self.assertEqual(self.blockers("        ApplicationLoader.applicationContext.getSystemService('vibrator_manager')\n"),
                         [("OPERATION", "sdk.unprovided_member (getSystemService(vibrator_manager))")])
        self.host.capabilities["operations"].remove("haptics.effect")
        self.assertEqual(self.blockers(), [("CLASS", "android.os.VibrationEffect"), ("CLASS", "android.os.Vibrator"),
                                           ("OPERATION", "haptics.effect (getSystemService(vibrator))")])
        self.assertEqual(javalib.missing_operations("android.os.Vibrator", []), tuple(OPERATIONS))
        self.assertEqual(javalib.missing_operations("android.os.VibrationEffect", []), tuple(OPERATIONS))

    def test_the_service_request_is_a_requirement_of_the_haptic_operations(self):
        self.assertEqual(operations.HAPTICS, (tuple(OPERATIONS),))
        self.assertEqual(android_compose.GATED_SERVICES, {label[len("getSystemService("):-1] for label in operations.SERVICES})
        self.assertFalse(android_compose.GATED_SERVICES & android_compose.PROVIDED_SERVICES)
        required = operations.requirements((), (), window_services=["getSystemService(vibrator)", "getSystemService(alarm)"])
        self.assertEqual(required, {"getSystemService(vibrator)": [OPERATIONS], "getSystemService(alarm)": [["sdk.unprovided_member"]]})
        self.assertEqual(operations.missing(required, OPERATIONS), ["sdk.unprovided_member (getSystemService(alarm))"])


class VibratorWiringTests(unittest.TestCase):
    """The Swift side serves exactly the operations the classes need, on every layer a call passes."""

    def test_the_host_declares_routes_and_releases_the_haptic_operations(self):
        root = Path(__file__).resolve().parents[2]
        names = ", ".join(f'"{name}"' for name in OPERATIONS)
        provider = (root / "Integration/AyuPluginHaptics.swift").read_text(encoding="utf-8")
        self.assertIn(f"public static let operations = [{names}]", provider)
        self.assertEqual(android_os._MAX_HAPTIC_STEPS, int(re.search(r"static let maximumSteps = (\d+)", provider).group(1)))
        self.assertEqual(android_os._MAX_HAPTIC_STEP_MS, int(re.search(r"static let maximumStepMilliseconds: Int64 = ([\d_]+)", provider).group(1).replace("_", "")))
        # The predefined effects the SDK lets through are the ones the host plays.
        self.assertEqual(sorted(int(number) for number in re.findall(r"^        (\d+): \[\.tap", provider, re.M)),
                         sorted((Effect.EFFECT_CLICK, Effect.EFFECT_DOUBLE_CLICK, Effect.EFFECT_TICK, Effect.EFFECT_HEAVY_CLICK)))
        # The native host forwards only the operations it names; anything else is UNSUPPORTED_API.
        host = (root / "Sources/AyuPluginNativeHost.swift").read_text(encoding="utf-8")
        self.assertIn(f"             {names},\n", host)
        composite = (root / "Integration/AyuPluginMenuBridge.swift").read_text(encoding="utf-8")
        composite = composite[composite.index("public final class AyuPluginMenuHostProvider"):]
        self.assertIn("+ self.haptics.capabilities ", composite)
        self.assertIn('if operation.hasPrefix("haptics.") { return try self.haptics.prepareCall(', composite)
        self.assertIn("self.haptics.detach(pluginID: pluginID)", composite)
        contract = (root / "Python/protocol.md").read_text(encoding="utf-8")
        for name in OPERATIONS:
            self.assertIn("| `" + name + "` |", contract)


if __name__ == "__main__":
    unittest.main()
