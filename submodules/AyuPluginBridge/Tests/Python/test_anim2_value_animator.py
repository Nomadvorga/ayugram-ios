"""``ValueAnimator.ofFloat`` and its update listener: a Python-local float animator on a Handler, with a fake host."""
from __future__ import annotations

import time
import types
import unittest
from unittest.mock import patch

import test_threads_model as model
import ayu_bridge as bridge
from _ayu_javalib import concurrency as jc

IMPORTS = ("from java import dynamic_proxy\n"
           "from android.animation import ValueAnimator\n")
BODY = '''
    def on_plugin_load(self):
        self.seen = []
        plugin = self

        class Tick(dynamic_proxy(ValueAnimator.AnimatorUpdateListener)):
            def onAnimationUpdate(self, animation):
                plugin.seen.append(round(float(animation.getAnimatedValue()), 4))

        self.Tick = Tick
        self.animator = ValueAnimator.ofFloat(0.0, 10.0)
        self.animator.setDuration(100)
        self.animator.setInterpolator(None)
        self.animator.addUpdateListener(Tick())
'''


class ValueAnimatorTests(model.ThreadCase):
    IMPORTS = IMPORTS

    def setUp(self):
        super().setUp()
        self.host.capabilities["classes"].append("android.animation.ValueAnimator")
        self.clock = [50.0]
        shim = types.SimpleNamespace(monotonic=lambda: self.clock[0], time=time.time, sleep=time.sleep,
                                     process_time=time.process_time)
        patcher = patch.object(jc, "time", shim)
        patcher.start()
        self.addCleanup(patcher.stop)

    def frame(self, seconds):
        self.clock[0] += seconds
        return self.host.run_due()

    def test_frames_reach_the_listener_until_the_duration_ends(self):
        scope = self.load(BODY)
        plugin = scope.instance
        animator = plugin.animator
        self.assertIsNone(animator.getAnimatedValue())
        self.enter(scope, animator.start)
        self.assertTrue(animator.isRunning())
        self.assertEqual(plugin.seen, [0.0])
        self.assertEqual([args["delay_ms"] for _, args in self.host.scheduled("main")], [16])
        self.assertEqual(self.frame(0.025), 1)
        self.assertEqual(self.frame(0.025), 1)
        self.assertEqual(self.frame(0.2), 1)
        self.assertEqual(plugin.seen, [0.0, 2.5, 5.0, 10.0])
        self.assertFalse(animator.isRunning())
        self.assertEqual(self.host.scheduled("main"), [])
        self.assertEqual(animator.getAnimatedFraction(), 1.0)

    def test_cancel_stops_and_end_jumps_to_the_last_value(self):
        scope = self.load(BODY)
        plugin = scope.instance
        self.enter(scope, plugin.animator.start)
        self.enter(scope, plugin.animator.cancel)
        self.assertEqual(self.host.scheduled("main"), [])
        self.assertEqual(plugin.seen, [0.0])
        self.enter(scope, plugin.animator.start)
        self.enter(scope, plugin.animator.end)
        self.assertEqual(plugin.seen, [0.0, 0.0, 10.0])
        self.assertEqual(self.host.scheduled("main"), [])

    def test_keyframes_default_interpolator_and_refusals(self):
        scope = self.load(BODY)

        def build():
            from android.animation import ValueAnimator
            return ValueAnimator.ofFloat(0.0, 4.0, 0.0), ValueAnimator.ofFloat(7), ValueAnimator

        keyed, single, facade = self.enter(scope, build)
        self.assertEqual(keyed.getDuration(), 300)
        keyed._apply(0.25)  # AccelerateDecelerate(0.25) = 0.1464..., first of two segments
        self.assertAlmostEqual(keyed.getAnimatedValue(), 4.0 * 2 * 0.14644660940672627)
        keyed.setInterpolator(types.SimpleNamespace(getInterpolation=lambda fraction: 1.25))
        keyed._apply(0.5)
        self.assertAlmostEqual(keyed.getAnimatedValue(), -2.0)  # past 1: the last segment extrapolates
        single._apply(1.0)
        self.assertEqual(single.getAnimatedValue(), 7.0)
        self.assertIs(keyed.setDuration(0), keyed)
        with self.assertRaises(ValueError):
            keyed.setDuration(-1)
        with self.assertRaises(TypeError):
            self.enter(scope, lambda: facade.ofFloat())
        with self.assertRaises(TypeError):
            self.enter(scope, lambda: facade.ofFloat("a", 1.0))
        with self.assertRaises(AttributeError):
            keyed.setInterpolator(object())
        for missing in ("addListener", "pause", "resume", "reverse", "setEvaluator"):
            with self.assertRaises(bridge.UnsupportedAPI, msg=missing):
                getattr(keyed, missing)

    def test_the_member_needs_the_scheduler(self):
        self.assertEqual(jc.HOST_MEMBERS, {"android.animation.ValueAnimator": {
            "ofFloat": jc._animator_of_float, "ofInt": jc._animator_of_int}})
        self.assertEqual(jc._animator_of_float.__ayu_requires__, jc.SCHEDULER)
        self.assertEqual(jc._animator_of_int.__ayu_requires__, jc.SCHEDULER)
        self.assertIs(jc.CLASSES["android.animation.ObjectAnimator"], jc.ObjectAnimator)
        self.assertEqual(jc.ObjectAnimator.__ayu_requires__, jc.SCHEDULER)
        self.assertIs(jc.CLASSES["android.animation.ValueAnimator$AnimatorUpdateListener"], jc.AnimatorUpdateListener)


    def delays(self):
        return [args["delay_ms"] for _, args in self.host.scheduled("main")]

    def test_start_delay_then_reversing_repeats_end_at_the_start_value(self):
        scope = self.load(BODY)
        plugin = scope.instance
        animator = plugin.animator
        animator.setStartDelay(40)
        animator.setRepeatCount(1)
        animator.setRepeatMode(2)
        self.assertEqual((animator.getStartDelay(), animator.getRepeatCount(), animator.getRepeatMode()), (40, 1, 2))
        self.enter(scope, animator.start)
        self.assertEqual((plugin.seen, self.delays()), ([], [40]))  # nothing is set before the delay
        self.assertEqual(self.frame(0.04), 1)
        self.assertEqual((plugin.seen, self.delays()), ([0.0], [16]))
        for advance in (0.05, 0.075, 0.05):  # 0.5 forward, 1.25 -> 0.75 on the way back, 1.75 -> 0.25
            self.assertEqual(self.frame(advance), 1)
        self.assertEqual(plugin.seen, [0.0, 5.0, 7.5, 2.5])
        self.assertEqual(self.frame(0.1), 1)
        self.assertEqual(plugin.seen[-1], 0.0)
        self.assertFalse(animator.isRunning())
        self.assertEqual(self.delays(), [])
        self.enter(scope, animator.end)
        self.assertEqual(plugin.seen[-1], 0.0)
        animator.setStartDelay(-5)
        self.assertEqual(animator.getStartDelay(), 0)

    def test_infinite_restart_repeats_until_cancelled(self):
        scope = self.load(BODY)
        plugin = scope.instance
        animator = plugin.animator
        animator.setRepeatCount(-1)
        self.enter(scope, animator.start)
        self.assertEqual(self.frame(0.0), 1)  # a frame with no time passed does not end it
        for advance in (0.05, 0.1, 10.025):
            self.assertEqual(self.frame(advance), 1)
        self.assertEqual(plugin.seen, [0.0, 0.0, 5.0, 5.0, 7.5])
        self.assertTrue(animator.isRunning())
        self.enter(scope, animator.cancel)
        self.assertEqual(self.delays(), [])
        self.enter(scope, animator.end)
        self.assertEqual(plugin.seen[-1], 10.0)

    def test_of_int_truncates_to_an_int(self):
        scope = self.load(BODY)

        def build():
            from android.animation import ValueAnimator
            return ValueAnimator.ofInt(0, 255), ValueAnimator.ofInt(9), ValueAnimator

        ranged, single, facade = self.enter(scope, build)
        ranged.setInterpolator(None)
        ranged._apply(0.5)
        self.assertEqual((ranged.getAnimatedValue(), type(ranged.getAnimatedValue())), (127, int))
        single._apply(1.0)
        self.assertEqual(single.getAnimatedValue(), 9)
        with self.assertRaises(TypeError):
            self.enter(scope, lambda: facade.ofInt(0.5, 1))

    def test_object_animator_sets_the_property_each_frame(self):
        scope = self.load(BODY)

        class Target:
            def __init__(self):
                self.alpha, self.calls = 0.8, []

            def setAlpha(self, value):
                self.alpha = value
                self.calls.append(round(value, 4))

            def getAlpha(self):
                return self.alpha

        def build(*arguments):
            from android.animation import ObjectAnimator
            return ObjectAnimator.ofFloat(*arguments)

        target = Target()
        animator = self.enter(scope, build, target, "alpha", 0.0, 1.0)
        animator.setDuration(100)
        animator.setInterpolator(None)
        self.enter(scope, animator.start)
        self.assertEqual(self.frame(0.05), 1)
        self.assertEqual(self.frame(0.06), 1)
        self.assertEqual(target.calls, [0.0, 0.5, 1.0])
        self.assertEqual(self.delays(), [])
        target.calls.clear()
        target.alpha = 0.8
        current = self.enter(scope, build, target, "alpha", 0.2)  # one value: from the current alpha
        current.setDuration(100)
        current.setInterpolator(None)
        target.alpha = 0.6  # read when the animation begins, not when it is built
        self.enter(scope, current.start)
        self.assertEqual(self.frame(0.05), 1)
        self.assertEqual(target.calls, [0.6, 0.4])
        self.enter(scope, current.cancel)
        with self.assertRaises(bridge.UnsupportedAPI):
            self.enter(scope, build, target, "elevation", 1.0)
        with self.assertRaises(AttributeError):  # no setScaleX on the target: refused when built
            self.enter(scope, build, target, "scaleX", 1.0, 2.0)
        with self.assertRaises(TypeError):
            self.enter(scope, build, None, "alpha", 1.0)
        with self.assertRaises(TypeError):
            self.enter(scope, build, target, "alpha")
        for missing in ("ofInt", "ofArgb", "ofObject"):
            with self.assertRaises(bridge.UnsupportedAPI, msg=missing):
                getattr(jc.ObjectAnimator, missing)


    def test_path_interpolator_is_a_cubic_bezier_solved_for_x(self):
        scope = self.load(BODY)

        def build():
            from android.animation import ValueAnimator
            from android.view.animation import PathInterpolator
            return PathInterpolator, PathInterpolator(0.4, 0.0, 0.2, 1.0), ValueAnimator.ofFloat(0.0, 100.0)

        cls, standard, animator = self.enter(scope, build)
        self.assertIs(cls, jc.CLASSES["android.view.animation.PathInterpolator"])
        self.assertEqual((standard.getInterpolation(0.0), standard.getInterpolation(1.0)), (0.0, 1.0))
        self.assertEqual((standard.getInterpolation(-1), standard.getInterpolation(2)), (0.0, 1.0))
        # x(t) = 0.5 at t = 0.693..., where y = 3(1-t)t^2 + t^3 = 0.7756 (worked by hand)
        self.assertAlmostEqual(standard.getInterpolation(0.5), 0.7756, places=3)
        values = [standard.getInterpolation(step / 20) for step in range(21)]
        self.assertEqual(values, sorted(values))
        linear = cls(0.25, 0.25, 0.75, 0.75)
        for step in range(11):
            self.assertAlmostEqual(linear.getInterpolation(step / 10), step / 10, places=9)
        self.assertAlmostEqual(cls(0.3, 1.6, 0.6, 1.0).getInterpolation(0.5), 1.108, places=3)  # y may overshoot
        animator.setInterpolator(standard)
        animator._apply(0.5)
        self.assertAlmostEqual(animator.getAnimatedValue(), 77.56, places=1)
        with self.assertRaises(ValueError):
            cls(1.5, 0.0, 0.2, 1.0)
        for arguments in ((), (0.5, 0.5), (object(),), (0.1, 0.2, 0.3, "x")):
            with self.assertRaises(bridge.UnsupportedAPI, msg=arguments):
                cls(*arguments)
        with self.assertRaises(bridge.UnsupportedAPI):
            standard.getPath


    def test_property_values_holders_set_every_property_each_frame(self):
        scope = self.load(BODY)

        class Target:
            def __init__(self):
                self.x, self.y, self.calls = 1.0, 3.0, []

            def setScaleX(self, value):
                self.calls.append(("x", round(value, 4)))

            def setScaleY(self, value):
                self.calls.append(("y", round(value, 4)))

            def getScaleY(self):
                return self.y

        def build(target):
            from android.animation import ObjectAnimator, PropertyValuesHolder
            holders = [PropertyValuesHolder.ofFloat("scaleX", 1.0, 2.0), PropertyValuesHolder.ofFloat("scaleY", 5.0)]
            return ObjectAnimator.ofPropertyValuesHolder(target, holders), PropertyValuesHolder, ObjectAnimator

        target = Target()
        animator, holder, facade = self.enter(scope, build, target)
        self.assertIs(holder, jc.CLASSES["android.animation.PropertyValuesHolder"])
        animator.setDuration(100)
        animator.setInterpolator(None)
        self.enter(scope, animator.start)
        self.assertEqual(self.frame(0.05), 1)
        self.assertEqual(target.calls, [("x", 1.0), ("y", 3.0), ("x", 1.5), ("y", 4.0)])
        self.assertAlmostEqual(animator.getAnimatedValue(), 1.5)
        self.enter(scope, animator.cancel)
        self.assertEqual(holder.ofFloat("alpha", 0.0, 1.0).getPropertyName(), "alpha")
        with self.assertRaises(bridge.UnsupportedAPI):
            holder.ofFloat("elevation", 1.0)
        with self.assertRaises(bridge.UnsupportedAPI):
            holder.ofInt
        with self.assertRaises(TypeError):
            facade.ofPropertyValuesHolder(target)
        with self.assertRaises(TypeError):
            facade.ofPropertyValuesHolder(target, "scaleX")
        with self.assertRaises(AttributeError):  # the target has no setAlpha
            facade.ofPropertyValuesHolder(target, holder.ofFloat("alpha", 0.0, 1.0))


if __name__ == "__main__":
    unittest.main()
