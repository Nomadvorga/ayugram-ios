"""A plugin that calls its own ``on_plugin_unload`` is only calling a method.

Android stops the lifecycle scope in the engine's unload (``_stop_lifecycle`` then ``_invoke_plugin_unload``), never
in ``on_plugin_unload`` itself. Plugins reset their state with ``self.on_plugin_unload()`` while loading; the scope
must stay alive, or every later listener, request callback and ``stop_event`` loop is born cancelled.
"""
import unittest

import test_bridge as fixtures

import ayu_bridge as bridge


class UnloadCalledByThePluginTests(unittest.TestCase):
    setUp = fixtures.BridgeTests.setUp
    tearDown = fixtures.BridgeTests.tearDown
    load = fixtures.BridgeTests.load

    def test_calling_on_plugin_unload_from_load_keeps_the_scope_alive(self):
        scope = self.load(body='''    def on_plugin_load(self):
        self.order = []
        self.register_cleanup(lambda: self.order.append("cleanup"))
        self.on_plugin_unload()
        self.after_own_call = (self.stop_event.is_set(), list(self.order))
    def on_plugin_unload(self):
        self.order.append("unload")
''')
        plugin = scope.instance
        self.assertEqual(plugin.after_own_call, (False, ["unload"]))
        self.assertFalse(plugin.stop_event.is_set())
        self.assertEqual(len(plugin._lifecycle._cleanups), 1)
        # The real unload stops the scope (cleanups first), then runs the plugin's method.
        self.assertTrue(bridge.unload_plugin("sample"))
        self.assertEqual(plugin.order, ["unload", "cleanup", "unload"])
        self.assertTrue(plugin.stop_event.is_set())

    def test_super_unload_and_a_plugin_without_an_override(self):
        scope = self.load(body='''    def on_plugin_load(self):
        self.order = []
        self.register_cleanup(lambda: self.order.append("cleanup"))
        super().on_plugin_unload()
        self.alive = not self.stop_event.is_set()
''')
        plugin = scope.instance
        self.assertTrue(plugin.alive)
        self.assertEqual(plugin.order, [])
        self.assertTrue(bridge.unload_plugin("sample"))
        self.assertEqual(plugin.order, ["cleanup"])
        self.assertTrue(plugin.stop_event.is_set())

    def test_unload_body_still_runs_when_a_cleanup_raises(self):
        scope = self.load(body='''    def on_plugin_load(self):
        self.order = []
        self.register_cleanup(self.failing)
    def failing(self):
        raise ValueError("synthetic cleanup failure")
    def on_plugin_unload(self):
        self.order.append("unload")
''')
        plugin = scope.instance
        try:
            bridge.unload_plugin("sample")
        except ValueError:
            pass    # whether a failed cleanup is reported or only logged, the plugin's unload has run
        self.assertEqual(plugin.order, ["unload"])
        self.assertNotIn("sample", bridge.runtime.scopes)


if __name__ == "__main__":
    unittest.main()
