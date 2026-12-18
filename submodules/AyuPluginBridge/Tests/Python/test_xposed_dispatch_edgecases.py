"""Adversarial hook behavior with authored callbacks and a scripted host only.

The route driver implements protocol-telegram.md's ordering of plugin dispatchers;
it makes no claim about native execution or global Xposed ordering across plugins.
Load, unload and delivery use the real Python runtime generation paths.
"""
from __future__ import annotations

import json
from unittest import mock

from pymembers_fixtures import CONTEXT, LOADER, HostCase, entry
import _ayu_xposed as points
import ayu_bridge as bridge
from _ayu_javalib import java_lang
from base_plugin import HookFilter, MethodReplacement


BROWSER = "org.telegram.messenger.browser.Browser"


def callback_event(scope, callback_id, *arguments):
    return json.dumps({"version": 1, "plugin_id": scope.plugin_id,
                       "callback_id": callback_id, "arguments": list(arguments)})


class RoutedDispatchEdgeCases(HostCase):
    def setUp(self):
        super().setUp()
        self.operations("hooks.url_open")
        self.declare(BROWSER, table=entry(static_methods=["openUrl", "openUrlInSystemBrowser"]))
        self.declare(CONTEXT)
        self.declare(LOADER, {"applicationContext": {"$handle": "context", "$class": CONTEXT}},
                     entry(static_fields=["applicationContext"]))
        self.routes = {}
        self.reject_next_route = False
        perform = self.host.perform

        def routed(request):
            owner, operation, arguments = request["plugin_id"], request["operation"], request["arguments"]
            if operation == "hooks.url_open":
                if self.reject_next_route:
                    self.reject_next_route = False
                    raise bridge.BridgeError("ROUTE_REJECTED", "Authored host refusal")
                if arguments["priority"] is None:
                    self.routes.pop(owner, None)
                else:
                    self.routes[owner] = dict(arguments)
                return None
            result = perform(request)
            if operation == "plugin.deactivate":
                self.routes.pop(owner, None)
            return result

        self.host.perform = routed

    def install(self, scope, *, before=None, after=None, priority=50):
        with bridge.runtime.context(scope):
            owner = bridge.runtime.jclass(BROWSER)
            handle, = scope.instance.hook_all_methods(owner, "openUrl", before=before, after=after, priority=priority)
            return handle

    def event(self, scope, url="https://example.test"):
        return callback_event(scope, self.routes[scope.plugin_id]["callback"]["$callback"], url, False)

    def deliver(self, url="https://example.test"):
        # The documented host asks each plugin at its advertised priority, and
        # passes the returned URL to the next plugin. This is a synthetic host.
        participants = sorted(self.routes.items(), key=lambda item: (-item[1]["priority"], item[0]))
        for plugin_id, route in participants:
            scope = bridge.runtime.scopes[plugin_id]
            event = callback_event(scope, route["callback"]["$callback"], url, False)
            url = json.loads(bridge.runtime.invoke_callback_json(event))["url"]
            if url is None:
                break
        return url

    def test_plugins_keep_independent_priorities_and_route_demotion_restores_tie_order(self):
        zeta, alpha = self.load("zeta"), self.load("alpha")
        seen = []

        def note(label):
            def before(param):
                seen.append((bridge.runtime.require().plugin_id, label))
                param.args[1] += "/" + label
            return before

        self.install(zeta, before=note("z-low"), priority=5)
        high = self.install(zeta, before=note("z-high"), priority=90)
        self.install(alpha, before=note("a"), priority=5)
        self.assertEqual(self.deliver(), "https://example.test/z-high/z-low/a")
        self.assertEqual(seen, [("zeta", "z-high"), ("zeta", "z-low"), ("alpha", "a")])
        seen.clear()

        with bridge.runtime.context(zeta):
            high.unhook()
        self.assertEqual(self.deliver(), "https://example.test/a/z-low")
        self.assertEqual(seen, [("alpha", "a"), ("zeta", "z-low")])

        bridge.runtime.unload_plugin("alpha")
        seen.clear()
        self.assertEqual(self.deliver(), "https://example.test/z-low")
        self.assertEqual(seen, [("zeta", "z-low")])

    def test_retired_callback_cannot_deliver_into_replacement_and_stale_unhook_is_harmless(self):
        scope = self.load("replacement")
        seen = []
        old = self.install(scope, before=lambda param: seen.append("old"))
        queued = self.event(scope)
        with bridge.runtime.context(scope):
            old.unhook()
        # A queued delivery may still arrive before a replacement exists.
        self.assertEqual(json.loads(bridge.runtime.invoke_callback_json(queued)), {"url": "https://example.test"})
        self.assertEqual(seen, [])

        self.install(scope, before=lambda param: seen.append("new"))
        fresh = self.event(scope)
        self.assertNotEqual(queued, fresh)
        with self.assertRaises(bridge.DeliveryExpired):
            bridge.runtime.invoke_callback_json(queued)
        with bridge.runtime.context(scope):
            old.unhook()
        self.assertEqual(self.event(scope), fresh)
        self.assertEqual(json.loads(bridge.runtime.invoke_callback_json(fresh)), {"url": "https://example.test"})
        self.assertEqual(seen, ["new"])

    def test_unload_reload_rejects_old_callback_and_handle_without_touching_new_route(self):
        old_scope = self.load("same_id")
        seen = []
        old_handle = self.install(old_scope, before=lambda param: seen.append("old"))
        queued = self.event(old_scope)
        bridge.runtime.unload_plugin(old_scope.plugin_id)

        new_scope = self.load("same_id")
        self.install(new_scope, before=lambda param: seen.append("new"))
        fresh = self.event(new_scope)
        self.assertNotEqual(old_scope.generation, new_scope.generation)
        with self.assertRaises(bridge.DeliveryExpired):
            bridge.runtime.invoke_callback_json(queued)
        with bridge.runtime.context(new_scope):
            try:
                old_handle.unhook()
            except bridge.BridgeError as error:
                self.assertIn(error.code, ("OWNERSHIP", "PLUGIN_UNLOADED"))
        self.assertEqual(self.event(new_scope), fresh)
        self.assertEqual(self.deliver(), "https://example.test")
        self.assertEqual(seen, ["new"])

    def test_failed_priority_promotion_does_not_install_the_rejected_callback(self):
        first, second = self.load("first"), self.load("second")
        seen = []
        self.install(first, before=lambda param: seen.append("first"), priority=10)
        self.install(second, before=lambda param: seen.append("second"), priority=50)
        old_event = self.event(first)
        self.reject_next_route = True
        with self.assertRaises(bridge.BridgeError) as raised:
            self.install(first, before=lambda param: seen.append("rejected"), priority=100)
        self.assertEqual(raised.exception.code, "ROUTE_REJECTED")
        self.assertEqual(self.event(first), old_event)
        self.assertEqual(self.deliver(), "https://example.test")
        self.assertEqual(seen, ["second", "first"])

    def test_failed_priority_demotion_keeps_hook_live_until_unhook_retry(self):
        first, second = self.load("first"), self.load("second")
        seen = []
        self.install(first, before=lambda param: seen.append("low"), priority=10)
        high = self.install(first, before=lambda param: seen.append("high"), priority=100)
        self.install(second, before=lambda param: seen.append("other"), priority=50)
        self.reject_next_route = True
        with bridge.runtime.context(first), self.assertRaises(bridge.BridgeError) as raised:
            high.unhook()
        self.assertEqual(raised.exception.code, "ROUTE_REJECTED")
        self.assertEqual(self.deliver(), "https://example.test")
        self.assertEqual(seen, ["high", "low", "other"])
        seen.clear()
        with bridge.runtime.context(first):
            high.unhook()
        self.assertEqual(self.deliver(), "https://example.test")
        self.assertEqual(seen, ["other", "low"])

    def test_unload_inside_delivered_before_revokes_remaining_hook_phases(self):
        scope = self.load("unload_during_delivery")
        seen = []

        def unload(param):
            seen.append("unload")
            bridge.runtime.unload_plugin(scope.plugin_id)

        self.install(scope, before=lambda param: seen.append("low-before"),
                     after=lambda param: seen.append("low-after"), priority=10)
        self.install(scope, before=unload, after=lambda param: seen.append("high-after"), priority=100)
        queued = self.event(scope)
        try:
            bridge.runtime.invoke_callback_json(queued)
        except bridge.BridgeError as error:
            self.assertIn(error.code, ("CALLBACK_EXPIRED", "PLUGIN_UNLOADED", "NO_PLUGIN_CONTEXT"))
        self.assertEqual(scope.state, "unloaded")
        self.assertEqual(seen, ["unload"])
        with self.assertRaises(bridge.DeliveryExpired):
            bridge.runtime.invoke_callback_json(queued)


class LocalDispatchEdgeCases(HostCase):
    def setUp(self):
        super().setUp()
        self.target = points.Target("test.DispatchEdge", "run", ("int",), "int",
                                    points.HookPoint("test.dispatch.edge", None))

    def install(self, scope, *, before=None, after=None, priority=50, target=None):
        return points._install(scope.instance, [target or self.target], None, priority,
                               before, after, None, None)[0]

    def test_unload_during_original_or_after_revokes_later_after_callbacks(self):
        for phase in ("original", "after"):
            with self.subTest(phase=phase):
                scope = self.load("unload_in_" + phase)
                seen = []

                def unload():
                    seen.append("unload")
                    bridge.runtime.unload_plugin(scope.plugin_id)

                def original(args):
                    seen.append("original")
                    if phase == "original":
                        unload()
                    return 42

                def low_after(param):
                    seen.append("low-after")
                    if phase == "after":
                        unload()

                with bridge.runtime.context(scope):
                    self.install(scope, after=lambda param: seen.append("high-after"), priority=100)
                    self.install(scope, after=low_after, priority=10)
                    points.fire(self.target, None, [1], original=original)
                expected = ["original", "unload"] if phase == "original" else ["original", "low-after", "unload"]
                self.assertEqual(seen, expected)

    def test_failed_before_preserves_argument_writes_but_not_early_return(self):
        scope = self.load("failed_before")
        seen = []
        target = points.Target(self.target.class_name, "restricted", ("int",), "int", self.target.point,
                               contract=points.Contract(writable=(0,), result=True))

        def failing(param):
            param.args[0] = 8
            param.setResult(999)
            raise bridge.BridgeError("AUTHORED_FAILURE", "Synthetic callback failure")

        def original(args):
            seen.append(("original", args[0]))
            return args[0] * 2

        with bridge.runtime.context(scope):
            self.install(scope, before=failing, after=lambda param: seen.append(("high-after", param.getResult())),
                         priority=100, target=target)
            self.install(scope, before=lambda param: seen.append(("low-before", param.args[0])),
                         priority=10, target=target)
            result = points.fire(target, None, [1], original=original)
            self.assertEqual(result.getResultOrThrowable(), 16)
        self.assertEqual(seen, [("low-before", 8), ("original", 8), ("high-after", 16)])

    def test_failed_after_preserves_an_earlier_hooks_recovery(self):
        scope = self.load("failed_after")
        seen = []
        original_failure = ValueError("Authored original failure")

        def original(args):
            seen.append("original")
            raise original_failure

        def recover(param):
            seen.append(("recover", param.getThrowable()))
            param.setResult(42)

        def failing(param):
            param.setThrowable(RuntimeError("Discard this failed hook's throwable"))
            raise bridge.BridgeError("AUTHORED_FAILURE", "Synthetic callback failure")

        with bridge.runtime.context(scope):
            self.install(scope, after=lambda param: seen.append(("last", param.getResult(), param.getThrowable())), priority=100)
            self.install(scope, after=failing, priority=50)
            self.install(scope, after=recover, priority=10)
            self.assertEqual(points.fire(self.target, None, [1], original=original).getResultOrThrowable(), 42)
        self.assertEqual(seen, ["original", ("recover", original_failure), ("last", 42, None)])

    def test_throwing_equality_filter_skips_only_its_hook_and_preserves_the_original(self):
        scope = self.load("failing_filter")
        seen = []

        class ThrowingComparison(java_lang.Object):
            def __eq__(self, other):
                raise ValueError("Authored filter comparison failure")

        with bridge.runtime.context(scope):
            points._install(scope.instance, [self.target], None, 100,
                            lambda param: seen.append("filtered-before"), None,
                            [HookFilter.ArgumentEqual(0, ThrowingComparison())], None)
            self.install(scope, before=lambda param: seen.append("low-before"), priority=10)
            original = mock.Mock(return_value=42)
            result = points.fire(self.target, None, [1], original=original)
            self.assertEqual(result.getResultOrThrowable(), 42)
            original.assert_called_once_with([1])
        self.assertEqual(seen, ["low-before"])

    def test_callback_system_exit_cannot_escape_or_leave_a_partial_early_return(self):
        for phase in ("before", "after"):
            with self.subTest(phase=phase):
                scope = self.load("callback_exit_" + phase)
                seen = []

                def failing(param):
                    param.setResult(999)
                    raise SystemExit("Authored callback exit")

                with bridge.runtime.context(scope):
                    if phase == "before":
                        self.install(scope, before=failing, after=lambda param: seen.append("after"), priority=100)
                        self.install(scope, before=lambda param: seen.append("low-before"), priority=10)
                    else:
                        self.install(scope, after=lambda param: seen.append(("last-after", param.getResult())), priority=100)
                        self.install(scope, after=failing, priority=10)
                    original = mock.Mock(return_value=42)
                    try:
                        result = points.fire(self.target, None, [1], original=original)
                    except SystemExit:
                        self.fail("A callback's SystemExit escaped the hook failure boundary")
                    self.assertEqual(result.getResultOrThrowable(), 42)
                    original.assert_called_once_with([1])
                expected = ["low-before", "after"] if phase == "before" else [("last-after", 42)]
                self.assertEqual(seen, expected)

    def test_replacement_system_exit_is_contained_without_running_the_original(self):
        scope = self.load("replacement_exit")

        class ExitingReplacement(MethodReplacement):
            def replace_hooked_method(self, param):
                raise SystemExit("Authored replacement exit")

        with bridge.runtime.context(scope):
            points._install(scope.instance, [self.target], ExitingReplacement(), None, None, None, None, None)
            original = mock.Mock(return_value=42)
            try:
                result = points.fire(self.target, None, [1], original=original)
            except SystemExit:
                self.fail("A replacement's SystemExit escaped the hook failure boundary")
            self.assertIsNone(result.getResultOrThrowable())
            original.assert_not_called()


class ContractOverloadEdgeCases(HostCase):
    def setUp(self):
        super().setUp()

        class Facade(java_lang.Object):
            def run(self, *arguments):
                return len(arguments)

        self.scope = self.load("contract_overloads")
        self.mirror = java_lang.Class._of(Facade)
        name = java_lang.java_name(Facade)
        point = points.HookPoint("test.contract.overloads", None)
        self.integer = points.Target(name, "run", ("int",), "int", point,
                                     contract=points.Contract(writable=(0,)))
        self.string = points.Target(name, "run", ("java.lang.String",), "int", point,
                                    contract=points.Contract(result=True, after=False))
        mapping = mock.patch.dict(points.TARGETS, {(name, "run"): (self.integer, self.string)})
        mapping.start()
        self.addCleanup(mapping.stop)

    def test_exact_method_keeps_phase_and_argument_contracts_separate(self):
        seen = []

        def integer_before(param):
            seen.append("integer-before")
            param.args[0] += 1

        with bridge.runtime.context(self.scope):
            integer = self.mirror.getDeclaredMethod("run", java_lang.Integer.TYPE)
            string = self.mirror.getDeclaredMethod("run", java_lang.String)
            first = self.scope.instance.hook_method(integer, before=integer_before,
                                                    after=lambda param: seen.append(("integer-after", param.getResult())))
            self.scope.instance.hook_method(string, before=lambda param: param.setResult(77))
            self.assertEqual(points.fire(self.integer, None, [7], original=lambda args: args[0] * 2).getResultOrThrowable(), 16)
            self.assertEqual(seen, ["integer-before", ("integer-after", 16)])
            seen.clear()
            first.unhook()
            self.assertEqual(points.fire(self.integer, None, [7], original=lambda args: args[0]).getResultOrThrowable(), 7)
            self.assertEqual(seen, [])
            original = mock.Mock(return_value=23)
            self.assertEqual(points.fire(self.string, None, ["seven"], original=original).getResultOrThrowable(), 77)
            original.assert_not_called()

    def test_rejected_phase_for_one_overload_leaves_its_sibling_hook_untouched(self):
        seen = []
        with bridge.runtime.context(self.scope):
            integer = self.mirror.getDeclaredMethod("run", "int")
            string = self.mirror.getDeclaredMethod("run", "java.lang.String")
            self.scope.instance.hook_method(integer, before=lambda param: seen.append("integer"))
            with self.assertRaises(bridge.UnsupportedAPI):
                self.scope.instance.hook_method(string, after=lambda param: seen.append("rejected"))
            self.assertEqual(points.fire(self.integer, None, [7], original=lambda args: 17).getResultOrThrowable(), 17)
            self.assertEqual(points.fire(self.string, None, ["seven"], original=lambda args: 23).getResultOrThrowable(), 23)
        self.assertEqual(seen, ["integer"])
