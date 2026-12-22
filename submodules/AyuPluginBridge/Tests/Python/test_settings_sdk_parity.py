"""Synthetic settings cases for exteraGram b4d852f and the live-switch extension."""
import json
import unittest

import test_bridge as fixtures

import ayu_bridge as bridge
import plugin_settings
from elyxcore.settings import SettingsController
from ui.settings import Header, Switch, Text, android_rows


class SettingsParityTests(unittest.TestCase):
    setUp = fixtures.BridgeTests.setUp
    tearDown = fixtures.BridgeTests.tearDown
    load = fixtures.BridgeTests.load

    def test_switch_requires_supplied_arguments_but_defers_null_validation(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            for kwargs in ({"text": "T", "default": False}, {"key": "k", "default": False},
                           {"key": "k", "text": "T"}, {"get_value": lambda: True}):
                with self.subTest(kwargs=kwargs), self.assertRaises(TypeError):
                    Switch(**kwargs)
            self.assertEqual(android_rows([Switch(None, "T", False), Switch("k", "T", None)]), [])
            live = Switch(text="Live", get_value=lambda: False)
            self.assertEqual((live.key, live.default), (None, None))
            self.assertIs(live.to_bridge()["current_value"], False)

    def test_missing_key_keeps_local_default_distinct_from_stored_null_and_equal_data(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            fallback = {"items": []}
            controller = SettingsController("sample")
            self.assertIs(controller("missing", fallback), fallback)
            sentinel = lambda: self.fail("a default is not a callback")
            self.assertIs(scope.instance.get_setting("absent", sentinel), sentinel)
            self.assertFalse(scope.callbacks)
            controller["key"] = None
            self.assertIsNone(plugin_settings.get_setting("sample", "key", sentinel))
            controller["key"] = fallback
            read = controller.get("key", fallback)
            self.assertEqual(read, fallback)
            read["items"].append(1)
            self.assertEqual(fallback, {"items": []})
            self.assertEqual(controller["key"], fallback)
            with self.assertRaises(TypeError):
                controller["invalid"] = sentinel
            self.assertFalse(scope.callbacks)

    def test_subpage_takes_click_priority_and_keeps_long_click(self):
        scope = self.load()
        events = []
        scope.instance.create_settings = lambda: [Text(
            "More", on_click=lambda view: events.append("click"),
            create_sub_fragment=lambda: [Header("Nested")], on_long_click=lambda view: events.append("long"))]
        row, = json.loads(bridge.serialize_settings("sample"))
        self.assertNotIn("on_click", row)
        self.assertEqual(len(scope.callbacks), 2)

        def invoke(name, *args):
            return json.loads(bridge.invoke_callback_json(json.dumps({
                "version": 1, "plugin_id": "sample", "callback_id": row[name]["$callback"], "arguments": args})))

        self.assertEqual(invoke("create_sub_fragment"), [{"type": "Header", "text": "Nested"}])
        self.assertIsNone(invoke("on_long_click", None))
        self.assertEqual(events, ["long"])
