"""Android settings rows.

The row classes are the Android SDK's dataclasses: construction validates
nothing, attributes are mutable, ``type`` holds the Android row type. The wire
descriptor is built the way the Kotlin host reads a row (``toString`` on texts,
truthiness for a switch default, incomplete rows dropped) and then mapped to
the native renderer's row types.
"""
from __future__ import annotations

import inspect
import json
import unicodedata
from dataclasses import InitVar, dataclass, field
from typing import Any, Callable, List

import _ayu_javalib
from ayu_bridge import MAX_RESULT_BYTES, BridgeError, RemoteObject, UnsupportedAPI, WireTarget, runtime, void

TYPE_SWITCH = "switch"
TYPE_INPUT = "input"
TYPE_SELECTOR = "selector"
TYPE_HEADER = "header"
TYPE_DIVIDER = "divider"
TYPE_TEXT = "text"
TYPE_EDIT_TEXT = "edit_text"
TYPE_CUSTOM = "custom"
MAX_KEY_BYTES = 256
MAX_ROWS = 256
# Sub-fragment pages whose row callbacks stay registered; older pages expire.
MAX_OPEN_PAGES = 8
# Android's default EditText length limit: what the Kotlin host falls back to for a ``max_length`` it cannot read as an int.
_EDIT_TEXT_MAX_LENGTH = 256
_CALLBACKS = ("on_click", "on_change", "on_long_click", "create_sub_fragment")
_OMITTED = object()


class _Row:
    """Serialization shared by the row dataclasses; rows stay bound to their plugin."""

    def __post_init__(self):
        self._ayu_scope = runtime.require()

    def to_bridge(self):
        scope = runtime.require(getattr(self, "_ayu_scope", None))
        descriptor = _descriptor(self)
        if descriptor is None:
            raise TypeError(f"{type(self).__name__} setting is incomplete and would be dropped by Android")
        return _Descriptor(scope, descriptor).to_bridge()


@dataclass
class Switch(_Row):
    key: str | None = _OMITTED
    text: str | None = _OMITTED
    default: bool | None = _OMITTED
    subtext: str = None
    icon: str = None
    on_change: Callable[[bool], None] | Callable[[Any, bool], None] = field(default=None, compare=False, repr=False)
    type: str = field(default=TYPE_SWITCH, init=False)
    on_long_click: Callable[[Any], None] = field(default=None, compare=False, repr=False)
    link_alias: str = None
    get_value: InitVar[Callable[[], bool] | None] = field(default=None, kw_only=True)
    enabled: InitVar[bool] = field(default=True, kw_only=True)

    def __post_init__(self, get_value, enabled):
        # Only the live-value extension can omit key/default. Explicit None is
        # still a supplied SDK argument; Android drops incomplete rows later.
        if self.text is _OMITTED or (get_value is None and (self.key is _OMITTED or self.default is _OMITTED)):
            raise TypeError("Switch requires text and either key and default or get_value")
        if self.key is _OMITTED:
            self.key = None
        if self.default is _OMITTED:
            self.default = None
        super().__post_init__()
        if type(enabled) is not bool:
            raise TypeError("enabled must be a boolean")
        self.get_value = get_value
        self.enabled = enabled


@dataclass
class Selector(_Row):
    key: str
    text: str
    default: int
    items: List[str]
    icon: str = None
    on_change: Callable[[int], None] = field(default=None, compare=False, repr=False)
    type: str = field(default=TYPE_SELECTOR, init=False)
    on_long_click: Callable[[Any], None] = field(default=None, compare=False, repr=False)
    link_alias: str = None


@dataclass
class Input(_Row):
    key: str
    text: str
    default: str = ""
    subtext: str = None
    icon: str = None
    on_change: Callable[[str], None] = field(default=None, compare=False, repr=False)
    type: str = field(default=TYPE_INPUT, init=False)
    on_long_click: Callable[[Any], None] = field(default=None, compare=False, repr=False)
    link_alias: str = None
    enabled: InitVar[bool] = field(default=True, kw_only=True)

    def __post_init__(self, enabled):
        super().__post_init__()
        # The read-only form displays a supplied value even before any settings
        # have been stored. Keep it out of the Android dataclass field list.
        if type(enabled) is not bool or (not enabled and not self.default):
            raise TypeError("A read-only Input requires a nonempty default and a boolean enabled flag")
        self.enabled = enabled


@dataclass
class Text(_Row):
    text: str
    subtext: str = None
    icon: str = None
    accent: bool = False
    red: bool = False
    on_click: Callable[[Any], None] = field(default=None, compare=False, repr=False)
    create_sub_fragment: Callable[[], List[Any]] = field(default=None, compare=False, repr=False)
    type: str = field(default=TYPE_TEXT, init=False)
    on_long_click: Callable[[Any], None] = field(default=None, compare=False, repr=False)
    link_alias: str = None


@dataclass
class Header(_Row):
    text: str
    type: str = field(default=TYPE_HEADER, init=False)


@dataclass
class Divider(_Row):
    text: str = None
    type: str = field(default=TYPE_DIVIDER, init=False)


@dataclass
class EditText(_Row):
    key: str
    hint: str
    default: str = ""
    multiline: bool = False
    max_length: int = 256
    mask: str = None
    on_change: Callable[[str], None] = field(default=None, compare=False, repr=False)
    type: str = field(default=TYPE_EDIT_TEXT, init=False)


@dataclass
class Custom(_Row):
    type: str = field(default=TYPE_CUSTOM, init=False)
    item: Any = field(default=None, compare=False, repr=False)
    view: Any = field(default=None, compare=False, repr=False)
    factory: Any = field(default=None, compare=False, repr=False)
    factory_args: Any = field(default=None, compare=False, repr=False)
    on_click: Callable[[Any], None] = field(default=None, compare=False, repr=False)
    on_long_click: Callable[[Any], None] = field(default=None, compare=False, repr=False)
    create_sub_fragment: Callable[[], List[Any]] = field(default=None, compare=False, repr=False)
    link_alias: str = None

    def __post_init__(self):
        super().__post_init__()
        if self.item is None and self.view is None and self.factory is None:
            raise ValueError("Either item or view or factory must be provided")
        # The settings screen has no adapter that hosts an Android UItem, View
        # or CustomSetting.Factory inside a row.
        raise UnsupportedAPI("Custom Android settings require a native view adapter")


class SimpleSettingFactory:
    def __init__(self, create_view, bind_view, *, is_clickable=False, is_shadow=False,
                 create_item=None, on_click=None, on_long_click=None,
                 attached_view=None, equals=None, content_equals=None):
        runtime.require()
        raise UnsupportedAPI("Android setting factories require a native view adapter")


def _text(value):
    """Kotlin reads row texts with ``toString``; a missing attribute stays absent."""
    if value is None:
        return None
    if isinstance(value, RemoteObject):
        raise UnsupportedAPI("A native object cannot be used as setting text")
    return str(value)


def _flag(value):
    try:
        return bool(value)
    except Exception:
        return False


def _max_length(value):
    """``max_length`` as the Kotlin host reads it (``PyObjectUtils.getInt(..., 256)``).

    A Java int, in UTF-16 units; zero or less means no limit (Android installs the
    ``InputFilter.LengthFilter`` only above zero). A value that is not an int falls back to 256.
    """
    value = _ayu_javalib.unbox(value)
    if type(value) is not int or not -2 ** 31 <= value < 2 ** 31:
        return _EDIT_TEXT_MAX_LENGTH
    return value


def _key(value):
    key = _text(value)
    if key is not None and (not key or len(key.encode("utf-8")) > MAX_KEY_BYTES):
        raise ValueError("A setting key must be nonempty and at most 256 UTF-8 bytes")
    return key


@dataclass
class _Opener:
    identifier: str
    root: set | None = None


@dataclass
class _Page:
    path: tuple[_Opener, ...]
    callbacks: set


def _remember_page(scope, path, callbacks):
    # A pushed controller keeps its original opener even when the underlying
    # controller reloads. Transfer that ID out of the root's replacement set
    # while a recent page uses it. Other root listeners still expire normally.
    pages = scope.java_stores.setdefault("settings_pages", [])
    opener = path[-1]
    if opener.identifier in scope.settings_callbacks:
        opener.root = scope.settings_callbacks
        opener.root.remove(opener.identifier)
    pages.append(_Page(path, callbacks))
    if len(pages) > MAX_OPEN_PAGES:
        old = pages.pop(0)
        pinned = {entry.identifier for page in pages for entry in page.path}
        for identifier in old.callbacks - pinned:
            scope.callbacks.pop(identifier, None)
        for entry in old.path:
            if entry.identifier in pinned:
                continue
            if entry.root is scope.settings_callbacks:
                # Still reachable from the current root.
                entry.root.add(entry.identifier)
            elif not any(entry.identifier in page.callbacks for page in pages):
                scope.callbacks.pop(entry.identifier, None)


def _sub_fragment(function, ancestors):
    """Register a reloadable page factory at encoding time."""
    def rows():
        scope = runtime.require()
        # Factory and iterator side effects (e.g. timers) belong to the plugin.
        # Only references allocated for the returned descriptors belong to us.
        settings = android_rows(function())
        callbacks = set()
        try:
            wire = [runtime.encode(row.register(callbacks, path)) for row in settings]
            if len(json.dumps(wire, allow_nan=False, separators=(",", ":"))) > MAX_RESULT_BYTES:
                raise BridgeError("RESOURCE_LIMIT", "Callback result is too large")
        except BaseException:
            for identifier in callbacks:
                scope.callbacks.pop(identifier, None)
            raise
        _remember_page(scope, path, callbacks)
        return WireTarget(wire)

    reference = runtime.callback(rows)
    # Repeated reloads of a leaf should still allow a back navigation to its
    # parent. Keep only IDs along a bounded path, never the parent rows.
    path = (ancestors + (_Opener(reference.callback_id),))[-MAX_OPEN_PAGES:]
    return reference


def _switch_listener(listener):
    # Prefer the SDK's single argument, including lambdas with captured defaults.
    # Bind before delivery so a TypeError inside the listener never retries it.
    try:
        signature = inspect.signature(listener)
    except (ValueError, TypeError):
        return listener
    try:
        signature.bind(True)
    except TypeError:
        signature.bind(None, True)
        return lambda checked: listener(None, checked)
    return listener


def _descriptor(row, *, searching=False):
    """The native row descriptor of one Android row object, or None when Android drops it."""
    def get(name, default=None):
        value = getattr(row, name, default)
        if name in _CALLBACKS and value is not None and not callable(value):
            raise TypeError(f"{name} must be callable")
        return value

    kind = _text(get("type"))
    if kind is None:
        return None
    key, text = _key(get("key")), _text(get("text"))
    default = get("default")
    result = None
    if kind == TYPE_HEADER:
        if text is not None:
            result = {"type": "Header", "text": text}
    elif kind == TYPE_DIVIDER:
        result = {"type": "Divider", "text": text}
    elif kind == TYPE_SWITCH:
        getter = get("get_value")
        if text is not None and (getter is not None or (key is not None and default is not None)):
            listener = get("on_change")
            result = {"type": "Switch", "key": key, "text": text, "subtext": _text(get("subtext"))}
            if getter is not None:
                if not callable(getter):
                    raise TypeError("get_value must be callable")
                if not searching:
                    result["current_value"] = bool(getter())
                if key is None and listener is None:
                    result["enabled"] = False
            else:
                result["default"] = _flag(default)
            if listener is not None and not searching:
                result["on_change"] = void(_switch_listener(listener))
    elif kind == TYPE_SELECTOR:
        items = get("items")
        if (key is not None and text is not None and default is not None
                and isinstance(items, (list, tuple)) and items and all(isinstance(item, str) for item in items)):
            result = {"type": "Selector", "key": key, "text": text, "default": int(default),
                      "items": list(items), "on_change": void(get("on_change"))}
    elif kind == TYPE_INPUT:
        if key is not None and text is not None:
            result = {"type": "Input", "key": key, "text": text, "default": "" if default is None else str(default),
                      "subtext": _text(get("subtext")), "on_change": void(get("on_change"))}
    elif kind == TYPE_EDIT_TEXT:
        hint = _text(get("hint"))
        if key is not None and hint is not None:
            # Rendered by the native text-input row: one line in an alert field, several in an editor
            # page. ``max_length`` is enforced there while typing and when the value is saved, as
            # Android's cell does. The row applies no input mask (a regular expression every typed
            # character must match), and accepting one would store text Android refuses; Android
            # ignores an empty mask.
            if _text(get("mask")):
                raise UnsupportedAPI("EditText mask requires a native text-field adapter")
            result = {"type": "Input", "key": key, "text": hint, "hint": hint,
                      "default": "" if default is None else str(default),
                      "multiline": _flag(get("multiline", False)), "max_length": _max_length(get("max_length", _EDIT_TEXT_MAX_LENGTH)),
                      "on_change": void(get("on_change"))}
    elif kind == TYPE_TEXT:
        if text is not None:
            result = {"type": "Text", "text": text, "subtext": _text(get("subtext")),
                      "accent": _flag(get("accent", False)), "destructive": _flag(get("red", False))}
            # PluginSettingsActivity returns immediately after opening a page.
            opener = get("create_sub_fragment")
            if opener is not None:
                result["create_sub_fragment"] = opener
            else:
                result["on_click"] = void(get("on_click"))
    elif kind == TYPE_CUSTOM:
        raise UnsupportedAPI("Custom Android settings require a native view adapter")
    if result is None:
        return None
    if kind not in (TYPE_HEADER, TYPE_DIVIDER):
        if not _flag(get("enabled", True)):
            result["enabled"] = False
        if kind in (TYPE_EDIT_TEXT, TYPE_SELECTOR):
            result["subtext"] = _text(get("subtext"))
        result["icon"] = _text(get("icon"))
        result["on_long_click"] = void(get("on_long_click"))
        result["link_alias"] = _text(get("link_alias"))
    return {name: value for name, value in result.items() if value is not None}


class _Descriptor:
    """A row already reduced to its native descriptor."""

    def __init__(self, scope, descriptor):
        self._scope, self._descriptor = scope, descriptor

    def to_bridge(self):
        callbacks = set()
        try:
            return self.register(callbacks)
        except BaseException:
            for identifier in callbacks:
                self._scope.callbacks.pop(identifier, None)
            raise

    def register(self, callbacks, path=()):
        # Settings listeners are owned by the page, not by objects.sync's
        # Java listener collection. Register explicitly (auto=False).
        runtime.require(self._scope)
        result = self._descriptor.copy()
        for name in _CALLBACKS:
            if name in result:
                function = result.pop(name)
                if result.get("enabled") is False:
                    continue
                ref = _sub_fragment(function, path) if name == "create_sub_fragment" else runtime.callback(function)
                callbacks.add(ref.callback_id)
                result[name] = ref
        return result


def _descriptors(rows, *, searching=False):
    """Rows of ``create_settings`` or a sub-fragment as Android's host reads them.

    ``None`` and an empty sequence mean no settings; a row Android would drop
    (no ``type``, or a required field missing) is dropped here too. Any object
    with the row attributes is accepted, as the Kotlin host reads attributes.
    """
    scope = runtime.require()
    if rows is None:
        return
    if isinstance(rows, (str, bytes, dict)) or not hasattr(rows, "__iter__"):
        raise TypeError("Settings must be a list of setting rows")
    count = 0
    for row in rows:
        owner = getattr(row, "_ayu_scope", scope)
        runtime.require(owner)
        descriptor = _descriptor(row, searching=searching)
        if descriptor is not None:
            if count >= MAX_ROWS:
                raise ValueError("A settings page holds at most 256 rows")
            count += 1
            yield row, descriptor


def android_rows(rows):
    """Prepare a root or nested settings page without registering listeners."""
    from _ayu_ui_settings import fill_items
    scope = runtime.require()
    descriptors = [descriptor for _, descriptor in _descriptors(rows)]
    return [_Descriptor(scope, descriptor) for descriptor in fill_items(scope, descriptors, MAX_ROWS)]


def filter_rows(rows, query, *, include_aliases=True):
    """SDK helper for plugin-side search on one page. Return original rows in order.

    Match the manager's fields, never stored values or defaults. A search does
    not open sub-pages, allocate callback IDs or mutate the source rows.
    """
    def normalized(text):
        return unicodedata.normalize("NFC", text.casefold())

    needle = normalized(query.strip())
    fields = ("text", "key", "subtext", "hint")
    if include_aliases:
        fields += ("link_alias",)
    return [row for row, descriptor in _descriptors(rows, searching=True)
            if not needle or any(needle in normalized(descriptor[name]) for name in fields if name in descriptor)]
