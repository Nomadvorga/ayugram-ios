"""Static preflight of reflection lookups whose name is the variable of a loop over string literals."""
from __future__ import annotations

import unittest

from test_pymembers_reflection import ReflectionCase

CURATED = [("OPERATION", "sdk.unprovided_member (getDeclaredField())")]


class LoopLookupTests(ReflectionCase):
    IMPORTS = "from java import jclass\nfrom android.graphics import Point\n"

    def found(self, *statements):
        body = "    def on_plugin_load(self, value=None):\n" + "".join("        " + line + "\n" for line in statements)
        return self.blockers(self.IMPORTS, body)

    def test_every_literal_of_the_loop_is_looked_up_in_the_model(self):
        self.assertEqual(self.found("for name in ('x', 'y'):", "    Point.getClass().getDeclaredField(name)"), [])
        self.assertEqual(self.found("for name in ['x', 'z', 'w']:", "    Point.getClass().getDeclaredField(name)"),
                         [("MEMBER", "android.graphics.Point.w"), ("MEMBER", "android.graphics.Point.z")])
        # The names the class lacks are probed for, as a single literal may be.
        self.assertEqual(self.found("for name in ('z', 'x'):", "    try:", "        Point.getClass().getDeclaredField(name)",
                                    "    except AttributeError:", "        pass"), [])

    def test_candidate_names_tried_in_turn_need_one_that_exists(self):
        tried = ("    try:", "        Point.getClass().getDeclaredField(name)", "    except Exception:", "        pass")
        # A misspelt name next to the right one, each lookup absorbed: Android raises for the wrong one too.
        self.assertEqual(self.found("for name in ('xx', 'x'):", *tried), [])
        # None of the candidates exists: the loop finds nothing, whatever absorbs the failures.
        self.assertEqual(self.found("for name in ('z', 'w'):", *tried),
                         [("MEMBER", "android.graphics.Point.w"), ("MEMBER", "android.graphics.Point.z")])
        # A single literal keeps its rule: a broad handler is not a probe for the member.
        self.assertEqual(self.found("try:", "    Point.getClass().getDeclaredField('z')", "except Exception:", "    pass"),
                         [("MEMBER", "android.graphics.Point.z")])
        # A handler that raises again absorbs nothing.
        self.assertEqual(self.found("for name in ('xx', 'x'):", "    try:", "        Point.getClass().getDeclaredField(name)",
                                    "    except Exception:", "        raise"),
                         [("MEMBER", "android.graphics.Point.xx")])

    def test_the_curated_blocker_stays_where_the_name_or_the_class_is_not_certain(self):
        for statements in (
                ("for name in ('x', 'y'):", "    value.getClass().getDeclaredField(name)"),           # unknown receiver
                ("for name in value:", "    Point.getClass().getDeclaredField(name)"),                 # not literals
                ("for name in ('x', value):", "    Point.getClass().getDeclaredField(name)"),
                ("for name in ('x', 'y'):", "    name = name + '1'", "    Point.getClass().getDeclaredField(name)"),
                ("for name in ('x', 'y'):", "    look = lambda name: Point.getClass().getDeclaredField(name)"),
                ("for name in ('x', 'y'):", "    pass", "Point.getClass().getDeclaredField(name)"),    # after the loop
                ("for name in ('x', 'y'):", "    Point.getClass().getDeclaredField(name + 'x')"),
                ("for name in ():", "    Point.getClass().getDeclaredField(name)"),
        ):
            with self.subTest(statements=statements):
                self.assertEqual(self.found(*statements), CURATED)


class ModelledPrivateFieldTests(unittest.TestCase):
    """Private fields a local class models are found by ``getDeclaredField`` and by ``hook_utils.get_private_field``."""

    def setUp(self):
        from test_telegram_host import TelegramCase
        self.case = TelegramCase("setUp")
        self.case.setUp()
        self.addCleanup(self.case.tearDown)

    def test_the_playing_message_and_the_chats_dialog_id(self):
        import ayu_bridge as bridge
        import client_utils as client
        import hook_utils
        from test_telegram_host import text_message
        case = self.case
        scope = case.load()
        playing = text_message(8)
        case.host.results.update({"telegram.screen": {"kind": "chat", "account": 0, "dialog_id": 42},
                                  "telegram.player": {"account": 0, "paused": False, "message": playing.to_bridge()}})
        with bridge.runtime.context(scope):
            player = client.get_media_controller()
            field = player.getClass().getDeclaredField("playingMessageObject")
            field.setAccessible(True)
            self.assertEqual((field.get(player).getId(), hook_utils.get_private_field(player, "playingMessageObject").getId()), (8, 8))
            case.host.results["telegram.player"] = {"account": 0, "paused": True}
            self.assertIsNone(hook_utils.get_private_field(player, "playingMessageObject"))
            fragment = client.get_last_fragment()
            self.assertEqual(hook_utils.get_private_field(fragment, "dialog_id"), 42)
            # A field nothing models stays refused, never answered with a default.
            for name in ("voiceMessagesPlaylist", "audioPlayer"):
                with self.assertRaises(bridge.UnsupportedAPI):
                    hook_utils.get_private_field(player, name)
            with self.assertRaises(bridge.UnsupportedAPI):
                hook_utils.get_private_field(fragment, "chatListView")


if __name__ == "__main__":
    unittest.main()
