"""Exact instance calls on a plugin's own iOS-backed objects, before wire conversion."""

import _ayu_javalib
import _ayu_xposed_helpers as helpers
from _ayu_ui_view import SIGNATURES as VIEW
from _ayu_ui_text import SIGNATURES as TEXT
from _ayu_ui_layout import SIGNATURES as LAYOUT
from _ayu_ui_widgets import SIGNATURES as WIDGETS
from _ayu_ui_web import SIGNATURES as WEB


SIGNATURES = (*VIEW, *TEXT, *LAYOUT, *WIDGETS, *WEB)
_METHODS = frozenset((owner, name) for owner, name, _, _ in SIGNATURES)
_NAMES = frozenset(name for _, name in _METHODS)


def declared(cls, name):
    return name in _NAMES and any((owner, name) in _METHODS and _supported(cls, owner, name)
                                  for owner in _classes(cls))


def _supported(cls, owner, name):
    # Android ancestry alone doesn't imply the host implements a member on a
    # particular control. Don't let a replacement hide an unsupported call.
    if owner == 'android.widget.TextView':
        if cls in ('android.widget.CheckBox', 'android.widget.Switch'):
            return name in ('setText', 'getText', 'setTextColor', 'setTextSize', 'getTextSize')
        editable = cls in ('android.widget.EditText', 'org.telegram.ui.Components.EditTextBoldCursor')
        if name in ('setAllCaps', 'isAllCaps'):
            return not editable
        if name in ('setInputType', 'setImeOptions', 'setCursorVisible', 'isCursorVisible',
                    'getSelectionStart', 'getSelectionEnd'):
            return editable
    if owner == 'android.widget.ProgressBar' and cls == 'android.widget.SeekBar':
        return name in ('setMax', 'getMax', 'setProgress', 'getProgress', 'setProgressTintList',
                        'setProgressBackgroundTintList')
    if owner == 'android.view.ViewGroup':
        if cls == 'android.webkit.WebView':
            return False
        if cls in ('android.widget.ScrollView', 'android.widget.HorizontalScrollView'):
            return name not in ('setClipChildren', 'getClipChildren')
        if cls == 'android.widget.RelativeLayout' and name == 'requestDisallowInterceptTouchEvent':
            return False
    return True


def targets(Target, HookPoint, Contract):
    seen = set()
    for owner, name, params, result in SIGNATURES:
        key = owner, name, params
        if key in seen:
            raise ValueError(f"duplicate UI hook {key}")
        seen.add(key)
        yield Target(owner, name, params, result, HookPoint(f"python.ui.{owner}.{name}", None))


def _classes(name):
    return (name, *_ayu_javalib.ANDROID_SUPERCLASSES.get(name, ()))


_SUBTYPES = {
    'android.view.ViewGroup$LayoutParams': frozenset('android.widget.' + cls + '$LayoutParams'
        for cls in ('LinearLayout', 'FrameLayout', 'RelativeLayout', 'GridLayout')),
    'android.graphics.ColorFilter': {'android.graphics.PorterDuffColorFilter', 'android.graphics.ColorMatrixColorFilter'},
    'android.graphics.drawable.Drawable': frozenset('android.graphics.drawable.' + cls
        for cls in ('ColorDrawable', 'GradientDrawable', 'BitmapDrawable', 'ShapeDrawable', 'StateListDrawable',
                    'RippleDrawable', 'LayerDrawable', 'ClipDrawable')),
}


def _matches(kind, value):
    from ayu_bridge import RemoteObject, DynamicProxy
    if isinstance(value, RemoteObject):
        value._runtime.require(value._scope)
        return (kind in _classes(value._class_name) or kind == 'java.lang.Object'
                or value._class_name in _SUBTYPES.get(kind, ()))
    if isinstance(value, DynamicProxy):
        return kind in value._ayu_interfaces
    if kind == 'int[]':
        return isinstance(value, (list, tuple)) and all(helpers._matches('int', v) for v in value)
    return helpers._matches(kind, value)


def _accepts(target, args):
    return len(target.parameters) == len(args) and all(
        _matches(kind, value) for kind, value in zip(target.parameters, args))


def validate(target, receiver, args):
    from _ayu_javalib import java_lang
    from ayu_bridge import RemoteObject
    if receiver is None:
        raise java_lang.NullPointerException('null receiver')
    if (not isinstance(receiver, RemoteObject) or target.class_name not in _classes(receiver._class_name)
            or not _supported(receiver._class_name, target.class_name, target.method)):
        raise java_lang.IllegalArgumentException('wrong UI receiver')
    receiver._runtime.require(receiver._scope)
    if not _accepts(target, args):
        raise java_lang.IllegalArgumentException('wrong UI arguments')


def invoke(receiver, name, args, original, selected=None):
    import _ayu_xposed as core
    if selected is None:
        if name not in _NAMES:
            return original(args)
        for owner in _classes(receiver._class_name):
            if (owner, name) not in _METHODS or not _supported(receiver._class_name, owner, name):
                continue
            candidates = core.mapped(owner, name)
            if not candidates or not candidates[0].point.name.startswith('python.ui.'):
                continue
            matches = [target for target in candidates if _accepts(target, args)]
            if matches:
                # An ambiguous null is not evidence for any particular overload.
                if len(matches) != 1:
                    return original(args)
                selected = matches[0]
                break
    if selected is None or not core.hook_count(selected):
        return original(args)

    def checked(changed):
        validate(selected, receiver, changed)
        return original(changed)

    return core.fire(selected, receiver, list(args), original=checked).getResultOrThrowable()
