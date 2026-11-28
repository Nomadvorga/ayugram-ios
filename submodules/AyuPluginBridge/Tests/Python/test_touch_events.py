"""Touch delivery on the SDK side: the local ``MotionEvent``, the ``$motion_event`` wire value and ``int[]`` out arguments.

The host is synthetic and plugin sources are test-authored.
"""
from __future__ import annotations

import unittest

from pymembers_fixtures import HostCase, entry
import ayu_bridge as bridge
import java
import _ayu_javalib as javalib
from _ayu_javalib import android_view

VIEW = "android.widget.FrameLayout"
EVENT = "android.view.MotionEvent"
WIRE = {"action": 2, "x": 8.5, "y": 6, "raw_x": 20.5, "raw_y": 40, "time": 12_500, "down_time": 12_345, "tool": 1}


class MotionEventTests(HostCase):
    def test_a_host_touch_is_a_local_event_read_without_the_host(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            event = bridge.runtime.decode([{"$motion_event": dict(WIRE)}])[0]
            MotionEvent = java.jclass(EVENT)
            self.assertIs(MotionEvent, android_view.MotionEvent)
            self.assertIsInstance(event, MotionEvent)
            self.assertEqual((event.getAction(), event.getActionMasked(), event.getActionIndex()), (2, 2, 0))
            self.assertEqual(event.getAction() & MotionEvent.ACTION_MASK, MotionEvent.ACTION_MOVE)
            # Java floats: a whole coordinate is still a float.
            readings = [event.getX(), event.getY(), event.getRawX(), event.getRawY(), event.getX(0), event.getRawY(0)]
            self.assertEqual(readings, [8.5, 6.0, 20.5, 40.0, 8.5, 40.0])
            self.assertTrue(all(type(value) is float for value in readings))
            self.assertEqual((event.getEventTime(), event.getDownTime()), (12_500, 12_345))
            self.assertEqual((event.getPointerCount(), event.getPointerId(0), event.findPointerIndex(0), event.findPointerIndex(3)),
                             (1, 0, 0, -1))
            self.assertEqual((event.getToolType(0), event.getHistorySize(), event.getMetaState()),
                             (MotionEvent.TOOL_TYPE_FINGER, 0, 0))
            with self.assertRaises(ValueError):
                event.getX(1)
            self.assertEqual(self.host.requests, [item for item in self.host.requests if not item["operation"].startswith("java.")])

    def test_constants_are_androids(self):
        event = android_view.MotionEvent
        self.assertEqual([event.ACTION_DOWN, event.ACTION_UP, event.ACTION_MOVE, event.ACTION_CANCEL, event.ACTION_OUTSIDE,
                          event.ACTION_POINTER_DOWN, event.ACTION_POINTER_UP], [0, 1, 2, 3, 4, 5, 6])
        self.assertEqual((event.ACTION_MASK, event.ACTION_POINTER_INDEX_MASK, event.ACTION_POINTER_INDEX_SHIFT), (255, 65280, 8))
        self.assertEqual((event.TOOL_TYPE_FINGER, event.TOOL_TYPE_STYLUS, event.TOOL_TYPE_MOUSE, event.INVALID_POINTER_ID), (1, 2, 3, -1))
        self.assertTrue(javalib.overrides_host(event))

    def test_copies_and_moves_like_android(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            MotionEvent = java.jclass(EVENT)
            event = bridge.runtime.decode({"$motion_event": dict(WIRE)})
            copy = MotionEvent.obtain(event)
            copy.offsetLocation(1.5, -2)
            copy.setAction(MotionEvent.ACTION_CANCEL)
            # The view position moves, the screen position does not, and the original is untouched.
            self.assertEqual((copy.getX(), copy.getY(), copy.getRawX(), copy.getRawY(), copy.getAction()), (10.0, 4.0, 20.5, 40.0, 3))
            self.assertEqual((event.getX(), event.getAction()), (8.5, 2))
            copy.setLocation(0, 0)
            self.assertEqual((copy.getX(), copy.getY()), (0.0, 0.0))
            self.assertIsNone(copy.recycle())
            made = MotionEvent.obtain(100, 140, MotionEvent.ACTION_DOWN, 3, 4.5, 0)
            self.assertEqual((made.getDownTime(), made.getEventTime(), made.getAction(), made.getX(), made.getRawY()), (100, 140, 0, 3.0, 4.5))
            with self.assertRaises(TypeError):
                MotionEvent.obtain(1, 2)
            with self.assertRaises(bridge.UnsupportedAPI):
                MotionEvent()
            # A local value cannot be handed to the host.
            with self.assertRaises(bridge.UnsupportedAPI):
                bridge.runtime.encode([event])

    def test_a_malformed_touch_is_a_protocol_error(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            for broken in ({"$motion_event": dict(WIRE), "extra": 1}, {"$motion_event": {**WIRE, "x": "8"}},
                           {"$motion_event": {key: value for key, value in WIRE.items() if key != "tool"}},
                           {"$motion_event": {**WIRE, "action": True}}, {"$motion_event": None}):
                with self.subTest(broken=broken), self.assertRaises(bridge.ProtocolError):
                    bridge.runtime.decode(broken)

    def test_preflight_knows_the_event_members_and_refuses_an_unknown_one(self):
        imports = "from android.view import MotionEvent\n"
        body = ("    def touched(self, view, event):\n"
                "        return event.getAction() & MotionEvent.ACTION_MASK == MotionEvent.ACTION_DOWN, event.getRawX(), event.getRawY()\n")
        self.assertEqual(self.blockers(imports, body), [])
        self.assertEqual(self.blockers(imports, "    FLAG = MotionEvent.NO_SUCH_CONSTANT\n", "MEMBER"), [EVENT + ".NO_SUCH_CONSTANT"])


class OutArrayTests(HostCase):
    def setUp(self):
        HostCase.setUp(self)
        self.asked = []

        def locate(target, args):
            self.asked.append(args[0])
            # The host answers a Python sequence with the array it filled, and a Java array with null.
            return [5, 7] + args[0][2:] if isinstance(args[0], list) else None

        self.declare(VIEW, {"getLocationOnScreen": locate, "getLocationInWindow": locate, "getWidth": lambda target, args: 3})

    def test_a_list_is_filled_as_chaquopy_fills_it(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            view = self.reference(VIEW, "view")
            for method in ("getLocationOnScreen", "getLocationInWindow"):
                with self.subTest(method):
                    location = [0, 0]
                    self.assertIsNone(getattr(view, method)(location))
                    self.assertEqual(location, [5, 7])
            longer = [1, 2, 3]
            view.getLocationOnScreen(longer)
            self.assertEqual(longer, [5, 7, 3])
            # A tuple cannot be written to; the call still succeeds, as on Android.
            fixed = (0, 0)
            self.assertIsNone(view.getLocationOnScreen(fixed))
            self.assertEqual(fixed, (0, 0))
            self.assertEqual(self.asked[-1], [0, 0])
            # Any other method's result is untouched.
            self.assertEqual(view.getWidth(), 3)


class DeclaredMethodTests(HostCase):
    def test_a_method_the_member_table_lists_costs_one_host_call(self):
        self.declare(VIEW, {"getWidth": lambda target, args: 3, "getTag": lambda target, args: 4, "density": 2.5},
                     entry(methods=["getWidth"], fields=["density"]))
        scope = self.load()
        with bridge.runtime.context(scope):
            view = self.reference(VIEW, "view")
            self.assertEqual([view.getWidth(), view.getWidth()], [3, 3])
            self.assertEqual((self.host_requests(), self.host_requests("java.invoke")), ([], [(VIEW, "getWidth")] * 2))
            # A member the table does not list as a method is still asked for: a field, an unlisted name.
            self.assertEqual((view.density, view.getTag()), (2.5, 4))
            self.assertEqual(self.host_requests(), [(VIEW, "density"), (VIEW, "getTag")])
            self.assertFalse(hasattr(view, "getMissing"))


if __name__ == "__main__":
    unittest.main()
