"""PluginSettingsActivity.fillItems at the plugin's own settings serialization boundary.

The Java list is a presentation snapshot. Only the producer holds the original
descriptors (including values and listeners), indexed by item identity.
"""
from __future__ import annotations

import json

import _ayu_javalib
from _ayu_javalib import java_lang as _l

_ACTIVITY = "com.exteragram.messenger.plugins.ui.PluginSettingsActivity"
_ADAPTER = "org.telegram.ui.Components.UniversalAdapter"


def targets(Target, HookPoint, Contract):
    return (Target(_ACTIVITY, "fillItems", ("java.util.ArrayList", _ADAPTER), "void",
                   HookPoint("plugin.settings.items", "plugins.settings"),
                   contract=Contract(receiver_reads=frozenset({"getClass"}))),)


class UniversalAdapter:
    """Read the same list that the caller is filling; no RecyclerView or native handle."""
    __slots__ = ("_items",)
    getClass = _l._GetClass()

    def __init__(self):
        raise _l.unsupported("Only the settings screen supplies a UniversalAdapter")

    def getItemCount(self):
        return len(self._items)

    def getItem(self, position):
        position = _ayu_javalib.unbox(position)
        if type(position) is not int:
            raise TypeError("getItem requires an index")
        return self._items[position] if 0 <= position < len(self._items) else None


class UItem:
    """The settings cell fields which can be translated back to native rows."""
    __slots__ = ("_generation", "_factory", "_key", "id", "text", "subtext", "textValue", "accent", "red", "enabled")
    getClass = _l._GetClass()

    def __init__(self):
        raise _l.unsupported("Use a supported UItem factory")

    @staticmethod
    def _make(factory, identifier, text):
        from ayu_bridge import runtime
        identifier = _ayu_javalib.unbox(identifier)
        if type(identifier) is not int or not -(2 ** 31) <= identifier < 2 ** 31:
            raise TypeError("A UItem id must be a Java int")
        item = object.__new__(UItem)
        item._generation = runtime.require().generation
        item._factory = factory
        item._key = None
        item.id, item.text = identifier, text
        item.subtext = item.textValue = None
        item.accent = item.red = False
        item.enabled = True
        return item

    @property
    def object2(self):
        return self._key

    @staticmethod
    def asHeader(*args):
        if len(args) == 1:
            return UItem._make("Header", 0, args[0])
        return UItem._make("Header", *args)

    @staticmethod
    def asShadow(*args):
        if len(args) <= 1:
            return UItem._make("Divider", 0, args[0] if args else None)
        return UItem._make("Divider", *args)

    @staticmethod
    def asButton(identifier, text):
        return UItem._make("Text", identifier, text)

    def setEnabled(self, enabled):
        self.enabled = _ayu_javalib.unbox(enabled)
        return self


CLASSES = _l.register({"org.telegram.ui.Components.UItem": UItem, _ADAPTER: UniversalAdapter})


def _text(value, optional=False):
    from ayu_bridge import MAX_RESULT_BYTES
    value = _ayu_javalib.unbox(value)
    if optional and value is None:
        return None
    if type(value) is not str or len(value) > MAX_RESULT_BYTES:
        raise ValueError("Invalid settings text")
    value.encode("utf-8")
    return value


def _render(item, originals, generation):
    if type(item) is not UItem or item._generation != generation:
        raise ValueError("Foreign settings item")
    if item in originals:
        row = originals[item].copy()
    elif type(item._factory) is str and item._factory in ("Header", "Divider", "Text"):
        row = {"type": item._factory}
    else:
        raise ValueError("Stale settings item")
    kind = row["type"]
    text = _text(item.text, optional=kind == "Divider")
    if text is not None:
        row["text"] = text
        if "hint" in row:
            row["hint"] = text
    else:
        row.pop("text", None)
    if any(type(flag) is not bool for flag in (item.enabled, item.accent, item.red)):
        raise ValueError("Invalid settings flag")
    if kind in ("Header", "Divider") and (item.red or item.accent or not item.enabled):
        raise ValueError("Unsupported section styling")
    if item.enabled and row.get("enabled") is False:
        raise ValueError("Cannot activate a read-only setting")
    if not item.enabled:
        row["enabled"] = False
    if kind == "Text" or item.accent or item.red:
        row.update(accent=item.accent, destructive=item.red)
    # Kotlin puts the switch subtitle in textValue, not subtext. Input and
    # selector values are resolved later by the native settings store.
    if (item.subtext is not None and kind != "Text") or (item.textValue is not None and kind != "Switch"):
        raise ValueError("Unsupported settings subtitle")
    if kind in ("Text", "Switch"):
        subtitle = _text(item.textValue if kind == "Switch" else item.subtext, optional=True)
        if subtitle is None:
            row.pop("subtext", None)
        else:
            row["subtext"] = subtitle
    return row


def fill_items(scope, rows, limit):
    import _ayu_xposed
    target, = _ayu_xposed.mapped(_ACTIVITY, "fillItems")
    if not _ayu_xposed.hook_count(target):
        return rows

    from _ayu_javalib.exteragram import Plugin, PluginSettingsActivity
    from _ayu_javalib.java_util import ArrayList, Objects
    from ayu_bridge import MAX_RESULT_BYTES

    plugin = Plugin._ayu_from_wire({"id": scope.plugin_id, "name": scope.metadata["__name__"], "enabled": True})
    items = ArrayList()
    adapter = object.__new__(UniversalAdapter)
    adapter._items = items
    originals = {}

    def fill(args):
        for row in rows:
            kind = "edit" if "hint" in row else row["type"].lower()
            identifier = Objects.hash(kind, row.get("key", row.get("text")))
            item = UItem._make(None, identifier, row.get("text"))
            if kind in ("input", "selector", "switch"):
                item._key = row.get("key")
            if row["type"] == "Switch":
                item.textValue = row.get("subtext")
            elif row["type"] == "Text":
                item.subtext = row.get("subtext")
            item.accent, item.red = row.get("accent", False), row.get("destructive", False)
            item.enabled = row.get("enabled", True)
            originals[item] = row
            args[0].add(item)

    _ayu_xposed.fire(target, PluginSettingsActivity(plugin), [items, adapter], fill).getResultOrThrowable()
    try:
        if len(items) > limit:
            raise ValueError("Too many settings items")
        rendered = []
        remaining = MAX_RESULT_BYTES
        for item in items:
            row = _render(item, originals, scope.generation)
            # Count escaped text incrementally: a repeated item must not make
            # the root serializer allocate an unbounded JSON string.
            remaining -= len(json.dumps(row, default=lambda _: None, separators=(",", ":"))) + 1
            if remaining < 0:
                raise ValueError("Settings edits exceed the result limit")
            rendered.append(row)
        return rendered
    except (AttributeError, TypeError, ValueError):
        # Fall back atomically, before any descriptor callbacks are registered.
        from android_utils import log
        log("PluginSettingsActivity.fillItems: rejected invalid settings edits")
        return rows
