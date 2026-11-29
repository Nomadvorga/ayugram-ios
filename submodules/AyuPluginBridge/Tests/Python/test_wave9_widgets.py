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
        # A multi-line field answers the lines of its own layout manager through the same operation.
        self.assertIs(javalib.host_member("android.widget.EditText", "getLayout")[0], android_text._text_layout)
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
        self.capabilities["operations"] += list(android_text.FILTER_OPERATIONS + android_text.SPAN_OPERATIONS)
        self.capabilities["classes"] += [EDIT, WATCHER]
        self.capabilities["proxy_interfaces"][WATCHER] = ["beforeTextChanged", "onTextChanged", "afterTextChanged"]
        self.capabilities["members"] = {"version": 1, "classes": {EDIT: TABLE}}
        self.text, self.reads, self.edits, self.logged = "", 0, [], []
        self.filtering, self.commits, self.set = [], [], []
        self.spans, self.span_updates = {}, []

    def perform(self, request):
        operation, arguments = request["operation"], request["arguments"]
        if operation == "ui.text_spans":
            length = len(java_lang.units(self.text))
            if set(arguments) == {"view"}:
                return {"length": length, "spans": [[number] + self.spans[number] for number in sorted(self.spans)]}
            if any(item[2] > length for item in arguments["set"]):
                raise bridge.BridgeError("INVALID_ARGUMENTS", "A span ends beyond the text of the field")
            self.span_updates.append((arguments["set"], arguments["remove"]))
            for number in arguments["remove"]:
                self.spans.pop(number, None)
            for number, start, end, _kind, _value in arguments["set"]:
                self.spans[number] = [start, end]
            return None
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
            for call in (lambda: text.append("x", object(), 33), android_text._FieldText):
                with self.assertRaises(bridge.UnsupportedAPI):
                    call()
            with self.assertRaises(TypeError):
                field.getText(1)
            self.assertEqual(text.getSpans(0, 0, None), [])
            # As an argument it crosses as its text.
            self.host.text = "wire"
            self.assertEqual(bridge.runtime.encode(text), "wire")

    def test_spans_set_on_the_text_of_a_field_go_in_one_request_and_the_field_answers_where_they_are(self):
        scope = self.load()
        operations = lambda: [item["operation"] for item in self.host.requests]
        with bridge.runtime.context(scope):
            field = self.view(EDIT)
            self.host.text = "one two one"
            text = field.getText()
            before = len(self.host.requests)
            self.assertEqual(text.getSpans(0, 11, android_text.BackgroundColorSpan), [])
            self.assertEqual(len(self.host.requests), before)
            first, second, mark = android_text.BackgroundColorSpan(-256), android_text.BackgroundColorSpan(-1), android_text.Object()
            text.setSpan(first, 0, 3, 33)
            text.setSpan(second, 8, 11, 33)
            text.setSpan(mark, 4, 7, 0)
            # One read for the length the ranges are checked against; nothing is sent yet.
            self.assertEqual((operations()[before:], self.host.span_updates), (["ui.text_spans"], []))
            self.assertEqual(text.getSpans(0, 11, android_text.BackgroundColorSpan), [first, second])
            self.assertEqual(self.host.span_updates, [([[1, 0, 3, "background", -256], [2, 8, 11, "background", -1], [3, 4, 7, "mark", None]], [])])
            self.assertEqual((text.getSpanStart(second), text.getSpanEnd(second), text.getSpanFlags(mark)), (8, 11, 0))
            self.assertEqual(text.getSpans(4, 5, None), [mark])
            # A removal and a new span wait for the next request of the plugin, whatever it is, and go before it.
            text.removeSpan(first)
            third = android_text.ForegroundColorSpan(-65536)
            text.setSpan(third, 4, 7, 33)
            unsent = android_text.UnderlineSpan()
            text.setSpan(unsent, 0, 1, 33)
            text.removeSpan(unsent)
            before = len(self.host.requests)
            self.assertEqual(field.getText().toString(), "one two one")
            self.assertEqual(operations()[before:], ["ui.text_spans", "ui.text_read"])
            self.assertEqual(self.host.span_updates[-1], ([[4, 4, 7, "foreground", -65536]], [1]))
            # The field moves a span when the user types before it and drops one whose text is deleted.
            self.host.text = "one two !one"
            self.host.spans[2] = [9, 12]
            del self.host.spans[3]
            self.assertEqual((text.getSpanStart(second), text.getSpanEnd(second), text.getSpanStart(mark)), (9, 12, -1))
            self.assertEqual(text.getSpans(0, text.length(), None), [second, third])
            # Setting a span again moves it.
            text.setSpan(second, 0, 2, 33)
            self.assertEqual((text.getSpanStart(second), self.host.span_updates[-1]), (0, ([[6, 0, 2, "background", -1]], [2])))
            updates = len(self.host.span_updates)
            with self.assertRaises(android_text.IndexOutOfBoundsException):
                text.setSpan(android_text.UnderlineSpan(), 5, 13, 33)
            with self.assertRaises(android_text.IndexOutOfBoundsException):
                text.setSpan(android_text.UnderlineSpan(), 3, 2, 33)
            for call in (lambda: text.setSpan(android_text.UnderlineSpan(), 0, 2, 18), lambda: text.setSpan(android_text.URLSpan("https://example.org"), 0, 2, 33)):
                with self.assertRaises(bridge.UnsupportedAPI):
                    call()
            text.setSpan(android_text.UnderlineSpan(), 2, 2, 33)
            text.removeSpan(object())
            text.clearSpans()
            self.assertEqual(text.getSpans(0, text.length(), None), [])
            self.assertEqual(self.host.span_updates[updates:], [([], [4, 6])])

    def test_spans_a_callback_leaves_unsent_go_when_it_returns_and_a_refusal_is_logged(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            field = self.view(EDIT)
            callbacks = self.watch(afterTextChanged=lambda watcher, s: s.setSpan(android_text.BackgroundColorSpan(-256), 0, 3, 33))
        self.host.text = "one two"
        self.deliver(callbacks, "afterTextChanged", "one two", view=field)
        self.assertEqual(self.host.span_updates, [([[1, 0, 3, "background", -256]], [])])
        # The user shortened the text between the check and the sending.
        self.host.text = "on"
        self.deliver(callbacks, "afterTextChanged", "one two", view=field)
        self.assertEqual(len(self.host.span_updates), 1)
        self.assertIn("Spans of a field were not set", self.host.logged[-1])

    def test_a_watcher_of_a_large_field_fetches_the_text_when_it_asks_for_it(self):
        scope, seen = self.load(), []

        def after(watcher, s):
            seen.append((s.length(), s.toString(), str(s)))

        def changed(watcher, s, start, before, count):
            seen.append((start, before, count))

        def before(watcher, s, start, count, after):
            seen.append((start, count, after))
            with self.assertRaises(bridge.UnsupportedAPI):
                s.toString()

        with bridge.runtime.context(scope):
            field = self.view(EDIT)
            callbacks = self.watch(afterTextChanged=after, onTextChanged=changed, beforeTextChanged=before)
        self.host.text = "x" * 70000
        self.deliver(callbacks, "beforeTextChanged", None, 5, 0, 1, view=field)
        self.deliver(callbacks, "onTextChanged", None, 5, 0, 1, view=field)
        self.assertEqual((seen, self.host.reads), ([(5, 0, 1), (5, 0, 1)], 0))
        self.deliver(callbacks, "afterTextChanged", None, view=field)
        # One read for the whole callback.
        self.assertEqual((seen[2], self.host.reads), ((70000, self.host.text, self.host.text), 1))

    def test_a_host_without_the_operations_keeps_its_own_get_text(self):
        self.assertIsNotNone(javalib.served_member(self.host.capabilities, EDIT, "getText", False))
        self.host.capabilities["operations"].remove("ui.text_replace")
        self.assertIsNone(javalib.served_member(self.host.capabilities, EDIT, "getText", False))
        # Only a member marked to replace the host's does: the host's other members stand.
        self.assertIsNone(javalib.served_member(self.host.capabilities, EDIT, "setText", False))


if __name__ == "__main__":
    unittest.main()


class SpanClassTests(window.Case):
    """Spans are the SDK's own values, whether or not the host declares an adapter of the name."""
    NAME = "android.text.style.BackgroundColorSpan"

    def test_a_span_class_is_the_sdk_own_on_a_host_without_it(self):
        with bridge.runtime.context(self.load()):
            self.assertIs(jclass(self.NAME), android_text.BackgroundColorSpan)

    def test_a_span_class_is_the_sdk_own_where_the_host_declares_it(self):
        self.host.capabilities["classes"] += [self.NAME, "android.text.SpannableStringBuilder"]
        bridge.runtime.capabilities = None
        with bridge.runtime.context(self.load()):
            self.assertIs(jclass(self.NAME), android_text.BackgroundColorSpan)
            self.assertIs(jclass("android.text.SpannableStringBuilder"), android_text.SpannableStringBuilder)


class ControlClassTests(unittest.TestCase):
    def test_a_switch_and_a_seek_bar_are_host_views_with_a_window_token(self):
        for name in ("android.widget.Switch", "android.widget.SeekBar"):
            self.assertIn(name, android_window._VIEW_CLASSES)
            self.assertIs(javalib.host_member(name, "getWindowToken")[0], android_window._view_window_token)


SCROLL = "android.widget.ScrollView"
READER = """
from android.view import ViewTreeObserver
from android.widget import EditText, ScrollView
from java import dynamic_proxy
class Watch(dynamic_proxy(ViewTreeObserver.OnScrollChangedListener)):
    def onScrollChanged(self):
        pass
def build(ctx):
    scroll, field = ScrollView(ctx), EditText(ctx)
    scroll.getViewTreeObserver().addOnScrollChangedListener(Watch())
    field.setKeyListener(None)
    return field.getKeyListener()
"""


class ReaderHost(window.WindowHost):
    """A scroll view whose scroll watch the host keeps, and a field that has a key listener or not."""

    def __init__(self):
        super().__init__()
        self.capabilities["operations"] += list(android_window.SCROLL_OPERATIONS + android_text.KEY_OPERATIONS)
        self.capabilities["classes"] += [EDIT, SCROLL]
        self.capabilities["members"] = {"version": 1, "classes": {EDIT: TABLE, SCROLL: TABLE}}
        self.watching, self.editable = [], True

    def perform(self, request):
        operation, arguments = request["operation"], request["arguments"]
        if operation == "ui.scroll_watch":
            self.watching.append((arguments["view"]["$handle"], arguments["callback"]))
            return None
        if operation == "ui.text_editable":
            if "editable" in arguments:
                self.editable = arguments["editable"]
            return self.editable
        return super().perform(request)


class ReaderTests(window.Case):
    def setUp(self):
        super().setUp()
        self.host = ReaderHost()
        sys.modules["_ayu_host"].dispatch = self.host.dispatch

    def test_scroll_listeners_of_a_view_share_one_watch_and_hear_in_order(self):
        scope, heard = self.load(), []
        interface = javalib.local_class("android.view.ViewTreeObserver$OnScrollChangedListener")
        self.assertIs(interface, android_window.ViewTreeObserver.OnScrollChangedListener)

        with bridge.runtime.context(scope):
            class Watch(dynamic_proxy(interface)):
                def onScrollChanged(self):
                    heard.append("proxy")

            scroll = self.view(SCROLL)
            observer = scroll.getViewTreeObserver()
            self.assertIsInstance(observer, android_window.ViewTreeObserver)
            self.assertTrue(observer.isAlive())
            first, second = Watch(), (lambda: heard.append("callable"))
            observer.addOnScrollChangedListener(first)
            scroll.getViewTreeObserver().addOnScrollChangedListener(second)
            self.assertEqual(len(self.host.watching), 1)
            handle, callback = self.host.watching[0]
            self.assertEqual(handle, scroll._handle)
            window.ui.invoke("sample", callback, [{"$handle": scroll._handle, "$class": SCROLL}])
            self.assertEqual(heard, ["proxy", "callable"])
            # Removing the last listener ends the watch; a listener that was never added is ignored.
            observer.removeOnScrollChangedListener(object())
            observer.removeOnScrollChangedListener(first)
            self.assertEqual(len(self.host.watching), 1)
            scroll.getViewTreeObserver().removeOnScrollChangedListener(second)
            self.assertEqual(self.host.watching[-1], (scroll._handle, None))
            window.ui.invoke("sample", callback, [{"$handle": scroll._handle, "$class": SCROLL}])
            self.assertEqual(heard, ["proxy", "callable"])
            with self.assertRaises(TypeError):
                observer.addOnScrollChangedListener(None)
            with self.assertRaises(bridge.UnsupportedAPI):
                android_window.ViewTreeObserver()
            self.assertFalse(hasattr(observer, "addOnGlobalLayoutListener"))

    def test_a_field_without_a_key_listener_is_read_only_and_gets_one_back_from_another_field(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            field = self.view(EDIT)
            keys = field.getKeyListener()
            self.assertIsInstance(keys, android_text.KeyListener)
            field.setKeyListener(None)
            self.assertFalse(self.host.editable)
            self.assertIsNone(field.getKeyListener())
            field.setKeyListener(keys)
            self.assertTrue(self.host.editable)
            self.assertIs(field.getKeyListener(), keys)
            with self.assertRaises(TypeError):
                field.setKeyListener("keys")

    def test_both_are_blockers_without_their_operations_and_other_tree_listeners_stay_blockers(self):
        def blockers(source=READER):
            report = json.loads(bridge.preflight_plugin_json(fixtures.source(imports=source)))
            return [(item["code"], item["detail"]) for item in report["blockers"]]

        self.assertEqual(blockers(), [])
        layout = READER.replace("    field.setKeyListener(None)", "    scroll.getViewTreeObserver().addOnGlobalLayoutListener(lambda: None)\n    field.setKeyListener(None)")
        self.assertEqual(blockers(layout), [("OPERATION", "sdk.unprovided_member (addOnGlobalLayoutListener())")])
        for name in android_window.SCROLL_OPERATIONS + android_text.KEY_OPERATIONS:
            self.host.capabilities["operations"].remove(name)
        bridge.runtime.capabilities = None
        self.assertEqual(blockers(), [("MEMBER", EDIT + ".getKeyListener"), ("MEMBER", EDIT + ".setKeyListener"),
                                      ("MEMBER", SCROLL + ".getViewTreeObserver")])


class SpannedHost(LayoutHost):
    def __init__(self):
        super().__init__()
        self.capabilities["operations"] += list(android_text.FILTER_OPERATIONS)
        self.capabilities["classes"] += [EDIT, "android.text.SpannableStringBuilder", "android.text.style.ForegroundColorSpan"]
        self.capabilities["members"]["classes"][EDIT] = TABLE
        self.set = []

    def perform(self, request):
        arguments = request["arguments"]
        if request["operation"] == "java.invoke" and arguments["name"] == "setText":
            self.set.append((arguments["target"]["$class"], arguments["args"]))
            return None
        return super().perform(request)


class SpannedTextTests(window.Case):
    """A text and its spans are built without the host and cross once, in ``setText``."""

    def setUp(self):
        super().setUp()
        self.host = SpannedHost()
        sys.modules["_ayu_host"].dispatch = self.host.dispatch

    def test_a_spanned_text_is_built_locally_and_crosses_once_with_the_ranges_a_view_draws(self):
        text = android_text
        with bridge.runtime.context(self.load()):
            label, field = self.view(TEXT), self.view(EDIT)
            before = len(self.host.requests)
            builder = jclass("android.text.SpannableStringBuilder")()
            self.assertIsInstance(builder, text.SpannableStringBuilder)
            for word, color in (("red", -65536), ("green", -16711936)):
                start = builder.length()
                builder.append(word)
                builder.setSpan(jclass("android.text.style.ForegroundColorSpan")(color), start, builder.length(), 33)
                builder.append(" ")
            builder.setSpan(text.BackgroundColorSpan(-256), 4, 9, 33)
            builder.setSpan(text.UnderlineSpan(), 0, 3, 33)
            builder.setSpan(text.StrikethroughSpan(), 0, 3, 33)
            builder.setSpan(text.StyleSpan(3), 4, 9, 33)
            builder.setSpan(text.TypefaceSpan("monospace"), 4, 9, 33)
            builder.setSpan(text.RelativeSizeSpan(1.5), 0, 3, 33)
            builder.setSpan(text.AbsoluteSizeSpan(30), 4, 9, 33)
            builder.setSpan(text.UnderlineSpan(), 2, 2, 33)
            builder.setSpan(java_lang.Object(), 0, 9, 33)
            self.assertEqual(len(builder.getSpans(0, builder.length(), text.ForegroundColorSpan)), 2)
            self.assertEqual(len(self.host.requests), before, "building and reading a spanned text asks the host nothing")
            label.setText(builder)
            field.setText(builder)
            self.assertEqual(len(self.host.requests), before + 2)
            expected = {"$text": "red green ", "spans": [
                [0, 3, "foreground", -65536], [4, 9, "foreground", -16711936], [4, 9, "background", -256], [0, 3, "underline", None],
                [0, 3, "strikethrough", None], [4, 9, "style", 3], [4, 9, "typeface", "monospace"], [0, 3, "relative_size", 1.5],
                [4, 9, "absolute_size", 30]]}
            self.assertEqual(self.host.set, [(TEXT, [expected]), (EDIT, [expected])])
            # Without a drawn span, and for plain text, the text crosses as a string.
            label.setText(text.SpannableString("plain"))
            label.setText("text")
            self.assertEqual([args for _name, args in self.host.set[2:]], [["plain"], ["text"]])

    def test_a_style_the_host_does_not_draw_is_refused_and_the_limits_are_those_of_a_text_container(self):
        text = android_text
        with bridge.runtime.context(self.load()):
            label = self.view(TEXT)
            for span in (text.URLSpan("https://example.org"), text.SuperscriptSpan(), text.ScaleXSpan(2.0), text.QuoteSpan()):
                spanned = text.SpannableString("link")
                spanned.setSpan(span, 0, 4, 33)
                with self.assertRaises(bridge.UnsupportedAPI, msg=type(span).__name__):
                    label.setText(spanned)
            self.assertEqual(self.host.set, [])
            many = text.SpannableStringBuilder("ab" * (text.TEXT_SPANS + 1))
            for index in range(text.TEXT_SPANS + 1):
                many._spans.append([text.UnderlineSpan(), index * 2, index * 2 + 1, 33])
            with self.assertRaises(bridge.UnsupportedAPI):
                label.setText(many)
            long = text.SpannableString("a" * (text.TEXT_BYTES + 1))
            long.setSpan(text.UnderlineSpan(), 0, 1, 33)
            with self.assertRaises(bridge.UnsupportedAPI):
                label.setText(long)
            self.assertEqual(self.host.set, [])

    def test_a_file_too_large_for_one_request_is_an_exception_the_plugin_catches_and_nothing_is_cut(self):
        text = android_text
        with bridge.runtime.context(self.load()):
            field = self.view(EDIT)
            # A highlighted source: the request binds before the text and span limits of a container.
            source = text.SpannableStringBuilder("x = 1\n" * 60_000)
            for index in range(45_000):
                source._spans.append([text.ForegroundColorSpan(-65536), index * 6 + 4, index * 6 + 5, 33])
            # Text that is not ASCII costs six bytes a character in the request.
            for value in (source, "ж" * 270_000):
                try:
                    field.setText(value)
                except Exception as error:
                    self.assertEqual((type(error), error.code, error.message), (bridge.BridgeError, "RESOURCE_LIMIT", "Request is too large"))
                else:
                    self.fail("a text over the request limit was sent")
            self.assertEqual(self.host.set, [])
            fits = text.SpannableStringBuilder("x = 1\n" * 25_000)
            for index in range(25_000):
                fits._spans.append([text.ForegroundColorSpan(-65536), index * 6 + 4, index * 6 + 5, 33])
            field.setText(fits)
            self.assertEqual(len(self.host.set[0][1][0]["spans"]), 25_000)


import test_telegram_host as telegram_host


class ReflectedDocumentSendTests(telegram_host.TelegramCase):
    """``SendMessagesHelper.prepareSendingDocumentInternal`` as a file editor plugin reaches it: by name among the
    declared methods, with the arguments built from its parameter types."""

    def reach(self, path, dialog):
        import os
        from client_utils import get_account_instance
        from java import jarray, jint, jlong
        from java.lang import Integer as JInteger
        from org.telegram.messenger import SendMessagesHelper
        methods = SendMessagesHelper.getClass().getDeclaredMethods()
        target, use_uri = None, False
        for m in methods:
            if m.getName() == "prepareSendingDocumentInternal":
                params = m.getParameterTypes()
                if len(params) > 1 and "android.net.Uri" in str(params[1]):
                    use_uri = True
                target = m
                break
        self.assertIsNotNone(target)
        self.assertFalse(use_uri)
        target.setAccessible(True)
        mime = "text/x-python" if os.path.splitext(path)[1].lower() in (".py", ".plugin") else "text/plain"
        params = target.getParameterTypes()
        base_args = [get_account_instance(), path, path, None, mime, jlong(int(dialog)), None, None, None, None, None,
                     None, jarray(jlong)([0]), True, None, True]
        args = [arg for i, arg in enumerate(base_args) if i < len(params)]
        for i in range(len(args), len(params)):
            pname = params[i].getName()
            if pname == 'boolean':
                args.append(False)
            elif pname == 'int':
                args.append(jint(0))
            elif pname == 'long':
                args.append(0)
            elif pname in ('float', 'double'):
                args.append(0.0)
            elif pname == 'java.lang.String':
                args.append(None)
            elif pname == 'java.lang.Integer':
                args.append(jint(0))
            elif pname == 'int[]':
                args.append(jarray(jint)([0]))
            elif pname == 'long[]':
                args.append(jarray(jlong)([0]))
            elif 'java.lang.Integer' in pname and '[' in pname:
                args.append(jarray(JInteger)([0]))
            else:
                args.append(None)
        return target, params, args

    def test_the_private_document_send_is_found_by_reflection_and_sends_the_file_through_the_send_route(self):
        import os
        import tempfile
        scope = self.load()
        directory = tempfile.mkdtemp(prefix="ayu-reflected-send-")
        path = os.path.join(directory, "edited_source.py")
        with open(path, "wb") as stream:
            stream.write(b"print(1)\n")
        with bridge.runtime.context(scope):
            target, params, args = self.reach(path, -1001234567890)
            # Android's signature of this version: 28 parameters, an int result.
            self.assertEqual([item.getName() for item in params[:6]],
                             ["org.telegram.messenger.AccountInstance", "java.lang.String", "java.lang.String", "android.net.Uri", "java.lang.String", "long"])
            self.assertEqual((len(params), params[12].getName(), params[18].getName(), params[27].getName(), target.getReturnType().getName()),
                             (28, "[J", "[Ljava.lang.Integer;", "int", "int"))
            self.assertEqual(len(args), 28)
            before = len(self.host.requests)
            self.assertEqual(target.invoke(None, *args), 0)
            sent = [item for item in self.host.requests[before:] if item["operation"] == "telegram.send_message"]
            self.assertEqual(len(sent), 1)
            self.assertEqual(sent[0]["arguments"]["params"], {"peer": -1001234567890, "path": path, "caption": "", "attach": {"kind": "document"}})
            # The kind Android groups documents by is written back.
            self.assertEqual(args[18][0], 0)
            # Android answers 1 for a file that is missing or empty, and sends nothing.
            before = len(self.host.requests)
            empty = os.path.join(directory, "empty.txt")
            open(empty, "wb").close()
            for missing in (os.path.join(directory, "none.txt"), empty, None, ""):
                again = list(args)
                again[1] = again[2] = missing
                self.assertEqual(target.invoke(None, *again), 1)
            self.assertEqual([item for item in self.host.requests[before:] if item["operation"] == "telegram.send_message"], [])
            # A caption, a silent send and a schedule are the message's.
            more = list(args)
            more[14], more[15], more[16] = "edited", False, 1800000000
            self.assertEqual(target.invoke(None, *more), 0)
            self.assertEqual(self.host.last("telegram.send_message")["params"],
                             {"peer": -1001234567890, "path": path, "caption": "edited", "notify": False, "scheduleDate": 1800000000,
                              "attach": {"kind": "document"}})
            # What it cannot do as Android does is refused.
            gif = os.path.join(directory, "a.gif")
            with open(gif, "wb") as stream:
                stream.write(b"GIF89a")
            for change in ({1: gif, 2: gif}, {12: [5]}, {11: object()}, {20: object()}):
                refused = list(args)
                for index, value in change.items():
                    refused[index] = value
                with self.assertRaises(bridge.UnsupportedAPI, msg=str(change)):
                    target.invoke(None, *refused)
            with self.assertRaises(TypeError):
                target.invoke(None, *args[:27])


OPEN_BODY = '''    def on_plugin_load(self):
        self.seen, self.opened = [], []
        self.add_on_send_message_hook()

    def on_send_message_hook(self, account, params):
        message_text = params.message.strip()
        if not message_text.lower().startswith(".openfile"):
            return HookResult()
        if not hasattr(params, 'replyToMsg') or not params.replyToMsg:
            self.seen.append("reply needed")
            return HookResult(strategy=HookStrategy.CANCEL)
        replied_message = params.replyToMsg
        if not replied_message.isDocument():
            self.seen.append("not a document")
            return HookResult(strategy=HookStrategy.CANCEL)
        document = replied_message.getDocument()
        if not document:
            self.seen.append("no document")
            return HookResult(strategy=HookStrategy.CANCEL)
        file_name = getattr(document, 'file_name_fixed', None) or "file.txt"
        file_extension = os.path.splitext(file_name)[1].lower()
        if file_extension not in (".py", ".txt") and not (getattr(document, 'mime_type', '').startswith('text/') or 'json' in getattr(document, 'mime_type', '')):
            self.seen.append("unsupported " + file_extension)
            return HookResult(strategy=HookStrategy.CANCEL)
        pg_file_loader = FileLoader.getInstance(account)
        file_path_obj = pg_file_loader.getPathToMessage(replied_message.messageOwner)
        if not file_path_obj or not os.path.exists(file_path_obj.toString()):
            self.seen.append("not on device")
            return HookResult(strategy=HookStrategy.CANCEL)
        file_path = file_path_obj.toString()
        pg_reply_to_msg_id = replied_message.messageOwner.id if replied_message.messageOwner else 0
        with open(file_path, 'rb') as f:
            self.opened.append((file_path, params.peer, pg_reply_to_msg_id, file_name, f.read().decode('utf-8')))
        return HookResult(strategy=HookStrategy.CANCEL)
'''
OPEN_IMPORTS = "import os\nfrom base_plugin import HookResult, HookStrategy\nfrom org.telegram.messenger import FileLoader\n"


class OpenRepliedFileTests(telegram_host.TelegramCase):
    """``.openfile`` sent as a reply to a document: the send hook finds the file of the replied message on disk."""

    def document_message(self, name, mime, message_id=77):
        R = telegram_host.R
        message = telegram_host.text_message(message_id, "")
        message.media = R.TL_messageMediaDocument()
        document = message.media.document = R.TL_document()
        document.id, document.access_hash, document.file_reference, document.mime_type, document.size, document.dc_id = 9, 1, b"", mime, 9, 2
        attribute = R.TL_documentAttributeFilename()
        attribute.file_name = name
        document.attributes = [attribute]
        message.media.flags |= 1
        message.flags |= 512
        return message

    def test_the_command_as_a_reply_reads_the_downloaded_file_of_the_replied_document(self):
        import os
        import tempfile
        scope = self.load(body=OPEN_BODY, imports=OPEN_IMPORTS)
        plugin = scope.instance
        registered = self.host.last("telegram.hooks.send_message")
        directory = tempfile.mkdtemp(prefix="ayu-open-reply-")
        path = os.path.join(directory, "2_9.py")
        with open(path, "wb") as stream:
            stream.write("print('привет')\n".encode("utf-8"))
        replied = self.document_message("source.py", "text/x-python")
        self.host.results["telegram.files.path"] = path
        result = self.fire(scope, registered["callback"], 0, {"peer": -500, "message": " .openfile ", "replyToMsg": replied.to_bridge()})
        self.assertEqual((plugin.seen, result["strategy"]), ([], 1))
        self.assertEqual(plugin.opened, [(path, -500, 77, "source.py", "print('привет')\n")])
        self.assertEqual(self.host.last("telegram.files.path"), {"account": 0, "target": replied.to_bridge(), "cache": False})
        # Not downloaded: the host answers where the file would be, and the plugin says it is not on the device.
        self.host.results["telegram.files.path"] = os.path.join(directory, "missing.py")
        self.fire(scope, registered["callback"], 0, {"peer": -500, "message": ".openfile", "replyToMsg": replied.to_bridge()})
        # Without a reply, and with a reply that is no document or no text file.
        self.fire(scope, registered["callback"], 0, {"peer": -500, "message": ".openfile"})
        self.fire(scope, registered["callback"], 0, {"peer": -500, "message": ".openfile", "replyToMsg": telegram_host.text_message(5).to_bridge()})
        self.fire(scope, registered["callback"], 0, {"peer": -500, "message": ".openfile",
                                                      "replyToMsg": self.document_message("photo.bin", "application/octet-stream").to_bridge()})
        self.assertEqual(plugin.seen, ["not on device", "reply needed", "not a document", "unsupported .bin"])
        self.assertEqual(self.fire(scope, registered["callback"], 0, {"peer": -500, "message": "hello"}), {"strategy": 0, "params": None})


FEED_READER = '''
import xml.etree.ElementTree as ET
try:
    from android_utils import OnKeyListener as _OnKeyListener
except ImportError:
    _OnKeyListener = None
try:
    from android_utils import OnSeekBarChangeListener as _OnSeekBarChangeListener
except Exception:
    _OnSeekBarChangeListener = None

def parse(data):
    root = ET.fromstring(data)
    return [root.tag, root.find("channel"), root.findall("item")]

def find_button(root):
    return root.addView(None)

def attach(activity):
    decor = activity.getWindow().getDecorView()
    return find_button(decor)

def painted(activity):
    root = activity.getWindow().getDecorView()
    return root.find("x")
'''


class RunnableHost(window.WindowHost):
    def __init__(self):
        super().__init__()
        self.capabilities["classes"] += ["java.lang.Runnable", "android.view.View$OnKeyListener", "android.text.TextWatcher"]
        self.capabilities["classes"] += [name for name in (TEXT, EDIT, "android.widget.ScrollView", "android.widget.FrameLayout", "android.view.ViewGroup",
                                                             "android.view.View") if name not in self.capabilities["classes"]]
        self.capabilities["proxy_interfaces"].update({"java.lang.Runnable": ["run"], "android.view.View$OnKeyListener": ["onKey"],
                                                      "android.text.TextWatcher": ["beforeTextChanged", "onTextChanged", "afterTextChanged"]})


class ReaderShapeTests(window.Case):
    """What an RSS reader plugin leans on besides its views: ``Runnable(fn)``, key events, guarded SDK imports."""

    def setUp(self):
        super().setUp()
        self.host = RunnableHost()
        sys.modules["_ayu_host"].dispatch = self.host.dispatch

    def test_a_functional_interface_called_with_a_callable_is_an_object_of_it(self):
        scope, seen = self.load(), []
        with bridge.runtime.context(scope):
            from java.lang import Runnable
            task = Runnable(lambda: seen.append("ran"))
            task.run()
            task()
            self.assertEqual(seen, ["ran", "ran"])
            # It crosses as a proxy of the interface, like a dynamic_proxy subclass.
            bridge.runtime.encode(task)
            proxy = next(item for item in reversed(self.host.requests) if item["operation"] == "java.proxy")["arguments"]
            self.assertEqual((proxy["interfaces"], list(proxy["callbacks"])), (["java.lang.Runnable"], ["run"]))
            # Only a callable makes one, and only an interface of one method: anything else is the host's to refuse.
            before = len(self.host.requests)
            for call in (lambda: Runnable(), lambda: Runnable(1), lambda: jclass("android.text.TextWatcher")(lambda: None)):
                try:
                    call()
                except Exception:
                    pass
            self.assertEqual([item["operation"] for item in self.host.requests[before:]], ["java.construct"] * 3)
        import _ayu_members
        tables = _ayu_members.Tables(dict(self.host.capabilities, members={"version": 1, "classes": {}}))
        self.assertIs(tables.construct("java.lang.Runnable", (...,)), True)
        self.assertIsNot(tables.construct("java.lang.Runnable", ()), True)
        self.assertIsNot(tables.construct("android.text.TextWatcher", (...,)), True)

    def test_the_enter_key_the_host_sends_is_a_key_event_and_no_hardware_key_is_there(self):
        scope, seen = self.load(), []
        with bridge.runtime.context(scope):
            from android.view import KeyCharacterMap, KeyEvent
            listener = type("Keys", (dynamic_proxy(jclass("android.view.View$OnKeyListener")),),
                            {"onKey": lambda self, view, code, event: seen.append((code, event.getAction(), event.getKeyCode())) or True})()
            bridge.runtime.encode(listener)
            callback = next(item for item in reversed(self.host.requests) if item["operation"] == "java.proxy")["arguments"]["callbacks"]["onKey"]
            for action in (0, 1):
                window.ui.invoke("sample", callback, [None, 66, {"$key_event": {"action": action, "code": 66}}])
            self.assertEqual(seen, [(KeyEvent.KEYCODE_ENTER, KeyEvent.ACTION_DOWN, 66), (66, KeyEvent.ACTION_UP, 66)])
            with self.assertRaises(bridge.ProtocolError):
                window.ui.invoke("sample", callback, [None, 66, {"$key_event": {"action": 0}}])
            self.assertEqual((KeyCharacterMap.deviceHasKey(KeyEvent.KEYCODE_BACK), KeyCharacterMap.deviceHasKeys([4, 82]), KeyCharacterMap.VIRTUAL_KEYBOARD),
                             (False, [False, False], -1))
            with self.assertRaises(bridge.UnsupportedAPI):
                KeyCharacterMap()
        self.assertIsInstance(javalib.host_member("android.widget.ScrollView", "LayoutParams")[0], javalib.HostField)

    def test_a_host_view_is_an_instance_of_the_classes_android_derives_it_from(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            group, view, text = jclass("android.view.ViewGroup"), jclass("android.view.View"), jclass(TEXT)
            scroll, frame, field = self.view("android.widget.ScrollView"), self.view("android.widget.FrameLayout"), self.view(EDIT)
            self.assertEqual([isinstance(item, group) for item in (scroll, frame, field, self.view(TEXT))], [True, True, False, False])
            self.assertEqual([isinstance(item, view) for item in (scroll, frame, field)], [True, True, True])
            self.assertEqual([isinstance(scroll, jclass("android.widget.FrameLayout")), isinstance(frame, jclass("android.widget.ScrollView")),
                              isinstance(field, text), isinstance(frame, text), isinstance("x", view)], [True, False, True, False, False])

    def test_a_guarded_import_android_lacks_and_a_local_of_another_kind_are_no_blockers(self):
        tree = ast.parse(FEED_READER)
        # ``root`` is the decor view in ``find_button`` and ``painted`` and an XML element in ``parse``.
        self.assertEqual(android_window.static_window_uses(tree), ["getDecorView()", "getDecorView().find", "getWindow()"])
        self.assertEqual(android_window.static_window_uses(ast.parse(FEED_READER.replace('root.find("x")', "root.addView(None)"))),
                         ["getDecorView()", "getWindow()"])
        report = json.loads(bridge.inspect_plugin_json(fixtures.source(imports=FEED_READER)))
        self.assertEqual(report["unsupported_sdk_symbols"], {})
        unguarded = json.loads(bridge.inspect_plugin_json(fixtures.source(imports="from android_utils import OnKeyListener\n")))
        self.assertEqual(unguarded["unsupported_sdk_symbols"], {"android_utils": ["OnKeyListener"]})


SNAPSHOT = "window.snapshot"
IMAGE_OPERATIONS = ["image.create", "image.decode", "image.encode", "image.release", "image.copy", "image.convert", "image.crop", "image.resize",
                    "image.transform", "image.pixels.get", "image.pixels.put", "image.draw", "image.alpha_composite"]
PICKER = """
from java import jclass
from client_utils import get_last_fragment
Bitmap = jclass("android.graphics.Bitmap")
Canvas = jclass("android.graphics.Canvas")
PixelCopy = jclass("android.view.PixelCopy")
def capture(listener, handler):
    window = get_last_fragment().getParentActivity().getWindow()
    decor = window.getDecorView()
    bmp = Bitmap.createBitmap(decor.getWidth(), decor.getHeight(), Bitmap.Config.ARGB_8888)
    try:
        PixelCopy.request(window, bmp, listener, handler)
    except Exception:
        decor.draw(Canvas(bmp))
"""


class SnapshotHost(window.WindowHost):
    def __init__(self):
        super().__init__()
        self.capabilities["operations"] += [SNAPSHOT] + IMAGE_OPERATIONS
        self.snapshots, self.draws, self.images, self.refusal = [], [], {}, None

    def perform(self, request):
        operation, arguments = request["operation"], request["arguments"]
        if operation == SNAPSHOT:
            if self.refusal:
                raise bridge.BridgeError(self.refusal, "refused")
            self.snapshots.append(arguments)
            return None
        if operation == "image.create":
            name = f"image-{len(self.images)}"
            self.images[name] = (arguments["width"], arguments["height"])
            return {"image": name, "mode": arguments["mode"], "width": arguments["width"], "height": arguments["height"]}
        if operation == "image.draw":
            self.draws.append(arguments)
            return None
        if operation == "image.release":
            return None
        return super().perform(request)


class WindowSnapshotTests(window.Case):
    """``PixelCopy`` of the application's window and ``getDecorView().draw``: one host picture, into the plugin's bitmap."""

    def setUp(self):
        super().setUp()
        self.host = SnapshotHost()
        sys.modules["_ayu_host"].dispatch = self.host.dispatch

    def test_a_copy_goes_into_the_bitmap_and_the_listener_hears_of_it_on_the_handler(self):
        scope, heard, posted = self.load(), [], []
        handler = type("Handler", (), {"post": lambda self, task: posted.append(task)})()
        with bridge.runtime.context(scope):
            Bitmap, PixelCopy, Rect = jclass("android.graphics.Bitmap"), jclass("android.view.PixelCopy"), jclass("android.graphics.Rect")
            activity = self.context().getWindow()
            bitmap = Bitmap.createBitmap(390, 844, Bitmap.Config.ARGB_8888)
            listener = type("Copied", (dynamic_proxy(PixelCopy.OnPixelCopyFinishedListener),),
                            {"onPixelCopyFinished": lambda self, result: heard.append(result)})()
            PixelCopy.request(activity, bitmap, listener, handler)
            self.assertEqual((self.host.snapshots, heard, len(posted)), ([{"image": "image-0"}], [], 1))
            posted.pop()()
            self.assertEqual(heard, [PixelCopy.SUCCESS])
            PixelCopy.request(activity, Rect(10, 20, 110, 220), bitmap, heard.append, handler)
            self.assertEqual(self.host.snapshots[-1], {"image": "image-0", "source": [10, 20, 110, 220]})

            # What the application refuses is a result, as on Android; anything else is raised.
            for code, result in (("SCREEN_UNAVAILABLE", PixelCopy.ERROR_SOURCE_NO_DATA), ("RESOURCE_LIMIT", PixelCopy.ERROR_TIMEOUT)):
                self.host.refusal = code
                del posted[:], heard[:]
                PixelCopy.request(activity, bitmap, heard.append, handler)
                posted.pop()()
                self.assertEqual(heard, [result])
            self.host.refusal = "INVALID_HANDLE"
            with self.assertRaises(bridge.BridgeError):
                PixelCopy.request(activity, bitmap, heard.append, handler)
            self.host.refusal = None

            before = len(self.host.snapshots)
            dialog = jclass("android.app.Dialog")(self.context())
            for call, error in ((lambda: PixelCopy.request(activity, None, heard.append, handler), java_lang.IllegalArgumentException),
                                (lambda: PixelCopy.request(activity, Rect(5, 5, 5, 9), bitmap, heard.append, handler), java_lang.IllegalArgumentException),
                                (lambda: PixelCopy.request(activity, bitmap, None, handler), java_lang.NullPointerException),
                                (lambda: PixelCopy.request(activity, bitmap, heard.append, None), java_lang.NullPointerException),
                                (lambda: PixelCopy.request(dialog.getWindow(), bitmap, heard.append, handler), bridge.UnsupportedAPI),
                                (lambda: PixelCopy.request(self.view(), bitmap, heard.append, handler), bridge.UnsupportedAPI),
                                (lambda: PixelCopy(), bridge.UnsupportedAPI)):
                with self.assertRaises(error):
                    call()
            bitmap.recycle()
            with self.assertRaises(java_lang.IllegalArgumentException):
                PixelCopy.request(activity, bitmap, heard.append, handler)
            self.assertEqual(len(self.host.snapshots), before)

    def test_drawing_the_decor_view_is_the_same_picture_through_the_canvas(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            Bitmap, Canvas = jclass("android.graphics.Bitmap"), jclass("android.graphics.Canvas")
            decor = self.context().getWindow().getDecorView()
            same = Bitmap.createBitmap(390, 844, Bitmap.Config.ARGB_8888)
            decor.draw(Canvas(same))
            self.assertEqual((self.host.snapshots, self.host.draws), ([{"image": "image-0"}], []))
            # Another size, or a moved canvas: the window's picture is drawn at the canvas's origin, unscaled.
            small = Bitmap.createBitmap(100, 100, Bitmap.Config.ARGB_8888)
            canvas = Canvas(small)
            canvas.translate(5, 7)
            decor.draw(canvas)
            self.assertEqual(self.host.snapshots[-1], {"image": "image-2"})
            self.assertEqual(self.host.images["image-2"], (390, 844))
            command = self.host.draws[-1]["commands"][0]
            self.assertEqual((self.host.draws[-1]["image"], command["op"], command["source"]), ("image-1", "image", "image-2"))
            with self.assertRaises(bridge.UnsupportedAPI):
                decor.draw(Canvas())

    def test_only_a_host_that_gives_the_picture_passes_a_plugin_that_copies_the_screen(self):
        self.assertEqual(android_window.static_window_uses(ast.parse(PICKER)), ["getDecorView()", "getDecorView().draw()", "getWindow()"])
        self.assertEqual(operations.WINDOW_USES["getDecorView().draw()"], ((SNAPSHOT,),))
        self.assertEqual(javalib.missing_operations("android.view.PixelCopy", self.host.capabilities["operations"]), ())

        def blockers():
            report = json.loads(bridge.preflight_plugin_json(fixtures.source(imports=PICKER)))
            return [(item["code"], item["detail"]) for item in report["blockers"]]

        self.assertEqual(blockers(), [])
        self.host.capabilities["operations"].remove(SNAPSHOT)
        bridge.runtime.capabilities = None
        self.assertEqual(blockers(), [("CLASS", "android.view.PixelCopy"), ("OPERATION", SNAPSHOT + " (getDecorView().draw())")])
        scope = self.load()
        with bridge.runtime.context(scope):
            Bitmap = jclass("android.graphics.Bitmap")
            with self.assertRaises(bridge.UnsupportedAPI):
                self.context().getWindow().getDecorView().draw(jclass("android.graphics.Canvas")(Bitmap.createBitmap(390, 844, Bitmap.Config.ARGB_8888)))
            with self.assertRaises(bridge.UnsupportedAPI):
                jclass("android.view.PixelCopy")


import test_pymembers_dialogs as dialogs

PLATFORM = "android.app.AlertDialog"
CHOOSER = """
from java import jclass
Builder = jclass("android.app.AlertDialog$Builder")
StringArray = jclass("[Ljava.lang.String;")
def choose(context, listener):
    builder = Builder(context)
    builder.setTitle("Theme")
    builder.setItems(StringArray(["Dark", "Light"]), listener)
    builder.setPositiveButton("OK", None)
    return builder.show()
"""


class PlatformDialogTests(dialogs.DialogCase):
    """``android.app.AlertDialog.Builder`` over the alert Telegram's builder presents, and ``String[]`` as a class."""

    def setUp(self):
        super().setUp()
        self.declare("java.lang.String")
        perform = self.host.perform

        def arrays(request):
            if request["operation"] == "java.array":
                return list(request["arguments"]["values"])
            return perform(request)

        self.host.perform = arrays

    def test_the_platform_builder_presents_the_same_alert_and_hands_listeners_the_platform_dialog(self):
        scope, events = self.load(imports=CHOOSER), []
        with bridge.runtime.context(scope):
            from _ayu_javalib import telegram_ui
            context = self.reference(dialogs.CONTEXT)
            builder_class = jclass(PLATFORM + "$Builder")
            self.assertIs(jclass(PLATFORM), telegram_ui.PlatformAlertDialog)
            self.assertIs(jclass(PLATFORM).Builder, builder_class)
            builder = builder_class(context, 16974374)
            for result in (builder.setTitle("Title"), builder.setMessage("Message"), builder.setCancelable(True),
                           builder.setPositiveButton("Yes", lambda dialog, which: events.append(("yes", dialog, which))),
                           builder.setNegativeButton("No", None),
                           builder.setOnDismissListener(lambda dialog: events.append(("dismissed", dialog))),
                           builder.setOnCancelListener(lambda dialog: events.append(("cancelled", dialog)))):
                self.assertIs(result, builder)
            dialog = builder.create()
            self.assertIs(type(dialog), telegram_ui.PlatformAlertDialog)
            self.assertFalse(dialog.isShowing())
            self.assertIs(builder.show(), dialog)
            self.assertTrue(dialog.isShowing())
            self.assertEqual((dialog.BUTTON_POSITIVE, dialog.BUTTON_NEGATIVE, dialog.BUTTON_NEUTRAL), (-1, -2, -3))
            # A theme is accepted and said not to be rendered; a resource id in place of a text is refused.
            self.assertTrue(any("dialog theme" in line for line in self.logged()))
            for call in (lambda: builder.setTitle(17039370), lambda: builder.setMessage(1), lambda: builder.setItems(5, None),
                         lambda: builder.setView(7), lambda: builder.setPositiveButton(17039370, None), lambda: jclass(PLATFORM)(context)):
                with self.assertRaises(bridge.UnsupportedAPI):
                    call()
            # What the host alert has nothing for is not there, so preflight and ``hasattr`` both say so.
            for name in ("getButton", "getWindow", "getListView", "setIcon", "setOnKeyListener", "setSingleChoiceItems", "setAdapter"):
                self.assertFalse(hasattr(builder, name) or hasattr(dialog, name), name)
        config, = self.presented()
        self.assertEqual((config["title"], config["message"]), ("Title", "Message"))
        self.assertEqual([config[key]["text"] for key in ("positive_button", "negative_button")], ["Yes", "No"])
        self.click(config["positive_button"]["on_click"], -1)
        self.assertEqual(events, [("yes", dialog, -1), ("dismissed", dialog)])

    def test_a_string_array_class_makes_the_items_of_a_list_dialog(self):
        scope, chosen = self.load(imports=CHOOSER), []
        with bridge.runtime.context(scope):
            dialog = scope.module.choose(self.reference(dialogs.CONTEXT), lambda dialog, which: chosen.append((dialog, which)))
            array = jclass("[Ljava.lang.String;")
            self.assertEqual((array(["a", "b"]), array(2)), (["a", "b"], [None, None]))
            # A primitive array class is the host's class object where the host declares one; nested arrays are not modelled.
            for name in ("[I", "[[Ljava.lang.String;", "[Lcom.example.Missing;", "[", "[Ljava.lang.String"):
                with self.assertRaises(bridge.UnsupportedAPI):
                    jclass(name)
            # The host's array of a declared class is an object of ``[L<component>;``, a class no host lists.
            reference = bridge.runtime.decode({"$handle": "names", "$class": "[Ljava.lang.String;"})
            self.assertEqual(reference._class_name, "[Ljava.lang.String;")
            with self.assertRaises(bridge.ProtocolError):
                bridge.runtime.decode({"$handle": "others", "$class": "[Lcom.example.Missing;"})
        config, = self.presented()
        self.assertEqual((config["title"], config["items"]["labels"]), ("Theme", ["Dark", "Light"]))
        self.click(config["items"]["on_click"], 1)
        self.assertEqual(chosen, [(dialog, 1)])

        def blockers(source):
            report = json.loads(bridge.preflight_plugin_json(fixtures.source(imports=source)))
            return [(item["code"], item["detail"]) for item in report["blockers"]]

        self.assertEqual(blockers(CHOOSER), [])
        self.assertEqual(blockers(CHOOSER.replace("[Ljava.lang.String;", "[Lcom.example.Missing;")), [("CLASS", "[Lcom.example.Missing;")])
        self.assertEqual(blockers(CHOOSER.replace("builder.setPositiveButton", "builder.setIcon")),
                         [("MEMBER", "android.app.AlertDialog$Builder.setIcon")])

    def test_the_chats_own_input_field_is_named_as_not_provided(self):
        # ``chatActivityEnterView`` is read behind ``hasattr``, so without the net such a plugin would pass and do nothing.
        source = ("from client_utils import get_last_fragment\ndef field():\n    fragment = get_last_fragment()\n"
                  "    if hasattr(fragment, 'chatActivityEnterView'):\n        return fragment.chatActivityEnterView.getEditField()\n")
        report = json.loads(bridge.preflight_plugin_json(fixtures.source(imports=source)))
        self.assertIn(("OPERATION", "sdk.unprovided_member (getEditField())"), [(item["code"], item["detail"]) for item in report["blockers"]])
        self.assertIn("getEditField", operations.UNPROVIDED_MEMBERS)


class PluginByteArrayTests(window.Case):
    """``jarray(jbyte)``: the buffer of every stream copy loop. It is held by the SDK, so local streams fill it."""

    def test_a_stream_fills_the_buffer_a_plugin_made_and_the_bytes_come_back_out(self):
        import io, os, tempfile, zipfile
        payload = bytes(range(256)) * 9
        folder = tempfile.mkdtemp()
        archive = os.path.join(folder, "set.osz")
        with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as packed:
            packed.writestr("notes.txt", "x")
            packed.writestr("audio/song.mp3", payload)
        scope = self.load()
        with bridge.runtime.context(scope):
            from java import jarray, jbyte
            from java.io import FileInputStream, FileOutputStream
            from java.util.zip import ZipInputStream
            before = len(self.host.requests)
            stream = ZipInputStream(FileInputStream(archive))
            entry = stream.getNextEntry()
            while not entry.getName().endswith(".mp3"):
                stream.closeEntry()
                entry = stream.getNextEntry()
            target = os.path.join(folder, "song.mp3")
            out, buffer = FileOutputStream(target), jarray(jbyte)(bytearray(1024))
            length = stream.read(buffer)
            while length > 0:
                out.write(buffer, 0, length)
                length = stream.read(buffer)
            out.close()
            stream.close()
            with open(target, "rb") as written:
                self.assertEqual(written.read(), payload)
            # Nothing of this asked the host: a buffer of 262,144 bytes is no host array.
            self.assertEqual([item["operation"] for item in self.host.requests[before:]], [])
            self.assertEqual(len(jarray(jbyte)(262144)), 262144)

            # Bytes-like data is taken as it is (Chaquopy), an element reads as Java's signed byte, the length is fixed.
            data = jarray(jbyte)(b"\x00\x7f\x80\xff")
            self.assertEqual((list(data), data[2], data[-1], data.length, bytes(data), bytes(data[1:3])),
                             ([0, 127, -128, -1], -128, -1, 4, b"\x00\x7f\x80\xff", b"\x7f\x80"))
            data[0] = -2
            data[1] = 200
            self.assertEqual(bytes(data), b"\xfe\xc8\x80\xff")
            self.assertEqual(bytes(jarray(jbyte)([1, -1, 255])), b"\x01\xff\xff")
            for call in (lambda: data.append(1), lambda: data.__setitem__(slice(0, 2), b"abc"), lambda: data.extend(b"x")):
                with self.assertRaises((TypeError, ValueError)):
                    call()
            for bad in (256, -129, 1.5, "a"):
                with self.assertRaises((OverflowError, TypeError)):
                    jarray(jbyte)([bad])
            # Handed to the host it is a host byte[] with the same signed values.
            self.host.requests.clear()
            bridge.runtime.encode(data)
            sent = [item["arguments"] for item in self.host.requests if item["operation"] == "java.array"]
            self.assertEqual(sent, [{"component": "byte", "values": [-2, -56, -128, -1]}])


class MenuHost(window.WindowHost):
    def __init__(self):
        super().__init__()
        self.capabilities["operations"] += ["menus.add", "telegram.peer", "telegram.messages"]

    def perform(self, request):
        if request["operation"] == "menus.add":
            return "menu-" + str(len(self.requests))
        if request["operation"] == "client.call" and request["arguments"]["name"] == "get_last_fragment":
            return None
        return super().perform(request)


class VoidListenerTests(window.Case):
    """A menu item's click and a settings row's click or change return nothing to Java, whatever the plugin's function returns."""

    def setUp(self):
        super().setUp()
        self.host = MenuHost()
        sys.modules["_ayu_host"].dispatch = self.host.dispatch

    SOURCE = """
from android_utils import run_on_ui_thread
from base_plugin import BasePlugin, MenuItemData, MenuItemType
from client_utils import run_on_queue
from ui.settings import Switch, Text
RAN = []
def rows():
    return [Text(text="t", on_click=lambda view: run_on_ui_thread(lambda: RAN.append("row")),
                 on_long_click=lambda view: {1, 2}),
            Switch(key="k", text="s", default=False, on_change=lambda value: run_on_queue(lambda: RAN.append(value)))]
"""

    def test_what_a_listener_returns_is_dropped_and_its_work_is_still_scheduled(self):
        scope = self.load(imports=self.SOURCE, body="    def create_settings(self):\n        return rows()\n"
                          "    def on_plugin_load(self):\n        self.add_menu_item(MenuItemData(menu_type=MenuItemType.CHAT_ACTION_MENU, text='m',\n"
                          "            on_click=lambda context: run_on_ui_thread(lambda: RAN.append('menu')),\n"
                          "            on_long_click=lambda context: run_on_queue(lambda: RAN.append('long'))))\n")
        rows = json.loads(bridge.serialize_settings("sample"))
        menu = next(item["arguments"] for item in self.host.requests if item["operation"] == "menus.add")
        calls = [(rows[0]["on_click"], [None]), (rows[0]["on_long_click"], [None]), (rows[1]["on_change"], [True]),
                 (menu["on_click"], [{"account": 0, "dialog_id": 42}]), (menu["on_long_click"], [{"account": 0, "dialog_id": 42}])]
        for callback, arguments in calls:
            # Without the listeners' own answer the result (a scheduled task, a set) is no value of the protocol.
            self.assertEqual(window.ui.invoke("sample", callback, arguments), "null")
        self.run_posted()
        # ``run_on_queue`` work runs on the plugin's queue worker (``_ayu_queues``), in its own time.
        import _ayu_queues
        self.assertTrue(_ayu_queues.settle(scope))
        self.assertEqual(sorted(map(str, scope.module.RAN)), sorted(map(str, ["row", True, "menu", "long"])))
        with bridge.runtime.context(scope):
            plain = bridge.runtime.encode(lambda: {1, 2})
        with self.assertRaises(bridge.ProtocolError):
            window.ui.invoke("sample", plain, [])


class PluginClassAndUnloadTests(unittest.TestCase):
    """What the sweep over the passing plugins found at load and unload."""
    setUp, tearDown, load = fixtures.BridgeTests.setUp, fixtures.BridgeTests.tearDown, fixtures.BridgeTests.load

    def test_the_plugin_class_is_chosen_as_android_chooses_it(self):
        # An alias of the plugin class (``Plugin = MyPlugin``) is the same class twice in the module.
        bridge.load_plugin(fixtures.source("sample") + "\nEntry = Plugin\n", expected_id="sample")
        self.assertEqual(type(bridge.runtime.scopes["sample"].instance).__name__, "Plugin")
        bridge.unload_plugin("sample")
        text = fixtures.source("second") + "\nclass Zed(Plugin):\n    pass\nclass Another(Plugin):\n    pass\n"
        bridge.load_plugin(text, expected_id="second")
        self.assertEqual(type(bridge.runtime.scopes["second"].instance).__name__, "Another")
        with self.assertRaisesRegex(bridge.BridgeError, "LOAD_REJECTED"):
            bridge.load_plugin('__id__ = "third"\n__name__ = "Synthetic Plugin"\nfrom base_plugin import BasePlugin\n', expected_id="third")

    def test_a_task_posted_by_unload_runs_after_it_and_a_delayed_one_is_refused(self):
        imports = "from android_utils import run_on_ui_thread\nRAN = []\n"
        body = ("    def on_plugin_unload(self):\n        run_on_ui_thread(lambda: RAN.append('views removed'))\n"
                "        task = run_on_ui_thread(lambda: RAN.append('cancelled'))\n        task.cancel()\n"
                "        RAN.append('state saved')\n"
                "        try:\n            run_on_ui_thread(lambda: RAN.append('late'), 500)\n"
                "        except Exception as error:\n            RAN.append(type(error).__name__ + ' ' + error.code)\n")
        scope = self.load(body=body, imports=imports)
        ran = scope.module.RAN if hasattr(scope, "module") else sys.modules[scope.module_key].RAN
        before = len(self.host.requests)
        self.assertTrue(bridge.unload_plugin("sample"))
        self.assertEqual(ran, ["state saved", "BridgeError PLUGIN_UNLOADING", "views removed"])
        self.assertNotIn("scheduler.schedule", [item["operation"] for item in self.host.requests[before:]])

    def test_a_plugin_that_replaces_an_sdk_module_entry_still_gets_its_lifecycle(self):
        import extera_utils
        imports = "import sys\nimport client_utils\nsys.modules['extera_utils'] = client_utils\n"
        try:
            scope = self.load(imports=imports, body="    def on_plugin_load(self):\n        self.loaded = True\n")
            self.assertTrue(scope.instance.loaded)
            self.assertTrue(bridge.unload_plugin("sample"))
        finally:
            sys.modules["extera_utils"] = extera_utils


class PluginsControllerSettingsTests(unittest.TestCase):
    """``PluginsController.getPluginSetting*``: a plugin reading its own settings through the controller."""
    setUp, tearDown, load = fixtures.BridgeTests.setUp, fixtures.BridgeTests.tearDown, fixtures.BridgeTests.load

    def test_the_controller_reads_and_writes_the_callers_settings_with_androids_types(self):
        self.host.capabilities["operations"] += ["plugins.list", "plugins.settings"]
        scope = self.load()
        self.host.settings["sample"] = {"flag": True, "count": 7.0, "name": "x", "none": None}
        with bridge.runtime.context(scope):
            c = jclass("com.exteragram.messenger.plugins.PluginsController").getInstance()
            self.assertEqual([c.getPluginSettingBoolean("sample", "flag", False), c.getPluginSettingBoolean("sample", "count", False),
                              c.getPluginSettingBoolean("sample", "absent", True), c.getPluginSettingBoolean("", "flag", False)],
                             [True, False, True, False])
            self.assertEqual([c.getPluginSettingInt("sample", "count", 0), c.getPluginSettingInt("sample", "flag", 3),
                              c.getPluginSettingInt("sample", "name", 5)], [7, 3, 5])
            self.assertEqual([c.getPluginSettingString("sample", "flag", "d"), c.getPluginSettingString("sample", "name", "d"),
                              c.getPluginSettingString("sample", "none", "d"), c.getPluginSettingString("sample", None, "d")],
                             ["true", "x", "d", "d"])
            c.setPluginSetting("sample", "count", 9)
            self.assertEqual(self.host.settings["sample"]["count"], 9)
            with self.assertRaises(bridge.UnsupportedAPI):
                c.getPluginSettingInt("another", "count", 0)
            with self.assertRaises(bridge.UnsupportedAPI):
                c.setPluginSetting("another", "count", 1)


class LocalLengthAndConstantTests(unittest.TestCase):
    """What a layout asks for every view it builds: ``AndroidUtilities.dp`` and the constants of classes."""
    setUp, tearDown, load = fixtures.BridgeTests.setUp, fixtures.BridgeTests.tearDown, fixtures.BridgeTests.load
    UTILITIES, LAYOUT = "org.telegram.messenger.AndroidUtilities", "android.widget.LinearLayout"

    def host_with(self, density=1.0):
        names = ("constructor", "methods", "fields", "writable_fields", "static_methods", "static_fields", "results")
        table = lambda **given: {name: given.get(name, False if name == "constructor" else {} if name == "results" else []) for name in names}
        self.host.capabilities["classes"] += [self.UTILITIES, self.LAYOUT, self.LAYOUT + "$LayoutParams"]
        self.host.capabilities["members"] = {"version": 1, "classes": {
            self.UTILITIES: table(static_methods=["dp", "dpRatio"], static_fields=["statusBarHeight"]),
            self.LAYOUT: table(static_fields=["HORIZONTAL"]), self.LAYOUT + "$LayoutParams": table()}}
        inner, lab = self.host.perform, self
        lab.asked, lab.status = [], 44

        def perform(request):
            op, args = request["operation"], request["arguments"]
            if op in ("java.member", "java.invoke"):
                name = args["name"]
                lab.asked.append((op, name))
                if op == "java.invoke":
                    if name == "dpRatio":
                        return density
                    raise bridge.BridgeError("INVALID_ARGUMENTS", "host refused dp")
                if name == "HORIZONTAL":
                    return {"kind": "field", "value": 0}
                if name == "statusBarHeight":
                    lab.status += 1
                    return {"kind": "field", "value": lab.status}
                if name == "LayoutParams":
                    return {"kind": "class", "class_name": lab.LAYOUT + "$LayoutParams"}
            return inner(request)
        self.host.perform = perform

    def test_lengths_are_computed_here_and_constants_are_asked_once(self):
        self.host_with(density=1.0)
        scope = self.load()
        with bridge.runtime.context(scope):
            utilities, layout = jclass(self.UTILITIES), jclass(self.LAYOUT)
            self.assertEqual([utilities.dp(4), utilities.dp(4.2), utilities.dp(-1.5), utilities.dp(0), type(utilities.dp(7.0))],
                             [4, 5, -1, 0, int])
            self.assertEqual([layout.HORIZONTAL, layout.HORIZONTAL, layout.LayoutParams._name, layout.LayoutParams._name],
                             [0, 0, self.LAYOUT + "$LayoutParams", self.LAYOUT + "$LayoutParams"])
            # A static that is not a constant is read every time.
            self.assertEqual([utilities.statusBarHeight, utilities.statusBarHeight], [45, 46])
            # What the host would refuse is the host's to refuse.
            for bad in (200_000, "4", True):
                with self.assertRaisesRegex(bridge.BridgeError, "host refused dp"):
                    utilities.dp(bad)
        self.assertEqual([item for item in self.asked if item[1] != "dp"],
                         [("java.invoke", "dpRatio"), ("java.member", "HORIZONTAL"), ("java.member", "LayoutParams"),
                          ("java.member", "statusBarHeight"), ("java.member", "statusBarHeight")])
        self.assertEqual(self.asked.count(("java.invoke", "dp")), 3)

    def test_the_density_is_the_hosts(self):
        self.host_with(density=2.5)
        scope = self.load()
        with bridge.runtime.context(scope):
            self.assertEqual([jclass(self.UTILITIES).dp(3), jclass(self.UTILITIES).dp(4)], [8, 10])
        self.assertEqual(self.asked, [("java.invoke", "dpRatio")])
