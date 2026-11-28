"""The entities a send-message hook is handed for a text without any.

Android's composer takes them from ``MediaDataController.getEntities``, which answers an empty ``ArrayList``
for every text, so hooks add to and clear ``params.entities`` without a null check. A message without a text
(a file with no caption) has none. The host is synthetic and plugin sources are test-authored.
"""
from __future__ import annotations

import unittest

import test_telegram_host as telegram  # first: it puts the SDK on the path

IMPORTS = "from base_plugin import HookResult, HookStrategy\nfrom org.telegram.tgnet import TLRPC\n"
HOOK = """    def on_plugin_load(self):
        self.add_on_send_message_hook()
        self.seen = []

    def on_send_message_hook(self, account, params):
        text = params.message if params.message is not None else params.caption
        self.seen.append(None if params.entities is None else params.entities.size())
        if text == "quote":
            params.message = "head\\nbody"
            if not hasattr(params, "entities") or params.entities is None:
                params.entities = []
            entity = TLRPC.TL_messageEntityBlockquote()
            entity.collapsed = True
            entity.offset = 5
            entity.length = 4
            params.entities.add(entity)
        elif text == "clear":
            params.entities.clear()
            params.message = "cleared"
        elif text == "same":
            params.message = "other"
        else:
            return HookResult()
        return HookResult(strategy=HookStrategy.MODIFY, params=params)
"""


class SendHookTextEntitiesTests(telegram.TelegramCase):
    def setUp(self):
        super().setUp()
        self.scope = self.load(body=HOOK, imports=IMPORTS)
        self.callback = self.host.last("telegram.hooks.send_message")["callback"]

    def send(self, **wire):
        return self.fire(self.scope, self.callback, 0, {"peer": -5, **wire})

    def test_a_text_without_entities_has_an_empty_list(self):
        result = self.send(message="quote")
        self.assertEqual((result["strategy"], result["params"]["message"], len(result["params"]["entities"])), (2, "head\nbody", 1))
        self.send(caption="about", path="/a.jpg")
        self.assertEqual(self.scope.instance.seen, [0, 0])

    def test_no_text_has_no_list(self):
        self.send(path="/a.jpg")
        self.send(caption="", path="/a.jpg")
        self.assertEqual(self.scope.instance.seen, [None, None])

    def test_an_untouched_or_emptied_list_answers_no_entities(self):
        self.assertIsNone(self.send(message="same")["params"]["entities"])
        result = self.send(message="clear")
        self.assertEqual((result["params"]["message"], result["params"]["entities"]), ("cleared", None))


if __name__ == "__main__":
    unittest.main()
