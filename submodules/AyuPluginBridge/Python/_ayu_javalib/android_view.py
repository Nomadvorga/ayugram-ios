"""``android.view.WindowManager`` and its ``LayoutParams`` (the constants and the value holder) and ``MotionEvent``.

Only the data side is here: the windows themselves (a dialog's, the activity's, the window
service) are in ``android_window``. A ``MotionEvent`` is what the host reports for one touch of a
view with an ``OnTouchListener``; every reading of it is local.
"""
from __future__ import annotations

from . import java_lang as _l
from .java_lang import Object

_OPAQUE = -1  # PixelFormat.OPAQUE


class LayoutParams(Object):
    FILL_PARENT = MATCH_PARENT = -1
    WRAP_CONTENT = -2

    FIRST_APPLICATION_WINDOW = TYPE_BASE_APPLICATION = 1
    TYPE_APPLICATION, TYPE_APPLICATION_STARTING, TYPE_DRAWN_APPLICATION, LAST_APPLICATION_WINDOW = 2, 3, 4, 99
    FIRST_SUB_WINDOW = TYPE_APPLICATION_PANEL = 1000
    TYPE_APPLICATION_MEDIA, TYPE_APPLICATION_SUB_PANEL, TYPE_APPLICATION_ATTACHED_DIALOG = 1001, 1002, 1003
    LAST_SUB_WINDOW = 1999
    FIRST_SYSTEM_WINDOW = TYPE_STATUS_BAR = 2000
    TYPE_SEARCH_BAR, TYPE_PHONE, TYPE_SYSTEM_ALERT, TYPE_KEYGUARD, TYPE_TOAST = 2001, 2002, 2003, 2004, 2005
    TYPE_SYSTEM_OVERLAY, TYPE_PRIORITY_PHONE, TYPE_SYSTEM_DIALOG, TYPE_KEYGUARD_DIALOG = 2006, 2007, 2008, 2009
    TYPE_SYSTEM_ERROR, TYPE_INPUT_METHOD, TYPE_INPUT_METHOD_DIALOG, TYPE_WALLPAPER = 2010, 2011, 2012, 2013
    TYPE_STATUS_BAR_PANEL, TYPE_PRIVATE_PRESENTATION, TYPE_ACCESSIBILITY_OVERLAY = 2014, 2030, 2032
    TYPE_APPLICATION_OVERLAY, LAST_SYSTEM_WINDOW = 2038, 2999

    FLAG_ALLOW_LOCK_WHILE_SCREEN_ON, FLAG_DIM_BEHIND, FLAG_BLUR_BEHIND, FLAG_NOT_FOCUSABLE = 0x1, 0x2, 0x4, 0x8
    FLAG_NOT_TOUCHABLE, FLAG_NOT_TOUCH_MODAL, FLAG_TOUCHABLE_WHEN_WAKING, FLAG_KEEP_SCREEN_ON = 0x10, 0x20, 0x40, 0x80
    FLAG_LAYOUT_IN_SCREEN, FLAG_LAYOUT_NO_LIMITS, FLAG_FULLSCREEN, FLAG_FORCE_NOT_FULLSCREEN = 0x100, 0x200, 0x400, 0x800
    FLAG_DITHER, FLAG_SECURE, FLAG_SCALED, FLAG_IGNORE_CHEEK_PRESSES = 0x1000, 0x2000, 0x4000, 0x8000
    FLAG_LAYOUT_INSET_DECOR, FLAG_ALT_FOCUSABLE_IM, FLAG_WATCH_OUTSIDE_TOUCH = 0x10000, 0x20000, 0x40000
    FLAG_SHOW_WHEN_LOCKED, FLAG_SHOW_WALLPAPER, FLAG_TURN_SCREEN_ON = 0x80000, 0x100000, 0x200000
    FLAG_DISMISS_KEYGUARD, FLAG_SPLIT_TOUCH, FLAG_HARDWARE_ACCELERATED = 0x400000, 0x800000, 0x1000000
    FLAG_LAYOUT_IN_OVERSCAN, FLAG_TRANSLUCENT_STATUS, FLAG_TRANSLUCENT_NAVIGATION = 0x2000000, 0x4000000, 0x8000000
    FLAG_LOCAL_FOCUS_MODE, FLAG_LAYOUT_ATTACHED_IN_DECOR = 0x10000000, 0x40000000
    FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS = -0x80000000  # a Java int

    SOFT_INPUT_MASK_STATE, SOFT_INPUT_STATE_UNSPECIFIED, SOFT_INPUT_STATE_UNCHANGED = 0x0f, 0, 1
    SOFT_INPUT_STATE_HIDDEN, SOFT_INPUT_STATE_ALWAYS_HIDDEN = 2, 3
    SOFT_INPUT_STATE_VISIBLE, SOFT_INPUT_STATE_ALWAYS_VISIBLE = 4, 5
    SOFT_INPUT_MASK_ADJUST, SOFT_INPUT_ADJUST_UNSPECIFIED, SOFT_INPUT_ADJUST_RESIZE = 0xf0, 0x00, 0x10
    SOFT_INPUT_ADJUST_PAN, SOFT_INPUT_ADJUST_NOTHING, SOFT_INPUT_IS_FORWARD_NAVIGATION = 0x20, 0x30, 0x100

    LAYOUT_IN_DISPLAY_CUTOUT_MODE_DEFAULT, LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES = 0, 1
    LAYOUT_IN_DISPLAY_CUTOUT_MODE_NEVER, LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS = 2, 3
    BRIGHTNESS_OVERRIDE_NONE, BRIGHTNESS_OVERRIDE_OFF, BRIGHTNESS_OVERRIDE_FULL = -1.0, 0.0, 1.0
    ROTATION_ANIMATION_ROTATE, ROTATION_ANIMATION_CROSSFADE = 0, 1
    ROTATION_ANIMATION_JUMPCUT, ROTATION_ANIMATION_SEAMLESS = 2, 3

    LAYOUT_CHANGED, TYPE_CHANGED, FLAGS_CHANGED, FORMAT_CHANGED, ANIMATION_CHANGED = 0x1, 0x2, 0x4, 0x8, 0x10
    DIM_AMOUNT_CHANGED, TITLE_CHANGED, ALPHA_CHANGED, MEMORY_TYPE_CHANGED = 0x20, 0x40, 0x80, 0x100
    SOFT_INPUT_MODE_CHANGED, SCREEN_ORIENTATION_CHANGED = 0x200, 0x400
    SCREEN_BRIGHTNESS_CHANGED, ROTATION_ANIMATION_CHANGED = 0x800, 0x1000

    def __init__(self, *args):
        args = tuple(map(_l.unbox, args))
        if len(args) not in (0, 1, 2, 3, 5, 7) or not all(type(arg) is int for arg in args):
            raise TypeError("No WindowManager.LayoutParams constructor takes these arguments")
        self.width = self.height = self.MATCH_PARENT
        self.x = self.y = 0
        self.type, self.flags, self.format = self.TYPE_APPLICATION, 0, _OPAQUE
        if len(args) == 7:
            self.width, self.height, self.x, self.y = args[:4]
            args = args[4:]
        elif len(args) == 5:
            self.width, self.height = args[:2]
            args = args[2:]
        for name, value in zip(("type", "flags", "format"), args):
            setattr(self, name, value)
        self.horizontalWeight = self.verticalWeight = 0.0
        self.horizontalMargin = self.verticalMargin = 0.0
        self.softInputMode = self.gravity = self.windowAnimations = 0
        self.alpha = self.dimAmount = 1.0
        self.screenBrightness = self.buttonBrightness = self.BRIGHTNESS_OVERRIDE_NONE
        self.rotationAnimation = self.ROTATION_ANIMATION_ROTATE
        self.layoutInDisplayCutoutMode = self.LAYOUT_IN_DISPLAY_CUTOUT_MODE_DEFAULT
        self.screenOrientation = -1  # ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        self.preferredRefreshRate = 0.0
        self.preferredDisplayModeId = 0
        self.token = self.packageName = None
        self._title = ""

    def setTitle(self, title):
        self._title = "" if title is None else title

    def getTitle(self):
        return self._title


class WindowManager(Object):
    """The interface, for its nested ``LayoutParams``; its only instance is the window service."""
    LayoutParams = LayoutParams

    def __init__(self, *args):
        raise _l.unsupported("android.view.WindowManager is an interface; use Context.getSystemService(Context.WINDOW_SERVICE)")


class MotionEvent(Object):
    """One touch sample of a single pointer, as the host reported it.

    Coordinates are in the unit of ``View.getX``/``getLocationOnScreen``; times are milliseconds of
    ``SystemClock.uptimeMillis()``. The host tracks one finger per view, so there is one pointer
    (index 0, id 0) and no history: samples between two deliveries are dropped, not batched.
    """
    __ayu_overrides_host__ = True  # the Swift adapter is a four-getter snapshot the host neither takes nor returns

    ACTION_DOWN, ACTION_UP, ACTION_MOVE, ACTION_CANCEL, ACTION_OUTSIDE = 0, 1, 2, 3, 4
    ACTION_POINTER_DOWN, ACTION_POINTER_UP, ACTION_HOVER_MOVE, ACTION_SCROLL = 5, 6, 7, 8
    ACTION_HOVER_ENTER, ACTION_HOVER_EXIT, ACTION_BUTTON_PRESS, ACTION_BUTTON_RELEASE = 9, 10, 11, 12
    ACTION_MASK, ACTION_POINTER_INDEX_MASK, ACTION_POINTER_INDEX_SHIFT = 0xFF, 0xFF00, 8
    ACTION_POINTER_1_DOWN, ACTION_POINTER_2_DOWN, ACTION_POINTER_3_DOWN = 0x0005, 0x0105, 0x0205
    ACTION_POINTER_1_UP, ACTION_POINTER_2_UP, ACTION_POINTER_3_UP = 0x0006, 0x0106, 0x0206
    ACTION_POINTER_ID_MASK, ACTION_POINTER_ID_SHIFT = 0xFF00, 8
    INVALID_POINTER_ID = -1
    TOOL_TYPE_UNKNOWN, TOOL_TYPE_FINGER, TOOL_TYPE_STYLUS, TOOL_TYPE_MOUSE, TOOL_TYPE_ERASER = 0, 1, 2, 3, 4
    EDGE_TOP, EDGE_BOTTOM, EDGE_LEFT, EDGE_RIGHT = 1, 2, 4, 8
    BUTTON_PRIMARY, BUTTON_SECONDARY, BUTTON_TERTIARY = 1, 2, 4
    AXIS_X, AXIS_Y, AXIS_PRESSURE, AXIS_SIZE = 0, 1, 2, 3
    FLAG_WINDOW_IS_OBSCURED = 0x1

    def __init__(self, *args):
        raise _l.unsupported("android.view.MotionEvent has no public constructor; use MotionEvent.obtain")

    @classmethod
    def _make(cls, down_time, event_time, action, x, y, raw_x, raw_y, tool=1):
        event = object.__new__(cls)
        event._down_time, event._event_time, event._action = int(down_time), int(event_time), int(action)
        event._x, event._y, event._raw_x, event._raw_y = float(x), float(y), float(raw_x), float(raw_y)
        event._tool = int(tool)
        return event

    @classmethod
    def _from_wire(cls, fields):
        """The event of a host ``$motion_event`` value; anything else is a protocol violation."""
        from ayu_bridge import ProtocolError
        keys = {"action": int, "x": (int, float), "y": (int, float), "raw_x": (int, float), "raw_y": (int, float),
                "time": int, "down_time": int, "tool": int}
        if (not isinstance(fields, dict) or set(fields) != set(keys)
                or any(type(fields[key]) is bool or not isinstance(fields[key], kind) for key, kind in keys.items())):
            raise ProtocolError("Malformed touch event")
        return cls._make(fields["down_time"], fields["time"], fields["action"], fields["x"], fields["y"],
                         fields["raw_x"], fields["raw_y"], fields["tool"])

    @classmethod
    def obtain(cls, *args):
        """``obtain(MotionEvent)`` and ``obtain(downTime, eventTime, action, x, y, metaState)``."""
        if len(args) == 1 and isinstance(args[0], MotionEvent):
            other = args[0]
            return cls._make(other._down_time, other._event_time, other._action, other._x, other._y,
                             other._raw_x, other._raw_y, other._tool)
        args = tuple(map(_l.unbox, args))
        if (len(args) == 6 and all(type(arg) is int for arg in args[:3] + args[5:])
                and all(type(arg) in (int, float) for arg in args[3:5])):
            # An event made here is in no window: its raw position is its position.
            return cls._make(args[0], args[1], args[2], args[3], args[4], args[3], args[4])
        raise TypeError("No MotionEvent.obtain overload takes these arguments")

    @classmethod
    def obtainNoHistory(cls, other):
        return cls.obtain(other)

    def recycle(self):
        return None

    def getAction(self):
        return self._action

    def getActionMasked(self):
        return self._action & self.ACTION_MASK

    def getActionIndex(self):
        return (self._action & self.ACTION_POINTER_INDEX_MASK) >> self.ACTION_POINTER_INDEX_SHIFT

    def setAction(self, action):
        self._action = int(action)

    def _pointer(self, index):
        index = tuple(map(_l.unbox, index))
        if index and (len(index) != 1 or type(index[0]) is not int):
            raise TypeError("A pointer index is an int")
        if index and index[0] != 0:
            raise _l.IllegalArgumentException("pointerIndex out of range")

    def getX(self, *index):
        self._pointer(index)
        return self._x

    def getY(self, *index):
        self._pointer(index)
        return self._y

    def getRawX(self, *index):
        self._pointer(index)
        return self._raw_x

    def getRawY(self, *index):
        self._pointer(index)
        return self._raw_y

    def setLocation(self, x, y):
        self.offsetLocation(float(x) - self._x, float(y) - self._y)

    def offsetLocation(self, dx, dy):
        self._x, self._y = self._x + float(dx), self._y + float(dy)

    def getPointerCount(self):
        return 1

    def getPointerId(self, index):
        self._pointer((index,))
        return 0

    def findPointerIndex(self, pointer_id):
        return 0 if pointer_id == 0 else -1

    def getToolType(self, index):
        self._pointer((index,))
        return self._tool

    def getEventTime(self):
        return self._event_time

    def getDownTime(self):
        return self._down_time

    def getHistorySize(self):
        return 0

    def getMetaState(self):
        return 0

    def getEdgeFlags(self):
        return 0

    def getButtonState(self):
        return 0

    def toString(self):
        return (f"MotionEvent {{ action={self._action}, x[0]={self._x}, y[0]={self._y}, "
                f"eventTime={self._event_time}, downTime={self._down_time} }}")


def static_window_services(tree, calls=None):
    """Where a source asks for a system service nothing provides (the window service among them), sorted.

    Found from the AST alone: ``getSystemService`` given a literal name or ``<anything>.<NAME>_SERVICE``
    that is not one of ``android_compose.PROVIDED_SERVICES``, and ``getWindowManager()``. A service
    named at run time, or asked for by its class, is not seen.
    """
    import ast
    from .android_compose import PROVIDED_SERVICES, SERVICE_NAMES
    found = set()
    if calls is None:
        calls = [node for node in ast.walk(tree) if isinstance(node, ast.Call)]
    for node in calls:
        function = node.func
        name = function.attr if isinstance(function, ast.Attribute) else function.id if isinstance(function, ast.Name) else ""
        if name == "getWindowManager":
            found.add("getWindowManager()")
        elif name == "getSystemService" and node.args:
            argument = node.args[-1]
            constant = getattr(argument, "attr", None) or getattr(argument, "id", None) or ""
            if isinstance(argument, ast.Constant) and isinstance(argument.value, str):
                service = argument.value
            elif constant.endswith("_SERVICE"):
                service = SERVICE_NAMES.get(constant, constant[:-len("_SERVICE")].lower())
            else:
                continue
            if service not in PROVIDED_SERVICES:
                found.add(f"getSystemService({service[:64]})")
    # What the source does with a window, its decor view or one of these services that nothing provides.
    from .android_window import static_window_uses
    found.update(static_window_uses(tree))
    # Web view calls the host refuses when they run (a file switch turned on, a URL scheme never loaded).
    from .android_webkit import static_web_uses
    found.update(static_web_uses(tree, calls))
    return sorted(found)


CLASSES = _l.register({
    "android.view.WindowManager": WindowManager,
    "android.view.WindowManager$LayoutParams": LayoutParams,
    "android.view.MotionEvent": MotionEvent,
})
