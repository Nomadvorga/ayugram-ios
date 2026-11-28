"""The ``reaction.send`` hook point: ``SendMessagesHelper.sendReaction`` hooks around a reaction the user sets."""
from __future__ import annotations

import ast
import json

from pymembers_fixtures import HostCase  # puts the SDK on the path
import _ayu_operations
import _ayu_xposed
import ayu_bridge as bridge

HELPER = "org.telegram.messenger.SendMessagesHelper"
REACTION = "org.telegram.ui.Components.Reactions.ReactionsLayoutInBubble$VisibleReaction"
LABEL = HELPER + ".sendReaction"
OPERATIONS = ("hooks.reaction_send", "telegram.send_message", "telegram.request", "telegram.action.process_updates",
              "telegram.peer", "telegram.screen", "telegram.navigation.open")
IMPORTS = "from base_plugin import MethodHook\nfrom hook_utils import find_class\n"
BODY = ("    def on_plugin_load(self):\n"
        "        self.seen = []\n"
        "    def note(self, then=None):\n"
        "        def callback(param):\n"
        "            self.seen.append(list(param.args))\n"
        "            if then is not None:\n"
        "                then(param)\n"
        "        return callback\n")
HOOK = ("class Big(MethodHook):\n"
        "    def before_hooked_method(self, param):\n"
        "        args = param.args\n"
        "        if len(args) >= 5 and args[2] is not None:\n"
        "            args[3] = True\n")


def targets(callback, hook="Big()", extra=""):
    source = (IMPORTS + callback + extra + "class P(BasePlugin):\n    def on_plugin_load(self):\n"
              f"        self.hook_all_methods(find_class('{HELPER}'), 'sendReaction', {hook})\n")
    return _ayu_xposed.static_targets(ast.parse(source))["hook_all_methods"]


class ReactionSendPreflightTests(HostCase):
    def test_a_callback_that_rewrites_big_names_the_target_and_needs_its_operation(self):
        self.assertEqual(targets(HOOK), [LABEL])
        self.assertEqual(_ayu_xposed.requirement(LABEL), (("hooks.reaction_send",),))
        target, = _ayu_xposed.mapped(HELPER, "sendReaction")
        self.assertEqual((len(target.parameters), target.parameters[2], target.contract.writable), (7, REACTION, (3,)))

    def test_a_callback_outside_the_contract_keeps_the_reserved_operation(self):
        cases = {
            "sets a result": "class Big(MethodHook):\n    def before_hooked_method(self, param):\n        param.setResult(None)\n",
            "writes args[0]": "class Big(MethodHook):\n    def before_hooked_method(self, param):\n        param.args[0] = None\n",
            "writes args[?]": "class Big(MethodHook):\n    def before_hooked_method(self, param):\n        param.args[self.at] = True\n",
            "passes its param on": "class Big(MethodHook):\n    def before_hooked_method(self, param):\n        self.other(param)\n",
            "passes the arguments on": "class Big(MethodHook):\n    def before_hooked_method(self, param):\n        self.other(param.args)\n",
            "replaces the method": "class Big(MethodReplacement):\n    def replace_hooked_method(self, param):\n        return None\n",
            "a callback inspection cannot read": "class Base(MethodHook):\n    pass\nclass Big(Base):\n    pass\n",
        }
        for reason, callback in cases.items():
            with self.subTest(reason):
                found = targets(callback)
                self.assertEqual(found, [f"{LABEL}: {reason}"])
                self.assertEqual(_ayu_xposed.requirement(found[0]), (("hooks.java_method",),))

    def test_before_and_after_callables_are_read_like_a_hook_object(self):
        plain = "def big(param):\n    param.args[3] = True\n"
        self.assertEqual(targets(plain, hook="before=big"), [LABEL])
        self.assertEqual(targets("", hook="after=lambda param: param.args.__setitem__(3, True)"), [LABEL + ": passes the arguments on"])
        self.assertEqual(targets("", hook="before=self.unknown"), [LABEL + ": a callback inspection cannot read"])

    def test_preflight_reports_the_point_or_the_reserved_operation(self):
        self.operations(*OPERATIONS[1:])
        body = ("    def on_plugin_load(self):\n"
                f"        self.hook_all_methods(find_class('{HELPER}'), 'sendReaction', Big())\n")
        self.assertEqual(self.blockers(IMPORTS + HOOK, body, "OPERATION"), [f"hooks.reaction_send (hook_all_methods(): {LABEL})"])
        self.operations("hooks.reaction_send")
        self.assertEqual(self.blockers(IMPORTS + HOOK, body), [])
        cancelling = HOOK.replace("args[3] = True", "param.setResult(None)")
        self.assertEqual(self.blockers(IMPORTS + cancelling, body, "OPERATION"),
                         [f"hooks.java_method (hook_all_methods(): {LABEL}: sets a result)"])


class ReactionSendRouteTests(HostCase):
    def setUp(self):
        super().setUp()
        self.operations(*OPERATIONS)
        self.routes = []
        perform = self.host.perform

        def routing(request):
            if request["operation"] == "hooks.reaction_send" and request["plugin_id"] in self.host.active:
                self.routes.append(request["arguments"])
                return None
            if request["operation"] == "telegram.screen":
                return None  # no screen the bridge can describe
            return perform(request)

        self.host.perform = routing

    def message(self):
        from _ayu_javalib import telegram_tl
        message = telegram_tl.TLRPC.TL_message()
        message.id, message.date, message.message = 7, 1_700_000_000, "hello"
        message.peer_id = telegram_tl.TLRPC.TL_peerUser()
        message.peer_id.user_id = 42
        return message.to_bridge()

    def ask(self, scope, reactions, added, big, recent=True):
        callback = self.routes[-1]["callback"]["$callback"]
        return json.loads(bridge.invoke_callback_json(json.dumps({
            "version": 1, "plugin_id": scope.plugin_id, "callback_id": callback,
            "arguments": [0, self.message(), reactions, added, big, recent]})))

    def hooked(self, then=None, **options):
        scope = self.load(imports=IMPORTS, body=BODY)
        with bridge.runtime.context(scope):
            unhooks = scope.instance.hook_all_methods(scope.module.find_class(HELPER), "sendReaction",
                                                      before=scope.instance.note(then), **options)
        return scope, unhooks

    def test_the_hook_registers_one_dispatcher_at_its_priority(self):
        scope, unhooks = self.hooked(priority=70)
        self.assertEqual((len(unhooks), [route["priority"] for route in self.routes]), (1, [70]))
        with bridge.runtime.context(scope):
            method = unhooks[0].getHookedMethod()
            self.assertEqual((method.getName(), method.getParameterCount()), ("sendReaction", 7))

    def test_the_callback_sees_androids_arguments_and_its_big_flag_is_the_answer(self):
        def force(param):
            if param.args[2] is not None:
                param.args[3] = True

        scope, _ = self.hooked(force)
        self.assertEqual(self.ask(scope, [{"emoticon": "\U0001f44d"}, {"document_id": 5}], {"emoticon": "\U0001f44d"}, False), {"big": True})
        self.assertEqual(self.ask(scope, [{"star": True}], None, False), {"big": False})
        message, chosen, added, big, recent, fragment, applied = scope.instance.seen[0]
        with bridge.runtime.context(scope):
            self.assertEqual((type(message).__name__, message.getId(), message.getDialogId(), message.messageOwner.date),
                             ("MessageObject", 7, 42, 1_700_000_000))
            self.assertEqual([(item.emojicon, item.documentId, item.isStar) for item in chosen],
                             [("\U0001f44d", 0, False), (None, 5, False)])
            self.assertTrue(added.equals(chosen.get(0)))
            self.assertEqual((added.hashCode(), added.toTLReaction().emoticon), (chosen.get(0).hashCode(), "\U0001f44d"))
            self.assertIsNone(applied.run())
        self.assertEqual((big, recent, fragment), (False, True, None))
        self.assertEqual(scope.instance.seen[1][1].size(), 1)
        self.assertTrue(scope.instance.seen[1][1].get(0).isStar)

    def test_a_skipped_call_leaves_the_flag(self):
        scope, _ = self.hooked(lambda param: param.setResult(None))
        self.assertEqual(self.ask(scope, [{"emoticon": "a"}], {"emoticon": "a"}, False), {"big": False})

    def test_a_value_that_is_no_boolean_leaves_the_flag(self):
        scope, _ = self.hooked(lambda param: param.args.__setitem__(3, "yes"))
        self.assertEqual(self.ask(scope, [{"emoticon": "a"}], {"emoticon": "a"}, True), {"big": True})

    def test_an_unhooked_plugin_answers_without_building_the_arguments(self):
        scope, unhooks = self.hooked()
        with bridge.runtime.context(scope):
            scope.instance.unhook_method(unhooks[0])
        self.assertEqual(self.ask(scope, [{"bad": 1}], None, True), {"big": True})
        self.assertEqual(scope.instance.seen, [])

    def test_without_the_operation_the_hook_is_refused(self):
        self.operations(remove=("hooks.reaction_send",))
        scope = self.load(imports=IMPORTS, body=BODY)
        with bridge.runtime.context(scope), self.assertRaises(bridge.UnsupportedAPI):
            scope.instance.hook_all_methods(scope.module.find_class(HELPER), "sendReaction", before=scope.instance.note())
        self.assertEqual(self.routes, [])

    def test_a_direct_call_sends_androids_request_after_the_plugins_own_hooks(self):
        from _ayu_javalib import telegram_tl
        self.assertEqual(_ayu_operations.METHODS["sendReaction"], (("telegram.request", "telegram.action.process_updates"),))
        sent = []
        scope, _ = self.hooked(lambda param: param.args.__setitem__(3, True))
        with bridge.runtime.context(scope):
            import client_utils
            self.addCleanup(setattr, client_utils, "send_request", client_utils.send_request)
            client_utils.send_request = lambda request, done, account=None: sent.append((request, account))
            helper = client_utils.get_send_messages_helper(0)
            controller = type(client_utils.get_messages_controller(0))
            self.addCleanup(setattr, controller, "getInputPeer", controller.getInputPeer)
            controller.getInputPeer = lambda self, value: ("peer", value)
            reaction = scope.module.find_class(REACTION)
            message = scope.module.find_class("org.telegram.messenger.MessageObject")(
                0, telegram_tl.from_bridge(self.message(), telegram_tl.TLRPC.Message))
            chosen = telegram_tl._array_list([reaction.fromEmojicon("a"), reaction.fromCustomEmoji(9), reaction.asStar()])
            helper.sendReaction(message, chosen, chosen.get(0), False, True, None, None)
            self.assertEqual(sent, [])  # Android returns at once without a fragment
            helper.sendReaction(message, chosen, chosen.get(0), False, True, object(), None)
        (request, account), = sent
        self.assertEqual((type(request).__name__, account, request.msg_id, request.flags, request.big, request.add_to_recent),
                         ("TL_messages_sendReaction", 0, 7, 3, True, True))
        self.assertEqual([type(item).__name__ for item in request.reaction], ["TL_reactionEmoji", "TL_reactionCustomEmoji"])
        self.assertEqual(request.peer, ("peer", 42))
        self.assertEqual(len(scope.instance.seen), 2)


class VisibleReactionTests(HostCase):
    def test_the_conversions_are_androids(self):
        scope = self.load(imports=IMPORTS, body=BODY)
        with bridge.runtime.context(scope):
            reaction = scope.module.find_class(REACTION)
            outer = scope.module.find_class(REACTION.partition("$")[0])
            self.assertIs(outer.VisibleReaction, reaction)
            with self.assertRaises(bridge.UnsupportedAPI):
                outer()
            custom = reaction.fromEmojicon("animated_77")
            self.assertEqual((custom.documentId, custom.hash, custom.emojicon), (77, 77, None))
            self.assertEqual(custom.toTLReaction().document_id, 77)
            plain = reaction.fromEmojicon("animated_x")
            self.assertEqual((plain.emojicon, plain.documentId), ("animated_x", 0))
            self.assertEqual(reaction.fromEmojicon(None).emojicon, "")
            self.assertTrue(reaction.fromCustomEmoji(77).equals(custom))
            self.assertEqual(reaction.fromCustomEmoji(77).hashCode(), custom.hashCode())
            self.assertFalse(custom.equals(plain))
            self.assertEqual(reaction.fromEmojicon("ab").hashCode(), 31 * (31 + 3105) + 0)
            self.assertEqual(reaction.fromEmojicon("ab").hash, 3105)
            star = reaction.asStar()
            self.assertEqual((star.isStar, type(star.toTLReaction()).__name__), (True, "TL_reactionPaid"))
            self.assertTrue(reaction.fromTL(custom.toTLReaction()).isSame(custom.toTLReaction()))
            self.assertEqual(reaction.fromTL(plain.toTLReaction()).toString(), "animated_x")
            with self.assertRaises(bridge.UnsupportedAPI):
                custom.toString()


if __name__ == "__main__":
    import unittest
    unittest.main()
