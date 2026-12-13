"""Per-account MediaDataController lookups and operation gates using a synthetic host."""
import unittest
from unittest.mock import patch

import test_media_controllers as media
import ayu_bridge as bridge
import client_utils as client
from _ayu_javalib import java_lang as lang, telegram_events as events, telegram_messenger as messenger, telegram_tl as tl

R = tl.TLRPC
Controller = messenger.MediaDataController


def example_set(name="Orbits", identifier=2**57 + 7):
    result = media.sticker_set(name, identifier)
    result.set.title, result.set.access_hash = "Orbits", -(2**60 + 1)
    return result


def sticker(identifier, dc=3):
    doc = R.TL_document()
    doc.id, doc.dc_id, doc.mime_type, doc.file_reference = identifier, dc, "image/webp", b""
    attr = R.TL_documentAttributeSticker()
    attr.alt, attr.stickerset = "x", R.TL_inputStickerSetEmpty()
    doc.attributes.add(attr)
    return doc


class StickerLookupTests(media.MediaCase):
    def setUp(self):
        super().setUp()
        self.host.results["telegram.request"] = 22

    def test_mutable_sticker_sets_are_private_to_one_load(self):
        first = self.load("first")
        stored = example_set()
        with bridge.runtime.context(first):
            controller = Controller.getInstance(1)
            controller.putStickerSet(stored)
            controller.loadStickersByEmojiOrName("Orbits", False, True)
        self.fire(first, self.host.last("telegram.request")["callback"], stored.to_bridge(), None)
        with bridge.runtime.context(first):
            self.assertIsNotNone(controller.getStickerSetByEmojiOrName("Orbits"))
        for owner in ("second", "first"):
            if owner == "first":
                bridge.unload_plugin(owner)
            with bridge.runtime.context(self.load(owner)):
                other = Controller.getInstance(1)
                self.assertIsNone(other.getStickerSetById(stored.set.id))
                self.assertIsNone(other.getStickerSetByName("Orbits"))
                self.assertIsNone(other.getStickerSetByEmojiOrName("Orbits"))

    def test_document_set_and_item_are_real_tl_inputs(self):
        doc = R.TL_document()
        doc.id, doc.access_hash, doc.file_reference = 2**55 + 7, -189, b"\x00\xff\x10"
        self.assertIsNone(Controller.getInputStickerSet(doc))
        attr = R.TL_documentAttributeSticker()
        doc.attributes.add(attr)
        attr.stickerset = R.TL_inputStickerSetEmpty()
        self.assertIsNone(Controller.getInputStickerSet(doc))
        attr.stickerset = Controller.getInputStickerSet(example_set().set)
        self.assertIs(Controller.getInputStickerSet(doc), attr.stickerset)
        self.assertEqual((attr.stickerset.id, attr.stickerset.access_hash), (2**57 + 7, -(2**60 + 1)))
        item = tl.decode(tl.encode(Controller.getInputStickerSetItem(doc, "🎨")))
        self.assertIsInstance(item.document, R.TL_inputDocument)
        self.assertEqual((item.document.id, item.document.access_hash, bytes(item.document.file_reference), item.emoji),
                         (doc.id, doc.access_hash, doc.file_reference, "🎨"))
        with self.assertRaises(TypeError):
            Controller.getInputStickerSet(R.TL_message())
        self.assertEqual(self.host.calls, [])

    def test_remote_lookup_coalesces_and_caches_only_for_its_account(self):
        scope = self.load()
        stored, seen = example_set(), []
        target = Controller.getInputStickerSet(stored.set)
        with bridge.runtime.context(scope):
            controller = client.get_client(4).get_media_data_controller()
            self.assertIsNone(controller.getStickerSet(stored.set, True))
            self.assertIsNone(controller.getStickerSet(target, 12, True, seen.append))
            self.assertEqual(self.host.calls, [])
            self.assertIsNone(controller.getStickerSet(target, None, False, seen.append))
            self.assertIsNone(controller.getStickerSet(target, 0, False, True, lambda result: seen.append(client.get_hook_account())))
            self.assertEqual(len(self.host.calls), 1)
            sent = self.host.last("telegram.request")
            request = tl.from_bridge(sent["request"], R.TL_messages_getStickerSet)
            self.assertEqual((sent["account"], request.stickerset.to_bridge(), request.hash), (4, target.to_bridge(), 0))
            self.assertEqual(seen, [])
        self.fire(scope, sent["callback"], stored.to_bridge(), None)
        self.assertEqual((seen[0].set.short_name, seen[1]), ("Orbits", 4))
        with bridge.runtime.context(scope):
            by_name = R.TL_inputStickerSetShortName()
            by_name.short_name = "orbits"
            self.assertIs(controller.getStickerSet(by_name, None, False, seen.append), seen[0])
            self.assertIs(controller.getStickerSet(target, 0, False, True, seen.append), seen[0])
            self.assertEqual(seen, [seen[0], 4, seen[0]])
            self.assertIs(controller.getStickerSet(stored.set, False), seen[0])
            self.assertIsNone(client.get_media_data_controller(1).getStickerSet(target, True))
            self.assertEqual(len(self.host.calls), 1)

    def test_empty_or_failed_request_delivers_null_and_can_retry(self):
        scope = self.load()
        seen, target = [], Controller.getInputStickerSet(example_set().set)
        with bridge.runtime.context(scope):
            controller = client.get_account_instance(2).getMediaDataController()
            self.host.results["telegram.request"] = 0
            with self.assertRaises(bridge.ProtocolError):
                controller.getStickerSet(target, None, False, seen.append)
            self.host.results["telegram.request"] = 1
            controller.getStickerSet(target, None, False, seen.append)
        error = R.TL_error()
        error.code, error.text = 400, "STICKERSET_INVALID"
        self.fire(scope, self.host.last("telegram.request")["callback"], None, error.to_bridge())
        self.assertEqual(seen, [None])
        with bridge.runtime.context(scope):
            self.assertIsNone(controller.getStickerSet(target, True))
            controller.getStickerSet(target, None, False, seen.append)
        self.fire(scope, self.host.last("telegram.request")["callback"], None, None)
        self.assertEqual(seen, [None, None])
        self.assertEqual(len(self.host.calls), 3)

    def test_dice_and_named_sets_use_their_own_cache(self):
        scope = self.load()
        for name, is_emoji in (("🎲", True), ("Pack", False)):
            with bridge.runtime.context(scope):
                controller = client.get_media_data_controller(2)
                self.assertIsNone(controller.getStickerSetByEmojiOrName(name))
                controller.loadStickersByEmojiOrName(name, lang.Boolean(is_emoji), False)
                sent = self.host.last("telegram.request")
                self.assertEqual(sent["account"], 2)
                target = tl.from_bridge(sent["request"]).stickerset
                if is_emoji:
                    self.assertIsInstance(target, R.TL_inputStickerSetDice)
                    self.assertEqual(target.emoticon, name)
                else:
                    self.assertIsInstance(target, R.TL_inputStickerSetShortName)
                    self.assertEqual(target.short_name, name)
            self.fire(scope, sent["callback"], example_set(name).to_bridge(), None)
            with bridge.runtime.context(scope):
                self.assertEqual(controller.getStickerSetByEmojiOrName(name).set.short_name, name)
                self.assertIsNone(controller.getStickerSetByName(name))
                self.assertIsNone(client.get_media_data_controller(0).getStickerSetByEmojiOrName(name))
                controller.loadStickersByEmojiOrName(name, is_emoji, True)
        self.assertEqual(len(self.host.calls), 2)

    def test_recent_documents_use_androids_wrapping_long_hash(self):
        docs = [sticker(2**63 - 1), None, sticker(-3), sticker(2**61 + 21)]
        self.assertEqual(Controller.calcDocumentsHash(docs, 3), 8646915407719956477)
        self.assertEqual(Controller.calcDocumentsHash(docs), -5809361593357819881)
        self.assertEqual(Controller.calcDocumentsHash(docs * 51), Controller.calcDocumentsHash(docs * 50))
        self.assertEqual(Controller.calcDocumentsHash(None), 0)

    def test_recents_coalesce_across_controllers_and_follow_the_android_copy_limit(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            controller = Controller.getInstance(4)
            self.assertEqual(controller.getRecentStickers(0, True), [])
            controller.loadRecents(0, False, True, False)
            client.get_media_data_controller(4).loadRecents(0, False, False, True)
            self.assertEqual(len(self.host.calls), 1)
            sent = self.host.last("telegram.request")
            request = tl.from_bridge(sent["request"], R.TL_messages_getRecentStickers)
            self.assertEqual((sent["account"], request.attached, request.hash), (4, False, 0))
        answer = R.TL_messages_recentStickers()
        answer.stickers.addAll([sticker(i) for i in range(1, 26)])
        self.fire(scope, sent["callback"], answer.to_bridge(), None)
        with bridge.runtime.context(scope):
            live = controller.getRecentStickersNoCopy(0)
            self.assertIs(client.get_media_data_controller(4).getRecentStickersNoCopy(0), live)
            copy = controller.getRecentStickers(0, True)
            self.assertIsInstance(copy.get(0), R.TL_documentEmpty)
            self.assertIs(copy.get(1), live.get(0))
            self.assertEqual([doc.id for doc in copy[1:]], list(range(1, 21)))
            copy.clear()
            self.assertEqual(live.size(), 25)
            self.assertEqual(Controller.getInstance(3).getRecentStickers(0), [])
            controller.loadRecents(0, False, False, False)
            self.assertEqual(len(self.host.calls), 1)
            controller.loadRecents(0, False, True, True)
            refresh = self.host.last("telegram.request")
            self.assertEqual(tl.from_bridge(refresh["request"]).hash, Controller.calcDocumentsHash(live))
        self.fire(scope, refresh["callback"], R.TL_messages_recentStickersNotModified().to_bridge(), None)
        with bridge.runtime.context(scope):
            self.assertIs(controller.getRecentStickersNoCopy(0), live)
            now = messenger.time.monotonic()
            with patch.object(messenger.time, "monotonic", return_value=now + 3601):
                controller.loadRecents(0, False, True, False)
            self.assertEqual(len(self.host.calls), 3)
        bridge.unload_plugin("sample")
        with self.assertRaises(bridge.DeliveryExpired):
            self.fire(scope, self.host.last("telegram.request")["callback"], answer.to_bridge(), None)
        with bridge.runtime.context(self.load()):
            self.assertEqual(Controller.getInstance(4).getRecentStickersNoCopy(0), [])

    def test_favourite_writes_during_refresh_survive_an_older_server_list(self):
        self.host.capabilities["operations"].append("telegram.stickers.fave")
        perform = self.host.perform
        self.host.perform = lambda request: None if request["operation"] == "telegram.stickers.fave" else perform(request)
        scope = self.load()
        with bridge.runtime.context(scope):
            controller = Controller.getInstance(1)
            changes = []

            class Observer:
                def didReceivedNotification(self, event, account, args):
                    changes.append((event, account, args, [doc.id for doc in controller.getRecentStickers(2)]))

            events._get_instance(1).addObserver(Observer(), 87)
            controller.loadRecents(2, False, True, False)
            sent = self.host.last("telegram.request")
            self.assertIsInstance(tl.from_bridge(sent["request"]), R.TL_messages_getFavedStickers)
            controller.addRecentSticker(2, None, sticker(9), 0, False)
            controller.addRecentSticker(2, None, sticker(3), 0, True)
            self.assertTrue(controller.isStickerInFavorites(sticker(9)))
            self.assertFalse(controller.isStickerInFavorites(sticker(9, dc=2)))
        answer = R.TL_messages_favedStickers()
        answer.stickers.addAll([sticker(3), sticker(6)])
        self.fire(scope, sent["callback"], answer.to_bridge(), None)
        self.assertEqual(changes, [(87, 1, [False, 2], ids) for ids in ([9], [9], [9, 6])])
        with bridge.runtime.context(scope):
            self.assertEqual([item.id for item in controller.getRecentStickers(2)], [9, 6])
            self.assertFalse(controller.isStickerInFavorites(None))
            self.assertFalse(controller.isStickerInFavorites(sticker(3)))
            self.assertTrue(controller.isStickerInFavorites(sticker(6)))
            self.assertFalse(Controller.getInstance(2).isStickerInFavorites(sticker(9)))

    def test_recent_gif_events_preserve_type_and_skip_unchanged_or_failed_requests(self):
        scope, seen = self.load(), []

        class Observer:
            def didReceivedNotification(self, event, account, args):
                seen.append((event, account, args, controller.getRecentGifs().size()))

        with bridge.runtime.context(scope):
            controller = Controller.getInstance(3)
            events._get_instance(3).addObserver(Observer(), 87)
        response = R.TL_messages_savedGifs()
        response.gifs.add(sticker(8))
        for answer in (response, R.TL_messages_savedGifsNotModified(), None):
            with bridge.runtime.context(scope):
                controller.loadRecents(1, True, False, True)
            self.fire(scope, self.host.last("telegram.request")["callback"], answer and answer.to_bridge(), None)
        self.assertEqual(seen, [(87, 3, [True, 1], 1)])

    def test_mask_gif_and_premium_lists_are_distinct_and_can_retry_on_failure(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            controller = Controller.getInstance(2)
            for invalid in (-1, 8):
                with self.assertRaises(lang.ArrayIndexOutOfBoundsException):
                    controller.getRecentStickers(invalid)
            with self.assertRaises(TypeError):
                controller.loadRecents(0, 1, True, True)
            self.host.results["telegram.request"] = 0
            with self.assertRaises(bridge.ProtocolError):
                controller.loadRecents(1, False, False, False)
            self.host.results["telegram.request"] = 3
            controller.loadRecents(1, False, False, False)
            mask = self.host.last("telegram.request")
            self.assertTrue(tl.from_bridge(mask["request"]).attached)
        self.fire(scope, mask["callback"], None, None)
        with bridge.runtime.context(scope):
            controller.loadRecents(1, False, False, False)
            self.assertEqual(len(self.host.calls), 3)
            self.host.results["telegram.request"] = 4
            controller.loadRecents(0, True, True, False)
            gifs = self.host.last("telegram.request")
            self.assertIsInstance(tl.from_bridge(gifs["request"]), R.TL_messages_getSavedGifs)
            self.host.results["telegram.request"] = 5
            controller.loadRecents(7, False, False, False)
            premium = self.host.last("telegram.request")
            self.assertEqual(tl.from_bridge(premium["request"]).emoticon, "📂⭐")
        response = R.TL_messages_savedGifs()
        response.gifs.addAll([sticker(2), sticker(3)])
        self.fire(scope, gifs["callback"], response.to_bridge(), None)
        result = R.TL_messages_stickers()
        result.stickers.addAll([sticker(i) for i in range(22)])
        self.fire(scope, premium["callback"], result.to_bridge(), None)
        with bridge.runtime.context(scope):
            self.assertTrue(controller.hasRecentGif(sticker(3)))
            self.assertEqual([item.id for item in controller.getRecentGifs()], [3, 2])
            self.assertEqual(controller.getRecentStickers(7, True).size(), 22)
            self.assertEqual(controller.getRecentStickers(0), [])

    def test_getters_and_local_cache_do_not_require_a_sticker_operation(self):
        imports = "from client_utils import get_media_data_controller, get_client, get_account_instance\n"
        body = ("    def on_plugin_load(self):\n"
                "        get_media_data_controller(2).getStickerSetByName('x')\n"
                "        get_client(2).get_media_data_controller().getStickerSetById(7)\n"
                "        get_account_instance(2).getMediaDataController().getInputStickerSet(None)\n")
        self.host.capabilities["operations"].remove("telegram.request")
        self.assertEqual(self.blockers(body, imports), [])
        for call, operation in (("getStickerSet", "telegram.request"), ("loadStickersByEmojiOrName", "telegram.request"),
                                ("addRecentSticker", "telegram.stickers.fave")):
            self.assertEqual(self.blockers(body + f"        get_media_data_controller(0).{call}()\n", imports),
                             [("OPERATION", f"{operation} ({call}())")])
        self.assertEqual(self.blockers(body + "        get_account_instance(2).getMediaDataController().unknownMember()\n", imports),
                         [("MEMBER", "org.telegram.messenger.MediaDataController.unknownMember")])
        self.assertEqual(self.blockers(body + "        get_media_data_controller(0).getRecentStickers(0).size()\n", imports), [])
        self.assertEqual(self.blockers(body + "        self.unknown.loadRecents(0, False, True, False)\n", imports),
                         [("OPERATION", "telegram.request (loadRecents())")])
        self.assertEqual(self.blockers(body + "        self.unknown.processLoadedRecentDocuments()\n", imports),
                         [("OPERATION", "sdk.unprovided_member (processLoadedRecentDocuments())")])
        scope = self.load()
        with bridge.runtime.context(scope):
            controller = client.get_media_data_controller(2)
            with self.assertRaises(bridge.UnsupportedAPI):
                controller.getStickerSet(example_set().set, False)
            with self.assertRaises(bridge.UnsupportedAPI):
                controller.loadStickersByEmojiOrName("Pack", False, False)
            self.assertEqual(self.host.calls, [])


if __name__ == "__main__":
    unittest.main()
