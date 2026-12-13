"""The ``small`` lane: members of the input field and the plugin list screen that ``shortcuts`` uses."""
from __future__ import annotations

import json
import os
import tempfile
import time
import types
import unittest
from unittest.mock import patch

import test_android_media_extractor as extractor_case
import test_android_window as window_case
import test_telegram_actions as actions_case
import test_bottom_sheets as sheets_case
import test_sdkport_ui as ui_case
import test_threads_looper as looper_case
import test_threads_model as model
import test_telegram_host as telegram
import test_wave9_notifications as notifications_case
from pymembers_fixtures import CONTEXT, HostCase, entry  # puts the SDK on the path
import _ayu_javalib as javalib
import ayu_bridge as bridge
from _ayu_javalib import android_text
from _ayu_javalib import concurrency as jc

BOLD, EDIT = "org.telegram.ui.Components.EditTextBoldCursor", "android.widget.EditText"
MANAGER = "com.exteragram.messenger.plugins.ui.PluginsActivity"
FLOW = ("from java import jclass\n"
        "from com.exteragram.messenger.plugins.ui import PluginSettingsActivity, PluginsActivity\n")
# The input dialog of the plugin, without the listener the host cannot serve yet.
BODY = ("    def on_plugin_load(self):\n"
        "        self.field = None\n"
        "    def ask(self, context):\n"
        "        Field = jclass('org.telegram.ui.Components.EditTextBoldCursor')\n"
        "        field = Field(context)\n"
        "        field.setText('value')\n"
        "        field.setHintColor(0x7F112233)\n"
        "        field.setSelection(field.length())\n"
        "        self.field = field\n"
        "    def manager(self, fragment):\n"
        "        fragment.presentFragment(PluginsActivity())\n")


class InputFieldMemberTests(HostCase):
    def setUp(self):
        super().setUp()
        self.operations("ui.text_read", "ui.text_replace", "plugins.settings", "plugins.list")
        self.text, self.hints = "a\U0001F600b", []
        table = entry(constructor=True, methods=["getText", "setText", "setHintTextColor", "setSelection"])
        self.declare(BOLD, {"setHintTextColor": lambda target, args: self.hints.append(args)}, table)
        self.declare(EDIT, {}, table)
        perform = self.host.perform

        def reading(request):
            if request["operation"] == "ui.text_read":
                return self.text
            return perform(request)

        self.host.perform = reading

    def test_the_members_are_served_for_the_field_classes_android_declares_them_on(self):
        self.assertIs(javalib.host_member(BOLD, "length")[0], android_text._field_length)
        self.assertIs(javalib.host_member(EDIT, "length")[0], android_text._field_length)
        self.assertIs(javalib.host_member(BOLD, "setHintColor")[0], android_text._set_hint_color)
        # ``setHintColor`` is EditTextBoldCursor's own; the plain field has ``setHintTextColor``.
        self.assertIsNone(javalib.host_member(EDIT, "setHintColor"))

    def test_length_counts_utf16_units_of_the_live_text(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            field = self.reference(BOLD, "field")
            self.assertEqual(field.length(), 4)
            self.text = ""
            self.assertEqual(field.length(), 0)
            with self.assertRaises(TypeError):
                field.length(1)

    def test_the_hint_colour_reaches_the_placeholder(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            field = self.reference(BOLD, "field")
            field.setHintColor(0x7F112233)
            self.assertEqual(self.hints, [[0x7F112233]])
            for wrong in ((), ("red",), (1, 2)):
                with self.assertRaises(TypeError):
                    field.setHintColor(*wrong)
        self.assertEqual(len(self.hints), 1)

    def test_the_flow_of_the_plugin_has_no_blocker_left(self):
        found = self.blockers(FLOW, BODY)
        for kind, detail in found:
            self.assertFalse(detail.endswith(("PluginsActivity", ".length", ".setHintColor")), (kind, detail))
        self.operations("ui.present")
        listening = BODY + ("    def show(self, dialog):\n"
                            "        AlertDialog = jclass('org.telegram.ui.ActionBar.AlertDialog')\n"
                            "        AlertDialog.Builder(None).create().setOnShowListener(None)\n")
        self.assertNotIn(("MEMBER", "org.telegram.ui.ActionBar.AlertDialog.setOnShowListener"), self.blockers(FLOW, listening))


DIALOG, FRAME = "org.telegram.ui.ActionBar.AlertDialog", "android.widget.FrameLayout"
FRAGMENT = "org.telegram.ui.ActionBar.BaseFragment"
DIALOG_IMPORTS = "from org.telegram.ui.ActionBar import AlertDialog\n"
# The text input dialog of ``shortcuts``, statement for statement; the value goes to the plugin's own settings
# instead of another plugin's.
INPUT_IMPORTS = "from java import jclass, dynamic_proxy\n"
INPUT_BODY = """\
    def on_plugin_load(self):
        self.events, self.dialog = [], None
    def ask(self, fragment, context, key):
        AlertDialog = jclass('org.telegram.ui.ActionBar.AlertDialog')
        Field = jclass('org.telegram.ui.Components.EditTextBoldCursor')
        Frame = jclass('android.widget.FrameLayout')
        Click = dynamic_proxy(jclass('android.content.DialogInterface$OnClickListener'))
        Show = dynamic_proxy(jclass('android.content.DialogInterface$OnShowListener'))
        Gone = dynamic_proxy(jclass('android.content.DialogInterface$OnDismissListener'))
        plugin, frame, field = self, Frame(context), Field(context)
        field.setText(str(self.get_setting(key, '') or ''))
        frame.addView(field)
        class Save(Click):
            def onClick(self, dialog, which):
                value = field.getText().toString()
                plugin.set_setting(key, value)
                plugin.events.append(('saved', value, dialog is plugin.dialog, which))
        builder = AlertDialog.Builder(context)
        builder.setTitle('Text value')
        builder.makeCustomMaxHeight()
        builder.setView(frame)
        builder.setWidth(292)
        builder.setPositiveButton('Save', Save())
        builder.setNegativeButton('Cancel', None)
        class Shown(Show):
            def onShow(self, dialog):
                field.requestFocus()
                field.setSelection(field.length())
                plugin.events.append(('shown', dialog is plugin.dialog))
        class Dismissed(Gone):
            def onDismiss(self, dialog):
                plugin.events.append(('dismissed', dialog is plugin.dialog))
        self.dialog = builder.create()
        self.dialog.setOnShowListener(Shown())
        self.dialog.setOnDismissListener(Dismissed())
        try:
            fragment.showDialog(self.dialog)
        except Exception:
            self.dialog.show()
"""


class ShowListenerTests(HostCase):
    """``AlertDialog.setOnShowListener``: the host's report that the custom-view dialog is on screen."""

    def setUp(self):
        super().setUp()
        self.operations("ui.present", "ui.text_read", "ui.text_replace")
        self.showing, self.field, self.text = [], [], "old"
        self.declare(DIALOG, {"isShowing": lambda target, args: target["$handle"] in self.showing,
                              "dismiss": lambda target, args: self.showing.remove(target["$handle"])},
                     entry(methods=["dismiss", "getClass", "isShowing"]))
        self.declare(CONTEXT)
        self.declare(FRAGMENT, None, entry(methods=["getParentActivity"]))
        self.declare(FRAME, {"addView": lambda target, args: None}, entry(constructor=True, methods=["addView"]))

        def note(name):
            return lambda target, args: self.field.append((name, args))

        def typed(target, args):
            self.text = args[0]

        self.declare(BOLD, {"setText": typed, "requestFocus": note("requestFocus"), "setSelection": note("setSelection")},
                     entry(constructor=True, methods=["getText", "setText", "requestFocus", "setSelection"]))
        perform = self.host.perform

        def presenting(request):
            if request["operation"] == "ui.present" and request["arguments"]["kind"] == "alert":
                handle = "dialog-" + str(len(self.host.requests))
                self.host.handles[handle] = (request["plugin_id"], [])
                self.showing.append(handle)
                return {"$handle": handle, "$class": DIALOG}
            if request["operation"] == "ui.text_read":
                return self.text
            return perform(request)

        self.host.perform = presenting

    def presented(self):
        return [item["arguments"]["config"] for item in self.host.requests if item["operation"] == "ui.present"]

    def report(self, callback, *arguments):
        return bridge.invoke_callback_json(json.dumps({
            "version": 1, "plugin_id": "sample", "callback_id": callback["$callback"], "arguments": list(arguments)}))

    def test_the_listener_runs_on_the_hosts_report_not_inside_show(self):
        scope = self.load(imports=DIALOG_IMPORTS)
        events = []
        with bridge.runtime.context(scope):
            dialog = scope.module.AlertDialog.Builder(self.reference(CONTEXT)).setView(self.reference(FRAME, "frame")).create()
            self.assertIsNone(dialog.setOnShowListener(lambda shown: events.append(shown)))
            dialog.show()
        config, = self.presented()
        self.assertEqual(set(config), {"context", "view", "on_cancel", "on_show"})
        self.assertEqual(events, [], "show() returns before the dialog is on screen")
        self.report(config["on_show"], None)
        self.assertEqual(events, [dialog], "Android's onShow(dialog)")
        # Gone: its callbacks are released, and a report that was still on its way is refused.
        with bridge.runtime.context(scope):
            dialog.dismiss()
        with self.assertRaises(bridge.DeliveryExpired):
            self.report(config["on_show"], None)
        self.assertEqual(events, [dialog])
        # Shown again: reported again. Without a listener nothing is asked of the host.
        with bridge.runtime.context(scope):
            dialog.show()
        self.report(self.presented()[1]["on_show"], None)
        with bridge.runtime.context(scope):
            dialog.dismiss()
            dialog.setOnShowListener(None)
            dialog.show()
        self.assertEqual(events, [dialog, dialog])
        self.assertNotIn("on_show", self.presented()[2])

    def test_an_alert_without_a_custom_view_refuses_the_listener_before_it_is_presented(self):
        scope = self.load(imports=DIALOG_IMPORTS)
        with bridge.runtime.context(scope):
            dialog = scope.module.AlertDialog.Builder(self.reference(CONTEXT)).setTitle("T").setPositiveButton("OK", None).create()
            dialog.setOnShowListener(lambda shown: None)
            with self.assertRaises(bridge.UnsupportedAPI):
                dialog.show()
            self.assertFalse(dialog.isShowing())
            with self.assertRaises(TypeError):
                dialog.setOnShowListener(5)
        self.assertEqual(self.presented(), [])

    def test_the_input_dialog_of_the_plugin_from_show_to_save(self):
        self.assertEqual(self.blockers(INPUT_IMPORTS, INPUT_BODY), [])
        scope = self.load(body=INPUT_BODY, imports=INPUT_IMPORTS)
        plugin = scope.instance
        with bridge.runtime.context(scope):
            plugin.set_setting("greeting", "old")
            # The fragment has no ``showDialog`` here: the plugin's own fallback shows the dialog.
            plugin.ask(self.reference(FRAGMENT, "fragment"), self.reference(CONTEXT), "greeting")
            self.assertTrue(plugin.dialog.isShowing())
        config, = self.presented()
        self.assertEqual((config["title"], config["positive_button"]["text"], config["negative_button"]["text"]),
                         ("Text value", "Save", "Cancel"))
        self.assertEqual((plugin.events, self.field), ([], []), "nothing is focused before the dialog is on screen")
        self.report(config["on_show"], None)
        self.assertEqual(plugin.events, [("shown", True)])
        self.assertEqual(self.field, [("requestFocus", []), ("setSelection", [3])], "the caret goes to the end of the value")
        # The user types and taps Save: the host has closed the dialog by the time it reports the click.
        self.text = "new value"
        del self.showing[:]
        self.report(config["positive_button"]["on_click"], None, -1)
        self.assertEqual(plugin.events[1:], [("saved", "new value", True, -1), ("dismissed", True)])
        with bridge.runtime.context(scope):
            self.assertEqual(plugin.get_setting("greeting"), "new value")
            self.assertFalse(plugin.dialog.isShowing())


# ``chat_stats``: the set-up dialog (radio buttons), the progress dialog (a layered progress drawable animated with
# ``ObjectAnimator.ofInt``) and the divider of the result dialog, as the plugin builds them. The history request
# between them is the plugin's ``send_request`` and is not part of this fixture: ``scan`` stands for one answer.
STATS_IMPORTS = ("from ui.alert import AlertDialogBuilder\n"
                 "from android.widget import TextView, LinearLayout, RadioGroup, RadioButton, EditText, ProgressBar\n"
                 "from android.graphics.drawable import GradientDrawable, ClipDrawable, LayerDrawable\n"
                 "from android.animation import ObjectAnimator\n")
STATS_BODY = """\
    def on_plugin_load(self):
        self.limit, self.bar, self.group, self.edit, self.animators = None, None, None, None, []
    def setup(self, act):
        opts = [500, 1000, 5000, 10000, 0]
        container = LinearLayout(act)
        container.setOrientation(LinearLayout.VERTICAL)
        rg = RadioGroup(act)
        rg.setOrientation(LinearLayout.VERTICAL)
        for idx, lbl in enumerate(["500", "1 000", "5 000", "10 000", "MAX"]):
            rb = RadioButton(act)
            rb.setId(idx)
            rb.setText(lbl)
            rb.setTextSize(14.0)
            rb.setTextColor(-14737633)
            rg.addView(rb)
        rg.check(1)
        container.addView(rg)
        cust_edit = EditText(act)
        container.addView(cust_edit)
        self.group, self.edit = rg, cust_edit
        def on_start(dlg, _w):
            dlg.dismiss()
            raw = cust_edit.getText().toString().strip()
            if raw:
                self.limit = max(0, int(raw))
            else:
                checked = rg.getCheckedRadioButtonId()
                self.limit = opts[checked] if 0 <= checked < len(opts) else 1000
            self.progress(act)
        b = AlertDialogBuilder(act)
        b.set_title("Chat Stats")
        b.set_view(container)
        b.set_positive_button("Start", on_start)
        b.show()
    def progress(self, act):
        container = LinearLayout(act)
        self.bar = ProgressBar(act, None, 0x01010078)
        self.bar.setMax(1000)
        self.bar.setProgress(0)
        track = GradientDrawable()
        track.setShape(GradientDrawable.RECTANGLE)
        track.setCornerRadius(8.0)
        track.setColor(-2890755)
        fill = GradientDrawable()
        fill.setShape(GradientDrawable.RECTANGLE)
        fill.setCornerRadius(8.0)
        fill.setColor(-16033840)
        clip = ClipDrawable(fill, 8388611, ClipDrawable.HORIZONTAL)
        layers = LayerDrawable([track, clip])
        layers.setId(0, 0x01020000)
        layers.setId(1, 0x0102000d)
        self.bar.setProgressDrawable(layers)
        container.addView(self.bar)
        builder = AlertDialogBuilder(act)
        builder.set_title("Chat Stats")
        builder.set_view(container)
        builder.set_negative_button("Stop", None)
        builder.show()
    def scan(self, scanned):
        target_val = min(1000, int((scanned / float(self.limit)) * 1000))
        anim = ObjectAnimator.ofInt(self.bar, "progress", self.bar.getProgress(), target_val)
        anim.setDuration(260)
        anim.setInterpolator(None)
        anim.start()
        self.animators.append(anim)
    def result(self, act):
        div = TextView(act)
        div.setHeight(1)
        div.setBackgroundColor(570425344)
        main = LinearLayout(act)
        main.addView(div)
        builder = AlertDialogBuilder(act)
        builder.set_view(main)
        builder.set_positive_button("Close", None)
        builder.show()
"""
VIEWS = {"android.widget.LinearLayout": ["setOrientation", "setGravity", "addView", "removeView", "setOnClickListener", "setId", "setEnabled", "setAlpha"],
         "android.widget.FrameLayout": ["addView"], "android.view.View": ["setBackground", "setVisibility"],
         "android.widget.TextView": ["setText", "setTextSize", "setTextColor", "setHeight", "setBackgroundColor"],
         "android.widget.EditText": ["getText", "setText"],
         "android.widget.ProgressBar": ["setMax", "setProgress", "getProgress", "setProgressDrawable"],
         "android.graphics.drawable.GradientDrawable": ["setShape", "setColor", "setCornerRadius", "setStroke"],
         "android.graphics.drawable.ClipDrawable": [], "android.graphics.drawable.LayerDrawable": ["setId"]}


class ChatStatsTests(ShowListenerTests):
    """The widgets ``chat_stats`` needs, on a host that records what reaches each view."""

    def setUp(self):
        super().setUp()
        self.operations("ui.layout_params", "scheduler.schedule", "scheduler.cancel")
        self.calls, self.progress, self.text = [], 0, ""

        def record(name):
            def member(target, args):
                self.calls.append((target["$handle"], name, args))
                if name == "setProgress":
                    self.progress = args[0]
                return self.progress if name == "getProgress" else None
            return member

        for name, methods in VIEWS.items():
            statics = {"android.widget.LinearLayout": ["VERTICAL"], "android.graphics.drawable.GradientDrawable": ["RECTANGLE"],
                       "android.graphics.drawable.ClipDrawable": ["HORIZONTAL"]}.get(name, [])
            members = {method: record(method) for method in methods if method != "getText"}
            members.update({field: 1 if field != "RECTANGLE" else 0 for field in statics})
            self.declare(name, members, entry(constructor=True, methods=methods, static_fields=statics))
        for name in ("android.widget.FrameLayout$LayoutParams", "android.widget.LinearLayout$LayoutParams"):
            self.declare(name)
        perform = self.host.perform

        def laid_out(request):
            if request["operation"] == "ui.layout_params":
                handle = "params-" + str(len(self.host.requests))
                self.host.handles[handle] = (request["plugin_id"], [])
                kind = "FrameLayout" if request["arguments"]["kind"] == "frame" else "LinearLayout"
                return {"$handle": handle, "$class": "android.widget." + kind + "$LayoutParams"}
            return perform(request)

        self.host.perform = laid_out

    def named(self, name):
        return [(handle, args) for handle, method, args in self.calls if method == name]

    def test_a_radio_group_keeps_one_button_checked_and_reports_as_android_does(self):
        scope = self.load(imports=STATS_IMPORTS)
        heard = []
        with bridge.runtime.context(scope):
            module, context = scope.module, self.reference(CONTEXT)
            group = module.RadioGroup(context)
            buttons = [module.RadioButton(context) for _ in range(3)]
            for index, button in enumerate(buttons[:2]):
                button.setId(index)
                group.addView(button)
            group.addView(buttons[2])
            self.assertEqual(group.getCheckedRadioButtonId(), -1)
            self.assertEqual([button.getId() for button in buttons], [0, 1, 1], "a button without an id gets a generated one")
            buttons[2].setId(7)
            group.setOnCheckedChangeListener(lambda which, checked: heard.append((which is group, checked)))
            group.check(1)
            self.assertEqual(([button.isChecked() for button in buttons], group.getCheckedRadioButtonId()), ([False, True, False], 1))
            # AOSP main, RadioGroup.check(): no mProtectFromCheckedChange around setCheckedStateForView, so every
            # button's CheckedStateTracker calls setCheckedId, and check() calls it once more at its end.
            self.assertEqual(heard, [(True, 1), (True, 1)])
            group.check(1)
            self.assertEqual(len(heard), 2)
            del heard[:]
            group.check(0)
            self.assertEqual(heard, [(True, 1), (True, 0), (True, 0)])
            self.assertEqual([button.isChecked() for button in buttons], [True, False, False])
            # The user's tap: the host reports the row's click.
            del heard[:]
            clicked = []
            buttons[2].setOnClickListener(lambda view: clicked.append(view is buttons[2]))
        taps = [args[0] for handle, args in self.named("setOnClickListener")]
        self.assertEqual(len(taps), 3)
        self.report(taps[2], None)
        self.assertEqual(([button.isChecked() for button in buttons], heard, clicked), ([False, False, True], [(True, 7)], [True]))
        # A checked radio button is not unchecked by a tap.
        self.report(taps[2], None)
        self.assertEqual((buttons[2].isChecked(), heard, clicked), (True, [(True, 7)], [True, True]))
        with bridge.runtime.context(scope):
            del heard[:]
            group.clearCheck()
            self.assertEqual(([button.isChecked() for button in buttons], group.getCheckedRadioButtonId()), ([False] * 3, -1))
            self.assertEqual(heard, [(True, 7), (True, -1)], "the unchecked button reports its id, then check(-1) sets -1")
            group.clearCheck()
            self.assertEqual(heard[2:], [(True, -1)])
            # addView of a checked button takes the id it has at that moment: -1 before one is generated.
            del heard[:]
            late = module.RadioButton(context)
            late.setChecked(True)
            group.addView(late)
            self.assertEqual((heard, group.getCheckedRadioButtonId(), late.isChecked(), late.getId() != -1), ([(True, -1)], -1, True, True))
            group.removeView(late)
            self.assertIs(group.getChildAt(2), buttons[2])
            self.assertEqual(group.getChildCount(), 3)
            with self.assertRaises(TypeError):
                group.check("first")

    def test_the_flow_of_the_plugin_from_the_choice_to_the_result(self):
        self.assertEqual(self.blockers(STATS_IMPORTS, STATS_BODY), [])
        scope = self.load(body=STATS_BODY, imports=STATS_IMPORTS)
        plugin = scope.instance
        with bridge.runtime.context(scope):
            plugin.setup(self.reference(CONTEXT))
            self.assertEqual(plugin.group.getCheckedRadioButtonId(), 1)
        setup, = self.presented()
        # The user picks "5 000" and starts.
        self.report([args[0] for handle, args in self.named("setOnClickListener")][2], None)
        self.report(setup["positive_button"]["on_click"], None, -1)
        self.assertEqual(plugin.limit, 5000)
        # The progress dialog: the bar got the layered drawable the plugin built.
        self.assertEqual(len(self.presented()), 2)
        (bar, (layers,)), = self.named("setProgressDrawable")
        self.assertEqual(layers["$class"], "android.graphics.drawable.LayerDrawable")
        self.assertEqual([args for handle, args in self.named("setId") if handle == layers["$handle"]], [[0, 0x01020000], [1, 0x0102000d]])
        constructed = [item["arguments"] for item in self.host.requests if item["operation"] == "java.construct"]
        clip, = [item["args"] for item in constructed if item["class_name"].endswith("ClipDrawable")]
        self.assertEqual(clip[1:], [8388611, 1])
        stack, = [item["args"] for item in constructed if item["class_name"].endswith("LayerDrawable")]
        self.assertEqual([layer["$class"].rsplit(".", 1)[1] for layer in stack[0]], ["GradientDrawable", "ClipDrawable"])
        # One answer of 100 messages: the bar is animated to 20 of 1000 in int steps.
        del self.calls[:]
        with bridge.runtime.context(scope):
            plugin.scan(100)
            animator, = plugin.animators
            self.assertTrue(animator.isRunning())
            animator.end()
            self.assertEqual(plugin.bar.getProgress(), 20)
        steps = [args[0] for handle, args in self.named("setProgress")]
        self.assertEqual((steps[-1], all(type(step) is int for step in steps), len(steps) == len(set(steps))), (20, True, True))
        # The result dialog's divider.
        with bridge.runtime.context(scope):
            plugin.result(self.reference(CONTEXT))
        self.assertEqual([args for handle, args in self.named("setHeight")], [[1]])
        self.assertEqual(len(self.presented()), 3)


class IntAnimatorTests(model.ThreadCase):
    """``ObjectAnimator.ofInt(bar, "progress", ...)``: int steps on the frames of a Handler."""
    IMPORTS = "from android.animation import ObjectAnimator\n"

    def setUp(self):
        super().setUp()
        self.clock = [50.0]
        shim = types.SimpleNamespace(monotonic=lambda: self.clock[0], time=time.time, sleep=time.sleep,
                                     process_time=time.process_time)
        patcher = patch.object(jc, "time", shim)
        patcher.start()
        self.addCleanup(patcher.stop)

    def frame(self, seconds):
        self.clock[0] += seconds
        return self.host.run_due()

    def test_the_progress_is_set_in_int_steps_and_an_unchanged_value_is_not_sent(self):
        scope = self.load("    pass\n")

        class Bar:
            def __init__(self):
                self.progress, self.calls = 7, []

            def setProgress(self, value):
                self.progress = value
                self.calls.append(value)

            def getProgress(self):
                return self.progress

        def build(*arguments):
            from android.animation import ObjectAnimator
            return ObjectAnimator.ofInt(*arguments)

        bar = Bar()
        animator = self.enter(scope, build, bar, "progress", 0, 10)
        animator.setDuration(100)
        animator.setInterpolator(None)
        animator.setStartDelay(20)
        self.enter(scope, animator.start)
        self.assertEqual(bar.calls, [], "nothing is set before the start delay has passed")
        self.frame(0.02)
        self.assertEqual(bar.calls, [0])
        self.frame(0.025)
        self.frame(0.001)
        self.assertEqual(bar.calls, [0, 2], "IntEvaluator truncates; the same value is not sent again")
        self.frame(0.2)
        self.assertEqual((bar.calls, animator.isRunning(), animator.getAnimatedValue()), ([0, 2, 10], False, 10))
        # One value animates from the bar's own progress.
        single = self.enter(scope, build, bar, "progress", 20)
        single.setDuration(100)
        single.setInterpolator(None)
        self.enter(scope, single.start)
        self.frame(0.06)
        self.assertEqual(bar.calls[3:], [10, 16])
        self.enter(scope, single.end)
        self.assertEqual(bar.progress, 20)
        for wrong in (("alpha", 0, 1), ("progress", 0.5, 1.0), ("progress",)):
            with self.assertRaises((bridge.UnsupportedAPI, TypeError)):
                self.enter(scope, build, bar, *wrong)
        with self.assertRaises(TypeError):
            self.enter(scope, build, None, "progress", 0, 1)


# ``link_guard``: its settings row with a wrapping detail (falls back to a text row: the settings screen hosts no
# views) and its self-update, which hands the downloaded file to the application's import screen.
LINK_IMPORTS = ("import os\n"
                "from ui.settings import Text, Custom\n"
                "from org.telegram.ui.Cells import TextDetailSettingsCell\n"
                "from client_utils import get_last_fragment\n"
                "from file_utils import get_plugins_dir\n"
                "from com.exteragram.messenger.plugins import PluginsController\n"
                "from java.io import File as JavaFile\n")
LINK_BODY = """\
    def on_plugin_load(self):
        self.notes = []
    def _detail_cell(self, title, detail, divider):
        try:
            fragment = get_last_fragment()
            activity = fragment.getParentActivity() if fragment is not None else None
            if activity is None:
                return None
            cell = TextDetailSettingsCell(activity)
            cell.setMultilineDetail(True)
            cell.setTextAndValue(title, detail, bool(divider))
            return cell
        except Exception as e:
            self.notes.append("cell: %s" % type(e).__name__)
            return None
    def _detail_row(self, title, detail, short, handler):
        cell = self._detail_cell(title, detail, False)
        if cell is not None:
            try:
                return [Custom(view=cell, on_click=lambda *args: handler())]
            except Exception as e:
                self.notes.append("row: %s" % type(e).__name__)
        return [Text(text=title, subtext=short, on_click=handler)]
    def create_settings(self):
        return self._detail_row("Database", "Updated today, 120 000 domains", "Updated today", lambda *args: None)
    def _store_plugin_file(self, content, remote):
        path = os.path.join(get_plugins_dir(), "link_guard_%s.plugin" % str(remote).replace(".", "_"))
        with open(path, "wb") as handle:
            handle.write(content)
        return path
    def _launch_install(self, path):
        fragment = get_last_fragment()
        if fragment is None:
            return False
        try:
            if PluginsController.getPluginEngine(JavaFile(path)) is None:
                self.notes.append("not a plugin file")
                return False
            PluginsController.getInstance().showInstallDialog(fragment, path, True)
            return True
        except Exception as e:
            self.notes.append("install: %s" % type(e).__name__)
            return False
"""


class LinkGuardTests(telegram.TelegramCase):
    def setUp(self):
        super().setUp()
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        environment = patch.dict(os.environ, {"HOME": os.path.realpath(home.name)})
        environment.start()
        self.addCleanup(environment.stop)
        self.views, self.refusal = [], None
        locale = "org.telegram.messenger.LocaleController"
        self.host.capabilities["classes"] += [locale, "android.widget.FrameLayout", "android.widget.TextView", "android.view.View"]
        self.host.results["telegram.screen"] = {"kind": "dialogs", "account": 0}
        perform = self.host.perform

        def viewing(request):
            operation, arguments = request["operation"], request["arguments"]
            target = arguments.get("target") or {}
            if locale in (target.get("class_name"), target.get("$class")) and operation in ("java.member", "java.invoke"):
                if operation == "java.member":
                    return {"kind": "method"}
                return {"$handle": "locale", "$class": locale} if arguments["name"] == "getInstance" else False
            if operation in ("java.member", "java.invoke") and target.get("$class") in self.host.capabilities["classes"][-3:]:
                if operation == "java.member":
                    return {"kind": "method"}
                self.views.append((target["$class"].rsplit(".", 1)[1], arguments["name"], arguments["args"]))
                return None
            if operation == "plugins.settings" and self.refusal:
                raise bridge.BridgeError(*self.refusal)
            return perform(request)

        self.host.perform = viewing

    def installs(self):
        return [arguments for name, arguments in self.host.calls if name == "plugins.settings"]

    def test_the_flow_has_no_blocker(self):
        report = json.loads(bridge.preflight_plugin_json(telegram.harness.source("sample", LINK_BODY, LINK_IMPORTS)))
        self.assertEqual(report["blockers"], [])

    def test_the_detail_row_is_built_and_falls_back_to_a_text_row(self):
        scope = self.load(body=LINK_BODY, imports=LINK_IMPORTS)
        plugin = scope.instance
        with bridge.runtime.context(scope):
            row, = plugin.create_settings()
            self.assertEqual((type(row).__name__, row.text, row.subtext), ("Text", "Database", "Updated today"))
            # The cell itself exists; the settings screen is what cannot host it.
            self.assertEqual(plugin.notes, ["row: UnsupportedAPI"])
        texts = [args[0] for kind, name, args in self.views if name == "setText"]
        self.assertEqual(texts, ["Database", "Updated today, 120 000 domains"])
        self.assertEqual([args for kind, name, args in self.views if name == "setTextSize"], [[1, 16], [1, 13]])
        # A wrapping detail: no fixed height, 12 below the detail; without it Android's 64, 65 with a divider.
        self.assertEqual([args for kind, name, args in self.views if name == "setMinimumHeight"], [[64], [0], [0]])
        self.assertIn(("TextView", "setPadding", [0, 0, 0, 12]), self.views)
        self.assertEqual([args["margins"] for name, args in self.host.calls if name == "ui.layout_params"][:2], [[21, 10, 21, 0], [21, 35, 21, 0]])
        with bridge.runtime.context(scope):
            cell = scope.module.TextDetailSettingsCell(telegram.client.get_last_fragment().getParentActivity())
            del self.views[:]
            cell.setTextAndValue("Title", "Value", True)
            self.assertEqual([args for kind, name, args in self.views if name in ("setMinimumHeight", "setVisibility")], [[0], [65]])
            self.assertEqual(bridge.runtime.encode(cell)["$class"], "android.widget.FrameLayout")
            with self.assertRaises(bridge.UnsupportedAPI):
                cell.setTextAndValueAndIcon

    def test_the_downloaded_update_goes_to_the_applications_import_screen(self):
        scope = self.load(body=LINK_BODY, imports=LINK_IMPORTS)
        plugin = scope.instance
        self.host.results["plugins.list"] = [{"id": "other", "name": "Other", "version": "2.0", "enabled": True}]
        with bridge.runtime.context(scope):
            path = plugin._store_plugin_file(b'__id__ = "link_guard"\n__version__ = "1.8.0"\n', "1.8.0")
            self.assertTrue(path.endswith("/AyuPluginFiles/plugins/link_guard_1_8_0.plugin"))
            self.assertTrue(plugin._launch_install(path))
            self.assertEqual(self.installs(), [{"action": "install", "path": path}])
            # No engine takes another kind of file: nothing is asked of the host.
            self.assertFalse(plugin._launch_install(path[:-7] + ".txt"))
            self.assertEqual((plugin.notes, len(self.installs())), (["not a plugin file"], 1))
            # The host refuses (a file outside the plugin storage, no visible screen): the plugin's own fallback.
            self.refusal = ("unsupported_api", "sharing a file outside the plugin storage")
            self.assertFalse(plugin._launch_install("/tmp/link_guard_1_8_0.plugin"))
            self.assertEqual((plugin.notes[-1], len(self.installs())), ("install: BridgeError", 1))
            self.refusal = None

            controller_class = scope.module.PluginsController
            controller, file_class = controller_class.getInstance(), scope.module.JavaFile
            count = len(self.installs())
            # Android does nothing without a fragment, without a path, or for a file that is no plugin.
            fragment = telegram.client.get_last_fragment()
            for arguments in ((None, path), (fragment, None), (fragment, ""), (fragment, "/tmp/a.txt")):
                self.assertIsNone(controller.showInstallDialog(*arguments))
            self.assertEqual(len(self.installs()), count)
            with self.assertRaises(bridge.UnsupportedAPI):
                controller.showInstallDialog(fragment, object(), path)
            # The engine answers questions only.
            engine = controller.getPluginEngine("other")
            self.assertEqual((type(engine).__name__, controller.getPluginEngine("none"), controller.getPluginEngine(None),
                              controller_class.getPluginEngine(file_class("/tmp/a.txt"))), ("PluginsEngine", None, None, None))
            self.assertTrue(engine.isPlugin(file_class("/x/B.PLUGIN"), None))
            self.assertFalse(engine.isPlugin(file_class("/x/b.py")))
            for refused in ("loadPluginFromFile", "setPluginEnabled", "deletePlugin", "loadPlugins", "setPluginSetting"):
                with self.assertRaises(bridge.UnsupportedAPI):
                    getattr(engine, refused)
            for refused in ("loadPluginFromFile", "setPluginEnabled", "deletePlugin", "init", "shutdown"):
                with self.assertRaises(bridge.UnsupportedAPI):
                    getattr(controller, refused)


GUARD_IMPORTS = ("import re\n"
                 "from base_plugin import HookResult, HookStrategy, MethodHook, MenuItemData, MenuItemType\n"
                 "from ui.alert import AlertDialogBuilder\n"
                 "from client_utils import get_last_fragment, get_messages_controller\n"
                 "from hook_utils import find_class\n"
                 "URL_RE = re.compile(r'https?://[^\\s]+')\n"
                 "class OpenUrlHook(MethodHook):\n"
                 "    plugin_ref = None\n"
                 "    def before_hooked_method(self, param):\n"
                 "        self.plugin_ref.on_open_url(param)\n")
# The plugin's link check, in its own order of calls: the hook on ``Browser.openUrl``, the verdict dialog and its
# reopening, the update hooks that remember where a link came from, the outgoing cleaner and the menu check.
GUARD_BODY = """\
    def on_plugin_load(self):
        self.notes, self._hooks, self._anchors, self._sources, self.ask = [], [], {}, {}, True
    def install(self):
        handler = OpenUrlHook()
        handler.plugin_ref = self
        self._browser_cls = find_class("org.telegram.messenger.browser.Browser")
        hooks = self.hook_all_methods(self._browser_cls, "openUrl", handler)
        self._hooks.extend(hooks if isinstance(hooks, list) else [hooks])
        for name in ("TL_updateNewMessage", "TL_updateNewChannelMessage", "TL_updateShortMessage",
                     "TL_updateShortChatMessage", "TL_updates", "TL_updatesCombined"):
            self.add_hook(name)
        self.add_on_send_message_hook()
        self.item = self.add_menu_item(MenuItemData(menu_type=MenuItemType.MESSAGE_CONTEXT_MENU, text="Check", icon="msg_info",
                                                    subtext="Link Guard", priority=5, on_click=self.on_menu_check))
    def on_plugin_unload(self):
        for hook in self._hooks:
            self.unhook_method(hook)
        self.remove_menu_item(self.item)
    def on_update_hook(self, update_name, account, update):
        self._consume(update)
        return HookResult()
    def on_updates_hook(self, container_name, account, updates):
        items = getattr(updates, "updates", None)
        for i in range(items.size()):
            self.notes.append(type(items.get(i)).__name__)
            self._consume(items.get(i))
        return HookResult()
    def _consume(self, update):
        payload = getattr(update, "message", None)
        text = getattr(payload, "message", None)
        entities = getattr(payload, "entities", None)
        for i in range(entities.size()):
            entity = entities.get(i)
            if getattr(entity, "url", None):
                self._anchors[str(entity.url)] = (int(entity.offset or 0), int(entity.length or 0))
        peer, source = getattr(payload, "peer_id", None), "unknown"
        if not int(getattr(peer, "channel_id", 0) or 0):
            user = get_messages_controller().getUser(int(getattr(payload.from_id, "user_id", 0) or 0))
            source = "trusted" if getattr(user, "contact", False) else "unknown"
        for url in URL_RE.findall(str(text or "")):
            self._sources[url] = source
    def on_open_url(self, param):
        index, url = next((i, str(arg)) for i, arg in enumerate(param.args) if arg is not None and "://" in str(arg))
        fragment = get_last_fragment()
        user = fragment.getCurrentUser() if fragment.getCurrentChat() is None else None
        self.notes.append((index, type(param.args[index]).__name__, self._sources.get(url), getattr(user, "contact", None)))
        cleaned = url.split("?")[0]
        if not self.ask or not (fragment and fragment.getParentActivity()):
            param.args[index] = cleaned
            return
        param.setResult(None)
        args = list(param.args)
        def do_open(dialog, which):
            dialog.dismiss()
            context = next(arg for arg in args if not isinstance(arg, str) and getattr(arg, "getPackageName", None) is not None)
            self._browser_cls.openUrl(context, cleaned)
        builder = AlertDialogBuilder(fragment.getParentActivity())
        builder.set_title("Suspicious link")
        builder.set_message(url)
        builder.set_positive_button("Open", do_open)
        builder.set_negative_button("Cancel", lambda d, w: d.dismiss())
        builder.set_neutral_button("Trust", lambda d, w: d.dismiss())
        builder.show()
    def on_send_message_hook(self, account, params):
        text = params.message
        if not text or "http" not in text:
            return HookResult()
        entities = getattr(params, "entities", None)
        if entities is not None and entities.size() > 0:
            return HookResult()
        params.message = URL_RE.sub(lambda match: match.group(0).split("?")[0], text)
        return HookResult(strategy=HookStrategy.MODIFY, params=params)
    def on_menu_check(self, context):
        message = context.get("message")
        text = next((str(value) for value in (getattr(message, "messageText", None), getattr(message, "caption", None)) if value),
                    None) or str(message.messageOwner.message or "")
        found = list(URL_RE.findall(text))
        entities = message.messageOwner.entities
        found.extend(str(entities.get(i).url) for i in range(entities.size()) if getattr(entities.get(i), "url", None))
        builder = AlertDialogBuilder(get_last_fragment().getParentActivity())
        builder.set_title("Checked: %d" % len(found))
        builder.set_message("\\n".join(found))
        builder.set_positive_button("OK", lambda d, w: d.dismiss())
        builder.show()
"""


class LinkGuardHookTests(telegram.TelegramCase):
    BROWSER, ALERT = "org.telegram.messenger.browser.Browser", "android.app.AlertDialog"

    def setUp(self):
        super().setUp()
        self.host.capabilities["classes"] += [self.BROWSER, "org.telegram.messenger.ApplicationLoader", self.ALERT]
        self.host.capabilities["operations"] += ["hooks.url_open"]
        self.host.results["telegram.screen"] = {"kind": "chat", "account": 0, "dialog_id": 42}
        self.host.peers[("user", 42)] = telegram.user().to_bridge()
        self.native = []
        perform = self.host.perform

        def answering(request):
            operation, arguments = request["operation"], request["arguments"]
            target = arguments.get("target") or {}
            owner, name = target.get("$class") or target.get("class_name"), arguments.get("name")
            if operation in ("hooks.url_open", "ui.present"):
                self.host.calls.append((operation, arguments))
                if operation == "ui.present":
                    return {"$handle": "dialog", "$class": self.ALERT}
                self.host.tokens["url"] = (request["plugin_id"], arguments)
                return "url"
            if operation == "java.member" and name == "applicationContext":
                return {"kind": "field", "value": {"$handle": "context", "$class": telegram.CONTEXT}}
            if (owner, name) in ((self.BROWSER, "openUrl"), (self.ALERT, "dismiss")):
                if operation == "java.invoke":
                    self.native.append((name, arguments["args"]))
                return {"kind": "method"} if operation == "java.member" else None
            return perform(request)

        self.host.perform = answering

    def message(self):
        message = telegram.text_message(text="see https://a.example/x?utm_source=1 here")
        entity = telegram.R.TL_messageEntityTextUrl()
        entity.offset, entity.length, entity.url = 0, 3, "https://hidden.example/"
        message.entities.add(entity)
        message.from_id = telegram.R.TL_peerUser()
        message.from_id.user_id = 42
        message.flags |= 128 | 256
        return message, entity

    def test_the_link_check_cancels_asks_and_reopens_past_the_hooks(self):
        import _ayu_xposed
        scope = self.load(body=GUARD_BODY, imports=GUARD_IMPORTS)
        plugin = scope.instance
        with bridge.runtime.context(scope):
            plugin.install()
        hooks = self.host.last("telegram.hooks.set")
        self.assertEqual((len(hooks["updates"]), len(hooks["containers"])), (2, 4))
        message, entity = self.message()
        update = javalib.local_class("org.telegram.tgnet.tl.TL_update$TL_updateNewMessage")()
        update.message = message
        container = telegram.R.TL_updates()
        container.updates.add(update)
        self.assertEqual(self.fire(scope, hooks["on_updates"], 0, container.to_bridge()), {"strategy": 0, "updates": None})
        self.assertEqual((plugin.notes, plugin._anchors, plugin._sources),
                         (["TL_updateNewMessage"], {"https://hidden.example/": (0, 3)}, {"https://a.example/x?utm_source=1": "unknown"}))
        del plugin.notes[:]

        url = "https://a.example/x?utm_source=1"
        with bridge.runtime.context(scope):
            # A result set by the hook skips the opening; the dialog is the plugin's.
            self.assertIsNone(_ayu_xposed.open_url(url))
        self.assertEqual(plugin.notes, [(1, "str", "unknown", False)])
        config = self.host.last("ui.present")["config"]
        self.assertEqual([config[key] if key in ("title", "message") else config[key]["text"]
                          for key in ("title", "message", "positive_button", "negative_button", "neutral_button")],
                         ["Suspicious link", url, "Open", "Cancel", "Trust"])
        self.fire(scope, config["positive_button"]["on_click"])
        # The hook's own context opens the cleaned link: the host opens it without asking the hooks again.
        self.assertEqual(self.native, [("dismiss", []), ("openUrl", [{"$handle": "context", "$class": telegram.CONTEXT}, "https://a.example/x"])])
        plugin.ask = False
        with bridge.runtime.context(scope):
            self.assertEqual(_ayu_xposed.open_url(url), "https://a.example/x")

        send = self.host.last("telegram.hooks.send_message")
        cleaned = self.fire(scope, send["callback"], 0, {"peer": 42, "message": "go https://a.example/x?utm=1 now"})
        self.assertEqual((cleaned["strategy"], cleaned["params"]["message"]), (2, "go https://a.example/x now"))
        self.assertEqual(self.fire(scope, send["callback"], 0, {"peer": 42, "message": "go https://a.example/x?utm=1",
                                                                "entities": [entity.to_bridge()]}), {"strategy": 0, "params": None})
        menu = next(arguments for name, arguments in self.host.calls if name == "menus.add")
        self.fire(scope, menu["on_click"], {"account": 0, "dialog_id": 42, "message": message.to_bridge()})
        checked = self.host.last("ui.present")["config"]
        self.assertEqual((checked["title"], checked["message"]), ("Checked: 2", url + "\nhttps://hidden.example/"))


class ScreenlessContextTests(notifications_case.NotificationCase):
    """``ApplicationLoader.applicationContext`` while no screen is visible: what a timer or a worker thread gets."""
    IMPORTS = ("from org.telegram.messenger import ApplicationLoader\nfrom android.content import Context, Intent\n"
               "from android.app import NotificationManager, NotificationChannel, Notification\nfrom android.net import Uri\n")

    def setUp(self):
        super().setUp()
        self.host.capabilities["operations"] += ["intents.launch"]
        self.host.capabilities["classes"] += ["android.net.Uri"]
        self.asked = []
        perform = self.host.perform

        def hidden(request):
            operation, arguments = request["operation"], request["arguments"]
            target = arguments.get("target") or {}
            if operation == "java.member" and arguments.get("name") == "applicationContext":
                return {"kind": "field", "value": {"$handle": "application", "$class": "android.content.Context"}}
            if arguments.get("name") in ("parse", "toString") and target.get("$handle") != "application":
                if operation == "java.member":
                    return {"kind": "method"}
                return {"$handle": "uri", "$class": "android.net.Uri"} if arguments["name"] == "parse" else "https://example.org/"
            if operation == "intents.launch" or target.get("$handle") == "application":
                # The host's answer for a member that needs the screen.
                self.asked.append(arguments.get("name") or operation)
                raise bridge.BridgeError("SCREEN_UNAVAILABLE", "No screen is visible")
            return perform(request)
        self.host.perform = hidden

    def test_data_members_work_and_what_presents_refuses_at_the_call(self):
        scope = self.load(imports=self.IMPORTS)
        module = scope.module
        with bridge.runtime.context(scope):
            context = module.ApplicationLoader.applicationContext
            self.assertEqual(context.getPackageName(), context.getApplicationInfo().packageName)
            for folder in (context.getFilesDir(), context.getCacheDir()):
                self.assertTrue(os.path.isdir(folder.getAbsolutePath()))
            preferences = context.getSharedPreferences("notes", 0)
            preferences.edit().putInt("count", 3).apply()
            self.assertEqual(preferences.getInt("count", 0), 3)
            manager = context.getSystemService(module.Context.NOTIFICATION_SERVICE)
            manager.createNotificationChannel(module.NotificationChannel("guard", "Guard", module.NotificationManager.IMPORTANCE_HIGH))
            builder = module.Notification.Builder(context, "guard")
            builder.setContentTitle("TimeGuard").setContentText("Go to bed").setSmallIcon(17)
            manager.notify(77771, builder.build())
            self.assertEqual(self.taken(), [("post", {"id": 77771, "tag": None, "title": "TimeGuard", "text": "Go to bed",
                                                      "subtitle": None, "group": None, "sound": True})])
            # None of them asked the host about the screen.
            self.assertEqual(self.asked, [])
            intent = module.Intent(module.Intent.ACTION_VIEW, module.Uri.parse("https://example.org/"))
            with self.assertRaises(bridge.BridgeError) as refused:
                context.startActivity(intent)
            self.assertEqual((refused.exception.code, self.asked), ("SCREEN_UNAVAILABLE", ["intents.launch"]), refused.exception)


BACKUP, SHAPE = "org.telegram.ui.Components.BackupImageView", "android.graphics.drawable.GradientDrawable"
AVATAR_IMPORTS = ("from org.telegram.ui.Components import AvatarDrawable, BackupImageView\n"
                  "from org.telegram.messenger import ImageLocation\nfrom org.telegram.tgnet import TLRPC\n")
# The avatar row of a list, as the plugins that show peers build it.
AVATAR_BODY = """\
    def row(self, context, peer):
        avatar = AvatarDrawable()
        avatar.setInfo(peer)
        view = BackupImageView(context)
        view.setRoundRadius(21)
        view.setForUserOrChat(peer, avatar)
        view.setImage(ImageLocation.getForUserOrChat(peer, ImageLocation.TYPE_SMALL), "50_50", avatar, peer)
        return view
"""


class AvatarTests(HostCase):
    def setUp(self):
        super().setUp()
        self.seen = []
        note = lambda name: lambda target, args: self.seen.append((name, args))
        members = ["setBackground", "setClipToOutline", "setImageDrawable", "setImageBitmap"]
        self.declare(BACKUP, {name: note(name) for name in members}, entry(constructor=True, methods=members))
        shape = ["setColor", "setCornerRadius", "setCornerRadii"]
        self.declare(SHAPE, {name: note(name) for name in shape}, entry(constructor=True, methods=shape))

    def test_the_letters_follow_androids_rule(self):
        from _ayu_javalib import telegram_avatars as avatars
        cases = {("John", "Smith"): "J\u200cS", ("John", "van der Berg"): "J\u200cB", ("john", None): "j", ("", ""): "",
                 # Without a last name Android takes the character at the length of the result, not the second word's.
                 ("My Group", None): "M\u200cy", ("Solo ", None): "S", (None, None): "", ("\U0001F600 Fun", "Club"): "\U0001F600\u200cC"}
        for names, expected in cases.items():
            self.assertEqual(avatars.symbols(*names), expected, names)
        self.assertEqual(avatars.symbols("John", "Smith", "ZZ"), "ZZ")
        index = avatars.AvatarDrawable.getColorIndex
        self.assertEqual([index(value) for value in (0, 5, 7, -9, 123456789, -1001234567890)], [0, 5, 0, 2, 1, 4])

    def test_the_colours_are_the_pair_of_the_id_and_the_overloads_agree(self):
        scope = self.load(imports=AVATAR_IMPORTS)
        module = scope.module
        with bridge.runtime.context(scope):
            user = module.TLRPC.TL_user()
            user.id, user.first_name, user.last_name = 9, "", "Smith"
            chat = module.TLRPC.TL_chat()
            chat.id, chat.title = 10, "Night shift"
            first, second, third = (module.AvatarDrawable() for _ in range(3))
            first.setInfo(user)
            second.setInfo(0, user)
            third.setInfo(9, None, "Smith")
            for avatar in (first, second, third):
                # Violet (9 % 7 = 2) of the day theme, for a host without theme colours; the last name alone leads.
                self.assertEqual((avatar.getColor() & 0xFFFFFF, avatar.getColor2() & 0xFFFFFF, avatar._text), (0xB694F9, 0x6C61DF, "S"))
            first.setInfo(chat)
            self.assertEqual((first.getColor() & 0xFFFFFF, first._text), (0x9AD164, "N\u200ci"))
            first.setAvatarType(module.AvatarDrawable.AVATAR_TYPE_SAVED)
            self.assertEqual((first.getColor() & 0xFFFFFF, first.getColor2() & 0xFFFFFF), (0x69BDF9, 0x409FE1))
            first.setColor(0xFF112233 - (1 << 32))
            self.assertEqual((first.getColor(), first.getColor2()), (0xFF112233 - (1 << 32),) * 2)
            for refused in (lambda: first.setAvatarType(25), lambda: first.setInfo("x"), lambda: module.AvatarDrawable(1, 2)):
                with self.assertRaises(bridge.UnsupportedAPI):
                    refused()

    def test_the_image_view_shows_the_placeholder_and_refuses_what_it_cannot_load(self):
        scope = self.load(imports=AVATAR_IMPORTS)
        module = scope.module

        class Placeholder:
            def to_bridge(self):
                return {"image": "placeholder"}

        with bridge.runtime.context(scope):
            user = module.TLRPC.TL_user()
            user.id, user.first_name = 9, "John"
            view, placeholder = self.reference(BACKUP, "view"), Placeholder()
            view.setRoundRadius(21)
            self.assertEqual([name for name, args in self.seen], ["setColor", "setCornerRadius", "setBackground", "setClipToOutline"])
            self.assertEqual((self.seen[1][1], self.seen[3][1]), ([21.0], [True]))
            del self.seen[:]
            view.setRoundRadius(4, 4, 0, 0)
            self.assertEqual(self.seen[1], ("setCornerRadii", [[4.0, 4.0, 4.0, 4.0, 0.0, 0.0, 0.0, 0.0]]))
            del self.seen[:]
            view.setForUserOrChat(user, placeholder)
            view.setImage(None, "50_50", placeholder, user)
            view.setImage(module.ImageLocation.getForUserOrChat(user, module.ImageLocation.TYPE_SMALL), "50_50", None, user)
            self.assertEqual(self.seen, [("setImageDrawable", [{"image": "placeholder"}])] * 2 + [("setImageDrawable", [None])])
            del self.seen[:]
            document = module.TLRPC.TL_document()
            document.id, document.mime_type = 5, "application/x-tgsticker"
            with self.assertRaises(bridge.UnsupportedAPI) as refused:
                view.setImage(module.ImageLocation.getForDocument(document), "100_100", placeholder, document)
            self.assertIn("animated or video sticker", str(refused.exception))
            # The placeholder is shown before the refusal, as Android shows it before the image arrives.
            self.assertEqual(self.seen, [("setImageDrawable", [{"image": "placeholder"}])])
            for wrong in (lambda: view.setRoundRadius(), lambda: view.setRoundRadius(-1), lambda: view.setForUserOrChat(user)):
                with self.assertRaises(TypeError):
                    wrong()
            with self.assertRaises(bridge.UnsupportedAPI):
                view.setForUserOrChat(user, object())

    def test_the_avatar_row_has_no_blocker_and_the_receiver_stays_one(self):
        self.assertEqual(self.blockers(AVATAR_IMPORTS, AVATAR_BODY), [])
        receiver = AVATAR_BODY + "    def more(self, view):\n        BackupImageView(view).getImageReceiver().setAutoRepeat(1)\n"
        # The receiver answers what means something here; the rest of Android's class stays a blocker.
        self.assertEqual(self.blockers(AVATAR_IMPORTS, receiver), [("MEMBER", "org.telegram.messenger.ImageReceiver.setAutoRepeat")])
        served = AVATAR_BODY + ("    def more(self, view):\n        receiver = BackupImageView(view).getImageReceiver()\n"
                                "        receiver.setCurrentAccount(0)\n        receiver.setAllowLoadingOnAttachedOnly(True)\n"
                                "        receiver.setCrossfadeWithOldImage(False)\n        receiver.setRoundRadius(8)\n        return receiver.getBitmap()\n")
        self.assertEqual(self.blockers(AVATAR_IMPORTS, served), [])
        own = AVATAR_BODY + "    def own(self, view):\n        return ImageReceiver(view)\n"
        self.assertNotEqual(self.blockers(AVATAR_IMPORTS + "from org.telegram.messenger import ImageReceiver\n", own), [])


class PeerPhotoTests(AvatarTests):
    """``telegram.peer_photo``: the placeholder first, the photo when the host has the file."""

    def setUp(self):
        super().setUp()
        from _ayu_javalib import android_bitmap
        self.operations("telegram.peer_photo")
        self.declare("org.telegram.messenger.UserConfig", {"selectedAccount": 0}, entry(static_fields=["selectedAccount"]))
        self.asked, self.refuse, self.recycled = [], False, []
        case = self

        class Decoded:
            def __init__(self, path):
                self.path = path

            def to_bridge(self):
                return {"image": self.path}

            def recycle(self):
                case.recycled.append(self.path)

        decoding = patch.object(android_bitmap.BitmapFactory, "decodeFile", staticmethod(lambda path, options=None: Decoded(path)))
        decoding.start()
        self.addCleanup(decoding.stop)
        perform = self.host.perform

        def answering(request):
            if request["operation"] != "telegram.peer_photo":
                return perform(request)
            if self.refuse:
                raise bridge.BridgeError("RESOURCE_LIMIT", "Too many peer photos in flight")
            self.asked.append(request["arguments"])
            return len(self.asked)
        self.host.perform = answering

    class Placeholder:
        def to_bridge(self):
            return {"image": "placeholder"}

    def user(self, module, identifier=9, photo=77):
        user = module.TLRPC.TL_user()
        user.id, user.first_name, user.access_hash = identifier, "John", 5
        if photo:
            user.photo = module.TLRPC.TL_userProfilePhoto()
            user.photo.photo_id = photo
        return user

    def arrive(self, scope, index, path):
        callback = self.asked[index]["callback"]["$callback"]
        bridge.invoke_callback_json(json.dumps({"version": 1, "plugin_id": scope.plugin_id, "callback_id": callback, "arguments": [path]}))

    def images(self):
        return [(name, args[0]) for name, args in self.seen if name.startswith("setImage")]

    def test_the_photo_replaces_the_placeholder_once_and_is_kept(self):
        scope = self.load(imports=AVATAR_IMPORTS)
        module = scope.module
        placeholder = self.Placeholder()
        with bridge.runtime.context(scope):
            user = self.user(module)
            first, second = self.reference(BACKUP, "first"), self.reference(BACKUP, "second")
            first.setForUserOrChat(user, placeholder)
            second.setImage(module.ImageLocation.getForUserOrChat(user, module.ImageLocation.TYPE_SMALL), "50_50", placeholder, user)
            # One read for the two views; both show the placeholder meanwhile and have no bitmap.
            self.assertEqual([{key: value for key, value in item.items() if key != "callback"} for item in self.asked],
                             [{"account": 0, "kind": "user", "id": 9}])
            self.assertEqual(self.images(), [("setImageDrawable", {"image": "placeholder"})] * 2)
            self.assertIsNone(first.getImageReceiver().getBitmap())
            del self.seen[:]
        self.arrive(scope, 0, "/cache/avatar-9.jpg")
        with bridge.runtime.context(scope):
            self.assertEqual(self.images(), [("setImageBitmap", {"image": "/cache/avatar-9.jpg"})] * 2)
            self.assertEqual(first.getImageReceiver().getBitmap().path, "/cache/avatar-9.jpg")
            del self.seen[:]
            # Kept for the plugin's lifetime: the next view has it at once, after its placeholder.
            third = self.reference(BACKUP, "third")
            third.setForUserOrChat(user, placeholder)
            self.assertEqual((len(self.asked), self.images()),
                             (1, [("setImageDrawable", {"image": "placeholder"}), ("setImageBitmap", {"image": "/cache/avatar-9.jpg"})]))

    def test_a_view_given_something_else_meanwhile_keeps_it_and_no_photo_keeps_the_placeholder(self):
        scope = self.load(imports=AVATAR_IMPORTS)
        module = scope.module
        placeholder = self.Placeholder()
        with bridge.runtime.context(scope):
            view = self.reference(BACKUP, "view")
            view.setForUserOrChat(self.user(module), placeholder)
            # The row is reused for a peer without a photo before the first photo arrives.
            view.setForUserOrChat(self.user(module, 10, photo=0), placeholder)
            self.assertEqual(len(self.asked), 1)
            del self.seen[:]
        self.arrive(scope, 0, "/cache/avatar-9.jpg")
        self.assertEqual(self.images(), [])
        with bridge.runtime.context(scope):
            # No photo on the host either (null), a host that refuses, another account for the receiver.
            other = self.reference(BACKUP, "other")
            other.setForUserOrChat(self.user(module, 11), placeholder)
        self.arrive(scope, 1, None)
        with bridge.runtime.context(scope):
            self.assertIsNone(other.getImageReceiver().getBitmap())
            self.refuse = True
            other.setForUserOrChat(self.user(module, 12), placeholder)
            self.refuse = False
            receiver = other.getImageReceiver()
            receiver.setCurrentAccount(2)
            receiver.setAllowLoadingOnAttachedOnly(True)
            receiver.setCrossfadeWithOldImage(False)
            other.setForUserOrChat(self.user(module, 12), placeholder)
            self.assertEqual((self.asked[-1]["account"], self.asked[-1]["id"], receiver.getCurrentAccount()), (2, 12, 2))
            with self.assertRaises(bridge.UnsupportedAPI):
                receiver.setAutoRepeat
        self.assertEqual([item for item in self.images() if item[0] == "setImageBitmap"], [])


class FileImageTests(PeerPhotoTests):
    """``setImage`` of a document: through the file loader, shown when the file is whole."""

    def setUp(self):
        super().setUp()
        self.operations("telegram.files.path", "telegram.files.load", "scheduler.schedule", "scheduler.cancel")
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.file, self.loads = os.path.join(folder.name, "sticker.webp"), []
        perform = self.host.perform

        def serving(request):
            operation, arguments = request["operation"], request["arguments"]
            if operation == "telegram.files.path":
                return self.file
            if operation == "telegram.files.load":
                self.loads.append({key: value for key, value in arguments.items() if key not in ("target", "parent")})
                return {"state": "loading", "progress": 0.5} if arguments.get("status") else None
            return perform(request)
        self.host.perform = serving

    def tick(self, scope):
        timers = [(token, item[1]) for token, item in list(self.host.tokens.items()) if "delay_ms" in item[1]]
        for token, arguments in timers:
            del self.host.tokens[token]
            bridge.invoke_callback_json(json.dumps({"version": 1, "plugin_id": scope.plugin_id,
                                                    "callback_id": arguments["callback"]["$callback"], "arguments": []}))
        return [arguments["delay_ms"] for token, arguments in timers]

    def test_a_still_sticker_is_loaded_and_shown_when_the_file_is_whole(self):
        from _ayu_javalib import telegram_avatars as avatars
        self.assertEqual([avatars._hint(text) for text in ("50_50", "56_56_firstframe", "b", None)], [(50, 50), (56, 56), None, None])
        scope = self.load(imports=AVATAR_IMPORTS)
        module = scope.module
        with bridge.runtime.context(scope):
            document = module.TLRPC.TL_document()
            document.id, document.mime_type, document.dc_id, document.file_reference = 5, "image/webp", 2, b""
            view, other = self.reference(BACKUP, "view"), self.reference(BACKUP, "other")
            view.setImage(module.ImageLocation.getForDocument(document), None, self.Placeholder(), document)
            other.setImage(module.ImageLocation.getForDocument(document), None, None, document)
            # Not there yet: the download is started and the placeholder shows.
            self.assertEqual([item for item in self.loads if "status" not in item], [{"account": 0, "priority": 1, "cache_type": 0}] * 2)
            self.assertEqual(self.images(), [("setImageDrawable", {"image": "placeholder"}), ("setImageDrawable", None)])
            del self.seen[:]
            # The second view is given a peer without a photo before the file arrives.
            other.setForUserOrChat(self.user(module, 10, photo=0), self.Placeholder())
            del self.seen[:]
        self.assertIn(250, self.tick(scope))
        self.assertEqual(self.images(), [])
        with open(self.file, "wb") as handle:
            handle.write(b"RIFF")
        self.tick(scope)
        self.assertEqual(self.images(), [("setImageBitmap", {"image": self.file})])
        with bridge.runtime.context(scope):
            self.assertEqual(view.getImageReceiver().getBitmap().path, self.file)
            del self.seen[:]
            # A file that is already whole is shown at the call.
            third = self.reference(BACKUP, "third")
            third.setImage(module.ImageLocation.getForDocument(document), None, None, document)
            self.assertEqual(self.images(), [("setImageDrawable", None), ("setImageBitmap", {"image": self.file})])
            video = module.TLRPC.TL_document()
            video.id, video.mime_type, video.file_reference = 6, "video/webm", b""
            with self.assertRaises(bridge.UnsupportedAPI):
                third.setImage(module.ImageLocation.getForDocument(video), "50_50", None, video)


STICKER_IMPORTS = (AVATAR_IMPORTS + "from java import cast\nfrom android.graphics.drawable import Drawable\n"
                   "from android.provider import MediaStore\nfrom org.telegram.ui.Components import StickersAlert\n"
                   "from org.telegram.messenger import MediaDataController\n")
# The way chatstickers picks the alert's constructor: the shortest (Context, BaseFragment, InputStickerSet, ...).
PICK_ALERT = """
    @staticmethod
    def open_pack(context, fragment, input_set):
        best = None
        for c in StickersAlert.getClass().getConstructors():
            names = [p.getSimpleName() for p in c.getParameterTypes()]
            if len(names) >= 3 and "Context" in names[0] and "BaseFragment" in names[1] and "InputStickerSet" in names[2]:
                if best is None or len(names) < len(best.getParameterTypes()):
                    best = c
        args = [context, fragment, input_set]
        for p in best.getParameterTypes()[3:]:
            nm = p.getSimpleName()
            args.append(False if nm == "boolean" else 0 if nm in ("int", "long") else None)
        alert = best.newInstance(*args)
        alert.show()
        return [p.getSimpleName() for p in best.getParameterTypes()]
"""


class ChatStickersTests(FileImageTests):
    """What a sticker browser asks for: the pack screen, the abstract drawable type, bounded downloads, the gallery."""

    def setUp(self):
        super().setUp()
        self.operations("telegram.navigation.open", "intents.launch")
        self.opened = []
        perform = self.host.perform

        def opening(request):
            if request["operation"] == "telegram.navigation.open":
                self.opened.append(request["arguments"])
                return None
            return perform(request)
        self.host.perform = opening

    def test_the_pack_alert_is_found_by_its_parameter_types_and_opens_the_apps_screen(self):
        scope = self.load(imports=STICKER_IMPORTS, body=PICK_ALERT)
        module = scope.module
        with bridge.runtime.context(scope):
            named = module.TLRPC.TL_inputStickerSetID()
            named.id, named.access_hash = 77, -(1 << 62)
            context = self.reference(BACKUP, "context")
            self.assertEqual(module.Plugin.open_pack(context, None, named),
                             ["Context", "BaseFragment", "InputStickerSet", "TL_messages_stickerSet", "StickersAlertDelegate", "boolean"])
            short = module.TLRPC.TL_inputStickerSetShortName()
            short.short_name = "Animals"
            module.StickersAlert(context, None, short, None, None, None, True).show()
            self.assertEqual(self.opened, [{"account": 0, "sticker_set": {"id": 77, "access_hash": -(1 << 62)}},
                                           {"account": 0, "sticker_set": {"short_name": "Animals"}}])
            self.assertEqual(len(module.StickersAlert.getClass().getConstructors()), 5)
            refused = [lambda: module.StickersAlert(context, None, named, None, object(), False),
                       lambda: module.StickersAlert(context, named, named, None),
                       lambda: module.StickersAlert(context, None, module.TLRPC.TL_inputStickerSetEmpty(), None, None, False)]
            for call in refused:
                with self.assertRaises(bridge.UnsupportedAPI):
                    call()
            self.assertEqual(len(self.opened), 2)

    def test_the_abstract_drawable_casts_and_cannot_be_built(self):
        from _ayu_javalib import java_lang
        scope = self.load(imports=STICKER_IMPORTS)
        module = scope.module
        with bridge.runtime.context(scope):
            self.assertIsNone(module.cast(module.Drawable, None))
            shape, avatar = self.reference(SHAPE, "shape"), module.AvatarDrawable()
            self.assertIs(module.cast(module.Drawable, shape), shape)
            self.assertIs(module.cast(module.Drawable, avatar), avatar)
            with self.assertRaises(TypeError):
                module.cast(module.Drawable, "text")
            with self.assertRaises(bridge.UnsupportedAPI):
                module.cast(module.Drawable, self.reference(BACKUP, "view"))
            with self.assertRaises(java_lang.InstantiationException):
                module.Drawable()
            # The thumbnail argument of chatstickers: no placeholder.
            document = module.TLRPC.TL_document()
            document.id, document.mime_type, document.dc_id, document.file_reference = 5, "image/webp", 2, b""
            self.reference(BACKUP, "cell").setImage(module.ImageLocation.getForDocument(document), "100_100",
                                                    module.cast(module.Drawable, None), document)
            self.assertEqual(self.images(), [("setImageDrawable", None)])

    def test_a_screen_of_stickers_downloads_eight_at_a_time_and_a_set_is_found_by_its_id(self):
        scope = self.load(imports=STICKER_IMPORTS)
        module = scope.module
        with bridge.runtime.context(scope):
            views = []
            for index in range(20):
                document = module.TLRPC.TL_document()
                document.id, document.mime_type, document.dc_id, document.file_reference = 100 + index, "image/webp", 2, b""
                views.append(self.reference(BACKUP, f"cell{index}"))
                views[-1].setImage(module.ImageLocation.getForDocument(document), "100_100", None, document)
            started = lambda: len([item for item in self.loads if "status" not in item])
            self.assertEqual(started(), 8)
            del self.seen[:]
        # Nothing arrives, nothing more starts.
        self.assertIn(250, self.tick(scope))
        self.assertEqual((started(), self.images()), (8, []))
        with open(self.file, "wb") as handle:
            handle.write(b"RIFF")
        self.tick(scope)
        # The fake keeps every file at one path: the eight are shown and the twelve that waited find theirs whole.
        self.assertEqual((started(), len(self.images())), (8, 20))
        with bridge.runtime.context(scope):
            controller = module.MediaDataController.getInstance(0)
            self.assertIsNone(controller.getStickerSetById(77))
            loaded = module.TLRPC.TL_messages_stickerSet()
            loaded.set = module.TLRPC.TL_stickerSet()
            loaded.set.id, loaded.set.short_name, loaded.set.title = 77, "Animals", "Animals of the night"
            controller.putStickerSet(loaded)
            self.assertEqual(controller.getStickerSetById(77).set.title, "Animals of the night")
            self.assertIsNone(module.MediaDataController.getInstance(1).getStickerSetById(77))

    def sticker_cell(self):
        self.operations("telegram.request", "image.decode")
        tags = {}
        self.declare(BACKUP, {"setTag": lambda target, args: tags.update({target["$handle"]: args[0]}),
                              "getTag": lambda target, args: tags.get(target["$handle"]),
                              "setColorFilter": lambda target, args: self.seen.append(("setColorFilter", args))})
        self.declare(BACKUP, table=entry(constructor=True, methods=list(self.script[BACKUP])))
        return self.load(imports=STICKER_IMPORTS)

    def test_indexed_stickers_use_the_controllers_account_and_drop_late_previews(self):
        scope = self.sticker_cell()
        module = scope.module
        with bridge.runtime.context(scope):
            view = self.reference(BACKUP, "sticker")
            controller = module.MediaDataController.getInstance(2)
            pack = module.TLRPC.TL_messages_stickerSet()
            pack.set = module.TLRPC.TL_stickerSet()
            pack.set.short_name, pack.set.id = "Orbits", 5
            still, animated = module.TLRPC.TL_document(), module.TLRPC.TL_document()
            for i, doc in enumerate((still, animated)):
                doc.id, doc.dc_id, doc.file_reference = 1 + i, 4, b""
                pack.documents.add(doc)
            still.mime_type, animated.mime_type = "image/webp", "application/x-tgsticker"
            thumb = module.TLRPC.TL_photoSize()
            thumb.type, thumb.w, thumb.h, thumb.size = "m", 320, 320, 4000
            animated.thumbs = [thumb]
            controller.putStickerSet(pack)
            controller.setPlaceholderImageByIndex(view, "Orbits", 1, "120_120", None)
            self.assertEqual((view.getTag(), self.asked[0]["thumb"], self.asked[0]["account"]), ("sticker_Orbits_1", "m", 2))
            self.assertEqual(self.seen[:2], [("setImageDrawable", [None]), ("setColorFilter", [None])])
            view.setTag("another cell")
        self.arrive(scope, 0, self.file)
        self.assertEqual(self.images(), [("setImageDrawable", None)])
        with bridge.runtime.context(scope):
            controller.setPlaceholderImageByIndex(view, "Orbits", 0, "100_100")
            self.assertEqual(self.loads[0]["account"], 2)
            controller.setPlaceholderImageByIndex(view, "Orbits", -1, None)
            with open(self.file, "wb") as handle:
                handle.write(b"RIFF")
        self.tick(scope)
        self.assertNotIn("setImageBitmap", dict(self.images()))
        with bridge.runtime.context(scope):
            controller.setPlaceholderImageByIndex(view, "Orbits", 0, "100_100")
            self.assertEqual(self.images()[-1], ("setImageBitmap", {"image": self.file}))
            with self.assertRaises(bridge.UnsupportedAPI):
                controller.setPlaceholderImageByIndex(view, "Orbits", 0, None, object())
            with self.assertRaises(TypeError):
                controller.setPlaceholderImageByIndex(None, "Orbits", 0, None)

    def test_a_set_answer_for_a_recycled_cell_cannot_start_a_file_load(self):
        scope = self.sticker_cell()
        module = scope.module
        with bridge.runtime.context(scope):
            controller = module.MediaDataController.getInstance(3)
            view = self.reference(BACKUP, "recycled")
            waiting = []
            with patch.object(module.MediaDataController, "getStickerSet", side_effect=lambda *args: waiting.append(args)):
                controller.setPlaceholderImageByIndex(view, "Past", 0, "70_70")
                controller.setPlaceholderImageByIndex(view, "Current", 1, "70_70")
            self.assertEqual([(a.short_name, h, cache) for a, h, cache, _ in waiting], [("Past", 0, False), ("Current", 0, False)])
            self.seen.clear()
            waiting[0][-1](None)
            self.assertEqual(self.seen, [])
            waiting[1][-1](None)
            self.assertEqual(self.images(), [("setImageDrawable", None)])

    def test_an_animated_sticker_shows_its_still_thumbnail_which_the_host_reads(self):
        scope = self.load(imports=STICKER_IMPORTS)
        module = scope.module
        with bridge.runtime.context(scope):
            views = []
            for index in range(10):
                document = module.TLRPC.TL_document()
                document.id, document.mime_type, document.dc_id, document.file_reference = 200 + index, "application/x-tgsticker", 2, b""
                thumb = module.TLRPC.TL_photoSize()
                thumb.type, thumb.w, thumb.h, thumb.size = "m", 320, 320, 4000
                views.append(self.reference(BACKUP, f"cell{index}"))
                views[-1].setImage(module.ImageLocation.getForDocument(thumb, document), "100_100", None, document)
            # Eight reads at a time, none through the file loader (it cannot name a thumbnail).
            self.assertEqual([(item["account"], item["thumb"], sorted(item)) for item in self.asked],
                             [(0, "m", ["account", "callback", "document", "thumb"])] * 8)
            self.assertEqual(self.loads, [])
            # The third cell is given something else before its thumbnail arrives.
            views[2].setImageDrawable(None)
            views[2].setForUserOrChat(self.user(module, 10, photo=0), self.Placeholder())
            del self.seen[:]
        self.arrive(scope, 0, self.file)
        self.arrive(scope, 2, self.file)
        self.arrive(scope, 1, None)
        # The first shows its thumbnail, the third's answer is dropped, the second has none; each answer starts a waiting read.
        self.assertEqual(self.images(), [("setImageBitmap", {"image": self.file})])
        self.assertEqual(len({item["document"]["tl"] for item in self.asked}), 10)

    def test_a_sticker_joins_the_favourites_and_other_lists_are_refused(self):
        from _ayu_javalib import java_lang
        self.operations("telegram.stickers.fave")
        faved = []
        perform = self.host.perform

        def faving(request):
            if request["operation"] == "telegram.stickers.fave":
                faved.append({key: value for key, value in request["arguments"].items() if key != "document"})
                return None
            return perform(request)
        self.host.perform = faving
        scope = self.load(imports=STICKER_IMPORTS)
        module = scope.module
        with bridge.runtime.context(scope):
            controller = module.MediaDataController.getInstance(0)
            sticker, photo = module.TLRPC.TL_document(), module.TLRPC.TL_document()
            sticker.id = photo.id = 5
            sticker.file_reference, sticker.mime_type = b"", "image/webp"
            attribute = module.TLRPC.TL_documentAttributeSticker()
            attribute.alt, attribute.stickerset = "s", module.TLRPC.TL_inputStickerSetEmpty()
            sticker.attributes.add(attribute)
            fave = module.MediaDataController.TYPE_FAVE
            controller.addRecentSticker(fave, None, sticker, 1700000000, False)
            controller.addRecentSticker(fave, None, sticker, 1700000000, True)
            # Android returns without a word for a document that is no sticker and for the greetings.
            controller.addRecentSticker(fave, None, photo, 1700000000, False)
            controller.addRecentSticker(module.MediaDataController.TYPE_GREETINGS, None, sticker, 0, False)
            self.assertEqual(faved, [{"account": 0, "remove": False}, {"account": 0, "remove": True}])
            with self.assertRaises(bridge.UnsupportedAPI):
                controller.addRecentSticker(module.MediaDataController.TYPE_IMAGE, None, sticker, 0, False)
            with self.assertRaises(java_lang.NullPointerException):
                controller.addRecentSticker(fave, None, None, 0, False)
            with self.assertRaises(TypeError):
                controller.addRecentSticker(fave, None, sticker, 0, 1)
            self.assertEqual(len(faved), 2)

    def test_a_bitmap_goes_to_the_gallery_as_androids_jpeg(self):
        from _ayu_javalib import android_bitmap, android_media
        self.declare("org.telegram.messenger.ApplicationLoader", {"applicationContext": "context"}, entry(static_fields=["applicationContext"]))
        scope = self.load(imports=STICKER_IMPORTS)
        module = scope.module
        written, published = [], []

        class Picture(android_bitmap.Bitmap):
            def __init__(self):
                pass

            def compress(self, compress_format, quality, stream):
                written.append((compress_format.name(), quality))
                stream.write(b"\xff\xd8jpeg")
                return True

        publishing = patch.object(android_media.MediaScannerConnection, "scanFile",
                                  staticmethod(lambda context, paths, types, callback: published.append((paths, types))))
        with bridge.runtime.context(scope), publishing:
            insert = module.MediaStore.Images.Media.insertImage
            first = insert("resolver", Picture(), "sticker_5", "Chat Stickers")
            second = insert("resolver", Picture(), "sticker_5", None)
            self.assertEqual((first, second), ("content://media/external/images/media/1001", "content://media/external/images/media/1002"))
            self.assertEqual(written, [("JPEG", 90)] * 2)
            (paths, types), (again, _) = published
            self.assertEqual(([os.path.basename(paths[0]), os.path.basename(again[0])], types), (["sticker_5.jpg", "sticker_5 (1).jpg"], ["image/jpeg"]))
            self.assertEqual(os.path.basename(os.path.dirname(paths[0])), "Pictures")
            with open(paths[0], "rb") as handle:
                self.assertEqual(handle.read(), b"\xff\xd8jpeg")
            # Android answers null for a bitmap it could not write and leaves no file behind.
            self.assertIsNone(insert("resolver", None, "", None))
            self.assertEqual((len(published), os.path.exists(os.path.join(os.path.dirname(paths[0]), "Image.jpg"))), (2, False))
            for path in (paths[0], again[0]):
                os.unlink(path)


# The field reader of chatemojistickers: plain access first, then the class chain by reflection, then nothing.
PACK_IMPORTS = ("from client_utils import send_request\nfrom java.lang import Long\nfrom java.util import ArrayList\n"
                "from org.telegram.tgnet import TLRPC\n")
PACK_BODY = """
    @staticmethod
    def field(obj, name, default=None):
        if obj is None:
            return default
        try:
            value = getattr(obj, name)
            return default if value is None else value
        except Exception:
            pass
        try:
            clazz = obj.getClass()
            while clazz is not None:
                try:
                    found = clazz.getDeclaredField(name)
                    found.setAccessible(True)
                    value = found.get(obj)
                    return default if value is None else value
                except Exception:
                    try:
                        clazz = clazz.getSuperclass()
                    except Exception:
                        clazz = None
        except Exception:
            pass
        return default

    @staticmethod
    def constructor(obj):
        try:
            value = int(obj.getConstructor())
        except Exception:
            try:
                found = obj.getClass().getDeclaredField("constructor")
                found.setAccessible(True)
                value = int(found.get(None))
            except Exception:
                value = 0
        return value - 4294967296 if value >= 2147483648 else value

    @staticmethod
    def declared(obj):
        result, clazz = [], obj.getClass()
        while clazz is not None:
            try:
                fields = clazz.getDeclaredFields()
                for i in range(len(fields)):
                    try:
                        fields[i].setAccessible(True)
                        result.append((str(fields[i].getName()), str(fields[i].getType().getName())))
                    except Exception:
                        pass
            except Exception:
                pass
            try:
                clazz = clazz.getSuperclass()
            except Exception:
                clazz = None
        return result
"""


class PackCopyFlowTests(telegram.TelegramCase):
    """The requests and readers of a pack copier (chatemojistickers), without a network: what is sent and what is read."""

    def test_fields_are_read_by_name_and_the_reflection_fallback_finds_no_more(self):
        scope = self.load(body=PACK_BODY, imports=PACK_IMPORTS)
        module = scope.module
        field, R = module.Plugin.field, module.TLRPC
        with bridge.runtime.context(scope):
            message = R.TL_message()
            message.id, message.message = 7, "hi"
            entity = R.TL_messageEntityCustomEmoji()
            entity.document_id, entity.offset, entity.length = 5001, 0, 2
            message.entities.add(entity)
            self.assertEqual((field(message, "id"), field(message, "message"), field(message, "entities").size()), (7, "hi", 1))
            # A name the class lacks: the chain is walked to its end and the default comes back, as on Android.
            self.assertEqual((field(message, "messageOwner", "none"), field(entity, "documentId", 0)), ("none", 0))
            self.assertEqual(field(entity, "document_id"), 5001)
            self.assertEqual(module.Plugin.constructor(entity), -925956616)
            # The last resort (every declared field by its type) finds nothing here: a modelled field has no
            # known type (``Field.getType`` is refused), so only the names above are read.
            self.assertEqual(module.Plugin.declared(entity), [])
            self.assertIn("document_id", [item.getName() for item in entity.getClass().getDeclaredFields()])

    def blockers(self, body):
        report = json.loads(bridge.preflight_plugin_json(telegram.harness.source("sample", body, PACK_IMPORTS)))
        return report["blockers"]

    def test_a_member_android_lacks_blocks_nothing_where_its_failure_is_absorbed(self):
        item = ("    def _item(self, keywords):\n        item = TLRPC.TL_inputStickerSetItem()\n"
                "        item.keywords = keywords\n        return item\n")
        absorbed = item + ("    def copy(self):\n        try:\n            return self._item('a')\n"
                           "        except Exception:\n            return None\n")
        self.assertEqual(self.blockers(absorbed), [])
        # The same write reached without a handler, by a second call or by the function being handed on, fails on Android.
        for extra in ("    def other(self):\n        return self._item('b')\n",
                      "    def other(self):\n        return self._item\n",
                      "    def other(self):\n        return getattr(self, '_item')('c')\n"):
            found = self.blockers(absorbed + extra)
            self.assertEqual(len(found), 1, extra)
            self.assertEqual(found[0], {"code": "MEMBER", "detail": "org.telegram.tgnet.TLRPC$TL_inputStickerSetItem.keywords (write)"})
        # A public method may be called by the SDK itself.
        public = absorbed.replace("_item", "item_of")
        self.assertEqual(len(self.blockers(public)), 1)
        # A field the class has is written as before, and one neither has stays a blocker even when absorbed.
        self.assertEqual(self.blockers(absorbed.replace("item.keywords = keywords", "item.emoji = keywords")), [])
        self.assertEqual(len(self.blockers(absorbed.replace("item.keywords", "item.captions"))), 1)

    def test_the_builder_has_no_set_cancelable_as_on_android(self):
        imports = "from org.telegram.ui.ActionBar import AlertDialog\n"
        bare = ("    def show(self, context):\n        builder = AlertDialog.Builder(context)\n"
                "        builder.setCancelable(False)\n        return builder.show()\n")
        guarded = bare.replace("        builder.setCancelable(False)\n",
                               "        try:\n            builder.setCancelable(False)\n        except Exception:\n            pass\n")
        report = lambda body: json.loads(bridge.preflight_plugin_json(telegram.harness.source("sample", body, imports)))["blockers"]
        self.assertEqual(report(guarded), [])
        self.assertEqual(report(bare), [{"code": "MEMBER", "detail": "org.telegram.ui.ActionBar.AlertDialog$Builder.setCancelable"}])
        from _ayu_javalib import telegram_ui
        self.assertFalse(hasattr(telegram_ui._AlertDialogBuilder, "setCancelable"))
        self.assertTrue(hasattr(telegram_ui.AlertDialog, "setCancelable"))

    def test_set_drawable_color_follows_androids_branches(self):
        from _ayu_javalib import telegram_ui
        seen = []

        class RemoteObject:
            def __init__(self, name):
                self._class_name = name

            def getPaint(self):
                return types.SimpleNamespace(setColor=lambda color: seen.append(("paint", color)))

            def setColorFilter(self, value):
                seen.append(("filter", value))

        scope = self.load()
        with bridge.runtime.context(scope):
            self.assertIsNone(telegram_ui._set_drawable_color(None, -1))
            telegram_ui._set_drawable_color(RemoteObject("android.graphics.drawable.ShapeDrawable"), -65536)
            self.assertEqual(seen, [("paint", -65536)])
            with self.assertRaises(TypeError):
                telegram_ui._set_drawable_color(RemoteObject("android.graphics.drawable.ShapeDrawable"), "red")
            # Any other drawable takes a MULTIPLY colour filter; this host declares no PorterDuff classes, so it is refused.
            with self.assertRaises(bridge.UnsupportedAPI):
                telegram_ui._set_drawable_color(RemoteObject("android.graphics.drawable.GradientDrawable"), -65536)
            self.assertEqual(len(seen), 1)
        self.assertIs(telegram_ui.HOST_MEMBERS["org.telegram.ui.ActionBar.Theme"]["setDrawableColor"], telegram_ui._set_drawable_color)

    def test_the_copy_requests_are_sent_and_a_keyword_is_refused_as_on_android(self):
        scope = self.load(body=PACK_BODY, imports=PACK_IMPORTS)
        module = scope.module
        field, R = module.Plugin.field, module.TLRPC
        self.host.results["telegram.request"] = 11
        seen = []
        with bridge.runtime.context(scope):
            documents = R.TL_messages_getCustomEmojiDocuments()
            ids = field(documents, "document_id")
            ids.clear()
            ids.add(module.Long.valueOf(5001))
            self.assertEqual(module.send_request(documents, lambda response, error: seen.append((response, error))), 11)
            source = R.TL_messages_getStickerSet()
            source.stickerset = R.TL_inputStickerSetID()
            source.stickerset.id, source.stickerset.access_hash, source.hash = 900, 901, 0
            module.send_request(source, lambda response, error: seen.append((response, error)))
            document = R.TL_inputDocument()
            document.id, document.access_hash, document.file_reference = 5001, 6, b"r"
            item = R.TL_inputStickerSetItem()
            item.document, item.emoji = document, "\U0001F642"
            # exteraGram's class has no such field: Chaquopy raises AttributeError and the plugin skips the document.
            with self.assertRaises(AttributeError):
                item.keywords = "smile,happy"
            create = R.TL_stickers_createStickerSet()
            create.user_id, create.title, create.short_name, create.emojis = R.TL_inputUserSelf(), "Copy", "copy_1", True
            try:
                create.text_color = False
            except AttributeError:
                pass
            create.flags = 32
            create.stickers = module.ArrayList()
            create.stickers.add(item)
            module.send_request(create, lambda response, error: seen.append((response, error)))
            add = R.TL_stickers_addStickerToSet()
            add.stickerset, add.sticker = source.stickerset, item
            module.send_request(add, lambda response, error: seen.append((response, error)))
            suggest = R.TL_stickers_suggestShortName()
            suggest.title = "Copy"
            module.send_request(suggest, lambda response, error: seen.append((response, error)))
            mine = R.TL_messages_getMyStickers()
            mine.offset_id, mine.limit = 0, 100
            module.send_request(mine, lambda response, error: seen.append((response, error)))
        sent = [arguments for name, arguments in self.host.calls if name == "telegram.request"]
        self.assertEqual(len(sent), 6)
        # The answer of createStickerSet: the new set's id is read from the response by name.
        created = R.TL_messages_stickerSet()
        created.set = R.TL_stickerSet()
        created.set.id, created.set.access_hash, created.set.title, created.set.short_name = 77, 78, "Copy", "copy_1"
        self.fire(scope, sent[2]["callback"], created.to_bridge(), None)
        response, error = seen[0]
        with bridge.runtime.context(scope):
            self.assertEqual((field(field(response, "set"), "id"), field(response, "keywords", "none") is not None, error), (77, True, None))
        failure = R.TL_error()
        failure.code, failure.text = 400, "PACK_SHORT_NAME_OCCUPIED"
        self.fire(scope, sent[3]["callback"], None, failure.to_bridge())
        with bridge.runtime.context(scope):
            self.assertEqual(field(seen[1][1], "text"), "PACK_SHORT_NAME_OCCUPIED")


class StorageQueueTests(looper_case.SeamCase):
    """``MessagesStorage.getStorageQueue()``: runnables in order on the plugin queue, apart from the named queues."""

    def test_the_storage_queue_runs_posted_runnables_in_order_and_keeps_its_own_pending_list(self):
        from _ayu_javalib import telegram_messenger
        scope = self.load('''
    def on_plugin_load(self):
        self.ran = []

    def post(self, storage, plugins):
        storage.postRunnable(lambda: self.ran.append("first"))
        storage.postRunnable(lambda: self.ran.append("second"))
        plugins.postRunnable(lambda: self.ran.append("plugins"), 50)
        storage.postRunnable(self.late, 700)
        storage.cleanupQueue()
        storage.postRunnable(lambda: self.ran.append("third"))

    def late(self):
        self.ran.append("late")
''')
        plugin = scope.instance
        storage = self.enter(scope, lambda: telegram_messenger.MessagesStorage.getInstance(0).getStorageQueue())
        self.assertIsInstance(storage, jc.DispatchQueue)
        self.assertIs(storage, self.enter(scope, lambda: telegram_messenger.MessagesStorage.getInstance(1).getStorageQueue()))
        self.assertEqual((storage.getName(), storage.isAlive()), ("storageQueue", True))
        self.assertNotIn("storageQueue", jc.QUEUE_NAMES)
        self.enter(scope, plugin.post, storage, jc.named_queue("pluginsQueue"))
        # cleanupQueue removed the storage queue's pending runnables and left the plugin queue's own.
        self.assertEqual(sorted(self.delays("pluginsQueue")), [0, 50])
        self.host.run_due()
        self.assertEqual(plugin.ran, ["third", "plugins"])
        for call in (storage.start, storage.recycle):
            with self.assertRaises(bridge.UnsupportedAPI):
                call()


if __name__ == "__main__":
    unittest.main()


# A picker that minimizes its sheet while a chat is looked at and brings it back, as its plugin writes it.
MINIMIZE = '''
from org.telegram.ui.ActionBar import BottomSheet
from ui.alert import AlertDialogBuilder


class Picker:
    def _show_sheet(self, root):
        try:
            b = BottomSheet.Builder(self.ctx, True)
            b.setCustomView(root)
            sheet = b.create()
            sheet.show()
            self._sheet = sheet
            return
        except Exception:
            pass
        b = AlertDialogBuilder(self.ctx, AlertDialogBuilder.ALERT_TYPE_MESSAGE)
        b.show()
        self._sheet = b

    def _minimize(self):
        self._sheet.hide()

    def restore(self):
        target = self._sheet.get_dialog() if isinstance(self._sheet, AlertDialogBuilder) else self._sheet
        target.show()
        target.getWindow().getDecorView().setVisibility(0)
'''


class SheetMinimizeTests(sheets_case.Case):
    """``Dialog.hide()`` on a sheet, ``show()`` again and the visibility of the sheet's own decor view."""

    def test_a_hidden_sheet_leaves_the_screen_unheard_and_show_presents_it_again(self):
        scope = self.load()
        events = []
        with bridge.runtime.context(scope):
            sheet = bridge.runtime.jclass(sheets_case.SHEET).Builder(None, True).setCustomView(self.view()).create()
            sheet.setOnDismissListener(lambda dialog: events.append("dismiss"))
            sheet.setOnHideListener(lambda dialog: events.append("hide"))
            sheet.hide()  # not on screen yet: nothing to hide, as on Android before the decor exists
            sheet.show()
            decor = sheet.getWindow().getDecorView()
            self.assertIs(sheet.getWindow().getDecorView(), decor)
            self.assertEqual((sheet.isShowing(), decor.getVisibility()), (True, 0))
            sheet.hide()
            sheet.hide()
            # AOSP ``Dialog.isShowing()``: the decor view is visible.
            self.assertEqual((sheet.isShowing(), sheet.isDismissed(), decor.getVisibility()), (False, False, 8))
        self.assertEqual(len(self.host.dismissed), 1)
        ui_case.invoke("sample", self.host.sheets()[0]["on_dismiss"])
        self.assertEqual(events, [], "The host's report of a hidden sheet reaches no listener")
        with bridge.runtime.context(scope):
            sheet.show()
            decor.setVisibility(0)
            self.assertEqual((sheet.isShowing(), decor.getVisibility()), (True, 0))
            self.assertEqual(self.host.sheets()[1]["view"], self.host.sheets()[0]["view"], "The same content comes back")
            decor.setVisibility(8)
            self.assertEqual((sheet.isShowing(), len(self.host.dismissed)), (False, 2))
            decor.setVisibility(0)
            self.assertTrue(sheet.isShowing())
            with self.assertRaises(TypeError):
                decor.setVisibility(3)
            for name in ("setBackgroundColor", "addView", "setAlpha"):
                with self.assertRaises(AttributeError):
                    getattr(decor, name)
            with self.assertRaises(AttributeError):
                sheet.getWindow().setSoftInputMode
        self.assertEqual(len(self.host.sheets()), 3)

    def test_dismissing_a_hidden_sheet_tells_the_listeners_without_the_host(self):
        scope = self.load()
        events, posted = [], []
        with bridge.runtime.context(scope):
            sheet = bridge.runtime.jclass(sheets_case.SHEET)(None, True)
            sheet.setCustomView(self.view())
            sheet.setOnDismissListener(lambda dialog: events.append("dismiss"))
            sheet.setOnHideListener(lambda dialog: events.append("hide"))
            sheet.show()
            sheet.hide()
            with patch("android_utils.run_on_ui_thread", lambda function, delay=0: posted.append(function)):
                sheet.dismiss()
                sheet.dismiss()
            # The dismiss listener is posted, as Android sends its dismiss message.
            self.assertEqual((events, len(posted), sheet.isDismissed(), sheet.isShowing()), (["hide"], 1, True, False))
            posted[0]()
            self.assertEqual(events, ["hide", "dismiss"])
        self.assertEqual(len(self.host.dismissed), 1, "Only hide() reached the host")

    def test_preflight_tells_a_sheets_decor_view_from_the_applications(self):
        import ast
        from _ayu_javalib import android_window
        uses = lambda source: android_window.static_window_uses(ast.parse(source))
        self.assertEqual(uses(MINIMIZE), [])
        # The same call on the application's window stays closed, and a sheet's window has no other member.
        self.assertEqual(uses("activity.getWindow().getDecorView().setVisibility(8)"),
                         ["getDecorView()", "getDecorView().setVisibility", "getWindow()"])
        self.assertEqual(uses(MINIMIZE + "        target.getWindow().setSoftInputMode(16)\n"
                              "        target.getWindow().getDecorView().setAlpha(0.5)\n"),
                         ["BottomSheet.getWindow().getDecorView().setAlpha", "BottomSheet.getWindow().setSoftInputMode"])
        # A name that also holds the activity's window is checked as the application's.
        mixed = MINIMIZE + "        window = target.getWindow()\n        window = self.ctx.getWindow()\n        window.getDecorView().setVisibility(0)\n"
        self.assertIn("getDecorView().setVisibility", uses(mixed))


class ContentParentTests(window_case.Case):
    """``Activity.findViewById(android.R.id.content)``: where a plugin puts a floating view over the application."""

    def test_the_content_parent_is_the_decor_view_a_plugin_may_add_to_and_no_other_id_is_found(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            context = self.context()
            content = context.findViewById(0x01020002)
            self.assertIs(content, context.getWindow().getDecorView())
            self.assertIs(context.findViewById(bridge.runtime.jclass("android.R$id").content), content)
            pill = self.view()
            content.addView(pill, bridge.runtime.jclass(window_case.PARAMS)(-2, 42, 81))
            content.removeView(pill)
            for refused in (lambda: context.findViewById(0x7F0A0001), lambda: context.findViewById(0)):
                with self.assertRaises(bridge.UnsupportedAPI):
                    refused()
            with self.assertRaises(AttributeError):
                content.getChildAt


LOCAL_DELETE = "telegram.action.delete_messages_local"


class LocalDeleteHost(actions_case.ActionHost):
    def perform(self, request):
        if request["operation"] == LOCAL_DELETE:
            self.calls.append((request["operation"], request["arguments"]))
            return None
        return super().perform(request)


class LocalDeleteTests(actions_case.ActionCase):
    """``deleteMessages(..., cacheOnly=True)``: the stored messages leave this device and nothing is sent."""

    def setUp(self):
        super().setUp()
        self.host = LocalDeleteHost(actions_case.base.OPERATIONS + actions_case.ACTIONS + [LOCAL_DELETE])
        actions_case.sys.modules["_ayu_host"].dispatch = self.host.dispatch

    def test_a_cache_only_deletion_is_local_and_takes_cloud_ids_of_one_dialog(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            controller = actions_case.messenger.MessagesController.getInstance(2)
            # The call of a cleaner after its own messages.deleteMessages: (ids, null, null, dialog, topic, forAll, mode, cacheOnly).
            controller.deleteMessages([7, 9, 7], None, None, -55, 0, True, 0, True)
            controller.deleteMessages([6], None, None, 42, False, 0, True, 0, None, 0)
            controller.deleteMessages(list(range(1, 151)), None, None, 42, 0, False, 0, True)
            self.assertEqual(self.host.named(LOCAL_DELETE)[:2], [{"account": 2, "dialog_id": -55, "ids": [7, 9]},
                                                               {"account": 2, "dialog_id": 42, "ids": [6]}])
            self.assertEqual([len(call["ids"]) for call in self.host.named(LOCAL_DELETE)[2:]], [100, 50])
            self.assertEqual(self.host.named("telegram.action.delete_messages"), [], "Nothing is sent to the server")
            controller.deleteMessages([], None, None, 42, 0, True, 0, True)
            for arguments in (([1], None, None, 0, 0, True, 0, True), ([-3], None, None, 42, 0, True, 0, True),
                              ([1], None, None, 42, 0, True, 1, True)):
                with self.assertRaises(bridge.UnsupportedAPI):
                    controller.deleteMessages(*arguments)
            self.assertEqual(len(self.host.named(LOCAL_DELETE)), 4)

    def test_a_host_without_the_local_action_refuses_cache_only(self):
        self.host = actions_case.ActionHost(actions_case.base.OPERATIONS + actions_case.ACTIONS)
        actions_case.sys.modules["_ayu_host"].dispatch = self.host.dispatch
        scope = self.load()
        with bridge.runtime.context(scope):
            with self.assertRaises(bridge.UnsupportedAPI):
                actions_case.messenger.MessagesController.getInstance(2).deleteMessages([1], None, None, 42, 0, True, 0, True)
        self.assertEqual(self.host.calls, [])


class VideoFrameTests(extractor_case.ExtractorCase):
    """``MediaMetadataRetriever.getFrameAtTime`` / ``getScaledFrameAtTime``: the host's frame of a movie as a Bitmap."""

    def setUp(self):
        super().setUp()
        self.host.capabilities["operations"] += ["media.frame"]
        self.frames, self.found = [], True
        perform = self.host.perform

        def answering(request):
            if request["operation"] != "media.frame":
                return perform(request)
            arguments = dict(request["arguments"])
            output = arguments.pop("output")
            self.frames.append(arguments)
            self.assertEqual(os.path.getsize(output), 0, "The SDK hands over an empty file")
            if self.found:
                with open(output, "wb") as stream:
                    stream.write(b"png")
            return {"found": self.found}
        self.host.perform = answering

    def test_frames_are_asked_with_androids_defaults_and_null_is_answered_where_android_has_none(self):
        from _ayu_javalib import android_bitmap, android_media as media
        scope = self.load()
        path = self.file("clip.mp4", extractor_case.movie())
        decoded = []

        def decode(output, options=None):
            with open(output, "rb") as stream:
                decoded.append((output, stream.read()))
            return "bitmap"
        with bridge.runtime.context(scope), patch.object(android_bitmap.BitmapFactory, "decodeFile", staticmethod(decode)):
            retriever = media.MediaMetadataRetriever()
            self.assertIsNone(retriever.getFrameAtTime(0), "No data source: null, as on Android")
            retriever.setDataSource(path)
            R = media.MediaMetadataRetriever
            self.assertEqual([retriever.getFrameAtTime(), retriever.getFrameAtTime(0), retriever.getFrameAtTime(1_500_000, R.OPTION_CLOSEST),
                              retriever.getScaledFrameAtTime(-1, R.OPTION_CLOSEST_SYNC, 320, 240)], ["bitmap"] * 4)
            self.assertEqual(self.frames, [{"path": path, "time_us": -1, "option": 2}, {"path": path, "time_us": 0, "option": 2},
                                           {"path": path, "time_us": 1_500_000, "option": 3},
                                           {"path": path, "time_us": -1, "option": 2, "width": 320, "height": 240}])
            self.assertEqual([data for _, data in decoded], [b"png"] * 4)
            self.assertFalse(any(os.path.exists(output) for output, _ in decoded), "The frame file is removed")
            for refused, message in ((lambda: retriever.getFrameAtTime(0, 4), "Unsupported option: 4"),
                                     (lambda: retriever.getScaledFrameAtTime(0, 2, 0, 5), "Invalid width: 0"),
                                     (lambda: retriever.getScaledFrameAtTime(0, 2, 5, -1), "Invalid height: -1")):
                with self.assertRaisesRegex(media.IllegalArgumentException, message):
                    refused()
            self.found = False
            self.assertIsNone(retriever.getFrameAtTime(0))
            # A movie without a video track, and a released retriever.
            self.tracks = [extractor_case.AUDIO]
            sound = media.MediaMetadataRetriever()
            sound.setDataSource(path)
            asked = len(self.frames)
            self.assertIsNone(sound.getFrameAtTime(0))
            self.assertEqual(len(self.frames), asked)
            retriever.release()
            with self.assertRaises(media.IllegalStateException):
                retriever.getFrameAtTime(0)


class PhotoSizeTests(HostCase):
    def test_the_photo_side_is_androids_and_doubles_in_high_quality(self):
        from pymembers_fixtures import UTILITIES
        self.declare(UTILITIES, {}, entry(static_methods=["dp"]))
        scope = self.load()
        with bridge.runtime.context(scope):
            utilities = bridge.runtime.jclass(UTILITIES)
            self.assertEqual([utilities.getPhotoSize(), utilities.getPhotoSize(False), utilities.getPhotoSize(True)], [1280, 1280, 2560])
            for refused in (lambda: utilities.getPhotoSize(1), lambda: utilities.getPhotoSize(True, True)):
                with self.assertRaises(TypeError):
                    refused()



class DeadAfterAbsentTests(telegram.TelegramCase):
    """What follows a call of a member Android lacks never runs there: it blocks nothing when a handler absorbs the raise."""

    IMPORTS = "from org.telegram.ui.Components import RLottieNative\n"

    def blockers(self, body):
        return json.loads(bridge.preflight_plugin_json(telegram.harness.source("sample", body, self.IMPORTS)))["blockers"]

    def test_code_behind_a_private_factory_is_dead_and_the_public_members_still_block(self):
        frame = {"code": "MEMBER", "detail": "org.telegram.ui.Components.RLottieNative.getFrame"}
        shape = ("    def frame(self, path, bitmap):\n"
                 "        try:\n            ptr = RLottieNative.create(path, None, 512, 512, None, False, None, False, 0)\n"
                 "        except Exception:\n            return None\n"
                 "        if not ptr:\n            return None\n"
                 "        try:\n            return RLottieNative.getFrame(ptr, 0, bitmap, True)\n"
                 "        finally:\n            try:\n                RLottieNative.destroy(ptr)\n            except Exception:\n                pass\n")
        self.assertEqual(self.blockers(shape), [])
        # Straight after the call, in the handler's own block.
        self.assertEqual(self.blockers(
            "    def frame(self, path, bitmap):\n        try:\n            ptr = RLottieNative.create(path)\n"
            "            return RLottieNative.getFrame(ptr, 0, bitmap, True)\n        except Exception:\n            return None\n"), [])
        # A handler that goes on lets the later call run with whatever it left.
        self.assertEqual(self.blockers(shape.replace("        except Exception:\n            return None\n        if not ptr",
                                                     "        except Exception:\n            ptr = 1\n        if not ptr")), [frame])
        # A branch around the absent call, and a call that comes first.
        self.assertEqual(self.blockers(
            "    def frame(self, path, bitmap):\n        try:\n            if path:\n                ptr = RLottieNative.create(path)\n"
            "            return RLottieNative.getFrame(path, 0, bitmap, True)\n        except Exception:\n            return None\n"), [frame])
        self.assertEqual(self.blockers(
            "    def frame(self, path, bitmap):\n        try:\n            got = RLottieNative.getFrame(path, 0, bitmap, True)\n"
            "            RLottieNative.destroy(path)\n            return got\n        except Exception:\n            return None\n"), [frame])
        # Unabsorbed, the absent call is itself the blocker and hides nothing.
        self.assertEqual(sorted(item["detail"] for item in self.blockers(
            "    def frame(self, path, bitmap):\n        ptr = RLottieNative.create(path)\n"
            "        return RLottieNative.getFrame(ptr, 0, bitmap, True)\n")),
            ["org.telegram.ui.Components.RLottieNative.create", "org.telegram.ui.Components.RLottieNative.getFrame"])
        # The public factory exists on Android, so what follows it runs there: both stay blockers.
        self.assertEqual(sorted(item["detail"] for item in self.blockers(
            "    def frame(self, path, bitmap):\n        try:\n            lottie = RLottieNative.createFromFile(path)\n"
            "            return RLottieNative.getFrame(lottie, 0, bitmap, True)\n        except Exception:\n            return None\n")),
            ["org.telegram.ui.Components.RLottieNative.createFromFile", "org.telegram.ui.Components.RLottieNative.getFrame"])

    def test_the_class_has_androids_public_surface_and_serves_none_of_it(self):
        from _ayu_javalib import telegram_stickers
        lottie = telegram_stickers.RLottieNative
        for name in ("createFromFile", "createFromRawJson", "getFramesCount", "getDuration", "getFrame", "getFrameCount", "getFps",
                     "isRecycled", "recycle"):
            self.assertTrue(callable(getattr(lottie, name)), name)
        for name in ("create", "createWithJson", "destroy", "nCreate", "nGetFrame"):
            self.assertFalse(hasattr(lottie, name), name)
        with self.assertRaises(bridge.UnsupportedAPI):
            lottie.createFromFile("/tmp/sticker.tgs")
        with self.assertRaises(TypeError):
            lottie(1, [0, 0, 0])


import test_pil_pixels as pixels_case


class _PaletteHost(pixels_case.Host):
    """The pixel host with the value-moving operations a palette image is made of."""

    def call(self, operation, arguments):
        if operation == "image.point":
            self.calls.append((operation, arguments))
            mode, width, height, data = self.images[arguments["image"]]
            bands, table = pixels_case.BANDS[mode], arguments["table"]
            return self.store(mode, width, height, bytes(table[(index % bands) * 256 + value] for index, value in enumerate(data)))
        if operation == "image.merge":
            self.calls.append((operation, arguments))
            planes = [self.images[ident] for ident in arguments["bands"]]
            return self.store(arguments["mode"], planes[0][1], planes[0][2], bytes(value for pixel in zip(*(plane[3] for plane in planes)) for value in pixel))
        if operation == "image.paste" and "mask" in arguments:
            self.calls.append((operation, arguments))
            mode, width, _, data = self.images[arguments["image"]]
            _, source_width, source_height, source = self.images[arguments["source"]]
            mask = self.images[arguments["mask"]][3]
            assert mode == "L" and arguments["box"] == [0, 0] and source_width == width
            for index in range(source_width * source_height):
                if mask[index] == 255:
                    data[index] = source[index]
            return None
        if operation == "image.encode" and "images" in arguments:
            self.calls.append((operation, arguments))
            self.written = [(self.images[ident][0], bytes(self.images[ident][3])) for ident in arguments["images"]]
            return {"bytes": 1}
        return super().call(operation, arguments)


class PaletteImageTests(pixels_case.HostCase):
    def setUp(self):
        super().setUp()
        self.host = _PaletteHost()
        from PIL import Image
        self.Image = Image

    def picture(self, colors, width=4):
        image = self.Image.new("RGB", (width, len(colors) // width), (0, 0, 0))
        image.putdata(colors)
        return image

    def test_quantize_makes_a_palette_image_whose_colors_convert_back(self):
        Image = self.Image
        self.assertEqual((Image.FASTOCTREE, Image.Quantize.MEDIANCUT, Image.Dither.NONE, Image.NONE, Image.Dither.FLOYDSTEINBERG), (2, 0, 0, 0, 3))
        colors = [(255, 0, 0)] * 6 + [(0, 255, 0)] * 5 + [(0, 0, 255)] * 4 + [(250, 250, 250)]
        paletted = self.picture(colors).quantize(colors=255, method=Image.FASTOCTREE, dither=Image.Dither.NONE)
        self.assertEqual((paletted.mode, paletted.size, paletted.getbands()), ("P", (4, 4), ("P",)))
        palette = paletted.getpalette()
        self.assertEqual(sorted(tuple(palette[start:start + 3]) for start in range(0, len(palette), 3)), sorted(set(colors)))
        self.assertEqual(list(paletted.convert("RGB").getdata()), colors)
        self.assertEqual(paletted.copy().getpalette(), palette)
        # Fewer colors than the picture has: every pixel takes the mean of its box.
        two = self.picture(colors).quantize(2)
        self.assertEqual(len(two.getpalette()), 6)
        self.assertEqual(len(set(two.convert("RGB").getdata())), 2)
        for refused in (lambda: self.picture(colors).quantize(0), lambda: self.picture(colors).quantize(257)):
            with self.assertRaises(ValueError):
                refused()
        for refused in (lambda: self.picture(colors).quantize(8, kmeans=2), lambda: Image.new("RGBA", (2, 2)).quantize(8),
                        lambda: paletted.resize((2, 2)), lambda: paletted.getcolors(), lambda: paletted.convert("LA"),
                        lambda: paletted.paste(self.picture(colors)), lambda: Image.new("P", (2, 2), (1, 2, 3))):
            with self.assertRaises(bridge.UnsupportedAPI):
                refused()

    def test_a_shared_palette_takes_the_nearest_entry_as_pillow_finds_it(self):
        Image = self.Image
        base = Image.new("L", (1, 1), 0)
        base.putpalette([0, 0, 0, 100, 100, 100, 103, 100, 100, 255, 255, 255])
        self.assertEqual(base.mode, "P")
        picture = self.picture([(3, 3, 3), (101, 101, 101), (103, 100, 100), (104, 100, 100), (200, 200, 200), (90, 90, 90), (255, 255, 255), (0, 0, 0)])
        mapped = picture.quantize(palette=base, dither=Image.Dither.NONE)
        # Colors are looked up by six bits a channel: 101 and 103 are 100, where the lower index wins; 104 is nearer 103.
        self.assertEqual(list(mapped.getdata()), [0, 1, 1, 2, 3, 1, 3, 0])
        self.assertEqual(mapped.getpalette(), base.getpalette())
        asked = self.host.count("image.pixels.get")
        self.assertEqual(list(picture.quantize(palette=base, dither=0).getdata()), [0, 1, 1, 2, 3, 1, 3, 0])
        self.assertEqual(self.host.count("image.pixels.get"), asked + 2)
        with self.assertRaises(bridge.UnsupportedAPI):
            picture.quantize(palette=base)  # Pillow's default dithers
        with self.assertRaises(ValueError):
            picture.quantize(palette=picture)
        with self.assertRaises(ValueError):
            Image.new("RGBA", (1, 1)).quantize(palette=base, dither=0)

    def test_clear_palette_frames_are_saved_as_an_animation_that_clears_between_frames(self):
        Image = self.Image
        colors = [(255, 0, 0)] * 8 + [(0, 0, 255)] * 8
        palette = self.picture(colors).quantize(colors=255, method=2, dither=0)
        frames = []
        for hole in (0, 5):
            paletted = self.picture(colors).quantize(palette=palette, dither=0)
            mask = Image.new("L", (4, 4), 0)
            mask.putpixel((hole % 4, hole // 4), 255)
            paletted.paste(Image.new("P", paletted.size, 255), mask=mask)
            paletted.info["transparency"] = 255
            self.assertEqual(paletted.getpixel((hole % 4, hole // 4)), 255)
            frames.append(paletted)
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "out.gif")
            frames[0].save(path, save_all=True, append_images=frames[1:], duration=40, loop=0, disposal=2, transparency=255, optimize=False)
            sent = self.host.calls[-1][1]
            self.assertEqual((sent["format"], sent["durations"], sent["loop"], sent["path"]), ("GIF", [40, 40], 0, os.path.realpath(path)))
            for (mode, data), hole in zip(self.host.written, (0, 5)):
                self.assertEqual(mode, "RGBA")
                pixels = [tuple(data[start:start + 4]) for start in range(0, len(data), 4)]
                self.assertEqual([index for index, pixel in enumerate(pixels) if pixel[3] == 0], [hole])
                self.assertEqual([pixel[:3] for index, pixel in enumerate(pixels) if index != hole], [color for index, color in enumerate(colors) if index != hole])
            # The encoder clears the canvas between frames: any other disposal of frames with clear pixels is refused.
            for params in ({}, {"disposal": 1}, {"disposal": 3}, {"disposal": [2, 2]}, {"disposal": 2, "transparency": b"\x00"}):
                with self.assertRaises(bridge.UnsupportedAPI, msg=str(params)):
                    frames[0].save(path, save_all=True, append_images=frames[1:], duration=40, **params)
            with self.assertRaises(bridge.UnsupportedAPI):
                self.picture(colors).save(path, save_all=True, transparency=3, disposal=2)
            # One frame: the colors, with the clear index as alpha.
            self.assertEqual(frames[0].convert("RGBA").getpixel((0, 0)), (0, 0, 0, 0))
            self.assertEqual(frames[0].convert("RGBA").getpixel((1, 0)), (255, 0, 0, 255))
            self.assertNotIn("transparency", frames[0].convert("RGBA").info)
            self.assertEqual(frames[0].convert("RGB").info["transparency"], (0, 0, 0))
