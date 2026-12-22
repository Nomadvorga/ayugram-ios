"""``android.text`` text containers, spans and helpers implemented in Python.

Spans are value objects: nothing here measures or draws text, so ``TextUtils.ellipsize``,
layouts, ``TextPaint`` and movement methods stay with the host. These classes replace the host's
adapters of the same names: building a text and setting its spans asks the host nothing. A spannable
crosses once, in ``setText`` of a label or a field, as its text and the ranges a view draws
(``_text_wire``); anywhere else it is sent as its plain text. Indices are UTF-16 code units.

Deliberate differences from Android:
- ``SpannableStringBuilder`` edits follow the mark/point rules for insertions; a boundary
  inside a replaced range moves to the start (mark) or the end (point) of the new text.
- ``Html.fromHtml`` builds the text and the character spans it can express; an ``<img>``
  contributes its object-replacement character without an ``ImageSpan``, and list bullets
  and quote margins have no span.
"""
from __future__ import annotations

import unicodedata

from . import java_lang as _l
from .java_lang import CharSequence, Enum, IllegalArgumentException, IndexOutOfBoundsException, NullPointerException, Object


class Spanned(CharSequence):
    __ayu_overrides_host__ = True
    SPAN_POINT_MARK_MASK, SPAN_MARK_MARK, SPAN_MARK_POINT, SPAN_POINT_MARK, SPAN_POINT_POINT = 0x33, 0x11, 0x12, 0x21, 0x22
    SPAN_PARAGRAPH = 0x33
    SPAN_INCLUSIVE_EXCLUSIVE, SPAN_INCLUSIVE_INCLUSIVE, SPAN_EXCLUSIVE_EXCLUSIVE, SPAN_EXCLUSIVE_INCLUSIVE = \
        0x11, 0x12, 0x21, 0x22
    SPAN_COMPOSING, SPAN_INTERMEDIATE, SPAN_USER_SHIFT, SPAN_USER = 0x100, 0x200, 24, -16777216
    SPAN_PRIORITY_SHIFT, SPAN_PRIORITY = 16, 0xFF0000


class Spannable(Spanned):
    pass


class Editable(Spannable):
    pass


def _matches(span, kind):
    if kind is None or kind is Object:
        return True
    if isinstance(kind, _l.Class):
        return kind.isInstance(span)
    if isinstance(kind, type):
        return isinstance(span, kind)
    name = getattr(kind, "_name", None)
    if isinstance(name, str):
        # A host class facade matches host span handles of exactly that class.
        return type(span).__name__ == "RemoteObject" and getattr(span, "_class_name", None) == name
    raise TypeError("Expected a span class")


class _SpanText(Spanned):
    """Text in UTF-16 units plus spans as ``[what, start, end, flags]`` in attachment order."""

    def __init__(self, source="", start=None, end=None):
        text = _l.units(_l._text(source, "source"))
        start = 0 if start is None else start
        end = len(text) if end is None else end
        if start < 0 or end > len(text) or start > end:
            raise IndexOutOfBoundsException(f"start {start}, end {end}, length {len(text)}")
        self._chars, self._spans = text[start:end], []
        if isinstance(source, _SpanText):
            self._copy_spans(source, start, end, 0)

    def _copy_spans(self, source, start, end, offset):
        for what, span_start, span_end, flags in source._spans:
            if span_start > end or span_end < start:
                continue
            self._spans.append([what, max(span_start, start) - start + offset, min(span_end, end) - start + offset,
                                flags])

    def toString(self):
        return _l.from_units(self._chars)

    def to_bridge(self):
        return self.toString()

    def length(self):
        return len(self._chars)

    def __len__(self):
        return len(self.toString())

    def __repr__(self):
        return self.toString()

    def charAt(self, index):
        if not 0 <= index < len(self._chars):
            raise IndexOutOfBoundsException(f"charAt: {index} >= length {len(self._chars)}" if index >= 0
                                            else f"charAt: {index} < 0")
        return self._chars[index]

    def _range(self, start, end, operation):
        if end < start:
            raise IndexOutOfBoundsException(f"{operation} ({start} ... {end}) has end before start")
        if start > len(self._chars) or end > len(self._chars):
            raise IndexOutOfBoundsException(f"{operation} ({start} ... {end}) ends beyond length {len(self._chars)}")
        if start < 0 or end < 0:
            raise IndexOutOfBoundsException(f"{operation} ({start} ... {end}) starts before 0")

    def subSequence(self, start, end):
        self._range(start, end, "subSequence")
        return type(self)(self, start, end)

    def _entry(self, what):
        """The entry of a span, by identity. The index is rebuilt when the list was changed behind it."""
        spans, index = self._spans, getattr(self, "_index", None)
        if index is None or index[0] is not spans or index[1] != len(spans):
            index = self._index = [spans, len(spans), {id(entry[0]): entry for entry in spans}]
        entry = index[2].get(id(what))
        if entry is None or entry[0] is not what:
            return None
        return entry

    def getSpanStart(self, what):
        entry = self._entry(what)
        return -1 if entry is None else entry[1]

    def getSpanEnd(self, what):
        entry = self._entry(what)
        return -1 if entry is None else entry[2]

    def getSpanFlags(self, what):
        entry = self._entry(what)
        return 0 if entry is None else entry[3]

    def _selected(self, start, end, kind):
        for order, (what, span_start, span_end, flags) in enumerate(self._spans):
            if span_start > end or span_end < start:
                continue
            if span_start != span_end and start != end and (span_start == end or span_end == start):
                continue
            if _matches(what, kind):
                yield -(flags & Spanned.SPAN_PRIORITY), order, what, span_start, span_end

    def getSpans(self, start, end, kind=None):
        return [item[2] for item in sorted(self._selected(start, end, kind), key=lambda item: item[:2])]

    def nextSpanTransition(self, start, limit, kind=None):
        for what, span_start, span_end, _flags in self._spans:
            if not _matches(what, kind):
                continue
            if start < span_start < limit:
                limit = span_start
            if start < span_end < limit:
                limit = span_end
        return limit

    def equals(self, other):
        if not isinstance(other, _SpanText) or self._chars != other._chars or len(self._spans) != len(other._spans):
            return False
        return all(mine[0] is theirs[0] and mine[1:] == theirs[1:] for mine, theirs in zip(self._spans, other._spans))

    def hashCode(self):
        result = _l.string_hash(self.toString())
        result = _l.i32(result * 31 + len(self._spans))
        for what, start, end, flags in self._spans:
            if what is not self:
                result = _l.i32(result * 31 + _l.java_hash(what))
            for item in (start, end, flags):
                result = _l.i32(result * 31 + item)
        return result

    def _set(self, what, start, end, flags):
        if what is None:
            raise NullPointerException("span is null")
        self._range(start, end, "setSpan")
        if (flags & Spanned.SPAN_POINT_MARK_MASK) == Spanned.SPAN_PARAGRAPH:
            for position, name in ((start, "start"), (end, "end")):
                if position not in (0, len(self._chars)) and self._chars[position - 1] != "\n":
                    raise _l.RuntimeException(f"PARAGRAPH span must {name} at paragraph boundary")
        entry = self._entry(what)
        if entry is None:
            entry = [what, start, end, flags]
            self._spans.append(entry)
            self._index[1] += 1
            self._index[2][id(what)] = entry
        else:
            entry[1:] = [start, end, flags]

    def _remove(self, what):
        entry = self._entry(what)
        if entry is not None:
            self._spans.remove(entry)
            self._index = None


class SpannedString(_SpanText):
    @staticmethod
    def valueOf(source):
        return source if isinstance(source, SpannedString) else SpannedString(source)


class SpannableString(_SpanText, Spannable):
    __ayu_overrides_host__ = True

    @staticmethod
    def valueOf(source):
        return source if isinstance(source, SpannableString) else SpannableString(source)

    def setSpan(self, what, start, end, flags):
        self._set(what, start, end, flags)

    def removeSpan(self, what):
        self._remove(what)


class SpannableStringBuilder(_SpanText, Editable):
    __ayu_overrides_host__ = True

    @staticmethod
    def valueOf(source):
        return source if isinstance(source, SpannableStringBuilder) else SpannableStringBuilder(source)

    def setSpan(self, what, start, end, flags):
        self._set(what, start, end, flags)

    def removeSpan(self, what):
        self._remove(what)

    def clearSpans(self):
        del self._spans[:]

    def clear(self):
        self._chars = ""
        del self._spans[:]

    def _moved(self, position, kind, start, end, inserted):
        if position < start or position == start and start < end:
            return position
        if position > end:
            return position + inserted - (end - start)
        if start == end:
            return start + inserted if kind == 2 else start
        if position == end or kind == 2:
            return start + inserted
        return start

    def replace(self, start, end, text, text_start=None, text_end=None):
        self._range(start, end, "replace")
        source = _l.units(_l._text(text, "text"))
        text_start = 0 if text_start is None else text_start
        text_end = len(source) if text_end is None else text_end
        if text_start < 0 or text_end > len(source) or text_start > text_end:
            raise IndexOutOfBoundsException(f"start {text_start}, end {text_end}, length {len(source)}")
        inserted = text_end - text_start
        kept = []
        for entry in self._spans:
            what, span_start, span_end, flags = entry
            swallowed = start < end and span_start >= start and span_end <= end and \
                (flags & Spanned.SPAN_POINT_MARK_MASK) == Spanned.SPAN_EXCLUSIVE_EXCLUSIVE and \
                (span_start > start or span_end < end or not inserted)
            if swallowed:
                continue
            entry[1] = self._moved(span_start, (flags & 0xF0) >> 4, start, end, inserted)
            entry[2] = max(entry[1], self._moved(span_end, flags & 0x0F, start, end, inserted))
            kept.append(entry)
        self._spans = kept
        self._chars = self._chars[:start] + source[text_start:text_end] + self._chars[end:]
        if isinstance(text, _SpanText):
            for what, span_start, span_end, flags in text._spans:
                if span_start > text_end or span_end < text_start or self._entry(what) is not None:
                    continue
                self._spans.append([what, max(span_start, text_start) - text_start + start,
                                    min(span_end, text_end) - text_start + start, flags])
        return self

    def append(self, *args):
        if len(args) == 3 and not _l.is_int(args[1]):
            text, what, flags = args
            start = len(self._chars)
            self.replace(start, start, text)
            self._set(what, start, len(self._chars), flags)
            return self
        if len(args) not in (1, 3):
            raise TypeError("append takes (text), (text, start, end) or (text, what, flags)")
        text = "null" if args[0] is None else args[0]
        return self.replace(len(self._chars), len(self._chars), text, *args[1:])

    def insert(self, where, text, *bounds):
        return self.replace(where, where, text, *bounds)

    def delete(self, start, end):
        return self.replace(start, end, "")

    def getFilters(self):
        return []

    def setFilters(self, filters):
        if filters is None:
            raise IllegalArgumentException()
        if len(filters):
            raise _l.unsupported("Input filters on a SpannableStringBuilder are not supported")


# --- the text of a field -------------------------------------------------------------------

FIELD_OPERATIONS = ("ui.text_read", "ui.text_replace")
# Android re-enters the watchers for an edit made inside one until its stack overflows; here the chain is cut.
EDIT_DEPTH = 32


class _FieldText(SpannableStringBuilder):
    """The live ``Editable`` of an ``EditText``: what ``getText()`` answers and what its watchers are handed.

    Every read is the field's text at that moment (one host call); inside a watcher it is the text of the
    watched edit, as Android's watchers run before anything else can change it. An edit goes to the field
    in one host call, moves its selection and reaches its watchers as on Android. A span set on it is held by
    the field, which moves it with every edit (``ui.text_spans``): what is set and removed in one turn goes
    in one request, before the next request of the plugin or when its callback returns.
    """

    def __init__(self, *args):
        raise _l.unsupported("The text of a field comes from EditText.getText()")

    @classmethod
    def _of(cls, view, event=None, depth=0, writable=True, lazy=None):
        text = object.__new__(cls)
        text._view, text._event, text._depth, text._writable, text._lazy = view, event, depth, writable, lazy
        return text

    @property
    def _chars(self):
        if self._event is not None:
            return self._event
        if self._lazy == "beforeTextChanged":
            raise _l.unsupported("The text before an edit is not kept for a field of more than 64 KiB; the offsets and counts are")
        from ayu_bridge import ProtocolError, runtime
        found = runtime.call("ui.text_read", {"view": self._view})
        if not isinstance(found, str):
            raise ProtocolError("ui.text_read must return a string")
        if self._lazy:
            # A watcher of a large field: the text is fetched when it is first asked for and is then this edit's.
            self._event = _l.units(found)
            return self._event
        return _l.units(found)

    @property
    def _spans(self):
        """Where the field holds the spans set on this text, in attachment order: one request."""
        from ayu_bridge import runtime
        entry = _field_spans(self._view)
        if entry is None or not entry["objects"]:
            return []
        _flush_field_spans()
        state = _span_state(self._view)
        found, spans, objects = state["spans"], [], entry["objects"]
        # Good until the next request: the hook forgets it.
        entry["length"] = state["length"]
        _watch_field_spans()
        for number, start, end in found:
            if number in objects:
                spans.append([objects[number][0], start, end, objects[number][1]])
        # A span whose text was deleted is gone, as Android removes an exclusive span of no characters.
        for number in set(objects) - {item[0] for item in found}:
            entry["numbers"].pop(id(objects.pop(number)[0]), None)
        return spans

    def setSpan(self, what, start, end, flags):
        start, end, flags = _l.unbox(start), _l.unbox(end), _l.unbox(flags)
        if what is None or type(start) is not int or type(end) is not int or type(flags) is not int:
            raise TypeError("setSpan(Object, int, int, int)")
        drawn = _span_wire(what)
        if flags & Spanned.SPAN_POINT_MARK_MASK not in (0, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE):
            raise _l.unsupported("A span of a field's text that grows at its ends: the field holds SPAN_EXCLUSIVE_EXCLUSIVE spans")
        entry = _field_spans(self._view, True)
        if entry["length"] is None:
            # One read per batch, which does not send what is waiting.
            scope = _l.active_scope()
            held, scope.before_request = scope.before_request, None
            try:
                entry["length"] = len(self._event) if self._event is not None else _span_state(self._view)["length"]
            finally:
                scope.before_request = held
        length = entry["length"]
        if end < start:
            raise IndexOutOfBoundsException(f"setSpan ({start} ... {end}) has end before start")
        if start > length or end > length:
            raise IndexOutOfBoundsException(f"setSpan ({start} ... {end}) ends beyond length {length}")
        if start < 0:
            raise IndexOutOfBoundsException(f"setSpan ({start} ... {end}) starts before 0")
        self.removeSpan(what)
        if start == end:
            # Android: "SPAN_EXCLUSIVE_EXCLUSIVE spans cannot have a zero length", logged and not set.
            return
        if len(entry["objects"]) >= TEXT_SPANS:
            raise _l.unsupported(f"More than {TEXT_SPANS} spans on the text of a field")
        store = _l.scoped_store("field_spans")
        number = store["next"] = store.get("next", 0) + 1
        entry["objects"][number] = (what, flags)
        entry["numbers"][id(what)] = number
        entry["set"][number] = [number, start, end] + (["mark", None] if drawn is None else list(drawn))
        _watch_field_spans()

    def removeSpan(self, what):
        entry = _field_spans(self._view)
        number = None if entry is None else entry["numbers"].get(id(what))
        if number is None or entry["objects"][number][0] is not what:
            return
        del entry["numbers"][id(what)], entry["objects"][number]
        if entry["set"].pop(number, None) is None:
            entry["remove"].append(number)
            _watch_field_spans()

    def clearSpans(self):
        entry = _field_spans(self._view)
        for what, _flags in list(entry["objects"].values()) if entry else ():
            self.removeSpan(what)

    def charAt(self, index):
        chars = self._chars
        if not 0 <= index < len(chars):
            raise IndexOutOfBoundsException(f"charAt: {index} >= length {len(chars)}" if index >= 0 else f"charAt: {index} < 0")
        return chars[index]

    def subSequence(self, start, end):
        chars = self._chars
        if start < 0 or end > len(chars) or start > end:
            raise IndexOutOfBoundsException(f"subSequence ({start} ... {end}) is outside length {len(chars)}")
        return SpannableStringBuilder(_l.from_units(chars[start:end]))

    def _write(self, start, end, text):
        """Replace ``start..end`` (None is the end of the text) in the field."""
        from ayu_bridge import BridgeError, runtime
        if self._view is None or not self._writable:
            # Android: "It is an error to attempt to make changes to s from this callback".
            raise _l.unsupported("This text cannot be changed here: only afterTextChanged and getText() give the field's Editable")
        filters = _filters_of(self._view)
        if filters:
            # ``Editable.replace`` runs the filters of the field before it changes anything.
            length = len(self._chars) if start is None or end is None else None
            text = _filtered(filters, text, self, length if start is None else start, length if end is None else end)
        outer = _l.scoped_store("field_text").get("depth")
        depth = 0 if outer is None else outer + 1
        if depth > EDIT_DEPTH:
            runtime.call("log.write", {"level": "error", "message":
                         f"An edit made inside a TextWatcher led to {EDIT_DEPTH} more edits inside watchers; this one is dropped"})
            return self
        try:
            runtime.call("ui.text_replace", {"view": self._view, "start": start, "end": end, "text": text, "depth": depth})
        except BridgeError as error:
            if error.code != "INVALID_ARGUMENTS":
                raise
            raise IndexOutOfBoundsException(f"replace ({start} ... {end}) is outside the text of the field") from None
        entry = _field_spans(self._view)
        if entry is not None:
            entry["length"] = None
        if self._event is not None:
            first = len(self._event) if start is None else start
            last = len(self._event) if end is None else end
            self._event = self._event[:first] + _l.units(text) + self._event[last:]
        return self

    def replace(self, start, end, text, text_start=None, text_end=None):
        start, end = _l.unbox(start), _l.unbox(end)
        if type(start) is not int or type(end) is not int:
            raise TypeError("replace(int, int, CharSequence)")
        source = _l.units(_l._text(text, "text"))
        text_start = 0 if text_start is None else text_start
        text_end = len(source) if text_end is None else text_end
        if text_start < 0 or text_end > len(source) or text_start > text_end:
            raise IndexOutOfBoundsException(f"start {text_start}, end {text_end}, length {len(source)}")
        if start < 0 or end < start:
            raise IndexOutOfBoundsException(f"replace ({start} ... {end}) has end before start" if end < start
                                            else f"replace ({start} ... {end}) starts before 0")
        return self._write(start, end, _l.from_units(source[text_start:text_end]))

    def clear(self):
        self._write(0, None, "")

    def append(self, *args):
        if len(args) == 3 and not _l.is_int(args[1]):
            raise _l.unsupported("append(text, span, flags) on the text of a field")
        if len(args) not in (1, 3):
            raise TypeError("append takes (text) or (text, start, end)")
        source = _l.units(_l._text("null" if args[0] is None else args[0], "text"))
        first, last = (0, len(source)) if len(args) == 1 else args[1:]
        if first < 0 or last > len(source) or first > last:
            raise IndexOutOfBoundsException(f"start {first}, end {last}, length {len(source)}")
        return self._write(None, None, _l.from_units(source[first:last]))


# --- spans of a field's live text ---------------------------------------------------------------
# The field holds them (``ui.text_spans`` in protocol.md). Python keeps the span objects by number and what is
# not sent yet; the ranges are the field's, because the user edits the text between two callbacks.
SPAN_OPERATIONS = ("ui.text_spans",)
_SPAN_BATCH = 4096


def _field_spans(view, create=False):
    store, handle = _l.scoped_store("field_spans"), getattr(view, "_handle", None)
    entry = store.get(("view", handle))
    if entry is None and create:
        from ayu_bridge import runtime
        if "ui.text_spans" not in runtime.capabilities["operations"]:
            raise _l.unsupported("Host does not declare operation ui.text_spans: the text of a field takes no spans")
        entry = store[("view", handle)] = {"view": view, "objects": {}, "numbers": {}, "set": {}, "remove": [], "length": None}
    return entry


def _span_state(view):
    from ayu_bridge import ProtocolError, runtime
    found = runtime.call("ui.text_spans", {"view": view})
    if not isinstance(found, dict) or type(found.get("length")) is not int or not isinstance(found.get("spans"), list) or \
            not all(isinstance(item, list) and len(item) == 3 and all(type(part) is int for part in item) for item in found["spans"]):
        raise ProtocolError("ui.text_spans must return a length and [id, start, end] ranges")
    return found


def _watch_field_spans():
    scope = _l.active_scope()
    if scope is not None:
        scope.before_request = _flush_field_spans


def _flush_field_spans(quiet=False):
    """Sends what was set and removed since the last request. ``quiet``: the callback has returned, nobody is
    left to raise to, so a refusal is logged."""
    from ayu_bridge import BridgeError, runtime
    scope = _l.active_scope()
    if scope is not None:
        scope.before_request = None
    for key, entry in list(_l.scoped_store("field_spans").items()):
        if key == "next":
            continue
        entry["length"] = None
        if not (entry["set"] or entry["remove"]):
            continue
        added, removed = list(entry["set"].values()), entry["remove"]
        entry["set"], entry["remove"] = {}, []
        try:
            while added or removed:
                runtime.call("ui.text_spans", {"view": entry["view"], "set": added[:_SPAN_BATCH], "remove": removed[:_SPAN_BATCH]})
                del added[:_SPAN_BATCH], removed[:_SPAN_BATCH]
        except BridgeError as error:
            for item in added:
                held = entry["objects"].pop(item[0], None)
                if held is not None:
                    entry["numbers"].pop(id(held[0]), None)
            if error.code == "INVALID_HANDLE":
                # The field is gone, and its spans with it.
                _l.scoped_store("field_spans").pop(key, None)
            elif quiet:
                runtime.call("log.write", {"level": "error", "message": f"Spans of a field were not set: {error.code}: {error.message}"[:1024]})
            elif error.code == "INVALID_ARGUMENTS":
                raise IndexOutOfBoundsException("setSpan: the text of the field changed and a span ends beyond it") from None
            else:
                raise


def _field_text(view, *args):
    """``EditText.getText()``: the field's ``Editable``. Asking for it reads nothing."""
    from ayu_bridge import runtime
    if args:
        raise TypeError("getText takes no arguments")
    runtime.require()
    return _FieldText._of(view)


_field_text.__ayu_receiver__, _field_text.__ayu_requires__, _field_text.__ayu_overrides_host__ = True, FIELD_OPERATIONS, True

# --- input filters of a field ----------------------------------------------------------------
# A filter is Python and the main thread never waits for Python, so the host holds a typed edit back, sends it
# here, and applies what the filters leave (``ui.text_filters``, ``ui.text_commit`` in protocol.md).
FILTER_OPERATIONS = FIELD_OPERATIONS + ("ui.text_filters", "ui.text_commit")


def _filters_of(view):
    entry = _l.scoped_store("field_filters").get(getattr(view, "_handle", None))
    return entry["filters"] if entry else ()


def _filtered(filters, source, dest, dstart, dend):
    """Android's chain: every filter sees what the one before it left of ``source``, which replaces ``dstart..dend`` of ``dest``."""
    for item in filters:
        result = item.filter(source, 0, _l.utf16_length(source), dest, dstart, dend)
        if result is not None:
            source = _l._text(result, "filter result")
    return source


def _filter_edit(view, sequence, text, source, dstart, dend):
    """A typed edit the host holds back: answer what the filters leave of it, or nothing when one fails."""
    from ayu_bridge import runtime
    replacement = None
    try:
        replacement = _filtered(_filters_of(view), source, SpannedString(text), dstart, dend)
    except Exception as error:
        runtime.call("log.write", {"level": "error", "message": f"InputFilter failed, the edit is dropped: {type(error).__name__}: {error}"[:1024]})
    finally:
        runtime.call("ui.text_commit", {"view": view, "seq": sequence, "text": replacement})


def _set_filters(view, *args):
    """``TextView.setFilters(InputFilter[])`` of a field: the filters see every edit before it happens."""
    from ayu_bridge import runtime
    if len(args) != 1:
        raise TypeError("setFilters takes one InputFilter[]")
    if args[0] is None:
        raise IllegalArgumentException()
    filters = list(args[0])
    if any(item is None for item in filters):
        raise NullPointerException("filter is null")
    if not all(isinstance(item, InputFilter) for item in filters):
        raise TypeError("setFilters takes InputFilter objects")
    entry = _l.scoped_store("field_filters").setdefault(view._handle, {"filters": (), "callback": None})
    if filters and entry["callback"] is None:
        entry["callback"] = runtime.callback(_filter_edit)
    runtime.call("ui.text_filters", {"view": view, "callback": entry["callback"] if filters else None})
    entry["filters"] = tuple(filters)


def _get_filters(view, *args):
    if args:
        raise TypeError("getFilters takes no arguments")
    from ayu_bridge import runtime
    runtime.require()
    return list(_filters_of(view))


def _field_set_text(view, *args):
    """``EditText.setText``: Android runs the filters over the new text (replacing nothing of an empty text) first."""
    from ayu_bridge import NativeMethod, WireTarget, runtime
    filters = _filters_of(view)
    if filters and args and isinstance(args[0], (str, CharSequence)):
        args = (_filtered(filters, _l._text(args[0]), SpannedString(""), 0, 0),) + args[1:]
    elif args:
        args = (_text_wire(args[0]),) + args[1:]
    return NativeMethod(runtime, runtime.require(), WireTarget(view._target()), "setText")(*args)


for _member in (_set_filters, _get_filters, _field_set_text):
    _member.__ayu_receiver__, _member.__ayu_requires__ = True, FILTER_OPERATIONS
_field_set_text.__ayu_overrides_host__ = True
_WATCHER_ARITY = {"beforeTextChanged": 4, "onTextChanged": 4, "afterTextChanged": 1}


def watcher_method(name, method):
    """What the host calls for a ``TextWatcher`` method of a plugin.

    The host sends the text of the edit as a string and closes the arguments with the edit's depth and the
    watched view. The plugin's method gets what Android gives it: the ``Editable`` of the view, which answers
    the text of this edit and, in ``afterTextChanged`` alone, takes changes.
    """
    arity = _WATCHER_ARITY.get(name)
    if arity is None:
        return method

    def deliver(*args):
        view, depth = None, 0
        if len(args) == arity + 2:
            *args, depth, view = args
        # Null for the text: a field of more than 64 KiB, whose text the watcher fetches when it asks for it.
        lazy = name if args and args[0] is None and view is not None else None
        if not args or not (isinstance(args[0], str) or lazy) or type(depth) is not int:
            return method(*args)
        text = _FieldText._of(view, None if lazy else _l.units(args[0]), depth, name == "afterTextChanged", lazy)
        store = _l.scoped_store("field_text")
        outer = store.get("depth")
        store["depth"] = depth
        try:
            return method(text, *args[1:])
        finally:
            store["depth"] = outer

    return deliver


# --- spans ---------------------------------------------------------------------------------

class UpdateAppearance(Object):
    __ayu_overrides_host__ = True


class UpdateLayout(UpdateAppearance):
    __ayu_overrides_host__ = True


class CharacterStyle(Object):
    __ayu_overrides_host__ = True

    @staticmethod
    def wrap(style):
        return style

    def getUnderlying(self):
        return self


class MetricAffectingSpan(CharacterStyle, UpdateLayout):
    __ayu_overrides_host__ = True


class ClickableSpan(CharacterStyle, UpdateAppearance):
    pass


def _span(name, base, *fields, check=None):
    """A value span whose constructor arguments are exposed by the named getters."""
    def __init__(self, *args):
        required = [getter for getter, default in fields if default is _REQUIRED]
        if not len(required) <= len(args) <= len(fields):
            raise TypeError(f"{name} takes {len(required)} to {len(fields)} arguments")
        values = list(args) + [default for _getter, default in fields[len(args):]]
        self._values = tuple(check(values) if check else values)

    members = {"__module__": __name__, "__qualname__": name, "__init__": __init__, "__ayu_overrides_host__": True}
    for index, (getter, _default) in enumerate(fields):
        members[getter] = lambda self, _index=index: self._values[_index]
    return _l.JavaMeta(name, base if isinstance(base, tuple) else (base,), members)


_REQUIRED = object()


def _int_color(values):
    if not _l.is_int(values[0]):
        raise TypeError("Expected a packed int color")
    return [_l.i32(values[0])] + values[1:]


def _float_first(values):
    return [_l.to_float32(values[0])] + values[1:]


def _family(values):
    if values[0] is not None and not isinstance(values[0], str):
        # TypefaceSpan(Typeface): the family is unknown, the typeface is kept.
        return [None, values[0]]
    return [values[0], None]


ForegroundColorSpan = _span("ForegroundColorSpan", (CharacterStyle, UpdateAppearance),
                            ("getForegroundColor", _REQUIRED), check=_int_color)
BackgroundColorSpan = _span("BackgroundColorSpan", (CharacterStyle, UpdateAppearance),
                            ("getBackgroundColor", _REQUIRED), check=_int_color)
StyleSpan = _span("StyleSpan", MetricAffectingSpan, ("getStyle", _REQUIRED), ("getFontWeightAdjustment", _l.INT_MAX))
UnderlineSpan = _span("UnderlineSpan", (CharacterStyle, UpdateAppearance))
StrikethroughSpan = _span("StrikethroughSpan", (CharacterStyle, UpdateAppearance))
SuperscriptSpan = _span("SuperscriptSpan", MetricAffectingSpan)
SubscriptSpan = _span("SubscriptSpan", MetricAffectingSpan)
TypefaceSpan = _span("TypefaceSpan", MetricAffectingSpan, ("getFamily", _REQUIRED), ("getTypeface", None),
                     check=_family)
RelativeSizeSpan = _span("RelativeSizeSpan", MetricAffectingSpan, ("getSizeChange", _REQUIRED), check=_float_first)
ScaleXSpan = _span("ScaleXSpan", MetricAffectingSpan, ("getScaleX", _REQUIRED), check=_float_first)
AbsoluteSizeSpan = _span("AbsoluteSizeSpan", MetricAffectingSpan, ("getSize", _REQUIRED), ("getDip", False))
URLSpan = _span("URLSpan", ClickableSpan, ("getURL", _REQUIRED))
QuoteSpan = _span("QuoteSpan", Object, ("getColor", -16776961))


# --- the crossing of a spanned text -----------------------------------------------------------
# One text container: its UTF-8 bytes and its spans, checked here and again by the host.
TEXT_BYTES, TEXT_SPANS = 1_048_576, 65_536
_DRAWN = (
    (ForegroundColorSpan, "foreground", lambda span: span.getForegroundColor()),
    (BackgroundColorSpan, "background", lambda span: span.getBackgroundColor()),
    (UnderlineSpan, "underline", lambda span: None),
    (StrikethroughSpan, "strikethrough", lambda span: None),
    (StyleSpan, "style", lambda span: span.getStyle()),
    (RelativeSizeSpan, "relative_size", lambda span: span.getSizeChange()),
    (AbsoluteSizeSpan, "absolute_size", lambda span: span.getSize()),
)


def _span_wire(what):
    """``(kind, value)`` of a span a view draws; None for an object that styles nothing, which Android's
    ``TextView`` ignores too. A style the host does not draw is refused: it would be missing without a word."""
    for cls, kind, value in _DRAWN:
        if type(what) is cls:
            return kind, value(what)
    if type(what) is TypefaceSpan:
        family = what.getFamily()
        if family is not None:
            return "typeface", family
    if isinstance(what, (CharacterStyle, UpdateAppearance, QuoteSpan)):
        raise _l.unsupported(f"setText with a {type(what).__name__}: the host does not draw it")
    return None


def _text_wire(text):
    """What ``setText`` sends for ``text``: a spannable with drawn spans as ``{"$text", "spans": [[start, end,
    kind, value], ...]}`` in attachment order, anything else unchanged."""
    spans = getattr(text, "_spans", None) if isinstance(text, _SpanText) else None
    if not spans:
        return text
    from ayu_bridge import WireTarget
    plain, ranges = text.toString(), []
    # Getter hooks may edit this same builder. Freeze the ranges with the text
    # so those edits affect the next setText, not this iteration.
    for what, start, end, _flags in tuple(map(tuple, spans)):
        drawn = _span_wire(what) if end > start else None
        if drawn is not None:
            ranges.append([start, end, drawn[0], drawn[1]])
    if len(ranges) > TEXT_SPANS:
        raise _l.unsupported(f"A text with {len(ranges)} spans: a view takes {TEXT_SPANS}")
    if len(plain.encode("utf-8", "surrogatepass")) > TEXT_BYTES:
        raise _l.unsupported(f"A text of more than {TEXT_BYTES} bytes")
    return WireTarget({"$text": plain, "spans": ranges}) if ranges else plain


def _label_set_text(view, *args):
    """``TextView.setText`` of a label: a spannable goes with the spans the label draws."""
    from ayu_bridge import NativeMethod, WireTarget, runtime
    return NativeMethod(runtime, runtime.require(), WireTarget(view._target()), "setText")(*(_text_wire(args[0]),) + args[1:] if args else ())


_label_set_text.__ayu_receiver__, _label_set_text.__ayu_overrides_host__ = True, True


class _Alignment(Enum):
    pass


class _TruncateAt(Enum):
    pass


_l.enum_constants(_Alignment, "ALIGN_NORMAL", "ALIGN_OPPOSITE", "ALIGN_CENTER")
_l.enum_constants(_TruncateAt, "START", "MIDDLE", "END", "MARQUEE")


class Layout(Object):
    """Layout constants, the alignment enum and the lines of a ``TextView`` (``getLayout()``): an immutable
    record of where the host broke the text when it was asked, as a ``StaticLayout`` is. Laying other text
    out needs the host's text engine."""
    Alignment = _Alignment
    DIR_LEFT_TO_RIGHT, DIR_RIGHT_TO_LEFT = 1, -1
    BREAK_STRATEGY_SIMPLE, BREAK_STRATEGY_HIGH_QUALITY, BREAK_STRATEGY_BALANCED = 0, 1, 2
    HYPHENATION_FREQUENCY_NONE, HYPHENATION_FREQUENCY_NORMAL, HYPHENATION_FREQUENCY_FULL = 0, 1, 2
    JUSTIFICATION_MODE_NONE, JUSTIFICATION_MODE_INTER_WORD = 0, 1
    DEFAULT_LINESPACING_MULTIPLIER, DEFAULT_LINESPACING_ADDITION = 1.0, 0.0

    def __init__(self, *args):
        raise _l.unsupported("android.text.Layout needs the host's text layout engine")

    @classmethod
    def _of(cls, wire):
        """``{"width", "starts", "tops"}``: the first UTF-16 offset and the top of every line, each list
        closed by the end of the text and the bottom of the last line."""
        starts, tops = wire["starts"], wire["tops"]
        if not (len(starts) == len(tops) >= 2 and all(type(item) is int for item in (wire["width"], *starts, *tops))
                and list(starts) == sorted(starts) and list(tops) == sorted(tops)):
            raise _l.unsupported("The host answered a malformed text layout")
        layout = object.__new__(cls)
        layout._width, layout._starts, layout._tops = wire["width"], tuple(starts), tuple(tops)
        return layout

    def _line(self, line, last):
        line = _l.unbox(line)
        if type(line) is not int:
            raise TypeError("A line is an int")
        if not 0 <= line <= len(self._starts) - (1 if last else 2):
            raise IndexOutOfBoundsException(f"length={len(self._starts)}; index={line}")
        return line

    def getLineCount(self):
        return len(self._starts) - 1

    def getLineForOffset(self, offset):
        """The line whose text holds the offset; an offset outside the text answers the first or the last line."""
        import bisect
        offset = _l.unbox(offset)
        if type(offset) is not int:
            raise TypeError("getLineForOffset(int)")
        return max(0, bisect.bisect_right(self._starts, offset, 0, self.getLineCount()) - 1)

    def getLineTop(self, line):
        return self._tops[self._line(line, True)]

    def getLineBottom(self, line):
        return self._tops[self._line(line, False) + 1]

    def getLineStart(self, line):
        return self._starts[self._line(line, True)]

    def getLineEnd(self, line):
        return self._starts[self._line(line, False) + 1]

    def getHeight(self):
        return self._tops[-1]

    def getWidth(self):
        return self._width

    @staticmethod
    def getDesiredWidth(*args):
        raise _l.unsupported("Layout.getDesiredWidth needs text measurement from the host")


class TextWatcher(Object):
    def beforeTextChanged(self, text, start, count, after):
        raise _l.missing_member(type(self), "beforeTextChanged")

    def onTextChanged(self, text, start, before, count):
        raise _l.missing_member(type(self), "onTextChanged")

    def afterTextChanged(self, editable):
        raise _l.missing_member(type(self), "afterTextChanged")


class InputType(Object):
    __ayu_overrides_host__ = True  # the Swift adapter is a subset; the host neither takes nor returns one
    TYPE_MASK_CLASS, TYPE_MASK_VARIATION, TYPE_MASK_FLAGS, TYPE_NULL = 0xF, 0xFF0, 0xFFF000, 0
    TYPE_CLASS_TEXT, TYPE_CLASS_NUMBER, TYPE_CLASS_PHONE, TYPE_CLASS_DATETIME = 1, 2, 3, 4
    TYPE_TEXT_FLAG_CAP_CHARACTERS, TYPE_TEXT_FLAG_CAP_WORDS, TYPE_TEXT_FLAG_CAP_SENTENCES = 0x1000, 0x2000, 0x4000
    TYPE_TEXT_FLAG_AUTO_CORRECT, TYPE_TEXT_FLAG_AUTO_COMPLETE, TYPE_TEXT_FLAG_MULTI_LINE = 0x8000, 0x10000, 0x20000
    TYPE_TEXT_FLAG_IME_MULTI_LINE, TYPE_TEXT_FLAG_NO_SUGGESTIONS = 0x40000, 0x80000
    TYPE_TEXT_FLAG_ENABLE_TEXT_CONVERSION_SUGGESTIONS = 0x100000
    TYPE_TEXT_VARIATION_NORMAL, TYPE_TEXT_VARIATION_URI, TYPE_TEXT_VARIATION_EMAIL_ADDRESS = 0x0, 0x10, 0x20
    TYPE_TEXT_VARIATION_EMAIL_SUBJECT, TYPE_TEXT_VARIATION_SHORT_MESSAGE = 0x30, 0x40
    TYPE_TEXT_VARIATION_LONG_MESSAGE, TYPE_TEXT_VARIATION_PERSON_NAME = 0x50, 0x60
    TYPE_TEXT_VARIATION_POSTAL_ADDRESS, TYPE_TEXT_VARIATION_PASSWORD = 0x70, 0x80
    TYPE_TEXT_VARIATION_VISIBLE_PASSWORD, TYPE_TEXT_VARIATION_WEB_EDIT_TEXT = 0x90, 0xA0
    TYPE_TEXT_VARIATION_FILTER, TYPE_TEXT_VARIATION_PHONETIC = 0xB0, 0xC0
    TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS, TYPE_TEXT_VARIATION_WEB_PASSWORD = 0xD0, 0xE0
    TYPE_NUMBER_FLAG_SIGNED, TYPE_NUMBER_FLAG_DECIMAL = 0x1000, 0x2000
    TYPE_NUMBER_VARIATION_NORMAL, TYPE_NUMBER_VARIATION_PASSWORD = 0x0, 0x10
    TYPE_DATETIME_VARIATION_NORMAL, TYPE_DATETIME_VARIATION_DATE, TYPE_DATETIME_VARIATION_TIME = 0x0, 0x10, 0x20


class InputFilter(Object):
    def filter(self, source, start, end, dest, dstart, dend):
        raise _l.missing_member(type(self), "filter")


class _LengthFilter(InputFilter):
    def __init__(self, maximum):
        self._max = maximum

    def getMax(self):
        return self._max

    def filter(self, source, start, end, dest, dstart, dend):
        keep = self._max - (_l.utf16_length(_l._text(dest)) - (dend - dstart))
        if keep <= 0:
            return ""
        if keep >= end - start:
            return None
        keep += start
        text = _l.units(_l._text(source))
        if "\ud800" <= text[keep - 1] <= "\udbff":
            keep -= 1
            if keep == start:
                return ""
        return _l.from_units(text[start:keep])


class _AllCaps(InputFilter):
    def __init__(self, locale=None):
        pass

    def filter(self, source, start, end, dest, dstart, dend):
        text = _l.units(_l._text(source))[start:end]
        upper = _l.from_units(text).upper()
        return None if upper == _l.from_units(text) else upper


InputFilter.LengthFilter, InputFilter.AllCaps = _LengthFilter, _AllCaps


def _char_sequence(text):
    # Keep custom length()/charAt() behavior, including exceptions. Only Java
    # strings (also exposed as Python str) become a sequence of UTF-16 units.
    if isinstance(text, str):
        return _l.units(str.__str__(text))
    if text is None:
        raise NullPointerException("text is null")
    if not isinstance(text, CharSequence):
        raise TypeError(f"Expected a CharSequence, got {type(text).__name__}")
    return text


def _sequence_length(text):
    return len(text) if isinstance(text, str) else text.length()


def _sequence_char_at(text, index):
    return text[index] if isinstance(text, str) else text.charAt(index)


def _join_delimiter(delimiter):
    if delimiter is None:
        return "null"
    text = _char_sequence(delimiter)
    if isinstance(text, str):
        return text
    return "".join(_sequence_char_at(text, index) for index in range(_sequence_length(text)))


class TextUtils(Object):
    TruncateAt = _l.HostFirst("android.text.TextUtils$TruncateAt", _TruncateAt)
    CAP_MODE_CHARACTERS, CAP_MODE_WORDS, CAP_MODE_SENTENCES = 0x1000, 0x2000, 0x4000

    def __init__(self):
        raise _l.unsupported("android.text.TextUtils cannot be constructed")

    @staticmethod
    def isEmpty(text):
        if text is None:
            return True
        if isinstance(text, str):
            return str.__len__(text) == 0
        return _sequence_length(_char_sequence(text)) == 0

    @staticmethod
    def equals(first, second):
        if first is second:
            return True
        if first is None or second is None:
            return False
        first, second = _char_sequence(first), _char_sequence(second)
        length = _sequence_length(first)
        if length != _sequence_length(second):
            return False
        if isinstance(first, str) and isinstance(second, str):
            return first == second
        return all(_sequence_char_at(first, index) == _sequence_char_at(second, index) for index in range(length))

    @staticmethod
    def join(delimiter, tokens):
        if tokens is None:
            raise NullPointerException("tokens is null")
        if isinstance(tokens, _l.Iterable):
            values = tokens.iterator()
            if not values.hasNext():
                return ""
            parts = [_l.jstr(values.next())]
            while values.hasNext():
                parts.append(_join_delimiter(delimiter))
                parts.append(_l.jstr(values.next()))
            return _l.from_units("".join(parts))
        values = iter(tokens)
        try:
            parts = [_l.jstr(next(values))]
        except StopIteration:
            return ""
        for item in values:
            parts.append(_join_delimiter(delimiter))
            parts.append(_l.jstr(item))
        return _l.from_units("".join(parts))

    @staticmethod
    def split(text, expression):
        text = _l._text(text)
        if not text:
            return []
        compiled = expression._compiled if hasattr(expression, "_compiled") else _l.translate_regex(expression)
        return _l.regex_split(compiled, text, -1)

    @staticmethod
    def htmlEncode(text):
        return "".join({"<": "&lt;", ">": "&gt;", "&": "&amp;", "'": "&#39;", '"': "&quot;"}.get(char, char)
                       for char in _l._text(text))

    @staticmethod
    def isDigitsOnly(text):
        return all(unicodedata.category(char) == "Nd" for char in _l._text(text))

    @staticmethod
    def isGraphic(text):
        chars = text if isinstance(text, str) and len(text) == 1 else _l._text(text)
        return any(unicodedata.category(char) not in ("Cc", "Cf", "Cs", "Cn", "Zl", "Zp", "Zs") for char in chars)

    @staticmethod
    def getTrimmedLength(text):
        text = _char_sequence(text)
        length, start = _sequence_length(text), 0
        while start < length and _sequence_char_at(text, start) <= " ":
            start += 1
        end = length
        while end > start and _sequence_char_at(text, end - 1) <= " ":
            end -= 1
        return end - start

    @staticmethod
    def substring(source, start, end):
        return _l.String(_l._text(source)).substring(start, end)

    @staticmethod
    def indexOf(text, needle, start=0, end=None):
        source = _l.units(_l._text(text))
        return source.find(_l.units(_l._text(needle)), start, len(source) if end is None else end)

    @staticmethod
    def lastIndexOf(text, needle, start=0, last=None):
        source = _l.units(_l._text(text))
        last = len(source) - 1 if last is None else last
        return source.rfind(_l.units(_l._text(needle)), start, last + 1)

    @staticmethod
    def regionMatches(first, first_offset, second, second_offset, length):
        one, two = _l.units(_l._text(first)), _l.units(_l._text(second))
        if first_offset < 0 or second_offset < 0 or first_offset + length > len(one) or \
                second_offset + length > len(two):
            return False
        return one[first_offset:first_offset + length] == two[second_offset:second_offset + length]

    @staticmethod
    def stringOrSpannedString(text):
        if text is None:
            return None
        if isinstance(text, SpannedString) or isinstance(text, str):
            return text
        return SpannedString(text) if isinstance(text, _SpanText) else _l._text(text)

    @staticmethod
    def concat(*texts):
        if len(texts) == 1 and isinstance(texts[0], (list, tuple)):
            texts = texts[0]
        if not any(isinstance(item, _SpanText) for item in texts):
            return "".join("null" if item is None else _l._text(item) for item in texts)
        builder = SpannableStringBuilder()
        for item in texts:
            builder.append(item)
        return SpannedString(builder)

    @staticmethod
    def replace(template, sources, destinations):
        builder = SpannableStringBuilder(template)
        for source, destination in zip(sources, destinations):
            where = TextUtils.indexOf(builder, source)
            if where >= 0:
                builder.replace(where, where + _l.utf16_length(source), destination)
        return builder

    @staticmethod
    def expandTemplate(template, *values):
        if len(values) == 1 and isinstance(values[0], (list, tuple)):
            values = values[0]
        if len(values) > 9:
            raise IllegalArgumentException("max of 9 values are supported")
        builder, index = SpannableStringBuilder(template), 0
        while index < builder.length():
            if builder.charAt(index) != "^":
                index += 1
                continue
            following = builder.charAt(index + 1) if index + 1 < builder.length() else ""
            if following == "^":
                builder.delete(index + 1, index + 2)
                index += 1
            elif following and following in "123456789":
                which = int(following) - 1
                if which >= len(values):
                    raise IllegalArgumentException(f"template requests value ^{which + 1}; only {len(values)} provided")
                builder.replace(index, index + 2, values[which])
                index += _l.utf16_length(_l._text(values[which]))
            else:
                index += 1
        return builder

    @staticmethod
    def copySpansFrom(source, start, end, kind, destination, offset):
        for what in source.getSpans(start, end, kind):
            span_start, span_end = max(source.getSpanStart(what), start), min(source.getSpanEnd(what), end)
            destination.setSpan(what, span_start - start + offset, span_end - start + offset,
                                source.getSpanFlags(what))

    @staticmethod
    def ellipsize(*args):
        raise _l.unsupported("TextUtils.ellipsize needs text measurement from the host")


# --- Html ----------------------------------------------------------------------------------

_HEADINGS = (1.5, 1.4, 1.3, 1.2, 1.1, 1.0)
_BLOCK_FLAGS = {"p": 1, "div": 16, "blockquote": 32, "ul": 8, "li": 4}
_HTML_COLORS = {"darkgray": 0xFFA9A9A9, "gray": 0xFF808080, "lightgray": 0xFFD3D3D3, "darkgrey": 0xFFA9A9A9,
                "grey": 0xFF808080, "lightgrey": 0xFFD3D3D3, "green": 0xFF008000}


def _html_color(text):
    from .android_graphics import Color
    if not text:
        return None
    named = _HTML_COLORS.get(text.lower())
    if named is not None:
        return _l.i32(named)
    try:
        return Color.parseColor(text)
    except IllegalArgumentException:
        try:
            return _l.i32(_l.Integer.decode(text) | 0xFF000000) if text[:1] != "#" else None
        except _l.NumberFormatException:
            return None


def _from_html(source, flags):
    from html.parser import HTMLParser
    builder = SpannableStringBuilder()
    stack = []

    def newlines(count):
        text = builder._chars
        if not text:
            return
        existing = len(text) - len(text.rstrip("\n"))
        if existing < count:
            builder.append("\n" * (count - existing))

    def margin(tag):
        return 1 if flags & _BLOCK_FLAGS.get(tag, 2 if tag[:1] == "h" else 0) else 2

    class Parser(HTMLParser):
        def handle_starttag(self, tag, attributes):
            attributes = dict(attributes)
            if tag == "br":
                builder.append("\n")
                return
            if tag == "img":
                builder.append("\ufffc")
                return
            spans = []
            if tag in ("p", "div", "blockquote", "ul", "li") or tag in ("h1", "h2", "h3", "h4", "h5", "h6"):
                newlines(margin(tag))
            if tag in ("b", "strong"):
                spans.append(StyleSpan(1))
            elif tag in ("i", "em", "cite", "dfn"):
                spans.append(StyleSpan(2))
            elif tag == "u":
                spans.append(UnderlineSpan())
            elif tag in ("s", "strike", "del"):
                spans.append(StrikethroughSpan())
            elif tag == "big":
                spans.append(RelativeSizeSpan(1.25))
            elif tag == "small":
                spans.append(RelativeSizeSpan(0.8))
            elif tag == "sup":
                spans.append(SuperscriptSpan())
            elif tag == "sub":
                spans.append(SubscriptSpan())
            elif tag == "tt":
                spans.append(TypefaceSpan("monospace"))
            elif tag == "a":
                if attributes.get("href") is not None:
                    spans.append(URLSpan(attributes["href"]))
            elif tag == "font":
                color = _html_color(attributes.get("color"))
                if color is not None:
                    spans.append(ForegroundColorSpan(color))
                if attributes.get("face"):
                    spans.append(TypefaceSpan(attributes["face"]))
            elif tag in ("h1", "h2", "h3", "h4", "h5", "h6"):
                spans.extend((RelativeSizeSpan(_HEADINGS[int(tag[1]) - 1]), StyleSpan(1)))
            stack.append((tag, builder.length(), spans))

        def handle_endtag(self, tag):
            for index in range(len(stack) - 1, -1, -1):
                if stack[index][0] == tag:
                    _tag, start, spans = stack.pop(index)
                    if builder.length() > start:
                        for span in spans:
                            builder.setSpan(span, start, builder.length(), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    break
            if tag in ("p", "div", "blockquote", "ul", "li") or tag in ("h1", "h2", "h3", "h4", "h5", "h6"):
                newlines(margin(tag))

        def handle_data(self, data):
            out = []
            for char in data:
                if char in " \n\t\r":
                    previous = out[-1] if out else builder._chars[-1:] or "\n"
                    if previous not in " \n":
                        out.append(" ")
                else:
                    out.append(char)
            if out:
                builder.append("".join(out))

    parser = Parser(convert_charrefs=True)
    parser.feed(source)
    parser.close()
    return builder


class Html(Object):
    FROM_HTML_MODE_LEGACY, FROM_HTML_MODE_COMPACT = 0, 63
    FROM_HTML_SEPARATOR_LINE_BREAK_PARAGRAPH, FROM_HTML_SEPARATOR_LINE_BREAK_HEADING = 1, 2
    FROM_HTML_SEPARATOR_LINE_BREAK_LIST_ITEM, FROM_HTML_SEPARATOR_LINE_BREAK_LIST = 4, 8
    FROM_HTML_SEPARATOR_LINE_BREAK_DIV, FROM_HTML_SEPARATOR_LINE_BREAK_BLOCKQUOTE = 16, 32
    FROM_HTML_OPTION_USE_CSS_COLORS = 256
    TO_HTML_PARAGRAPH_LINES_CONSECUTIVE, TO_HTML_PARAGRAPH_LINES_INDIVIDUAL = 0, 1

    def __init__(self):
        raise _l.unsupported("android.text.Html cannot be constructed")

    @staticmethod
    def fromHtml(source, flags=0, image_getter=None, tag_handler=None):
        if image_getter is not None or tag_handler is not None:
            raise _l.unsupported("Html.fromHtml image getters and tag handlers are not supported")
        return _from_html(_l._text(source, "source"), flags)

    @staticmethod
    def escapeHtml(text):
        out, text = [], _l._text(text)
        index = 0
        while index < len(text):
            char = text[index]
            if char == "<":
                out.append("&lt;")
            elif char == ">":
                out.append("&gt;")
            elif char == "&":
                out.append("&amp;")
            elif ord(char) > 0x7E or char < " ":
                out.append("&#%d;" % ord(char))
            elif char == " ":
                while text[index + 1:index + 2] == " ":
                    out.append("&nbsp;")
                    index += 1
                out.append(" ")
            else:
                out.append(char)
            index += 1
        return "".join(out)

    @staticmethod
    def toHtml(*args):
        raise _l.unsupported("Html.toHtml is not supported")


# --- the key listener of a field -------------------------------------------------------------
KEY_OPERATIONS = ("ui.text_editable",)


class KeyListener(Object):
    """``android.text.method.KeyListener``: what makes a field take typing. Opaque: a field has one or has none."""


class _FieldKeyListener(KeyListener):
    pass


_KEYS = _FieldKeyListener()


def _get_key_listener(view, *args):
    """``TextView.getKeyListener()`` of a field: null once ``setKeyListener(None)`` made it read-only."""
    from ayu_bridge import runtime
    if args:
        raise TypeError("getKeyListener takes no arguments")
    return _KEYS if runtime.call("ui.text_editable", {"view": view}) else None


def _set_key_listener(view, *args):
    """``TextView.setKeyListener``: without a listener the field takes no typing and shows no keyboard; its text can
    still be selected, copied and set by the program."""
    from ayu_bridge import runtime
    if len(args) != 1 or (args[0] is not None and not isinstance(args[0], KeyListener)):
        raise TypeError("setKeyListener takes a KeyListener or null")
    runtime.call("ui.text_editable", {"view": view, "editable": args[0] is not None})


for _member in (_get_key_listener, _set_key_listener):
    _member.__ayu_receiver__, _member.__ayu_requires__ = True, KEY_OPERATIONS


CLASSES = _l.register({
    "android.text.Spanned": Spanned,
    "android.text.Spannable": Spannable,
    "android.text.Editable": Editable,
    "android.text.SpannedString": SpannedString,
    "android.text.SpannableString": SpannableString,
    "android.text.SpannableStringBuilder": SpannableStringBuilder,
    "android.text.TextUtils": TextUtils,
    "android.text.TextUtils$TruncateAt": _TruncateAt,
    "android.text.TextWatcher": TextWatcher,
    "android.text.InputType": InputType,
    "android.text.InputFilter": InputFilter,
    "android.text.InputFilter$LengthFilter": _LengthFilter,
    "android.text.InputFilter$AllCaps": _AllCaps,
    "android.text.Html": Html,
    "android.text.Layout": Layout,
    "android.text.Layout$Alignment": _Alignment,
    "android.text.method.KeyListener": KeyListener,
    "android.text.style.CharacterStyle": CharacterStyle,
    "android.text.style.MetricAffectingSpan": MetricAffectingSpan,
    "android.text.style.UpdateAppearance": UpdateAppearance,
    "android.text.style.UpdateLayout": UpdateLayout,
    "android.text.style.ClickableSpan": ClickableSpan,
    "android.text.style.ForegroundColorSpan": ForegroundColorSpan,
    "android.text.style.BackgroundColorSpan": BackgroundColorSpan,
    "android.text.style.StyleSpan": StyleSpan,
    "android.text.style.UnderlineSpan": UnderlineSpan,
    "android.text.style.StrikethroughSpan": StrikethroughSpan,
    "android.text.style.SuperscriptSpan": SuperscriptSpan,
    "android.text.style.SubscriptSpan": SubscriptSpan,
    "android.text.style.TypefaceSpan": TypefaceSpan,
    "android.text.style.RelativeSizeSpan": RelativeSizeSpan,
    "android.text.style.ScaleXSpan": ScaleXSpan,
    "android.text.style.AbsoluteSizeSpan": AbsoluteSizeSpan,
    "android.text.style.URLSpan": URLSpan,
    "android.text.style.QuoteSpan": QuoteSpan,
})

# Install before HOST_MEMBERS captures TextUtils.join, so the host facade's
# SDK-served member and the local class share the same dispatch path.
from _ayu_xposed_helpers import install as _install_helper_hooks
_install_helper_hooks(CLASSES)

def _text_layout(view, *args):
    """``TextView.getLayout()``: null until the text has been laid out at a width."""
    from ayu_bridge import runtime
    if args:
        raise TypeError("getLayout takes no arguments")
    found = runtime.call("ui.text_layout", {"view": view})
    return None if found is None else Layout._of(found)


_text_layout.__ayu_receiver__, _text_layout.__ayu_requires__, _text_layout.__ayu_returns__ = True, ("ui.text_layout",), Layout

def _field_length(view, *args):
    """``TextView.length()`` of a field: the UTF-16 units of its text, read from the live text."""
    if args:
        raise TypeError("length takes no arguments")
    return _field_text(view).length()


def _set_hint_color(view, *args):
    """``EditTextBoldCursor.setHintColor(int)``: the placeholder's colour, the plain field's ``setHintTextColor``."""
    from ayu_bridge import NativeMethod, WireTarget, runtime
    color = _l.unbox(args[0]) if len(args) == 1 else None
    if type(color) is not int:
        raise TypeError("setHintColor takes a colour int")
    return NativeMethod(runtime, runtime.require(), WireTarget(view._target()), "setHintTextColor")(color)


_field_length.__ayu_receiver__, _field_length.__ayu_requires__ = True, FIELD_OPERATIONS
_set_hint_color.__ayu_receiver__, _set_hint_color.__ayu_requires__ = True, ()

# The host's ``TextUtils`` answers ``isEmpty`` alone; the rest is pure text logic, served here.
# ``ellipsize`` needs text measurement and stays missing.
HOST_MEMBERS = {"android.text.TextUtils": {
    name: getattr(TextUtils, name) for name in (
        "CAP_MODE_CHARACTERS", "CAP_MODE_WORDS", "CAP_MODE_SENTENCES", "equals", "join", "split", "htmlEncode", "isDigitsOnly",
        "isGraphic", "getTrimmedLength", "substring", "indexOf", "lastIndexOf", "regionMatches", "stringOrSpannedString",
        "concat", "replace", "expandTemplate", "copySpansFrom")}}
HOST_MEMBERS.update({name: {"getLayout": _text_layout} for name in ("android.widget.TextView", "android.widget.Button", "android.widget.CheckBox")})
for _name in ("android.widget.TextView", "android.widget.Button"):
    HOST_MEMBERS[_name]["setText"] = _label_set_text
HOST_MEMBERS.update({name: {"getText": _field_text, "setText": _field_set_text, "setFilters": _set_filters, "getFilters": _get_filters,
                            "getKeyListener": _get_key_listener, "setKeyListener": _set_key_listener, "length": _field_length,
                            "getLayout": _text_layout}
                     for name in ("android.widget.EditText", "org.telegram.ui.Components.EditTextBoldCursor")})
HOST_MEMBERS["org.telegram.ui.Components.EditTextBoldCursor"]["setHintColor"] = _set_hint_color
