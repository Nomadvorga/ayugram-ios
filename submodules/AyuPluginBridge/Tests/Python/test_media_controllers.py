"""``MediaController.setPlaylist`` and ``MediaDataController`` against a synthetic host."""
import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Python"))

import _ayu_operations
import ayu_bridge as bridge
import test_bridge as harness
import test_telegram_host as base
from _ayu_javalib import java_util
from _ayu_javalib import telegram_messenger as messenger

R = base.R
PLAYLIST, STICKERS = "telegram.action.set_playlist", "telegram.action.load_stickers"


def track(message_id, channel=77, voice=False, music=True):
    value = R.TL_message()
    value.id, value.message, value.peer_id = message_id, "", R.TL_peerChannel()
    value.peer_id.channel_id = channel
    if music:
        attribute = R.TL_documentAttributeAudio()
        attribute.voice, attribute.title, attribute.duration = voice, "Song", 3.0
        document = R.TL_document()
        document.id, document.dc_id, document.mime_type, document.size = message_id, 2, "audio/mpeg", 10
        document.attributes.add(attribute)
        value.media = R.TL_messageMediaDocument()
        value.media.document = document
    return value


def sticker_set(name, set_id=1):
    value = R.TL_messages_stickerSet()
    value.set = R.TL_stickerSet()
    value.set.id, value.set.short_name = set_id, name
    return value


class MediaHost(base.TelegramHost):
    def perform(self, request):
        if request["operation"] in (PLAYLIST, STICKERS):
            self.calls.append((request["operation"], request["arguments"]))
            return None
        return super().perform(request)


class MediaCase(base.TelegramCase):
    declared = (PLAYLIST, STICKERS)

    def setUp(self):
        super().setUp()
        self.host = MediaHost(base.OPERATIONS + list(self.declared))
        sys.modules["_ayu_host"].dispatch = self.host.dispatch

    def objects(self, *ids, account=1, **options):
        return [messenger.MessageObject(account, track(item, **options), True, True) for item in ids]

    def blockers(self, body, imports="from org.telegram.messenger import MediaController, MediaDataController, UserConfig\n"):
        report = json.loads(bridge.preflight_plugin_json(harness.source("media", imports=imports, body=body)))
        return sorted((item["code"], item["detail"]) for item in report["blockers"])


class PlaylistTests(MediaCase):
    def test_the_playlist_is_androids_in_the_players_order(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            player = messenger.MediaController.getInstance()
            tracks = self.objects(30, 10, 20) + self.objects(15, music=False) + self.objects(25, voice=True)
            self.assertIs(player.setPlaylist(java_util.ArrayList(tracks), tracks[2], 0), True)
            # Music only, ascending by id on Android; the player's next track is the lower id, so the host gets them descending.
            self.assertEqual(self.host.calls, [(PLAYLIST, {"account": 1, "index": 1, "messages": [
                tracks[0].messageOwner.to_bridge(), tracks[2].messageOwner.to_bridge(), tracks[1].messageOwner.to_bridge()]})])
            self.host.calls.clear()
            # A current message outside the list plays alone, as does every overload that names no search.
            alone = self.objects(99)[0]
            for extra in ((), (None,), (True, None), (True, None, 7)):
                self.assertTrue(player.setPlaylist(tracks, alone, 0, *extra))
            self.assertEqual(self.host.calls, [(PLAYLIST, {"account": 1, "index": 0, "messages": [alone.messageOwner.to_bridge()]})] * 4)
            self.host.calls.clear()
            # The same message twice is one track, and the object passed as current is the one that stays.
            twin = self.objects(10)[0]
            self.assertTrue(player.setPlaylist(tracks[:3] + [twin], twin, 0))
            self.assertEqual([len(call["messages"]) for _, call in self.host.calls], [3])
            self.assertEqual(self.host.calls[0][1]["index"], 2)
            # Two chats share one list; equal ids keep Android's order (the list is read from its end).
            mixed = self.objects(5, channel=1) + self.objects(5, channel=2)
            self.host.calls.clear()
            self.assertTrue(player.setPlaylist(mixed, mixed[0], 0))
            self.assertEqual(self.host.calls[0][1], {"account": 1, "index": 0, "messages": [
                mixed[0].messageOwner.to_bridge(), mixed[1].messageOwner.to_bridge()]})

    def test_what_the_player_cannot_do_is_refused_before_the_host(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            player = messenger.MediaController.getInstance()
            tracks = self.objects(1, 2, 3)
            self.assertIs(player.setPlaylist(tracks, None, 0), False)
            refused = [
                lambda: player.setPlaylist(tracks, tracks[0], 0, object()),
                lambda: player.setPlaylist(tracks, tracks[0], 0, False, None),
                lambda: player.setPlaylist(tracks, self.objects(4, voice=True)[0], 0),
                lambda: player.setPlaylist(tracks, self.objects(4, music=False)[0], 0),
                lambda: player.setPlaylist(tracks + self.objects(4, account=2), tracks[0], 0),
                lambda: player.setPlaylist(self.objects(0, 2), self.objects(0)[0], 0),
                lambda: player.setPlaylist(self.objects(*range(1, 102)), tracks[0], 0),
            ]
            many = self.objects(*range(1, 102))
            refused.append(lambda: player.setPlaylist(many, many[0], 0))
            for call in refused[:6] + refused[7:]:
                with self.assertRaises(bridge.UnsupportedAPI):
                    call()
            self.assertTrue(refused[6](), "A current message outside a long list still plays alone")
            self.host.calls.clear()
            for call in (lambda: player.setPlaylist(tracks, tracks[0]), lambda: player.setPlaylist(tracks, tracks[0], "0"),
                         lambda: player.setPlaylist(tracks, tracks[0], 0, 1, None), lambda: player.setPlaylist([track(1)], tracks[0], 0),
                         lambda: player.setPlaylist(tracks, track(1), 0), lambda: player.setPlaylist(tracks, tracks[0], 0, True, None, 0, 0)):
                with self.assertRaises(TypeError):
                    call()
            self.assertEqual(self.host.calls, [])

    def test_preflight_names_the_operation(self):
        body = ("    def on_plugin_load(self):\n"
                "        player = MediaController.getInstance()\n"
                "        if player.setPlaylist([], None, 0):\n            return\n")
        self.assertEqual(self.blockers(body), [])
        self.assertEqual(_ayu_operations.METHODS["setPlaylist"], ((PLAYLIST,),))
        self.host.capabilities["operations"].remove(PLAYLIST)
        bridge.runtime.capabilities = None
        self.assertEqual(self.blockers(body), [("OPERATION", PLAYLIST + " (setPlaylist())")])
        scope = self.load()
        with bridge.runtime.context(scope):
            with self.assertRaises(bridge.UnsupportedAPI):
                messenger.MediaController.getInstance().setPlaylist([], None, 0)


class StickerTests(MediaCase):
    def test_load_stickers_synchronizes_the_three_installed_kinds(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            controller = messenger.MediaDataController.getInstance(2)
            self.assertEqual((controller.TYPE_IMAGE, controller.TYPE_MASK, controller.TYPE_FAVE, controller.TYPE_FEATURED,
                              controller.TYPE_EMOJI, controller.TYPE_EMOJIPACKS, controller.TYPE_FEATURED_EMOJIPACKS,
                              controller.TYPE_PREMIUM_STICKERS, controller.TYPE_GREETINGS), (0, 1, 2, 3, 4, 5, 6, 7, 3))
            controller.loadStickers(messenger.MediaDataController.TYPE_IMAGE, True, True)
            controller.loadStickers(messenger.MediaDataController.TYPE_EMOJIPACKS, False, False, True)
            controller.loadStickers(messenger.MediaDataController.TYPE_MASK, False, True, False, None)
            self.assertEqual(self.host.calls, [(STICKERS, {"account": 2, "type": 0}), (STICKERS, {"account": 2, "type": 5}),
                                               (STICKERS, {"account": 2, "type": 1})])
            self.host.calls.clear()
            for kind in (2, 3, 4, 6, 7):
                with self.assertRaises(bridge.UnsupportedAPI):
                    controller.loadStickers(kind, True, True)
            with self.assertRaises(bridge.UnsupportedAPI):
                controller.loadStickers(0, True, True, False, lambda sets: None)
            for arguments in (("0", True, True), (0, 1, True), (0, True, None), (0, True, True, 0), (0, True)):
                with self.assertRaises(TypeError):
                    controller.loadStickers(*arguments)
            self.assertEqual(self.host.calls, [])

    def test_sets_a_plugin_stored_are_found_by_name_per_account(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            first, second = messenger.MediaDataController.getInstance(0), messenger.MediaDataController.getInstance(1)
            stored = sticker_set("RestrictedEmoji")
            self.assertIsNone(first.getStickerSetByName("RestrictedEmoji"))
            first.putStickerSet(stored, False)
            self.assertIs(first.getStickerSetByName("restrictedEMOJI"), stored)
            self.assertIs(messenger.MediaDataController.getInstance(0).getStickerSetByName("RestrictedEmoji"), stored)
            self.assertIsNone(second.getStickerSetByName("RestrictedEmoji"))
            self.assertIsNone(first.getStickerSetByName(None))
            newer = sticker_set("restrictedemoji", 2)
            first.putStickerSet(newer)
            self.assertIs(first.getStickerSetByName("RestrictedEmoji"), newer)
            # Android's guards: a null set, a set without its header or without a short name stores nothing.
            first.putStickerSet(None, False)
            first.putStickerSet(R.TL_messages_stickerSet(), True)
            first.putStickerSet(sticker_set(""), False)
            self.assertEqual(len(messenger._sticker_sets()), 1)
            for index in range(messenger._STICKER_SET_LIMIT):
                second.putStickerSet(sticker_set(f"set{index}", index), False)
            self.assertEqual(len(messenger._sticker_sets()), messenger._STICKER_SET_LIMIT)
            self.assertIsNone(first.getStickerSetByName("RestrictedEmoji"), "The oldest entry leaves a full cache")
            self.assertIsNotNone(second.getStickerSetByName("set0"))
            for call in (lambda: first.putStickerSet(R.TL_stickerSet(), False), lambda: first.putStickerSet(stored, 1),
                         lambda: first.getStickerSetByName(5)):
                with self.assertRaises(TypeError):
                    call()
            self.assertEqual(self.host.calls, [], "The cache is the SDK's own")

    def test_preflight_knows_the_class_and_its_members(self):
        body = ("    def on_plugin_load(self):\n"
                "        controller = MediaDataController.getInstance(0)\n"
                "        kind = MediaDataController.TYPE_EMOJIPACKS if self else MediaDataController.TYPE_IMAGE\n"
                "        controller.loadStickers(kind, True, True)\n"
                "        controller.putStickerSet(None, False)\n"
                "        controller.getStickerSetByName('x')\n")
        self.assertEqual(self.blockers(body), [])
        placeholder = body + "        controller.setPlaceholderImageByIndex(self.cell, 'x', 4, '130_130')\n"
        self.assertEqual(self.blockers(placeholder), [("OPERATION", "telegram.peer_photo (setPlaceholderImageByIndex())")])
        self.host.capabilities["operations"].extend(["telegram.peer_photo", "image.decode", "scheduler.schedule"])
        bridge.runtime.capabilities = None
        self.assertEqual(self.blockers(placeholder), [])
        refused = placeholder + "        controller.getStickerSets(0)\n"
        self.assertEqual(self.blockers(refused), [("MEMBER", "org.telegram.messenger.MediaDataController.getStickerSets")])
        self.assertEqual(_ayu_operations.METHODS["loadStickers"], ((STICKERS,),))
        self.host.capabilities["operations"].remove(STICKERS)
        bridge.runtime.capabilities = None
        self.assertEqual(self.blockers(body), [("OPERATION", STICKERS + " (loadStickers())")])
        scope = self.load()
        with bridge.runtime.context(scope):
            controller = messenger.MediaDataController.getInstance(0)
            with self.assertRaises(bridge.UnsupportedAPI):
                controller.loadStickers(0, True, True)
            controller.putStickerSet(sticker_set("kept"), False)
            self.assertIsNotNone(controller.getStickerSetByName("kept"), "The cache needs no host operation")


class WiringTests(unittest.TestCase):
    """Source pins: the app-side code is type-checked only, so the calls each action rests on are named here."""

    def test_the_app_backend_carries_both_actions_and_the_premium_flag(self):
        root = Path(__file__).resolve().parents[4]
        bridge_sources = root / "submodules/AyuPluginBridge/Integration"
        actions = (bridge_sources / "AyuPluginTelegramActions.swift").read_text()
        for operation in (STICKERS, PLAYLIST):
            self.assertIn('"' + operation + '"', actions)
        self.assertIn("addDialogsToFolderOperation, loadStickersOperation, setPlaylistOperation]", actions)
        core = (root / "submodules/TelegramCore/Sources/AyuPlugins/AyuPluginActions.swift").read_text()
        sync = core[core.index("public func ayuPluginSynchronizeStickerSets("):core.index("public func ayuPluginPlaylistMessages(")]
        self.assertIn("addSynchronizeInstalledStickerPacksOperation(transaction: transaction, namespace: namespace, content: .sync, noDelay: false)", sync)
        for line in ("case 0: namespace = .stickers", "case 1: namespace = .masks", "case 5: namespace = .emoji"):
            self.assertIn(line, sync)
        playlist = core[core.index("public func ayuPluginPlaylistMessages("):]
        self.assertIn("StoreMessage(apiMessage: object, accountPeerId: account.peerId, peerIsForum: false)", playlist)
        self.assertIn("id.namespace == Namespaces.Message.Cloud", playlist)
        self.assertIn("message.media.first(where: { $0 is TelegramMediaFile }) as? TelegramMediaFile, ayuPluginPlaysAsMusic(file)", playlist)
        # The same rule as the player's own playlist item, so a track Android calls music (FLAC without an audio attribute) plays.
        self.assertIn('if file.mimeType.hasPrefix("audio/") {', core)
        self.assertIn("locallyRenderedMessage(message: $0.1, peers: peers)", playlist)
        adapter = (root / "submodules/AyuPluginTelegramAdapter/Sources/AyuPluginTelegramAdapter.swift").read_text()
        self.assertIn("signal = ayuPluginSynchronizeStickerSets(account: target, type: kind.rawValue)", adapter)
        self.assertIn("ayuPluginPlaylistMessages(account: target, messages: messages).start(next: { rendered in", adapter)
        self.assertIn("starter(target, rendered, index) { completion($0.map { nil }) }", adapter)
        # Without the app's player the playlist is not listed, so preflight reports it and the bridge refuses it.
        self.assertIn("if state.playlistStarter == nil { result.remove(AyuPluginTelegramAction.setPlaylistOperation) }", adapter)
        binding = (root / "submodules/TelegramUI/Sources/AyuPluginApplicationBinding.swift").read_text()
        self.assertIn("self.installPluginPlaylist()", binding)
        self.assertIn("AyuPluginTelegramAdapter.shared.setPlaylistStarter { [weak self] account, messages, index, completion in", binding)
        self.assertIn(".custom(messages: .single((messages, Int32(messages.count), false)), canReorder: false,", binding)
        self.assertIn("at: messages[index].id, loadMore: nil, hidePanel: false)", binding)
        self.assertIn("type: .music, control: .playback(.play))", binding)
        self.assertIn("isPremium: user.isPremium)", binding)
        application = (bridge_sources / "AyuPluginApplicationBridge.swift").read_text()
        self.assertIn('"isPremium": { state, args, _ in guard args.isEmpty else { throw Self.invalid() }; '
                      'return .value(.bool(try self.account(state: state).isPremium)) },', application)


if __name__ == "__main__":
    unittest.main()
