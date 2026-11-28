"""A send-message hook that puts another file in place of ``SendMessageParams.path``.

Android uploads the file ``path`` names, and a hook swaps it for a copy it processed (stripped metadata). The
answer carries the new ``path``; when the change cannot be sent the message is cancelled: the original file never
goes out in place of what the plugin put there. The host is synthetic and plugin sources are test-authored.
"""
from __future__ import annotations

import os
import tempfile
import unittest

import test_telegram_host as telegram  # first: it puts the SDK on the path
import ayu_bridge as bridge
from _ayu_javalib import telegram_messenger as messenger

IMPORTS = "import os\nimport shutil\nfrom base_plugin import HookResult, HookStrategy\nfrom java.lang import String\nfrom org.telegram.tgnet import TLRPC\n"
HOOK = """    def on_plugin_load(self):
        self.add_on_send_message_hook()

    def on_send_message_hook(self, account, params):
        mode = params.caption
        if mode == "untouched":
            return HookResult()
        if mode == "spin":
            total = 0
            for index in range(200000):
                total += index
            return HookResult()
        original = getattr(params, "path", None)
        cleaned = (original or "/nonexistent/none") + (".absent" if mode == "missing" else ".clean")
        if original is not None and mode not in ("missing", "empty"):
            shutil.copyfile(original, cleaned)
        if mode == "empty":
            open(cleaned, "wb").close()
        if mode == "document":
            params.document = TLRPC.TL_document()
        elif mode == "relative":
            setattr(params, "path", os.path.basename(cleaned))
        elif mode == "boxed":
            setattr(params, "path", String(cleaned))
        else:
            setattr(params, "path", cleaned)
        if mode == "raise":
            raise RuntimeError("synthetic failure after the file was replaced")
        if mode == "default":
            return HookResult()
        if mode == "final":
            return HookResult(strategy=HookStrategy.MODIFY_FINAL, params=params)
        if mode == "cancel":
            return HookResult(strategy=HookStrategy.CANCEL)
        if mode == "slow":
            total = 0
            for index in range(200000):
                total += index
        return HookResult(strategy=HookStrategy.MODIFY, params=params)
"""
CANCELLED = {"strategy": 1, "params": None}


class SendHookPathTests(telegram.TelegramCase):
    def setUp(self):
        super().setUp()
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.original = os.path.join(os.path.realpath(directory.name), "photo.jpg")
        with open(self.original, "wb") as stream:
            stream.write(b"\xff\xd8\xff\xe1 exif")
        self.scope = self.load(body=HOOK, imports=IMPORTS)
        self.callback = self.host.last("telegram.hooks.send_message")["callback"]

    def send(self, mode, path=..., **extra):
        wire = {"peer": -5, "caption": mode, **extra}
        if path is not None:
            wire["path"] = self.original if path is ... else path
        return self.fire(self.scope, self.callback, 0, wire)

    def test_the_answer_carries_the_replaced_file(self):
        for mode in ("replace", "boxed"):
            result = self.send(mode)
            self.assertEqual((result["strategy"], result["params"]["path"]), (2, self.original + ".clean"), mode)
            self.assertIs(type(result["params"]["path"]), str)
            self.assertEqual(result["params"]["caption"], mode)
        self.assertEqual(self.send("final")["strategy"], 3)
        # An untouched path is not part of an answer, and a hook that does nothing answers nothing.
        self.assertEqual(self.send("untouched"), {"strategy": 0, "params": None})
        with bridge.runtime.context(self.scope):
            params = messenger.SendMessageParams._ayu_from_wire({"peer": -5, "caption": "x", "path": self.original}, 0)
            params.caption = "y"
            self.assertNotIn("path", params._ayu_to_wire())
            self.assertEqual(params._ayu_media_replaced(), ())

    def test_a_replaced_file_stays_replaced_whatever_the_hook_returns(self):
        # Android hands the hook the very object it sends: the write is in place.
        for mode in ("default", "raise"):
            result = self.send(mode)
            self.assertEqual((result["strategy"], result["params"]["path"]), (2, self.original + ".clean"), mode)
        self.assertEqual(self.send("cancel"), CANCELLED)

    def test_a_replacement_that_cannot_be_sent_cancels_the_message(self):
        # No such file, an empty file, a relative path, a file for a message that has none, another document.
        self.assertEqual(self.send("missing"), CANCELLED)
        self.assertEqual(self.send("empty"), CANCELLED)
        self.assertEqual(self.send("relative"), CANCELLED)
        self.assertEqual(self.send("attach", path=None), CANCELLED)
        self.assertEqual(self.send("attach", path=None, complete=True), CANCELLED)
        self.assertEqual(self.send("document"), CANCELLED)

    def test_a_hook_over_its_budget_cancels_after_a_replacement_and_fails_without_one(self):
        limits = bridge.runtime.execution_limits
        previous = limits["callback"]
        limits["callback"] = 0.0
        try:
            self.assertEqual(self.send("slow"), CANCELLED)
            self.assertEqual(self.send("replace"), CANCELLED)
            for mode in ("spin", "untouched"):
                with self.assertRaises(bridge.BridgeError) as raised:
                    self.send(mode)
                self.assertEqual(raised.exception.code, "EXECUTION_TIMEOUT")
        finally:
            limits["callback"] = previous

    def test_a_change_the_host_cannot_make_to_another_field_still_fails_the_hook(self):
        with bridge.runtime.context(self.scope):
            params = messenger.SendMessageParams._ayu_from_wire({"peer": -5, "caption": "x", "path": self.original}, 0)
            params.monoForumPeer = 9
            with self.assertRaises(bridge.UnsupportedAPI):
                params._ayu_to_wire()
            self.assertEqual(params._ayu_media_replaced(), ())


if __name__ == "__main__":
    unittest.main()
