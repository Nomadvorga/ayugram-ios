"""Synthetic deliveries to the second participant in a typed hook chain."""
from unittest import mock

import test_telegram_host as telegram
import _ayu_hooks as hooks
import ayu_bridge as bridge
from _ayu_javalib import telegram_tl as tl


class MessageHookIdentityTests(telegram.TelegramCase):
    def test_replacement_keeps_event_name_and_original_subscription(self):
        scope = self.load(body='''    def on_plugin_load(self):
        self.seen = []
        self.add_hook("TL_updateNewMessage")
        self.add_hook("TL_updateDeleteMessages")
        self.add_hook("TL_updates")
        self.add_hook("TL_messages_sendMessage")

    def on_update_hook(self, name, account, value):
        self.seen.append((name, account, value.constructor))
    on_updates_hook = on_update_hook
    pre_request_hook = on_update_hook
''')
        config = self.host.last(hooks.HOOKS)
        account = 2 ** 53 + 33
        expected = []
        for callback, event, replacement in (
                ("on_request", "TL_messages_sendMessage", "TL_help_getConfig"),
                ("on_updates", "TL_updates", "TL_updatesTooLong"),
                ("on_update", "TL_updateNewMessage", "TL_updateDeleteMessages")):
            original = tl.classes_named(event)[0].constructor & 0xffffffff
            value = tl.classes_named(replacement)[0]()
            self.fire(scope, config[callback], account, value.to_bridge(), original)
            expected.append((event, account, value.constructor))
        self.assertEqual(scope.instance.seen, expected)
        with bridge.runtime.context(scope):
            scope.instance.remove_hook("TL_updateNewMessage")
        with self.assertRaises(bridge.DeliveryExpired):
            self.fire(scope, config["on_update"], account, value.to_bridge(), original)
        with self.assertRaises(bridge.ProtocolError):
            self.fire(scope, config["on_update"], account, value.to_bridge(), True)
        self.assertEqual(scope.instance.seen, expected)

    def test_failed_diagnostic_cannot_send_original_attachment(self):
        scope = self.load(body='''    def on_plugin_load(self):
        self.add_on_send_message_hook()

    def on_send_message_hook(self, account, params):
        params.path = "invalid-relative-path"
''')
        callback = self.host.last(hooks.SEND_HOOK)["callback"]
        with mock.patch.object(hooks, "_log", side_effect=bridge.BridgeError("RESOURCE_LIMIT", "synthetic")):
            answer = self.fire(scope, callback, 0, {"peer": -4, "caption": "photo", "path": "/original"})
        self.assertEqual(answer, {"strategy": 1, "params": None})
