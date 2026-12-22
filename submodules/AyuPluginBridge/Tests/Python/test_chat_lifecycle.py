"""Synthetic ChatActivity observers over the existing generation-bound callback transport."""
import json
from pathlib import Path

from pymembers_fixtures import HostCase
import ayu_bridge as bridge
import _ayu_xposed as xposed


OP = "telegram.hooks.chat_lifecycle"
IMPORTS = 'from hook_utils import find_class\nfrom base_plugin import MethodReplacement\n'
BODY = '''    def on_plugin_load(self):
        self.seen = []
        chat = find_class("org.telegram.ui.ChatActivity")
        self.first = self.hook_method(chat.getClass().getDeclaredMethod("onResume"),
                                      priority=90, before=self.begin, after=self.record)
        self.second = self.hook_all_methods(chat, "onResume", before=self.inner, after=self.outer)[0]
        for method in chat.getClass().getDeclaredMethods():
            if method.getName() == "onPause" and len(method.getParameterTypes()) == 0:
                self.hook_method(method, after=self.record)
        for name in ("onBecomeFullyVisible", "onBecomeFullyHidden"):
            self.hook_all_methods(chat, name, after=self.record)
    def begin(self, param):
        self.seen.append((param.method.getName(), len(param.args)))
    def inner(self, param):
        self.seen.append("inner")
    def outer(self, param):
        self.seen.append("outer")
    def record(self, param):
        self.seen.append((param.method.getName(), param.thisObject, param.getResult()))
    def on_app_event(self, event):
        self.seen.append(event.value)
'''
INFO = dict(account=3, dialog_id=-9007199254740993, topic_id=17, chat_mode=2)


class ChatLifecycleTests(HostCase):
    def setUp(self):
        super().setUp()
        self.operations(OP, "telegram.screen", "telegram.navigation.open", "telegram.peer")
        self.routes = {}
        perform = self.host.perform

        def dispatch(request):
            if request["operation"] != OP:
                return perform(request)
            owner, args = request["plugin_id"], request["arguments"]
            key = owner, args["method"]
            if args["callback"] is None:
                del self.routes[key]
            else:
                self.routes[key] = args["callback"]["$callback"]

        self.host.perform = dispatch

    def send(self, name, info=INFO, identity="chat-a", owner="sample", callback=None):
        return bridge.invoke_callback_json(json.dumps({"version": 1, "plugin_id": owner,
            "callback_id": callback or self.routes[owner, name], "arguments": [identity, info]}))

    def test_observer_snapshot_order_and_independent_app_events(self):
        scope = self.load(imports=IMPORTS, body=BODY)
        self.assertEqual(sum(r["operation"] == OP for r in self.host.requests), 4)
        bridge.emit_event_json(json.dumps(dict(version=1, plugin_id="sample", generation=scope.generation,
                                               name="app", arguments=["RESUME"])))
        for name in xposed.CHAT_EVENTS:
            self.send(name)
        seen = scope.instance.seen
        self.assertEqual(seen[:4], ["RESUME", ("onResume", 0), "inner", "outer"])
        chat = seen[4][1]
        self.assertEqual(seen[4:], [(name, chat, None) for name in xposed.CHAT_EVENTS])
        self.assertEqual((chat.getCurrentAccount(), chat.getDialogId(), chat.getThreadId(), chat.getTopicId(),
                          chat.getChatMode()), (3, -9007199254740993, 17, 17, 2))
        self.send("onPause", identity="chat-b")
        self.assertIsNot(chat, seen[-1][1])
        self.assertFalse(any(r["operation"] in ("telegram.screen", "client.call") for r in self.host.requests))
        with bridge.runtime.context(scope):
            self.assertEqual(chat.getClass().getName(), "org.telegram.ui.ChatActivity")
            self.assertEqual(scope.instance.first.getHookedMethod().getReturnType().getName(), "void")
            with self.assertRaises(bridge.UnsupportedAPI):
                chat.to_bridge()
            with self.assertRaises(bridge.UnsupportedAPI):
                xposed.fire(xposed.CHAT_EVENTS["onPause"], chat, []).setResult(None)

    def test_channel_comments_are_threads_but_not_forum_topics(self):
        scope = self.load(imports=IMPORTS, body=BODY)
        self.send("onPause", dict(INFO, topic_id=0, thread_id=9007199254740993))
        comments = scope.instance.seen[-1][1]
        self.assertEqual((comments.getThreadId(), comments.getTopicId(), comments.isThreadChat()),
                         (9007199254740993, 0, True))
        self.send("onPause", dict(INFO, topic_id=0))
        self.assertFalse(scope.instance.seen[-1][1].isThreadChat())
        self.assertEqual(comments.getThreadId(), 9007199254740993)
        for invalid in (dict(INFO, thread_id=17), dict(INFO, topic_id=0, thread_id=True),
                        dict(INFO, topic_id=0, thread_id=2 ** 63)):
            with self.assertRaises(bridge.ProtocolError):
                self.send("onPause", invalid)

    def test_interleaved_controllers_keep_emitting_account_and_receiver(self):
        imports = IMPORTS + 'from client_utils import get_hook_account\n'
        body = BODY.replace('param.getResult()', 'get_hook_account()')
        scope = self.load(imports=imports, body=body)
        self.send("onBecomeFullyVisible")
        self.send("onPause")
        self.send("onBecomeFullyVisible", dict(INFO, account=4), identity="chat-b")
        self.send("onBecomeFullyHidden")
        visible, pause, next_visible, hidden = scope.instance.seen
        self.assertEqual([event[2] for event in scope.instance.seen], [3, 3, 4, 3])
        self.assertIs(visible[1], pause[1])
        self.assertIs(visible[1], hidden[1])
        self.assertIsNot(visible[1], next_visible[1])
        self.assertEqual(next_visible[1].getCurrentAccount(), 4)

    def test_unhook_resubscribe_owner_and_generation(self):
        scope = self.load(imports=IMPORTS, body=BODY)
        other = self.load("other", imports=IMPORTS, body=BODY)
        old = self.routes["sample", "onResume"]
        self.assertTrue(old.startswith(scope.generation + ":"))
        with self.assertRaises(bridge.DeliveryExpired):
            self.send("onResume", owner="other", callback=old)
        with bridge.runtime.context(scope):
            scope.instance.first.unhook()
        self.send("onResume")
        self.assertEqual(scope.instance.seen, ["inner", "outer"])
        with bridge.runtime.context(scope):
            scope.instance.second.unhook()
            scope.instance.second.unhook()
            self.assertNotIn(("sample", "onResume"), self.routes)
            scope.instance.hook_method(scope.instance.first.getHookedMethod(), after=scope.instance.record)
        with self.assertRaises(bridge.DeliveryExpired):
            self.send("onResume", callback=old)
        stale = self.routes["sample", "onPause"]
        bridge.unload_plugin("sample")
        new = self.load(imports=IMPORTS, body=BODY)
        with self.assertRaises(bridge.DeliveryExpired):
            self.send("onPause", callback=stale)
        self.send("onPause", owner="other")
        self.assertEqual(len(other.instance.seen), 1)
        self.assertEqual(new.instance.seen, [])

    def test_bad_snapshot_does_not_enter_hooks(self):
        scope = self.load(imports=IMPORTS, body=BODY)
        for info in ({}, dict(INFO, account=True), dict(INFO, account=-1), dict(INFO, dialog_id=0),
                     dict(INFO, topic_id=2**31), dict(INFO, chat_mode=10), dict(INFO, unrelated=True)):
            with self.subTest(info=info), self.assertRaises(bridge.ProtocolError):
                self.send("onResume", info)
        self.assertEqual(scope.instance.seen, [])

    def test_only_resolved_observers_of_zero_argument_methods(self):
        self.assertEqual(self.blockers(IMPORTS, BODY), [])
        for body in (BODY.replace('"onResume")', '"onResume", "int")'),
                     BODY.replace('"onPause"', '"onFragmentDestroy"'),
                     BODY.replace('.ChatActivity', '.TopicsFragment'),
                     BODY.replace('self.seen.append("inner")', 'param.thisObject.getActionBar()'),
                     BODY.replace('self.seen.append("inner")', 'chat = param.thisObject\n        chat.getChatListView()'),
                     BODY.replace('self.seen.append("inner")', 'param.setThrowable(None)'),
                     BODY.replace('self.seen.append("inner")', 'param.args[0] = None'),
                     BODY.replace('self.seen.append("inner")', 'param.setResult(None)'),
                     BODY.replace('before=self.inner', 'before=self.unknown')):
            with self.subTest(body=body):
                self.assertTrue(any(x.startswith("hooks.java_method") for x in self.blockers(IMPORTS, body, "OPERATION")))
        self.operations(remove=[OP])
        self.assertEqual(sum(x.startswith(OP) for x in self.blockers(IMPORTS, BODY, "OPERATION")), 5)

    def test_chat_data_observer_and_method_replacement(self):
        observe = BODY.replace('self.seen.append("inner")', 'chat = param.thisObject\n        self.seen.append(chat.getDialogId())')
        self.assertEqual(self.blockers(IMPORTS, observe), [])
        imports = IMPORTS + 'class Replace(MethodReplacement):\n    def replace_hooked_method(self, param):\n        return None\n'
        body = BODY.replace('before=self.inner, after=self.outer', 'Replace()')
        self.assertTrue(any(x.startswith('hooks.java_method') for x in self.blockers(imports, body, 'OPERATION')))
        scope = self.load(imports=imports)
        with bridge.runtime.context(scope), self.assertRaises(bridge.UnsupportedAPI):
            scope.instance.hook_all_methods(bridge.runtime.jclass('org.telegram.ui.ChatActivity'), 'onPause', scope.module.Replace())
        self.assertFalse(self.routes)

    def test_subscription_failure_does_not_install_a_local_hook(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            chat = bridge.runtime.jclass("org.telegram.ui.ChatActivity")
            previous = self.host.perform
            self.host.perform = lambda request: (_ for _ in ()).throw(bridge.BridgeError("RESOURCE_LIMIT", "full"))
            try:
                with self.assertRaises(bridge.BridgeError):
                    scope.instance.hook_all_methods(chat, "onResume", after=lambda param: None)
            finally:
                self.host.perform = previous
            self.assertEqual(xposed.hook_count(xposed.CHAT_EVENTS["onResume"]), 0)
            self.assertFalse(scope.callbacks)

    def test_native_routes_are_real_callbacks(self):
        root = Path(__file__).resolve().parents[2]
        service = (root / 'Integration/AyuPluginService.swift').read_text(encoding='utf-8')
        provider = (root / 'Integration/AyuPluginChatLifecycle.swift').read_text(encoding='utf-8')
        chat = (root.parent / 'TelegramUI/Sources/ChatController.swift').read_text(encoding='utf-8')
        for method, phase in (("viewDidAppear", "appeared"), ("viewWillDisappear", "leaving"), ("viewDidDisappear", "disappeared")):
            body = chat.split('override public func ' + method + '(', 1)[1].split('\n    }', 1)[0]
            self.assertIn('self.pluginChatVisibility(.' + phase + ')', body)
        self.assertIn(OP, provider)
        self.assertIn('try context.callback(reference)', provider)
        self.assertIn('callback.id.hasPrefix(generation + ":")', provider)
        self.assertIn('callback.send(arguments, ifCurrent:', provider)
        self.assertIn('observers.send(methods: methods, generations: self.pythonGenerations, arguments: arguments)', service)
        self.assertIn('accounts.primary === self.context', chat)
