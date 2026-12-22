"""Synthetic plugins over the real root and subpage serialization paths."""
import json

from pymembers_fixtures import HostCase
import ayu_bridge as bridge
from test_sdkport_settings import invoke


IMPORTS = '''from hook_utils import find_class
from ui.settings import Header, Text, Switch
from org.telegram.ui.Components import UItem, UniversalAdapter
from java.util import ArrayList
'''
BODY = '''    def on_plugin_load(self):
        activity = find_class("com.exteragram.messenger.plugins.ui.PluginSettingsActivity")
        method = activity.getClass().getDeclaredMethod("fillItems", ArrayList, UniversalAdapter)
        self.events = []
        self.hook = self.hook_method(method, before=self.before, after=self.after)
    def create_settings(self):
        return [Header("Old"), Text("Page", create_sub_fragment=self.page, link_alias="link"),
                Text("Remove", on_click=self.clicked)]
    def page(self):
        return [Switch("toggle", "Toggle", False, subtext="Old", on_change=self.clicked)]
    def clicked(self, value):
        self.events.append(value)
    def before(self, param):
        self.events.append((param.thisObject.getClass().getName(), param.args[1].getItemCount()))
        param.args[0].add(UItem.asHeader("First"))
    def after(self, param):
        items = param.args[0]
        adapter = param.args[1]
        self.events.append((param.method.getReturnType().getName(), adapter.getItemCount(), param.getResult()))
        if adapter.getItem(1).text == "Old":
            items.remove(3)
            items.remove(1)
            page = items.get(1)
            page.text = "Open"
            page.subtext = "More"
            page.accent = True
            items.add(0, UItem.asButton(9, "Note").setEnabled(False))
        elif adapter.getItem(1).object2 == "toggle":
            adapter.getItem(1).textValue = "Updated"
        items.add(UItem.asShadow("End"))
'''


class SettingsHooksTests(HostCase):
    def setUp(self):
        super().setUp()
        self.operations("plugins.list", "plugins.settings")

    def test_root_and_subpage_keep_their_real_listeners(self):
        scope = self.load(imports=IMPORTS, body=BODY)
        root = json.loads(bridge.serialize_settings("sample"))
        self.assertEqual([row["text"] for row in root], ["Note", "First", "Open", "End"])
        self.assertFalse(root[0]["enabled"])
        self.assertEqual(root[3], {"type": "Divider", "text": "End"})
        self.assertTrue(root[2]["accent"])
        self.assertEqual((root[2]["subtext"], root[2]["link_alias"]), ("More", "link"))
        opener = root[2]["create_sub_fragment"]["$callback"]
        self.assertEqual(scope.settings_callbacks, {opener})
        page = json.loads(invoke("sample", opener))
        self.assertEqual([row["text"] for row in page], ["First", "Toggle", "End"])
        self.assertEqual((page[1]["key"], page[1]["subtext"], page[1]["default"]), ("toggle", "Updated", False))
        invoke("sample", page[1]["on_change"]["$callback"], [True])
        before = ("com.exteragram.messenger.plugins.ui.PluginSettingsActivity", 0)
        self.assertEqual(scope.instance.events, [before, ("void", 4, None), before, ("void", 2, None), True])
        with bridge.runtime.context(scope):
            scope.instance.hook.unhook()
        self.assertEqual([row["text"] for row in json.loads(bridge.serialize_settings("sample"))],
                         ["Old", "Page", "Remove"])

    def test_bad_edits_revert_the_whole_page_before_callback_allocation(self):
        scope = self.load(imports=IMPORTS)
        with bridge.runtime.context(scope):
            from ui.settings import Text
            original = Text("Original", on_click=lambda view: None)
            scope.instance.create_settings = lambda: [original]
            activity = bridge.runtime.jclass("com.exteragram.messenger.plugins.ui.PluginSettingsActivity")

        def corrupt(param):
            items = param.args[0]
            items.get(0).text = "Changed"
            edit(items)

        with bridge.runtime.context(scope):
            scope.instance.hook_all_methods(activity, "fillItems", after=corrupt)
        for edit in (lambda rows: rows.add({"type": "Text", "native_action": "bad"}),
                     lambda rows: setattr(rows[0], "text", {"$callback": "bad"}),
                     lambda rows: setattr(rows[0], "text", "\ud800"),
                     lambda rows: setattr(rows[0], "text", "\u2603" * 180000),
                     lambda rows: setattr(rows[0], "red", 1),
                     lambda rows: rows.extend([rows[0]] * 256)):
            with self.subTest(edit=edit):
                row, = json.loads(bridge.serialize_settings("sample"))
                self.assertEqual(row["text"], "Original")
                self.assertEqual(set(scope.callbacks), {row["on_click"]["$callback"]})

    def test_empty_pages_and_generation_isolation(self):
        scope = self.load(imports=IMPORTS)
        self.load("other")
        with bridge.runtime.context(scope):
            activity = bridge.runtime.jclass("com.exteragram.messenger.plugins.ui.PluginSettingsActivity")
            item = bridge.runtime.jclass("org.telegram.ui.Components.UItem").asHeader("Local")
            scope.instance.hook_all_methods(activity, "fillItems", after=lambda p: p.args[0].add(item))
        self.assertEqual(json.loads(bridge.serialize_settings("sample")), [{"type": "Header", "text": "Local"}])
        self.assertEqual(json.loads(bridge.serialize_settings("other")), [])
        bridge.unload_plugin("sample")
        replacement = self.load()
        self.assertEqual(json.loads(bridge.serialize_settings("sample")), [])
        with bridge.runtime.context(replacement):
            replacement.instance.hook_all_methods(activity, "fillItems", after=lambda p: p.args[0].add(item))
        self.assertEqual(json.loads(bridge.serialize_settings("sample")), [])

    def test_only_the_pinned_signature_and_in_place_edits(self):
        self.assertEqual(self.blockers(IMPORTS, BODY), [])
        for body in (BODY.replace('"fillItems", ArrayList, UniversalAdapter', '"fillItems", ArrayList'),
                     BODY.replace('"fillItems"', '"createView"'),
                     BODY.replace('items = param.args[0]', 'param.args[0] = []'),
                     BODY.replace('items = param.args[0]', 'param.setResult(None)'),
                     BODY.replace('items = param.args[0]', 'param.thisObject.getListView()')):
            with self.subTest(body=body):
                self.assertTrue(any(name.startswith("hooks.java_method") for name in self.blockers(IMPORTS, body, "OPERATION")))
