"""The ``message.copy`` hook point: ``ChatActivity.getMessageContent`` hooks around the text the app copies."""
from __future__ import annotations

import ast
import json

from pymembers_fixtures import HostCase  # puts the SDK on the path
import _ayu_xposed
import ayu_bridge as bridge

CHAT = "org.telegram.ui.ChatActivity"
LABEL = CHAT + ".getMessageContent"
OPERATIONS = ("hooks.message_copy", "client.call", "telegram.screen", "telegram.navigation.open", "telegram.peer")
IMPORTS = "from datetime import datetime, timezone\nfrom base_plugin import MethodHook, MethodReplacement\nfrom hook_utils import find_class\n"
BODY = ("    def on_plugin_load(self):\n"
        "        self.seen = []\n")
STAMP = ("class Stamp(MethodHook):\n"
         "    def __init__(self, plugin):\n"
         "        self.plugin = plugin\n"
         "    def after_hooked_method(self, param):\n"
         "        try:\n"
         "            message = param.args[0]\n"
         "            result = param.getResult()\n"
         "            if result is None:\n"
         "                return\n"
         "            owner = getattr(message, 'messageOwner', None)\n"
         "            stamp = datetime.fromtimestamp(int(owner.date), timezone.utc).strftime('%d/%m/%Y %H:%M')\n"
         "            param.setResult(f'[{stamp}] {str(result)}')\n"
         "        except Exception as error:\n"
         "            self.plugin.log(f'failed: {error}')\n")
HOOKING = ("    def on_plugin_load(self):\n"
           f"        self.hook_all_methods(find_class('{CHAT}'), 'getMessageContent', Stamp(self))\n")


def targets(callback, hook="Stamp(self)"):
    source = (IMPORTS + callback + "class P(BasePlugin):\n    def on_plugin_load(self):\n"
              f"        self.hook_all_methods(find_class('{CHAT}'), 'getMessageContent', {hook})\n")
    return _ayu_xposed.static_targets(ast.parse(source))["hook_all_methods"]


class MessageCopyPreflightTests(HostCase):
    def test_a_callback_that_rewrites_the_result_names_the_target(self):
        self.assertEqual(targets(STAMP), [LABEL])
        self.assertEqual(_ayu_xposed.requirement(LABEL), (("hooks.message_copy",),))
        target, = _ayu_xposed.mapped(CHAT, "getMessageContent")
        self.assertEqual((target.parameters, target.result, target.contract.result, target.contract.writable),
                         (("org.telegram.messenger.MessageObject", "long", "boolean"), "java.lang.CharSequence", True, ()))
        replacing = "class Stamp(MethodReplacement):\n    def replace_hooked_method(self, param):\n        return 'x'\n"
        self.assertEqual(targets(replacing, "Stamp()"), [LABEL])

    def test_a_callback_that_writes_an_argument_or_throws_keeps_the_reserved_operation(self):
        writing = STAMP.replace("message = param.args[0]", "message = param.args[0]\n            param.args[2] = True")
        self.assertEqual(targets(writing), [LABEL + ": writes args[2]"])
        throwing = STAMP.replace("param.setResult(f'[{stamp}] {str(result)}')", "param.setThrowable(ValueError())")
        self.assertEqual(targets(throwing), [LABEL + ": sets a throwable"])

    def test_preflight_reports_the_point_until_the_host_declares_it(self):
        self.operations(*OPERATIONS[1:])
        self.assertEqual(self.blockers(IMPORTS + STAMP, HOOKING, "OPERATION"), [f"hooks.message_copy (hook_all_methods(): {LABEL})"])
        self.operations("hooks.message_copy")
        self.assertEqual(self.blockers(IMPORTS + STAMP, HOOKING), [])


class MessageCopyRouteTests(HostCase):
    def setUp(self):
        super().setUp()
        self.operations(*OPERATIONS)
        self.routes = []
        perform = self.host.perform

        def routing(request):
            if request["operation"] == "hooks.message_copy" and request["plugin_id"] in self.host.active:
                self.routes.append(request["arguments"])
                return None
            return perform(request)

        self.host.perform = routing

    @staticmethod
    def message(text="hello", media=False):
        from _ayu_javalib import telegram_tl
        message = telegram_tl.TLRPC.TL_message()
        message.id, message.date, message.message = 7, 1_700_000_000, text
        message.peer_id = telegram_tl.TLRPC.TL_peerUser()
        message.peer_id.user_id = 42
        if media:
            message.media = telegram_tl.TLRPC.TL_messageMediaPhoto()
            message.media.photo = telegram_tl.TLRPC.TL_photoEmpty()
            message.flags |= 512
        return message

    def ask(self, scope, text, message=None):
        callback = self.routes[-1]["callback"]["$callback"]
        return json.loads(bridge.invoke_callback_json(json.dumps({
            "version": 1, "plugin_id": scope.plugin_id, "callback_id": callback,
            "arguments": [0, (message or self.message(text)).to_bridge(), text]})))

    def test_an_after_hook_rewrites_the_text_the_app_copies(self):
        scope = self.load(imports=IMPORTS + STAMP, body=HOOKING)
        self.assertEqual([route["priority"] for route in self.routes], [50])
        self.assertEqual(self.ask(scope, "hello"), {"text": "[14/11/2023 22:13] hello"})

    def test_a_message_with_a_caption_is_copied_without_the_method_as_on_android(self):
        scope = self.load(imports=IMPORTS + STAMP, body=HOOKING)
        self.assertEqual(self.ask(scope, "under a photo", self.message("under a photo", media=True)), {"text": "under a photo"})

    def test_before_hooks_replacements_and_null_results(self):
        scope = self.load(imports=IMPORTS, body=BODY)
        plugin = scope.instance
        seen = []

        def before(param):
            seen.append((type(param.args[0]).__name__, param.args[1], param.args[2], param.getResult()))
            if str(param.args[0].messageOwner.message) == "secret":
                param.setResult("<hidden>")

        def after(param):
            seen.append(str(param.getResult()))
            if str(param.getResult()) == "drop":
                param.setResult(None)

        with bridge.runtime.context(scope):
            chat = scope.module.find_class(CHAT)
            unhooks = plugin.hook_all_methods(chat, "getMessageContent", before=before, after=after)
            method = unhooks[0].getHookedMethod()
            self.assertEqual((method.getName(), method.getParameterCount()), ("getMessageContent", 3))
        self.assertEqual(self.ask(scope, "plain"), {"text": "plain"})
        self.assertEqual(seen, [("MessageObject", 0, False, None), "plain"])
        self.assertEqual(self.ask(scope, "secret"), {"text": "<hidden>"})
        self.assertEqual(seen[-1], "<hidden>", "a before hook that set a result skipped the original")
        self.assertEqual(self.ask(scope, "drop"), {"text": "drop"}, "Android cannot copy a null result")
        with bridge.runtime.context(scope):
            plugin.unhook_method(unhooks[0])
        del seen[:]
        self.assertEqual(self.ask(scope, "secret"), {"text": "secret"})
        self.assertEqual(seen, [])

    def test_method_replacement_replaces_the_original_copy_method_result(self):
        replacement = ("class Replace(MethodReplacement):\n"
                       "    def replace_hooked_method(self, param):\n"
                       "        return 'replacement:' + str(param.args[0].messageOwner.message)\n")
        body = ("    def on_plugin_load(self):\n"
                f"        self.handle, = self.hook_all_methods(find_class('{CHAT}'), 'getMessageContent', Replace())\n")
        scope = self.load(imports=IMPORTS + replacement, body=body)

        self.assertEqual(self.ask(scope, "plain message"), {"text": "replacement:plain message"})
        with bridge.runtime.context(scope):
            scope.instance.handle.unhook()
        self.assertEqual(self.ask(scope, "plain message"), {"text": "plain message"})

    def test_a_direct_call_builds_androids_text_around_the_plugins_own_hooks(self):
        scope = self.load(imports=IMPORTS + STAMP, body=BODY)
        with bridge.runtime.context(scope):
            chat = scope.module.find_class(CHAT)
            item = scope.module.find_class("org.telegram.messenger.MessageObject")
            plain = chat.getMessageContent(item(0, self.message("hello")), 0, False)
            self.assertEqual((type(plain).__name__, str(plain)), ("SpannableStringBuilder", "hello"))
            self.assertEqual(str(chat.getMessageContent(item(0, self.message("caption", media=True)), 0, False)), "caption")
            with self.assertRaises(bridge.UnsupportedAPI):
                chat.getMessageContent(item(0, self.message("hello")), 0, True)
            scope.instance.hook_all_methods(chat, "getMessageContent", scope.module.Stamp(scope.instance))
            self.assertEqual(chat.getMessageContent(item(0, self.message("hello")), 0, False), "[14/11/2023 22:13] hello")

    def test_without_the_operation_the_hook_is_refused(self):
        self.operations(remove=("hooks.message_copy",))
        scope = self.load(imports=IMPORTS + STAMP, body=BODY)
        with bridge.runtime.context(scope), self.assertRaises(bridge.UnsupportedAPI):
            scope.instance.hook_all_methods(scope.module.find_class(CHAT), "getMessageContent", scope.module.Stamp(scope.instance))
        self.assertEqual(self.routes, [])


if __name__ == "__main__":
    import unittest
    unittest.main()
