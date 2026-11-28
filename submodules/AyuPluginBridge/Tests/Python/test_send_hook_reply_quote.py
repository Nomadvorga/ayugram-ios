"""The reply quote in the send-message hook: ``SendMessageParams.replyQuote`` and ``ChatActivity.ReplyQuote``.

The host is synthetic and plugin sources are test-authored.
"""
from __future__ import annotations

import json
import unittest

import test_telegram_host as telegram  # first: it puts the SDK on the path
import ayu_bridge as bridge
import _ayu_javalib as javalib
from _ayu_javalib import telegram_messenger as messenger
from _ayu_javalib import telegram_quote as quotes
from _ayu_javalib import telegram_tl as tl

R = tl.TLRPC
Quote = quotes.ReplyQuote
make = getattr(Quote, "from")
IMPORTS = ("from base_plugin import HookResult, HookStrategy\nfrom org.telegram.ui import ChatActivity\n")
# Quotes the whole replied message unless the reply already quotes something, as quote-reply plugins do.
HOOK = """    def on_plugin_load(self):
        self.add_on_send_message_hook()

    def on_send_message_hook(self, account, params):
        if params.replyToMsg is None or params.replyQuote is not None or getattr(params.replyToMsg.messageOwner, "ayuDeleted", None):
            return HookResult()
        create_quote = getattr(ChatActivity.ReplyQuote, "from")
        params.replyQuote = create_quote(params.replyToMsg)
        return HookResult(strategy=HookStrategy.MODIFY, params=params)
"""


def entity(kind, offset, length, **fields):
    value = getattr(R, kind)()
    value.offset, value.length = offset, length
    for name, field in fields.items():
        setattr(value, name, field)
    return value


def replied(text="  The quick brown fox  ", entities=(), message_id=41, chat=5):
    message = R.TL_message()
    message.id, message.message, message.date = message_id, text, 1
    message.peer_id = R.TL_peerChat()
    message.peer_id.chat_id = chat
    message.entities = tl._array_list(list(entities))
    # The entities travel only with their flag, as in a message of the server.
    message.flags = 128 if entities else 0
    return message


def wire(text="answer", message=None, **more):
    return {"peer": -5, "message": text, "replyToMsg": (message or replied()).to_bridge(), **more}


class ReplyQuoteTests(telegram.TelegramCase):
    def deliver(self, values=None):
        return messenger.SendMessageParams._ayu_from_wire(values or wire(), 0)

    def test_the_hook_quotes_the_replied_message(self):
        scope = self.load(body=HOOK, imports=IMPORTS)
        registered = self.host.last("telegram.hooks.send_message")
        bold = entity("TL_messageEntityBold", 6, 5)
        result = self.fire(scope, registered["callback"], 0, wire(message=replied(entities=[bold])))
        self.assertEqual(result["strategy"], 2)
        quote = result["params"]["replyQuote"]
        # Trimmed, with where it starts in the message and the entity moved with it.
        self.assertEqual((quote["text"], quote["offset"]), ("The quick brown fox", 2))
        kept = [tl.from_bridge(item, R.MessageEntity) for item in quote["entities"]]
        self.assertEqual([(type(item).__name__, item.offset, item.length) for item in kept], [("TL_messageEntityBold", 4, 5)])
        self.assertEqual(result["params"]["replyToMsg"], 41)
        # No reply, a reply that already quotes, and a message without a text are left alone.
        self.assertEqual(self.fire(scope, registered["callback"], 0, {"peer": -5, "message": "plain"}), {"strategy": 0, "params": None})
        quoted = wire(replyQuote={"text": "quick", "offset": 6, "entities": []})
        self.assertEqual(self.fire(scope, registered["callback"], 0, quoted), {"strategy": 0, "params": None})
        answer = self.fire(scope, registered["callback"], 0, wire(message=replied(text="   ")))
        # Android's object for a text of whitespace has no text, and a reply sends nothing of it.
        self.assertEqual((answer["strategy"], "replyQuote" in answer["params"]), (2, False))

    def test_the_delivered_quote_is_android_s_object_and_only_a_change_is_sent_back(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            self.assertIs(javalib.local_class("org.telegram.ui.ChatActivity").ReplyQuote, Quote)
            self.assertIsNone(self.deliver().replyQuote)
            italic = entity("TL_messageEntityItalic", 0, 5)
            params = self.deliver(wire(replyQuote={"text": "quick", "offset": 6, "entities": [italic.to_bridge()]}))
            quote = params.replyQuote
            self.assertIsInstance(quote, Quote)
            self.assertIs(quote.message, params.replyToMsg)
            self.assertEqual((quote.text, quote.getText(), quote.start, quote.end, quote.offset, quote.length, quote.peerId),
                             ("quick", "quick", 6, 11, 6, 5, -5))
            self.assertEqual((quote.todo, quote.poll, quote.outdated, quote.task_id, quote.isValid(), quote.limited(), quote.getQuoteOffset()),
                             (False, False, False, -1, True, False, 6))
            self.assertEqual([(type(item).__name__, item.offset, item.length) for item in quote.getEntities()], [("TL_messageEntityItalic", 0, 5)])
            params.message = "other"
            self.assertNotIn("replyQuote", params._ayu_to_wire())
            # Another range of the same message, set as a new object or in place.
            params.replyQuote = make(params.replyToMsg, 12, 17)
            self.assertEqual(params._ayu_to_wire()["replyQuote"], {"text": "brown", "offset": 12, "entities": []})
            params = self.deliver(wire(replyQuote={"text": "quick", "offset": 6, "entities": []}))
            params.replyQuote.text = "fox"
            params.replyQuote.start = 18
            self.assertEqual(params._ayu_to_wire()["replyQuote"], {"text": "fox", "offset": 18, "entities": []})
            # Cleared: a reply without a quote.
            params.replyQuote = None
            answer = params._ayu_to_wire()
            self.assertTrue("replyQuote" in answer and answer["replyQuote"] is None)
            # A quote whose place the host did not record stands where the message has the text first.
            unplaced = self.deliver(wire(message=replied(text="fox and fox"), replyQuote={"text": "fox", "offset": None, "entities": []}))
            self.assertEqual((unplaced.replyQuote.start, unplaced.replyQuote.end), (0, 3))
            self.assertNotIn("replyQuote", unplaced._ayu_to_wire())

    def test_android_s_factories(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            emoji = "a\U0001F600b  "
            entities = [entity("TL_messageEntityBold", 0, 3), entity("TL_messageEntityTextUrl", 0, 4, url="https://example.org/"),
                        entity("TL_messageEntityCustomEmoji", 1, 2, document_id=77), entity("TL_messageEntitySpoiler", 3, 3),
                        entity("TL_messageEntityCode", 0, 4)]
            message = messenger.MessageObject(0, replied(text=emoji, entities=entities))
            whole = make(message)
            # UTF-16 units: the emoji is two; the text URL and the code are not kept.
            self.assertEqual((whole.text, whole.start, whole.end, whole.length), ("a\U0001F600b", 0, 4, 4))
            self.assertEqual([(type(item).__name__, item.offset, item.length) for item in whole.entities],
                             [("TL_messageEntityBold", 0, 3), ("TL_messageEntityCustomEmoji", 1, 2), ("TL_messageEntitySpoiler", 3, 1)])
            self.assertEqual(whole.entities[1].document_id, 77)
            self.assertEqual(Quote.getFullLength(message), 6)
            part = make(message, 3, 6)
            self.assertEqual((part.text, part.start, part.end), ("b", 3, 4))
            self.assertEqual([(type(item).__name__, item.offset, item.length) for item in part.entities],
                             [("TL_messageEntityCustomEmoji", 0, 0), ("TL_messageEntitySpoiler", 0, 1)][1:])
            # A range outside the text leaves Android's object without a text.
            outside = make(message, 2, 99)
            self.assertEqual((outside.text, outside.isValid(), outside._ayu_wire()), (None, False, None))
            long = messenger.MessageObject(0, replied(text="x" * 3000))
            self.assertEqual((make(long).length, make(long).limited()), (1024, False))
            # ``from(message, text, offset)``: the text at the offset, else its nearest occurrence.
            fox = messenger.MessageObject(0, replied(text="fox one fox two fox"))
            self.assertEqual([getattr(make(fox, "fox", offset), "start", None) for offset in (-1, 0, 8, 6, 3, 15)], [0, 0, 8, 8, 0, 16])
            self.assertIsNone(make(fox, "cat", 0))
            self.assertIsNone(make(fox, None, 0))
            self.assertIsNone(make(None))
            self.assertIsNone(make(None, 0, 1))
            service = R.TL_messageService()
            service.id, service.peer_id = 3, replied().peer_id
            self.assertIsNone(make(messenger.MessageObject(0, service)))
            for refused in (lambda: make(fox, 3), lambda: Quote.fromPollOption(fox, b"1"), lambda: Quote.fromRich(fox, [], 0),
                            lambda: whole.checkEdit(fox)):
                with self.assertRaises(bridge.UnsupportedAPI):
                    refused()
            for wrong in (lambda: Quote(fox, 0, 1), lambda: make("text"), lambda: make(fox, 0.5, 2), lambda: make(fox, 0, 1, 2)):
                with self.assertRaises(TypeError):
                    wrong()
            with self.assertRaises(AttributeError):
                whole.peerId = 9

    def test_what_the_host_cannot_send_is_refused(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            def refused(change, values=None, error=bridge.UnsupportedAPI):
                params = self.deliver(values)
                change(params)
                with self.assertRaises(error):
                    params._ayu_to_wire()

            other = messenger.MessageObject(0, replied(message_id=42))
            elsewhere = messenger.MessageObject(0, replied(chat=6))
            refused(lambda params: setattr(params, "replyQuote", make(other)))
            refused(lambda params: setattr(params, "replyQuote", make(elsewhere)))
            refused(lambda params: setattr(params, "replyQuote", make(other)), {"peer": -5, "message": "plain"})
            refused(lambda params: setattr(params, "replyQuote", "The quick"), error=TypeError)

            def todo(params):
                params.replyQuote = make(params.replyToMsg)
                params.replyQuote.todo = True
            refused(todo)
            # The same message built again by the plugin is still the replied message.
            params = self.deliver()
            params.replyQuote = make(messenger.MessageObject(0, replied()), 6, 11)
            self.assertEqual(params._ayu_to_wire()["replyQuote"]["text"], "quick")
            for invalid in ({"text": "", "offset": 0, "entities": []}, {"text": "quick", "offset": -1, "entities": []}, {"text": "quick", "extra": 1},
                            "quick", {"text": "quick", "offset": "6"}):
                with self.assertRaises(bridge.ProtocolError):
                    self.deliver(wire(replyQuote=invalid))
            with self.assertRaises(bridge.ProtocolError):
                self.deliver({"peer": -5, "message": "plain", "replyQuote": {"text": "quick", "offset": 6, "entities": []}})

    def test_preflight_takes_the_quote_and_keeps_the_other_quotes_blocked(self):
        def blockers(body):
            report = json.loads(bridge.preflight_plugin_json(telegram.harness.source("quote", body, IMPORTS)))
            return sorted((entry["code"], entry["detail"]) for entry in report["blockers"])

        self.assertEqual(blockers(HOOK), [])
        self.assertEqual(blockers(HOOK.replace('getattr(ChatActivity.ReplyQuote, "from")', "ChatActivity.ReplyQuote.fromRich")),
                         [("MEMBER", "org.telegram.ui.ChatActivity$ReplyQuote.fromRich")])


if __name__ == "__main__":
    unittest.main()
