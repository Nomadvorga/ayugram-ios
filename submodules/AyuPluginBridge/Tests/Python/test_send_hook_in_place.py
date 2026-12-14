"""Android's shared SendMessageParams across a chain of synthetic SDK callbacks."""
from pathlib import Path
import textwrap
import unittest

import test_telegram_host as telegram
import test_send_hook_link_preview as preview
import test_send_hook_reply_quote as quotes
from _ayu_javalib import telegram_tl as tl
import ayu_bridge as bridge


class SendHookCase(telegram.TelegramCase):
    def hook(self, code, plugin_id="sample", priority=0):
        body = ("    def on_plugin_load(self):\n"
                f"        self.registration = self.add_on_send_message_hook({priority})\n"
                "    def on_send_message_hook(self, account, params):\n" + textwrap.indent(textwrap.dedent(code), "        "))
        scope = self.load(plugin_id, body=body, imports=telegram.HOOK_IMPORTS)
        registration = self.host.tokens[scope.instance.registration.token][1]
        self.assertEqual(registration["priority"], priority)
        return lambda account=0, **fields: self.fire(scope, registration["callback"], account, {"peer": 42, **fields})


class InPlaceSendHookTests(SendHookCase):
    def test_rewrite_then_format_then_cancel_and_unload(self):
        rewrite = self.hook('''
            params.message = params.message.replace("/x", "😀 ok")
        ''', 'rewrite', 9)
        style = self.hook('''
            from org.telegram.tgnet import TLRPC
            bold = TLRPC.TL_messageEntityBold()
            bold.offset, bold.length = params.entities[0].offset, params.entities[0].length
            params.entities.add(bold)
            params.message = "🔥" + params.message
            bold.offset += 2
            return HookResult(HookStrategy.MODIFY, params=params)
        ''', 'style', 5)
        stop = self.hook('return HookResult(HookStrategy.CANCEL)', 'stop')
        link = quotes.entity('TL_messageEntityTextUrl', 3, 4, url='https://example.org')
        fields = dict(message='/x site', entities=[link.to_bridge()])
        fields.update(rewrite(**fields)['params'])
        self.assertEqual(tl.from_bridge(fields['entities'][0]).offset, 6)
        fields.update(style(**fields)['params'])
        self.assertEqual(fields['message'], '🔥😀 ok site')
        url, bold = map(tl.from_bridge, fields['entities'])
        self.assertEqual((url.offset, url.length, url.url), (8, 4, link.url))
        self.assertEqual((bold.offset, bold.length), (8, 4))
        self.assertEqual(stop(**fields), {'strategy': 1, 'params': None})
        for owner in ('stop', 'style', 'rewrite'):
            bridge.unload_plugin(owner)
            self.assertNotIn(owner, [item[0] for item in self.host.tokens.values()])

    def test_styles_follow_replacement_and_normalization_between_hooks(self):
        expand = self.hook('params.message = params.message.replace("/x", "😀é")', 'expand')
        normalize = self.hook(r'params.message = params.message.replace("é", "e\u0301")', 'normalize')
        bold = quotes.entity('TL_messageEntityBold', 0, 2)
        link = quotes.entity('TL_messageEntityTextUrl', 3, 4, url='https://example.org')
        fields = dict(message='/x site', entities=[bold.to_bridge(), link.to_bridge()])
        for hook, length in ((expand, 3), (normalize, 4)):
            fields.update(hook(**fields)['params'])
            style, url = map(tl.from_bridge, fields['entities'])
            self.assertEqual((style.offset, style.length), (0, length))
            self.assertEqual((url.offset, url.length, url.url), (length + 1, 4, link.url))

    def test_partial_label_edits_do_not_move_links_to_new_copies(self):
        send = self.hook('''
            params.message = ['a Lank b Link', 'Link a Lank b', 'a L👋ink b Link', '👋 Link c'][account]
        ''')
        link = quotes.entity('TL_messageEntityTextUrl', 2, 4, url='https://example.org')
        for account in range(4):
            with self.subTest(account=account):
                fields = dict(message='a Link b', entities=[link.to_bridge()])
                fields.update(send(account, **fields)['params'])
                if account == 3:
                    item = tl.from_bridge(fields['entities'][0])
                    self.assertEqual((item.offset, item.length, item.url), (3, 4, link.url))
                else:
                    self.assertIsNone(fields['entities'])

    def test_retained_ranges_and_explicit_edits_in_captions(self):
        send = self.hook('''
            params.caption = ['😀site!', '🔥 a site z', '😀gone', '😀site!', '', 'a site site z'][account]
            if account == 3:
                params.entities[0].offset = 0
                params.entities[0].length = 2
        ''')
        link = quotes.entity('TL_messageEntityTextUrl', 2, 4, url='https://example.org')
        for account, expected in enumerate(((2, 4), (5, 4), None, (0, 2), None, None)):
            with self.subTest(account=account):
                fields = dict(caption='😀site', entities=[link.to_bridge()])
                fields.update(send(account, **fields)['params'])
                if expected is None:
                    self.assertIsNone(fields['entities'])
                else:
                    item = tl.from_bridge(fields['entities'][0])
                    self.assertEqual((item.offset, item.length), expected)

    def test_the_original_object_survives_ordinary_failures_missing_and_bad_results(self):
        send = self.hook('''
            params.message += "!"
            if account == 0:
                return None
            if account == 1:
                return HookResult()
            if account == 2:
                return HookResult(HookStrategy.MODIFY)
            if account == 3:
                return HookResult(HookStrategy.MODIFY_FINAL)
            if account == 4:
                return HookResult(HookStrategy.MODIFY_FINAL, params="bad class")
            if account == 5:
                raise ValueError("synthetic")
            if account == 6:
                class BadResult:
                    @property
                    def strategy(self):
                        raise ValueError("synthetic")
                return BadResult()
            return HookResult(params=type(params).of("ignored", params.peer))
        ''')
        for account, strategy in enumerate((2, 2, 2, 3, 3, 2, 2, 2)):
            with self.subTest(account=account):
                self.assertEqual(send(account, message="text", complete=True),
                                 {"strategy": strategy, "params": {"message": "text!"}})

    def test_cancel_precedes_validation_and_a_valid_explicit_replacement_wins(self):
        send = self.hook('''
            params.message = "in place"
            params.notify = False
            params.entities.add(object())
            if not account:
                return HookResult(HookStrategy.CANCEL, params=params)
            other = type(params).of("replacement", params.peer)
            return HookResult(HookStrategy.MODIFY_FINAL, params=other)
        ''')
        self.assertEqual(send(message="text"), {"strategy": 1, "params": None})
        peer = 9007199254740993
        answer = send(1, message="text", peer=peer)
        self.assertEqual(answer["strategy"], 3)
        fields = answer["params"]
        self.assertEqual((fields["message"], fields["peer"], fields["notify"], fields["entities"]),
                         ("replacement", peer, True, None))

    def test_an_untouched_or_restored_object_has_no_payload_even_when_final(self):
        send = self.hook('''
            if params.entities:
                params.entities.get(0).length += 1
                params.entities.get(0).length -= 1
            if account:
                return HookResult(HookStrategy.MODIFY_FINAL)
        ''')
        entity = quotes.entity("TL_messageEntityItalic", 0, 1).to_bridge()
        for fields in ({"message": "plain"}, {"caption": "", "path": "/local"}, preview.wire(),
                       quotes.wire(entities=[entity], replyQuote={"text": "quick", "offset": None, "entities": [entity]})):
            for account, strategy in ((0, 0), (1, 3)):
                with self.subTest(keys=list(fields), account=account):
                    self.assertEqual(send(account, **fields), {"strategy": strategy, "params": None})

    def test_caption_and_entity_edits_reach_the_next_hook_in_priority_order(self):
        self.hook('''
            return HookResult(HookStrategy.CANCEL)
        ''', "skipped", -5)
        self.hook('''
            params.entities.get(0).offset += 1
            params.caption = "!" + params.caption
            return HookResult(HookStrategy.MODIFY_FINAL)
        ''', "last", -5)
        self.hook('''
            from org.telegram.tgnet import TLRPC
            params.caption += "!"
            entity = TLRPC.TL_messageEntityBold()
            entity.offset, entity.length = 0, 2
            params.entities.add(entity)
            return HookResult()
        ''', "first", 8)
        fields = {"peer": 42, "caption": "hi", "path": "/original.jpg", "notify": False}
        # Emulate the host's ordering and feed each wire patch into the next callback.
        steps = []
        for owner, record in sorted(self.host.tokens.values(), key=lambda entry: (-entry[1]["priority"], entry[0])):
            answer = self.fire(bridge.runtime.scopes[owner], record["callback"], 0, fields)
            steps.append((owner, answer["strategy"]))
            self.assertEqual(set(answer["params"] or {}), {"caption", "entities"})
            fields.update(answer["params"])
            if answer["strategy"] in (1, 3):
                break
        self.assertEqual(steps, [("first", 2), ("last", 3)])
        self.assertEqual(fields["caption"], "!hi!")
        bold = tl.from_bridge(fields["entities"][0], tl.TLRPC.MessageEntity)
        self.assertEqual((type(bold), bold.offset, bold.length), (tl.TLRPC.TL_messageEntityBold, 1, 2))

    def test_entities_alone_can_be_changed_replaced_or_cleared(self):
        send = self.hook('''
            if account == 0:
                params.entities.get(0).length = 2
            elif account == 1:
                params.entities.clear()
            elif account == 2:
                params.entities = None
            elif account == 3:
                params.entities = list(reversed(params.entities))
            else:
                params.entities[1].user_id.user_id += 1
        ''')
        bold = quotes.entity("TL_messageEntityBold", 0, 1).to_bridge()
        italic = quotes.entity("TL_messageEntityItalic", 2, 1).to_bridge()
        changed = quotes.entity("TL_messageEntityBold", 0, 2).to_bridge()
        for account, expected in enumerate(([changed, italic], None, None, [italic, bold])):
            with self.subTest(account=account):
                self.assertEqual(send(account, message="abcd", entities=[bold, italic]),
                                 {"strategy": 2, "params": {"entities": expected}})
        user = tl.TLRPC.TL_inputUser()
        user.user_id, user.access_hash = 99, 100
        mention = quotes.entity("TL_inputMessageEntityMentionName", 0, 1, user_id=user)
        result = send(4, message="abcd", entities=[bold, mention.to_bridge(), italic])
        first, edited, last = result["params"]["entities"]
        self.assertEqual((first, tl.from_bridge(edited).user_id.user_id, last), (bold, 100, italic))

    def test_flags_replies_preview_and_quote_are_compared_as_delivered(self):
        send = self.hook('''
            if account == 0:
                params.notify = False
                params.searchLinks = False
                params.scheduleDate = 0
                params.effect_id = 9007199254740993
            elif account == 1:
                params.replyToMsg.messageOwner.id = 51
            elif account == 2:
                params.replyToMsg = None
            elif account == 3:
                params.mediaWebPage.force_small_media = True
            else:
                params.replyQuote.start = 12
                params.replyQuote.text = "brown"
        ''')
        self.assertEqual(send(message="later", scheduleDate=120)["params"],
                         {"notify": False, "searchLinks": False, "scheduleDate": 0, "effect_id": 9007199254740993})
        self.assertEqual(send(1, **quotes.wire())["params"], {"replyToMsg": 51})
        self.assertEqual(send(2, **quotes.wire())["params"], {"replyToMsg": None})
        self.assertEqual(send(3, **preview.wire())["params"], {"mediaWebPage": preview.wire(small=True)["mediaWebPage"]})
        fields = quotes.wire(replyQuote={"text": "quick", "offset": 6, "entities": []})
        self.assertEqual(send(4, **fields)["params"], {"replyQuote": {"text": "brown", "offset": 12, "entities": []}})

    def test_an_explicit_text_edit_preserves_an_earlier_reply_the_host_cannot_describe(self):
        send = self.hook('''
            params.message = "other"
            return HookResult(HookStrategy.MODIFY, params=params)
        ''')
        fields = send(message="text")["params"]
        self.assertNotIn("replyToMsg", fields)
        self.assertNotIn("replyToTopMsg", fields)

    def test_replacement_failures_cancel_only_the_affected_file(self):
        send = self.hook('''
            if account:
                other = type(params)()
                other.peer, other.caption, other.path = params.peer, params.caption, "missing"
                return HookResult(HookStrategy.MODIFY_FINAL, params=other)
            params.path = "missing"
            params.caption = "edited"
        ''')
        for account in (0, 1):
            self.assertEqual(send(account, caption="file", path="/original"), {"strategy": 1, "params": None})
            with self.assertRaises(bridge.ProtocolError):
                send(account, unknown="malformed next delivery")

    def test_an_encoding_failure_after_the_callback_cancels_only_a_replaced_file(self):
        path = str(Path(__file__).resolve())
        send = self.hook(f'''
            if account:
                params.path = {path!r}
            params.caption += "!"
            if account != 1:
                params.effect_id = 1 << 64
        ''')
        self.assertEqual(send(1, caption="a", path="/original"),
                         {"strategy": 2, "params": {"caption": "a!", "path": path}})
        self.assertEqual(send(2, caption="a", path="/original"), {"strategy": 1, "params": None})
        with self.assertRaises(bridge.ProtocolError):
            send(0, caption="a", path="/original")

    def test_an_unsupported_change_cannot_silently_pass_with_a_text_edit(self):
        send = self.hook('''
            params.message = "new"
            params.monoForumPeer = 9
        ''')
        with self.assertRaises(bridge.UnsupportedAPI):
            send(message="old")

    def test_exact_and_substring_registrations_keep_their_own_priorities_and_lifetimes(self):
        scope = self.load()
        plugin = scope.instance

        def highest():
            return max((config["priority"] for _, config in self.host.tokens.values()), default=None)

        with bridge.runtime.context(scope):
            direct = plugin.add_on_send_message_hook(-1)
            self.assertIs(plugin.add_hook("send_message_hook", priority=9), direct)
            low = plugin.add_hook("send_message", True, 3)
            plugin.add_hook("send_message", True, 7)
            self.assertEqual(highest(), 3)
            plugin.add_hook("message_hook", True, 8)
            self.assertEqual(highest(), 8)
            plugin.remove_hook("message_hook")
            self.assertEqual(highest(), 3)
            low.unhook()
            self.assertEqual(highest(), -1)
            plugin.remove_hook(direct)
            self.assertIsNone(highest())
            self.assertIsNot(plugin.add_on_send_message_hook(11), direct)
            self.assertEqual(highest(), 11)
            plugin.remove_hook("send_message_hook")
            self.assertIsNone(highest())


class LegacyInPlaceTests(SendHookCase):
    operations = ()

    def test_three_field_hook_keeps_mapping_access_and_in_place_writes(self):
        send = self.hook('''
            params["caption"] = "updated"
            if account == 1:
                return HookResult(HookStrategy.MODIFY_FINAL)
            if account == 2:
                return HookResult(HookStrategy.CANCEL)
            if account == 3:
                return {"strategy": 2, "params": {"caption": "replacement"}}
            if account == 4:
                raise ValueError("after write")
        ''')
        for account, strategy in ((0, 2), (1, 3), (4, 2)):
            self.assertEqual(send(account, caption="old"), {"strategy": strategy, "params": {"caption": "updated"}})
        self.assertEqual(send(2, caption="old"), {"strategy": 1, "params": None})
        self.assertEqual(send(3, caption="old"), {"strategy": 2, "params": {"caption": "replacement"}})
        self.assertEqual(send(caption="updated"), {"strategy": 0, "params": None})
        scope = bridge.runtime.scopes["sample"]
        with bridge.runtime.context(scope):
            scope.instance.remove_hook("send_message_hook")
        self.assertFalse(self.host.tokens)


if __name__ == "__main__":
    unittest.main()
