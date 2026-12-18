"""Player coverage boundaries and snapshots; synthetic values only."""
from __future__ import annotations

import copy
import unittest

from pymembers_fixtures import HostCase  # puts the SDK on the path
import _ayu_xposed as xposed
import _ayu_xposed_player as player
import ayu_bridge as bridge
from _ayu_javalib import telegram_messenger as messenger, telegram_tl as tl


CLASS = "org.telegram.messenger.MediaController"
METHODS = ("playMessage", "pauseMessage", "cleanupPlayer", "stopAudio", "seekToProgress",
           "playNextMessage", "playNextMessageWithoutOrder", "playPreviousMessage", "setPlaylist")


def message(message_id=8, peer_id=42):
    result = tl.TLRPC.TL_message()
    result.id, result.message, result.peer_id = message_id, "track caption", tl.TLRPC.TL_peerUser()
    result.peer_id.user_id = peer_id
    result.media = tl.TLRPC.TL_messageMediaDocument()
    result.flags |= 512
    result.media.document = tl.TLRPC.TL_document()
    result.media.flags |= 1
    result.media.document.id = 1234567890123456789
    result.media.document.mime_type = "audio/mpeg"
    result.media.document.file_reference = b""
    audio = tl.TLRPC.TL_documentAttributeAudio()
    audio.duration, audio.title, audio.performer = 123, "Track title", "Artist"
    audio.flags |= 3
    result.media.document.attributes.add(audio)
    return result


def state(account=2, **changes):
    result = {"account": account, "paused": True, "message": message().to_bridge(),
              "progress": 0.5, "position_ms": 61500, "duration_ms": 123000}
    result.update(changes)
    return result


class PlayerHookBoundaryTests(HostCase):
    def test_no_target_or_reserved_operation_is_advertised_from_player_state(self):
        def unexpected(*args, **kwargs):
            self.fail("The empty player factory must not manufacture a target or hook point")

        self.assertEqual(player.targets(unexpected, unexpected, unexpected), ())
        for method in METHODS:
            with self.subTest(method=method):
                self.assertIsNone(xposed.mapped(CLASS, method))
                self.assertNotIn((CLASS, method), xposed.TARGETS)

    def test_player_operations_do_not_make_method_observers_pass_preflight(self):
        self.operations("telegram.player", "telegram.action.set_playlist")
        imports = ("from base_plugin import MethodHook\nfrom hook_utils import find_class\n"
                   "class Observe(MethodHook):\n"
                   "    def after_hooked_method(self, param):\n"
                   "        self.result = param.getResult()\n")
        for method in METHODS:
            body = ("    def on_plugin_load(self):\n"
                    f"        self.hook_all_methods(find_class('{CLASS}'), '{method}', Observe())\n")
            with self.subTest(method=method):
                found = self.blockers(imports, body, "OPERATION")
                self.assertEqual(found, ["hooks.java_method (hook_all_methods())"])

    def test_nested_writes_do_not_acquire_an_observer_only_contract(self):
        self.operations("telegram.player")
        imports = ("from base_plugin import MethodHook\nfrom hook_utils import find_class\n"
                   "class Change(MethodHook):\n"
                   "    def before_hooked_method(self, param):\n"
                   "        param.args[0].messageOwner.media.document.attributes.clear()\n")
        body = ("    def on_plugin_load(self):\n"
                f"        self.hook_all_methods(find_class('{CLASS}'), 'playMessage', Change())\n")
        self.assertTrue(any("hooks.java_method" in item for item in self.blockers(imports, body, "OPERATION")))


class PlayerSnapshotTests(unittest.TestCase):
    def test_complete_message_preserves_metadata_and_exact_ids(self):
        original = state()
        snapshot = copy.deepcopy(original)
        result = player.playing_message(snapshot)
        self.assertIsInstance(result, messenger.MessageObject)
        self.assertEqual((result.currentAccount, result.getDialogId(), result.getId()), (2, 42, 8))
        self.assertEqual((result.audioProgress, result.audioProgressSec), (0.5, 61))
        self.assertEqual((result.getMusicTitle(), result.getMusicAuthor(), result.getDuration()),
                         ("Track title", "Artist", 123))
        self.assertEqual(result.getDocument().id, 1234567890123456789)
        self.assertEqual(result.messageOwner.to_bridge(), original["message"])
        self.assertEqual(snapshot, original)

    def test_other_account_with_identical_dialog_and_message_cannot_match(self):
        snapshot = state()
        self.assertTrue(player.same_message(messenger.MessageObject(2, message()), snapshot))
        self.assertFalse(player.same_message(messenger.MessageObject(1, message()), snapshot))
        self.assertFalse(player.same_message(messenger.MessageObject(2, message(9)), snapshot))
        self.assertFalse(player.same_message(messenger.MessageObject(2, message(peer_id=43)), snapshot))
        self.assertFalse(player.same_message(None, snapshot))
        self.assertFalse(player.same_message(message(), snapshot))

    def test_switching_and_non_cloud_playback_have_no_message_or_timing(self):
        for paused in (False, True):
            for extra in ({}, {"message": None}):
                snapshot = {"account": 0, "paused": paused, **extra}
                with self.subTest(snapshot=snapshot):
                    self.assertIs(player.validate_state(snapshot), snapshot)
                    self.assertIsNone(player.playing_message(snapshot))
                    self.assertFalse(player.same_message(messenger.MessageObject(0, message()), snapshot))
        result = player.playing_message({"account": 0, "paused": False, "message": message().to_bridge()})
        self.assertEqual((result.audioProgress, result.audioProgressSec), (0.0, 0))

    def test_valid_boundaries_keep_millisecond_integers_exact(self):
        for progress in (0, 0.0, 1, 1.0):
            snapshot = state(account=2 ** 31 - 1, progress=progress, position_ms=2 ** 63 - 1, duration_ms=0)
            self.assertIs(player.validate_state(snapshot), snapshot)
            self.assertEqual(player.playing_message(snapshot).audioProgressSec, (2 ** 63 - 1) // 1000)

    def test_malformed_snapshots_fail_before_a_message_can_be_used(self):
        cases = [None, [], {}, {"account": 0}, {"paused": True}]
        for key, bad_values in (
                ("account", (True, False, -1, 2 ** 31, 2.0, "2", None)),
                ("paused", (0, 1, "yes", None)),
                ("progress", (True, False, -0.1, 1.1, float("nan"), float("inf"), 10 ** 1000, "0.5", None)),
                ("position_ms", (True, False, -1, 2 ** 63, 1.0, "1", None)),
                ("duration_ms", (True, False, -1, 2 ** 63, float("nan"), "1", None)),
                ("message", ({}, {"id": 8}, {"tl": "not base64"}, tl.TLRPC.TL_peerUser().to_bridge()))):
            cases.extend(state(**{key: value}) for value in bad_values)
        cases.append(state(extra=True))
        for key in ("progress", "position_ms", "duration_ms"):
            cases.append({"account": 0, "paused": True, key: 0})
        for index, snapshot in enumerate(cases):
            with self.subTest(index=index):
                for operation in (player.validate_state, player.playing_message,
                                  lambda value: player.same_message(messenger.MessageObject(2, message()), value)):
                    with self.assertRaises(bridge.ProtocolError):
                        operation(snapshot)


if __name__ == "__main__":
    unittest.main()
