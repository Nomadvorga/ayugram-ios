"""Android's MVEL hook filters (``HookFilter.Condition``): the language over ``param``/``result``/``object``, preflight."""
import ast
import json
import unittest

import test_bridge as harness
import _ayu_mvel as mvel
import _ayu_xposed as xposed
import ayu_bridge as bridge
import test_telegram_host as telegram
from _ayu_javalib import java_util
from base_plugin import HookFilter


class Button:
    style, count = None, 3

    def isShown(self):
        return True

    @property
    def label(self):
        raise bridge.UnsupportedAPI("a localized label")


class EvaluationTests(unittest.TestCase):
    def check(self, text, expected, args=(8, "text", None), this=..., result=None, value=None, before=False):
        param = xposed.MethodHookParam(None, Button() if this is ... else this, args)
        param._result = result
        variables = {"param": param, "result": None if before else result, "object": value}
        self.assertEqual(mvel.evaluate_filter(mvel.compile(text, hook=True), variables, param.thisObject), expected, text)

    def test_the_variables_and_the_hooked_object(self):
        self.check("param.thisObject != null", (True, True))
        self.check("param.thisObject != null", (False, True), this=None)
        self.check("param.args[0] == object", (True, True), value=8)
        self.check("param.args[0] == object", (False, True), value=9)
        self.check("param.args[1] == object && param.args[2] == null", (True, True), value="text")
        self.check("param.args[1].length() == 4 && param.args[(0)] > 7", (True, True))
        self.check("result != null && result.equals('done')", (True, True), result="done")
        self.check("result != null", (False, True), result="done", before=True)
        self.check("param.getResult() == 'done'", (True, True), result="done", before=True)
        # MVEL's context object: ``this``, and a name the variables lack is its property.
        self.check("this.count == 3 && this.shown && this.style == null", (True, True))
        self.check("count == 3 && style == null && shown", (True, True))
        self.check("this == param.thisObject", (True, True))

    def test_collections_are_java_models(self):
        targets = java_util.ArrayList()
        button = Button()
        targets.add(button)
        self.check("object.contains(param.thisObject) && object.size() == 1 && object[0] == this", (True, True), this=button, value=targets)
        self.check("object.contains(param.thisObject)", (False, True), value=targets)
        # What Chaquopy makes of a Python list is not a Java collection.
        self.check("object.contains(param.thisObject)", (False, False), this=button, value=[button])

    def test_what_throws_on_android_does_not_pass(self):
        for text in ("param.args[3] == null", "param.args[-1] == 8", "param.args['0'] == 8", "this.style.deeper == null",
                     "param.args[2].length() == 0", "param.args[2][0] == null"):
            self.check(text, (False, True))
        self.check("count == 3", (False, True), this=None)
        # A null result is false as Android's ``result ?: false``.
        self.check("param.args[2]", (False, True))

    def test_an_unmodelled_read_or_conversion_is_unknown(self):
        self.check("this.label != null", (False, False))
        # A member the model of the hooked object lacks may exist on Android's object.
        self.check("missing == null", (False, False))
        self.check("this.label != null || param.args[0] == 8", (True, True))
        self.check("param.args[0]", (False, False))         # MVEL converts a number to Boolean
        self.check("param.args[1][0] == 't'", (False, False))

    def test_the_menu_language_keeps_refusing_this_and_indexing(self):
        for text in ("this != null", "list[0] == 1"):
            mvel.compile(text, hook=True)
            with self.assertRaises(mvel.Unsupported):
                mvel.compile(text)
        for text in ("param.args[0] + 1 > 2", "param.args[0", "param.args[] == 1", "param instanceof Object", "new Object()"):
            with self.assertRaises(mvel.Unsupported):
                mvel.compile(text, hook=True)


class FilterTests(unittest.TestCase):
    def param(self, *args):
        return xposed.MethodHookParam(None, Button(), args)

    def test_a_condition_filter_passes_as_its_expression_does(self):
        item = HookFilter.Condition("param.args[0] == object", 8)
        self.assertEqual(xposed._filters([item], None), [item])
        self.assertTrue(xposed._passes(item, self.param(8), True))
        self.assertFalse(xposed._passes(item, self.param(9), True))
        either = HookFilter.Or(HookFilter.ArgumentIsNull(0), HookFilter.Condition("this.count == 3 && param.args[0] != null"))
        self.assertEqual(xposed._filters([either], None), [either])
        self.assertTrue(xposed._passes(either, self.param(None), True))
        self.assertTrue(xposed._passes(either, self.param(1), True))

    def test_android_never_passes_a_filter_without_an_expression(self):
        for expression in (None, 5, "", "   "):
            item = HookFilter.Condition(expression)
            self.assertEqual(xposed._filters([item], None), [item])
            self.assertFalse(xposed._passes(item, self.param(8), True))

    def test_an_expression_outside_the_subset_is_refused_when_the_hook_is_added(self):
        for item in (HookFilter.Condition("param.args[0] + 1 > 2"), HookFilter.Or(HookFilter.Condition("param instanceof Object"))):
            with self.assertRaisesRegex(bridge.UnsupportedAPI, "MVEL hook filter condition"):
                xposed._filters([item], None)
        # One that changes after the hook was added never passes, as a string MVEL cannot compile.
        item = HookFilter.Condition("param != null")
        xposed._filters([item], None)
        item.mvel_expression = "param +"
        self.assertFalse(xposed._passes(item, self.param(8), True))


class PreflightTests(telegram.TelegramCase):
    BODY = ("    def on_plugin_load(self):\n"
            "        self.hook_all_methods(None, 'x', before=self.go, before_filters=[HookFilter.Condition({})])\n"
            "    def go(self, param):\n        pass\n")
    IMPORTS = "import threading\nfrom base_plugin import HookFilter\n"

    def report(self, condition, prefix=""):
        text = harness.source("filters", imports=self.IMPORTS + prefix, body=self.BODY.format(condition))
        return json.loads(bridge.preflight_plugin_json(text))

    def found(self, condition, prefix=""):
        report = self.report(condition, prefix)
        return ([(item["code"], item["detail"]) for item in report["blockers"] if "java_method" not in item["detail"]],
                report["hook_filter_conditions"])

    def test_literal_conditions_are_checked_against_the_subset(self):
        for condition in ("param.thisObject != null", "param.args[0] == object", "this.button.style != null", "object.contains(param.thisObject)",
                          "message.anything() && chat.thing.other", "!org.telegram.messenger.ChatObject.isChannelAndNotMegaGroup(param.args[0])"):
            self.assertEqual(self.found(repr(condition)), ([], [condition]), condition)
        self.assertEqual(self.found("'param.args[0] + 1 > 2', self.value"), ([
            ("OPERATION", "sdk.unprovided_member (HookFilter condition, unexpected text at offset 14: param.args[0] + 1 > 2)")],
            ["param.args[0] + 1 > 2"]))
        self.assertEqual(self.found("'param.args[0] == org.example.Missing.VALUE'")[0], [("CLASS", "org.example.Missing")])
        self.assertEqual(self.found("'org.telegram.messenger.ChatObject.noSuchCheck(param.args[0])'")[0], [
            ("MEMBER", "org.telegram.messenger.ChatObject.noSuchCheck")])

    def test_computed_conditions_are_a_warning_and_other_conditions_are_not_filters(self):
        report = self.report("self.expression")
        self.assertEqual(report["hook_filter_conditions"], [])
        self.assertIn("DYNAMIC_HOOK_CONDITIONS: computed hook filter conditions are checked only at runtime", report["warnings"])
        report = self.report("EXPRESSION", "EXPRESSION = 'param != ' + 'null'\nLOCK = threading.Condition()\n")
        self.assertEqual(report["hook_filter_conditions"], ["param != null"])
        self.assertFalse(any(warning.startswith("DYNAMIC_HOOK_CONDITIONS") for warning in report["warnings"]))
        conditions, dynamic = mvel.static_filter_conditions(ast.parse(
            "base_plugin.HookFilter.Condition(condition='result == null')\nthreading.Condition(lock)\nHookFilter.Condition(make())\n"))
        self.assertEqual((conditions, dynamic), (["result == null"], 1))


if __name__ == "__main__":
    unittest.main()
