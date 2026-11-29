"""``android.app.Dialog``, ``android.view.Window``, the decor views, the window service and ``AudioManager``; fake host only."""
from __future__ import annotations

import ast
import json
import sys

import test_bridge as fixtures
import test_sdkport_ui as ui

import _ayu_javalib as javalib
import _ayu_operations as operations
import ayu_bridge as bridge
from _ayu_javalib import android_view, android_window

FRAME, PARAMS, VIEW, CONTEXT = ("android.widget.FrameLayout", "android.widget.FrameLayout$LayoutParams", "android.view.View",
                                "android.content.Context")
P = android_view.LayoutParams
WINDOW_OPERATIONS = ["window.decor", "window.metrics", "window.keep_screen_on", "window.overlay.add", "window.overlay.update",
                     "window.overlay.remove", "window.dialog.update", "audio.volume", "audio.focus"]


class WindowHost(ui.UIHost):
    """The fake UI host with the window and audio operations and views that take any member."""

    def __init__(self):
        super().__init__()
        self.capabilities["operations"] += WINDOW_OPERATIONS
        self.capabilities["classes"] += [FRAME, PARAMS, CONTEXT, "android.view.ViewGroup"]
        self.calls, self.updates, self.kept, self.overlays, self.focus = [], [], [], [], []
        self.metrics = {"width": 390, "height": 844, "insets": [0, 47, 0, 34], "visible": [0, 47, 390, 810], "rotation": 0,
                        "refresh_rate": 120, "density": 1, "font_scale": 1.0}
        self.volume, self.granted, self.attached = 0.5, True, True

    def perform(self, request):
        operation, arguments = request["operation"], request["arguments"]
        target = arguments.get("target", {}) if isinstance(arguments, dict) else {}
        if target.get("$class") in (FRAME, VIEW):
            if operation == "java.member":
                return {"kind": "method"}
            if operation == "java.invoke":
                self.calls.append((target["$handle"], arguments["name"], arguments["args"]))
                return {"getWidth": 390, "getHeight": 844, "isAttachedToWindow": self.attached}.get(arguments["name"])
        if operation == "window.dialog.update":
            self.updates.append(arguments["window"])
            return None
        if operation == "window.decor":
            return {"$handle": "decor-root", "$class": FRAME}
        if operation == "window.metrics":
            return self.metrics
        if operation == "window.keep_screen_on":
            self.kept.append(arguments["on"])
            return None
        if operation.startswith("window.overlay."):
            self.overlays.append((operation.rpartition(".")[2], arguments))
            return None
        if operation == "audio.volume":
            return {"volume": self.volume}
        if operation == "audio.focus":
            self.focus.append(arguments)
            return self.granted
        return super().perform(request)

    def dialogs(self):
        return self.presented("dialog")

    def invoked(self, name):
        return [(handle, arguments) for handle, method, arguments in self.calls if method == name]


class Case(ui.Case):
    def setUp(self):
        super().setUp()
        self.host = WindowHost()
        sys.modules["_ayu_host"].dispatch = self.host.dispatch
        self.posted = 0

    def view(self, name=VIEW):
        return bridge.runtime.jclass(name)()

    def context(self):
        return bridge.runtime.decode({"$handle": "context", "$class": CONTEXT})

    def run_posted(self, plugin_id="sample"):
        """Runs what the SDK posted to the UI thread since the last call, in order."""
        requests = [item for item in self.host.requests if item["operation"] == "scheduler.schedule"]
        pending, self.posted = requests[self.posted:], len(requests)
        for item in pending:
            ui.invoke(plugin_id, item["arguments"]["callback"])
        return len(pending)

    def event(self, name, index=-1, plugin_id="sample"):
        ui.invoke(plugin_id, self.host.dialogs()[index]["on_event"], [name])


class DialogTests(Case):
    def test_a_floating_dialog_is_described_by_its_default_window(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            dialog_class, window_class = bridge.runtime.jclass("android.app.Dialog"), bridge.runtime.jclass("android.view.Window")
            dialog = dialog_class(None)
            self.assertTrue(dialog.requestWindowFeature(window_class.FEATURE_NO_TITLE))
            content = self.view()
            dialog.setContentView(content)
            self.assertFalse(dialog.isShowing())
            dialog.show()
            dialog.show()
            self.assertTrue(dialog.isShowing())
            with self.assertRaises(android_window.AndroidRuntimeException):
                dialog.requestWindowFeature(window_class.FEATURE_NO_TITLE)
        (config,) = self.host.dialogs()
        self.assertEqual(set(config), {"context", "view", "window", "on_event"})
        self.assertEqual(config["view"]["$class"], FRAME)
        self.assertEqual(config["window"], {
            "width": -2, "height": -2, "gravity": 17, "x": 0, "y": 0, "inset": 16, "background": -1, "corner_radius": 2,
            "dim": 0.6, "alpha": 1.0, "status_bar_hidden": False, "navigation_hidden": False, "top": "safe", "bottom": "safe",
            "sides": "safe", "top_band": None, "bottom_band": None, "keep_screen_on": False, "soft_input": "auto", "orientation": -1})
        # The content view went into the decor view, MATCH_PARENT both ways.
        decor = config["view"]["$handle"]
        self.assertEqual([handle for handle, _ in self.host.invoked("removeAllViews")], [decor])
        ((handle, (child, params)),) = self.host.invoked("addView")
        self.assertEqual((handle, child["$class"], params["$class"]), (decor, VIEW, PARAMS))

    def test_themes_cover_the_screen_and_unknown_themes_are_refused(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            style = bridge.runtime.jclass("android.R").style
            self.assertEqual((style.Theme_Black_NoTitleBar, style.Theme_Black_NoTitleBar_Fullscreen), (16973833, 16973834))
            self.assertEqual(style.Theme_DeviceDefault_NoActionBar_Fullscreen, 16974122)
            self.assertEqual(bridge.runtime.jclass("android.R").id.content, 0x01020002)
            dialog_class = bridge.runtime.jclass("android.app.Dialog")
            for theme in (style.Theme_Black_NoTitleBar_Fullscreen, style.Theme_Translucent_NoTitleBar, 16974122):
                dialog = dialog_class(None, theme)
                dialog.setContentView(self.view())
                dialog.show()
            for arguments in ((None, 16973835), (None, 1)):
                with self.assertRaises(bridge.UnsupportedAPI):
                    dialog_class(*arguments)
            with self.assertRaises(TypeError):
                dialog_class(None, "theme")
            with self.assertRaises(bridge.UnsupportedAPI):
                dialog_class(None).setContentView("not a view")
            with self.assertRaises(bridge.UnsupportedAPI):
                dialog_class(None).setContentView(17)
        black, translucent, device = (config["window"] for config in self.host.dialogs())
        common = {"width": -1, "height": -1, "inset": 0, "corner_radius": 0, "dim": 0.0, "top": "safe", "bottom": "safe"}
        self.assertEqual({key: black[key] for key in common}, common)
        self.assertEqual((black["background"], black["status_bar_hidden"], black["top_band"]), (-0x1000000, True, -0x1000000))
        self.assertEqual((translucent["background"], translucent["status_bar_hidden"]), (None, False))
        self.assertEqual((device["background"], device["status_bar_hidden"]), (-0xCFCFD0, True))
        self.assertEqual([dialog_class.__ayu_constructs__(a) for a in ([...], [..., ...], [..., 5], [..., 16973834], [])],
                         [True, True, False, True, False])

    def test_set_layout_before_the_content_is_overridden_by_a_floating_theme_as_on_android(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            dialog_class = bridge.runtime.jclass("android.app.Dialog")
            early = dialog_class(None)
            early.getWindow().setLayout(-1, -1)
            early.setContentView(self.view())
            early.show()
            late = dialog_class(None)
            late.setContentView(self.view())
            late.getWindow().setLayout(-1, 300)
            late.getWindow().setGravity(80)
            late.show()
            whole = dialog_class(None, 16974122)
            whole.getWindow().setLayout(200, 100)
            whole.setContentView(self.view())
            whole.show()
        first, second, third = (config["window"] for config in self.host.dialogs())
        self.assertEqual((first["width"], first["height"]), (-2, -2))
        self.assertEqual((second["width"], second["height"], second["gravity"]), (-1, 300, 80))
        self.assertEqual((third["width"], third["height"]), (200, 100))

    def test_listeners_run_posted_after_dismiss_and_cancel(self):
        scope = self.load()
        events = []
        with bridge.runtime.context(scope):
            dialog = bridge.runtime.jclass("android.app.Dialog")(None)
            dialog.setContentView(self.view())
            dialog.setOnShowListener(lambda shown: events.append(("show", shown is dialog)))
            dialog.setOnDismissListener(lambda shown: events.append(("dismiss", shown is dialog)))
            dialog.setOnCancelListener(lambda shown: events.append(("cancel", shown is dialog)))
            dialog.dismiss()
            dialog.show()
            self.assertEqual(events, [], "Android posts the listeners")
        self.assertEqual(self.run_posted(), 1)
        with bridge.runtime.context(scope):
            dialog.dismiss()
            dialog.dismiss()
            self.assertFalse(dialog.isShowing())
            self.assertEqual(events, [("show", True)])
        self.run_posted()
        with bridge.runtime.context(scope):
            dialog.show()
            dialog.cancel()
        self.run_posted()
        self.assertEqual(events, [("show", True), ("dismiss", True), ("show", True), ("cancel", True), ("dismiss", True)])
        self.assertEqual(len(self.host.dismissed), 2)
        self.assertEqual(len(self.host.dialogs()), 2)

    def test_back_goes_to_the_key_listener_first_and_cancels_a_cancelable_dialog(self):
        scope = self.load()
        keys, events, taken = [], [], [True]
        with bridge.runtime.context(scope):
            key_event = bridge.runtime.jclass("android.view.KeyEvent")
            dialog = bridge.runtime.jclass("android.app.Dialog")(None, 16974122)
            dialog.setContentView(self.view())
            dialog.setOnDismissListener(lambda shown: events.append("dismiss"))
            dialog.setOnCancelListener(lambda shown: events.append("cancel"))

            def on_key(shown, code, event):
                keys.append((shown is dialog, code, event.getAction(), event.getKeyCode()))
                return code == key_event.KEYCODE_BACK and event.getAction() == key_event.ACTION_UP and taken[0]
            dialog.setOnKeyListener(on_key)
            dialog.show()
        self.event("back")
        self.assertEqual(keys, [(True, 4, 0, 4), (True, 4, 1, 4)])
        self.assertEqual(self.host.dismissed, [], "the listener took the key")
        taken[0] = False
        self.event("back")
        self.run_posted()
        self.assertEqual((len(self.host.dismissed), events), (1, ["cancel", "dismiss"]))
        # A dialog that is not cancelable ignores Back; a touch outside cancels only a floating one, or when asked.
        with bridge.runtime.context(scope):
            dialog.setOnKeyListener(None)
            dialog.setCancelable(False)
            dialog.show()
        self.event("back")
        self.event("outside")
        self.assertEqual(len(self.host.dismissed), 1)
        with bridge.runtime.context(scope):
            dialog.setCanceledOnTouchOutside(True)
        self.event("outside")
        self.assertEqual(len(self.host.dismissed), 2)
        with bridge.runtime.context(scope):
            floating = bridge.runtime.jclass("android.app.Dialog")(None)
            floating.setContentView(self.view())
            floating.show()
        self.event("outside")
        self.assertEqual(len(self.host.dismissed), 3)
        # Events of a window that is gone are ignored.
        self.event("back")
        self.assertEqual(len(self.host.dismissed), 3)

    def test_a_window_the_host_closed_is_dismissed_not_cancelled(self):
        scope = self.load()
        events = []
        with bridge.runtime.context(scope):
            dialog = bridge.runtime.jclass("android.app.Dialog")(None)
            dialog.setContentView(self.view())
            dialog.setOnDismissListener(lambda shown: events.append("dismiss"))
            dialog.setOnCancelListener(lambda shown: events.append("cancel"))
            dialog.show()
        self.host.showing.clear()
        self.event("closed")
        self.run_posted()
        self.assertEqual((events, self.host.dismissed), (["dismiss"], []))
        with bridge.runtime.context(scope):
            self.assertFalse(dialog.isShowing())
            dialog.dismiss()
            dialog.show()
            self.assertTrue(dialog.isShowing())
        self.assertEqual(len(self.host.dialogs()), 2)


class DialogWindowTests(Case):
    def shown(self, theme=0):
        dialog = bridge.runtime.jclass("android.app.Dialog")(None, theme)
        dialog.setContentView(self.view())
        return dialog, dialog.getWindow()

    def test_flags_and_system_ui_become_what_the_host_renders(self):
        scope = self.load()
        seen = []
        with bridge.runtime.context(scope):
            dialog, window = self.shown()
            window.setLayout(-1, -1)
            window.setBackgroundDrawable(None)
            window.addFlags(P.FLAG_FULLSCREEN | P.FLAG_LAYOUT_NO_LIMITS | P.FLAG_KEEP_SCREEN_ON)
            window.clearFlags(P.FLAG_DIM_BEHIND)
            decor = window.getDecorView()
            decor.setOnSystemUiVisibilityChangeListener(seen.append)
            decor.setSystemUiVisibility(0x1706)
            self.assertEqual(decor.getSystemUiVisibility(), 0x1706)
            dialog.show()
        (config,) = self.host.dialogs()
        window_wire = config["window"]
        self.assertEqual({key: window_wire[key] for key in ("width", "height", "dim", "inset", "background", "status_bar_hidden",
                                                            "navigation_hidden", "top", "bottom", "keep_screen_on")},
                         {"width": -1, "height": -1, "dim": 0.0, "inset": 0, "background": -0x1000000, "status_bar_hidden": True,
                          "navigation_hidden": True, "top": "safe", "bottom": "edge", "keep_screen_on": True})
        self.assertEqual(self.host.invoked("setBackground"), [(config["view"]["$handle"], [None])])
        self.run_posted()
        self.assertEqual(seen, [6], "the bars the window hid, reported once it is on screen")
        # Changes of a showing window reach the host at once; a status bar that is visible gives its area to a layout flag.
        with bridge.runtime.context(scope):
            window.clearFlags(P.FLAG_FULLSCREEN | P.FLAG_KEEP_SCREEN_ON)
            decor.setSystemUiVisibility(0x400)
            window.setStatusBarColor(0xFF112233)
            window.setNavigationBarColor(-16777216)
            window.setDimAmount(0.25)
            window.addFlags(P.FLAG_DIM_BEHIND)
            self.assertEqual(window.getStatusBarColor(), android_window._l.i32(0xFF112233))
        self.run_posted()
        self.assertEqual(seen, [6, 0])
        last = self.host.updates[-1]
        self.assertEqual((last["status_bar_hidden"], last["top"], last["keep_screen_on"], last["dim"]), (False, "edge", False, 0.25))
        self.assertEqual((last["top_band"], last["bottom_band"]), (android_window._l.i32(0xFF112233), -16777216))
        self.assertEqual(len(self.host.updates), 6)

    def test_attributes_take_effect_at_set_attributes(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            dialog, window = self.shown()
            dialog.show()
            attributes = window.getAttributes()
            self.assertIs(attributes, window.getAttributes())
            self.assertEqual((attributes.width, attributes.height, attributes.gravity, attributes.dimAmount), (-2, -2, 17, 0.6))
            attributes.width, attributes.height, attributes.gravity, attributes.x, attributes.y = 300, -2, 80 | 3, 12, 40
            attributes.dimAmount, attributes.alpha, attributes.windowAnimations = 0.3, 0.8, 12345
            attributes.layoutInDisplayCutoutMode = P.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            self.assertEqual(self.host.updates, [], "a field alone changes nothing, as on Android")
            window.setAttributes(attributes)
            window.setSoftInputMode(P.SOFT_INPUT_ADJUST_RESIZE | P.SOFT_INPUT_STATE_HIDDEN)
            window.setWindowAnimations(7)
            window.setDecorFitsSystemWindows(False)
        first, second, third = self.host.updates
        self.assertEqual({key: first[key] for key in ("width", "height", "gravity", "x", "y", "dim", "alpha", "sides", "soft_input")},
                         {"width": 300, "height": -2, "gravity": 83, "x": 12, "y": 40, "dim": 0.3, "alpha": 0.8, "sides": "edge",
                          "soft_input": "auto"})
        self.assertEqual(second["soft_input"], "resize")
        self.assertEqual((third["top"], third["bottom"]), ("edge", "edge"))

    def test_what_ios_cannot_render_is_refused_and_leaves_the_window_as_it_was(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            dialog, window = self.shown()
            for flags in (P.FLAG_SECURE, P.FLAG_NOT_TOUCH_MODAL, P.FLAG_NOT_FOCUSABLE, P.FLAG_BLUR_BEHIND, P.FLAG_SHOW_WHEN_LOCKED,
                          P.FLAG_KEEP_SCREEN_ON | P.FLAG_TURN_SCREEN_ON):
                with self.subTest(flags=flags), self.assertRaises(bridge.UnsupportedAPI) as refused:
                    window.addFlags(flags)
                self.assertIn("FLAG_", str(refused.exception))
            self.assertEqual(window.getAttributes().flags, P.FLAG_DIM_BEHIND)
            # Clearing a flag that is not set is true as it is; natural flags are accepted.
            window.clearFlags(P.FLAG_SECURE)
            window.addFlags(P.FLAG_HARDWARE_ACCELERATED)
            with self.assertRaises(bridge.UnsupportedAPI):
                window.setSoftInputMode(P.SOFT_INPUT_STATE_ALWAYS_VISIBLE)
            self.assertEqual(window.getAttributes().softInputMode, 0)
            attributes = window.getAttributes()
            attributes.screenBrightness = 1.0
            with self.assertRaises(bridge.UnsupportedAPI):
                window.setAttributes(attributes)
            attributes.screenBrightness = -1.0
            with self.assertRaises(bridge.UnsupportedAPI):
                bridge.runtime.jclass("android.app.Dialog")(None).getWindow().requestFeature(8)
            with self.assertRaises(bridge.UnsupportedAPI):
                window.getDecorView().setSystemUiVisibility(0x2000)
            with self.assertRaises(bridge.UnsupportedAPI):
                window.setVolumeControlStream(2)
            window.setVolumeControlStream(3)
            self.assertEqual(dialog.getVolumeControlStream(), 3)
            self.assertFalse(hasattr(window, "setElevation"))
            dialog.show()
        self.assertEqual(self.host.dialogs()[0]["window"]["dim"], 0.6)

    def test_the_decor_view_of_a_dialog_is_a_view_of_the_plugin(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            dialog, window = self.shown()
            self.assertIsNone(bridge.runtime.jclass("android.app.Dialog")(None).getWindow().peekDecorView())
            decor = window.getDecorView()
            self.assertIs(decor, window.getDecorView())
            self.assertIs(decor.getRootView(), decor)
            decor.setPadding(1, 2, 3, 4)
            self.assertEqual(decor.getWidth(), 390)
            self.assertTrue(isinstance(decor, bridge.runtime.jclass("android.view.ViewGroup")))
            self.assertTrue(isinstance(decor, bridge.runtime.jclass(FRAME)))
            self.assertFalse(isinstance(decor, bridge.runtime.jclass(CONTEXT)))
            # A host object is an instance of its own class.
            self.assertTrue(isinstance(self.view(), bridge.runtime.jclass(VIEW)))
            self.assertFalse(isinstance(self.view(), bridge.runtime.jclass(FRAME)))
            self.assertFalse(isinstance("text", bridge.runtime.jclass(VIEW)))
        self.assertEqual([arguments for _, arguments in self.host.invoked("setPadding")], [[1, 2, 3, 4]])


class ActivityWindowTests(Case):
    def test_the_window_of_the_activity_keeps_the_screen_on_and_nothing_else(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            context = self.context()
            window = context.getWindow()
            self.assertIs(window, self.context().getWindow())
            self.assertEqual(window.getContext(), context)
            window.addFlags(P.FLAG_KEEP_SCREEN_ON)
            window.addFlags(P.FLAG_KEEP_SCREEN_ON)
            window.clearFlags(P.FLAG_SECURE)
            window.clearFlags(P.FLAG_KEEP_SCREEN_ON)
            for refused in (lambda: window.addFlags(P.FLAG_FULLSCREEN), lambda: window.addFlags(P.FLAG_SECURE),
                            lambda: window.clearFlags(P.FLAG_LAYOUT_IN_SCREEN), lambda: window.setLayout(1, 1),
                            lambda: window.setSoftInputMode(P.SOFT_INPUT_ADJUST_RESIZE), lambda: window.setStatusBarColor(0),
                            lambda: window.setBackgroundDrawable(None), lambda: window.setDimAmount(0.5),
                            lambda: window.requestFeature(1), lambda: window.setGravity(17)):
                with self.assertRaises(bridge.UnsupportedAPI):
                    refused()
            attributes = window.getAttributes()
            attributes.screenBrightness = 1.0
            with self.assertRaises(bridge.UnsupportedAPI):
                window.setAttributes(attributes)
            self.assertEqual(attributes.screenBrightness, -1.0)
            attributes.flags |= P.FLAG_KEEP_SCREEN_ON
            window.setAttributes(attributes)
        self.assertEqual(self.host.kept, [True, False, True])

    def test_the_decor_view_takes_plugin_views_and_hides_the_applications(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            decor = self.context().getWindow().getDecorView()
            self.assertIs(decor, self.context().getWindow().getDecorView())
            self.assertIs(decor.getRootView(), decor)
            self.assertTrue(isinstance(decor, bridge.runtime.jclass("android.view.ViewGroup")))
            child, params = self.view(), bridge.runtime.jclass(PARAMS)(-1, -1)
            decor.addView(child)
            decor.addView(child, params)
            decor.addView(child, -1, params)
            decor.addView(child, 100, 50)
            with self.assertRaises(bridge.UnsupportedAPI):
                decor.addView(child, 0)
            with self.assertRaises(bridge.UnsupportedAPI):
                decor.addView("not a view")
            decor.removeView(child)
            decor.removeView(None)
            self.assertEqual((decor.getWidth(), decor.getHeight(), decor.getSystemUiVisibility()), (390, 844, 0))
            rect = type("Rect", (), {})()
            decor.getWindowVisibleDisplayFrame(rect)
            self.assertEqual((rect.left, rect.top, rect.right, rect.bottom), (0, 47, 390, 810))
            self.assertIsNotNone(decor.getWindowToken())
            self.assertIs(decor.getWindowToken(), decor.getWindowToken())
            self.host.attached = False
            self.assertIsNone(decor.getWindowToken())
            for name in ("getChildAt", "getChildCount", "findViewById", "findViewWithTag", "setPadding", "setBackground",
                         "setVisibility", "setAlpha", "removeAllViews", "getViewTreeObserver", "setSystemUiVisibility", "getParent",
                         "setOnApplyWindowInsetsListener", "getRootWindowInsets", "animate", "bringChildToFront"):
                with self.subTest(name), self.assertRaises(AttributeError):
                    getattr(decor, name)
            self.assertEqual(decor, bridge.runtime.decode({"$handle": "decor-root", "$class": FRAME}))
            self.assertNotEqual(decor, child)
        adds = [arguments for handle, arguments in self.host.invoked("addView") if handle == "decor-root"]
        self.assertEqual([len(item) for item in adds], [1, 2, 2, 3])
        self.assertEqual(len(self.host.invoked("removeView")), 1)

    def test_orientation_and_volume_stream_requests_of_the_activity(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            context = self.context()
            info = bridge.runtime.jclass("android.content.pm.ActivityInfo")
            self.assertEqual((context.getRequestedOrientation(), context.getVolumeControlStream()), (-1, -0x80000000))
            context.setVolumeControlStream(3)
            context.setRequestedOrientation(info.SCREEN_ORIENTATION_LANDSCAPE)
            self.assertEqual((context.getRequestedOrientation(), context.getVolumeControlStream()), (0, 3))
            for refused in (lambda: context.setRequestedOrientation(info.SCREEN_ORIENTATION_REVERSE_PORTRAIT),
                            lambda: context.setRequestedOrientation(info.SCREEN_ORIENTATION_LOCKED),
                            lambda: context.setVolumeControlStream(2)):
                with self.assertRaises(bridge.UnsupportedAPI):
                    refused()
            dialog = bridge.runtime.jclass("android.app.Dialog")(context, 16974122)
            dialog.setContentView(self.view())
            dialog.show()
            context.setRequestedOrientation(info.SCREEN_ORIENTATION_PORTRAIT)
        self.assertEqual(self.host.dialogs()[0]["window"]["orientation"], 0, "the dialog is held to the orientation asked for")


class WindowServiceTests(Case):
    def test_the_display_is_measured_in_the_unit_of_views(self):
        scope = self.load(imports="from android.graphics import Point\nfrom android.util import DisplayMetrics\n")
        module = scope.module
        with bridge.runtime.context(scope):
            context = self.context()
            manager = context.getSystemService(context.WINDOW_SERVICE)
            self.assertIs(manager, context.getSystemService("window"))
            self.assertIs(manager, context.getWindowManager())
            display = manager.getDefaultDisplay()
            size, real, metrics = module.Point(), module.Point(), module.DisplayMetrics()
            display.getSize(size)
            display.getRealSize(real)
            display.getMetrics(metrics)
            self.assertEqual(((size.x, size.y), (real.x, real.y)), ((390, 810), (390, 844)))
            self.assertEqual((metrics.widthPixels, metrics.heightPixels, metrics.density, metrics.densityDpi), (390, 810, 1.0, 160))
            self.assertEqual((display.getWidth(), display.getHeight(), display.getRotation(), display.getRefreshRate()), (390, 810, 0, 120.0))
            self.host.metrics = {"width": 390}
            with self.assertRaises(bridge.ProtocolError):
                display.getRotation()

    def test_overlay_views_carry_their_window_parameters(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            manager = self.context().getSystemService("window")
            view, params = self.view(FRAME), P()
            params.width, params.height, params.gravity, params.x, params.y = 260, -2, 48 | 3, 65, 150
            params.flags = P.FLAG_NOT_FOCUSABLE | P.FLAG_LAYOUT_NO_LIMITS | P.FLAG_HARDWARE_ACCELERATED
            params.type, params.format = P.TYPE_APPLICATION_OVERLAY, -3
            manager.addView(view, params)
            with self.assertRaises(RuntimeError):
                manager.addView(view, params)
            # As on Android, the window's parameters are the view's layout parameters (a game moves its views through them).
            self.assertIs(view.getLayoutParams(), params)
            view.getLayoutParams().x += 10
            manager.updateViewLayout(view, view.getLayoutParams())
            modal = P(-1, -1, P.TYPE_PHONE, P.FLAG_NOT_TOUCHABLE | P.FLAG_KEEP_SCREEN_ON, -3)
            other = self.view()
            manager.addView(other, modal)
            manager.removeView(view)
            manager.removeViewImmediate(other)
            self.assertIsNot(view.getLayoutParams(), params)
            for missing in (lambda: manager.removeView(view), lambda: manager.updateViewLayout(view, params)):
                with self.assertRaises(ValueError):
                    missing()
            for change, error in ((("flags", P.FLAG_WATCH_OUTSIDE_TOUCH), bridge.UnsupportedAPI), (("type", P.TYPE_STATUS_BAR), bridge.UnsupportedAPI),
                                  (("flags", P.FLAG_DIM_BEHIND), bridge.UnsupportedAPI), (("screenBrightness", 0.5), bridge.UnsupportedAPI),
                                  (("width", -7), ValueError)):
                bad = P(P.TYPE_APPLICATION_OVERLAY, P.FLAG_NOT_FOCUSABLE, -3)
                setattr(bad, *change)
                with self.subTest(change), self.assertRaises(error):
                    manager.addView(self.view(), bad)
            with self.assertRaises(ValueError):
                manager.addView(self.view(), bridge.runtime.jclass(PARAMS)(1, 1))
        kinds = [kind for kind, _ in self.host.overlays]
        self.assertEqual(kinds, ["add", "update", "add", "remove", "remove"])
        first = self.host.overlays[0][1]["params"]
        self.assertEqual(first, {"width": 260, "height": -2, "gravity": 51, "x": 65, "y": 150, "alpha": 1.0, "touchable": True,
                                 "modal": False, "in_screen": True, "clamp": False, "keep_screen_on": False})
        self.assertEqual(self.host.overlays[1][1]["params"]["x"], 75)
        third = self.host.overlays[2][1]["params"]
        # Android: a focusable window without FLAG_NOT_TOUCH_MODAL takes the touches outside it too.
        self.assertEqual((third["touchable"], third["modal"], third["in_screen"], third["clamp"], third["keep_screen_on"]),
                         (False, True, False, True, True))

    def test_the_services_need_their_operations(self):
        self.host.capabilities["operations"] = [item for item in self.host.capabilities["operations"] if not item.startswith(("window.", "audio."))]
        scope = self.load()
        with bridge.runtime.context(scope):
            context = self.context()
            for refused in (lambda: context.getSystemService("window"), lambda: context.getSystemService("audio"),
                            lambda: context.getWindow(), lambda: context.getWindowManager()):
                with self.assertRaises((bridge.UnsupportedAPI, AttributeError)):
                    refused()
            with self.assertRaises(bridge.UnsupportedAPI):
                bridge.runtime.jclass("android.app.Dialog")
            # The constants need no host.
            self.assertEqual(bridge.runtime.jclass("android.media.AudioManager").STREAM_MUSIC, 3)
            self.assertEqual(bridge.runtime.jclass("android.view.Window").FEATURE_NO_TITLE, 1)


class AudioManagerTests(Case):
    def test_the_media_volume_is_read_in_the_steps_of_the_volume_keys(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            audio_class = bridge.runtime.jclass("android.media.AudioManager")
            manager = self.context().getSystemService("audio")
            self.assertIsInstance(manager, audio_class)
            self.assertEqual((audio_class.STREAM_MUSIC, audio_class.STREAM_NOTIFICATION, audio_class.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK,
                              audio_class.AUDIOFOCUS_REQUEST_GRANTED, audio_class.USE_DEFAULT_STREAM_TYPE), (3, 5, 3, 1, -2147483648))
            self.assertEqual((manager.getStreamMaxVolume(3), manager.getStreamMinVolume(3), manager.getStreamVolume(3)), (16, 0, 8))
            self.host.volume = 1
            self.assertEqual(manager.getStreamVolume(audio_class.STREAM_MUSIC), 16)
            for refused in (lambda: manager.getStreamVolume(audio_class.STREAM_RING), lambda: manager.getStreamMaxVolume(5)):
                with self.assertRaises(bridge.UnsupportedAPI):
                    refused()
            for name in ("setStreamVolume", "adjustStreamVolume", "getRingerMode", "setRingerMode", "dispatchMediaKeyEvent", "isMusicActive",
                         "playSoundEffect", "getDevices", "setMode"):
                with self.subTest(name), self.assertRaises(AttributeError):
                    getattr(manager, name)
            self.host.volume = 7
            with self.assertRaises(bridge.ProtocolError):
                manager.getStreamVolume(3)
            with self.assertRaises(bridge.UnsupportedAPI):
                audio_class()

    def test_audio_focus_is_requested_reported_and_abandoned(self):
        scope = self.load()
        heard = []
        with bridge.runtime.context(scope):
            audio_class = bridge.runtime.jclass("android.media.AudioManager")
            manager = self.context().getSystemService("audio")

            class Listener(audio_class.OnAudioFocusChangeListener):
                def onAudioFocusChange(self, change):
                    heard.append(change)
            listener = Listener()
            self.assertEqual(manager.requestAudioFocus(listener, audio_class.STREAM_MUSIC, audio_class.AUDIOFOCUS_GAIN), 1)
            self.assertEqual(manager.requestAudioFocus(None, 3, 3), 1)
            with self.assertRaises(ValueError):
                manager.requestAudioFocus(listener, 3, 9)
            with self.assertRaises(bridge.UnsupportedAPI):
                manager.requestAudioFocus(object())
        first, second = self.host.focus
        self.assertEqual((first["gain"], set(first), second), (True, {"gain", "on_change"}, {"gain": True}))
        # The second request replaced the listener: the first one hears nothing any more.
        with self.assertRaises(Exception):
            ui.invoke("sample", first["on_change"], [-2])
        with bridge.runtime.context(scope):
            self.assertEqual(manager.requestAudioFocus(listener, 3, 1), 1)
        ui.invoke("sample", self.host.focus[-1]["on_change"], [-2])
        ui.invoke("sample", self.host.focus[-1]["on_change"], [1])
        self.assertEqual(heard, [-2, 1])
        with bridge.runtime.context(scope):
            self.assertEqual(manager.abandonAudioFocus(listener), 1)
            self.host.granted = False
            self.assertEqual(manager.requestAudioFocus(listener, 3, 1), 0)
        self.assertEqual(self.host.focus[-2], {"gain": False})


class StaticWindowUsesTests(Case):
    def scan(self, source):
        return android_window.static_window_uses(ast.parse(source))

    def test_the_applications_decor_view_is_closed_to_tree_walking(self):
        self.assertEqual(self.scan("decor = activity.getWindow().getDecorView()\ndecor.addView(mine, lp)\ndecor.removeView(mine)\n"
                                   "w = decor.getWidth()\ndecor.post(run)\n"), ["getDecorView()", "getWindow()"])
        walked = self.scan("root = act.getWindow().getDecorView()\nfor i in range(root.getChildCount()):\n    root.getChildAt(i)\n"
                           "root.findViewById(5)\nroot.draw(canvas)\nroot.setPadding(0, 0, 0, 0)\n")
        # ``draw`` is the window's picture where the host gives one (``window.snapshot``), a blocker elsewhere.
        self.assertEqual(walked, ["getDecorView()", "getDecorView().draw()", "getDecorView().findViewById", "getDecorView().getChildAt",
                                  "getDecorView().getChildCount", "getDecorView().setPadding", "getWindow()"])
        # Followed through attributes of self, the plugin's own functions and their results, a root view and a list.
        source = ("class P:\n"
                  "    def start(self, act):\n        self.decor = act.getWindow().getDecorView()\n        self.apply(self.decor.getRootView())\n"
                  "    def apply(self, view):\n        view.getChildCount()\n"
                  "    def find(self):\n        return get_last_fragment().getParentActivity().getWindow().getDecorView()\n"
                  "    def use(self):\n        self.find().findViewWithTag('x')\n        for root in [self.find()]:\n            root.invalidate()\n"
                  "            root.getViewTreeObserver()\n")
        self.assertEqual(self.scan(source), ["getDecorView()", "getDecorView().findViewWithTag", "getDecorView().getChildCount",
                                             "getDecorView().getViewTreeObserver", "getWindow()"])

    def test_the_window_of_a_dialog_takes_more_than_the_applications(self):
        dialog = ("dialog = Dialog(ctx)\nwindow = dialog.getWindow()\nwindow.setLayout(-1, -1)\nwindow.setBackgroundDrawable(None)\n"
                  "window.addFlags(LP.FLAG_KEEP_SCREEN_ON | LP.FLAG_FULLSCREEN)\nwindow.getDecorView().setSystemUiVisibility(5894)\n"
                  "window.getDecorView().getChildAt(0)\nwindow.setSoftInputMode(LP.SOFT_INPUT_ADJUST_RESIZE)\n")
        self.assertEqual(self.scan(dialog), [])
        self.assertEqual(self.scan(dialog.replace("Dialog(ctx)", 'self.classes["Dialog"](ctx, 16974122)')), [])
        self.assertEqual(self.scan('D = find_class("android.app.Dialog")\nd = D(ctx)\nd.getWindow().setGravity(17)\n'), [])
        self.assertEqual(self.scan("d = Dialog(ctx)\nw = d.getWindow()\nw.addFlags(LP.FLAG_SECURE | LP.FLAG_NOT_TOUCH_MODAL)\nw.setElevation(4)\n"
                                   "w.setSoftInputMode(LP.SOFT_INPUT_STATE_ALWAYS_VISIBLE)\n"),
                         ["Dialog.getWindow().addFlags(FLAG_NOT_TOUCH_MODAL)", "Dialog.getWindow().addFlags(FLAG_SECURE)",
                          "Dialog.getWindow().setElevation", "Dialog.getWindow().setSoftInputMode(SOFT_INPUT_STATE_ALWAYS_VISIBLE)"])
        # A window that is not certainly a dialog's is held to what the application's window gives.
        self.assertEqual(self.scan("w = something.getWindow()\nw.setLayout(-1, -1)\nw.addFlags(LP.FLAG_KEEP_SCREEN_ON)\nw.addFlags(LP.FLAG_FULLSCREEN)\n"),
                         ["getWindow()", "getWindow().addFlags(FLAG_FULLSCREEN)", "getWindow().setLayout"])

    def test_the_services_and_overlay_flags(self):
        self.assertEqual(self.scan("wm = ctx.getSystemService(Context.WINDOW_SERVICE)\nd = wm.getDefaultDisplay()\nd.getSize(p)\nd.getRealMetrics(m)\n"
                                   "lp = WindowManager.LayoutParams()\nlp.flags = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE | X.FLAG_LAYOUT_NO_LIMITS\n"
                                   "wm.addView(v, lp)\nwm.updateViewLayout(v, lp)\nwm.removeView(v)\n"), [])
        self.assertEqual(self.scan("self.wm = ctx.getSystemService('window')\nself.wm.getCurrentWindowMetrics()\nself.wm.getDefaultDisplay().getCutout()\n"
                                   "p = WindowManager.LayoutParams()\np.flags |= LP.FLAG_WATCH_OUTSIDE_TOUCH\n"
                                   "WLP = find_class('android.view.WindowManager$LayoutParams')\nq = WLP()\nq.flags = WLP.FLAG_DIM_BEHIND | 8\n"),
                         ["WindowManager.LayoutParams.flags(FLAG_DIM_BEHIND)", "WindowManager.LayoutParams.flags(FLAG_WATCH_OUTSIDE_TOUCH)",
                          "getDefaultDisplay().getCutout", "getSystemService(window).getCurrentWindowMetrics"])
        self.assertEqual(self.scan("am = ctx.getSystemService(Context.AUDIO_SERVICE)\nam.getStreamVolume(3)\nam.setStreamVolume(3, 5, 0)\n"
                                   "am.dispatchMediaKeyEvent(e)\nam.requestAudioFocus(None, 3, 1)\n"),
                         ["getSystemService(audio).dispatchMediaKeyEvent", "getSystemService(audio).setStreamVolume"])

    def test_preflight_reports_the_labels_and_the_operations(self):
        body = ("    def on_plugin_load(self):\n        root = self.activity.getWindow().getDecorView()\n        root.getChildAt(0)\n"
                "        self.manager.getSystemService('audio').setStreamVolume(3, 1, 0)\n")
        report = json.loads(bridge.preflight_plugin_json(fixtures.source("windows", body)))
        self.assertEqual([item["detail"] for item in report["blockers"]],
                         ["sdk.unprovided_member (getDecorView().getChildAt)", "sdk.unprovided_member (getSystemService(audio).setStreamVolume)"])
        self.host.capabilities["operations"] = [item for item in self.host.capabilities["operations"] if not item.startswith(("window.", "audio."))]
        report = json.loads(bridge.preflight_plugin_json(fixtures.source("windows", body)))
        self.assertEqual(sorted(item["detail"] for item in report["blockers"]),
                         ["audio.volume (getSystemService(audio))", "sdk.unprovided_member (getDecorView().getChildAt)",
                          "sdk.unprovided_member (getSystemService(audio).setStreamVolume)", "window.decor (getDecorView())",
                          "window.decor (getWindow())"])
        self.assertEqual(operations.WINDOW, (("window.decor", "window.metrics", "window.keep_screen_on"),))
        self.assertEqual(set(operations.WINDOW[0]), set(android_window.WINDOW_OPERATIONS))
        self.assertEqual(set(operations.OVERLAYS[0]), set(android_window.OVERLAY_OPERATIONS))
        self.assertEqual(set(operations.AUDIO[0]), set(android_window.AUDIO_OPERATIONS))
        self.assertEqual(javalib.missing_operations("android.app.Dialog", []), ("ui.present", "window.dialog.update", "scheduler.schedule"))
