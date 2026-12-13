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
GROUP_METHOD = ("VoIPHelper.getClass().getDeclaredMethod('startCall', TLRPC.Chat, TLRPC.InputPeer, String, Boolean.TYPE, Activity, "
                "BaseFragment, AccountInstance)")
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
        overloads = _ayu_xposed.mapped(VOIP, "startCall")
        self.assertEqual([len(item.parameters) for item in overloads], [6, 7, 7, 8])
        target = _ayu_xposed.CALL_START
        self.assertEqual((len(target.parameters), target.parameters[0], target.parameters[6], target.result, target.contract.writable, target.contract.result),
                         (7, "org.telegram.tgnet.TLRPC$User", "boolean", "void", (6,), True))

    def test_a_callback_outside_the_contract_keeps_the_reserved_operation(self):
        writing = CONFIRM.replace("param.args[6] = True", "param.args[1] = True")
        self.assertEqual(targets(writing, f"self.hook_method({METHOD}, Confirm())"), {"hook_method": [LABEL + ": writes args[1]"]})

    def test_a_hook_on_every_overload_answers_to_every_contract(self):
        for name in ("startCall", "showGroupCallAlert"):
            call = f"self.hook_all_methods(find_class('{VOIP}'), '{name}', Refuse(self))"
            self.assertEqual(targets(REFUSE, call), {"hook_all_methods": [VOIP + "." + name]}, name)
        call = f"self.hook_all_methods(find_class('{VOIP}'), 'joinConference', Refuse(self))"
        self.assertEqual(targets(REFUSE, call), {"hook_all_methods": None})
        # ``args[6]`` is ``confirmed`` in one overload only: a callback on all of them would write an account.
        call = f"self.hook_all_methods(find_class('{VOIP}'), 'startCall', Confirm())"
        self.assertEqual(targets(CONFIRM, call), {"hook_all_methods": [LABEL + ": writes args[6]"]})

    def test_a_reflected_overload_is_told_apart_by_its_parameter_types(self):
        self.assertEqual(targets(CONFIRM, f"self.hook_method({GROUP_METHOD}, Confirm())"), {"hook_method": [LABEL + ": writes args[6]"]})
        self.assertEqual(targets(REFUSE, f"self.hook_method({GROUP_METHOD}, Refuse(self))"), {"hook_method": [LABEL]})
        # Types inspection cannot place leave every overload of that length possible.
        unknown = "VoIPHelper.getClass().getDeclaredMethod('startCall', *types)"
        self.assertEqual(targets(CONFIRM, f"self.hook_method({unknown}, Confirm())"), {"hook_method": [LABEL + ": writes args[6]"]})

    def test_all_methods_of_a_name_android_lacks_register_nothing(self):
        # ``XposedBridge.hookAllMethods`` finds no ``VoIPHelper.joinGroupCall``: the SDK returns None and hooks nothing.
        missing = f"self.hook_all_methods(find_class('{VOIP}'), 'joinGroupCall', Refuse(self))"
        self.assertEqual(targets(REFUSE, missing), {"hook_all_methods": []})
        both = missing + f"\n        self.hook_all_methods(find_class('{VOIP}'), 'startCall', Refuse(self))"
        self.assertEqual(targets(REFUSE, both), {"hook_all_methods": [LABEL]})
        self.assertEqual(self.blockers(IMPORTS + REFUSE, "    def on_plugin_load(self):\n        self.told = []\n"
                                       "        self.hook_all_methods(VoIPHelper, 'joinGroupCall', Refuse(self))\n", "OPERATION"), [])

    def test_preflight_reports_the_point_until_the_host_declares_it(self):
        self.operations(*OPERATIONS[1:])
        self.assertEqual(self.blockers(IMPORTS + CONFIRM, HOOKING.format("Confirm()"), "OPERATION"), [f"hooks.call_start (hook_method(): {LABEL})"])
        self.operations("hooks.call_start")
        self.assertEqual(self.blockers(IMPORTS + CONFIRM, HOOKING.format("Confirm()")), [])
        every = HOOKING.format("Refuse(self)") + "        self.hook_all_methods(VoIPHelper, 'startCall', Refuse(self))\n"
        self.assertEqual(self.blockers(IMPORTS + REFUSE, every, "OPERATION"), [])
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
        if arguments["kind"] == "chat" and arguments["id"] == 77:
            chat = telegram_tl.TLRPC.TL_chat()
            chat.id, chat.title, chat.photo = 77, "Team", telegram_tl.TLRPC.TL_chatPhotoEmpty()
            return chat.to_bridge()
        return None

    def ask(self, scope, confirmed, user=42, video=False, stage="entry", invite=None):
        callback = self.routes[-1]["callback"]["$callback"]
        arguments = [0, user, video, confirmed, stage] + ([invite] if stage in _ayu_xposed.GROUP_STAGES else [])
        return json.loads(bridge.invoke_callback_json(json.dumps({
            "version": 1, "plugin_id": scope.plugin_id, "callback_id": callback, "arguments": arguments})))

    def ask_group(self, scope, stage, chat=77, invite=None):
        return self.ask(scope, True, user=chat, stage=stage, invite=invite)

    def test_a_before_hook_confirms_the_call(self):
        seeing = CONFIRM.replace("        param.args[6] = True\n",
                                 "        SEEN.append([type(param.args[0]).__name__, param.args[0].first_name, param.args[1], param.args[2], param.args[4], len(param.args), param.args[6]])\n"
                                 "        param.args[6] = True\n")
        scope = self.load(imports=IMPORTS + "SEEN = []\n" + seeing, body=HOOKING.format("Confirm()"))
        self.assertEqual([route["priority"] for route in self.routes], [50])
        self.assertIsNotNone(scope.instance.kept)
        self.assertEqual(self.ask(scope, False, video=True), {"confirmed": True})
        self.assertEqual(scope.module.SEEN, [["TL_user", "Ann", True, False, None, 7, False]])
        self.assertEqual(self.ask(scope, True, stage="confirmed"), {"confirmed": True})
        # The overload for a voice chat has as many parameters and is another method: its calls are not this hook's.
        for stage in _ayu_xposed.GROUP_STAGES:
            self.assertEqual(self.ask_group(scope, stage), {"confirmed": True})
        # A user the app cannot describe passes the hooks by.
        self.assertEqual(self.ask(scope, False, user=43), {"confirmed": False})
        self.assertEqual(len(scope.module.SEEN), 2)

    def test_a_replacement_skips_the_call(self):
        scope = self.load(imports=IMPORTS + REFUSE, body=HOOKING.format("Refuse(self)"))
        self.assertEqual(self.ask(scope, True), {"confirmed": None})
        self.assertEqual(scope.instance.told, ["off"])
        scope.instance.kept.unhook()
        self.assertEqual(self.ask(scope, False), {"confirmed": False})

    def test_a_method_is_found_by_its_parameter_types_only(self):
        scope = self.load(imports=IMPORTS + REFUSE, body="    def on_plugin_load(self):\n        self.told = []\n")
        with bridge.runtime.context(scope):
            helper = scope.module.VoIPHelper.getClass()
            for count in (6, 7, 8):
                with self.assertRaises(Exception) as raised:
                    helper.getDeclaredMethod("startCall", *([scope.module.Boolean.TYPE] * count))
                self.assertEqual(type(raised.exception).__name__, "NoSuchMethodException")
            for target in _ayu_xposed.mapped(VOIP, "startCall") + _ayu_xposed.mapped(VOIP, "showGroupCallAlert"):
                self.assertEqual(_ayu_xposed._reflected(_ayu_xposed.method_of(target)), (target,))
            self.assertFalse(hasattr(scope.module.VoIPHelper, "startCall"))
            self.assertIsNone(scope.instance.hook_all_methods(scope.module.VoIPHelper, "joinGroupCall", scope.module.Refuse(scope.instance)))
        self.assertEqual(self.routes, [])

    WATCH = ("SEEN = []\n"
             "def watch(param):\n"
             "    SEEN.append([param.method.getName(), len(param.args)] + [item if item is None or type(item) in (bool, str) else type(item).__name__ for item in param.args[:5]])\n")
    ALL = ("    def on_plugin_load(self):\n"
           "        self.told = []\n"
           "        self.hooks = [self.hook_all_methods(VoIPHelper, name, {}) for name in ('startCall', 'showGroupCallAlert', 'joinGroupCall')]\n")

    def test_hooks_on_all_methods_see_a_voice_chat_as_android_enters_it(self):
        scope = self.load(imports=IMPORTS + self.WATCH, body=self.ALL.replace("{})", "before=watch)"))
        self.assertEqual([None if item is None else len(item) for item in scope.instance.hooks], [4, 1, None])
        self.assertEqual(self.ask_group(scope, "join", invite="hash"), {"confirmed": True})
        self.assertEqual(scope.module.SEEN, [["startCall", 7, "TL_chat", None, "hash", False, "RemoteObject"],
                                             ["startCall", 8, "TL_chat", None, "hash", False, None]])
        del scope.module.SEEN[:]
        self.assertEqual(self.ask_group(scope, "recreate"), {"confirmed": True})
        self.assertEqual(scope.module.SEEN, [["showGroupCallAlert", 5, None, "TL_chat", None, True, "AccountInstance"],
                                             ["startCall", 7, "TL_chat", None, None, True, "RemoteObject"],
                                             ["startCall", 8, "TL_chat", None, None, True, None]])
        del scope.module.SEEN[:]
        # A call to a user enters through the overload without ``confirmed``; the confirmed call does not.
        self.assertEqual(self.ask(scope, False), {"confirmed": False})
        self.assertEqual(self.ask(scope, True, stage="confirmed"), {"confirmed": True})
        self.assertEqual([item[:2] for item in scope.module.SEEN], [["startCall", 6], ["startCall", 7], ["startCall", 7]])
        # A chat the app cannot describe passes the hooks by.
        self.assertEqual(self.ask_group(scope, "join", chat=78), {"confirmed": True})
        self.assertEqual(len(scope.module.SEEN), 3)

    def test_a_replacement_on_all_methods_skips_every_call(self):
        # The class as a plugin finds it by name, the three names no_calls hooks.
        found = self.ALL.replace("VoIPHelper, name", f"find_class('{VOIP}'), name")
        scope = self.load(imports=IMPORTS + REFUSE, body=found.replace("{})", "Refuse(self))"))
        self.assertEqual([None if item is None else len(item) for item in scope.instance.hooks], [4, 1, None])
        for stage in _ayu_xposed.GROUP_STAGES:
            self.assertEqual(self.ask_group(scope, stage), {"confirmed": None}, stage)
        self.assertEqual(self.ask(scope, False), {"confirmed": None})
        self.assertEqual(self.ask(scope, True, stage="confirmed"), {"confirmed": None})
        # The first method Android enters is replaced and calls no other: one bulletin per attempt.
        self.assertEqual(scope.instance.told, ["off"] * 5)
        with self.assertRaises(Exception):
            self.ask(scope, True, stage="later")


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
        self.assertIn("public func interceptStartCall(account: Int64, userID: Int64, isVideo: Bool, confirmed: Bool, isEntry: Bool = true, completion: @escaping @Sendable (Bool?) -> Void)", hooks)
        self.assertIn("public func interceptStartGroupCall(account: Int64, chatID: Int64, start: AyuPluginTelegramGroupCallStart, invite: String?, completion: @escaping @Sendable (Bool) -> Void)", hooks)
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
        self.assertIn("confirmed: !SGSimpleSettings.shared.confirmCalls, isEntry: true)", gate)
        self.assertIn("confirmed: true, isEntry: false)", gate)
        contract = (root / "Python/protocol-telegram.md").read_text(encoding="utf-8")
        self.assertIn("`hooks.call_start`", contract)

    def test_every_place_a_voice_chat_starts_asks_the_gate_first(self):
        root = Path(__file__).resolve().parents[3]
        adapter = (root / "AyuPluginTelegramAdapter/Sources/AyuPluginTelegramAdapter.swift").read_text(encoding="utf-8")
        self.assertIn("ayuPluginSetGroupCallStartHook(AyuPluginGroupCallStartHook(isActive: { bridge.hasCallStartHooks }", adapter)
        self.assertIn("self.installGroupCallStartHook(bridge)", adapter)
        context = (root / "TelegramUI/Sources/AccountContext.swift").read_text(encoding="utf-8")
        # Every join and every schedule goes through these two methods: nothing else calls the call manager for them.
        self.assertEqual(len(re.findall(r"callManager\?\.joinGroupCall\(", context)), 3)
        self.assertEqual(context.count("callManager?.scheduleGroupCall("), 1)
        join = context[context.index("public func joinGroupCall(peerId: EnginePeer.Id, invite: String?"):]
        self.assertIn("ayuPluginGateGroupCallStart(account: self.account, peerId: peerId, start: AyuPluginGroupCallStart.join, invite: invite)", join[:400])
        schedule = context[context.index("public func scheduleGroupCall(peerId: EnginePeer.Id, parentController: ViewController)"):]
        self.assertIn("ayuPluginGateGroupCallStart(account: self.account, peerId: peerId, start: AyuPluginGroupCallStart.create)", schedule[:400])
        sites = {"TelegramUI/Sources/ChatController.swift": "recreate",
                 "TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoScreenCallActions.swift": "create",
                 "PeerInfoUI/CreateExternalMediaStreamScreen/Sources/CreateExternalMediaStreamScreen.swift": "create"}
        for path, start in sites.items():
            source = (root / path).read_text(encoding="utf-8")
            # One creation per file, after the gate and after nothing the person could see.
            self.assertEqual(source.count("engine.calls.createGroupCall(peerId:"), 1, path)
            gate = source.index("ayuPluginGateGroupCallStart(account: self.context.account, ")
            self.assertIn("start: AyuPluginGroupCallStart." + start + ")", source[gate:gate + 200], path)
            if start == "recreate":
                self.assertLess(gate, source.index("OverlayStatusController", gate), path)
                self.assertLess(source.index("OverlayStatusController", gate), source.index("engine.calls.createGroupCall(peerId:"), path)
            else:
                self.assertIn("startCall(true)", source[gate:gate + 260], path)
                self.assertEqual(source.count("startCall(true)"), 1, path)
        callers = [path.relative_to(root).as_posix() for path in root.rglob("*.swift")
                   if "engine.calls.createGroupCall(peerId:" in path.read_text(encoding="utf-8", errors="ignore")]
        self.assertEqual(sorted(callers), sorted(list(sites) + ["TelegramCallsUI/Sources/PresentationGroupCall.swift"]))


DOWNLOADS = "org.telegram.messenger.DownloadController.hasUnviewedDownloads"
DOWNLOADS_OPERATION = "hooks.override.unviewed_downloads"
SHOWN_IMPORTS = "from java import jclass\n"
SHOWN = "class Shown:\n    def before_hooked_method(self, param):\n        param.setResult(True)\n"
SHOWN_BODY = ("    def on_plugin_load(self):\n"
              "        clazz = jclass('org.telegram.messenger.DownloadController')\n"
              "        self.kept = self.hook_method(clazz.getClass().getDeclaredMethod('hasUnviewedDownloads'), Shown())\n")


class UnviewedDownloadsTests(HostCase):
    def targets(self, callback=SHOWN):
        source = SHOWN_IMPORTS + callback + "class P(BasePlugin):\n" + SHOWN_BODY
        return _ayu_xposed.static_targets(ast.parse(source))["hook_method"]

    def test_a_hook_that_answers_true_is_the_override(self):
        self.assertEqual(self.targets(), [DOWNLOADS])
        self.assertEqual(_ayu_xposed.requirement(DOWNLOADS), ((DOWNLOADS_OPERATION,),))
        self.assertEqual(self.targets(SHOWN.replace("True", "False")), [DOWNLOADS + ": sets False where the point holds True"])
        reading = SHOWN.replace("        param.setResult(True)", "        if param.thisObject is not None:\n            param.setResult(True)")
        self.assertEqual(self.targets(reading), [DOWNLOADS + ": does more than set a constant"])

    def test_the_hook_sets_the_flag_once_and_drops_it_with_the_hook(self):
        self.operations(DOWNLOADS_OPERATION)
        flags = []
        perform = self.host.perform

        def flagged(request):
            if request["operation"] == DOWNLOADS_OPERATION:
                flags.append(request["arguments"])
                return None
            return perform(request)

        self.host.perform = flagged
        self.assertEqual(self.blockers(SHOWN_IMPORTS + SHOWN, SHOWN_BODY), [])
        scope = self.load(imports=SHOWN_IMPORTS + SHOWN, body=SHOWN_BODY)
        self.assertEqual(flags, [{"enabled": True}])
        with bridge.runtime.context(scope):
            scope.instance.kept.unhook()
            self.assertEqual(flags, [{"enabled": True}, {"enabled": False}])
            controller = scope.module.jclass("org.telegram.messenger.DownloadController")
            with self.assertRaises(bridge.UnsupportedAPI):
                scope.instance.hook_method(controller.getClass().getDeclaredMethod("hasUnviewedDownloads"), before=lambda param: param.setResult(False))
            # The class is a name for the hook: it has no other method and no instances.
            with self.assertRaises(Exception) as raised:
                controller.getClass().getDeclaredMethod("loadDownloadingFiles")
            self.assertEqual(type(raised.exception).__name__, "NoSuchMethodException")
        self.operations(remove=(DOWNLOADS_OPERATION,))
        self.assertEqual(self.blockers(SHOWN_IMPORTS + SHOWN, SHOWN_BODY, "OPERATION"), [f"{DOWNLOADS_OPERATION} (hook_method(): {DOWNLOADS})"])

    def test_the_chat_list_reads_the_flag_where_it_decides_on_the_button(self):
        root = Path(__file__).resolve().parents[3]
        backend = (root / "AyuPluginBridge/Integration/AyuPluginTelegramBackend.swift").read_text(encoding="utf-8")
        self.assertIn('case unviewedDownloads = "hooks.override.unviewed_downloads"', backend)
        adapter = (root / "AyuPluginTelegramAdapter/Sources/AyuPluginTelegramAdapter.swift").read_text(encoding="utf-8")
        self.assertIn("public var forcesUnviewedDownloads: Bool { self.holds(.unviewedDownloads) }", adapter)
        self.assertIn("ayuPluginSetUnviewedDownloadsForced({ [weak self] in self?.forcesUnviewedDownloads ?? false })", adapter)
        binding = (root / "TelegramUI/Sources/AyuPluginApplicationBinding.swift").read_text(encoding="utf-8")
        self.assertRegex(binding, r'setRoutedHookPoints\(\[[^\]]*"hooks\.override\.unviewed_downloads"')
        core = (root / "TelegramCore/Sources/AyuPlugins/AyuPluginUnviewedDownloads.swift").read_text(encoding="utf-8")
        self.assertNotIn("import Postbox", core)
        self.assertIn("public func ayuPluginForcesUnviewedDownloads() -> Bool", core)
        # The one place the button's state is decided: nothing downloading, nothing unseen, and still shown as "done".
        chats = (root / "ChatListUI/Sources/ChatListController.swift").read_text(encoding="utf-8")
        decided = chats[chats.index("if !item.isSeen {"):chats.index("return .empty(hasDownloads: !recentDownloadItems.isEmpty)")]
        self.assertIn("if ayuPluginForcesUnviewedDownloads() {\n                        return .hasUnseen", decided)
        self.assertEqual(chats.count(".empty(hasDownloads:"), 1)


SWIPE = "org.telegram.ui.ArticleViewer$WindowView.handleTouchEvent"
SWIPE_IMPORTS = "from java import jclass\nfrom android.view import View, MotionEvent\n"
INERT = "class Inert:\n    def before_hooked_method(self, param):\n        param.setResult(False)\n"
INERT_BODY = ("    def on_plugin_load(self):\n"
              "        clazz = jclass('org.telegram.ui.ArticleViewer$WindowView')\n"
              "        self.kept = self.hook_method(clazz.getClass().getDeclaredMethod('handleTouchEvent', MotionEvent), Inert())\n")


class BrowserPageSwipeTests(HostCase):
    """``ArticleViewer$WindowView.handleTouchEvent`` -> false: held by the app, nothing is asked of the host."""

    def targets(self, callback=INERT):
        source = SWIPE_IMPORTS + callback + "class P(BasePlugin):\n" + INERT_BODY
        return _ayu_xposed.static_targets(ast.parse(source))["hook_method"]

    def test_a_before_hook_that_answers_false_needs_no_operation(self):
        target = _ayu_xposed.BROWSER_PAGE_SWIPE
        self.assertEqual((target.point.operation, target.contract.constant, target.contract.after, _ayu_xposed.requirement(SWIPE)), (None, (False,), False, ()))
        self.assertEqual(self.targets(), [SWIPE])
        self.assertEqual(self.targets(INERT.replace("False", "True")), [SWIPE + ": sets True where the point holds False"])
        # After the handler ran the swipe already moved the page: only skipping it is the override.
        late = INERT.replace("before_hooked_method", "after_hooked_method")
        self.assertNotEqual(self.targets(late), [SWIPE])
        self.assertTrue(self.targets(late)[0].startswith(SWIPE + ": "))

    def test_the_hook_loads_without_a_host_call(self):
        before = len(self.host.requests)
        self.assertEqual(self.blockers(SWIPE_IMPORTS + INERT, INERT_BODY), [])
        scope = self.load(imports=SWIPE_IMPORTS + INERT, body=INERT_BODY)
        self.assertIsNotNone(scope.instance.kept)
        with bridge.runtime.context(scope):
            window = scope.module.jclass("org.telegram.ui.ArticleViewer$WindowView")
            with self.assertRaises(Exception) as raised:
                window.getClass().getDeclaredMethod("handleTouchEvent")
            self.assertEqual(type(raised.exception).__name__, "NoSuchMethodException")
            with self.assertRaises(bridge.UnsupportedAPI):
                scope.instance.hook_method(window.getClass().getDeclaredMethod("handleTouchEvent", scope.module.MotionEvent), before=lambda param: param.setResult(True))
            scope.instance.kept.unhook()
        self.assertEqual([item["operation"] for item in self.host.requests[before:] if item["operation"].startswith("hooks.")], [])

    def test_the_ios_browser_goes_back_by_its_button_only(self):
        # The claim the override rests on: no gesture recognizer of the browser pops its content stack.
        sources = sorted((Path(__file__).resolve().parents[3] / "BrowserUI/Sources").glob("*.swift"))
        self.assertGreater(len(sources), 10)
        made = re.compile(r"(UIPanGestureRecognizer|UISwipeGestureRecognizer|UIScreenEdgePanGestureRecognizer|InteractiveTransitionGestureRecognizer)\(")
        self.assertEqual([path.name for path in sources if made.search(path.read_text(encoding="utf-8"))], [])
        screen = next(path for path in sources if path.name == "BrowserScreen.swift").read_text(encoding="utf-8")
        pops = [line.strip() for line in screen.splitlines() if "popContent(" in line and "func popContent" not in line]
        self.assertEqual(len(pops), 2)
        self.assertIn("case .navigateBack:", screen)
        self.assertIn("requestPop: { [weak self] in", screen)


if __name__ == "__main__":
    unittest.main()
