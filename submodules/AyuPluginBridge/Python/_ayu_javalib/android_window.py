"""Windows: ``android.app.Dialog``, ``android.view.Window``, the decor views, the window service and ``AudioManager``.

A ``Dialog`` is a window of its own: the host presents its decor view (a ``FrameLayout`` the SDK
makes, holding the content view) in a container it sizes and places by the window's attributes
(``ui.present`` of kind ``dialog``, ``window.dialog.update``). The activity's window is the
application's: a plugin may put its own views over the application's screen (``window.decor``),
keep the screen on and read the window's size, and nothing of the application's own view tree is
reachable through it. The window service adds overlay views with ``WindowManager.LayoutParams``
(``window.overlay.*``) and describes the display (``window.metrics``); overlays stay inside the
application, iOS has no window above other applications.

Every Android flag, attribute and member here is one of three things, and the docstring of the
member says which: real (it changes what is on screen or what is read back), natural (iOS
already behaves so and the plugin cannot observe a difference), or refused with ``UnsupportedAPI``.
"""
from __future__ import annotations

import ast

from . import HostField, requires, returns, with_receiver
from . import java_lang as _l
from .android_graphics import Point
from .android_util import DisplayMetrics
from .android_view import LayoutParams as WindowLayoutParams
from .java_lang import Object

DIALOG_OPERATIONS = ("ui.present", "window.dialog.update")
WINDOW_OPERATIONS = ("window.decor", "window.metrics", "window.keep_screen_on")
OVERLAY_OPERATIONS = ("window.metrics", "window.overlay.add", "window.overlay.update", "window.overlay.remove")
AUDIO_OPERATIONS = ("audio.volume", "audio.focus")

_P = WindowLayoutParams
_MATCH, _WRAP = -1, -2
# View.SYSTEM_UI_FLAG_*
_UI_LOW_PROFILE, _UI_HIDE_NAVIGATION, _UI_FULLSCREEN = 0x1, 0x2, 0x4
_UI_LAYOUT_STABLE, _UI_LAYOUT_HIDE_NAVIGATION, _UI_LAYOUT_FULLSCREEN = 0x100, 0x200, 0x400
_UI_IMMERSIVE, _UI_IMMERSIVE_STICKY, _UI_LIGHT_STATUS_BAR, _UI_LIGHT_NAVIGATION_BAR = 0x800, 0x1000, 0x2000, 0x10
_UI_KNOWN = (_UI_LOW_PROFILE | _UI_HIDE_NAVIGATION | _UI_FULLSCREEN | _UI_LAYOUT_STABLE | _UI_LAYOUT_HIDE_NAVIGATION
             | _UI_LAYOUT_FULLSCREEN | _UI_IMMERSIVE | _UI_IMMERSIVE_STICKY | _UI_LIGHT_STATUS_BAR | _UI_LIGHT_NAVIGATION_BAR)

# Window flags with an effect the host renders.
_REAL_FLAGS = (_P.FLAG_DIM_BEHIND | _P.FLAG_KEEP_SCREEN_ON | _P.FLAG_FULLSCREEN | _P.FLAG_FORCE_NOT_FULLSCREEN
               | _P.FLAG_LAYOUT_IN_SCREEN | _P.FLAG_LAYOUT_NO_LIMITS | _P.FLAG_LAYOUT_INSET_DECOR
               | _P.FLAG_TRANSLUCENT_STATUS | _P.FLAG_TRANSLUCENT_NAVIGATION | _P.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS)
# Flags that describe what an iOS view already is: composited by the GPU, taking several touches, undithered.
_NATURAL_FLAGS = _P.FLAG_HARDWARE_ACCELERATED | _P.FLAG_SPLIT_TOUCH | _P.FLAG_DITHER
_FLAG_NAMES = {value: name for name, value in vars(_P).items() if name.startswith("FLAG_") and type(value) is int}
# What the activity's window takes: the application lays its own window out.
_ACTIVITY_FLAGS = _P.FLAG_KEEP_SCREEN_ON | _NATURAL_FLAGS
# Overlay windows of the window service.
_OVERLAY_FLAGS = (_P.FLAG_NOT_FOCUSABLE | _P.FLAG_NOT_TOUCHABLE | _P.FLAG_NOT_TOUCH_MODAL | _P.FLAG_LAYOUT_IN_SCREEN
                  | _P.FLAG_LAYOUT_NO_LIMITS | _P.FLAG_LAYOUT_INSET_DECOR | _P.FLAG_KEEP_SCREEN_ON | _NATURAL_FLAGS)
_OVERLAY_TYPES = frozenset({_P.TYPE_APPLICATION, _P.TYPE_APPLICATION_PANEL, _P.TYPE_APPLICATION_SUB_PANEL,
                            _P.TYPE_APPLICATION_ATTACHED_DIALOG, _P.TYPE_PHONE, _P.TYPE_SYSTEM_ALERT, _P.TYPE_TOAST,
                            _P.TYPE_SYSTEM_OVERLAY, _P.TYPE_APPLICATION_OVERLAY})
_CUTOUT_EDGES = (_P.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES, _P.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS)
# Attributes without a rendering to keep in step: the flags are checked apart, the rest is natural or a label.
_FREE_FIELDS = frozenset({"flags", "format", "windowAnimations", "token", "packageName", "_title"})


def _runtime():
    from ayu_bridge import runtime
    return runtime


def _remote(value, what):
    from ayu_bridge import RemoteObject
    if not isinstance(value, RemoteObject):
        raise _l.unsupported(f"{what} takes a view owned by the native host")
    return value


def _int(value, what):
    value = _l.unbox(value)
    if type(value) is not int or not -0x80000000 <= value <= 0xFFFFFFFF:
        raise TypeError(f"{what} must be an int")
    return value


def _flag_names(flags):
    bits = [_l.i32(1 << shift) for shift in range(32) if flags & (1 << shift)]
    return ", ".join(_FLAG_NAMES.get(bit, hex(bit & 0xFFFFFFFF)) for bit in bits) or "0"


def _listener(listener, method):
    """A Java listener as a function: an implementation of ``method`` or, as Chaquopy converts one, a callable."""
    if listener is None:
        return None
    bound = getattr(listener, method, None)
    if callable(bound):
        return bound
    if callable(listener):
        return listener
    raise TypeError(f"The listener must implement {method}")


def _post(function):
    """Android posts dialog and view notifications to the UI thread's queue: they run after the caller returns.
    A plugin that is unloading has no queue any more; what would have been posted is dropped with it."""
    from android_utils import run_on_ui_thread
    from ayu_bridge import BridgeError
    try:
        run_on_ui_thread(function)
    except BridgeError as error:
        if error.code != "PLUGIN_UNLOADING":
            raise


AndroidRuntimeException = _l._throwable("AndroidRuntimeException", _l.RuntimeException)


class KeyEvent(Object):
    """``android.view.KeyEvent``: a key and what happened to it. The only key iOS reports is Back, from a
    dialog's back gesture (``Dialog.setOnKeyListener``); events a plugin constructs are plain values."""
    ACTION_DOWN, ACTION_UP, ACTION_MULTIPLE = 0, 1, 2
    KEYCODE_UNKNOWN, KEYCODE_HOME, KEYCODE_BACK, KEYCODE_DPAD_UP, KEYCODE_DPAD_DOWN = 0, 3, 4, 19, 20
    KEYCODE_DPAD_LEFT, KEYCODE_DPAD_RIGHT, KEYCODE_DPAD_CENTER, KEYCODE_VOLUME_UP, KEYCODE_VOLUME_DOWN = 21, 22, 23, 24, 25
    KEYCODE_POWER, KEYCODE_CAMERA, KEYCODE_TAB, KEYCODE_SPACE, KEYCODE_ENTER, KEYCODE_DEL = 26, 27, 61, 62, 66, 67
    KEYCODE_HEADSETHOOK, KEYCODE_MENU, KEYCODE_SEARCH, KEYCODE_MEDIA_PLAY_PAUSE, KEYCODE_MEDIA_STOP = 79, 82, 84, 85, 86
    KEYCODE_MEDIA_NEXT, KEYCODE_MEDIA_PREVIOUS, KEYCODE_MEDIA_REWIND, KEYCODE_MEDIA_FAST_FORWARD = 87, 88, 89, 90
    KEYCODE_ESCAPE, KEYCODE_FORWARD_DEL, KEYCODE_MEDIA_PLAY, KEYCODE_MEDIA_PAUSE, KEYCODE_VOLUME_MUTE = 111, 112, 126, 127, 164
    FLAG_FROM_SYSTEM, FLAG_CANCELED, FLAG_LONG_PRESS, FLAG_TRACKING = 0x8, 0x20, 0x80, 0x200
    META_SHIFT_ON, META_ALT_ON, META_CTRL_ON = 0x1, 0x2, 0x1000

    def __init__(self, *args):
        # KeyEvent(action, code), KeyEvent(downTime, eventTime, action, code, repeat[, metaState[, deviceId, scancode[, flags[, source]]]])
        if len(args) == 1 and isinstance(args[0], KeyEvent):
            other = args[0]
            args = (other._down_time, other._event_time, other._action, other._code, other._repeat, other._meta, 0, 0, other._flags)
        args = tuple(map(_l.unbox, args))
        if len(args) not in (2, 5, 6, 8, 9, 10) or not all(type(item) is int for item in args):
            raise TypeError("No KeyEvent constructor takes these arguments")
        if len(args) == 2:
            args = (0, 0) + args + (0,)
        self._down_time, self._event_time, self._action, self._code, self._repeat = args[:5]
        self._meta = args[5] if len(args) > 5 else 0
        self._flags = args[8] if len(args) > 8 else 0

    def getAction(self):
        return self._action

    def getKeyCode(self):
        return self._code

    def getRepeatCount(self):
        return self._repeat

    def getMetaState(self):
        return self._meta

    def getFlags(self):
        return self._flags

    def getDownTime(self):
        return self._down_time

    def getEventTime(self):
        return self._event_time

    def isCanceled(self):
        return bool(self._flags & self.FLAG_CANCELED)

    def isTracking(self):
        return bool(self._flags & self.FLAG_TRACKING)

    def isLongPress(self):
        return bool(self._flags & self.FLAG_LONG_PRESS)

    def toString(self):
        return f"KeyEvent {{ action={self._action}, keyCode={self._code}, repeatCount={self._repeat} }}"


class KeyCharacterMap(Object):
    """``android.view.KeyCharacterMap``: its constants, and the question code asks before it shows on-screen
    controls for a missing key. An iPhone reports no hardware key to a plugin, so no key is there."""
    BUILT_IN_KEYBOARD, VIRTUAL_KEYBOARD = 0, -1
    NUMERIC, PREDICTIVE, ALPHA, FULL, SPECIAL_FUNCTION = 1, 2, 3, 4, 5
    MODIFIER_BEHAVIOR_CHORDED, MODIFIER_BEHAVIOR_CHORDED_OR_TOGGLED = 0, 1
    HEX_INPUT, PICKER_DIALOG_INPUT = "\uef00", "\uef01"

    def __init__(self, *args):
        raise _l.unsupported("A KeyCharacterMap comes from KeyCharacterMap.load, which has no device to read here")

    @staticmethod
    def deviceHasKey(keyCode):
        if type(_l.unbox(keyCode)) is not int:
            raise TypeError("deviceHasKey takes a key code")
        return False

    @staticmethod
    def deviceHasKeys(keyCodes):
        return [KeyCharacterMap.deviceHasKey(code) for code in keyCodes]


class _OnSystemUiVisibilityChangeListener(Object):
    """``View.OnSystemUiVisibilityChangeListener``."""

    def onSystemUiVisibilityChange(self, visibility):
        raise _l.missing_member(type(self), "onSystemUiVisibilityChange")


class _Theme:
    """What a framework theme makes of a dialog's window (AOSP ``themes.xml``)."""

    def __init__(self, floating, fullscreen=False, background=None):
        self.floating, self.fullscreen, self.background = floating, fullscreen, background


class _AndroidStyle(Object):
    """``android.R.style``: the framework themes a ``Dialog`` can take (AOSP ``public.xml`` ids)."""
    Theme_NoTitleBar, Theme_NoTitleBar_Fullscreen = 0x01030006, 0x01030007
    Theme_Black_NoTitleBar, Theme_Black_NoTitleBar_Fullscreen = 0x01030009, 0x0103000a
    Theme_Light_NoTitleBar, Theme_Light_NoTitleBar_Fullscreen = 0x0103000d, 0x0103000e
    Theme_Translucent_NoTitleBar, Theme_Translucent_NoTitleBar_Fullscreen = 0x01030010, 0x01030011
    Theme_DeviceDefault_NoActionBar, Theme_DeviceDefault_NoActionBar_Fullscreen = 0x01030129, 0x0103012a


class _AndroidId(Object):
    """``android.R.id``: the id of a window's content parent. The views behind it are not reachable."""
    content = 0x01020002


class _AndroidR(Object):
    """``android.R``: ``style`` and ``id``; the other resource kinds name Android assets iOS lacks."""
    style = _AndroidStyle
    id = _AndroidId


_BLACK, _WHITE, _DARK = -0x1000000, -1, _l.i32(0xFF303030)
# 0 is the default dialog theme of the activity (``Theme.Material.Light.Dialog``): floating, dimmed,
# on the floating background colour; the others are whole-screen windows on their window background.
_THEMES = {
    0: _Theme(True, background=_WHITE),
    _AndroidStyle.Theme_NoTitleBar: _Theme(False, background=_BLACK),
    _AndroidStyle.Theme_NoTitleBar_Fullscreen: _Theme(False, True, _BLACK),
    _AndroidStyle.Theme_Black_NoTitleBar: _Theme(False, background=_BLACK),
    _AndroidStyle.Theme_Black_NoTitleBar_Fullscreen: _Theme(False, True, _BLACK),
    _AndroidStyle.Theme_Light_NoTitleBar: _Theme(False, background=_WHITE),
    _AndroidStyle.Theme_Light_NoTitleBar_Fullscreen: _Theme(False, True, _WHITE),
    _AndroidStyle.Theme_Translucent_NoTitleBar: _Theme(False),
    _AndroidStyle.Theme_Translucent_NoTitleBar_Fullscreen: _Theme(False, True),
    _AndroidStyle.Theme_DeviceDefault_NoActionBar: _Theme(False, background=_DARK),
    _AndroidStyle.Theme_DeviceDefault_NoActionBar_Fullscreen: _Theme(False, True, _DARK),
}
# ``AudioManager.USE_DEFAULT_STREAM_TYPE`` and ``STREAM_MUSIC``: the streams the volume keys of an iPhone change.
_DEFAULT_STREAM, _MUSIC_STREAM = -0x80000000, 3


def _volume_stream(stream):
    """``setVolumeControlStream``: natural for the media stream (the volume keys of an iPhone change the
    volume of what the application plays) and for the default; another stream has no volume an application can direct the keys to."""
    if _int(stream, "streamType") not in (_DEFAULT_STREAM, _MUSIC_STREAM):
        raise _l.unsupported("The volume keys of an iPhone change the media volume only")
    return stream


class _DecorBase(Object):
    """What the decor views share: they are views, groups and frame layouts to ``isinstance``."""
    __ayu_java_types__ = ("android.view.View", "android.view.ViewGroup", "android.widget.FrameLayout",
                          "android.view.ViewParent")

    def __init__(self, *args):
        raise _l.unsupported("A decor view comes from Window.getDecorView()")

    def __eq__(self, other):
        if isinstance(other, _DecorBase):
            return self._view == other._view
        return self._view == other

    def __ne__(self, other):
        return not self == other

    def __hash__(self):
        return hash(self._view)

    def getRootView(self):
        return self

    def getContext(self):
        return self._window.getContext()


class _DialogDecorView(_DecorBase):
    """The decor view of a dialog's window: a ``FrameLayout`` of the plugin's own, so every view member
    works on it, and the system bar visibility of the window."""

    @classmethod
    def _of(cls, window):
        decor = object.__new__(cls)
        decor._window, decor._view = window, window._decor_view
        return decor

    def __getattr__(self, name):
        if name.startswith("_"):
            raise AttributeError(name)
        return getattr(self._view, name)

    def setSystemUiVisibility(self, visibility):
        """Real: ``FULLSCREEN`` hides the status bar, ``HIDE_NAVIGATION`` the home indicator, the ``LAYOUT_*``
        flags let the window use the areas of the bars. Light bar flags are not rendered."""
        window = self._window
        if _int(visibility, "visibility") & ~_UI_KNOWN:
            raise _l.unsupported(f"Unknown system UI visibility flags: {hex(visibility & ~_UI_KNOWN)}")
        if visibility & (_UI_LIGHT_STATUS_BAR | _UI_LIGHT_NAVIGATION_BAR):
            raise _l.unsupported("Light system bars are not rendered for a plugin's window")
        window._system_ui = visibility
        window._changed()
        window._report_system_ui()

    def getSystemUiVisibility(self):
        return self._window._system_ui

    def getWindowSystemUiVisibility(self):
        return self._window._system_ui

    def setOnSystemUiVisibilityChangeListener(self, listener):
        """Real: reported when a ``setSystemUiVisibility`` of the showing window hides or shows a bar. iOS never
        brings a bar back on its own, so there is nothing else to report."""
        self._window._on_system_ui = _listener(listener, "onSystemUiVisibilityChange")


class _ActivityDecorView(_DecorBase):
    """The decor view of the application's window, as a plugin may use it: a place over the application's
    screen for the plugin's own views. The application's views are not children a plugin can read, find,
    draw or restyle: those members are not defined."""

    @classmethod
    def _of(cls, window, view):
        decor = object.__new__(cls)
        decor._window, decor._view = window, view
        return decor

    def addView(self, child, *arguments):
        """``addView(child[, index][, params])`` or ``addView(child, width, height)``: the child goes over the
        application's screen; touches outside the plugin's views reach the application."""
        _remote(child, "addView")
        arguments = tuple(map(_l.unbox, arguments))
        if arguments and type(arguments[0]) is int and not (len(arguments) == 2 and type(arguments[1]) is int):
            # An index counts the application's views too; only the top position is the same on both sides.
            if arguments[0] != -1:
                raise _l.unsupported("A decor view takes a child on top only")
            arguments = arguments[1:]
        self._view.addView(child, *arguments)

    def removeView(self, child):
        if child is None:
            return
        self._view.removeView(_remote(child, "removeView"))

    def removeViewInLayout(self, child):
        self.removeView(child)

    def getWidth(self):
        return self._view.getWidth()

    def getHeight(self):
        return self._view.getHeight()

    def getMeasuredWidth(self):
        return self._view.getMeasuredWidth()

    def getMeasuredHeight(self):
        return self._view.getMeasuredHeight()

    def getLocationOnScreen(self, location):
        return self._view.getLocationOnScreen(location)

    def getLocationInWindow(self, location):
        return self._view.getLocationInWindow(location)

    def isAttachedToWindow(self):
        return self._view.isAttachedToWindow()

    def isShown(self):
        return self._view.isAttachedToWindow()

    def post(self, action):
        return self._view.post(action)

    def postDelayed(self, action, delayMillis):
        return self._view.postDelayed(action, delayMillis)

    def performHapticFeedback(self, *arguments):
        return self._view.performHapticFeedback(*arguments)

    def requestLayout(self):
        self._view.requestLayout()

    def invalidate(self):
        self._view.invalidate()

    def getSystemUiVisibility(self):
        """0: the application shows its bars, and a plugin cannot hide them (``setSystemUiVisibility`` is not defined here)."""
        return 0

    def getWindowSystemUiVisibility(self):
        return 0

    def getWindowVisibleDisplayFrame(self, outRect):
        """Real: the part of the window the status bar and the keyboard leave free, in the unit of ``getWidth``."""
        if outRect is None:
            raise _l.NullPointerException("outRect")
        outRect.left, outRect.top, outRect.right, outRect.bottom = _metrics()["visible"]

    def getWindowToken(self):
        return _WindowToken._of(self._view)

    @requires("window.snapshot")
    def draw(self, canvas):
        """Real, with a difference: what the screen shows of the application's window, the picture
        ``PixelCopy`` gives, drawn at the canvas's origin (Android draws the views again in software).
        Raises while the application lets nothing be copied."""
        from . import android_bitmap as _b
        if not isinstance(canvas, _b.Canvas) or isinstance(canvas, _b._PageCanvas):
            raise _l.unsupported("A decor view draws into the Canvas of a Bitmap")
        target = canvas._bitmap
        if target is None:
            raise _l.unsupported("Canvas without a bitmap")
        width, height = self.getWidth(), self.getHeight()
        if width <= 0 or height <= 0:
            return
        if canvas._matrix == _b._IDENTITY and not canvas._clips and (target.getWidth(), target.getHeight()) == (width, height):
            _snapshot(target)
            return
        copy = _b.Bitmap.createBitmap(width, height, _b.Bitmap.Config.ARGB_8888)
        try:
            _snapshot(copy)
            canvas.drawBitmap(copy, 0.0, 0.0, None)
        finally:
            copy.recycle()


SNAPSHOT_OPERATIONS = ("window.snapshot",)


def _snapshot(bitmap, source=None):
    """The application's window as the screen shows it (or its part ``source``), scaled into ``bitmap``."""
    arguments = {"image": bitmap._writable("draw")}
    if source is not None:
        arguments["source"] = list(source)
    _runtime().call("window.snapshot", arguments)


class _OnPixelCopyFinishedListener(Object):
    def onPixelCopyFinished(self, copyResult):
        raise _l.missing_member(type(self), "onPixelCopyFinished")


class PixelCopy(Object):
    """``android.view.PixelCopy`` of the application's window: what its screen shows, scaled into the
    bitmap, one unit of the window per pixel when the bitmap has the decor view's size. A plugin's views
    in the decor view are in the picture, as on Android; so are its overlay views and dialogs, which are
    windows of their own on Android. The listener hears the result on the handler: ``SUCCESS``,
    ``ERROR_SOURCE_NO_DATA`` while the application lets nothing be copied (no visible screen, protected
    content), ``ERROR_TIMEOUT`` past the host's rate. A ``Surface``, a ``SurfaceView`` and a dialog's
    window are not sources here."""
    __ayu_requires__ = SNAPSHOT_OPERATIONS
    SUCCESS, ERROR_UNKNOWN, ERROR_TIMEOUT, ERROR_SOURCE_NO_DATA, ERROR_SOURCE_INVALID, ERROR_DESTINATION_INVALID = range(6)
    OnPixelCopyFinishedListener = _OnPixelCopyFinishedListener
    _REFUSALS = {"SCREEN_UNAVAILABLE": 3, "RESOURCE_LIMIT": 2}

    def __init__(self, *args):
        raise _l.unsupported("android.view.PixelCopy has no public constructor")

    @staticmethod
    def request(source, *arguments):
        """``request(Window, [Rect srcRect,] Bitmap dest, listener, Handler)``."""
        from . import android_bitmap as _b
        from ayu_bridge import BridgeError
        if len(arguments) not in (3, 4):
            raise TypeError("PixelCopy.request(Window, [Rect,] Bitmap, OnPixelCopyFinishedListener, Handler)")
        rect = arguments[0] if len(arguments) == 4 else None
        dest, listener, handler = arguments[-3:]
        if not isinstance(source, Window) or source._dialog is not None:
            raise _l.unsupported("PixelCopy copies the application's window only")
        if dest is None:
            raise _l.IllegalArgumentException("Bitmap cannot be null")
        if not isinstance(dest, _b.Bitmap):
            raise TypeError("PixelCopy.request needs a Bitmap")
        if dest.isRecycled():
            raise _l.IllegalArgumentException("Bitmap is recycled")
        if not dest.isMutable():
            raise _l.IllegalArgumentException("Bitmap is immutable")
        if rect is not None and (rect.right <= rect.left or rect.bottom <= rect.top):
            raise _l.IllegalArgumentException("sourceRect is empty")
        finished = _listener(listener, "onPixelCopyFinished")
        if finished is None or handler is None:
            raise _l.NullPointerException("PixelCopy.request needs a listener and a Handler")
        try:
            _snapshot(dest, None if rect is None else (rect.left, rect.top, rect.right, rect.bottom))
            result = PixelCopy.SUCCESS
        except BridgeError as error:
            result = PixelCopy._REFUSALS.get(str(error.code).upper())
            if result is None:
                raise
        handler.post(lambda: finished(result))


class _WindowToken(Object):
    """``IBinder``: the token of the window a view is attached to. All views of the application share one window here."""

    def __init__(self, *args):
        raise _l.unsupported("A window token comes from View.getWindowToken()")

    @classmethod
    def _of(cls, view):
        if not view.isAttachedToWindow():
            return None
        store = _l.scoped_store("window_token")
        if "token" not in store:
            store["token"] = object.__new__(cls)
        # The window is reached through a view in it: the one that asked last.
        store["token"]._view = view
        return store["token"]


KEYBOARD_OPERATIONS = ("window.keyboard.hide",)


def hide_keyboard(view):
    """Hide the keyboard of the window ``view`` is in: the field that has the focus there gives it up
    (on iOS the keyboard is up exactly while a field has the focus). True when a keyboard was up."""
    return _runtime().call("window.keyboard.hide", {"view": _remote(view, "The input method")}) is True


@with_receiver
def _view_window_token(view, *args):
    """``View.getWindowToken()``: the token of the window the view is attached to, null while detached."""
    if args:
        raise TypeError("getWindowToken takes no arguments")
    _runtime().require()
    return _WindowToken._of(view)


@requires(*KEYBOARD_OPERATIONS)
def _hide_keyboard(*args):
    """``AndroidUtilities.hideKeyboard(view)``: nothing for null, else
    ``hideSoftInputFromWindow(view.getWindowToken(), 0)``."""
    if len(args) != 1:
        raise TypeError("AndroidUtilities.hideKeyboard takes one View")
    _runtime().require()
    if args[0] is not None and args[0].isAttachedToWindow():
        hide_keyboard(args[0])


# The view classes of the host (``viewClasses`` in ``AyuPluginNativeHost.swift``).
_VIEW_CLASSES = (
    "android.view.View", "android.widget.FrameLayout", "android.widget.LinearLayout", "android.widget.TextView",
    "android.widget.ImageView", "android.widget.ImageButton", "android.widget.EditText",
    "org.telegram.ui.Components.EditTextBoldCursor", "android.widget.ScrollView",
    "android.widget.HorizontalScrollView", "android.widget.ProgressBar", "android.widget.CheckBox",
    "android.widget.GridLayout", "android.widget.Button", "android.widget.NumberPicker",
    "org.telegram.ui.Components.NumberPicker", "android.webkit.WebView", "android.widget.RelativeLayout",
    "android.widget.Switch", "android.widget.SeekBar",
)


class Window(Object):
    """``android.view.Window``: the window of a ``Dialog`` or the application's own window.

    A dialog's window is rendered from its attributes: size, gravity and offset, the dim behind it, its
    background, the system bars and the keyboard mode. The application's window takes ``FLAG_KEEP_SCREEN_ON``
    and gives its decor view; everything that would restyle the application is refused.
    """
    FEATURE_OPTIONS_PANEL, FEATURE_NO_TITLE, FEATURE_PROGRESS, FEATURE_LEFT_ICON, FEATURE_RIGHT_ICON = 0, 1, 2, 3, 4
    FEATURE_INDETERMINATE_PROGRESS, FEATURE_CONTEXT_MENU, FEATURE_CUSTOM_TITLE, FEATURE_ACTION_BAR = 5, 6, 7, 8
    FEATURE_ACTION_BAR_OVERLAY, FEATURE_ACTION_MODE_OVERLAY, FEATURE_SWIPE_TO_DISMISS = 9, 10, 11
    FEATURE_CONTENT_TRANSITIONS, FEATURE_ACTIVITY_TRANSITIONS = 12, 13
    ID_ANDROID_CONTENT = 0x01020002
    DECOR_CAPTION_SHADE_AUTO, DECOR_CAPTION_SHADE_LIGHT, DECOR_CAPTION_SHADE_DARK = 0, 1, 2

    def __init__(self, *args):
        raise _l.unsupported("android.view.Window is abstract; a window comes from getWindow()")

    @classmethod
    def _new(cls, context, dialog=None, theme=None):
        window = object.__new__(cls)
        window._scope = _runtime().require()
        window._context, window._dialog, window._theme = context, dialog, theme
        attributes = window._attributes = WindowLayoutParams()
        attributes.type = _P.TYPE_APPLICATION if dialog is not None else _P.TYPE_BASE_APPLICATION
        window._forced = 0  # flags set through setFlags: a theme does not override them
        window._installed = dialog is None
        window._decor_view = window._decor = None
        window._system_ui, window._on_system_ui, window._reported_ui = 0, None, 0
        window._decor_fits = True
        window._status_color = window._navigation_color = None
        window._background = theme.background if theme is not None else None
        window._default_background = theme is not None and theme.floating
        window._volume_stream = _DEFAULT_STREAM
        if dialog is not None:
            attributes.gravity = 17  # Dialog(): w.setGravity(Gravity.CENTER)
            attributes.dimAmount = 0.6 if theme.floating else 0.0
            if theme.floating:
                attributes.flags |= _P.FLAG_DIM_BEHIND
            if theme.fullscreen:
                attributes.flags |= _P.FLAG_FULLSCREEN
        else:
            attributes.flags = _P.FLAG_LAYOUT_IN_SCREEN | _P.FLAG_LAYOUT_INSET_DECOR | _P.FLAG_HARDWARE_ACCELERATED
        # What the application lays out itself: a plugin changes none of it on a window that is not its dialog's.
        window._fixed = {name: value for name, value in vars(attributes).items() if name not in _FREE_FIELDS}
        return window

    # --- identity -----------------------------------------------------------------------------

    def _dialog_only(self, what):
        _runtime().require(self._scope)
        if self._dialog is None:
            raise _l.unsupported(f"The application's window is laid out by the application: {what}")

    def getContext(self):
        return self._context

    def isFloating(self):
        self._dialog_only("isFloating")
        return self._theme.floating

    def getWindowManager(self):
        return _window_service()

    def getVolumeControlStream(self):
        return self._volume_stream

    def setVolumeControlStream(self, streamType):
        self._volume_stream = _volume_stream(streamType)

    # --- decor ----------------------------------------------------------------------------------

    def _make_decor(self):
        if self._decor_view is None:
            self._decor_view = _runtime().jclass("android.widget.FrameLayout")()
        return self._decor_view

    def _install(self):
        """``PhoneWindow.installDecor``: the theme fixes the layout of a floating window and the layout flags,
        once, when the decor is first needed (which is why Android asks for ``setLayout`` after ``setContentView``)."""
        if self._installed:
            return
        self._installed = True
        attributes, layout = self._attributes, _P.FLAG_LAYOUT_IN_SCREEN | _P.FLAG_LAYOUT_INSET_DECOR
        update = layout & ~self._forced
        if self._theme.floating:
            attributes.width = attributes.height = _WRAP
            attributes.flags &= ~update
        else:
            attributes.flags |= update
        self._make_decor()

    def peekDecorView(self):
        if self._dialog is None:
            return self.getDecorView()
        return self._decor if self._installed else None

    def getDecorView(self):
        """The dialog's own decor view, or the application's as far as a plugin may use it (``window.decor``)."""
        runtime = _runtime()
        runtime.require(self._scope)
        if self._dialog is not None:
            self._install()
            if self._decor is None:
                self._decor = _DialogDecorView._of(self)
            return self._decor
        from ayu_bridge import ProtocolError, RemoteObject
        view = runtime.call("window.decor", {})
        if not isinstance(view, RemoteObject) or view._class_name != "android.widget.FrameLayout":
            raise ProtocolError("window.decor must return a FrameLayout")
        if self._decor is None or self._decor._view != view:
            self._decor = _ActivityDecorView._of(self, view)
        return self._decor

    def setContentView(self, view, params=None):
        self._dialog_only("setContentView")
        self._dialog.setContentView(view, params)

    def requestFeature(self, featureId):
        """``FEATURE_NO_TITLE`` is natural (no window here draws a title strip); a feature that adds window
        furniture is refused."""
        self._dialog_only("requestFeature")
        if self._installed:
            raise AndroidRuntimeException("requestFeature() must be called before adding content")
        if _int(featureId, "featureId") != self.FEATURE_NO_TITLE:
            raise _l.unsupported(f"Window feature {featureId} has no rendering on iOS")
        return True

    def hasFeature(self, feature):
        return feature == self.FEATURE_NO_TITLE

    # --- attributes -----------------------------------------------------------------------------

    def getAttributes(self):
        """The live attributes, as on Android: changing a field takes effect at ``setAttributes`` or ``show``."""
        _runtime().require(self._scope)
        return self._attributes

    def setAttributes(self, attributes):
        if not isinstance(attributes, WindowLayoutParams):
            raise TypeError("setAttributes takes WindowManager.LayoutParams")
        if attributes is not self._attributes:
            for name, value in vars(attributes).items():
                setattr(self._attributes, name, value)
        self._changed()

    def setLayout(self, width, height):
        """Real: the size of the window in the unit of ``View.getWidth``, ``MATCH_PARENT`` or ``WRAP_CONTENT``."""
        self._dialog_only("setLayout")
        self._set(width=_int(width, "width"), height=_int(height, "height"))

    def setGravity(self, gravity):
        """Real: where the window sits in the screen area it may use."""
        self._dialog_only("setGravity")
        self._set(gravity=_int(gravity, "gravity"))

    def setDimAmount(self, amount):
        """Real: the black the screen behind the window is covered with, 0 to 1, while ``FLAG_DIM_BEHIND`` is set."""
        self._dialog_only("setDimAmount")
        amount = _l.unbox(amount)
        if type(amount) not in (int, float):
            raise TypeError("setDimAmount takes a float")
        self._set(dimAmount=float(amount))

    def setSoftInputMode(self, mode):
        """Real for the adjust part: ``ADJUST_RESIZE`` keeps the window in the area above the keyboard,
        ``ADJUST_PAN`` moves it up for the focused field, ``ADJUST_NOTHING`` leaves it. A hidden keyboard state
        is natural (nothing is focused when a window appears); a visible one is refused: the iOS keyboard
        belongs to a focused field."""
        self._dialog_only("setSoftInputMode")
        self._set(softInputMode=_int(mode, "mode"))

    def setWindowAnimations(self, resId):
        """Natural: the window appears and leaves with the host's fade whatever style is named; a plugin cannot read an animation back."""
        self._dialog_only("setWindowAnimations")
        self._attributes.windowAnimations = _int(resId, "resId")

    def setFormat(self, format):
        """Natural: every iOS layer has an alpha channel, whatever pixel format is asked for."""
        self._attributes.format = _int(format, "format")

    def setType(self, type):
        if type != self._attributes.type:
            raise _l.unsupported("The type of a window cannot change here")

    def setFlags(self, flags, mask):
        """Real: see ``addFlags``."""
        flags, mask = _l.i32(_int(flags, "flags")), _l.i32(_int(mask, "mask"))
        current = self._attributes.flags
        updated = _l.i32((current & ~mask) | (flags & mask))
        self._check_flags(updated)
        self._forced |= mask
        self._set(flags=updated)

    def addFlags(self, flags):
        """Real: ``FLAG_KEEP_SCREEN_ON`` (the idle timer, while the window is on screen), ``FLAG_DIM_BEHIND``,
        ``FLAG_FULLSCREEN`` (no status bar) and the layout flags (the window may use the areas of the bars).
        Natural: hardware acceleration, split touch, dithering. Any other flag is refused by name."""
        self.setFlags(flags, flags)

    def clearFlags(self, flags):
        self.setFlags(0, flags)

    def _check_flags(self, flags):
        allowed = (_REAL_FLAGS | _NATURAL_FLAGS) if self._dialog is not None else _ACTIVITY_FLAGS
        if self._dialog is None:
            # The application's window has its layout flags; a plugin neither adds nor removes them.
            if (flags ^ self._fixed_flags()) & (_P.FLAG_LAYOUT_IN_SCREEN | _P.FLAG_LAYOUT_INSET_DECOR):
                raise _l.unsupported("The layout flags of the application's window belong to the application")
            allowed |= _P.FLAG_LAYOUT_IN_SCREEN | _P.FLAG_LAYOUT_INSET_DECOR
        refused = flags & ~allowed
        if refused:
            raise _l.unsupported("Window flags without an iOS meaning for this window: " + _flag_names(refused))

    @staticmethod
    def _fixed_flags():
        return _P.FLAG_LAYOUT_IN_SCREEN | _P.FLAG_LAYOUT_INSET_DECOR

    def setBackgroundDrawable(self, drawable):
        """Real: the drawable is the background of the decor view and replaces the theme's (a floating
        window loses the theme's 16 unit inset with it). Null leaves an opaque black window, as on Android."""
        self._dialog_only("setBackgroundDrawable")
        decor = self._make_decor()
        if drawable is None:
            decor.setBackground(None)
            self._background = _BLACK
        else:
            decor.setBackground(drawable)
            self._background = None
        self._default_background = False
        self._changed()

    def setStatusBarColor(self, color):
        """Real: the colour of the strip under the status bar where the window leaves it free."""
        self._dialog_only("setStatusBarColor")
        self._status_color = _l.i32(_int(color, "color"))
        self._changed()

    def getStatusBarColor(self):
        self._dialog_only("getStatusBarColor")
        return self._band(self._status_color) or 0

    def setNavigationBarColor(self, color):
        """Real: the colour of the strip under the home indicator where the window leaves it free."""
        self._dialog_only("setNavigationBarColor")
        self._navigation_color = _l.i32(_int(color, "color"))
        self._changed()

    def getNavigationBarColor(self):
        self._dialog_only("getNavigationBarColor")
        return self._band(self._navigation_color) or 0

    def setStatusBarContrastEnforced(self, enforced):
        """Natural: iOS puts no scrim behind its bars, which is all the hint allows Android to do."""
        self._dialog_only("setStatusBarContrastEnforced")

    def setNavigationBarContrastEnforced(self, enforced):
        """Natural, as ``setStatusBarContrastEnforced``."""
        self._dialog_only("setNavigationBarContrastEnforced")

    def setDecorFitsSystemWindows(self, fits):
        """Real: false lets the content use the areas of the status bar and the home indicator."""
        self._dialog_only("setDecorFitsSystemWindows")
        self._decor_fits = bool(fits)
        self._changed()

    # --- rendering ------------------------------------------------------------------------------

    def _set(self, **fields):
        attributes, before = self._attributes, {name: getattr(self._attributes, name) for name in fields}
        for name, value in fields.items():
            setattr(attributes, name, value)
        try:
            self._changed()
        except BaseException:
            for name, value in before.items():
                setattr(attributes, name, value)
            raise

    def _band(self, color):
        """The colour of a bar's strip: the one set, else black for a whole-screen window (Android letterboxes in black)."""
        if color is not None:
            return color
        return None if self._theme.floating else _BLACK

    def _wire(self):
        """The attributes as the host renders them; raises for what it cannot render."""
        attributes = self._attributes
        flags = _l.i32(_int(attributes.flags, "flags"))
        self._check_flags(flags)
        for name in ("width", "height"):
            if _int(getattr(attributes, name), name) < _WRAP or getattr(attributes, name) > 100_000:
                raise _l.IllegalArgumentException(f"Invalid window {name}")
        dim = attributes.dimAmount if flags & _P.FLAG_DIM_BEHIND else 0.0
        if type(dim) not in (int, float) or type(attributes.alpha) not in (int, float):
            raise TypeError("dimAmount and alpha are floats")
        if attributes.horizontalMargin or attributes.verticalMargin or attributes.horizontalWeight or attributes.verticalWeight:
            raise _l.unsupported("Window margins and weights are not rendered")
        if attributes.screenBrightness != _P.BRIGHTNESS_OVERRIDE_NONE or attributes.buttonBrightness != _P.BRIGHTNESS_OVERRIDE_NONE:
            raise _l.unsupported("A window cannot set the screen brightness on iOS")
        if attributes.screenOrientation != -1:
            raise _l.unsupported("Set the orientation through Activity.setRequestedOrientation")
        if attributes.type not in (_P.TYPE_APPLICATION, _P.TYPE_APPLICATION_PANEL, _P.TYPE_APPLICATION_ATTACHED_DIALOG):
            raise _l.unsupported("A dialog's window is an application window")
        mode = _int(attributes.softInputMode, "softInputMode")
        if mode & _P.SOFT_INPUT_MASK_STATE in (_P.SOFT_INPUT_STATE_VISIBLE, _P.SOFT_INPUT_STATE_ALWAYS_VISIBLE):
            raise _l.unsupported("The iOS keyboard appears for a focused field only")
        adjust = {_P.SOFT_INPUT_ADJUST_UNSPECIFIED: "auto", _P.SOFT_INPUT_ADJUST_RESIZE: "resize",
                  _P.SOFT_INPUT_ADJUST_PAN: "pan", _P.SOFT_INPUT_ADJUST_NOTHING: "nothing"}[mode & _P.SOFT_INPUT_MASK_ADJUST & 0x30]
        ui = self._system_ui
        hidden = bool(flags & _P.FLAG_FULLSCREEN and not flags & _P.FLAG_FORCE_NOT_FULLSCREEN) or bool(ui & _UI_FULLSCREEN)
        no_limits = bool(flags & _P.FLAG_LAYOUT_NO_LIMITS) or not self._decor_fits
        under_status = no_limits or bool(ui & _UI_LAYOUT_FULLSCREEN) or bool(flags & _P.FLAG_TRANSLUCENT_STATUS)
        under_navigation = (no_limits or bool(ui & (_UI_HIDE_NAVIGATION | _UI_LAYOUT_HIDE_NAVIGATION))
                            or bool(flags & _P.FLAG_TRANSLUCENT_NAVIGATION))
        cutout = attributes.layoutInDisplayCutoutMode in _CUTOUT_EDGES
        return {
            "width": attributes.width, "height": attributes.height,
            "gravity": _int(attributes.gravity, "gravity"), "x": _int(attributes.x, "x"), "y": _int(attributes.y, "y"),
            "inset": 16 if self._default_background else 0,
            "background": self._background, "corner_radius": 2 if self._default_background else 0,
            "dim": float(min(1.0, max(0.0, dim))), "alpha": float(min(1.0, max(0.0, attributes.alpha))),
            "status_bar_hidden": hidden, "navigation_hidden": bool(ui & _UI_HIDE_NAVIGATION),
            # Android keeps a window out of the display cutout once the status bar is hidden, unless the cutout mode allows it.
            "top": "edge" if (under_status and not hidden) or (cutout and (under_status or hidden)) else "safe",
            "bottom": "edge" if under_navigation else "safe",
            "sides": "edge" if cutout else "safe",
            "top_band": self._band(self._status_color), "bottom_band": self._band(self._navigation_color),
            "keep_screen_on": bool(flags & _P.FLAG_KEEP_SCREEN_ON),
            "soft_input": adjust,
            "orientation": _requested_orientation(),
        }

    def _changed(self):
        runtime = _runtime()
        runtime.require(self._scope)
        if self._dialog is not None:
            wire = self._wire()
            native = self._dialog._native
            if native is not None:
                runtime.call("window.dialog.update", {"dialog": native, "window": wire})
            return
        # The application's window: its only switch is the idle timer.
        flags = _l.i32(_int(self._attributes.flags, "flags"))
        self._check_flags(flags)
        for name, value in self._fixed.items():
            if getattr(self._attributes, name) != value:
                setattr(self._attributes, name, value)
                raise _l.unsupported(f"The application lays its own window out: the attribute {name} cannot change")
        keep_screen("window", bool(flags & _P.FLAG_KEEP_SCREEN_ON))

    def _report_system_ui(self):
        """``OnSystemUiVisibilityChangeListener``: the low-profile, navigation and fullscreen bits once they change on screen."""
        dialog = self._dialog
        if dialog is None or dialog._native is None:
            return
        visible = self._system_ui & (_UI_LOW_PROFILE | _UI_HIDE_NAVIGATION | _UI_FULLSCREEN)
        if visible == self._reported_ui:
            return
        self._reported_ui = visible

        def report():
            if self._on_system_ui is not None and dialog._native is not None:
                self._on_system_ui(visible)
        _post(report)


class _Shown:
    """One presentation of a dialog: the host's reference and the callback it reports to."""

    def __init__(self):
        self.native, self.callback_id, self.closing = None, None, False


class Dialog(Object):
    """``android.app.Dialog``: a window with the plugin's content view, presented by the host.

    ``Dialog(context)`` floats: as large as its content, centred, the screen behind it dimmed; a
    ``NoTitleBar`` theme of ``android.R.style`` covers the screen. Size, place, dim, background and bars
    follow ``getWindow()``. iOS has no Back key: the back gesture (a swipe from the left edge) is reported
    as the Back key going down and up to ``setOnKeyListener``, and cancels a cancelable dialog when the
    listener leaves it; a touch outside the window cancels as ``setCanceledOnTouchOutside`` says. The cancel,
    dismiss and show listeners run after the call that caused them returns, as Android posts them.
    """
    __ayu_requires__ = DIALOG_OPERATIONS + ("scheduler.schedule",)

    def __init__(self, context, themeResId=0):
        themeResId = _l.unbox(themeResId)
        if type(themeResId) is not int:
            raise TypeError("Dialog takes (Context[, int themeResId])")
        theme = _THEMES.get(themeResId)
        if theme is None:
            raise _l.unsupported(f"android.app.Dialog theme {hex(themeResId)} is not one this bridge renders")
        self._scope = _runtime().require()
        self._context, self._content, self._shown = context, None, None
        self._window = Window._new(context, dialog=self, theme=theme)
        self._cancelable, self._cancel_outside = True, theme.floating
        self._on_dismiss = self._on_cancel = self._on_show = self._on_key = None
        self._owner = None

    @staticmethod
    def __ayu_constructs__(arguments):
        return len(arguments) == 1 or (len(arguments) == 2 and (arguments[1] is ... or arguments[1] in _THEMES))

    @property
    def _native(self):
        return None if self._shown is None else self._shown.native

    def getContext(self):
        return self._context

    @returns(Window)
    def getWindow(self):
        _runtime().require(self._scope)
        return self._window

    def getOwnerActivity(self):
        return self._owner

    def setOwnerActivity(self, activity):
        self._owner = activity

    def getVolumeControlStream(self):
        return self._window.getVolumeControlStream()

    def setVolumeControlStream(self, streamType):
        self._window.setVolumeControlStream(streamType)

    def requestWindowFeature(self, featureId):
        return self._window.requestFeature(featureId)

    def create(self):
        _runtime().require(self._scope)
        self._window._install()

    def setContentView(self, view, params=None):
        """``setContentView(View[, LayoutParams])``: the view replaces the content, ``MATCH_PARENT`` both ways by default."""
        runtime = _runtime()
        runtime.require(self._scope)
        if type(view) is int:
            raise _l.unsupported("Dialog.setContentView takes a view; layout resources do not exist here")
        _remote(view, "Dialog.setContentView")
        window = self._window
        window._install()
        decor = window._decor_view
        decor.removeAllViews()
        decor.addView(view, params if params is not None else
                      runtime.jclass("android.widget.FrameLayout$LayoutParams")(_MATCH, _MATCH))
        self._content = view

    def isShowing(self):
        _runtime().require(self._scope)
        shown = self._shown
        return shown is not None and bool(shown.native.isShowing())

    def show(self):
        runtime = _runtime()
        runtime.require(self._scope)
        if self.isShowing():
            return
        if self._shown is not None:
            # The host removed that window without a report (the application was locked or left the screen).
            self._forget(self._shown)
        window, shown = self._window, _Shown()
        window._install()
        config = {"context": self._context, "view": window._decor_view, "window": window._wire()}
        callback = runtime.callback(lambda event: self._event(shown, event))
        config["on_event"], shown.callback_id = callback, callback.callback_id
        try:
            shown.native = runtime.call("ui.present", {"kind": "dialog", "config": config})
        except BaseException:
            self._forget(shown)
            raise
        self._shown = shown
        window._reported_ui = 0
        window._report_system_ui()
        if self._on_show is not None:
            _post(lambda: self._notify(self._on_show))

    def _forget(self, shown):
        """The presentation is over for the host too: nothing more is reported of it."""
        if self._shown is shown:
            self._shown = None
        if shown.callback_id is not None:
            self._scope.callbacks.pop(shown.callback_id, None)
            shown.callback_id = None

    def _notify(self, listener):
        if listener is not None:
            listener(self)

    def _close(self, cancelled):
        _runtime().require(self._scope)
        shown = self._shown
        if shown is None:
            return
        # The host still reports the window's removal; its callback stays until then.
        self._shown, shown.closing = None, True
        shown.native.dismiss()
        # Android: cancel() posts the cancel message, then dismisses, which posts the dismiss message.
        if cancelled:
            _post(lambda: self._notify(self._on_cancel))
        _post(lambda: self._notify(self._on_dismiss))

    def dismiss(self):
        self._close(False)

    def cancel(self):
        self._close(True)

    def onBackPressed(self):
        if self._cancelable:
            self.cancel()

    def _event(self, shown, event):
        """What the host reports of the window on screen: the back gesture, a touch outside it, its removal."""
        if event == "closed":
            # The window left the screen. When the host took it off itself the dialog is dismissed, not cancelled.
            current = self._shown is shown
            self._forget(shown)
            if current and not shown.closing:
                _post(lambda: self._notify(self._on_dismiss))
            return
        if self._shown is not shown:
            return
        if event == "back":
            listener = self._on_key
            if listener is not None:
                # Dialog.dispatchKeyEvent: a listener that takes the key down or up keeps Back from the dialog.
                taken = [bool(listener(self, KeyEvent.KEYCODE_BACK, KeyEvent(action, KeyEvent.KEYCODE_BACK)))
                         for action in (KeyEvent.ACTION_DOWN, KeyEvent.ACTION_UP)]
                if any(taken) or self._shown is not shown:
                    return
            self.onBackPressed()
        elif event == "outside":
            if self._cancelable and self._cancel_outside:
                self.cancel()
        else:
            from ayu_bridge import ProtocolError
            raise ProtocolError("Unknown dialog event")

    def setCancelable(self, flag):
        self._cancelable = bool(flag)

    def setCanceledOnTouchOutside(self, cancel):
        # Android: asking for it makes the dialog cancelable.
        if cancel and not self._cancelable:
            self._cancelable = True
        self._cancel_outside = bool(cancel)

    def setOnDismissListener(self, listener):
        self._on_dismiss = _listener(listener, "onDismiss")

    def setOnCancelListener(self, listener):
        self._on_cancel = _listener(listener, "onCancel")

    def setOnShowListener(self, listener):
        self._on_show = _listener(listener, "onShow")

    def setOnKeyListener(self, listener):
        """``onKey(dialog, keyCode, event)`` for the Back key of the back gesture; no other key reaches a dialog on iOS."""
        self._on_key = _listener(listener, "onKey")


# --- the application's window ---------------------------------------------------------------

@requires(*WINDOW_OPERATIONS)
@with_receiver
@returns(Window)
def _activity_window(context, *args):
    """``Activity.getWindow()``: one object per plugin generation, as the activity has one window."""
    if args:
        raise TypeError("getWindow takes no arguments")
    store = _l.scoped_store("window")
    if "activity" not in store:
        store["activity"] = Window._new(context)
    return store["activity"]


@requires(*WINDOW_OPERATIONS)
@with_receiver
def _activity_find_view(context, *args):
    """``Activity.findViewById``: ``android.R.id.content`` is the window's content parent, here the decor view as
    far as a plugin may use it (a child goes over the application's screen). Any other id names a view of the
    application, which is not reachable."""
    if len(args) != 1:
        raise TypeError("findViewById takes (int id)")
    if _l.unbox(args[0]) != _AndroidId.content:
        raise _l.unsupported("Activity.findViewById finds android.R.id.content only; the application's views are not reachable")
    return _activity_window(context).getDecorView()


def _requested_orientation():
    return _l.scoped_store("window").get("orientation", -1)


def _get_requested_orientation(*args):
    if args:
        raise TypeError("getRequestedOrientation takes no arguments")
    _runtime().require()
    return _requested_orientation()


# ActivityInfo.SCREEN_ORIENTATION_*: what the plugin's own dialogs can be held to.
_ORIENTATIONS = frozenset({-1, 0, 1, 2, 4, 6, 7, 8, 10, 11, 12, 13})


@requires(*DIALOG_OPERATIONS)
def _set_requested_orientation(*args):
    """``Activity.setRequestedOrientation``: real for the plugin's dialogs, which the host holds to the
    orientation while they are on screen. The application's own screens keep theirs: iOS gives the
    orientation to the screen in front, and that is the application's until a dialog covers it."""
    if len(args) != 1:
        raise TypeError("setRequestedOrientation takes one int")
    orientation = _int(args[0], "requestedOrientation")
    if orientation not in _ORIENTATIONS:
        raise _l.unsupported(f"Screen orientation {orientation} cannot be held on an iPhone")
    _runtime().require()
    _l.scoped_store("window")["orientation"] = orientation


def _get_volume_control_stream(*args):
    if args:
        raise TypeError("getVolumeControlStream takes no arguments")
    _runtime().require()
    return _l.scoped_store("window").get("volume_stream", _DEFAULT_STREAM)


def _set_volume_control_stream(*args):
    if len(args) != 1:
        raise TypeError("setVolumeControlStream takes one int")
    _runtime().require()
    _l.scoped_store("window")["volume_stream"] = _volume_stream(args[0])


class ActivityInfo(Object):
    """``android.content.pm.ActivityInfo``: the screen orientation constants."""
    SCREEN_ORIENTATION_UNSET, SCREEN_ORIENTATION_UNSPECIFIED, SCREEN_ORIENTATION_LANDSCAPE = -2, -1, 0
    SCREEN_ORIENTATION_PORTRAIT, SCREEN_ORIENTATION_USER, SCREEN_ORIENTATION_BEHIND, SCREEN_ORIENTATION_SENSOR = 1, 2, 3, 4
    SCREEN_ORIENTATION_NOSENSOR, SCREEN_ORIENTATION_SENSOR_LANDSCAPE, SCREEN_ORIENTATION_SENSOR_PORTRAIT = 5, 6, 7
    SCREEN_ORIENTATION_REVERSE_LANDSCAPE, SCREEN_ORIENTATION_REVERSE_PORTRAIT, SCREEN_ORIENTATION_FULL_SENSOR = 8, 9, 10
    SCREEN_ORIENTATION_USER_LANDSCAPE, SCREEN_ORIENTATION_USER_PORTRAIT, SCREEN_ORIENTATION_FULL_USER = 11, 12, 13
    SCREEN_ORIENTATION_LOCKED = 14

    def __init__(self, *args):
        raise _l.unsupported("android.content.pm.ActivityInfo describes an Android activity")


# --- the window service ---------------------------------------------------------------------

def _metrics():
    """``window.metrics``: the application's window in the unit of ``View.getWidth`` (a density of 1).

    The one source of every display size and density the SDK answers (``display_metrics``): the host
    states the unit model (``density``, pixels per dp, and ``font_scale``, sp per dp) and nothing here
    assumes it.
    """
    from ayu_bridge import ProtocolError
    found = _runtime().call("window.metrics", {})
    number = lambda value: type(value) in (int, float)
    positive = lambda value: number(value) and 0 < value < float("inf")
    if (not isinstance(found, dict)
            or set(found) != {"width", "height", "insets", "visible", "rotation", "refresh_rate", "density", "font_scale"}
            or not all(type(found[key]) is int and found[key] >= 0 for key in ("width", "height"))
            or found["rotation"] not in (0, 1, 2, 3) or not number(found["refresh_rate"])
            or not positive(found["density"]) or not positive(found["font_scale"])
            or not all(isinstance(found[key], list) and len(found[key]) == 4 and all(type(item) is int for item in found[key])
                       for key in ("insets", "visible"))):
        raise ProtocolError("Malformed window metrics")
    return found


def display_metrics(real=False):
    """The ``DisplayMetrics`` of the application's window: the single answer behind ``Resources.getDisplayMetrics()``,
    ``Display.getMetrics``/``getRealMetrics``/``getSize``/``getRealSize``, ``AndroidUtilities.displayMetrics`` and
    ``AndroidUtilities.displaySize``.

    Lengths are in the unit of ``View.getWidth``, touch coordinates and ``AndroidUtilities.dp``: one Android pixel is
    one such unit, so ``density`` is what the host's ``dp`` multiplies by (1) and ``densityDpi`` is ``160 * density``.
    ``scaledDensity`` is ``density * font scale`` as on Android; the font scale is the one ``TextView.setTextSize``
    applies to sp. The size leaves out the home indicator's strip, as Android's leaves out the navigation bar;
    ``real`` is the whole window.
    """
    found = _metrics()
    density = float(found["density"])
    metrics = DisplayMetrics()
    metrics.widthPixels, metrics.heightPixels = found["width"], found["height"] - (0 if real else found["insets"][3])
    metrics.density, metrics.scaledDensity = density, _l.to_float32(density * found["font_scale"])
    metrics.densityDpi, metrics.xdpi, metrics.ydpi = int(round(160 * density)), 160.0 * density, 160.0 * density
    return metrics


class Display(Object):
    """``android.view.Display``: the screen the application is on. Sizes are in the unit of ``View.getWidth``
    and ``AndroidUtilities.dp``, so the density is 1; the size leaves out the home indicator's strip, as
    Android's leaves out the navigation bar, and the real size is the whole window."""
    DEFAULT_DISPLAY, INVALID_DISPLAY = 0, -1

    def __init__(self, *args):
        raise _l.unsupported("A Display comes from WindowManager.getDefaultDisplay()")

    @staticmethod
    def _size(real):
        metrics = display_metrics(real)
        return metrics.widthPixels, metrics.heightPixels

    @staticmethod
    def _point(target, size):
        if target is None:
            raise _l.NullPointerException("outSize")
        target.x, target.y = size

    @staticmethod
    def _fill(target, real):
        if target is None:
            raise _l.NullPointerException("outMetrics")
        metrics = display_metrics(real)
        for name in ("widthPixels", "heightPixels", "density", "scaledDensity", "densityDpi", "xdpi", "ydpi"):
            setattr(target, name, getattr(metrics, name))

    def getDisplayId(self):
        return 0

    def getSize(self, outSize):
        self._point(outSize, self._size(False))

    def getRealSize(self, outSize):
        self._point(outSize, self._size(True))

    def getMetrics(self, outMetrics):
        self._fill(outMetrics, False)

    def getRealMetrics(self, outMetrics):
        self._fill(outMetrics, True)

    def getWidth(self):
        return self._size(False)[0]

    def getHeight(self):
        return self._size(False)[1]

    def getRotation(self):
        """``Surface.ROTATION_*`` of the interface: 0 upright, 1 and 3 the two landscapes."""
        return _metrics()["rotation"]

    def getRefreshRate(self):
        return float(_metrics()["refresh_rate"])


def _overlay_wire(params):
    """``WindowManager.LayoutParams`` of an overlay as the host places it; raises for what it cannot."""
    if not isinstance(params, WindowLayoutParams):
        raise _l.IllegalArgumentException("Params must be WindowManager.LayoutParams")
    flags = _l.i32(_int(params.flags, "flags"))
    if flags & ~_OVERLAY_FLAGS:
        raise _l.unsupported("Window flags without an iOS meaning for an overlay: " + _flag_names(flags & ~_OVERLAY_FLAGS))
    if params.type not in _OVERLAY_TYPES:
        raise _l.unsupported(f"Window type {params.type} is a system window")
    for name in ("width", "height"):
        if _int(getattr(params, name), name) < _WRAP or getattr(params, name) > 100_000:
            raise _l.IllegalArgumentException(f"Invalid window {name}")
    if params.horizontalMargin or params.verticalMargin or params.horizontalWeight or params.verticalWeight:
        raise _l.unsupported("Window margins and weights are not rendered")
    if params.screenBrightness != _P.BRIGHTNESS_OVERRIDE_NONE or params.screenOrientation != -1:
        raise _l.unsupported("An overlay cannot set the screen brightness or orientation")
    focusable = not flags & _P.FLAG_NOT_FOCUSABLE
    if focusable and params.softInputMode & _P.SOFT_INPUT_MASK_ADJUST not in (_P.SOFT_INPUT_ADJUST_UNSPECIFIED, _P.SOFT_INPUT_ADJUST_NOTHING):
        raise _l.unsupported("An overlay does not move for the keyboard")
    if type(params.alpha) not in (int, float):
        raise TypeError("alpha is a float")
    return {
        "width": params.width, "height": params.height, "gravity": _int(params.gravity, "gravity"),
        "x": _int(params.x, "x"), "y": _int(params.y, "y"), "alpha": float(min(1.0, max(0.0, params.alpha))),
        "touchable": not flags & _P.FLAG_NOT_TOUCHABLE,
        # Android: a focusable window takes every touch outside it too, unless FLAG_NOT_TOUCH_MODAL.
        "modal": focusable and not flags & _P.FLAG_NOT_TOUCH_MODAL,
        "in_screen": bool(flags & (_P.FLAG_LAYOUT_IN_SCREEN | _P.FLAG_LAYOUT_NO_LIMITS)),
        "clamp": not flags & _P.FLAG_LAYOUT_NO_LIMITS,
        "keep_screen_on": bool(flags & _P.FLAG_KEEP_SCREEN_ON),
    }


class _WindowService(Object):
    """The window service (``Context.getSystemService("window")``): the display and overlay views.

    An overlay view is placed over the application's screen by its ``WindowManager.LayoutParams``: size,
    gravity, ``x``/``y``, ``FLAG_NOT_TOUCHABLE``, the touch modality of a focusable window and
    ``FLAG_LAYOUT_NO_LIMITS``. Android's overlay types float above other applications too and need the
    overlay permission; on iOS an overlay lives inside the application and needs none.
    """

    def __init__(self, *args):
        raise _l.unsupported("Use Context.getSystemService(Context.WINDOW_SERVICE)")

    @returns(Display)
    def getDefaultDisplay(self):
        _runtime().require()
        return object.__new__(Display)

    @staticmethod
    def _views():
        return _l.scoped_store("window_overlays")

    @staticmethod
    def _keep(view, params):
        """Android makes the window's parameters the view's layout parameters: ``view.getLayoutParams()`` answers them."""
        members = _runtime().require().__dict__.setdefault("instance_members", {})
        if params is None:
            members.pop((view._handle, "getLayoutParams"), None)
        else:
            members[(view._handle, "getLayoutParams")] = lambda: params

    def addView(self, view, params):
        _remote(view, "WindowManager.addView")
        views = self._views()
        if view in views:
            raise _l.IllegalStateException("View has already been added to the window manager.")
        _runtime().call("window.overlay.add", {"view": view, "params": _overlay_wire(params)})
        views[view] = True
        self._keep(view, params)

    def updateViewLayout(self, view, params):
        if _remote(view, "WindowManager.updateViewLayout") not in self._views():
            raise _l.IllegalArgumentException("View not attached to window manager")
        _runtime().call("window.overlay.update", {"view": view, "params": _overlay_wire(params)})
        self._keep(view, params)

    def removeView(self, view):
        views = self._views()
        if _remote(view, "WindowManager.removeView") not in views:
            raise _l.IllegalArgumentException("View not attached to window manager")
        _runtime().call("window.overlay.remove", {"view": view})
        del views[view]
        self._keep(view, None)

    def removeViewImmediate(self, view):
        self.removeView(view)


def _window_service():
    _runtime().require()
    store = _l.scoped_store("window")
    if "service" not in store:
        store["service"] = object.__new__(_WindowService)
    return store["service"]


@requires(*OVERLAY_OPERATIONS)
@returns(_WindowService)
def _get_window_manager(*args):
    """``Activity.getWindowManager()``."""
    if args:
        raise TypeError("getWindowManager takes no arguments")
    return _window_service()


@requires("window.metrics")
@returns(DisplayMetrics)
def _display_metrics(utilities):
    """``AndroidUtilities.displayMetrics``: ``display_metrics()``."""
    return display_metrics()


@requires("window.metrics")
@returns(Point)
def _display_size(utilities):
    """``AndroidUtilities.displaySize``: the size of ``display_metrics()`` as a ``Point``, as ``Display.getSize`` fills it."""
    return Point(*Display._size(False))


@requires("window.metrics")
@returns(DisplayMetrics)
def _resources_display_metrics(*args):
    """``Resources.getDisplayMetrics()``: ``display_metrics()``, the same numbers as every other metrics source."""
    if args:
        raise TypeError("Resources.getDisplayMetrics takes no arguments")
    return display_metrics()


# --- audio ----------------------------------------------------------------------------------

class _OnAudioFocusChangeListener(Object):
    """``AudioManager.OnAudioFocusChangeListener``."""

    def onAudioFocusChange(self, focusChange):
        raise _l.missing_member(type(self), "onAudioFocusChange")


class AudioManager(Object):
    """``android.media.AudioManager``: the stream constants, the media volume and audio focus.

    iOS has one volume an application can read, the output volume of what it plays: that is the
    media stream, in the 16 steps of the volume keys. Nothing lets an application set a volume, read
    the ringer or change the audio mode, so those members are not defined. Audio focus is the
    application's audio session: requesting it activates the session for playback (other applications'
    audio mixes on, as for the bridge's players), an interruption (a call, another application taking
    the output) is reported as a transient loss and its end as a gain.
    """
    STREAM_VOICE_CALL, STREAM_SYSTEM, STREAM_RING, STREAM_MUSIC, STREAM_ALARM, STREAM_NOTIFICATION = 0, 1, 2, 3, 4, 5
    STREAM_DTMF, STREAM_ACCESSIBILITY = 8, 10
    USE_DEFAULT_STREAM_TYPE = -0x80000000
    AUDIOFOCUS_NONE, AUDIOFOCUS_GAIN, AUDIOFOCUS_GAIN_TRANSIENT, AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK = 0, 1, 2, 3
    AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE, AUDIOFOCUS_LOSS, AUDIOFOCUS_LOSS_TRANSIENT = 4, -1, -2
    AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK = -3
    AUDIOFOCUS_REQUEST_FAILED, AUDIOFOCUS_REQUEST_GRANTED, AUDIOFOCUS_REQUEST_DELAYED = 0, 1, 2
    RINGER_MODE_SILENT, RINGER_MODE_VIBRATE, RINGER_MODE_NORMAL = 0, 1, 2
    MODE_INVALID, MODE_CURRENT, MODE_NORMAL, MODE_RINGTONE, MODE_IN_CALL, MODE_IN_COMMUNICATION = -2, -1, 0, 1, 2, 3
    FLAG_SHOW_UI, FLAG_ALLOW_RINGER_MODES, FLAG_PLAY_SOUND, FLAG_REMOVE_SOUND_AND_VIBRATE, FLAG_VIBRATE = 1, 2, 4, 8, 16
    ADJUST_LOWER, ADJUST_SAME, ADJUST_RAISE, ADJUST_MUTE, ADJUST_UNMUTE, ADJUST_TOGGLE_MUTE = -1, 0, 1, -100, 100, 101
    FX_KEY_CLICK, FX_FOCUS_NAVIGATION_UP, FX_FOCUS_NAVIGATION_DOWN, FX_FOCUS_NAVIGATION_LEFT = 0, 1, 2, 3
    FX_FOCUS_NAVIGATION_RIGHT, FX_KEYPRESS_STANDARD, FX_KEYPRESS_SPACEBAR, FX_KEYPRESS_DELETE = 4, 5, 6, 7
    FX_KEYPRESS_RETURN, FX_KEYPRESS_INVALID = 8, 9
    ERROR, ERROR_DEAD_OBJECT, AUDIO_SESSION_ID_GENERATE = -1, -6, 0
    ACTION_AUDIO_BECOMING_NOISY = "android.media.AUDIO_BECOMING_NOISY"
    OnAudioFocusChangeListener = _OnAudioFocusChangeListener
    # The volume keys of an iPhone move the output volume in sixteenths.
    _STEPS = 16

    def __init__(self, *args):
        raise _l.unsupported("Use Context.getSystemService(Context.AUDIO_SERVICE)")

    @staticmethod
    def _music(stream):
        if _int(stream, "streamType") != AudioManager.STREAM_MUSIC:
            raise _l.unsupported("iOS tells an application the media volume only")

    def getStreamMaxVolume(self, streamType):
        self._music(streamType)
        return self._STEPS

    def getStreamMinVolume(self, streamType):
        self._music(streamType)
        return 0

    def getStreamVolume(self, streamType):
        """Real: the output volume in the steps of the volume keys, 0 to 16."""
        self._music(streamType)
        from ayu_bridge import ProtocolError
        found = _runtime().call("audio.volume", {})
        volume = found.get("volume") if isinstance(found, dict) else None
        if type(volume) not in (int, float) or not 0 <= volume <= 1:
            raise ProtocolError("audio.volume must answer a volume from 0 to 1")
        return int(volume * self._STEPS + 0.5)

    def isVolumeFixed(self):
        return False

    def requestAudioFocus(self, listener, streamType=None, durationHint=None):
        """``requestAudioFocus(listener, streamType, durationHint)``: granted when the audio session is active for playback."""
        if streamType is None or durationHint is None:
            raise _l.unsupported("AudioFocusRequest objects are not modelled; use requestAudioFocus(listener, streamType, durationHint)")
        _int(streamType, "streamType")
        if _int(durationHint, "durationHint") not in (1, 2, 3, 4):
            raise _l.IllegalArgumentException("Invalid duration hint")
        change = _listener(listener, "onAudioFocusChange")
        runtime, store = _runtime(), _l.scoped_store("audio_focus")
        arguments = {"gain": True}
        if change is not None:
            def report(focus):
                if store.get("listener") is change:
                    change(focus)
            arguments["on_change"] = callback = runtime.callback(report)
        granted = runtime.call("audio.focus", arguments)
        if type(granted) is not bool:
            from ayu_bridge import ProtocolError
            raise ProtocolError("audio.focus must answer a boolean")
        previous = store.pop("callback", None)
        if previous is not None:
            runtime.require().callbacks.pop(previous, None)
        store["listener"] = change
        if change is not None:
            if granted:
                store["callback"] = callback.callback_id
            else:
                runtime.require().callbacks.pop(callback.callback_id, None)
        return self.AUDIOFOCUS_REQUEST_GRANTED if granted else self.AUDIOFOCUS_REQUEST_FAILED

    def abandonAudioFocus(self, listener):
        """Real: the session's interruptions are no longer reported, and other applications' audio may resume
        unless a player of the bridge still plays."""
        runtime, store = _runtime(), _l.scoped_store("audio_focus")
        runtime.call("audio.focus", {"gain": False})
        previous = store.pop("callback", None)
        if previous is not None:
            runtime.require().callbacks.pop(previous, None)
        store.pop("listener", None)
        return self.AUDIOFOCUS_REQUEST_GRANTED


def _audio_service():
    _runtime().require()
    store = _l.scoped_store("window")
    if "audio" not in store:
        store["audio"] = object.__new__(AudioManager)
    return store["audio"]


def keep_screen(reason, on):
    """One of the plugin's reasons to hold the idle timer off (the window flag, a wake lock) begins or ends."""
    from ayu_bridge import runtime
    reasons = _l.scoped_store("window").setdefault("keep_screen", set())
    held = bool(reasons)
    (reasons.add if on else reasons.discard)(reason)
    if bool(reasons) != held:
        try:
            runtime.call("window.keep_screen_on", {"on": not held})
        except BaseException:
            (reasons.discard if on else reasons.add)(reason)
            raise


def system_service(name):
    """The window and audio services, for ``Context.getSystemService``, on a host with the operations behind them."""
    import _ayu_operations
    needed, service = (OVERLAY_OPERATIONS, _window_service) if name == "window" else (AUDIO_OPERATIONS, _audio_service)
    for operation in needed:
        _ayu_operations.require(operation, f"Context.getSystemService({name})")
    return service()


# --- static inspection ----------------------------------------------------------------------

# Members a preflight may see on each kind of window object. A dialog's decor view is the plugin's own
# FrameLayout, so nothing is checked on it; the window of anything that is not certainly a Dialog is
# held to what the application's window gives.
_ACTIVITY_WINDOW_MEMBERS = frozenset({
    "getDecorView", "peekDecorView", "getAttributes", "setAttributes", "addFlags", "clearFlags", "setFlags", "getContext",
    "getWindowManager", "setFormat", "getVolumeControlStream", "setVolumeControlStream", "hasFeature"})


def _public(cls):
    return frozenset(name for base in cls.__mro__ for name, value in vars(base).items()
                     if not name.startswith("_") and callable(value))


_KIND_MEMBERS = {
    "window": (_ACTIVITY_WINDOW_MEMBERS, "getWindow()"),
    "dialog_window": (_public(Window), "Dialog.getWindow()"),
    "decor": (_public(_ActivityDecorView) | {"equals", "hashCode"}, "getDecorView()"),
    "service": (_public(_WindowService), "getSystemService(window)"),
    "display": (_public(Display), "getDefaultDisplay()"),
    "audio": (_public(AudioManager), "getSystemService(audio)"),
}
_SERVICE_KINDS = {"window": "service", "audio": "audio"}
_MAX_PASSES = 8


def _flag_set(mask):
    return frozenset(name for value, name in _FLAG_NAMES.items() if value & mask)


# Constants a call may name, by the kind of its receiver and the member: the flags each window takes, and
# the keyboard states a dialog's window cannot give.
_SOFT_INPUT = frozenset(name for name in vars(_P) if name.startswith("SOFT_INPUT_")) - {
    "SOFT_INPUT_STATE_VISIBLE", "SOFT_INPUT_STATE_ALWAYS_VISIBLE"}
_ARGUMENT_CONSTANTS = {
    ("window", "addFlags"): ("FLAG_", _flag_set(_ACTIVITY_FLAGS)),
    ("window", "setFlags"): ("FLAG_", _flag_set(_ACTIVITY_FLAGS)),
    ("dialog_window", "addFlags"): ("FLAG_", _flag_set(_REAL_FLAGS | _NATURAL_FLAGS)),
    ("dialog_window", "setFlags"): ("FLAG_", _flag_set(_REAL_FLAGS | _NATURAL_FLAGS)),
    ("dialog_window", "setSoftInputMode"): ("SOFT_INPUT_", _SOFT_INPUT),
}
_OVERLAY_FLAG_NAMES = _flag_set(_OVERLAY_FLAGS)


def _is_dialog_class(node):
    """Whether a callee is certainly ``android.app.Dialog`` by its spelling: ``Dialog``, ``x.Dialog``, ``x["Dialog"]``."""
    if isinstance(node, ast.Name):
        return node.id == "Dialog"
    if isinstance(node, ast.Attribute):
        return node.attr == "Dialog"
    if isinstance(node, ast.Subscript):
        key = node.slice
        return isinstance(key, ast.Constant) and key.value == "Dialog"
    return False


def static_window_uses(tree):
    """What a source does with windows that nothing provides, as labels, sorted.

    The objects are followed by name through the source, without running it: the result of
    ``getWindow()``, ``getDecorView()``, the window and audio services and ``getDefaultDisplay()``,
    through assignments, attributes of ``self``, the plugin's own functions (arguments and results)
    and literal lists. A member read on one of them that its class does not define is reported as
    ``<how it was obtained>.<member>``: this is how the application's decor view stays closed to code
    that walks, searches or draws the application's views. A value that escapes into a container built
    at run time is not followed.
    """
    from .android_compose import SERVICE_NAMES
    # Keep ast.walk's order for the fixed-point binding passes. Most modules never
    # obtain a window or a service and need no flow analysis at all.
    functions, nodes = {}, []
    needs_flow = False
    entry_points = {"getWindow", "getDecorView", "peekDecorView", "getWindowManager", "getDefaultDisplay",
                    "getSystemService", "hideSoftInputFromWindow", "LayoutParams"}
    for node in ast.walk(tree):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            functions.setdefault(node.name, []).append(node)
        if isinstance(node, (ast.Assign, ast.AnnAssign, ast.AugAssign, ast.NamedExpr, ast.For, ast.comprehension,
                             ast.Return, ast.Call, ast.ImportFrom, ast.Attribute)):
            nodes.append(node)
        if not needs_flow and isinstance(node, ast.Call):
            name = getattr(node.func, "attr", None) or getattr(node.func, "id", None)
            # A jclass lookup can give WindowManager.LayoutParams a local alias.
            if name in entry_points or (node.args and isinstance(node.args[0], ast.Constant)
                                        and node.args[0].value == "android.view.WindowManager$LayoutParams"):
                needs_flow = True
    if not needs_flow:
        return []
    names, returns_kind, dialog_classes = {}, {}, set()
    return_owner = {}

    def own(node, owner):
        """The innermost function of every ``return``."""
        for child in ast.iter_child_nodes(node):
            if isinstance(child, (ast.FunctionDef, ast.AsyncFunctionDef)):
                own(child, child.name)
            elif isinstance(child, ast.Lambda):
                own(child, None)
            else:
                if isinstance(child, ast.Return) and owner is not None:
                    return_owner[id(child)] = owner
                own(child, owner)

    own(tree, None)
    # Telegram's sheet has a window of its own with nothing but its decor view's visibility (``telegram_sheets``).
    from .telegram_sheets import _SheetDecor, _SheetWindow
    kind_members = dict(_KIND_MEMBERS, sheet_window=(_public(_SheetWindow), "BottomSheet.getWindow()"),
                        sheet_decor=(_public(_SheetDecor), "BottomSheet.getWindow().getDecorView()"))
    sheet_classes = set()
    # Names bound to the Dialog class: ``X = jclass("android.app.Dialog")``, ``from android.app import Dialog as X``.
    overlay_params_classes = set()
    for node in nodes:
        if isinstance(node, ast.ImportFrom) and node.module == "android.app":
            dialog_classes.update(alias.asname or alias.name for alias in node.names if alias.name == "Dialog")
        elif isinstance(node, ast.ImportFrom) and node.module == "org.telegram.ui.ActionBar":
            sheet_classes.update(alias.asname or alias.name for alias in node.names if alias.name == "BottomSheet")
        elif isinstance(node, ast.Assign) and isinstance(node.value, ast.Call) and node.value.args:
            argument = node.value.args[0]
            if isinstance(argument, ast.Constant) and argument.value == "android.app.Dialog":
                dialog_classes.update(ast.unparse(target) for target in node.targets)
            elif isinstance(argument, ast.Constant) and argument.value == "org.telegram.ui.ActionBar.BottomSheet":
                sheet_classes.update(ast.unparse(target) for target in node.targets)
            elif isinstance(argument, ast.Constant) and argument.value == "android.view.WindowManager$LayoutParams":
                overlay_params_classes.update(ast.unparse(target) for target in node.targets)

    def key(node):
        """The name a value is followed by: a variable, or an attribute of anything (``self.window``, ``cls.wm``)."""
        if isinstance(node, ast.Name):
            return node.id
        if isinstance(node, ast.Attribute):
            return "." + node.attr
        return None

    def service_name(call):
        argument = call.args[-1] if call.args else None
        if isinstance(argument, ast.Constant) and isinstance(argument.value, str):
            return argument.value
        constant = getattr(argument, "attr", None) or getattr(argument, "id", None) or ""
        return SERVICE_NAMES.get(constant, constant[:-len("_SERVICE")].lower()) if constant.endswith("_SERVICE") else None

    def kind(node):
        if isinstance(node, (ast.Name, ast.Attribute)):
            return names.get(key(node))
        if isinstance(node, ast.IfExp):
            return kind(node.body) or kind(node.orelse)
        if isinstance(node, ast.BoolOp):
            return next((found for found in map(kind, node.values) if found), None)
        if isinstance(node, ast.NamedExpr):
            return kind(node.value)
        if isinstance(node, (ast.List, ast.Tuple)):
            found = next((item for item in map(kind, node.elts) if item), None)
            return found and (found if found.startswith("list:") else "list:" + found)
        if isinstance(node, ast.Subscript):
            found = kind(node.value)
            return found[5:] if found and found.startswith("list:") else None
        if not isinstance(node, ast.Call):
            return None
        function = node.func
        if _is_dialog_class(function) or dialog_classes and ast.unparse(function) in dialog_classes:
            return "dialog"
        if sheet_classes and ast.unparse(function) in sheet_classes:
            return "sheet"
        if sheet_classes and isinstance(function, ast.Attribute) and function.attr == "Builder" and ast.unparse(function.value) in sheet_classes:
            return "sheet_builder"
        if isinstance(function, ast.Attribute) and function.attr == "LayoutParams" and "WindowManager" in ast.unparse(function.value):
            return "overlay_params"
        if overlay_params_classes and ast.unparse(function) in overlay_params_classes:
            return "overlay_params"
        name = function.attr if isinstance(function, ast.Attribute) else function.id if isinstance(function, ast.Name) else None
        if name == "list" and node.args:
            return kind(node.args[0])
        receiver = kind(function.value) if isinstance(function, ast.Attribute) else None
        if name in ("create", "show") and receiver == "sheet_builder":
            return "sheet"
        if name == "getWindow":
            return {"dialog": "dialog_window", "sheet": "sheet_window"}.get(receiver, "window")
        if name in ("getDecorView", "peekDecorView"):
            return {"dialog_window": "dialog_decor", "sheet_window": "sheet_decor"}.get(receiver, "decor")
        if name == "getRootView" and receiver in ("decor", "dialog_decor"):
            return receiver
        if name == "getWindowManager":
            return "service"
        if name == "getSystemService":
            return _SERVICE_KINDS.get(service_name(node))
        if name == "getDefaultDisplay":
            return "display"
        if name in returns_kind:
            return returns_kind[name]
        return None

    def bind(target, found):
        if isinstance(target, (ast.Tuple, ast.List)):
            return False
        name = key(target)
        if name is None or names.get(name) == found:
            return False
        # Two kinds under one name: the stricter of a dialog's and another window's objects stays.
        if name in names and {names[name], found} in ({"dialog_window", "window"}, {"dialog_decor", "decor"},
                                                      {"sheet_window", "window"}, {"sheet_decor", "decor"}):
            found = "window" if "window" in (names[name], found) else "decor"
            if names[name] == found:
                return False
        elif name in names and {names[name], found} in ({"sheet", "dialog"}, {"sheet_window", "dialog_window"},
                                                        {"sheet_decor", "dialog_decor"}, {"sheet", "sheet_builder"}):
            # A sheet's window has the fewest members: what is not certain to be a dialog is checked as a sheet.
            # A builder under a sheet's name has no window at all (``getWindow`` raises on it, as on Android).
            found = next(item for item in sorted((names[name], found)) if item.startswith("sheet"))
            if names[name] == found:
                return False
        names[name] = found
        return True

    for _ in range(_MAX_PASSES):
        changed = False
        for node in nodes:
            if isinstance(node, ast.Assign):
                found = kind(node.value)
                if found:
                    for target in node.targets:
                        changed |= bind(target, found)
            elif isinstance(node, (ast.AnnAssign, ast.NamedExpr)) and node.value is not None:
                found = kind(node.value)
                if found:
                    changed |= bind(node.target, found)
            elif isinstance(node, (ast.For, ast.comprehension)):
                found = kind(node.iter)
                if found and found.startswith("list:"):
                    changed |= bind(node.target, found[5:])
            elif isinstance(node, ast.Return) and node.value is not None:
                found, name = kind(node.value), return_owner.get(id(node))
                if found and name is not None and returns_kind.get(name) != found:
                    returns_kind[name] = found
                    changed = True
            elif isinstance(node, ast.Call):
                function = node.func
                name = function.attr if isinstance(function, ast.Attribute) else function.id if isinstance(function, ast.Name) else None
                for definition in functions.get(name, ()):
                    parameters = [item.arg for item in definition.args.posonlyargs + definition.args.args]
                    if isinstance(function, ast.Attribute) and parameters and parameters[0] in ("self", "cls"):
                        parameters = parameters[1:]
                    for parameter, argument in zip(parameters, node.args):
                        found = kind(argument)
                        if found:
                            changed |= bind(ast.Name(id=parameter), found)
                    for keyword in node.keywords:
                        found = keyword.arg and kind(keyword.value)
                        if found:
                            changed |= bind(ast.Name(id=keyword.arg), found)
        if not changed:
            break

    # Names are followed through the whole source. A function's own local that it only ever assigns something
    # else (and that is no parameter of it) is not the window object another function calls by that name.
    shadowed = set()
    for definition in (item for group in functions.values() for item in group):
        own_nodes, pending = [], list(definition.body)
        while pending:
            item = pending.pop()
            own_nodes.append(item)
            if not isinstance(item, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda, ast.ClassDef)):
                pending.extend(ast.iter_child_nodes(item))
        arguments = definition.args
        taken = {item.arg for item in arguments.posonlyargs + arguments.args + arguments.kwonlyargs + [arguments.vararg, arguments.kwarg] if item}
        taken |= {name for item in own_nodes if isinstance(item, (ast.Global, ast.Nonlocal)) for name in item.names}
        stored, plain = {}, {}
        for item in own_nodes:
            if isinstance(item, ast.Name) and isinstance(item.ctx, ast.Store):
                stored[item.id] = stored.get(item.id, 0) + 1
            elif isinstance(item, ast.Assign) and all(isinstance(target, ast.Name) for target in item.targets) and not kind(item.value):
                for target in item.targets:
                    plain[target.id] = plain.get(target.id, 0) + 1
        local = {name for name, count in plain.items() if name not in taken and stored.get(name) == count}
        shadowed.update(id(item) for item in own_nodes if isinstance(item, ast.Name) and item.id in local)

    found = set()
    for node in nodes:
        if not isinstance(node, ast.Attribute) or node.attr.startswith("_"):
            continue
        if id(node.value) in shadowed:
            continue
        entry = kind_members.get(kind(node.value))
        if entry is not None and node.attr not in entry[0]:
            found.add(f"{entry[1]}.{node.attr}"[:96])
    def constants(node, prefix):
        return {name for item in ast.walk(node) for name in (getattr(item, "attr", None) or getattr(item, "id", None),)
                if isinstance(name, str) and name.startswith(prefix)}

    for node in nodes:
        if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute):
            receiver = kind(node.func.value)
            entry = _ARGUMENT_CONSTANTS.get((receiver, node.func.attr))
            if entry is not None:
                for argument in node.args[:1]:
                    for name in sorted(constants(argument, entry[0]) - entry[1]):
                        found.add(f"{kind_members[receiver][1]}.{node.func.attr}({name})")
        elif isinstance(node, (ast.Assign, ast.AugAssign)):
            for target in (node.targets if isinstance(node, ast.Assign) else [node.target]):
                if isinstance(target, ast.Attribute) and target.attr == "flags" and kind(target.value) == "overlay_params":
                    for name in sorted(constants(node.value, "FLAG_") - _OVERLAY_FLAG_NAMES):
                        found.add(f"WindowManager.LayoutParams.flags({name})")
    # Each way to a window names the operations behind it (``_ayu_operations.SERVICES``).
    for node in nodes:
        if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute) and node.func.attr in ("getWindow", "getDecorView"):
            if kind(node) in ("window", "decor"):
                found.add(node.func.attr + "()")
        elif isinstance(node, ast.Attribute) and node.attr == "draw" and id(node.value) not in shadowed and kind(node.value) == "decor":
            found.add("getDecorView().draw()")
        elif (isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute)
              and node.func.attr == "hideSoftInputFromWindow" and node.func.attr not in functions):
            # ``InputMethodManager``: the receiver is a service object static inspection rarely names.
            found.add("hideSoftInputFromWindow()")
    return sorted(found)


# --- ViewTreeObserver ----------------------------------------------------------------------
SCROLL_OPERATIONS = ("ui.scroll_watch",)


class _OnScrollChangedListener(Object):
    def onScrollChanged(self):
        raise _l.missing_member(type(self), "onScrollChanged")


def _scroll_changed(view):
    """Something scrolled in the tree ``view`` is in: its listeners hear it in the order they were added."""
    entry = _l.scoped_store("scroll_listeners").get(getattr(view, "_handle", None))
    for listener in list(entry["listeners"]) if entry else ():
        if isinstance(listener, _OnScrollChangedListener):
            listener.onScrollChanged()
        else:
            listener()


class ViewTreeObserver(Object):
    """``View.getViewTreeObserver()``: the scroll listeners of the tree the view is in. A listener added through
    a view follows that view into whatever tree it is put, as Android merges a detached view's observer into its
    window's. The host tells of a scroll once per turn of its main loop. Layout, pre-draw, draw, focus and
    touch-mode listeners are not served."""
    OnScrollChangedListener = _OnScrollChangedListener

    def __init__(self, *args):
        raise _l.unsupported("ViewTreeObserver has no public constructor")

    @classmethod
    def _of(cls, view):
        observer = object.__new__(cls)
        observer._view = view
        return observer

    def isAlive(self):
        return True

    def _entry(self):
        return _l.scoped_store("scroll_listeners").setdefault(self._view._handle, {"listeners": [], "callback": None})

    def addOnScrollChangedListener(self, listener):
        from ayu_bridge import runtime
        if not isinstance(listener, _OnScrollChangedListener) and not callable(listener):
            raise TypeError("addOnScrollChangedListener takes a ViewTreeObserver.OnScrollChangedListener")
        entry = self._entry()
        if entry["callback"] is None:
            entry["callback"] = runtime.callback(_scroll_changed)
        if not entry["listeners"]:
            runtime.call("ui.scroll_watch", {"view": self._view, "callback": entry["callback"]})
        entry["listeners"].append(listener)

    def removeOnScrollChangedListener(self, victim):
        from ayu_bridge import runtime
        entry = self._entry()
        for index, listener in enumerate(entry["listeners"]):
            if listener is victim:
                del entry["listeners"][index]
                if not entry["listeners"]:
                    runtime.call("ui.scroll_watch", {"view": self._view, "callback": None})
                return


def _view_tree_observer(view, *args):
    if args:
        raise TypeError("getViewTreeObserver takes no arguments")
    from ayu_bridge import runtime
    runtime.require()
    return ViewTreeObserver._of(view)


_view_tree_observer.__ayu_receiver__, _view_tree_observer.__ayu_requires__ = True, SCROLL_OPERATIONS


@returns("java.util.Locale")
def _configuration_locale(configuration):
    return configuration.getLocales().get(0)


# Members of the host's classes served here.
HOST_MEMBERS = {
    "android.content.Context": {
        "getWindow": _activity_window, "getWindowManager": _get_window_manager, "findViewById": _activity_find_view,
        "getRequestedOrientation": _get_requested_orientation, "setRequestedOrientation": _set_requested_orientation,
        "getVolumeControlStream": _get_volume_control_stream, "setVolumeControlStream": _set_volume_control_stream,
    },
    "org.telegram.messenger.AndroidUtilities": {"displayMetrics": HostField(_display_metrics),
                                                "displaySize": HostField(_display_size),
                                                "hideKeyboard": _hide_keyboard},
    "android.content.res.Resources": {"getDisplayMetrics": _resources_display_metrics},
    "android.content.res.Configuration": {"locale": HostField(_configuration_locale)},
}
HOST_MEMBERS.update({name: {"getWindowToken": _view_window_token, "getViewTreeObserver": _view_tree_observer} for name in _VIEW_CLASSES})
# ``ScrollView`` is a ``FrameLayout``: its nested ``LayoutParams`` is the one it inherits.
HOST_MEMBERS.setdefault("android.widget.ScrollView", {})["LayoutParams"] = HostField(
    lambda receiver: receiver._runtime.jclass("android.widget.FrameLayout$LayoutParams"))

CLASSES = _l.register({
    "android.app.Dialog": Dialog,
    "android.view.Window": Window,
    "android.view.KeyEvent": KeyEvent,
    "android.view.KeyCharacterMap": KeyCharacterMap,
    "android.view.Display": Display,
    "android.view.PixelCopy": PixelCopy,
    "android.view.PixelCopy$OnPixelCopyFinishedListener": _OnPixelCopyFinishedListener,
    "android.view.View$OnSystemUiVisibilityChangeListener": _OnSystemUiVisibilityChangeListener,
    "android.view.ViewTreeObserver": ViewTreeObserver,
    "android.view.ViewTreeObserver$OnScrollChangedListener": _OnScrollChangedListener,
    "android.media.AudioManager": AudioManager,
    "android.media.AudioManager$OnAudioFocusChangeListener": _OnAudioFocusChangeListener,
    "android.content.pm.ActivityInfo": ActivityInfo,
    "android.util.AndroidRuntimeException": AndroidRuntimeException,
    "android.R": _AndroidR,
    "android.R$style": _AndroidStyle,
    "android.R$id": _AndroidId,
})
