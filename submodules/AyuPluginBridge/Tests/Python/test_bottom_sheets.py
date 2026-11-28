"""``BottomSheet``, its ``Builder``, ``QRCodeBottomSheet`` and ``NumberPicker.setFormatter``; fake host only."""
from __future__ import annotations

import json
import sys

import test_sdkport_ui as ui

import ayu_bridge as bridge

SHEET = "org.telegram.ui.ActionBar.BottomSheet"
QR = "org.telegram.ui.Components.QRCodeBottomSheet"
PICKERS = ("android.widget.NumberPicker", "org.telegram.ui.Components.NumberPicker")
CONTEXT = "android.content.Context"
THEME = "org.telegram.ui.ActionBar.Theme"


class SheetHost(ui.UIHost):
    """The fake UI host with the picker classes, a context class and, on request, theme colours."""

    def __init__(self):
        super().__init__()
        self.capabilities["classes"] += [*PICKERS, CONTEXT]
        self.picker_calls = []
        self.colors = None

    def themed(self, colors):
        self.capabilities["classes"].append(THEME)
        self.colors = colors

    def perform(self, request):
        operation, arguments = request["operation"], request["arguments"]
        target = arguments.get("target", {}) if isinstance(arguments, dict) else {}
        if operation == "java.member" and target.get("class_name") == THEME:
            if arguments["name"] == "getColor":
                return {"kind": "method"}
            if arguments["name"] in self.colors:
                return {"kind": "field", "value": arguments["name"]}
            raise bridge.UnsupportedAPI("Undeclared theme key")
        if operation == "java.invoke" and target.get("class_name") == THEME:
            return self.colors[arguments["args"][0]]
        if target.get("$class") in PICKERS:
            if operation == "java.member" and arguments["name"] in ("setFormatterSource", "setFormattedValues"):
                return {"kind": "method"}
            if operation == "java.invoke":
                self.picker_calls.append((arguments["name"], arguments["args"]))
                return None
        return super().perform(request)

    def sheets(self):
        return self.presented("sheet")


class Case(ui.Case):
    def setUp(self):
        super().setUp()
        self.host = SheetHost()
        sys.modules["_ayu_host"].dispatch = self.host.dispatch

    def view(self, name="android.view.View"):
        return bridge.runtime.jclass(name)()


class BottomSheetTests(Case):
    def test_a_builder_describes_the_sheet_and_show_presents_it_once(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            sheet_class = bridge.runtime.jclass(SHEET)
            builder = sheet_class.Builder(None)
            self.assertIs(builder.setApplyTopPadding(False), builder)
            self.assertIs(builder.setApplyBottomPadding(False), builder)
            root = self.view()
            self.assertIs(builder.setCustomView(root), builder)
            self.assertIs(builder.getCustomView(), root)
            sheet = builder.create()
            self.assertIs(sheet, builder.bottomSheet)
            self.assertIsInstance(sheet, sheet_class)
            self.assertEqual((sheet.isShowing(), sheet.isDismissed()), (False, False))
            sheet.show()
            sheet.show()
            self.assertTrue(sheet.isShowing())
        (config,) = self.host.sheets()
        self.assertEqual(set(config), {"context", "view", "apply_top_padding", "apply_bottom_padding", "on_dismiss"})
        self.assertEqual((config["view"]["$class"], config["apply_top_padding"], config["apply_bottom_padding"]),
                         ("android.view.View", False, False))

    def test_the_dismiss_listeners_run_when_the_host_reports_the_sheet_gone(self):
        scope = self.load()
        events = []
        with bridge.runtime.context(scope):
            sheet = bridge.runtime.jclass(SHEET)(None, True)
            sheet.setCustomView(self.view())
            sheet.setOnDismissListener(lambda dialog: events.append(("dismiss", dialog is sheet)))
            sheet.setOnHideListener(lambda dialog: events.append(("hide", dialog is sheet)))
            sheet.show()
            before = len(scope.callbacks)
            sheet.dismiss()
            sheet.dismiss()
            # Android: the hide listener at once, the dismiss listener after the closing animation.
            self.assertEqual(events, [("hide", True)])
            self.assertEqual((sheet.isShowing(), sheet.isDismissed()), (False, True))
        self.assertEqual(len(self.host.dismissed), 1)
        ui.invoke("sample", self.host.sheets()[0]["on_dismiss"])
        self.assertEqual(events, [("hide", True), ("dismiss", True)])
        self.assertEqual(len(scope.callbacks), before - 1, "The report releases the presentation's callback")

        # The user closes the next presentation (a swipe or a tap outside): both listeners on the report.
        del events[:]
        with bridge.runtime.context(scope):
            sheet.show()
            self.assertEqual((sheet.isShowing(), sheet.isDismissed()), (True, False))
        self.host.showing.clear()
        ui.invoke("sample", self.host.sheets()[1]["on_dismiss"])
        self.assertEqual(events, [("hide", True), ("dismiss", True)])
        with bridge.runtime.context(scope):
            self.assertEqual((sheet.isShowing(), sheet.isDismissed()), (False, True))
            sheet.dismiss()
        self.assertEqual(len(self.host.dismissed), 1, "A sheet that is gone is not dismissed again")

    def test_runnable_and_listener_objects_are_dismiss_listeners_too(self):
        scope = self.load()
        events = []

        class Listener:
            def onDismiss(self, dialog):
                events.append("listener")

        with bridge.runtime.context(scope):
            sheet = bridge.runtime.jclass(SHEET)(None, False, None)
            sheet.setTitle("Only a title")
            sheet.setOnDismissListener(lambda: events.append("runnable"))
            sheet.setOnHideListener(Listener())
            with self.assertRaises(TypeError):
                sheet.setOnDismissListener(5)
            sheet.show()
        ui.invoke("sample", self.host.sheets()[0]["on_dismiss"])
        self.assertEqual(events, ["listener", "runnable"])

    def test_items_report_the_clicked_row_before_the_dismissal(self):
        scope = self.load()
        events = []
        with bridge.runtime.context(scope):
            builder = bridge.runtime.jclass(SHEET).Builder(None, False)
            builder.setTitle("Pick", True).setItems(["One", None, "Three"], lambda dialog, which: events.append(("click", which)))
            sheet = builder.show()
            sheet.setOnDismissListener(lambda dialog: events.append("dismiss"))
            with self.assertRaises(bridge.UnsupportedAPI):
                bridge.runtime.jclass(SHEET).Builder(None).setItems(["One"], [1], None)
            with self.assertRaises(ValueError):
                bridge.runtime.jclass(SHEET).Builder(None).setItems([], None)
        (config,) = self.host.sheets()
        self.assertEqual((config["title"], config["big_title"], config["items"]), ("Pick", True, ["One", None, "Three"]))
        ui.invoke("sample", config["on_item"], [2])
        ui.invoke("sample", config["on_dismiss"])
        self.assertEqual(events, [("click", 2), "dismiss"])

    def test_theme_colours_and_switches_reach_the_host(self):
        self.host.themed({"key_dialogBackground": -14606047, "key_dialogTextGray2": -9079435, "key_dialogTextBlack": -1})
        scope = self.load()
        with bridge.runtime.context(scope):
            sheet_class = bridge.runtime.jclass(SHEET)
            sheet = sheet_class.Builder(None).setTitle("Title").setCustomView(self.view(), 17).create()
            sheet.setCanDismissWithSwipe(False)
            sheet.setCanDismissWithTouchOutside(False)
            self.assertIs(sheet.setDimBehind(False), sheet)
            sheet.fixNavigationBar()
            sheet.setDimBehindAlpha(120)
            sheet.setCancelable(False)
            with self.assertRaises(TypeError):
                sheet.setDimBehindAlpha(300)
            sheet.setFocusable(True)
            self.assertTrue(sheet.isFocusable())
            sheet.show()
            tinted = sheet_class.Builder(None, 0xFF102030)
            tinted.setItems(["Row"], None).show()
        plain, colored = self.host.sheets()
        self.assertEqual((plain["background"], plain["title_color"]), (-14606047, -9079435))
        self.assertEqual((plain["dim"], plain["dim_alpha"], plain["swipe_dismiss"], plain["outside_dismiss"]), (False, 120, False, False))
        self.assertNotIn("apply_top_padding", plain)
        self.assertEqual((colored["background"], colored["text_color"]), (-15720400, -1))

    def test_what_the_host_sheet_cannot_do_is_refused(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            sheet_class = bridge.runtime.jclass(SHEET)
            with self.assertRaises(bridge.UnsupportedAPI):
                sheet_class(None, False).show()
            with self.assertRaises(bridge.UnsupportedAPI):
                sheet_class(None, False, object())
            with self.assertRaises(TypeError):
                sheet_class(None, "focus")
            with self.assertRaises(bridge.UnsupportedAPI):
                sheet_class(None, False).setCustomView("not a view")
            sheet = sheet_class(None, False)
            sheet.setCustomView(self.view())
            sheet.show()
            with self.assertRaises(bridge.UnsupportedAPI):
                sheet.setTitle("changed on screen")
            for name in ("getContainer", "getSheetContainer", "setAllowNestedScroll", "setDelegate", "getTitleView"):
                self.assertFalse(hasattr(sheet, name), name)
        self.assertEqual(len(self.host.sheets()), 1)
        self.assertEqual([sheet_class.__ayu_constructs__(a) for a in ([...], [..., True], [..., True, None], [..., True, ..., 5])],
                         [False, True, True, False])


class QRCodeSheetTests(Case):
    def context(self):
        return bridge.runtime.jclass(CONTEXT)()

    def test_the_android_constructor_presents_the_code_with_its_buttons(self):
        self.host.themed({"key_dialogBackground": -1, "key_windowBackgroundWhiteBlackText": -16777216,
                          "key_windowBackgroundWhiteGrayText": -8355712, "key_featuredStickers_addButton": -11491093,
                          "key_featuredStickers_buttonText": -1})
        scope = self.load()
        with bridge.runtime.context(scope):
            qr_class = bridge.runtime.jclass(QR)
            self.assertTrue(issubclass(qr_class, bridge.runtime.jclass(SHEET)))
            context = self.context()
            # What a plugin that does not know the signature tries first: each must fail, not present.
            for arguments in ((object(), "T", "https://t.me/x", "", False), (context, "T", "https://t.me/x", False),
                              (context, "T", "https://t.me/x"), (context, "https://t.me/x"), ("https://t.me/x",),
                              (None, "T", "https://t.me/x", "", False), (context, "T", 5, "", False)):
                with self.assertRaises(TypeError):
                    qr_class(*arguments)
            with self.assertRaises(bridge.UnsupportedAPI):
                qr_class(context, "T", "", "", False)
            sheet = qr_class(context, "Synthetic", "https://t.me/synthetic", "", False)
            with self.assertRaises(bridge.UnsupportedAPI):
                sheet.setCustomView(self.view())
            self.assertFalse(hasattr(sheet, "setCenterImage"))
            sheet.show()
            qr_class(context, None, "tg://resolve?domain=synthetic", "Scan me", True, None).show()
        first, second = self.host.sheets()
        self.assertEqual(first["qr"], {"link": "https://t.me/synthetic", "help": "", "share_title": "Share QR Code"})
        self.assertEqual((first["title"], first["big_title"], first["title_color"]), ("Synthetic", True, -16777216))
        self.assertEqual((first["accent"], first["accent_text"], first["secondary_text_color"]), (-11491093, -1, -8355712))
        self.assertNotIn("view", first)
        self.assertEqual(second["qr"], {"link": "tg://resolve?domain=synthetic", "help": "Scan me",
                                        "share_title": "Share QR Code", "share_link_title": "Share Link"})
        self.assertNotIn("title", second)
        self.assertEqual([qr_class.__ayu_constructs__(a) for a in ([...] * 4, [...] * 5, [...] * 5 + [None], [...] * 6)],
                         [False, True, True, True])


class FormatterTests(Case):
    def test_the_formatter_answers_a_window_of_values(self):
        scope = self.load()
        from java import dynamic_proxy
        with bridge.runtime.context(scope):
            for name in PICKERS:
                picker_class = bridge.runtime.jclass(name)
                formatter_class = picker_class.Formatter
                self.assertIs(formatter_class, bridge.runtime.jclass(name + "$Formatter"))

                class Month(dynamic_proxy(formatter_class)):
                    def format(self, value):
                        return "m%d" % (value % 12)

                picker = picker_class()
                del self.host.picker_calls[:]
                before = len(scope.callbacks)
                picker.setFormatter(Month())
                (name_, (source,)), = self.host.picker_calls
                self.assertEqual(name_, "setFormatterSource")
                # The host asks with the view, the first value, the count and its token.
                ui.invoke("sample", source, [{"$handle": picker._handle, "$class": name}, 10, 4, 7])
                self.assertEqual(self.host.picker_calls[-1], ("setFormattedValues", [10, ["m10", "m11", "m0", "m1"], 7]))

                # A plain callable is a formatter too; the previous window function is released.
                picker.setFormatter(lambda value: None if value == 1 else "x" * 600 if value == 2 else value)
                self.assertEqual(len(scope.callbacks), before + 1)
                with self.assertRaises(bridge.BridgeError):
                    ui.invoke("sample", source, [{"$handle": picker._handle, "$class": name}, 10, 4, 7])
                source = self.host.picker_calls[-1][1][0]
                ui.invoke("sample", source, [{"$handle": picker._handle, "$class": name}, 0, 3, 8])
                labels = self.host.picker_calls[-1][1][1]
                self.assertEqual((labels[0], labels[1], len(labels[2])), ("0", "", 512))

                picker.setFormatter(None)
                self.assertEqual(self.host.picker_calls[-1], ("setFormatterSource", [None]))
                self.assertEqual(len(scope.callbacks), before)
                with self.assertRaises(TypeError):
                    picker.setFormatter(5)

    def test_preflight_knows_the_served_member_and_the_local_interface(self):
        for name in PICKERS:
            self.host.capabilities.setdefault("members", {"version": 1, "classes": {}})["classes"][name] = {
                "constructor": True, "methods": ["setValue", "getValue", "setFormatterSource", "setFormattedValues"], "fields": [],
                "writable_fields": [], "static_methods": [], "static_fields": [], "results": {}}
        body = ("    def on_plugin_load(self):\n"
                "        from java import dynamic_proxy\n"
                "        from org.telegram.ui.Components import NumberPicker\n"
                "        from org.telegram.ui.ActionBar import BottomSheet\n"
                "        class Fmt(dynamic_proxy(NumberPicker.Formatter)):\n"
                "            def format(self, v):\n"
                "                return str(v)\n"
                "        picker = NumberPicker(None, None)\n"
                "        picker.setFormatter(Fmt())\n"
                "        picker.setValue(3)\n"
                "        builder = BottomSheet.Builder(None, False, None)\n"
                "        builder.setApplyTopPadding(False)\n"
                "        builder.setCustomView(picker)\n"
                "        builder.create().show()\n")
        report = json.loads(bridge.preflight_plugin_json(ui.fixtures.source(body=body)))
        self.assertEqual(report["blockers"], [])
        # A member nothing provides is a blocker wherever preflight knows the receiver, the sheet a builder returns included.
        refused = body.replace("picker.setValue(3)", "picker.setSelectionDividerHeight(3)").replace(
            "builder.setApplyTopPadding(False)", "builder.setDelegate(None)").replace(
            "builder.create().show()", "sheet = builder.create()\n        sheet.setAllowNestedScroll(False)\n        sheet.show()")
        report = json.loads(bridge.preflight_plugin_json(ui.fixtures.source(body=refused)))
        self.assertEqual(sorted(item["detail"] for item in report["blockers"] if item["code"] == "MEMBER"),
                         ["org.telegram.ui.ActionBar.BottomSheet$Builder.setDelegate",
                          "org.telegram.ui.ActionBar.BottomSheet.setAllowNestedScroll",
                          "org.telegram.ui.Components.NumberPicker.setSelectionDividerHeight"])
