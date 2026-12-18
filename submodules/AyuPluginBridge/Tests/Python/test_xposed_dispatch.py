"""Xposed chain semantics against authored callbacks and a synthetic host only."""
from unittest import mock

from pymembers_fixtures import HostCase
import _ayu_xposed as points
import ayu_bridge as bridge


class DispatchTests(HostCase):
    def setUp(self):
        super().setUp()
        self.scope = self.load()
        self.target = points.Target("test.Local", "run", ("int",), "int", points.HookPoint("test.local", None))

    def install(self, before=None, after=None, priority=None, target=None):
        return points._install(self.scope.instance, [target or self.target], None, priority, before, after, None, None)[0]

    def test_original_exception_reaches_after_and_can_be_recovered(self):
        failure = ValueError("authored original failure")
        seen = []

        def original(args):
            raise failure

        def after(param):
            seen.append((param.getResult(), param.getThrowable(), param.hasThrowable()))
            param.setResult(42)

        with bridge.runtime.context(self.scope), mock.patch.object(points, "method_of", return_value=None):
            self.install(after=after)
            result = points.fire(self.target, None, [1], original)
            self.assertEqual(result.getResultOrThrowable(), 42)
        self.assertEqual(seen, [(None, failure, True)])

    def test_unhandled_original_exception_is_rethrown_by_caller(self):
        failure = ValueError("authored original failure")
        seen = []

        def original(args):
            raise failure

        with bridge.runtime.context(self.scope), mock.patch.object(points, "method_of", return_value=None):
            self.install(after=lambda param: seen.append(param.getThrowable()))
            param = points.fire(self.target, None, [1], original)
            with self.assertRaises(ValueError) as raised:
                param.getResultOrThrowable()
        self.assertIs(raised.exception, failure)
        self.assertEqual(seen, [failure])

    def test_priority_skip_and_after_phases_use_one_snapshot(self):
        seen = []

        def skip(param):
            seen.append("before-high")
            param.setResult(9)

        with bridge.runtime.context(self.scope), mock.patch.object(points, "method_of", return_value=None):
            self.install(before=lambda param: seen.append("before-low"), after=lambda param: seen.append("after-low"), priority=1)
            self.install(before=skip, after=lambda param: seen.append("after-high"), priority=100)
            original = mock.Mock(return_value=1)
            self.assertEqual(points.fire(self.target, None, [1], original).getResultOrThrowable(), 9)
            original.assert_not_called()
        self.assertEqual(seen, ["before-high", "after-high"])

    def test_failing_before_cannot_leave_an_early_result(self):
        def before(param):
            param.setResult(9)
            raise ValueError("authored callback failure")

        with bridge.runtime.context(self.scope), mock.patch.object(points, "method_of", return_value=None):
            self.install(before=before)
            original = mock.Mock(return_value=42)
            self.assertEqual(points.fire(self.target, None, [1], original).getResultOrThrowable(), 42)
            original.assert_called_once_with([1])

    def test_failing_after_preserves_previous_result_and_exception(self):
        def after(param):
            param.setResult(9)
            raise ValueError("authored callback failure")

        with bridge.runtime.context(self.scope), mock.patch.object(points, "method_of", return_value=None):
            self.install(after=after)
            self.assertEqual(points.fire(self.target, None, [1], lambda args: 42).getResultOrThrowable(), 42)
            failure = RuntimeError("authored original failure")

            def original(args):
                raise failure

            param = points.fire(self.target, None, [1], original)
            self.assertIs(param.getThrowable(), failure)

    def test_unhook_during_before_keeps_after_for_current_call_only(self):
        seen = []

        def before(param):
            seen.append("before")
            handle.unhook()

        with bridge.runtime.context(self.scope), mock.patch.object(points, "method_of", return_value=None):
            handle = self.install(before=before, after=lambda param: seen.append("after"))
            points.fire(self.target, None, [1], lambda args: 1)
            points.fire(self.target, None, [1], lambda args: 1)
        self.assertEqual(seen, ["before", "after"])

    def test_restricted_arguments_reject_unsupported_dynamic_writes(self):
        contract = points.Contract(writable=(1,))
        param = points._ContractParam(None, None, [1, False], contract)
        param.args[1] = True
        self.assertEqual(param.args, [1, True])
        for action in (lambda: param.args.__setitem__(0, 2), lambda: param.args.append(3),
                       lambda: param.args.__setitem__(slice(None), []), lambda: param.args.reverse(),
                       lambda: setattr(param, "args", []), lambda: param.setResult(None),
                       lambda: param.setThrowable(ValueError())):
            with self.subTest(action=action), self.assertRaises(bridge.UnsupportedAPI):
                action()
        self.assertEqual(param.args, [1, True])

    def test_before_only_contract_rejects_after_without_installing_anything(self):
        target = points.Target("test.Local", "beforeOnly", (), "void", self.target.point,
                               contract=points.Contract(after=False))
        with bridge.runtime.context(self.scope), self.assertRaises(bridge.UnsupportedAPI):
            self.install(after=lambda param: None, target=target)
        with bridge.runtime.context(self.scope):
            self.assertEqual(points.hook_count(target), 0)
