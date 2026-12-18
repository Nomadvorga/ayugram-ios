"""Local-only ports must not admit unmodified Android application hooks."""
import ast
import json

from pymembers_fixtures import HostCase
import test_bridge as fixtures
import _ayu_javalib as javalib
import _ayu_xposed as points
import ayu_bridge as bridge


class LocalScopeTests(HostCase):
    def source(self, declaration=""):
        return fixtures.source(
            imports=declaration + "\nfrom hook_utils import find_class\n",
            body="    def on_plugin_load(self):\n"
                 "        self.hook_all_methods(find_class('android.text.TextUtils'), 'join', "
                 "after=lambda param: param.setResult('ported'))\n")

    def test_unmodified_android_hook_retains_reserved_requirement_without_execution(self):
        source = self.source() + "\nraise AssertionError('inspection must not execute source')\n"
        report = json.loads(bridge.preflight_plugin_json(source))
        self.assertTrue(any(item["code"] == "OPERATION" and "hooks.java_method" in item["detail"]
                            for item in report["blockers"]))
        self.assertEqual(bridge.runtime.scopes, {})
        self.assertEqual(self.host.active, {})

    def test_explicit_port_is_admitted_and_changes_only_its_local_call(self):
        source = self.source("__ayu_hook_scope__ = 'python_local'")
        report = json.loads(bridge.preflight_plugin_json(source))
        self.assertEqual(report["blockers"], [])
        self.assertEqual(report["metadata"][points.LOCAL_SCOPE_KEY], points.LOCAL_SCOPE)
        bridge.load_plugin(source, expected_id="sample")
        port = bridge.runtime.scopes["sample"]
        other = self.load("other")
        text = javalib.local_class("android.text.TextUtils")
        with bridge.runtime.context(port):
            self.assertEqual(text.join(" ", ["hello", "world"]), "ported")
        with bridge.runtime.context(other):
            self.assertEqual(text.join(" ", ["hello", "world"]), "hello world")

    def test_runtime_registration_without_scope_is_refused_before_any_installation(self):
        scope = self.load()
        text = javalib.local_class("android.text.TextUtils")
        with bridge.runtime.context(scope):
            with self.assertRaises(bridge.UnsupportedAPI):
                scope.instance.hook_all_methods(text, "join", after=lambda param: param.setResult("wrong"))
            self.assertEqual(text.join(" ", ["hello", "world"]), "hello world")
            self.assertFalse(points._store())

    def test_invalid_computed_or_duplicate_scope_never_opts_in(self):
        for declaration in (
                "__ayu_hook_scope__ = 'application'",
                "__ayu_hook_scope__ = True",
                "__ayu_hook_scope__ = 'python_' + 'local'",
                "__ayu_hook_scope__ = 'python_local'\n__ayu_hook_scope__ = 'python_local'"):
            with self.subTest(declaration=declaration):
                source = self.source(declaration)
                labels = points.static_targets(ast.parse(source))["hook_all_methods"]
                self.assertTrue(all(points.requirement(label) == (("hooks.java_method",),) for label in labels))
                with self.assertRaises(bridge.BridgeError) as failure:
                    bridge.runtime.inspect(source)
                self.assertEqual(failure.exception.code, "LOAD_REJECTED")
