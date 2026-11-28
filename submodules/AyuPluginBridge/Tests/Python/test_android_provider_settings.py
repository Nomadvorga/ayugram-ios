"""``android.provider.Settings``: the overlay permission of an in-application overlay, and what it leaves unreachable."""
import ast
import json
import unittest

import test_bridge as harness
import ayu_bridge as bridge
import _ayu_intents as intents
import _ayu_javalib as javalib
from _ayu_javalib import android_provider, android_window
from _ayu_javalib.java_lang import NullPointerException

OVERLAYS = list(android_window.OVERLAY_OPERATIONS)
LAUNCH = ("        from android.content import Intent\n"
          "        context.startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION))\n")


class SettingsTests(unittest.TestCase):
    load = harness.BridgeTests.load
    tearDown = harness.BridgeTests.tearDown

    def setUp(self):
        harness.BridgeTests.setUp(self)
        self.host.capabilities["operations"] += OVERLAYS + ["intents.launch"]
        self.host.capabilities["classes"] += ["android.content.Context"]

    def blockers(self, body, imports="from android.provider import Settings\n"):
        text = harness.source("overlay", imports=imports, body=body)
        return sorted((entry["code"], entry["detail"]) for entry in json.loads(bridge.preflight_plugin_json(text))["blockers"])

    def test_an_overlay_inside_the_application_needs_no_permission(self):
        scope = self.load(imports="from android.provider import Settings\n")
        with bridge.runtime.context(scope):
            settings = scope.module.Settings
            self.assertIs(settings, javalib.local_class("android.provider.Settings", bridge.runtime.capabilities["operations"]))
            context = bridge.runtime.decode({"$handle": "context", "$class": "android.content.Context"})
            self.assertIs(settings.canDrawOverlays(context), True)
            with self.assertRaises(NullPointerException):
                settings.canDrawOverlays(None)
            self.assertEqual(settings.ACTION_MANAGE_OVERLAY_PERMISSION, "android.settings.action.MANAGE_OVERLAY_PERMISSION")
            with self.assertRaises(TypeError):
                settings()
            for name in ("System", "Secure", "Global", "canWrite"):
                self.assertFalse(hasattr(settings, name), name)

    def test_the_class_exists_only_where_the_host_adds_overlays(self):
        self.assertEqual(javalib.missing_operations("android.provider.Settings", []), ("window.overlay.add",))
        body = "    def on_plugin_load(self):\n        self.allowed = Settings.canDrawOverlays(self)\n"
        self.assertEqual(self.blockers(body), [])
        self.assertEqual(self.blockers(body.replace("canDrawOverlays", "canWrite")), [("MEMBER", "android.provider.Settings.canWrite")])
        self.assertEqual(self.blockers("    def on_plugin_load(self):\n        Settings.System.getInt(None, 'screen_brightness')\n"),
                         [("MEMBER", "android.provider.Settings.System")])
        self.host.capabilities["operations"].remove("window.overlay.add")
        bridge.runtime.capabilities = None
        self.assertIn(("CLASS", "android.provider.Settings"), self.blockers(body))

    def test_the_permission_screen_is_a_blocker_unless_only_a_refusal_leads_to_it(self):
        blocked = [("OPERATION", "intents.android_only (Intent Settings.ACTION_MANAGE_OVERLAY_PERMISSION)")]
        reached = "    def on_plugin_load(self):\n        context = None\n" + LAUNCH
        self.assertEqual(self.blockers(reached), blocked)
        # Asked in the branch a refusal takes, and in a method only that branch calls.
        guarded = ("    def show(self, context, sdk):\n"
                   "        if sdk >= 23 and not Settings.canDrawOverlays(context):\n"
                   "            self.ask(context)\n"
                   "            return\n"
                   "    def ask(self, context):\n" + LAUNCH)
        self.assertEqual(self.blockers(guarded), [])
        inline = ("    def show(self, context):\n"
                  "        if not Settings.canDrawOverlays(context):\n" + LAUNCH.replace("        ", "            "))
        self.assertEqual(self.blockers(inline), [])
        # Anything else that can reach the method keeps the blocker.
        for change in (("            return\n", "            return\n        self.ask(context)\n"),                 # called outside the branch
                       ("            return\n", "            return\n        self.later = self.ask\n"),               # handed on
                       ("            return\n", "            return\n        getattr(self, 'ask')(context)\n"),      # found by name
                       ("sdk >= 23 and not", "sdk >= 23 or not"),                                               # not a refusal alone
                       ("and not Settings.canDrawOverlays(context)", "and Settings.canDrawOverlays(context)"),
                       ("    def ask(self, context):\n", "    @staticmethod\n    def ask(context):\n"),
                       ("    def ask(self, context):\n", "    def ask(self, context):\n        pass\n    def canDrawOverlays(self):\n")):
            self.assertEqual(self.blockers(guarded.replace(*change)), blocked, change)
        # A method the SDK calls by name is reached whatever the source says.
        self.assertEqual(self.blockers(guarded.replace("self.ask(context)", "self.on_plugin_load()")
                                       .replace("def ask(self, context)", "def on_plugin_load(self, context=None)")), blocked)
        # A listener's method is called by the host.
        listener = ("class Listener(dynamic_proxy(Runnable)):\n"
                    "    def run(self):\n        context = None\n" + LAUNCH +
                    "class Plugin(BasePlugin):\n"
                    "    def show(self, context):\n"
                    "        if not Settings.canDrawOverlays(context):\n"
                    "            Listener().run()\n")
        text = ('__id__ = "overlay"\n__name__ = "Synthetic Plugin"\nfrom base_plugin import BasePlugin\nfrom java import dynamic_proxy\n'
                "from java.lang import Runnable\nfrom android.provider import Settings\n" + listener)
        self.assertEqual(sorted((entry["code"], entry["detail"]) for entry in json.loads(bridge.preflight_plugin_json(text))["blockers"]), blocked)

    def test_other_android_only_actions_are_not_excused(self):
        tree = ast.parse("if not Settings.canDrawOverlays(c):\n    Intent(Intent.ACTION_DIAL)\nIntent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)\n")
        # Unreached code asks nothing; reached code keeps every action.
        self.assertEqual(intents.static_actions(tree), ["Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION"])
        self.assertEqual(android_provider.Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION, "android.settings.MANAGE_ALL_FILES_ACCESS_PERMISSION")


if __name__ == "__main__":
    unittest.main()
