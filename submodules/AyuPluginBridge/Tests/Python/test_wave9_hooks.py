"""The ``call.start`` hook point: ``VoIPHelper.startCall`` hooks around a call to a user the person starts."""
from __future__ import annotations

import ast
import json
import re
import unittest
from pathlib import Path

from pymembers_fixtures import HostCase  # puts the SDK on the path
import _ayu_xposed
import ayu_bridge as bridge

VOIP = "org.telegram.ui.Components.voip.VoIPHelper"
LABEL = VOIP + ".startCall"
OPERATIONS = ("hooks.call_start", "client.call", "telegram.peer")
IMPORTS = ("from base_plugin import MethodHook, MethodReplacement\nfrom hook_utils import find_class\nfrom java.lang import Boolean\n"
           "from org.telegram.ui.Components.voip import VoIPHelper\nfrom org.telegram.tgnet import TLRPC\n"
           "from android.app import Activity\nfrom org.telegram.messenger import AccountInstance\n")
CONFIRM = ("class Confirm:\n"
           "    def before_hooked_method(self, param):\n"
           "        param.args[6] = True\n")
REFUSE = ("class Refuse(MethodReplacement):\n"
          "    def __init__(self, plugin):\n"
          "        self.plugin = plugin\n"
          "    def replace_hooked_method(self, param):\n"
          "        self.plugin.told.append('off')\n"
          "        return None\n")
METHOD = "VoIPHelper.getClass().getDeclaredMethod('startCall', TLRPC.User, Boolean.TYPE, Boolean.TYPE, Activity, TLRPC.UserFull, AccountInstance, Boolean.TYPE)"
HOOKING = ("    def on_plugin_load(self):\n"
           "        self.told = []\n"
           f"        self.kept = self.hook_method({METHOD}, {{}})\n")


def targets(callback, call):
    source = IMPORTS + callback + "class P(BasePlugin):\n    def on_plugin_load(self):\n        " + call + "\n"
    return _ayu_xposed.static_targets(ast.parse(source))


class CallStartPreflightTests(HostCase):
    def test_a_hook_on_the_reflected_overload_names_the_target(self):
        self.assertEqual(targets(CONFIRM, f"self.hook_method({METHOD}, Confirm())"), {"hook_method": [LABEL]})
        self.assertEqual(targets(REFUSE, f"self.hook_method({METHOD}, Refuse(self))"), {"hook_method": [LABEL]})
        self.assertEqual(_ayu_xposed.requirement(LABEL), (("hooks.call_start",),))
        target, = _ayu_xposed.mapped(VOIP, "startCall")
        self.assertEqual((len(target.parameters), target.parameters[0], target.parameters[6], target.result, target.contract.writable, target.contract.result),
                         (7, "org.telegram.tgnet.TLRPC$User", "boolean", "void", (6,), True))

    def test_a_callback_outside_the_contract_keeps_the_reserved_operation(self):
        writing = CONFIRM.replace("param.args[6] = True", "param.args[1] = True")
        self.assertEqual(targets(writing, f"self.hook_method({METHOD}, Confirm())"), {"hook_method": [LABEL + ": writes args[1]"]})

    def test_a_hook_on_every_overload_or_another_method_is_not_served(self):
        # Android's ``startCall`` for a group's voice chat has no point: all methods of the name cannot be hooked.
        for name in ("startCall", "showGroupCallAlert", "joinConference"):
            call = f"self.hook_all_methods(find_class('{VOIP}'), '{name}', Refuse(self))"
            self.assertEqual(targets(REFUSE, call), {"hook_all_methods": None}, name)

    def test_all_methods_of_a_name_android_lacks_register_nothing(self):
        # ``XposedBridge.hookAllMethods`` finds no ``VoIPHelper.joinGroupCall``: the SDK returns None and hooks nothing.
        missing = f"self.hook_all_methods(find_class('{VOIP}'), 'joinGroupCall', Refuse(self))"
        self.assertEqual(targets(REFUSE, missing), {"hook_all_methods": []})
        both = missing + f"\n        self.hook_all_methods(find_class('{VOIP}'), 'startCall', Refuse(self))"
        self.assertEqual(targets(REFUSE, both), {"hook_all_methods": None})
        self.assertEqual(self.blockers(IMPORTS + REFUSE, "    def on_plugin_load(self):\n        self.told = []\n"
                                       "        self.hook_all_methods(VoIPHelper, 'joinGroupCall', Refuse(self))\n", "OPERATION"), [])

    def test_preflight_reports_the_point_until_the_host_declares_it(self):
        self.operations(*OPERATIONS[1:])
        self.assertEqual(self.blockers(IMPORTS + CONFIRM, HOOKING.format("Confirm()"), "OPERATION"), [f"hooks.call_start (hook_method(): {LABEL})"])
        self.operations("hooks.call_start")
        self.assertEqual(self.blockers(IMPORTS + CONFIRM, HOOKING.format("Confirm()")), [])
        every = HOOKING.format("Refuse(self)") + "        self.hook_all_methods(VoIPHelper, 'startCall', Refuse(self))\n"
        self.assertEqual(self.blockers(IMPORTS + REFUSE, every, "OPERATION"), ["hooks.java_method (hook_all_methods())"])
        # The class is a name for hooks: a plugin cannot place a call through it.
        calling = "    def on_plugin_load(self):\n        VoIPHelper.startCall(None, False, False, None, None, None, True)\n"
        self.assertEqual(self.blockers(IMPORTS, calling, "MEMBER"), [LABEL])


class CallStartRouteTests(HostCase):
    def setUp(self):
        super().setUp()
        self.operations(*OPERATIONS)
        self.declare("org.telegram.messenger.ApplicationLoader", {"applicationContext": {"$handle": "context", "$class": "android.content.Context"}})
        self.declare("android.content.Context")
        self.declare("org.telegram.messenger.UserConfig")
        self.routes, self.peers = [], []
        perform = self.host.perform

        def routing(request):
            if request["operation"] == "hooks.call_start" and request["plugin_id"] in self.host.active:
                self.routes.append(request["arguments"])
                return None
            if request["operation"] == "client.call" and request["arguments"]["name"] == "get_user_config":
                return {"$handle": "config", "$class": "org.telegram.messenger.UserConfig"}
            if request["operation"] == "telegram.peer":
                self.peers.append(request["arguments"])
                return self.peer(request["arguments"])
            return perform(request)

        self.host.perform = routing

    @staticmethod
    def peer(arguments):
        from _ayu_javalib import telegram_tl
        if arguments["kind"] == "user" and arguments["id"] == 42:
            user = telegram_tl.TLRPC.TL_user()
            user.id, user.first_name, user.flags = 42, "Ann", 2
            return user.to_bridge()
        return None

    def ask(self, scope, confirmed, user=42, video=False):
        callback = self.routes[-1]["callback"]["$callback"]
        return json.loads(bridge.invoke_callback_json(json.dumps({
            "version": 1, "plugin_id": scope.plugin_id, "callback_id": callback, "arguments": [0, user, video, confirmed]})))

    def test_a_before_hook_confirms_the_call(self):
        seeing = CONFIRM.replace("        param.args[6] = True\n",
                                 "        SEEN.append([type(param.args[0]).__name__, param.args[0].first_name, param.args[1], param.args[2], param.args[4], len(param.args), param.args[6]])\n"
                                 "        param.args[6] = True\n")
        scope = self.load(imports=IMPORTS + "SEEN = []\n" + seeing, body=HOOKING.format("Confirm()"))
        self.assertEqual([route["priority"] for route in self.routes], [50])
        self.assertIsNotNone(scope.instance.kept)
        self.assertEqual(self.ask(scope, False, video=True), {"confirmed": True})
        self.assertEqual(scope.module.SEEN, [["TL_user", "Ann", True, False, None, 7, False]])
        self.assertEqual(self.ask(scope, True), {"confirmed": True})
        # A user the app cannot describe passes the hooks by.
        self.assertEqual(self.ask(scope, False, user=43), {"confirmed": False})
        self.assertEqual(len(scope.module.SEEN), 2)

    def test_a_replacement_skips_the_call(self):
        scope = self.load(imports=IMPORTS + REFUSE, body=HOOKING.format("Refuse(self)"))
        self.assertEqual(self.ask(scope, True), {"confirmed": None})
        self.assertEqual(scope.instance.told, ["off"])
        scope.instance.kept.unhook()
        self.assertEqual(self.ask(scope, False), {"confirmed": False})

    def test_all_methods_of_the_name_and_other_overloads_stay_reserved(self):
        scope = self.load(imports=IMPORTS + REFUSE, body="    def on_plugin_load(self):\n        self.told = []\n")
        with bridge.runtime.context(scope):
            self.assertIs(_ayu_xposed.hook_all_methods(scope.instance, scope.module.VoIPHelper, "startCall", scope.module.Refuse(scope.instance)), NotImplemented)
            helper = scope.module.VoIPHelper.getClass()
            for count in (6, 8):
                with self.assertRaises(Exception) as raised:
                    helper.getDeclaredMethod("startCall", *([scope.module.Boolean.TYPE] * count))
                self.assertEqual(type(raised.exception).__name__, "NoSuchMethodException")
            self.assertFalse(hasattr(scope.module.VoIPHelper, "startCall"))
            self.assertIsNone(scope.instance.hook_all_methods(scope.module.VoIPHelper, "joinGroupCall", scope.module.Refuse(scope.instance)))
        self.assertEqual(self.routes, [])


KEYBOARD = "org.telegram.messenger.BotInlineKeyboard"
COLOR = KEYBOARD + "$ButtonBot.getColor"
COLOR_OPERATION = "hooks.override.bot_button_color"
PLAIN_IMPORTS = "from org.telegram.messenger import BotInlineKeyboard\nimport base_plugin\n"
PLAIN = "def fn(param):\n    param.setResult(BotInlineKeyboard.BackgroundColor.NONE)\n"
PLAIN_HOOK = "self.kept = self.hook_method(BotInlineKeyboard.ButtonBot.getClass().getDeclaredMethod('getColor'), before=fn{})"
STYLED = ", before_filters=[base_plugin.HookFilter.Condition('this.button.style != null')]"


def color_targets(callback=PLAIN, filters=STYLED):
    source = PLAIN_IMPORTS + callback + "class P(BasePlugin):\n    def on_plugin_load(self):\n        " + PLAIN_HOOK.format(filters) + "\n"
    return _ayu_xposed.static_targets(ast.parse(source))["hook_method"]


class BotButtonColorTests(HostCase):
    def test_a_hook_that_answers_none_is_the_override_with_or_without_the_style_filter(self):
        self.assertEqual(color_targets(), [COLOR])
        self.assertEqual(color_targets(filters=""), [COLOR])
        self.assertEqual(_ayu_xposed.requirement(COLOR), ((COLOR_OPERATION,),))

    def test_another_colour_filter_or_callback_keeps_the_reserved_operation(self):
        self.assertEqual(color_targets(PLAIN.replace("NONE", "PRIMARY")), [COLOR + ": does more than set a constant"])
        self.assertEqual(color_targets(PLAIN.replace("BotInlineKeyboard.BackgroundColor.NONE", "None")), [COLOR + ": sets None where the point holds " + KEYBOARD + "$BackgroundColor.NONE"])
        for filters in (", before_filters=[base_plugin.HookFilter.Condition('this.button.text != null')]",
                        ", before_filters=[base_plugin.HookFilter.ArgumentIsNull(0)]", ", before_filters=FILTERS"):
            self.assertEqual(color_targets(filters=filters), [COLOR + ": filters its calls"], filters)
        reading = "def fn(param):\n    if param.thisObject.button.style is not None:\n        param.setResult(BotInlineKeyboard.BackgroundColor.NONE)\n"
        self.assertEqual(color_targets(reading), [COLOR + ": does more than set a constant"])

    def test_the_hook_sets_the_flag_once_and_drops_it_with_the_hook(self):
        self.operations(COLOR_OPERATION)
        flags = []
        perform = self.host.perform

        def flagged(request):
            if request["operation"] == COLOR_OPERATION:
                flags.append(request["arguments"])
                return None
            return perform(request)

        self.host.perform = flagged
        body = "    def on_plugin_load(self):\n        " + PLAIN_HOOK.format(STYLED) + "\n"
        self.assertEqual(self.blockers(PLAIN_IMPORTS + PLAIN, body), [])
        scope = self.load(imports=PLAIN_IMPORTS + PLAIN, body=body)
        self.assertEqual(flags, [{"enabled": True}])
        with bridge.runtime.context(scope):
            colors = scope.module.BotInlineKeyboard.BackgroundColor
            self.assertEqual([item.name() for item in colors.values()], ["NONE", "PRIMARY", "SUCCESS", "DANGER"])
            scope.instance.kept.unhook()
            self.assertEqual(flags, [{"enabled": True}, {"enabled": False}])
            # Another colour, or a filter that is not "the button has a style", is not this override.
            method = scope.module.BotInlineKeyboard.ButtonBot.getClass().getDeclaredMethod("getColor")
            with self.assertRaises(bridge.UnsupportedAPI):
                scope.instance.hook_method(method, before=lambda param: param.setResult(colors.PRIMARY))
            with self.assertRaises(bridge.UnsupportedAPI):
                scope.instance.hook_method(method, before=scope.module.fn,
                                           before_filters=[scope.module.base_plugin.HookFilter.Condition("this.button.text != null")])
        self.assertEqual(len(flags), 2)
        self.operations(remove=(COLOR_OPERATION,))
        self.assertEqual(self.blockers(PLAIN_IMPORTS + PLAIN, body, "OPERATION"), [f"{COLOR_OPERATION} (hook_method(): {COLOR})"])

    def test_the_app_reads_the_flag_where_a_bots_button_is_laid_out(self):
        root = Path(__file__).resolve().parents[2]
        backend = (root / "Integration/AyuPluginTelegramBackend.swift").read_text(encoding="utf-8")
        self.assertIn('case botButtonColor = "hooks.override.bot_button_color"', backend)
        adapter = (root.parent / "AyuPluginTelegramAdapter/Sources/AyuPluginTelegramAdapter.swift").read_text(encoding="utf-8")
        self.assertIn("public var disablesBotButtonColors: Bool { self.holds(.botButtonColor) }", adapter)
        self.assertIn("ayuPluginSetBotButtonColorsDisabled({ [weak self] in self?.disablesBotButtonColors ?? false })", adapter)
        binding = (root.parent / "TelegramUI/Sources/AyuPluginApplicationBinding.swift").read_text(encoding="utf-8")
        self.assertRegex(binding, r'setRoutedHookPoints\(\[[^\]]*"hooks\.override\.bot_button_color"')
        core = (root.parent / "TelegramCore/Sources/AyuPlugins/AyuPluginBotButtonColor.swift").read_text(encoding="utf-8")
        self.assertNotIn("import Postbox", core)
        self.assertIn("public func ayuPluginBotButtonColor(_ button: ReplyMarkupButton, isBotButton: Bool) -> ReplyMarkupButton.Style.Color?", core)
        # Every read of a message button's colour goes through it; the keyboard under the input field,
        # which Android colours without asking `getColor`, does not.
        buttons = (root.parent / "TelegramUI/Components/Chat/ChatMessageActionButtonsNode/Sources/ChatMessageActionButtonsNode.swift").read_text(encoding="utf-8")
        self.assertEqual(buttons.count("ayuPluginBotButtonColor(button, isBotButton: customInfo == nil)"), 4)
        self.assertNotIn("style?.color", buttons)
        keyboard = (root.parent / "TelegramUI/Components/Chat/ChatButtonKeyboardInputNode/Sources/ChatButtonKeyboardInputNode.swift").read_text(encoding="utf-8")
        self.assertIn("if let color = button.style?.color {", keyboard)
        self.assertNotIn("ayuPluginBotButtonColor", keyboard)


class CallStartWiringTests(unittest.TestCase):
    """The point is declared, routed and gated on every layer between the plugin and the call."""

    def test_the_host_routes_the_point_and_the_app_gates_the_call(self):
        root = Path(__file__).resolve().parents[2]
        bridge_source = (root / "Integration/AyuPluginTelegramBridge.swift").read_text(encoding="utf-8")
        self.assertIn('static let hooksCallStart = "hooks.call_start"', bridge_source)
        self.assertIn("return try self.preparePointHook(\\.callHook, owner: pluginID, arguments: arguments, context: context)", bridge_source)
        hooks = (root / "Integration/AyuPluginTelegramHooks.swift").read_text(encoding="utf-8")
        self.assertIn("public func interceptStartCall(account: Int64, userID: Int64, isVideo: Bool, confirmed: Bool, completion: @escaping @Sendable (Bool?) -> Void)", hooks)
        host = (root / "Sources/AyuPluginNativeHost.swift").read_text(encoding="utf-8")
        cases = host[host.index('case "client.call", "hooks.register"'):]
        self.assertIn('"hooks.call_start"', re.findall(r'"[^"]+"', cases[:cases.index("_ where")]))
        adapter = (root.parent / "AyuPluginTelegramAdapter/Sources/AyuPluginTelegramAdapter.swift").read_text(encoding="utf-8")
        self.assertIn('.union(["hooks.message_copy", "hooks.call_start"])', adapter)
        self.assertIn('guard let bridge = self.read({ $0.routedHookPoints.contains("hooks.call_start") ? $0.bridge : nil }), bridge.hasCallStartHooks,', adapter)
        binding = (root.parent / "TelegramUI/Sources/AyuPluginApplicationBinding.swift").read_text(encoding="utf-8")
        self.assertRegex(binding, r'setRoutedHookPoints\(\[[^\]]*"hooks\.call_start"')
        # The one place a call to a user starts: asked before the confirmation and again after it.
        context = (root.parent / "TelegramUI/Sources/AccountContext.swift").read_text(encoding="utf-8")
        gate = context[context.index("public func requestCall(peerId: EnginePeer.Id, isVideo: Bool, completion: @escaping () -> Void)"):]
        self.assertEqual(gate.count("AyuPluginTelegramAdapter.shared.applyCallStartHooks(account: account, peerId: peerId, isVideo: isVideo, confirmed: "), 2)
        self.assertIn("confirmed: !SGSimpleSettings.shared.confirmCalls)", gate)
        contract = (root / "Python/protocol-telegram.md").read_text(encoding="utf-8")
        self.assertIn("`hooks.call_start`", contract)


if __name__ == "__main__":
    unittest.main()
