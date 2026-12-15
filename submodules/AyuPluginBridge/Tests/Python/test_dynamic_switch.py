"""Exercise keyless settings through SDK page serialization and callback delivery."""
import json

from test_sdkport_settings import Case, invoke

import ayu_bridge as bridge
from ui.settings import Switch, filter_rows


class DynamicSwitchTests(Case):
    def test_change_reload_disable_and_reenable(self):
        body = '''    def on_plugin_load(self):
        self.checked = True
        self.changes = []
    def changed(self, view, checked):
        self.changes.append((view, checked))
        self.checked = checked
        return object()
    def create_settings(self):
        from ui.settings import Switch
        return [Switch(text="Live", get_value=lambda: self.checked, on_change=self.changed),
                Switch(text="Inverse", get_value=lambda: not self.checked),
                Switch(text="Dependent", get_value=lambda: False, enabled=self.checked,
                       on_change=self.changed, on_long_click=self.changes.append)]
'''
        scope = self.load(body=body)
        first = json.loads(bridge.serialize_settings("sample"))
        self.assertEqual([row["current_value"] for row in first], [True, False, False])
        self.assertFalse(any("key" in row or "default" in row for row in first))
        self.assertIs(first[1]["enabled"], False)
        change = first[0]["on_change"]["$callback"]
        self.assertEqual(invoke("sample", change, [False]), "null")
        self.assertEqual(scope.instance.changes, [(None, False)])
        second = json.loads(bridge.serialize_settings("sample"))
        self.assertEqual([row["current_value"] for row in second], [False, True, False])
        self.assertEqual(second[2], {"type": "Switch", "text": "Dependent", "current_value": False, "enabled": False})
        self.assertFalse(any(r["operation"].startswith("settings.") for r in self.host.requests))
        for callback in (change, first[2]["on_change"]["$callback"], first[2]["on_long_click"]["$callback"]):
            with self.assertRaises(bridge.DeliveryExpired):
                invoke("sample", callback, [True])
        current = second[0]["on_change"]["$callback"]
        self.assertEqual(set(scope.callbacks), {current})
        bridge.unload_plugin("sample")
        self.assertFalse(scope.callbacks)
        fresh = self.load(body=body)
        with self.assertRaises(bridge.DeliveryExpired):
            invoke("sample", current, [False])
        self.assertTrue(json.loads(bridge.serialize_settings("sample"))[0]["current_value"])
        self.assertEqual(fresh.instance.changes, [])

    def test_nested_page_uses_plugin_storage_and_keeps_captured_default(self):
        self.load(body='''    def create_settings(self):
        from ui.settings import Text
        return [Text("More", create_sub_fragment=self.page)]
    def page(self):
        from ui.settings import Switch
        return [Switch(text="Live", get_value=lambda: self.get_setting("choice", False),
                       on_change=lambda checked, key="choice": self.set_setting(key, checked, reload_settings=True))]
''')
        opener = json.loads(bridge.serialize_settings("sample"))[0]["create_sub_fragment"]["$callback"]
        row = json.loads(invoke("sample", opener))[0]
        self.assertIs(row["current_value"], False)
        invoke("sample", row["on_change"]["$callback"], [True])
        self.assertEqual([r["arguments"] for r in self.host.requests if r["operation"] == "settings.set"],
                         [{"key": "choice", "value": True, "reload_settings": True}])
        bridge.serialize_settings("sample")
        self.assertIs(json.loads(invoke("sample", opener))[0]["current_value"], True)

    def test_search_skips_getter_and_failed_render_preserves_previous_listener(self):
        scope = self.load()
        reads, changes = [], []

        def read():
            reads.append(True)
            if len(reads) > 1:
                raise ValueError("getter failed")
            return False

        def change(*args):
            changes.append(args)
            raise TypeError("listener failed")

        with bridge.runtime.context(scope):
            row = Switch(text="Live", get_value=read, on_change=change, link_alias="target")
            self.assertIs(filter_rows([row], "TARGET")[0], row)
            self.assertEqual(reads, [])
            self.assertFalse(scope.callbacks)
            with self.assertRaises(TypeError):
                Switch(text="Invalid", get_value=True).to_bridge()
            with self.assertRaises(TypeError):
                Switch(text="Invalid", get_value=read, enabled=1)
        scope.instance.create_settings = lambda: [row]
        change_id = json.loads(bridge.serialize_settings("sample"))[0]["on_change"]["$callback"]
        with self.assertRaisesRegex(ValueError, "getter failed"):
            bridge.serialize_settings("sample")
        self.assertEqual(len(reads), 2)
        self.assertEqual(set(scope.callbacks), {change_id})
        with self.assertRaisesRegex(TypeError, "listener failed"):
            invoke("sample", change_id, [True])
        self.assertEqual(changes, [(True,)])
