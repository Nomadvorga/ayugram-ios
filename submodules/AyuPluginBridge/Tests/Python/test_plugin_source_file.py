"""A loaded plugin's source is a file at its ``__file__``, as on Android.

Plugins read their own file, and ones that manage other plugins list the directory and parse what they find.
The copy lives while the plugin is loaded. The host is synthetic and plugin sources are test-authored.
"""
from __future__ import annotations

import os
import unittest

from pymembers_fixtures import HostCase, bridge

BODY = """    def on_plugin_load(self):
        with open(__file__, "r", encoding="utf-8") as stream:
            self.own = stream.read()
        self.listed = sorted(os.listdir(os.path.dirname(os.path.realpath(__file__))))
"""


class PluginSourceFileTests(HostCase):
    def test_the_source_is_readable_while_loaded_and_gone_after_unload(self):
        scope = self.load("reader", BODY, "import os\n")
        path = scope.source_filename
        self.assertTrue(os.path.isabs(path))
        self.assertEqual(os.path.basename(path), "plugin.plugin")
        self.assertIn("__id__ = 'reader'", scope.instance.own)
        self.assertIn("self.listed = sorted(", scope.instance.own)
        self.assertEqual(scope.instance.listed, ["plugin.plugin"])
        bridge.unload_plugin("reader")
        self.assertFalse(os.path.exists(path))
        self.assertEqual(os.listdir(os.path.dirname(path)), [])

    def test_a_plugin_that_fails_to_load_leaves_no_file(self):
        with self.assertRaises(Exception):
            self.load("broken", "    def on_plugin_load(self):\n        raise RuntimeError('no')\n")
        directory = os.path.join(self.home, "Library", "Application Support", "AyuPluginFiles", "plugins")
        self.assertEqual(os.listdir(directory) if os.path.isdir(directory) else [], [])


if __name__ == "__main__":
    unittest.main()
