"""``ChatActivity.ReplyQuote``: the part of a message a reply quotes.

Android's value object: a text range of a ``MessageObject`` (``start`` and ``end`` in UTF-16 units
of ``messageOwner.message``), trimmed of surrounding whitespace, with the entities of the range a
quote keeps (bold, italic, underline, strike, spoiler, custom emoji). The send-message hook carries
it as ``SendMessageParams.replyQuote`` (``protocol-telegram.md``); the class is attached to
``ChatActivity`` here because the quote has nothing else to do with a chat screen.

Not provided: quotes of a to-do item (``from(message, taskId)``), of a poll option
(``fromPollOption``) and of a rich message (``fromRich``), and ``checkEdit``. The longest quote is
Android's default ``quoteLengthMax`` of 1024 units; the server's current value is not read.
"""
from __future__ import annotations

from . import java_lang as _l
from . import telegram_messenger as messenger
from . import telegram_tl as tl
from . import telegram_ui

TLRPC = tl.TLRPC
QUOTE_LENGTH_MAX = 1024
_INT_MIN, _INT_MAX = -(1 << 31), (1 << 31) - 1
# The entities a quote keeps, as Android copies them: a new object of the same class.
_KEPT = ("TL_messageEntityBold", "TL_messageEntityItalic", "TL_messageEntityUnderline", "TL_messageEntityStrike",
         "TL_messageEntitySpoiler", "TL_messageEntityCustomEmoji")


def _int(value, what):
    if type(value) is not int or not _INT_MIN <= value <= _INT_MAX:
        raise TypeError(what + " must be an int")
    return value


def _message(value):
    if value is not None and not isinstance(value, messenger.MessageObject):
        raise TypeError("Expected a MessageObject")
    return value


def _full_text(message):
    """``messageOwner.message`` of a message that has one, as UTF-16 units; None otherwise."""
    owner = None if message is None else message.messageOwner
    text = None if owner is None or isinstance(owner, TLRPC.TL_messageService) else owner.message
    return None if text is None else _l.units(str.__str__(text))


def _whitespace(unit):
    # A surrogate is no whitespace; Java asks each char by itself.
    return not "\ud800" <= unit <= "\udfff" and _l.Character.isWhitespace(unit)


class ReplyQuote(messenger._Java):
    """``ChatActivity.ReplyQuote``; made by ``from``, never by a constructor."""
    _FIELDS = ("peerId", "message", "start", "end", "task_id", "option_id", "outdated", "todo", "poll", "text", "entities",
               "offset", "length", "task", "answer")

    def __init__(self, *arguments):
        raise TypeError("ChatActivity.ReplyQuote has no public constructor")

    def __setattr__(self, name, value):
        if name == "peerId" or name not in ReplyQuote._FIELDS:
            raise AttributeError(f"ReplyQuote.{name} cannot be assigned")
        object.__setattr__(self, name, value)

    @staticmethod
    def _make(message, start, end):
        quote = object.__new__(ReplyQuote)
        quote.__dict__.update(peerId=message.getDialogId(), message=message, start=start, end=end, task_id=-1, option_id=None,
                              outdated=False, todo=False, poll=False, text=None, entities=None, offset=0, length=0,
                              task=None, answer=None)
        quote._update()
        return quote

    @staticmethod
    def _ayu_from_wire(message, wire):
        """The quote of an outgoing reply as the host describes it: ``{text, offset, entities}`` of ``message``."""
        text = wire.get("text") if isinstance(wire, dict) else None
        offset, entities = (wire.get("offset"), wire.get("entities") or ()) if isinstance(wire, dict) else (None, ())
        if (not isinstance(text, str) or not text or message is None or not set(wire) <= {"text", "offset", "entities"}
                or offset is not None and (type(offset) is not int or not 0 <= offset <= _INT_MAX) or not isinstance(entities, (list, tuple))):
            raise messenger._runtime_error("Host sent an invalid reply quote")
        full, length = _full_text(message), _l.utf16_length(text)
        if offset is None:
            # The composer did not say where the text stands: where the message has it first, as the server looks for it.
            offset = max(0, -1 if full is None else full.find(_l.units(text)))
        quote = object.__new__(ReplyQuote)
        quote.__dict__.update(peerId=message.getDialogId(), message=message, start=offset, end=offset + length, task_id=-1,
                              option_id=None, outdated=False, todo=False, poll=False, text=text, offset=offset, length=length,
                              entities=tl._array_list([tl.from_bridge(item, TLRPC.MessageEntity) for item in entities]) if entities else None,
                              task=None, answer=None)
        return quote

    def _update(self):
        """Android's ``update()`` for a text quote: the trimmed range, its text and the entities inside it."""
        full = _full_text(self.message)
        start, end = self.start, self.end
        if full is None or end < start or end > len(full) or start > len(full) or start < 0 or end < 0:
            return False
        while start < end and _whitespace(full[start]):
            start += 1
        while end > start and _whitespace(full[end - 1]):
            end -= 1
        if start == end:
            return False
        values = self.__dict__
        values["text"], values["start"], values["end"] = _l.from_units(full[start:end]), start, end
        kept = []
        for entity in self.message.messageOwner.entities or ():
            name = type(entity).__name__
            if name not in _KEPT or not (max(start, end) >= min(entity.offset, entity.offset + entity.length)
                                         and max(entity.offset, entity.offset + entity.length) >= min(start, end)):
                continue
            first, last = entity.offset - start, entity.offset + entity.length - start
            if first < 0 and last < 0 or first > end and last > end:
                continue
            copy = getattr(TLRPC, name)()
            if name == "TL_messageEntityCustomEmoji":
                copy.document_id = entity.document_id
            copy.offset = max(0, first)
            copy.length = min(last, end - start) - copy.offset
            if copy.length > 0:
                kept.append(copy)
        # Android keeps null when the range holds no entity it copies.
        values["entities"] = tl._array_list(kept) if kept else None
        values["offset"], values["length"] = start, end - start
        return True

    @staticmethod
    def getFullLength(messageObject):
        full = _full_text(_message(messageObject))
        return 0 if full is None else len(full)

    def getQuoteOffset(self):
        return self.start

    def getText(self):
        return self.text

    def getEntities(self):
        return self.entities

    def getFilteredEntities(self):
        return None if self.entities is None else tl._array_list(list(self.entities))

    def isValid(self):
        return bool(self.text)

    def limited(self):
        return self.text is not None and self.message is not None and _l.utf16_length(self.text) > QUOTE_LENGTH_MAX

    def _ayu_wire(self):
        """What a reply sends of the quote, as Android's ``createReplyInput`` reads it; None for a quote without a text."""
        if self.todo or self.poll:
            raise _l.unsupported("A reply to a to-do item or a poll option cannot be set by a send-message hook")
        text = self.getText()
        if not text:
            return None
        if not isinstance(text, str):
            raise TypeError("ReplyQuote.text is a String")
        entities = self.getFilteredEntities()
        return {"text": str.__str__(text), "offset": _int(self.start, "ReplyQuote.start"), "entities": list(entities or ())}


def _from(messageObject, *range_):
    """``from(message)``, ``from(message, start, end)`` and ``from(message, text, offset)``."""
    message = _message(messageObject)
    if not range_:
        if _full_text(message) is None:
            return None
        return _from(message, 0, min(QUOTE_LENGTH_MAX, ReplyQuote.getFullLength(message)))
    if len(range_) == 2 and isinstance(range_[0], str) or len(range_) == 2 and range_[0] is None:
        text, offset = range_[0], _int(range_[1], "offset")
        full = _full_text(message)
        if full is None or text is None:
            return None
        start = _find_quote_start(full, _l.units(str.__str__(text)), offset)
        return None if start < 0 else ReplyQuote._make(message, start, start + _l.utf16_length(text))
    if len(range_) == 2:
        start, end = _int(range_[0], "start"), _int(range_[1], "end")
        return None if message is None else ReplyQuote._make(message, start, end)
    if len(range_) == 1 and type(range_[0]) is int:
        raise _l.unsupported("ReplyQuote.from(message, taskId) is not provided: a to-do item cannot be quoted")
    raise TypeError("ReplyQuote.from(message[, start, end])")


def _find_quote_start(full, quote, offset):
    """``MessageObject.findQuoteStart``: the text at ``offset``, else the occurrence nearest to it."""
    if offset == -1:
        return full.find(quote)
    if offset >= 0 and offset + len(quote) < len(full) and full.startswith(quote, offset):
        return offset
    # Java's indexOf takes a negative start as 0, its lastIndexOf finds nothing before 0.
    following = full.find(quote, max(0, offset))
    preceding = full.rfind(quote, 0, min(offset, len(full) - len(quote)) + len(quote)) if offset >= 0 else -1
    if following == -1:
        return preceding
    if preceding == -1:
        return following
    return following if following - offset < offset - preceding else preceding


# ``from`` is a Python keyword: plugins reach the method with ``getattr(ReplyQuote, "from")``.
setattr(ReplyQuote, "from", staticmethod(_from))
# A nested class is an attribute of its outer class.
telegram_ui.ChatActivity.ReplyQuote = ReplyQuote

CLASSES = _l.register({
    "org.telegram.ui.ChatActivity$ReplyQuote": ReplyQuote,
})
