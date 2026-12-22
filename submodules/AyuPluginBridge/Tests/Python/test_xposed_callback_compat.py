"""Authored callbacks only, using the SDK's synthetic generation and host."""
import ast
from unittest import mock

from pymembers_fixtures import HostCase
import _ayu_xposed as points
import ayu_bridge as bridge
from base_plugin import BaseHook, HookFilter, MethodHook, hook_filters


class CallbackCompatibilityTests(HostCase):
    def setUp(self):
        super().setUp()
        self.operations(points.ADMIN_RANK_TAP.point.operation)
        self.scope = self.load()
        self.plugin = self.scope.instance
        self.target = points.Target("test.Callback", "run", ("int",), "int", points.HookPoint("test.callback", None))

    def install(self, handler, priority=None, targets=None):
        return points._install(self.plugin, targets or [self.target], handler, priority, None, None, None, None)

    def test_priorities_belong_to_registration_not_reused_handler(self):
        seen = []

        class Handler(MethodHook):
            def before_hooked_method(self, param):
                seen.append("before")

            def after_hooked_method(self, param):
                seen.append("after")

        handler = Handler()
        sibling = points.Target("test.Callback", "run", (), "int", self.target.point)
        with bridge.runtime.context(self.scope):
            low, = self.install(handler, 0)
            middle, = self.install(BaseHook(self.plugin, before=lambda p: seen.append("default before"),
                                            after=lambda p: seen.append("default after")))
            high, other = self.install(handler, 100, [self.target, sibling])
            self.assertIs(high.getCallback(), other.getCallback())
            self.assertIsNot(low.getCallback(), high.getCallback())
            self.assertEqual([h.getCallback().priority for h in (low, middle, high)], [0, 50, 100])
            self.assertFalse(hasattr(handler, "priority"))
            points.fire(self.target, None, [1], lambda args: seen.append("original"))
            self.assertEqual(seen, ["before", "default before", "before", "original", "after", "default after", "after"])
            self.plugin.unhook_method(high)
            high.unhook()
            seen.clear()
            points.fire(self.target, None, [1])
            self.assertEqual(seen, ["default before", "before", "after", "default after"])
            seen.clear()
            points.fire(sibling, None, [])
            self.assertEqual(seen, ["before", "after"])

    def test_explicit_base_hook_filters_are_independent_and_overrides_use_their_decorator(self):
        seen = []

        class Custom(BaseHook):
            @hook_filters(HookFilter.ArgumentEqual(0, 2))
            def before_hooked_method(self, param):
                seen.append(("custom", param.args[0]))

        with bridge.runtime.context(self.scope):
            for cls in (BaseHook, Custom):
                self.install(cls(self.plugin, before=lambda p: seen.append(("before", p.args[0])),
                                 after=lambda p: seen.append(("after", p.getResult())),
                                 before_filters=[HookFilter.ArgumentEqual(0, 1)],
                                 after_filters=[HookFilter.ResultEqual(2)]))
            for value in (1, 2, 3):
                points.fire(self.target, None, [value], lambda args: args[0])
        self.assertEqual(seen, [("before", 1), ("custom", 2), ("after", 2), ("after", 2)])

    def test_object_extras_share_the_bundle_but_not_the_next_invocation(self):
        seen, marker = [], object()

        class Remember(MethodHook):
            def before_hooked_method(self, param):
                seen.append(param.getObjectExtra("key"))
                param.setObjectExtra("key", marker)

            def after_hooked_method(self, param):
                seen.append(param.getObjectExtra("key"))
                param.getExtra().putSerializable("key", marker)
                seen.append(param.getObjectExtra("key"))

        with bridge.runtime.context(self.scope):
            self.install(Remember())
            for _ in range(2):
                points.fire(self.target, None, [1])
        self.assertEqual(seen, [None, marker, None] * 2)

    def test_method_hook_without_overrides_still_has_an_unhook_handle(self):
        with bridge.runtime.context(self.scope):
            handle, = self.install(MethodHook())
            self.assertEqual(points.fire(self.target, None, [1], lambda args: 42).getResultOrThrowable(), 42)
            handle.unhook()
            self.assertEqual(points.hook_count(self.target), 0)

    def test_preflight_accepts_object_extras_only_within_the_existing_contract(self):
        source = '''
from base_plugin import MethodHook, BasePlugin
from hook_utils import find_class
class Remember(MethodHook):
    def before_hooked_method(self, param):
        param.setObjectExtra("key", param.args[0])
    def after_hooked_method(self, param):
        self.seen = param.getObjectExtra("key")
class Plugin(BasePlugin):
    def on_plugin_load(self):
        self.hook_all_methods(find_class("org.telegram.ui.ChatActivity"), "getMessageContent", Remember())
'''
        label = points.MESSAGE_CONTENT.label
        self.assertEqual(points.static_targets(ast.parse(source))["hook_all_methods"], [label])
        forbidden = source.replace("self.seen =", "param.args[0] =")
        self.assertEqual(points.static_targets(ast.parse(forbidden))["hook_all_methods"], [label + ": writes args[0]"])

    def test_host_refusal_does_not_publish_or_lose_an_override(self):
        target = points.ADMIN_RANK_TAP
        accepted = []
        perform = self.host.perform
        attempts = iter([False, True, False, True])

        def route(request):
            if request["operation"] != target.point.operation:
                return perform(request)
            if not next(attempts):
                raise bridge.BridgeError("REJECTED", "Synthetic override refusal")
            accepted.append(request["arguments"]["enabled"])

        class Off(MethodHook):
            def before_hooked_method(self, param):
                param.setResult(False)

        with bridge.runtime.context(self.scope), mock.patch.object(self.host, "perform", route):
            with self.assertRaises(bridge.BridgeError):
                self.install(Off(), targets=[target])
            self.assertEqual(points.hook_count(target), 0)
            handle, = self.install(Off(), targets=[target])
            with self.assertRaises(bridge.BridgeError):
                handle.unhook()
            self.assertEqual(points.hook_count(target), 1)
            handle.unhook()
            self.assertEqual(points.hook_count(target), 0)
        self.assertEqual(accepted, [True, False])
