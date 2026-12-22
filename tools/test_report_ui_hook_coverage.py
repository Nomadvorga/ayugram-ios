from __future__ import annotations

import sys
import unittest

from tools.report_ui_hook_coverage import DEFAULT_MAPPING_DOC, _baseline, _sdk_module, analyze_source


class UIHookCoverageTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.registry = _sdk_module()

    def test_reflected_native_target_is_resolved_without_running_source(self):
        source = '''
raise RuntimeError("fixture source must not run")
from org.telegram.ui import ChatActivity

def register(self, callback):
    method = ChatActivity.getClass().getDeclaredMethod("onResume")
    self.hook_method(method, callback)
'''
        result = analyze_source(source, module=self.registry)
        self.assertEqual(result["hook_call_sites"], 1)
        self.assertEqual(result["mapped_hook_sites"], 1)
        self.assertEqual(result["unresolved_hook_sites"], 0)
        self.assertEqual(result["scope_target_methods"]["native"], 1)
        self.assertEqual(result["ui_surface_target_methods"], 1)
        self.assertEqual(result["reflection_lookup_calls"], 1)

    def test_python_local_helper_is_kept_separate_from_native_ui(self):
        source = '''
__ayu_hook_scope__ = "python_local"
from android.text import TextUtils

def register(self, callback):
    self.hook_all_methods(TextUtils, "isEmpty", callback)
'''
        result = analyze_source(source, module=self.registry)
        self.assertEqual(result["mapped_hook_sites"], 1)
        self.assertEqual(result["scope_target_methods"]["local"], 1)
        self.assertEqual(result["scope_target_methods"]["native"], 0)
        self.assertEqual(result["ui_surface_target_methods"], 0)

    def test_dynamic_target_remains_unknown(self):
        source = '''
def register(self, target_class, method_name, callback):
    self.hook_all_methods(target_class, method_name, callback)
'''
        result = analyze_source(source, module=self.registry)
        self.assertEqual(result["hook_call_sites"], 1)
        self.assertEqual(result["unresolved_hook_sites"], 1)
        self.assertEqual(result["mapped_hook_sites"], 0)

    def test_zwylib_hookutils_alias_is_counted(self):
        source = '''
from zwylib import HookUtils as HookTools

def register(self, method, callback):
    HookTools.hook_before(method, callback)
'''
        result = analyze_source(source, module=self.registry)
        self.assertEqual(result["hook_call_sites"], 1)
        self.assertEqual(result["unresolved_hook_sites"], 1)

    def test_historical_counts_are_read_from_the_mapping_document(self):
        self.assertEqual(_baseline(DEFAULT_MAPPING_DOC), {
            "hook_plugins": 282,
            "corpus_plugins": 485,
            "ui_hook_plugins": 191,
            "ui_only_hook_plugins": 87,
            "view_os_or_unresolvable_plugins": 204,
        })


if __name__ == "__main__":
    unittest.main()
