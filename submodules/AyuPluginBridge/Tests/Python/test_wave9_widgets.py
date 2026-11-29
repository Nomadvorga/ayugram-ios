"""Wave 9 widgets lane: hiding the keyboard (``View.getWindowToken``, ``InputMethodManager``, ``AndroidUtilities``)
``TextView.getLayout()`` and the text of an ``EditText`` (``getText()``, the arguments of its watchers)."""
from __future__ import annotations

import ast
import json
import sys
import unittest

import test_android_window as window
import test_bridge as fixtures
import _ayu_javalib as javalib
import _ayu_operations as operations
import ayu_bridge as bridge
from java import dynamic_proxy, jclass
from _ayu_javalib import android_text, android_window
from _ayu_javalib import java_lang

HIDE = "window.keyboard.hide"
UTILITIES = "org.telegram.messenger.AndroidUtilities"
PLUGIN = """
from android.widget import FrameLayout
def leave(ctx):
    field = FrameLayout(ctx)
    imm = ctx.getSystemService(ctx.INPUT_METHOD_SERVICE)
    return imm.hideSoftInputFromWindow(field.getWindowToken(), 0)
"""


class KeyboardHost(window.WindowHost):
    def __init__(self):
        super().__init__()
        self.capabilities["operations"].append(HIDE)
        self.capabilities["classes"].append(UTILITIES)
        self.keyboard, self.hidden = True, []

    def perform(self, request):
        if request["operation"] == HIDE:
            self.hidden.append(request["arguments"])
            up, self.keyboard = self.keyboard, False
            return up
        return super().perform(request)


class KeyboardTests(window.Case):
    def setUp(self):
        super().setUp()
        self.host = KeyboardHost()
        sys.modules["_ayu_host"].dispatch = self.host.dispatch

    def manager(self):
        return self.context().getSystemService("input_method")

    def test_every_host_view_class_serves_its_window_token(self):
        for name in android_window._VIEW_CLASSES:
            self.assertIs(javalib.host_member(name, "getWindowToken")[0], android_window._view_window_token, name)
        scope = self.load()
        with bridge.runtime.context(scope):
            view, other = self.view(), self.view(window.FRAME)
            token = view.getWindowToken()
            self.assertIsNotNone(token)
            # Android hands every view of a window the same IBinder.
            self.assertIs(other.getWindowToken(), token)
            with self.assertRaises(TypeError):
                view.getWindowToken(0)
            self.host.attached = False
            self.assertIsNone(view.getWindowToken())

    def test_hiding_asks_the_host_for_the_window_of_the_token_and_answers_whether_a_keyboard_was_up(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            view, manager = self.view(), self.manager()
            token = view.getWindowToken()
            self.assertIs(manager.hideSoftInputFromWindow(token, 0), True)
            self.assertIs(manager.hideSoftInputFromWindow(token, manager.HIDE_NOT_ALWAYS), False)
            self.assertEqual([call["view"]["$handle"] for call in self.host.hidden], [view._handle] * 2)
            # Android answers false for a token that is not the served window's.
            self.assertIs(manager.hideSoftInputFromWindow(None, 0), False)
            self.host.attached = False
            self.assertIs(manager.hideSoftInputFromWindow(token, 0), False)
            self.assertEqual(len(self.host.hidden), 2)
            with self.assertRaises(TypeError):
                manager.hideSoftInputFromWindow(token, "0")
            with self.assertRaises(TypeError):
                manager.hideSoftInputFromWindow(view, 0)
            with self.assertRaises(bridge.UnsupportedAPI):
                manager.hideSoftInputFromWindow(token, 0, object())

    def test_android_utilities_hides_for_a_view_and_ignores_null(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            utilities, view = bridge.runtime.jclass(UTILITIES), self.view()
            self.assertIsNone(utilities.hideKeyboard(None))
            self.assertEqual(self.host.hidden, [])
            self.assertIsNone(utilities.hideKeyboard(view))
            self.assertEqual(len(self.host.hidden), 1)
            self.host.attached = False
            utilities.hideKeyboard(view)
            self.assertEqual(len(self.host.hidden), 1)
            with self.assertRaises(TypeError):
                utilities.hideKeyboard()

    def test_a_host_without_the_operation_refuses_and_preflight_says_so(self):
        self.assertEqual(android_window.static_window_uses(ast.parse(PLUGIN)), ["hideSoftInputFromWindow()"])
        self.assertEqual(android_window.static_window_uses(ast.parse("def hideSoftInputFromWindow(a, b): pass\nx.hideSoftInputFromWindow(1, 2)")), [])
        self.assertEqual(operations.WINDOW_USES["hideSoftInputFromWindow()"], ((HIDE,),))
        self.assertNotIn("hideSoftInputFromWindow", operations.UNPROVIDED_MEMBERS)
        self.assertEqual(javalib.host_member(UTILITIES, "hideKeyboard")[0].__ayu_requires__, (HIDE,))

        def blockers():
            report = json.loads(bridge.preflight_plugin_json(fixtures.source(imports=PLUGIN)))
            return [(item["code"], item["detail"]) for item in report["blockers"]]

        self.assertEqual(blockers(), [])
        self.host.capabilities["operations"].remove(HIDE)
        bridge.runtime.capabilities = None
        self.assertEqual(blockers(), [("OPERATION", HIDE + " (hideSoftInputFromWindow())")])


TEXT, LAYOUT = "android.widget.TextView", "ui.text_layout"
SCROLLER = """
from android.widget import TextView
def line_top(ctx, offset):
    label = TextView(ctx)
    layout = label.getLayout()
    return None if layout is None else layout.getLineTop(layout.getLineForOffset(offset))
"""


class LayoutHost(window.WindowHost):
    def __init__(self):
        super().__init__()
        self.capabilities["operations"].append(LAYOUT)
        self.capabilities["classes"].append(TEXT)
        self.capabilities["members"] = {"version": 1, "classes": {TEXT: {
            "constructor": True, "methods": ["setText"], "fields": [], "writable_fields": [], "static_methods": [],
            "static_fields": [], "results": {}}}}
        self.layout, self.asked = {"width": 268, "starts": [0, 12, 31, 40], "tops": [0, 27, 55, 82]}, []

    def perform(self, request):
        if request["operation"] == LAYOUT:
            self.asked.append(request["arguments"])
            return self.layout
        return super().perform(request)


class TextLayoutTests(window.Case):
    def setUp(self):
        super().setUp()
        self.host = LayoutHost()
        sys.modules["_ayu_host"].dispatch = self.host.dispatch

    def test_the_layout_is_a_record_of_the_lines_the_host_answered(self):
        self.assertIs(javalib.host_member(TEXT, "getLayout")[0], android_text._text_layout)
        self.assertIsNone(javalib.host_member("android.widget.EditText", "getLayout"))
        scope = self.load()
        with bridge.runtime.context(scope):
            label = self.view(TEXT)
            layout = label.getLayout()
            self.assertIsInstance(layout, android_text.Layout)
            self.assertEqual([call["view"]["$handle"] for call in self.host.asked], [label._handle])
            self.assertEqual((layout.getLineCount(), layout.getWidth(), layout.getHeight()), (3, 268, 82))
            # ``Layout.getLineForOffset``: the last line that starts at or before the offset, clamped at both ends.
            self.assertEqual([layout.getLineForOffset(offset) for offset in (-5, 0, 11, 12, 30, 31, 39, 40, 999)],
                             [0, 0, 0, 1, 1, 2, 2, 2, 2])
            self.assertEqual([layout.getLineTop(line) for line in range(4)], [0, 27, 55, 82])
            self.assertEqual([layout.getLineBottom(line) for line in range(3)], [27, 55, 82])
            self.assertEqual([layout.getLineStart(line) for line in range(4)], [0, 12, 31, 40])
            self.assertEqual([layout.getLineEnd(line) for line in range(3)], [12, 31, 40])
            for call in (lambda: layout.getLineTop(4), lambda: layout.getLineTop(-1), lambda: layout.getLineBottom(3),
                         lambda: layout.getLineEnd(3)):
                with self.assertRaises(android_text.IndexOutOfBoundsException):
                    call()
            with self.assertRaises(TypeError):
                label.getLayout(1)
            # The record does not follow the view: a later answer is another layout.
            self.host.layout = {"width": 268, "starts": [0, 0], "tops": [0, 27]}
            self.assertEqual((layout.getLineCount(), label.getLayout().getLineCount()), (3, 1))
            self.host.layout = None
            self.assertIsNone(label.getLayout())
            self.host.layout = {"width": 268, "starts": [0, 5], "tops": [0]}
            with self.assertRaises(bridge.UnsupportedAPI):
                label.getLayout()
            with self.assertRaises(bridge.UnsupportedAPI):
                android_text.Layout()

    def test_a_host_without_the_operation_keeps_the_member_a_blocker(self):
        def blockers():
            report = json.loads(bridge.preflight_plugin_json(fixtures.source(imports=SCROLLER)))
            return [(item["code"], item["detail"]) for item in report["blockers"]]

        self.assertEqual(blockers(), [])
        self.host.capabilities["operations"].remove(LAYOUT)
        bridge.runtime.capabilities = None
        self.assertEqual(blockers(), [("MEMBER", TEXT + ".getLayout")])


EDIT, WATCHER = "android.widget.EditText", "android.text.TextWatcher"
TABLE = {"constructor": True, "methods": ["getText", "setText"], "fields": [], "writable_fields": [], "static_methods": [],
         "static_fields": [], "results": {}}


class FieldHost(window.WindowHost):
    """A field whose text the two operations read and edit, as the Swift host does."""

    def __init__(self):
        super().__init__()
        self.capabilities["operations"] += list(android_text.FILTER_OPERATIONS)
        self.capabilities["classes"] += [EDIT, WATCHER]
        self.capabilities["proxy_interfaces"][WATCHER] = ["beforeTextChanged", "onTextChanged", "afterTextChanged"]
        self.capabilities["members"] = {"version": 1, "classes": {EDIT: TABLE}}
        self.text, self.reads, self.edits, self.logged = "", 0, [], []
        self.filtering, self.commits, self.set = [], [], []

    def perform(self, request):
        operation, arguments = request["operation"], request["arguments"]
        if operation == "ui.text_read":
            self.reads += 1
            return self.text
        if operation == "ui.text_replace":
            units = java_lang.units(self.text)
            start = len(units) if arguments["start"] is None else arguments["start"]
            end = len(units) if arguments["end"] is None else arguments["end"]
            if not 0 <= start <= end <= len(units):
                raise bridge.BridgeError("INVALID_ARGUMENTS", "Text range is outside the text")
            self.text = java_lang.from_units(units[:start] + java_lang.units(arguments["text"]) + units[end:])
            self.edits.append((arguments["start"], arguments["end"], arguments["text"], arguments["depth"]))
            return None
        if operation == "log.write":
            self.logged.append(arguments["message"])
            return None
        if operation == "ui.text_filters":
            self.filtering.append(arguments["callback"])
            return None
        if operation == "ui.text_commit":
            self.commits.append((arguments["seq"], arguments["text"]))
            return True
        if operation == "java.invoke" and arguments["target"].get("$class") == EDIT and arguments["name"] == "setText":
            self.set.append(arguments["args"])
            return None
        return super().perform(request)


FILTERED = """
from android.text import InputFilter
from android.widget import EditText
def build(ctx):
    field = EditText(ctx)
    field.setFilters([InputFilter.LengthFilter(4)])
    return field.getFilters()
"""


class FieldFilterTests(window.Case):
    def setUp(self):
        super().setUp()
        self.host = FieldHost()
        sys.modules["_ayu_host"].dispatch = self.host.dispatch

    def held(self, field, sequence, text, source, dstart, dend):
        """The host hands a typed edit to the filters."""
        window.ui.invoke("sample", self.host.filtering[-1], [{"$handle": field._handle, "$class": EDIT}, sequence, text, source, dstart, dend])
        return self.host.commits[-1]

    def test_typed_edits_pass_the_filters_in_order_and_a_failing_filter_drops_the_edit(self):
        scope, calls = self.load(), []
        local = javalib.local_class("android.text.InputFilter")

        def filtered(self, source, start, end, dest, dstart, dend):
            calls.append((str(source), start, end, str(dest), dstart, dend))
            if "boom" in str(source):
                raise ValueError("boom")
            kept = "".join(c.lower() for c in str(source)[start:end] if c.isalpha())
            return None if kept == str(source)[start:end] else kept

        with bridge.runtime.context(scope):
            Lower = type("Lower", (dynamic_proxy(local),), {"filter": filtered})
            field = self.view(EDIT)
            self.assertEqual(field.getFilters(), [])
            lower, length = Lower(), local.LengthFilter(5)
            field.setFilters([lower, length])
            self.assertEqual(field.getFilters(), [lower, length])
            self.assertEqual(len(self.host.filtering), 1)
            self.assertIn("$callback", self.host.filtering[0])
        # Unchanged text is committed as typed; the chain hands each filter what the one before it left.
        self.assertEqual(self.held(field, 1, "ab", "c", 2, 2), (1, "c"))
        self.assertEqual(self.held(field, 2, "abc", "D1 E", 3, 3), (2, "de"))
        self.assertEqual(self.held(field, 3, "abcde", "f", 5, 5), (3, ""))
        self.assertEqual(self.held(field, 4, "abcde", "XYZ", 1, 4), (4, "xyz"))
        self.assertEqual(calls[1], ("D1 E", 0, 4, "abc", 3, 3))
        # A filter that raises leaves the edit undone, and the host still gets its answer.
        self.assertEqual(self.held(field, 5, "abcde", "boom", 0, 0), (5, None))
        self.assertIn("ValueError", self.host.logged[-1])
        with bridge.runtime.context(scope):
            # The same callback serves the field as its filters change; an empty array ends the filtering.
            field.setFilters([length])
            field.setFilters([])
            self.assertEqual(self.host.filtering[1], self.host.filtering[0])
            self.assertIsNone(self.host.filtering[2])
            self.assertEqual(field.getFilters(), [])
            for bad, error in ((None, android_text.IllegalArgumentException), ([None], android_text.NullPointerException), (["x"], TypeError)):
                with self.assertRaises(error):
                    field.setFilters(bad)
            with self.assertRaises(TypeError):
                field.setFilters()

    def test_the_sdk_own_edits_of_a_filtered_field_pass_the_filters_too(self):
        scope = self.load()
        local = javalib.local_class("android.text.InputFilter")
        with bridge.runtime.context(scope):
            field = self.view(EDIT)
            field.setText("unfiltered text")
            self.assertEqual(self.host.set[-1], ["unfiltered text"])
            field.setFilters([local.AllCaps(), local.LengthFilter(6)])
            # ``setText`` filters the new text against an empty one.
            field.setText("too long for six")
            self.assertEqual(self.host.set[-1], ["TOO LO"])
            # ``Editable`` edits filter against the field's text: four units are there, two more fit.
            self.host.text = "ABCD"
            text = field.getText()
            text.append("efgh")
            self.assertEqual((self.host.edits[-1], self.host.text), ((None, None, "EF", 0), "ABCDEF"))
            text.replace(0, 2, "xyz")
            self.assertEqual(self.host.text, "XYCDEF")
            # Clearing passes an empty source, which the filters leave alone.
            text.clear()
            self.assertEqual((self.host.edits[-1], self.host.text), ((0, None, "", 0), ""))

    def test_set_filters_is_a_blocker_without_the_operations(self):
        def blockers():
            report = json.loads(bridge.preflight_plugin_json(fixtures.source(imports=FILTERED)))
            return [(item["code"], item["detail"]) for item in report["blockers"]]

        self.assertEqual(blockers(), [])
        self.host.capabilities["operations"].remove("ui.text_commit")
        bridge.runtime.capabilities = None
        self.assertEqual(blockers(), [("MEMBER", EDIT + ".getFilters"), ("MEMBER", EDIT + ".setFilters")])


class FieldTextTests(window.Case):
    def setUp(self):
        super().setUp()
        self.host = FieldHost()
        sys.modules["_ayu_host"].dispatch = self.host.dispatch

    def watch(self, **methods):
        """A plugin's watcher; returns the callback references the host was given."""
        body = {name: methods.get(name, lambda self, *args: None) for name in self.host.capabilities["proxy_interfaces"][WATCHER]}
        bridge.runtime.encode(type("Watcher", (dynamic_proxy(jclass(WATCHER)),), body)())
        return next(item for item in reversed(self.host.requests) if item["operation"] == "java.proxy")["arguments"]["callbacks"]

    def deliver(self, callbacks, name, *arguments, view=None, depth=0):
        closing = [] if view is None else [depth, {"$handle": view._handle, "$class": EDIT}]
        window.ui.invoke("sample", callbacks[name], list(arguments) + closing)

    def test_a_watcher_is_handed_the_text_of_its_edit_as_android_hands_the_editable(self):
        scope, seen = self.load(), []

        def after(watcher, s):
            seen.append((type(s).__mro__[1].__name__, s.toString(), str(s), s.length(), len(s), s.charAt(1), bool(s),
                         str(s.subSequence(1, 3)), s.toString().strip(), isinstance(s, android_text.Editable)))

        def changed(watcher, s, start, before, count):
            seen.append((str(s), s.length(), start, before, count))

        with bridge.runtime.context(scope):
            field = self.view(EDIT)
            callbacks = self.watch(afterTextChanged=after, onTextChanged=changed, beforeTextChanged=changed)
        self.host.text = "later text"
        self.deliver(callbacks, "beforeTextChanged", "да", 2, 0, 2, view=field)
        self.deliver(callbacks, "onTextChanged", "да 😀", 2, 0, 3, view=field)
        self.deliver(callbacks, "afterTextChanged", "да 😀", view=field)
        self.assertEqual(seen, [("да", 2, 2, 0, 2), ("да 😀", 5, 2, 0, 3),
                                ("SpannableStringBuilder", "да 😀", "да 😀", 5, 4, "а", True, "а ", "да 😀", True)])
        # The text of the edit is the delivery's: nothing was read from the field, which has moved on.
        self.assertEqual(self.host.reads, 0)
        # A host that does not close the arguments with the view still gets a readable text.
        del seen[:]
        self.deliver(callbacks, "onTextChanged", "", 0, 2, 0)
        self.assertEqual(seen, [("", 0, 0, 2, 0)])

    def test_an_edit_inside_after_text_changed_goes_to_the_field_and_other_callbacks_refuse(self):
        scope, failures = self.load(), []

        def after(watcher, s):
            if s.toString() != "ДА":
                s.replace(0, s.length(), s.toString().upper())
                failures.append(s.toString())

        def refuses(watcher, s, *rest):
            try:
                s.clear()
            except bridge.UnsupportedAPI as error:
                failures.append(type(error).__name__)

        with bridge.runtime.context(scope):
            field = self.view(EDIT)
            callbacks = self.watch(afterTextChanged=after, onTextChanged=refuses, beforeTextChanged=refuses)
        self.host.text = "да"
        self.deliver(callbacks, "onTextChanged", "да", 0, 0, 2, view=field)
        self.deliver(callbacks, "afterTextChanged", "да", view=field)
        self.assertEqual(self.host.edits, [(0, 2, "ДА", 1)])
        self.assertEqual((self.host.text, failures), ("ДА", ["UnsupportedAPI", "ДА"]))
        # The host reports the edit it was asked for one level deeper; the guarded watcher stops there.
        self.deliver(callbacks, "afterTextChanged", "ДА", view=field, depth=1)
        self.assertEqual(len(self.host.edits), 1)

    def test_a_chain_of_edits_inside_watchers_is_cut_and_logged(self):
        scope = self.load()

        def after(watcher, s):
            s.append("!")

        with bridge.runtime.context(scope):
            field = self.view(EDIT)
            callbacks = self.watch(afterTextChanged=after)
        for depth in range(android_text.EDIT_DEPTH + 2):
            self.deliver(callbacks, "afterTextChanged", "!" * depth, view=field, depth=depth)
        self.assertEqual([edit[3] for edit in self.host.edits], list(range(1, android_text.EDIT_DEPTH + 1)))
        self.assertEqual(len(self.host.logged), 2)
        self.assertIn("TextWatcher", self.host.logged[0])
        # Outside a watcher the count starts again.
        with bridge.runtime.context(scope):
            field.getText().append("?")
        self.assertEqual(self.host.edits[-1], (None, None, "?", 0))

    def test_get_text_is_the_live_editable_of_the_field(self):
        self.assertIs(javalib.host_member(EDIT, "getText")[0], android_text._field_text)
        self.assertIs(javalib.host_member("org.telegram.ui.Components.EditTextBoldCursor", "getText")[0], android_text._field_text)
        self.assertIsNone(javalib.host_member(TEXT, "getText"))
        scope = self.load()
        with bridge.runtime.context(scope):
            field = self.view(EDIT)
            text = field.getText()
            self.assertIsInstance(text, android_text.Editable)
            self.assertEqual(self.host.reads, 0)
            self.host.text = "привет мир"
            self.assertEqual((text.toString(), self.host.reads), ("привет мир", 1))
            self.assertEqual((str(text), text.length(), len(text), text.charAt(0), text.isEmpty()), ("привет мир", 10, 10, "п", False))
            self.host.text = "a😀"
            self.assertEqual((text.length(), len(text), str(text.subSequence(1, 3))), (3, 2, "😀"))
            # One host call for each edit, in Java's UTF-16 offsets.
            before = len(self.host.requests)
            self.assertIs(text.append("b"), text)
            self.assertIs(text.insert(0, "x"), text)
            self.assertIs(text.delete(1, 2), text)
            self.assertIs(text.replace(0, 1, "abcdef", 1, 3), text)
            self.assertIs(text.append("0123", 1, 2), text)
            self.assertEqual(len(self.host.requests) - before, 5)
            self.assertEqual(self.host.edits, [(None, None, "b", 0), (0, 0, "x", 0), (1, 2, "", 0), (0, 1, "bc", 0), (None, None, "1", 0)])
            self.assertEqual(self.host.text, "bc😀b1")
            self.assertIsNone(text.clear())
            self.assertEqual((self.host.text, self.host.edits[-1], text.toString()), ("", (0, None, "", 0), ""))
            for call in (lambda: text.replace(0, 5, "x"), lambda: text.replace(2, 1, "x"), lambda: text.delete(-1, 0),
                         lambda: text.charAt(0), lambda: text.replace(0, 0, "ab", 1, 3)):
                with self.assertRaises(android_text.IndexOutOfBoundsException):
                    call()
            for call in (lambda: text.setSpan(object(), 0, 0, 33), lambda: text.removeSpan(object()), text.clearSpans,
                         lambda: text.append("x", object(), 33), android_text._FieldText):
                with self.assertRaises(bridge.UnsupportedAPI):
                    call()
            with self.assertRaises(TypeError):
                field.getText(1)
            self.assertEqual(text.getSpans(0, 0, None), [])
            # As an argument it crosses as its text.
            self.host.text = "wire"
            self.assertEqual(bridge.runtime.encode(text), "wire")

    def test_a_host_without_the_operations_keeps_its_own_get_text(self):
        self.assertIsNotNone(javalib.served_member(self.host.capabilities, EDIT, "getText", False))
        self.host.capabilities["operations"].remove("ui.text_replace")
        self.assertIsNone(javalib.served_member(self.host.capabilities, EDIT, "getText", False))
        # Only a member marked to replace the host's does: the host's other members stand.
        self.assertIsNone(javalib.served_member(self.host.capabilities, EDIT, "setText", False))


if __name__ == "__main__":
    unittest.main()


class SpanClassTests(window.Case):
    """A label draws the spans of a host spannable, so a span class the host declares is the host's value."""
    NAME = "android.text.style.BackgroundColorSpan"

    def test_the_background_span_is_the_sdk_own_value_on_a_host_without_it(self):
        with bridge.runtime.context(self.load()):
            self.assertIs(jclass(self.NAME), android_text.BackgroundColorSpan)

    def test_the_background_span_is_the_hosts_where_the_host_declares_it(self):
        self.host.capabilities["classes"].append(self.NAME)
        bridge.runtime.capabilities = None
        with bridge.runtime.context(self.load()):
            found = jclass(self.NAME)
            self.assertIsNot(found, android_text.BackgroundColorSpan)
            self.assertEqual(found._name, self.NAME)
