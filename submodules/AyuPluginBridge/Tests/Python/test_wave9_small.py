"""The ``small`` lane: members of the input field and the plugin list screen that ``shortcuts`` uses."""
from __future__ import annotations

import json
import os
import tempfile
import time
import types
import unittest
from unittest.mock import patch

import test_threads_model as model
import test_telegram_host as telegram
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


if __name__ == "__main__":
    unittest.main()
