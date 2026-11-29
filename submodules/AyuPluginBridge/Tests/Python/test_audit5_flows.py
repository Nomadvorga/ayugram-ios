"""Audit 5 (account_stats, genius_lyrics, rpcmd, sql_viewer): what their flows rely on, pinned against Android.

Each expectation was read from the reference (``plugins-pysdk/src/markdown_utils.py``, ``TLRPC.java``); the host is
synthetic and no plugin source is used.
"""
from __future__ import annotations

import unittest

import test_telegram_host as telegram  # first: it puts the SDK on the path
import ayu_bridge as bridge
from test_telegram_host import R


class MarkdownErrorTextTests(telegram.TelegramCase):
    """``parse_markdown`` names every marker left open, as Android does: plugins show ``str(error)`` to the user."""

    def parse(self, text):
        import markdown_utils
        with bridge.runtime.context(self.scope):
            return markdown_utils.parse_markdown(text)

    def setUp(self):
        super().setUp()
        self.scope = self.load()

    def test_unclosed_markers_are_listed_with_their_message_offsets(self):
        # Offsets count characters of the message built so far (not UTF-16 units), in the order the markers opened.
        for text, expected in (
                ("❌ Триггер 'a_b' не найден.", "Found unclosed markdown elements: '_' at message offset 12"),
                ("👤 name: *a*b*", "Found unclosed markdown elements: '*' at message offset 10"),
                ("*b _i* x_", "Found unclosed markdown elements: '*' at message offset 0, '_' at message offset 2, "
                              "'*' at message offset 3, '_' at message offset 5"),
                ("__u_ *b", "Found unclosed markdown elements: '__' at message offset 0, '_' at message offset 1, "
                            "'*' at message offset 2"),
                ("||s| _i", "Found unclosed markdown elements: '||' at message offset 0, '_' at message offset 3")):
            with self.assertRaises(ValueError) as raised:
                self.parse(text)
            self.assertEqual(str(raised.exception), expected, text)

    def test_code_errors_keep_androids_text(self):
        for text, expected in (("a `b", "Unclosed ` opened near offset 2!"), ("```py\ncode", "Unclosed ``` opened near offset 0!")):
            with self.assertRaises(ValueError) as raised:
                self.parse(text)
            self.assertEqual(str(raised.exception), expected)

    def test_a_nested_entity_keeps_its_own_range(self):
        # Deliberate difference: Android's UTF-16 pass assumes entities never overlap and moves a nested entity to
        # the END of the one around it ("*a _b_*" gives italic at 3, past the text). Here it stays on its own text.
        parsed = self.parse("*a _b_*")
        self.assertEqual(parsed.text, "a b")
        with bridge.runtime.context(self.scope):
            entities = [(type(entity.to_tlrpc_object()).__name__, entity.offset, entity.length) for entity in parsed.entities]
        self.assertEqual(entities, [("TL_messageEntityBold", 0, 3), ("TL_messageEntityItalic", 2, 1)])


class UpdateShapeTests(unittest.TestCase):
    """Field defaults of TL objects that plugins probe with ``hasattr`` and ``or`` chains (``TLRPC.java``)."""

    def test_a_short_message_container_has_an_empty_update_list_and_an_update_has_none(self):
        # ``Updates`` declares ``updates = new ArrayList<>()`` for every container, the short ones included.
        short = R.TL_updateShortMessage()
        self.assertTrue(hasattr(short, "updates"))
        self.assertEqual((short.updates.size(), list(short.updates), short.updates is not None), (0, [], True))
        import _ayu_javalib
        update = _ayu_javalib.local_class("org.telegram.tgnet.tl.TL_update$TL_updateNewMessage")()
        self.assertFalse(hasattr(update, "updates"))

    def test_every_peer_has_the_three_ids_and_a_message_has_no_reply_to_msg_id(self):
        for peer in (R.TL_peerUser(), R.TL_peerChat(), R.TL_peerChannel()):
            self.assertEqual((peer.user_id, peer.chat_id, peer.channel_id), (0, 0, 0))
        self.assertFalse(hasattr(R.TL_message(), "reply_to_msg_id"))
        self.assertEqual(getattr(R.TL_message(), "reply_to_msg_id", 0), 0)

    def test_two_empty_input_peers_are_different_objects_to_a_comparison(self):
        # Java ``equals`` is identity for TL objects, so ``!=`` is true even for two of the same kind.
        self.assertTrue(R.TL_inputPeerEmpty() != R.TL_inputPeerEmpty())
        self.assertTrue(R.TL_inputPeerChannel() != R.TL_inputPeerEmpty())


class ScheduledResultTests(telegram.TelegramCase):
    """Round 14 (quote, demotivator, slashvoice, service_cleaner). ``run_on_ui_thread`` and ``run_on_queue`` post a
    Runnable: Android ignores what the callable returns. ``run_on_ui_thread(builder.show)`` returns the builder."""

    def test_the_result_of_a_scheduled_callable_is_dropped(self):
        import client_utils
        import android_utils
        scope = self.load()
        ran = []

        class Builder:
            def show(self):
                ran.append("shown")
                return self

        with bridge.runtime.context(scope):
            android_utils.run_on_ui_thread(Builder().show)
            client_utils.run_on_queue(lambda: ran.append("queued") or object())
        timers = [request["arguments"] for request in self.host.requests if request["operation"] == "scheduler.schedule"]
        self.assertEqual([timer["queue"] for timer in timers], ["main", "pluginsQueue"])
        self.assertEqual([self.fire(scope, timer["callback"]) for timer in timers], [None, None])
        self.assertEqual(ran, ["shown", "queued"])

    def test_a_scheduled_callable_that_raises_still_fails_the_delivery(self):
        import client_utils
        scope = self.load()
        with bridge.runtime.context(scope):
            client_utils.run_on_queue(lambda: 1 / 0)
        timer = [request["arguments"] for request in self.host.requests if request["operation"] == "scheduler.schedule"][-1]
        with self.assertRaises(ZeroDivisionError):
            self.fire(scope, timer["callback"])


if __name__ == "__main__":
    unittest.main()
