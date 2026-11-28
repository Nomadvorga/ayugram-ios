"""The unit model ("Units" in protocol.md): every source of a display size or a density states the same numbers.

One Android pixel is one unit of ``View.getWidth`` (a point) and the density is 1. The host states the
model once (``window.metrics``); ``Resources.getDisplayMetrics()``, ``Display``, ``AndroidUtilities`` and
``TypedValue.applyDimension`` are all answered from it, so they cannot disagree. The host is synthetic
and plugin sources are test-authored.
"""
from __future__ import annotations

import math
import re
import unittest
from pathlib import Path

from pymembers_fixtures import CONTEXT, METRICS, RESOURCES, UTILITIES, HostCase
import _ayu_javalib as javalib
import ayu_bridge as bridge
from _ayu_javalib import android_graphics, android_util, android_window

BRIDGE = Path(__file__).resolve().parents[2]
IMPORTS = ("from org.telegram.messenger import AndroidUtilities, ApplicationLoader\n"
           "from android.util import DisplayMetrics, TypedValue\n"
           "from android.graphics import Point\n")
FIELDS = ("widthPixels", "heightPixels", "density", "scaledDensity", "densityDpi", "xdpi", "ydpi")


class UnitModelTests(HostCase):
    """A 393 x 852 point phone (3x in reality, which the host never states) with a 59 point status bar and a 34 point
    home indicator."""

    def start(self, **host):
        self.declare_application(**{"window": (393, 852), "insets": (0, 59, 0, 34), **host})
        # The host's dp, as `AyuBridgeDisplayUnits.dp`/`dpf2` answer it at the density the window states.
        density = self.window["density"]
        self.script[UTILITIES]["dp"] = lambda target, args: math.ceil(args[0] * density)
        self.script[UTILITIES]["dpf2"] = lambda target, args: args[0] * density
        self.operations("window.overlay.add", "window.overlay.update", "window.overlay.remove")
        scope = self.load(imports=IMPORTS)
        return scope, scope.module

    def values(self, metrics):
        return tuple(getattr(metrics, name) for name in FIELDS)

    def test_every_metrics_source_states_the_same_numbers(self):
        scope, module = self.start()
        with bridge.runtime.context(scope):
            utilities, context = module.AndroidUtilities, module.ApplicationLoader.applicationContext
            resources = context.getResources().getDisplayMetrics()
            self.assertIs(type(resources), android_util.DisplayMetrics)
            self.assertIs(type(resources), javalib.local_class(METRICS))
            # Points, a density of 1, 160 dpi: not 1179 x 2556 at 3.0 and 480 dpi.
            self.assertEqual(self.values(resources), (393, 818, 1.0, 1.0, 160, 160.0, 160.0))

            display = context.getSystemService(context.WINDOW_SERVICE).getDefaultDisplay()
            filled, real, size, real_size = module.DisplayMetrics(), module.DisplayMetrics(), module.Point(), module.Point()
            display.getMetrics(filled)
            display.getRealMetrics(real)
            display.getSize(size)
            display.getRealSize(real_size)
            for name, metrics in (("Display.getMetrics", filled), ("AndroidUtilities.displayMetrics", utilities.displayMetrics),
                                  ("Resources.getDisplayMetrics again", context.getResources().getDisplayMetrics())):
                with self.subTest(name):
                    self.assertEqual(self.values(metrics), self.values(resources))
                    self.assertTrue(metrics.equals(resources))
            self.assertEqual(self.values(real), (393, 852, 1.0, 1.0, 160, 160.0, 160.0))
            self.assertEqual(resources.widthPixels, utilities.displaySize.x)
            self.assertEqual(resources.widthPixels, size.x)
            self.assertEqual(resources.widthPixels, display.getWidth())
            self.assertEqual(resources.heightPixels, utilities.displaySize.y)
            self.assertEqual(resources.heightPixels, size.y)
            self.assertEqual(resources.heightPixels, display.getHeight())
            self.assertEqual((real_size.x, real_size.y), (393, 852))
            # px = dp * density, with the host's dp.
            self.assertEqual(utilities.density, resources.density)
            self.assertEqual(utilities.dp(10), 10)
            self.assertEqual(utilities.dp(10), math.ceil(10 * resources.density))
            self.assertEqual(utilities.dpf2(7.5), 7.5 * resources.density)
            # Each answer is a fresh object: a plugin may write its fields, as Android lets it.
            resources.widthPixels = 1
            self.assertEqual(context.getResources().getDisplayMetrics().widthPixels, 393)
        # One host operation feeds them all; the host has no display metrics class of its own.
        self.assertNotIn(METRICS, self.host.capabilities["classes"])
        self.assertNotIn((RESOURCES, "getDisplayMetrics"), self.host_requests("java.invoke"))

    def test_apply_dimension_follows_android_for_every_unit(self):
        scope, module = self.start()
        with bridge.runtime.context(scope):
            value, utilities = module.TypedValue, module.AndroidUtilities
            self.assertIs(value, android_util.TypedValue)
            metrics = module.ApplicationLoader.applicationContext.getResources().getDisplayMetrics()
            self.assertEqual(value.applyDimension(value.COMPLEX_UNIT_DIP, 10, metrics), 10.0)
            self.assertEqual(value.applyDimension(value.COMPLEX_UNIT_DIP, 10, metrics), utilities.dp(10))
            self.assertEqual(value.applyDimension(value.COMPLEX_UNIT_PX, 10, metrics), 10.0)
            self.assertEqual(value.applyDimension(value.COMPLEX_UNIT_SP, 10, metrics), 10.0)
            self.assertAlmostEqual(value.applyDimension(value.COMPLEX_UNIT_PT, 72, metrics), 160.0, places=3)
            self.assertEqual(value.applyDimension(value.COMPLEX_UNIT_IN, 1, metrics), 160.0)
            self.assertAlmostEqual(value.applyDimension(value.COMPLEX_UNIT_MM, 25.4, metrics), 160.0, places=3)
            self.assertEqual(value.applyDimension(9, 10, metrics), 0.0)
            # The same with the metrics a plugin constructs and fills itself, and with AndroidUtilities'.
            own = module.DisplayMetrics()
            module.ApplicationLoader.applicationContext.getWindowManager().getDefaultDisplay().getMetrics(own)
            for source in (own, utilities.displayMetrics):
                self.assertEqual([value.applyDimension(unit, 20, source) for unit in range(3)], [20.0, 20.0, 20.0])
            self.assertEqual(int(value.applyDimension(value.COMPLEX_UNIT_DIP, 20, metrics)), 20)

    def test_scaled_density_is_the_density_times_the_font_scale(self):
        # A larger Dynamic Type size: sp grow, dp and the display size do not.
        scope, module = self.start(font_scale=1.25)
        with bridge.runtime.context(scope):
            value = module.TypedValue
            metrics = module.ApplicationLoader.applicationContext.getResources().getDisplayMetrics()
            self.assertEqual(self.values(metrics), (393, 818, 1.0, 1.25, 160, 160.0, 160.0))
            self.assertEqual(value.applyDimension(value.COMPLEX_UNIT_SP, 16, metrics), 20.0)
            self.assertEqual(value.applyDimension(value.COMPLEX_UNIT_DIP, 16, metrics), 16.0)
            self.assertEqual(module.AndroidUtilities.displayMetrics.scaledDensity, 1.25)

    def test_the_density_is_the_hosts_statement_not_an_assumption(self):
        # The SDK hardcodes no density: were the host to state another model, every source would follow it together.
        scope, module = self.start(density=2.0)
        with bridge.runtime.context(scope):
            utilities, value = module.AndroidUtilities, module.TypedValue
            metrics = module.ApplicationLoader.applicationContext.getResources().getDisplayMetrics()
            self.assertEqual(self.values(metrics), (393, 818, 2.0, 2.0, 320, 320.0, 320.0))
            self.assertEqual(self.values(utilities.displayMetrics), self.values(metrics))
            self.assertEqual(value.applyDimension(value.COMPLEX_UNIT_DIP, 10, metrics), utilities.dp(10))
            self.assertEqual(utilities.density, metrics.density)

    def test_a_board_sized_from_the_display_width_fits_the_screen(self):
        # The arithmetic of a plugin that lays a square board out from the display width (pixels on Android).
        scope, module = self.start()
        with bridge.runtime.context(scope):
            utilities = module.AndroidUtilities
            width = int(module.ApplicationLoader.applicationContext.getResources().getDisplayMetrics().widthPixels)
            grid = width - utilities.dp(48) - utilities.dp(24)
            cell = max(utilities.dp(26), grid // 8)
            self.assertEqual((width, cell), (393, 40))
            self.assertLessEqual(cell * 8, utilities.displaySize.x, "eight cells fit the screen")

    def test_preflight_knows_the_metrics_and_their_members(self):
        self.declare_application()
        body = ("    def on_plugin_load(self):\n"
                "        context = ApplicationLoader.applicationContext\n"
                "        metrics = context.getResources().getDisplayMetrics()\n"
                "        width = int(metrics.widthPixels * 0.92)\n"
                "        dpi = metrics.densityDpi + metrics.xdpi + metrics.scaledDensity\n"
                "        margin = int(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, 20, metrics))\n"
                "        text = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 14, AndroidUtilities.displayMetrics)\n"
                "        own = DisplayMetrics()\n"
                "        own.setTo(metrics)\n")
        self.assertEqual(self.blockers(IMPORTS, body), [])
        wrong = ("    def on_plugin_load(self):\n"
                 "        metrics = ApplicationLoader.applicationContext.getResources().getDisplayMetrics()\n"
                 "        metrics.widthPoints\n"
                 "        TypedValue.applyDimensions(1, 2, metrics)\n")
        self.assertEqual(self.blockers(IMPORTS, wrong), [("MEMBER", "android.util.DisplayMetrics.widthPoints"),
                                                         ("MEMBER", "android.util.TypedValue.applyDimensions")])

    def test_a_host_without_the_window_does_not_get_the_metrics(self):
        self.declare_application()
        self.operations(remove=["window.metrics"])
        body = ("    def on_plugin_load(self):\n"
                "        metrics = ApplicationLoader.applicationContext.getResources().getDisplayMetrics()\n")
        self.assertEqual(self.blockers(IMPORTS, body), [("MEMBER", "android.content.res.Resources.getDisplayMetrics")])


class WiringTests(unittest.TestCase):
    """The Swift side of the model, pinned as text: one place states the density, and no length a plugin sees is
    converted with the physical scale of the screen."""

    # The plugin manager's own hairline separator: application UI, not a plugin length.
    SCREEN_SCALE_ALLOWED = {"AyuPluginCell.swift"}
    SCREEN_SCALE = re.compile(r"UIScreen\.main\.(native)?[sS]cale|\bscreen\.(native)?[sS]cale|\bdisplayScale\b|\bcontentScaleFactor\b"
                              r"|\bscreenScale\b")

    def sources(self):
        return [path for folder in ("Sources", "Integration") for path in sorted((BRIDGE / folder).glob("*.swift"))
                if not path.name.startswith("AyuAtmospheric")]

    def test_no_plugin_length_reads_the_screen_scale(self):
        found = [f"{path.name}:{number}" for path in self.sources() if path.name not in self.SCREEN_SCALE_ALLOWED
                 for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1) if self.SCREEN_SCALE.search(line)]
        self.assertEqual(found, [], "a pixel of the Android API is a point: see AyuBridgeDisplayUnits")

    def test_one_place_states_the_model(self):
        units = (BRIDGE / "Sources/AyuBridgeDisplayUnits.swift").read_text(encoding="utf-8")
        self.assertIn("public static let density: Double = 1", units)
        self.assertIn('"density": .number(AyuBridgeDisplayUnits.density)', units)
        window = (BRIDGE / "Sources/AyuBridgeWindow.swift").read_text(encoding="utf-8")
        self.assertIn("AyuBridgeDisplayUnits.Window(of: parent", window)
        application = (BRIDGE / "Integration/AyuPluginApplicationBridge.swift").read_text(encoding="utf-8")
        for text in ("AyuBridgeDisplayUnits.dp(value)", "AyuBridgeDisplayUnits.dpf2(value)", "AyuBridgeDisplayUnits.Window(of: window)",
                     '"dpRatio": { args, _ in guard args.isEmpty else { throw Self.invalid() }; return .value(.number(AyuBridgeDisplayUnits.density)) }'):
            self.assertIn(text, application)
        # The second, pixel-based pair of classes is gone from the host: the SDK's are filled from window.metrics.
        for text in ("android.util.DisplayMetrics", "android.util.TypedValue", "widthPixels"):
            self.assertNotIn(text, application)
        host = (BRIDGE / "Sources/AyuPluginNativeHost.swift").read_text(encoding="utf-8")
        self.assertIn("AyuBridgeDisplayUnits.textSize(unit: unit, value: value)", host)
        self.assertNotIn("setTextSizePixels", host + (BRIDGE / "Sources/AyuBridgeUI.swift").read_text(encoding="utf-8"))
        params = (BRIDGE / "Sources/AyuBridgeLayoutParams.swift").read_text(encoding="utf-8")
        self.assertIn("if !pixels { margins = margins.map { Double(AyuBridgeDisplayUnits.dp($0)) } }", params)

    def test_the_sdk_has_one_metrics_factory(self):
        # Every DisplayMetrics the SDK hands out is built by android_window.display_metrics.
        names = {"Resources.getDisplayMetrics": android_window.HOST_MEMBERS[RESOURCES]["getDisplayMetrics"],
                 "AndroidUtilities.displayMetrics": android_window.HOST_MEMBERS[UTILITIES]["displayMetrics"].getter,
                 "AndroidUtilities.displaySize": android_window.HOST_MEMBERS[UTILITIES]["displaySize"].getter}
        for name, function in names.items():
            with self.subTest(name):
                self.assertEqual(function.__ayu_requires__, ("window.metrics",))
        self.assertIs(names["Resources.getDisplayMetrics"].__ayu_returns__, android_util.DisplayMetrics)
        self.assertIs(names["AndroidUtilities.displaySize"].__ayu_returns__, android_graphics.Point)
        source = (BRIDGE / "Python/_ayu_javalib/android_window.py").read_text(encoding="utf-8")
        self.assertEqual(source.count(" = DisplayMetrics()"), 1, "one constructor call: display_metrics")
        self.assertEqual(source.count('"window.metrics", {}'), 1)


if __name__ == "__main__":
    unittest.main()
