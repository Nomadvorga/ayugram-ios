"""Static overrides: a hook whose callback only sets a constant is served by a host flag, never by a call."""
from __future__ import annotations

import ast

from pymembers_fixtures import HostCase  # puts the SDK on the path
import _ayu_xposed
import ayu_bridge as bridge

CELL = "org.telegram.ui.Cells.ChatMessageCell"
RANK, BOOST = "hooks.override.admin_rank_tap", "hooks.override.boost_counter_tap"
IMPORTS = "from base_plugin import MethodHook, MethodReplacement\nfrom hook_utils import find_class\n"
FALSE = ("class Off(MethodHook):\n"
         "    def __init__(self, plugin):\n"
         "        self.plugin = plugin\n"
         "    def before_hooked_method(self, param):\n"
         "        try:\n"
         "            param.setResult(False)\n"
         "        except Exception as error:\n"
         "            self.plugin.log(f'failed: {error}')\n")
NAMES = "TARGET = '" + CELL + "'\nMETHODS = ('checkAdminMotionEvent', 'checkAdminTouchEvent')\n"
BODY = ("    def on_plugin_load(self):\n"
        "        self.unhooks = []\n"
        "        cell = find_class(TARGET)\n"
        "        for name in METHODS:\n"
        "            self.unhooks.extend(self.hook_all_methods(cell, name, Off(self), priority=10000) or [])\n")


def targets(callback, hook="Off(self)", method="checkAdminTouchEvent"):
    source = (IMPORTS + callback + "class P(BasePlugin):\n    def on_plugin_load(self):\n"
              f"        self.hook_all_methods(find_class('{CELL}'), '{method}', {hook})\n")
    return _ayu_xposed.static_targets(ast.parse(source))["hook_all_methods"]


class StaticOverridePreflightTests(HostCase):
    def test_a_constant_callback_names_the_target_through_constants_and_a_loop(self):
        source = IMPORTS + FALSE + NAMES + "class P(BasePlugin):\n" + BODY
        labels = [CELL + ".checkAdminMotionEvent", CELL + ".checkAdminTouchEvent"]
        self.assertEqual(_ayu_xposed.static_targets(ast.parse(source)), {"hook_all_methods": labels})
        self.assertEqual([_ayu_xposed.requirement(label) for label in labels], [((BOOST,),), ((RANK,),)])
        for target in (_ayu_xposed.ADMIN_RANK_TAP, _ayu_xposed.BOOST_COUNTER_TAP):
            self.assertEqual((target.contract.constant, target.contract.after), ((False,), False))

    def test_only_a_callback_that_sets_exactly_the_constant_is_served(self):
        label = CELL + ".checkAdminTouchEvent"
        accepted = {
            "plain": "class Off(MethodHook):\n    def before_hooked_method(self, param):\n        param.setResult(False)\n",
            "returning": "class Off(MethodHook):\n    def before_hooked_method(self, param):\n        '''doc'''\n        param.setResult(False)\n        return\n",
            "replacement": "class Off(MethodReplacement):\n    def replace_hooked_method(self, param):\n        return False\n",
        }
        for name, callback in accepted.items():
            with self.subTest(name):
                self.assertEqual(targets(callback), [label])
        self.assertEqual(targets("", hook="before=lambda param: param.setResult(False)"), [label])
        refused = {
            "sets True where the point holds False": FALSE.replace("setResult(False)", "setResult(True)"),
            "sets 0 where the point holds False": FALSE.replace("setResult(False)", "setResult(0)"),
            "runs after the method": FALSE.replace("before_hooked_method", "after_hooked_method"),
            "does more than set a constant": FALSE.replace("            param.setResult(False)\n",
                                                           "            if param.args[0] is not None:\n                param.setResult(False)\n"),
        }
        refused["does more than set a constant "] = FALSE.replace("            param.setResult(False)\n",
                                                                  "            param.setResult(False)\n            self.plugin.count += 1\n")
        refused[" does more than set a constant"] = FALSE.replace("self.plugin.log(f'failed: {error}')", "param.setResult(True)")
        refused["does more than set a constant  "] = FALSE.replace("setResult(False)", "setResult(self.plugin.value)")
        refused["a callback inspection cannot read"] = "Off = make()\n"
        for reason, callback in refused.items():
            with self.subTest(reason):
                found = targets(callback)
                self.assertEqual(found, [f"{label}: {reason.strip()}"])
                self.assertEqual(_ayu_xposed.requirement(found[0]), (("hooks.java_method",),))

    def test_preflight_reports_each_point_until_the_host_declares_it(self):
        self.assertEqual(self.blockers(IMPORTS + FALSE + NAMES, BODY, "OPERATION"),
                         [f"{BOOST} (hook_all_methods(): {CELL}.checkAdminMotionEvent)", f"{RANK} (hook_all_methods(): {CELL}.checkAdminTouchEvent)"])
        self.operations(RANK, BOOST)
        self.assertEqual(self.blockers(IMPORTS + FALSE + NAMES, BODY), [])
        self.assertEqual(self.blockers(IMPORTS + FALSE.replace("setResult(False)", "setResult(True)") + NAMES, BODY, "OPERATION"),
                         [f"hooks.java_method (hook_all_methods(): {CELL}.checkAdminMotionEvent: sets True where the point holds False)",
                          f"hooks.java_method (hook_all_methods(): {CELL}.checkAdminTouchEvent: sets True where the point holds False)"])


class StaticOverrideRuntimeTests(HostCase):
    def setUp(self):
        super().setUp()
        self.operations(RANK, BOOST)
        self.sent = []
        perform = self.host.perform

        def routing(request):
            if request["operation"] in (RANK, BOOST) and request["plugin_id"] in self.host.active:
                self.sent.append((request["operation"], request["arguments"]))
                return None
            return perform(request)

        self.host.perform = routing

    def test_the_host_gets_one_flag_per_point_and_the_callback_is_not_kept_running(self):
        scope = self.load(imports=IMPORTS + FALSE + NAMES, body=BODY)
        self.assertEqual(self.sent, [(BOOST, {"enabled": True}), (RANK, {"enabled": True})])
        unhooks = scope.instance.unhooks
        self.assertEqual(len(unhooks), 2)
        with bridge.runtime.context(scope):
            cell = scope.module.find_class(CELL)
            with self.assertRaises(bridge.UnsupportedAPI):
                cell()
            # A second hook on a point changes nothing for the host; the flag goes with the last one.
            more = scope.instance.hook_all_methods(cell, "checkAdminTouchEvent", scope.module.Off(scope.instance))
            self.assertEqual(len(self.sent), 2)
            scope.instance.unhook_method(unhooks[1])
            self.assertEqual(len(self.sent), 2)
            scope.instance.unhook_method(more[0])
            self.assertEqual(self.sent[2:], [(RANK, {"enabled": False})])
            scope.instance.unhook_method(more[0])
            self.assertEqual(len(self.sent), 3)

    def test_a_callback_that_is_no_constant_is_refused_when_the_hook_is_added(self):
        scope = self.load(imports=IMPORTS + FALSE + NAMES, body="    pass\n")
        plugin = scope.instance
        seen = []

        def reads(param):
            seen.append("called")
            if param.args[0] is not None:
                param.setResult(False)

        cases = {"reads the call": {"before": reads}, "another value": {"before": lambda param: param.setResult(True)},
                 "an integer": {"before": lambda param: param.setResult(0)}, "nothing": {"before": lambda param: None},
                 "after the method": {"after": lambda param: param.setResult(False)},
                 "a throwable": {"before": lambda param: param.setThrowable(ValueError())}}
        with bridge.runtime.context(scope):
            cell = scope.module.find_class(CELL)
            for name, callbacks in cases.items():
                with self.subTest(name), self.assertRaises(bridge.UnsupportedAPI):
                    plugin.hook_all_methods(cell, "checkAdminTouchEvent", **callbacks)
            self.assertEqual(seen, ["called"], "the callback ran once, when the hook was added")
            self.assertEqual(self.sent, [])
            self.assertEqual(len(plugin.hook_all_methods(cell, "checkAdminTouchEvent", before=lambda param: param.setResult(False))), 1)
            with self.assertRaises(bridge.UnsupportedAPI):
                # The after phase would run per call on Android: the point has no call to give it.
                plugin.hook_all_methods(cell, "checkAdminMotionEvent", before=lambda param: param.setResult(False),
                                        after=lambda param: None)
        self.assertEqual(self.sent, [(RANK, {"enabled": True})])

    def test_without_the_operation_the_hook_is_refused(self):
        self.operations(remove=(RANK,))
        scope = self.load(imports=IMPORTS + FALSE + NAMES, body="    pass\n")
        with bridge.runtime.context(scope), self.assertRaises(bridge.UnsupportedAPI):
            scope.instance.hook_all_methods(scope.module.find_class(CELL), "checkAdminTouchEvent", scope.module.Off(scope.instance))
        self.assertEqual(self.sent, [])


FRAGMENT = "org.telegram.ui.ActionBar.BaseFragment"
FEED = "com.exteragram.messenger.feed.ads.FeedAdController"
ABSENT = "com.radolyn.ayugram.AyuInAppHandlers"
EDGE_BODY = ("    class Hook(MethodReplacement):\n"
             "        def replace_hooked_method(self, param):\n"
             "            return True\n"
             "    def on_plugin_load(self):\n"
             f"        fragment = find_class('{FRAGMENT}')\n"
             "        self.unhook = self.hook_method(fragment.getClass().getMethod('isSupportEdgeToEdge'), self.Hook())\n")
FEED_SOURCE = (f"CONTROLLER = '{FEED}'\nMETHOD = 'isEnabled'\n"
               "class Disable(MethodReplacement):\n    def replace_hooked_method(self, param):\n        return False\n")
FEED_BODY = ("    def on_plugin_load(self):\n"
             "        self.unhooks = self.hook_all_methods(find_class(CONTROLLER), METHOD, Disable()) or []\n")
ABSENT_SOURCE = (f"HANDLERS = ('{ABSENT}', 'com.radolyn.ayugram.utils.AyuInAppHandlers')\nCORE = 'com.extera.plugins.ayurofls.AyuRoflsCore'\n"
                 "class NoOp(MethodReplacement):\n    def replace_hooked_method(self, param):\n        return None\n")
ABSENT_BODY = ("    def on_plugin_load(self):\n"
               "        self.unhooks, self.found = [], []\n"
               "        core = find_class(CORE)\n"
               "        if core is not None:\n"
               "            self.unhooks.extend(self.hook_all_methods(core, 'load', NoOp(), priority=10000) or [])\n"
               "        for name in HANDLERS:\n"
               "            handler = find_class(name)\n"
               "            self.found.append(handler)\n"
               "            if handler is None:\n"
               "                continue\n"
               "            self.unhooks.extend(self.hook_all_methods(handler, 'handleAyu', NoOp(), priority=10000) or [])\n")
SCREEN_OPERATIONS = ("client.call", "telegram.screen")


class HeldOnIOSTests(HostCase):
    """Overrides the app already behaves like, and classes Android lacks: nothing is asked of the host."""

    def setUp(self):
        super().setUp()
        self.operations(*SCREEN_OPERATIONS)
        self.before = len(self.host.requests)

    def host_calls(self):
        return [item["operation"] for item in self.host.requests[self.before:] if item["operation"].startswith("hooks.")]

    def test_the_two_targets_need_no_operation(self):
        for target, constant in ((_ayu_xposed.EDGE_TO_EDGE, True), (_ayu_xposed.FEED_ADS, False)):
            self.assertEqual((target.point.operation, target.contract.constant, _ayu_xposed.requirement(target.label)), (None, (constant,), ()))

    def test_a_matching_constant_passes_preflight_and_loads_without_a_host_call(self):
        self.assertEqual(self.blockers(IMPORTS, EDGE_BODY), [])
        self.assertEqual(self.blockers(IMPORTS + FEED_SOURCE, FEED_BODY), [])
        scope = self.load(imports=IMPORTS, body=EDGE_BODY)
        with bridge.runtime.context(scope):
            method = scope.instance.unhook.getHookedMethod()
            self.assertEqual((method.getName(), method.getParameterCount()), ("isSupportEdgeToEdge", 0))
            scope.instance.unhook_method(scope.instance.unhook)
        self.assertEqual(self.host_calls(), [])

    def test_the_feed_controller_is_a_name_for_the_hook_only(self):
        scope = self.load(imports=IMPORTS + FEED_SOURCE, body=FEED_BODY)
        self.assertEqual(len(scope.instance.unhooks), 1)
        with bridge.runtime.context(scope), self.assertRaises(bridge.UnsupportedAPI):
            scope.module.find_class(FEED)()
        self.assertEqual(self.host_calls(), [])

    def test_the_other_constant_is_what_ios_does_not_do(self):
        wrong = EDGE_BODY.replace("return True", "return False")
        self.assertEqual(self.blockers(IMPORTS, wrong, "OPERATION"),
                         [f"hooks.java_method (hook_method(): {FRAGMENT}.isSupportEdgeToEdge: sets False where the point holds True)"])
        self.assertEqual(self.blockers(IMPORTS + FEED_SOURCE.replace("return False", "return True"), FEED_BODY, "OPERATION"),
                         [f"hooks.java_method (hook_all_methods(): {FEED}.isEnabled: sets True where the point holds False)"])
        conditional = EDGE_BODY.replace("            return True\n", "            return self.enabled\n")
        self.assertEqual(self.blockers(IMPORTS, conditional, "OPERATION"),
                         [f"hooks.java_method (hook_method(): {FRAGMENT}.isSupportEdgeToEdge: does more than set a constant)"])
        scope = self.load(imports=IMPORTS, body="    pass\n")
        with bridge.runtime.context(scope), self.assertRaises(bridge.UnsupportedAPI):
            fragment = scope.module.find_class(FRAGMENT)
            scope.instance.hook_method(fragment.getClass().getMethod("isSupportEdgeToEdge"), before=lambda param: param.setResult(False))

    def test_a_class_android_lacks_is_not_found_and_hooks_nothing(self):
        source = IMPORTS + ABSENT_SOURCE + "class P(BasePlugin):\n" + ABSENT_BODY
        self.assertEqual(_ayu_xposed.static_targets(ast.parse(source)), {"hook_all_methods": []})
        self.assertEqual(self.blockers(IMPORTS + ABSENT_SOURCE, ABSENT_BODY), [])
        literal = f"    def on_plugin_load(self):\n        self.cls = find_class('{ABSENT}')\n"
        self.assertEqual(self.blockers(IMPORTS, literal), [])
        scope = self.load(imports=IMPORTS + ABSENT_SOURCE, body=ABSENT_BODY)
        self.assertEqual((scope.instance.found, scope.instance.unhooks), ([None, None], []))
        self.assertEqual(self.host_calls(), [])
        # A class Android has and this bridge does not provide is refused, never "not found".
        with bridge.runtime.context(scope), self.assertRaises(bridge.UnsupportedAPI):
            scope.module.find_class("org.telegram.ui.Cells.DialogCell")
        self.assertEqual(self.blockers(IMPORTS, literal.replace("find_class(", "jclass(").replace("self.cls", "self.cls = None; from java import jclass; self.cls"),
                                       "CLASS"), [ABSENT])
        mixed = ABSENT_BODY.replace("for name in HANDLERS:", f"for name in HANDLERS + ('{CELL}',):")
        self.assertEqual(_ayu_xposed.static_targets(ast.parse(IMPORTS + ABSENT_SOURCE + "class P(BasePlugin):\n" + mixed)), {"hook_all_methods": None})


if __name__ == "__main__":
    import unittest
    unittest.main()
