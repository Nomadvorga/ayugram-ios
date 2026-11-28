"""Android's process environment: ``EXTERNAL_STORAGE`` names the shared storage root.

Plugins build paths from ``os.environ["EXTERNAL_STORAGE"]`` (an export to ``Download``). Here the variable is the
directory ``Environment.getExternalStorageDirectory()`` returns, with the public directories a device ships.
"""
import os
import unittest
from unittest.mock import patch

import pymembers_fixtures as fixtures  # first: it puts the SDK on the path

EXPORT = '''    def on_plugin_load(self):
        self.root = os.environ["EXTERNAL_STORAGE"]
        self.same = Environment.getExternalStorageDirectory().getAbsolutePath()
        target = os.path.join(os.environ["EXTERNAL_STORAGE"], "Download", "export.csv")
        with open(target, "w", encoding="utf-8") as stream:
            stream.write("Type,Name,Value\\n")
        self.written = target
'''


class ExternalStorageEnvironmentTests(fixtures.HostCase):
    def setUp(self):
        super().setUp()
        cleared = patch.dict(os.environ)
        cleared.start()
        self.addCleanup(cleared.stop)
        os.environ.pop("EXTERNAL_STORAGE", None)

    def test_the_variable_is_the_emulated_shared_storage_and_its_public_directories_exist(self):
        scope = self.load(body=EXPORT, imports="import os\nfrom android.os import Environment\n")
        plugin = scope.instance
        self.assertEqual(plugin.root, plugin.same)
        self.assertTrue(plugin.root.startswith(self.home + os.sep))
        self.assertTrue(os.path.isfile(plugin.written))
        for name in ("Download", "Music", "Pictures", "Documents"):
            self.assertTrue(os.path.isdir(os.path.join(plugin.root, name)), name)

    def test_a_plugin_that_never_names_the_variable_creates_nothing(self):
        scope = self.load(body='''    def on_plugin_load(self):
        self.root = os.environ.get("EXTERNAL" + "_STORAGE")
''', imports="import os\n")
        root = scope.instance.root
        self.assertTrue(root.startswith(self.home + os.sep))
        self.assertFalse(os.path.exists(root), "the storage is created when a plugin uses it")


if __name__ == "__main__":
    unittest.main()
