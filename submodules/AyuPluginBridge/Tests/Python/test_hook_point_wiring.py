"""Source pins for the app gates of the hook points (``_ayu_xposed.TARGETS``).

App code is only type-checked here, never run: these pins keep a later edit from silently
dropping a gate, a declaration or the "nobody hooks: unchanged" path.
"""
from __future__ import annotations

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[4]
BRIDGE = ROOT / "submodules/AyuPluginBridge"
ADAPTER = ROOT / "submodules/AyuPluginTelegramAdapter/Sources/AyuPluginTelegramAdapter.swift"
CORE = ROOT / "submodules/TelegramCore/Sources"


def function(text, start, end):
    """The source between two markers, the first included."""
    begin = text.index(start)
    return text[begin:text.index(end, begin + len(start))]


class ReactionSendWiringTests(unittest.TestCase):
    def test_every_reaction_the_app_applies_passes_the_gate(self):
        reactions = (CORE / "State/MessageReactions.swift").read_text()
        public = function(reactions, "public func updateMessageReactionsInteractively(", "private func applyMessageReactionsInteractively(")
        self.assertIn("return ayuPluginHookedReactionSend(account: account, messageIds: messageIds, reactions: reactions, isLarge: isLarge, "
                      "storeAsRecentlyUsed: storeAsRecentlyUsed, add: add, apply: { isLarge in", public)
        self.assertIn("return applyMessageReactionsInteractively(account: account, messageIds: messageIds, reactions: reactions, "
                      "isLarge: isLarge, storeAsRecentlyUsed: storeAsRecentlyUsed, add: add)", public)
        self.assertNotIn("postbox", public)
        # The function that stores and queues a reaction has no caller that would pass the hooks by.
        self.assertEqual(reactions.count("applyMessageReactionsInteractively("), 2)
        callers = sorted(path.name for path in CORE.rglob("*.swift") if "PendingReactionsMessageAttribute(accountPeerId: account.peerId, reactions: mappedReactions"
                         in path.read_text())
        self.assertEqual(callers, ["MessageReactions.swift"])

    def test_the_gate_costs_one_check_while_nobody_hooks(self):
        hook = (CORE / "AyuPlugins/AyuPluginReactionHook.swift").read_text()
        gate = function(hook, "func ayuPluginHookedReactionSend(", "\n}\n")
        self.assertIn("guard messageIds.count == 1, let hook = ayuPluginReactionSendHook.with({ $0 }), hook.isActive() else {\n"
                      "        return apply(isLarge)\n    }", gate)
        self.assertLess(gate.index("hook.isActive()"), gate.index("account.postbox.transaction"))
        self.assertIn("guard let described else {\n            return .single(isLarge)", gate)
        adapter = ADAPTER.read_text()
        self.assertIn("ayuPluginSetReactionSendHook(AyuPluginReactionSendHook(isActive: { bridge.hasReactionSendHooks }, intercept: {", adapter)
        self.assertIn("bridge.interceptSendReaction(account: index, reaction: hooked) { isLarge in completion.value(isLarge) }", adapter)
        bind = function(adapter, "public func bind(to bridge: AyuPluginTelegramBridge", "public func setNavigator")
        self.assertIn("self.installReactionSendHook(bridge)", bind)
        self.assertIn('if state.bridge != nil { result.insert("hooks.reaction_send") }', adapter)

    def test_the_operation_is_served_declared_and_routed(self):
        bridge = (BRIDGE / "Integration/AyuPluginTelegramBridge.swift").read_text()
        self.assertIn('static let hooksReactionSend = "hooks.reaction_send"', bridge)
        self.assertRegex(bridge, r"static let hookPoints: Set<String> = [^\n]*hooksReactionSend")
        self.assertIn("case Operation.hooksReactionSend:\n            return try self.preparePointHook(\\.reactionHook,", bridge)
        menus = (BRIDGE / "Integration/AyuPluginMenuBridge.swift").read_text()
        self.assertIn('operation.hasPrefix("telegram.") || AyuPluginTelegramBridge.Operation.hookPoints.contains(operation)', menus)
        host = (BRIDGE / "Sources/AyuPluginNativeHost.swift").read_text()
        cases = function(host, 'case "client.call", "hooks.register"', '_ where operation.hasPrefix("telegram.")')
        self.assertIn('"hooks.reaction_send"', re.findall(r'"[^"]+"', cases))
        hooks = (BRIDGE / "Integration/AyuPluginTelegramHooks.swift").read_text()
        intercept = function(hooks, "public func interceptSendReaction(", "static let maximumReactions")
        # A plugin's answer can only be the flag: there is no cancelling step.
        self.assertNotIn(".cancel", intercept)
        self.assertIn('Set(fields.keys) == ["big"], let value = fields["big"]?.bool', intercept)


class MessageCopyWiringTests(unittest.TestCase):
    def test_the_message_menus_copy_passes_the_gate(self):
        menus = (ROOT / "submodules/TelegramUI/Sources/ChatInterfaceStateContextMenus.swift").read_text()
        gate = ("func storeMessageTextInPasteboard(_ text: String, entities: [MessageTextEntity]?) {\n"
                "                                        ayuPluginStoreCopiedMessageText(context: context, message: message, text: text, entities: entities)\n")
        self.assertEqual(menus.count(gate), 1)
        # The local function stands in for every store of the action it is declared in: the four text branches.
        action = menus[menus.index(gate):]
        action = action[:action.index("Queue.mainQueue().after(0.2")]
        self.assertEqual(action.count("storeMessageTextInPasteboard("), 5)
        copy = (ROOT / "submodules/TelegramUI/Sources/Chat/AyuPluginMessageCopy.swift").read_text()
        self.assertIn("AyuPluginTelegramAdapter.shared.applyMessageCopyHooks(account: context.account, message: message, text: text) { replaced in", copy)
        self.assertIn("storeMessageTextInPasteboard(replaced ?? text, entities: replaced == nil ? entities : nil)", copy)

    def test_the_gate_costs_one_check_while_nobody_hooks_and_is_declared_only_when_wired(self):
        adapter = ADAPTER.read_text()
        apply = function(adapter, "public func applyMessageCopyHooks(", "// MARK: Reaction hook")
        self.assertIn('guard let bridge = self.read({ $0.routedHookPoints.contains("hooks.message_copy") ? $0.bridge : nil }), bridge.hasMessageCopyHooks,', apply)
        self.assertIn("else {\n            completion(nil)\n            return\n        }", apply)
        self.assertLess(apply.index("bridge.hasMessageCopyHooks"), apply.index("ayuPluginMessageTL(message)"))
        self.assertIn("result.formUnion(state.routedHookPoints)", adapter)
        self.assertRegex(adapter, r'private static let uiHookPoints: Set<String> = [^\n]*"hooks\.message_copy"')
        binding = (ROOT / "submodules/TelegramUI/Sources/AyuPluginApplicationBinding.swift").read_text()
        self.assertIn('AyuPluginTelegramAdapter.shared.setRoutedHookPoints(["hooks.message_copy"', binding)

    def test_the_operation_is_served_declared_and_routed(self):
        bridge = (BRIDGE / "Integration/AyuPluginTelegramBridge.swift").read_text()
        self.assertIn('static let hooksMessageCopy = "hooks.message_copy"', bridge)
        self.assertIn("case Operation.hooksMessageCopy:\n            return try self.preparePointHook(\\.copyHook,", bridge)
        self.assertRegex(bridge, r"static let hookPoints: Set<String> = [^\n]*hooksMessageCopy")
        host = (BRIDGE / "Sources/AyuPluginNativeHost.swift").read_text()
        cases = function(host, 'case "client.call", "hooks.register"', '_ where operation.hasPrefix("telegram.")')
        self.assertIn('"hooks.message_copy"', re.findall(r'"[^"]+"', cases))


class StaticOverrideWiringTests(unittest.TestCase):
    def test_the_two_badge_taps_read_their_flag_first(self):
        controller = (ROOT / "submodules/TelegramUI/Sources/ChatController.swift").read_text()
        self.assertIn("}, openRankInfo: { [weak self] peer, role, rank in\n"
                      "            // AyuGram plugins: a hook that switches off Android's `ChatMessageCell.checkAdminTouchEvent` leaves a member's rank badge without its tap.\n"
                      "            if AyuPluginTelegramAdapter.shared.disablesAdminRankTap {\n                return\n            }\n", controller)
        # The boost screen also opens from a service message (no user): that is not the badge's tap.
        self.assertIn("}, openGroupBoostInfo: { [weak self] userId, count in\n"
                      "            // AyuGram plugins: a hook that switches off Android's `ChatMessageCell.checkAdminMotionEvent` leaves the boost badge under a name without its tap.\n"
                      "            if userId != nil, AyuPluginTelegramAdapter.shared.disablesBoostCounterTap {\n                return\n            }\n", controller)
        cell = (ROOT / "submodules/TelegramUI/Components/Chat/ChatMessageBubbleItemNode/Sources/ChatMessageBubbleItemNode.swift").read_text()
        self.assertEqual(cell.count("item.controllerInteraction.openRankInfo(EnginePeer(peer), role, rank)"), 1)
        self.assertEqual(cell.count("item.controllerInteraction.openGroupBoostInfo(peer.id, boostCount)"), 1)

    def test_a_flag_is_read_only_while_wired_and_never_calls_a_plugin(self):
        adapter = ADAPTER.read_text()
        self.assertIn("public var disablesAdminRankTap: Bool { self.holds(.adminRankTap) }", adapter)
        self.assertIn("public var disablesBoostCounterTap: Bool { self.holds(.boostCounterTap) }", adapter)
        self.assertIn("guard let bridge = self.read({ $0.routedHookPoints.contains(point.rawValue) ? $0.bridge : nil }) else { return false }\n"
                      "        return bridge.hasOverride(point)", adapter)
        binding = (ROOT / "submodules/TelegramUI/Sources/AyuPluginApplicationBinding.swift").read_text()
        routed = function(binding, "AyuPluginTelegramAdapter.shared.setRoutedHookPoints([", "])")
        self.assertIn('"hooks.override.admin_rank_tap", "hooks.override.boost_counter_tap"', routed)
        hooks = (BRIDGE / "Integration/AyuPluginTelegramHooks.swift").read_text()
        override = function(hooks, "func prepareOverride(", "/// Recomputes the union filter")
        self.assertIn('try Self.closed(arguments, required: ["enabled"])', override)
        self.assertNotIn("callback", override.replace("the plugin's callback, which only sets a constant, is never called for it", ""))
        host = (BRIDGE / "Sources/AyuPluginNativeHost.swift").read_text()
        cases = re.findall(r'"[^"]+"', function(host, 'case "client.call", "hooks.register"', '_ where operation.hasPrefix("telegram.")'))
        backend = (BRIDGE / "Integration/AyuPluginTelegramBackend.swift").read_text()
        declared = re.findall(r'case \w+ = "(hooks\.override\.[a-z_]+)"', backend)
        self.assertEqual(sorted(declared), ["hooks.override.admin_rank_tap", "hooks.override.boost_counter_tap", "hooks.override.bot_button_color",
                                            "hooks.override.unviewed_downloads"])
        self.assertLessEqual(set(declared), set(item.strip('"') for item in cases))


class HeldOnIOSWiringTests(unittest.TestCase):
    """What the operation-less static overrides of ``_ayu_xposed`` claim about the app, where its source can show it."""

    def test_the_ios_feed_inserts_no_promotional_posts(self):
        # ``FeedAdController.isEnabled`` -> false is accepted because of this. A feed that gains ads needs a real gate first.
        feed = ROOT / "submodules/TelegramUI/Components/News"
        sources = sorted(feed.rglob("*.swift"))
        self.assertGreater(len(sources), 10)
        marks = re.compile(r"sponsor|promot|advert|FeedAd|\bads?\b", re.IGNORECASE)
        self.assertEqual([path.name for path in sources if marks.search(path.read_text(encoding="utf-8"))], [])


if __name__ == "__main__":
    unittest.main()
