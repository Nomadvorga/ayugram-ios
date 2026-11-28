"""The link preview in the send-message hook: ``SendMessageParams.webPage`` and ``mediaWebPage``.

The host is synthetic and plugin sources are test-authored.
"""
from __future__ import annotations

import json
import unittest

import test_telegram_host as telegram  # first: it puts the SDK on the path
import ayu_bridge as bridge
from _ayu_javalib import telegram_messenger as messenger
from _ayu_javalib import telegram_tl as tl

R = tl.TLRPC
IMPORTS = "from base_plugin import HookResult, HookStrategy\nfrom org.telegram.tgnet import TLRPC\n"
# A hook that turns the link into its page title and asks for the small preview, as link-formatting plugins do.
HOOK = """    def on_plugin_load(self):
        self.add_on_send_message_hook()

    def on_send_message_hook(self, account, params):
        page = getattr(params, "webPage", None)
        if not page and getattr(params, "mediaWebPage", None):
            page = getattr(params.mediaWebPage, "webpage", None)
        if not page or isinstance(page, (TLRPC.TL_webPagePending, TLRPC.TL_webPageEmpty)):
            return HookResult()
        label = (getattr(page, "title", None) or page.site_name) + " / " + (page.description or "")
        start = params.message.index(page.url)
        params.message = params.message[:start] + label + params.message[start + len(page.url):]
        entity = TLRPC.TL_messageEntityTextUrl()
        entity.offset, entity.length, entity.url = start, len(label), page.url
        params.entities = [entity]
        media = getattr(params, "mediaWebPage", None)
        if not media and getattr(params, "webPage", None):
            media = TLRPC.TL_messageMediaWebPage()
            media.webpage = params.webPage
            params.mediaWebPage = media
        media.force_small_media = True
        media.force_large_media = False
        return HookResult(strategy=HookStrategy.MODIFY, params=params)
"""


def page(url="https://music.example/track/1", title="Song", page_id=77):
    value = R.TL_webPage()
    value.id, value.url, value.display_url, value.hash = page_id, url, "music.example/track/1", 0
    value.site_name, value.title, value.description = "Music", title, "Artist"
    value.flags = 2 | 4 | 8
    return value


def wrapped(inner, large=False, small=False):
    media = R.TL_messageMediaWebPage()
    media.webpage, media.force_large_media, media.force_small_media = inner, large, small
    return media


def wire(text="listen https://music.example/track/1 now", **options):
    inner = page()
    return {"peer": -5, "message": text, "webPage": inner.to_bridge(), "mediaWebPage": wrapped(inner, **options).to_bridge()}


class LinkPreviewTests(telegram.TelegramCase):
    def deliver(self, scope, values=None):
        return messenger.SendMessageParams._ayu_from_wire(values or wire(), 0)

    def test_the_hook_reads_the_preview_and_chooses_its_size(self):
        scope = self.load(body=HOOK, imports=IMPORTS)
        registered = self.host.last("telegram.hooks.send_message")
        result = self.fire(scope, registered["callback"], 0, wire())
        self.assertEqual(result["strategy"], 2)
        params = result["params"]
        self.assertEqual(params["message"], "listen Song / Artist now")
        entity = tl.from_bridge(params["entities"][0], R.MessageEntity)
        self.assertEqual((type(entity).__name__, entity.offset, entity.length, entity.url),
                         ("TL_messageEntityTextUrl", 7, 13, "https://music.example/track/1"))
        media = tl.from_bridge(params["mediaWebPage"], R.TL_messageMediaWebPage)
        self.assertEqual((media.force_small_media, media.force_large_media, media.webpage.url, media.webpage.title),
                         (True, False, "https://music.example/track/1", "Song"))
        # ``webPage`` is never part of an answer: the page is the host's.
        self.assertNotIn("webPage", params)
        # A message without a loaded preview is left alone, as on Android.
        self.assertEqual(self.fire(scope, registered["callback"], 0, {"peer": -5, "message": "listen https://music.example/track/1"}),
                         {"strategy": 0, "params": None})

    def test_only_a_change_is_sent_back(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            params = self.deliver(scope)
            self.assertIsInstance(params.webPage, R.TL_webPage)
            self.assertIsInstance(params.mediaWebPage, R.TL_messageMediaWebPage)
            self.assertEqual((params.webPage.title, params.webPage.site_name, params.webPage.description), ("Song", "Music", "Artist"))
            self.assertEqual((params.mediaWebPage.force_large_media, params.mediaWebPage.force_small_media), (False, False))
            params.message = "other"
            self.assertNotIn("mediaWebPage", params._ayu_to_wire())
            # In place, as plugins do it.
            params.mediaWebPage.force_large_media = True
            self.assertIs(params._ayu_to_wire()["mediaWebPage"], params.mediaWebPage)
            # A new wrapper around the delivered page, and a size that was already chosen.
            params = self.deliver(scope, wire(large=True))
            self.assertNotIn("mediaWebPage", params._ayu_to_wire())
            params.mediaWebPage = wrapped(params.webPage, small=True)
            self.assertTrue(tl.decode(tl.encode(params._ayu_to_wire()["mediaWebPage"])).force_small_media)
            # Cleared: the size goes back to the server.
            params.mediaWebPage = None
            answer = params._ayu_to_wire()
            self.assertTrue("mediaWebPage" in answer and answer["mediaWebPage"] is None)

    def test_what_the_host_cannot_do_is_refused(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            def refused(change, values=None):
                params = self.deliver(scope, values)
                change(params)
                with self.assertRaises(bridge.UnsupportedAPI):
                    params._ayu_to_wire()

            refused(lambda params: setattr(params, "webPage", None))
            refused(lambda params: setattr(params.webPage, "title", "Other"))
            refused(lambda params: setattr(params, "webPage", page(title="Other")))
            refused(lambda params: setattr(params, "mediaWebPage", wrapped(page(url="https://other.example/"), small=True)))
            refused(lambda params: setattr(params.mediaWebPage.webpage, "url", "https://other.example/"))
            refused(lambda params: (setattr(params.mediaWebPage, "force_large_media", True), setattr(params.mediaWebPage, "force_small_media", True)))
            refused(lambda params: setattr(params.mediaWebPage, "manual", True))
            # A message without a preview does not get one from a hook.
            plain = {"peer": -5, "message": "no link"}
            refused(lambda params: setattr(params, "mediaWebPage", wrapped(page(), small=True)), plain)
            refused(lambda params: setattr(params, "webPage", page()), plain)
            params = self.deliver(scope, plain)
            self.assertEqual((params.webPage, params.mediaWebPage), (None, None))
            self.assertNotIn("mediaWebPage", params._ayu_to_wire())
            params.mediaWebPage = "small"
            with self.assertRaises(TypeError):
                params._ayu_to_wire()

    def test_sending_the_object_again_leaves_the_default_preview_to_the_server(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            params = self.deliver(scope, {**wire(), "complete": True})
            params.message = "again https://music.example/track/1"
            messenger.SendMessagesHelper(0).sendMessage(params)
            self.assertEqual(self.host.last("telegram.send_message")["params"], {"peer": -5, "message": "again https://music.example/track/1"})
            # A size the plugin chose is part of the new message, for the host to send or to refuse.
            params.mediaWebPage.force_small_media = True
            messenger.SendMessagesHelper(0).sendMessage(params)
            sent = self.host.last("telegram.send_message")["params"]
            self.assertEqual(sorted(sent), ["mediaWebPage", "message", "peer", "webPage"])

    def test_preflight_no_longer_blocks_a_hook_that_reads_the_preview(self):
        report = json.loads(bridge.preflight_plugin_json(telegram.harness.source("preview", HOOK, IMPORTS)))
        self.assertEqual(report["blockers"], [])
        # A field the contract still does not carry stays a blocker.
        other = HOOK.replace('getattr(params, "webPage", None)', 'getattr(params, "poll", None)', 1)
        report = json.loads(bridge.preflight_plugin_json(telegram.harness.source("preview", other, IMPORTS)))
        self.assertEqual([item["detail"] for item in report["blockers"]], ["sdk.unprovided_member (on_send_message_hook params.poll)"])


if __name__ == "__main__":
    unittest.main()
