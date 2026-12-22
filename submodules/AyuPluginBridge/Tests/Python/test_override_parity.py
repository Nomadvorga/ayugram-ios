"""Static parity checks for native producers of Android Xposed overrides.

These checks read source only: no plugin attachment is imported or executed.
"""
from __future__ import annotations

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[4]


def section(text: str, start: str, end: str) -> str:
    begin = text.index(start)
    return text[begin:text.index(end, begin + len(start))]


class NativeOverrideParityTests(unittest.TestCase):
    def test_call_confirmation_override_is_honoured_on_both_entries(self):
        targets = (ROOT / "submodules/AyuPluginBridge/Python/_ayu_xposed.py").read_text(encoding="utf-8")
        self.assertIn('CALL_START = Target(_VOIP, "startCall", _USER_CALL + ("boolean",), "void", CALL_START_POINT', targets)
        self.assertIn("contract=Contract(writable=(6,), result=True)", targets)

        account_context = (ROOT / "submodules/TelegramUI/Sources/AccountContext.swift").read_text(encoding="utf-8")
        request = section(account_context, "public func requestCall(", "public func getAppConfigValue(")
        confirmation = section(request, "func presentConfirmation(", "AyuPluginTelegramAdapter.shared.applyCallStartHooks(account: account, peerId: peerId, isVideo: isVideo, confirmed: !SGSimpleSettings.shared.confirmCalls")
        self.assertIn("confirmed: true, isEntry: false", confirmation)
        self.assertIn("if confirmed {\n                        makeCall()", confirmation)
        self.assertIn("else {\n                        presentConfirmation(", confirmation)

        self.assertIn("confirmed: !SGSimpleSettings.shared.confirmCalls, isEntry: true", request)
        self.assertIn("presentConfirmation(context: self, sharedContext: self.sharedContext, account: account, peerId: peerId, isVideo: isVideo, makeCall: makeCall)", request)
        self.assertNotIn("if confirmed != nil {\n                        makeCall()", request)

    def test_visual_overrides_are_read_at_the_native_decisions_they_map(self):
        adapter = (ROOT / "submodules/AyuPluginTelegramAdapter/Sources/AyuPluginTelegramAdapter.swift").read_text(encoding="utf-8")
        binding = (ROOT / "submodules/TelegramUI/Sources/AyuPluginApplicationBinding.swift").read_text(encoding="utf-8")
        self.assertIn('"hooks.override.bot_button_color"', binding)
        self.assertIn('"hooks.override.unviewed_downloads"', binding)
        self.assertIn("ayuPluginSetBotButtonColorsDisabled({ [weak self] in self?.disablesBotButtonColors ?? false })", adapter)
        self.assertIn("ayuPluginSetUnviewedDownloadsForced({ [weak self] in self?.forcesUnviewedDownloads ?? false })", adapter)

        buttons = (ROOT / "submodules/TelegramUI/Components/Chat/ChatMessageActionButtonsNode/Sources/ChatMessageActionButtonsNode.swift").read_text(encoding="utf-8")
        self.assertIn("ayuPluginBotButtonColor(button, isBotButton: customInfo == nil)", buttons)
        downloads = (ROOT / "submodules/ChatListUI/Sources/ChatListController.swift").read_text(encoding="utf-8")
        decision = section(downloads, "if !item.isSeen {", "return .empty(hasDownloads:")
        self.assertIn("if ayuPluginForcesUnviewedDownloads() {", decision)
        self.assertIn("return .hasUnseen", decision)

    def test_url_hook_is_before_open_and_plugin_open_does_not_reenter_it(self):
        shared = (ROOT / "submodules/TelegramUI/Sources/SharedAccountContext.swift").read_text(encoding="utf-8")
        open_url = section(shared, "public func openExternalUrl(", "public func chatAvailableMessageActions(")
        self.assertLess(open_url.index("applyURLOpenHooks("), open_url.index("openExternalUrlImpl("))
        self.assertIn("forceExternal: forceExternal", open_url)

        binding = (ROOT / "submodules/TelegramUI/Sources/AyuPluginApplicationBinding.swift").read_text(encoding="utf-8")
        plugin_open = section(binding, "private func openPluginURL(", "\n}\n")
        self.assertIn("openExternalUrlImpl(", plugin_open)
        self.assertNotIn("applyURLOpenHooks(", plugin_open)

    def test_browser_page_swipe_override_is_only_the_android_page_stack_gesture(self):
        targets = (ROOT / "submodules/AyuPluginBridge/Python/_ayu_xposed.py").read_text(encoding="utf-8")
        swipe = section(targets, "BROWSER_PAGE_SWIPE =", "CALL_START_POINT =")
        self.assertIn('"org.telegram.ui.ArticleViewer$WindowView", "handleTouchEvent"', swipe)
        self.assertIn('HookPoint("browser.page_swipe", None)', swipe)
        self.assertIn("contract=_DISABLED", swipe)


if __name__ == "__main__":
    unittest.main()
