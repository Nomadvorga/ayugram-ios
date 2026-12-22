"""Chat-history calls and preflight against a synthetic host only."""
import json

from test_telegram_host import TelegramCase, FRAGMENT, bridge, client, harness, ui
from pymembers_fixtures import entry
import hook_utils


LIST = "org.telegram.ui.Components.RecyclerListView"
CHAT = {"account": 2, "dialog_id": -(2**53 + 1), "topic_id": 17, "chat_mode": 1}


class HistoryTests(TelegramCase):
    def setUp(self):
        super().setUp()
        self.host.capabilities["classes"].append(LIST)
        self.host.capabilities["members"] = {"version": 1, "classes": {
            LIST: entry(methods=["smoothScrollBy", "canScrollVertically"])}}
        self.host.results["telegram.screen"] = dict(CHAT, kind="chat")
        self.visible = True
        self.result = {"$class": LIST, "$handle": "history"}
        self.calls = []
        perform = self.host.perform

        def dispatch(request):
            args = request["arguments"]
            if request["operation"] == "client.call" and args["name"] == "get_chat_list_view":
                self.assertEqual(args["args"], [{"$class": FRAGMENT, "$handle": "fragment"}])
                self.assertEqual(args["kwargs"], self.expected_history)
                return self.result
            if request["operation"] == "java.invoke" and args["target"].get("$class") == LIST:
                self.assertEqual(args["target"]["$handle"], "history")
                if not self.visible:
                    raise bridge.BridgeError("screen_unavailable", "Expired history")
                self.calls.append((args["name"], args["args"]))
                if args["name"] == "canScrollVertically":
                    return args["args"][0] < 0
                return None
            return perform(request)

        self.expected_history = CHAT
        self.host.perform = dispatch

    def test_channel_comment_history_keeps_thread_identity_without_a_topic(self):
        thread = 2**53 + 19
        self.host.results["telegram.screen"] = dict(CHAT, kind="chat", thread_id=thread)
        del self.host.results["telegram.screen"]["topic_id"]
        self.expected_history = dict(CHAT, topic_id=0, thread_id=thread)
        with bridge.runtime.context(self.load()):
            chat = client.get_last_fragment()
            self.assertEqual((chat.getTopicId(), chat.getThreadId()), (0, thread))
            self.assertTrue(chat.getChatListView().canScrollVertically(-1))

    def test_typed_getter_private_field_signed_steps_and_edges(self):
        with bridge.runtime.context(self.load()):
            chat = client.get_last_fragment()
            view = chat.getChatListView()
            self.assertIsInstance(view, bridge.runtime.jclass(LIST))
            self.assertEqual(view.getClass().getName(), LIST)
            self.assertTrue(view.canScrollVertically(-1))
            self.assertFalse(view.canScrollVertically(1))
            self.assertIsNone(view.smoothScrollBy(0, -2000))
            self.assertIsNone(hook_utils.get_private_field(chat, "chatListView").smoothScrollBy(0, 90, None))
            self.assertEqual(self.calls, [("canScrollVertically", [-1]), ("canScrollVertically", [1]),
                                          ("smoothScrollBy", [0, -2000]), ("smoothScrollBy", [0, 90])])

    def test_invalid_calls_never_scroll(self):
        with bridge.runtime.context(self.load()):
            for make in (lambda: ui.ChatActivity.of(7).getChatListView(), lambda: bridge.runtime.jclass(LIST)()):
                with self.assertRaises(bridge.UnsupportedAPI):
                    make()
            chat = client.get_last_fragment()
            view = chat.getChatListView()
            for args in [(), (1,), (1, 7), (False, 10), (0, True), (0, 4.0), (0, 8193), (0, -8193),
                         (0, 2**32), (0, 8, object()), (0, 8, None, 350)]:
                with self.subTest(args=args), self.assertRaises((bridge.UnsupportedAPI, TypeError, ValueError)):
                    view.smoothScrollBy(*args)
            for direction in [0, True, 1.0, 2**31]:
                with self.assertRaises((TypeError, ValueError)):
                    view.canScrollVertically(direction)
            self.result = {"$class": FRAGMENT, "$handle": "bad"}
            with self.assertRaises(bridge.ProtocolError):
                chat.getChatListView()
            self.assertEqual(self.calls, [])

    def test_unbound_history_does_not_expose_a_field_or_make_a_request(self):
        self.host.capabilities["members"]["classes"][LIST] = entry()
        with bridge.runtime.context(self.load()):
            chat = client.get_last_fragment()
            for read in (chat.getChatListView, lambda: hook_utils.get_private_field(chat, "chatListView")):
                with self.assertRaises(bridge.UnsupportedAPI):
                    read()
            self.assertNotIn("get_chat_list_view", [r["arguments"].get("name") for r in self.host.requests])

    def test_hidden_and_other_generation(self):
        with bridge.runtime.context(self.load()):
            chat = client.get_last_fragment()
            view = chat.getChatListView()
            self.visible = False
            with self.assertRaises(bridge.BridgeError) as failure:
                view.canScrollVertically(1)
            self.assertEqual(failure.exception.code.lower(), "screen_unavailable")
        bridge.unload_plugin("sample")
        with bridge.runtime.context(self.load()):
            for call in (chat.getChatListView, lambda: view.smoothScrollBy(0, 9)):
                with self.assertRaises(bridge.BridgeError) as failure:
                    call()
                self.assertEqual(failure.exception.code, "OWNERSHIP")
        self.assertEqual(self.calls, [])

    def test_only_the_known_receiver_passes_preflight(self):
        source = harness.source(imports="from org.telegram.ui import ChatActivity\n",
                                body="    def f(self):\n        ChatActivity().getChatListView().smoothScrollBy(0, 3)\n")
        self.assertEqual(json.loads(bridge.preflight_plugin_json(source))["blockers"], [])
        mixed = source + "\ndef move(other):\n    other.smoothScrollBy(0, 3)\n"
        failures = json.loads(bridge.preflight_plugin_json(mixed))["blockers"]
        self.assertIn({"code": "OPERATION", "detail": "sdk.unprovided_member (smoothScrollBy())"}, failures)
