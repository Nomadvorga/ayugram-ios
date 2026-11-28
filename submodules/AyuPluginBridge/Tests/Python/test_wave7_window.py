"""Wave 7 window lane: ``WindowManager`` serves its constants; asking for the window service is a blocker."""
from __future__ import annotations

import ast
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Python"))

import _ayu_inspection as inspection
import _ayu_javalib as javalib
import _ayu_operations as operations
from _ayu_javalib import android_view as view

USES_SERVICE = """
from java import jclass
from android.content import Context
WindowManager = jclass("android.view.WindowManager")
def show(ctx, overlay):
    wm = ctx.getSystemService(Context.WINDOW_SERVICE)
    wm.addView(overlay, WindowManager.LayoutParams(-2, -2, WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY, 8, -3))
"""
CONSTANTS_ONLY = """
from java import jclass
FLAG = jclass("android.view.WindowManager").LayoutParams.FLAG_KEEP_SCREEN_ON
def copy(ctx):
    return ctx.getSystemService("clipboard")
"""


class WindowManagerTests(unittest.TestCase):
    def test_interface_serves_nested_constants_and_has_no_instance(self):
        manager = javalib.local_classes()["android.view.WindowManager"]
        self.assertIs(manager, view.WindowManager)
        self.assertIs(manager.LayoutParams, view.LayoutParams)
        self.assertEqual(manager.LayoutParams.FLAG_KEEP_SCREEN_ON, 0x80)
        with self.assertRaises(Exception) as raised:
            manager()
        self.assertIn("interface", str(raised.exception))

    def test_static_scan_finds_every_way_to_the_window_service(self):
        scan = lambda source: view.static_window_services(ast.parse(source))
        self.assertEqual(scan(USES_SERVICE), ["getSystemService(window)"])
        self.assertEqual(scan("a.getSystemService('window')"), ["getSystemService(window)"])
        self.assertEqual(scan("a.getSystemService(self.Context.WINDOW_SERVICE)"), ["getSystemService(window)"])
        self.assertEqual(scan("a.getSystemService(WINDOW_SERVICE)"), ["getSystemService(window)"])
        self.assertEqual(scan("w = act.getWindowManager()"), ["getWindowManager()"])
        self.assertEqual(scan(CONSTANTS_ONLY), [])
        self.assertEqual(scan("a.getSystemService(Context.CLIPBOARD_SERVICE)"), [])
        # Every other service nothing provides is found the same way; the two provided ones are not.
        self.assertEqual(scan("a.getSystemService(Context.AUDIO_SERVICE)\nb.getSystemService('vibrator')\nc.getSystemService(X.DOWNLOAD_SERVICE)"),
                         ["getSystemService(audio)", "getSystemService(download)", "getSystemService(vibrator)"])
        self.assertEqual(scan("a.getSystemService(Context.INPUT_METHOD_SERVICE)\nb.getSystemService('input_method')\nc.getSystemService('clipboard')"), [])
        # A name known only at run time, or a class, is not seen.
        self.assertEqual(scan("a.getSystemService(name)\nb.getSystemService(Manager)"), [])

    def test_window_service_is_a_requirement_of_the_overlay_operations(self):
        required = operations.requirements((), (), window_services=["getSystemService(window)", "getSystemService(download)"])
        overlays = ["window.metrics", "window.overlay.add", "window.overlay.update", "window.overlay.remove"]
        self.assertEqual(required, {"getSystemService(window)": [overlays], "getSystemService(download)": [["sdk.unprovided_member"]]})
        self.assertEqual(operations.missing(required, {"ui.alert"}),
                         ["sdk.unprovided_member (getSystemService(download))", "window.metrics (getSystemService(window))"])
        self.assertEqual(operations.missing(required, set(overlays)), ["sdk.unprovided_member (getSystemService(download))"])
        self.assertEqual(operations.requirements((), ()), {})

    def test_inspection_inventory_carries_the_scan(self):
        source = Path(inspection.__file__).read_text(encoding="utf-8")
        self.assertIn('"window_services": _window_services(tree)', source)
        bridge = (Path(inspection.__file__).parent / "ayu_bridge.py").read_text(encoding="utf-8")
        self.assertIn('inventory.get("window_services", ())', bridge)

    def test_the_views_of_the_application_stay_out_of_reach(self):
        scan = lambda source: view.static_window_services(ast.parse(source))
        self.assertEqual(scan("root = act.getWindow().getDecorView()\nroot.getChildAt(0)\nroot.addView(mine)"),
                         ["getDecorView()", "getDecorView().getChildAt", "getWindow()"])


if __name__ == "__main__":
    unittest.main()
